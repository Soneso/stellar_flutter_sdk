// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:meta/meta.dart';

import '../../soroban/contract_address_guard.dart';
import '../../account.dart';
import '../../invoke_host_function_operation.dart';
import '../../key_pair.dart';
import '../../memo.dart';
import '../../network.dart';
import '../../soroban/soroban_auth.dart';
import '../../soroban/soroban_server.dart';
import '../../transaction.dart';
import '../../xdr/xdr.dart';
import '../core/allow_credential.dart';
import '../core/smart_account_constants.dart';
import '../core/smart_account_errors.dart';
import '../core/smart_account_utils.dart';
import '../core/web_authn_provider.dart';
import 'oz_address_strkey.dart';
import 'oz_auth_digest_scheme.dart';
import 'oz_external_signer_manager.dart' show OZExternalSignerManager;
import 'oz_internal_pipeline_interfaces.dart';
import 'oz_secure_nonce.dart';
import 'oz_selected_signer.dart';
import 'oz_smart_account_auth.dart';
import 'oz_smart_account_config.dart';
import 'oz_smart_account_signatures.dart';
import 'oz_smart_account_types.dart';
import 'oz_storage_adapter.dart';
import 'oz_submission_routing.dart';
import 'oz_transaction_operations.dart';
import 'oz_transaction_timeout.dart';
import 'oz_validation.dart';

// Re-export the OZSelectedSigner hierarchy; declarations live in oz_selected_signer.dart
// to avoid a circular import with the sibling managers.
export 'oz_selected_signer.dart';

/// Manager for multi-signature smart-account operations.
///
/// Provides functionality for executing multi-signer operations across
/// passkey and external-wallet signers. Signatures are collected
/// sequentially in the order the caller supplies via [OZSelectedSigner],
/// enabling fail-fast behaviour on user cancellation.
///
/// Each [OZSelectedSignerPasskey] triggers one OS WebAuthn authentication
/// prompt. Each [OZSelectedSignerWallet] signs via the configured
/// [OZExternalWalletAdapter]. The connected passkey is NOT added
/// implicitly; if it should sign, include a [OZSelectedSignerPasskey]
/// referencing it.
///
/// Delegated wallet signers produce their own auth entries targeting the
/// smart account's `__check_auth` function; the smart account's signature
/// map carries an empty-bytes placeholder per delegated signer. Those
/// entries carry ADDRESS_V2 credentials by default — see
/// [OZSmartAccountConfig.useUpgradedAuthForWalletSigners].
class OZMultiSignerManager implements OZMultiSignerManagerInterface {
  /// Constructs a multi-signer manager bound to the supplied kit.
  /// Marked [internal] because consumers reach this manager via
  /// `kit.multiSignerManager`.
  @internal
  OZMultiSignerManager(this._kit);

  final OZSmartAccountWalletKitInterface _kit;

  // -------------------------------------------------------------------------
  // Multi-signer transfer
  // -------------------------------------------------------------------------

  /// Executes a SEP-41 token transfer signed by the explicit list of
  /// signers in [selectedSigners].
  ///
  /// Validates the recipient address, prevents self-transfer, converts
  /// [amount] to the token's base units, builds a `transfer(from, to, amount)`
  /// host function, and routes through the multi-signer signing pipeline.
  ///
  /// [decimals] is the token's decimal scale used to convert [amount]; when
  /// `null` (default) it is fetched on-chain via
  /// [OZTransactionOperations.fetchTokenDecimals].
  ///
  /// Parameters:
  ///
  /// - [tokenContract]: SEP-41 token contract C-address.
  /// - [recipient]: destination Stellar account G-address or contract
  ///   C-address; must differ from the connected smart account.
  /// - [amount]: transfer amount as a decimal string.
  /// - [decimals]: token scale used to convert [amount]; when null the
  ///   scale is fetched from [tokenContract].
  /// - [selectedSigners]: the explicit signers that authorise the transfer.
  /// - [forceMethod]: overrides direct-vs-relayer submission.
  /// - [resolveContextRuleIds]: this callback supplies the context-rule ids
  ///   for each auth entry of the smart account. Without it, automatic
  ///   resolution uses [selectedSigners] and the active rules.
  ///
  /// Refuses an authorization entry of the smart account that calls a wallet
  /// mutation function on it; use `adminContractCall` or
  /// `multiSignerAdminContractCall` for such a call.
  ///
  /// Throws [SmartAccountTransactionSubmissionFailed] when a sign-only
  /// deployer would source the transaction; see "Fee sponsoring" in
  /// [OZTransactionOperations].
  Future<OZTransactionResult> multiSignerTransfer({
    required String tokenContract,
    required String recipient,
    required String amount,
    int? decimals,
    required List<OZSelectedSigner> selectedSigners,
    OZSubmissionMethod? forceMethod,
    OZResolveContextRuleIds? resolveContextRuleIds,
  }) async {
    final connected = await _kit.requireConnected();

    requireStellarAddress(recipient, fieldName: 'recipient');

    if (recipient == connected.contractId) {
      throw SmartAccountValidationException.invalidInput(
        'recipient',
        'Cannot transfer to self',
      );
    }

    // Check before the decimals lookup so a caller error costs no request.
    if (selectedSigners.isEmpty) {
      throw SmartAccountValidationException.invalidInput(
        'selectedSigners',
        'At least one signer must be provided',
      );
    }

    // Caller errors surface before the shared-deployer refusal and before
    // any request; without decimals the precision check follows the lookup.
    requireContractAddress(tokenContract, fieldName: 'tokenContract');
    if (decimals == null) OZTransactionOperations.requireAmountFormat(amount);
    final givenAmount = decimals == null
        ? null
        : OZTransactionOperations.amountToI128ScVal(amount, decimals: decimals);
    await validateSelectedSigners(selectedSigners);

    await ozRefuseDeployerEnvelopeSource(_kit, forceMethod);

    final targetArgs = <XdrSCVal>[
      XdrSCVal.forAddress(Address.forContractId(connected.contractId).toXdr()),
      _addressScVal(recipient),
      givenAmount ??
          OZTransactionOperations.amountToI128ScVal(
            amount,
            decimals: await _kit.transactionOperations.fetchTokenDecimals(
              tokenContract,
            ),
          ),
    ];

    return multiSignerContractCall(
      target: tokenContract,
      targetFn: 'transfer',
      targetArgs: targetArgs,
      selectedSigners: selectedSigners,
      forceMethod: forceMethod,
      resolveContextRuleIds: resolveContextRuleIds,
    );
  }

  // -------------------------------------------------------------------------
  // Multi-signer direct contract call
  // -------------------------------------------------------------------------

  /// Calls an arbitrary function on an external contract directly with
  /// multi-signer authorisation.
  ///
  /// A matching context rule of the smart account (`CallContract(target)`
  /// or Default) is used for authorisation, allowing per-contract
  /// multi-signer rules to take effect.
  ///
  /// Parameters:
  ///
  /// - [target]: contract C-address to call.
  /// - [targetFn]: name of the function to invoke on [target].
  /// - [targetArgs]: the call arguments as a pre-encoded [XdrSCVal] list.
  /// - [selectedSigners]: the explicit signers that authorise the call.
  /// - [forceMethod]: overrides direct-vs-relayer submission.
  /// - [resolveContextRuleIds]: this callback supplies the context-rule ids
  ///   for each auth entry of the smart account. Without it, automatic
  ///   resolution uses [selectedSigners] and the active rules.
  ///
  /// ```dart
  /// await kit.multiSignerManager.multiSignerContractCall(
  ///   target: tokenContractId,
  ///   targetFn: 'transfer',
  ///   targetArgs: <XdrSCVal>[fromScVal, toScVal, amountScVal],
  ///   selectedSigners: selectedSigners,
  /// );
  /// ```
  ///
  /// Refuses an authorization entry of the smart account that calls a wallet
  /// mutation function on it; use `adminContractCall` or
  /// `multiSignerAdminContractCall` for such a call.
  ///
  /// Throws [SmartAccountTransactionSubmissionFailed] when a sign-only
  /// deployer would source the transaction; see "Fee sponsoring" in
  /// [OZTransactionOperations].
  Future<OZTransactionResult> multiSignerContractCall({
    required String target,
    required String targetFn,
    List<XdrSCVal> targetArgs = const <XdrSCVal>[],
    required List<OZSelectedSigner> selectedSigners,
    OZSubmissionMethod? forceMethod,
    OZResolveContextRuleIds? resolveContextRuleIds,
  }) => _multiSignerContractCallWithIntent(
    target: target,
    targetFn: targetFn,
    targetArgs: targetArgs,
    selectedSigners: selectedSigners,
    mutationIntent: OZMutationIntent.generic,
    forceMethod: forceMethod,
    resolveContextRuleIds: resolveContextRuleIds,
  );

  /// Calls [targetFn] on [target] on the admin signing path.
  ///
  /// Each authorization entry of the smart account may carry one call that
  /// changes the wallet (`execute`, `upgrade`, `add_policy`, `remove_policy`,
  /// `add_signer`, `remove_signer`, `add_context_rule`,
  /// `remove_context_rule`, `batch_add_signer`, `update_context_rule_name`,
  /// `update_context_rule_valid_until`), as its root and equal to this call in
  /// target, function and arguments. The generic call methods refuse such a
  /// call on the smart account. An `upgrade` call needs a target hash from
  /// [OZSmartAccountConfig.acceptedWasmHashes] and the smart account as
  /// operator. A call that changes nothing on the wallet is signed as the
  /// generic methods sign it.
  ///
  /// Parameters:
  ///
  /// - [target]: contract C-address to call.
  /// - [targetFn]: name of the function to invoke on [target].
  /// - [targetArgs]: the call arguments as a pre-encoded [XdrSCVal] list.
  /// - [selectedSigners]: the explicit signers that authorise the call.
  /// - [forceMethod]: overrides direct-vs-relayer submission.
  /// - [resolveContextRuleIds]: this callback supplies the context-rule ids
  ///   for each auth entry of the smart account. Without it, automatic
  ///   resolution uses [selectedSigners] and the active rules.
  ///
  /// Throws [SmartAccountInvalidInput] (code 7003) when an authorization entry
  /// of the smart account nests or repeats such a call, has such a call as its
  /// root that differs from this call, or has an `upgrade` root without an
  /// accepted 32-byte target hash or without the smart account as operator.
  ///
  /// Throws [SmartAccountTransactionSubmissionFailed] when a sign-only
  /// deployer would source the transaction; see "Fee sponsoring" in
  /// [OZTransactionOperations].
  Future<OZTransactionResult> multiSignerAdminContractCall({
    required String target,
    required String targetFn,
    List<XdrSCVal> targetArgs = const <XdrSCVal>[],
    required List<OZSelectedSigner> selectedSigners,
    OZSubmissionMethod? forceMethod,
    OZResolveContextRuleIds? resolveContextRuleIds,
  }) => _multiSignerContractCallWithIntent(
    target: target,
    targetFn: targetFn,
    targetArgs: targetArgs,
    selectedSigners: selectedSigners,
    mutationIntent: OZMutationIntent.admin,
    forceMethod: forceMethod,
    resolveContextRuleIds: resolveContextRuleIds,
  );

  Future<OZTransactionResult> _multiSignerContractCallWithIntent({
    required String target,
    required String targetFn,
    required List<XdrSCVal> targetArgs,
    required List<OZSelectedSigner> selectedSigners,
    required OZMutationIntent mutationIntent,
    OZSubmissionMethod? forceMethod,
    OZResolveContextRuleIds? resolveContextRuleIds,
  }) async {
    await _kit.requireConnected();
    _validateContractCallArgs(target, targetFn, selectedSigners);

    final hostFunction = XdrHostFunction.forInvokingContractWithArgs(
      XdrInvokeContractArgs(
        Address.forContractId(target).toXdr(),
        targetFn,
        List<XdrSCVal>.from(targetArgs),
      ),
    );

    return submitWithMultipleSignersWithIntent(
      hostFunction: hostFunction,
      selectedSigners: selectedSigners,
      forceMethod: forceMethod,
      resolveContextRuleIds: resolveContextRuleIds,
      mutationIntent: mutationIntent,
    );
  }

  // -------------------------------------------------------------------------
  // Multi-signer execute (smart-account mediated)
  // -------------------------------------------------------------------------

  /// Executes an arbitrary contract call through the smart account's
  /// `execute(target, target_fn, target_args)` entry point with
  /// multi-signer authorisation.
  ///
  /// Parameters:
  ///
  /// - [target]: contract C-address to call; routed through the smart
  ///   account's `execute` entry point.
  /// - [targetFn]: name of the function to invoke on [target].
  /// - [targetArgs]: the call arguments as a pre-encoded [XdrSCVal] list.
  /// - [selectedSigners]: the explicit signers that authorise the call.
  /// - [forceMethod]: overrides direct-vs-relayer submission.
  /// - [resolveContextRuleIds]: this callback supplies the context-rule ids
  ///   for each auth entry of the smart account. Without it, automatic
  ///   resolution uses [selectedSigners] and the active rules.
  ///
  /// Throws [SmartAccountTransactionSubmissionFailed] when a sign-only
  /// deployer would source the transaction; see "Fee sponsoring" in
  /// [OZTransactionOperations].
  Future<OZTransactionResult> multiSignerExecuteAndSubmit({
    required String target,
    required String targetFn,
    List<XdrSCVal> targetArgs = const <XdrSCVal>[],
    required List<OZSelectedSigner> selectedSigners,
    OZSubmissionMethod? forceMethod,
    OZResolveContextRuleIds? resolveContextRuleIds,
  }) async {
    final connected = await _kit.requireConnected();
    _validateContractCallArgs(target, targetFn, selectedSigners);

    final functionArgs = <XdrSCVal>[
      XdrSCVal.forAddress(Address.forContractId(target).toXdr()),
      XdrSCVal.forSymbol(targetFn),
      XdrSCVal.forVec(List<XdrSCVal>.from(targetArgs)),
    ];

    final hostFunction = XdrHostFunction.forInvokingContractWithArgs(
      XdrInvokeContractArgs(
        Address.forContractId(connected.contractId).toXdr(),
        'execute',
        functionArgs,
      ),
    );

    return submitWithMultipleSignersWithIntent(
      hostFunction: hostFunction,
      selectedSigners: selectedSigners,
      forceMethod: forceMethod,
      resolveContextRuleIds: resolveContextRuleIds,
      mutationIntent: OZMutationIntent.admin,
    );
  }

  // -------------------------------------------------------------------------
  // Internal shared signing pipeline
  // -------------------------------------------------------------------------

  /// Shared signing pipeline for multi-signer operations.
  ///
  /// Validates wallet-signer reachability, simulates the transaction to
  /// discover auth entries, hoists the per-signer external-signer
  /// reconstruction outside the entry loop, signs each entry per signer
  /// (passkey signatures via WebAuthn, wallet signatures via
  /// [OZExternalWalletAdapter]), re-simulates with the signed entries to
  /// pick up accurate resource fees, and routes through
  /// [OZTransactionOperations.submitMultiSignerTransaction] for the
  /// final relayer-or-RPC submission.
  ///
  /// Before the first signer is asked, foreign entries included, it
  /// validates the signers that the smart account entries add to the wallet
  /// through `add_signer`, `batch_add_signer` or `add_context_rule`, and
  /// reads the wallet's WASM hash once to select its [OZAuthDigestScheme]
  /// (`OZSmartAccountConfig.authDigestSchemes`); the same response sets the
  /// signature expiration. Passkey and Ed25519 signers sign the scheme's
  /// digest and wallet signers authorize its `__check_auth` arguments. A
  /// Delegated signer that `OZSignerManager.addDelegated` or
  /// `OZContextRuleManager.addContextRule` refuses, and a muxed contract
  /// address (W...) as a Delegated address or an External verifier, throw a
  /// [SmartAccountValidationException] before any signer is asked.
  ///
  /// Refuses an authorization entry of the smart account that calls a wallet
  /// mutation function on it; use `adminContractCall` or
  /// `multiSignerAdminContractCall` for such a call.
  ///
  /// Parameters:
  ///
  /// - [hostFunction]: the raw [XdrHostFunction] to authorise and submit;
  ///   the low-level escape hatch the typed multi-signer methods build on.
  /// - [selectedSigners]: the explicit signers that authorise the call.
  /// - [forceMethod]: overrides direct-vs-relayer submission.
  /// - [resolveContextRuleIds]: this callback supplies the context-rule ids
  ///   for each auth entry of the smart account. Without it, automatic
  ///   resolution uses [selectedSigners] and the active rules.
  ///
  /// Response failures throw [SmartAccountTransactionSimulationFailed] with
  /// diagnostic data. Its reported code is a heuristic selection; see
  /// [SimulateTransactionResponse.reportedContractError] for its limits.
  ///
  /// Throws [SmartAccountTransactionSubmissionFailed] when a sign-only
  /// deployer would source the transaction; see "Fee sponsoring" in
  /// [OZTransactionOperations].
  @override
  Future<OZTransactionResult> submitWithMultipleSigners({
    required XdrHostFunction hostFunction,
    required List<OZSelectedSigner> selectedSigners,
    OZSubmissionMethod? forceMethod,
    OZResolveContextRuleIds? resolveContextRuleIds,
  }) => submitWithMultipleSignersWithIntent(
    hostFunction: hostFunction,
    selectedSigners: selectedSigners,
    forceMethod: forceMethod,
    resolveContextRuleIds: resolveContextRuleIds,
    mutationIntent: OZMutationIntent.generic,
  );

  /// Validates [selectedSigners] before any prompt and any network request:
  /// every wallet signer has a signing source, every Ed25519 signer passes
  /// [_validateEd25519Signers], and every passkey signer carries the
  /// [OZSelectedSignerPasskey.keyData] that context-rule resolution needs.
  ///
  /// Throws [SmartAccountInvalidInput] on the first violation.
  @override
  @internal
  Future<void> validateSelectedSigners(
    List<OZSelectedSigner> selectedSigners,
  ) async {
    final walletSigners = selectedSigners
        .whereType<OZSelectedSignerWallet>()
        .toList(growable: false);

    for (final walletSigner in walletSigners) {
      bool canSign;
      try {
        canSign = await _kit.externalSigners.canSignFor(walletSigner.address);
      } catch (_) {
        canSign = false;
      }
      if (!canSign) {
        throw SmartAccountValidationException.invalidInput(
          'selectedSigners',
          'No signing source available for address: ${keyForMessage(walletSigner.address)}. '
              'Register an in-memory keypair via '
              'kit.externalSigners.addFromSecret(secretKey), '
              'or supply config.externalWallet at kit construction.',
        );
      }
    }

    // Validate Ed25519 signers: verifier address format, public-key length,
    // and signing-source availability. All precondition checks run before any
    // RPC call so failures surface cheaply.
    final ed25519Signers = selectedSigners
        .whereType<OZSelectedSignerEd25519>()
        .toList(growable: false);

    if (ed25519Signers.isNotEmpty) {
      await _validateEd25519Signers(_kit.externalSigners, ed25519Signers);
    }

    if (selectedSigners.any(
      (signer) => signer is OZSelectedSignerPasskey && signer.keyData == null,
    )) {
      throw SmartAccountValidationException.invalidInput(
        'selectedSigners',
        'keyData is required for passkey signers for rule resolution',
      );
    }
  }

  /// Submits [hostFunction] under [selectedSigners] with the given
  /// [mutationIntent].
  @override
  @internal
  Future<OZTransactionResult> submitWithMultipleSignersWithIntent({
    required XdrHostFunction hostFunction,
    required List<OZSelectedSigner> selectedSigners,
    OZSubmissionMethod? forceMethod,
    OZResolveContextRuleIds? resolveContextRuleIds,
    required OZMutationIntent mutationIntent,
    FutureOr<void> Function(String hash)? onSubmitted,
    void Function(OZSubmissionOutcome outcome)? onOutcome,
  }) async {
    // Snapshot before the first await so caller mutations cannot diverge from
    // what the guard checks and what gets submitted.
    final frozenHostFunction = ozCloneHostFunction(hostFunction);

    final connected = await _kit.requireConnected();

    await validateSelectedSigners(selectedSigners);
    final walletSigners = selectedSigners
        .whereType<OZSelectedSignerWallet>()
        .toList(growable: false);
    final ed25519Signers = selectedSigners
        .whereType<OZSelectedSignerEd25519>()
        .toList(growable: false);

    await ozRefuseDeployerEnvelopeSource(_kit, forceMethod);

    // Step 1: simulate to discover auth entries.
    final deployer = await _kit.getDeployer();

    final operation = InvokeHostFunctionOperation(
      HostFunction.fromXdr(frozenHostFunction),
      auth: const <SorobanAuthorizationEntry>[],
    );
    final transaction = TransactionBuilder(ozSimulationSource())
        .setMaxOperationFee(AbstractTransaction.MIN_BASE_FEE)
        .addOperation(operation)
        .addMemo(Memo.none())
        .addPreconditions(
          buildTimeoutPreconditions(_kit.config.timeoutInSeconds),
        )
        .build();

    final SimulateTransactionResponse simulation;
    try {
      simulation = await _kit.sorobanServer.simulateTransaction(
        SimulateTransactionRequest(
          transaction,
          useUpgradedAuth: _kit.config.useUpgradedAuth,
        ),
      );
    } catch (e) {
      throw SmartAccountTransactionException.simulationFailed(
        'Failed to simulate multi-signer transaction: $e',
        cause: e,
      );
    }

    final initialError = _simulationErrorMessage(simulation);
    if (initialError != null) {
      throw SmartAccountTransactionException.simulationFailedFor(
        'Simulation error: $initialError',
        simulation,
      );
    }

    final sorobanAuth = simulation.sorobanAuth;
    if (sorobanAuth == null || sorobanAuth.isEmpty) {
      throw SmartAccountTransactionException.simulationFailed(
        'No auth entries returned from simulation',
      );
    }

    final authEntries = sorobanAuth
        .map((e) => e.toXdr())
        .toList(growable: false);

    final sendsEnvelope =
        ozResolveSubmissionMethod(_kit, forceMethod) !=
            OZSubmissionMethod.relayer ||
        ozHasSourceAccountAuth(authEntries);
    if (sendsEnvelope) await ozRequireEnvelopeSource(_kit.config, deployer);

    // Steps 2 and 3: validate the auth entries, select the digest scheme and
    // set the expiration once, before any signer is asked, wallet signers of
    // foreign entries included.
    final signingState = await ozPrepareSigningOperation(
      _kit,
      connected.contractId,
      authEntries,
      mutationIntent == OZMutationIntent.admin ? frozenHostFunction : null,
    );
    final expirationLedger = signingState.expirationLedger;

    // Step 3b: pre-fetch context rules ONCE for every entry.
    final contextRules = await _kit.contextRuleManager.listContextRules();

    // Step 3c: hoist signer reconstruction outside the entry loop;
    // selectedSigners is invariant per call. Ed25519 signers are included so
    // context-rule resolution counts them correctly.
    final smartAccountSigners = <OZSmartAccountSigner>[];
    for (final selectedSigner in selectedSigners) {
      if (selectedSigner is OZSelectedSignerPasskey) {
        // validateSelectedSigners rejected a passkey without keyData.
        smartAccountSigners.add(
          OZExternalSigner(
            _kit.config.webauthnVerifierAddress,
            selectedSigner.keyData!,
          ),
        );
      } else if (selectedSigner is OZSelectedSignerWallet) {
        smartAccountSigners.add(OZDelegatedSigner(selectedSigner.address));
      } else if (selectedSigner is OZSelectedSignerEd25519) {
        smartAccountSigners.add(
          OZExternalSigner.ed25519(
            verifierAddress: selectedSigner.verifierAddress,
            publicKey: selectedSigner.publicKey,
          ),
        );
      }
    }

    // Step 4: sign auth entries.
    final signedAuthEntries = <XdrSorobanAuthorizationEntry>[];

    for (var entryIndex = 0; entryIndex < authEntries.length; entryIndex++) {
      final entry = authEntries[entryIndex];

      // Pass SOURCE_ACCOUNT entries through unchanged.
      if (entry.credentials.discriminant ==
          XdrSorobanCredentialsType.SOROBAN_CREDENTIALS_SOURCE_ACCOUNT) {
        signedAuthEntries.add(entry);
        continue;
      }

      // ADDRESS_WITH_DELEGATES entries carry a delegate tree that requires
      // caller-policy routing. The OZ auto-sign flow cannot determine which
      // delegate node each selected signer should sign. Use
      // SorobanAuthorizationEntry.sign(signer, network, forAddress: address)
      // to route signatures to specific nodes before calling this method.
      if (entry.credentials.discriminant ==
          XdrSorobanCredentialsType
              .SOROBAN_CREDENTIALS_ADDRESS_WITH_DELEGATES) {
        throw SmartAccountTransactionException.signingFailed(
          'ADDRESS_WITH_DELEGATES auth entries cannot be auto-signed by the '
          'multi-signer pipeline. Use SorobanAuthorizationEntry.sign with the '
          'forAddress parameter to sign each delegate node, then pass the '
          'pre-signed entries via the auth parameter.',
        );
      }

      // For ADDRESS and ADDRESS_V2: extract the inner credentials.
      final addressCreds = _innerAddressCredentialsXdr(entry.credentials);
      if (addressCreds == null) {
        // Unknown arm — fail fast rather than passing through unsigned.
        throw SmartAccountTransactionException.signingFailed(
          'Unrecognised credential arm '
          '${entry.credentials.discriminant} in auth entry; cannot sign.',
        );
      }

      final entryAddress = OZAddressStrKey.fromXdr(addressCreds.address);
      if (entryAddress != connected.contractId) {
        OZSelectedSignerWallet? matching;
        for (final w in walletSigners) {
          if (w.address == entryAddress) {
            matching = w;
            break;
          }
        }
        if (matching != null) {
          final signedWalletEntry = await _signWalletAddressAuthEntry(
            entry: entry,
            walletSigner: matching,
            expirationLedger: expirationLedger,
          );
          signedAuthEntries.add(signedWalletEntry);
        } else {
          throw SmartAccountTransactionException.signingFailed(
            'Unsupported auth entry for $entryAddress. '
            'Add an external signer for that address or remove it from '
            'the transaction.',
          );
        }
        continue;
      }

      var signedEntry = _cloneEntryWithExpiration(entry, expirationLedger);

      final List<int> resolvedContextRuleIds;
      if (resolveContextRuleIds != null) {
        // Pass a copy so callback mutations cannot alter the signed entry.
        resolvedContextRuleIds = await resolveContextRuleIds(
          ozCloneAuthEntry(signedEntry),
          entryIndex,
        );
      } else {
        resolvedContextRuleIds = await _kit.contextRuleManager
            .resolveContextRuleIdsForEntry(
              signedEntry,
              smartAccountSigners,
              contextRules,
              latestLedger: signingState.latestLedger,
            );
      }

      // ozPrepareSigningOperation reads the scheme whenever an entry belongs
      // to the wallet.
      final entryDigest = await OZSmartAccountAuth.computeEntryAuthDigest(
        signedEntry,
        expirationLedger,
        _kit.config.networkPassphrase,
        resolvedContextRuleIds,
        signingState.authDigestScheme!,
      );
      final authDigest = entryDigest.authDigest;

      // Step 4a: per-passkey WebAuthn signing.
      for (
        var signerIndex = 0;
        signerIndex < selectedSigners.length;
        signerIndex++
      ) {
        final selectedSigner = selectedSigners[signerIndex];
        if (selectedSigner is! OZSelectedSignerPasskey) continue;

        final webauthnProvider = _kit.config.webauthnProvider;
        if (webauthnProvider == null) {
          throw SmartAccountValidationException.invalidInput(
            'webauthnProvider',
            'WebAuthn provider is required for passkey signers but is '
                'not configured',
          );
        }

        final allowCredentials = selectedSigner.credentialIdBytes != null
            ? <WebAuthnAllowCredential>[
                WebAuthnAllowCredential(
                  id: selectedSigner.credentialIdBytes!,
                  transports: selectedSigner.transports,
                ),
              ]
            : null;

        final WebAuthnAuthenticationResult authResult;
        try {
          authResult = await webauthnProvider.authenticate(
            challenge: authDigest,
            allowCredentials: allowCredentials,
          );
        } catch (e) {
          if (e is WebAuthnException) rethrow;
          throw WebAuthnException.authenticationFailed(
            'WebAuthn authentication failed for passkey signer '
            '${signerIndex + 1}/${selectedSigners.length}: $e',
            cause: e,
          );
        }

        final compactSig = SmartAccountUtils.normalizeSignature(
          authResult.signature,
        );

        final webAuthnSig = OZWebAuthnSignature(
          authenticatorData: authResult.authenticatorData,
          clientData: authResult.clientDataJSON,
          signature: compactSig,
        );

        // keyData is non-null here: the hoist above throws when any passkey lacks it.
        final passkeySigner = OZExternalSigner(
          _kit.config.webauthnVerifierAddress,
          selectedSigner.keyData!,
        );

        signedEntry = await OZSmartAccountAuth.signAuthEntry(
          entry: signedEntry,
          signer: passkeySigner,
          signature: webAuthnSig,
          expirationLedger: expirationLedger,
          contextRuleIds: resolvedContextRuleIds,
        );
      }

      // Step 4b: per-wallet delegated-signer auth entries plus
      // placeholders.
      for (final selectedSigner in selectedSigners) {
        if (selectedSigner is! OZSelectedSignerWallet) continue;

        // The delegated signer authorizes `__check_auth` with the arguments
        // of the wallet's digest scheme.
        final checkAuthInvocation = XdrSorobanAuthorizedInvocation(
          XdrSorobanAuthorizedFunction.forInvokeContractArgs(
            XdrInvokeContractArgs(
              Address.forContractId(connected.contractId).toXdr(),
              '__check_auth',
              entryDigest.delegatedAuthArgs,
            ),
          ),
          <XdrSorobanAuthorizedInvocation>[],
        );

        // Delegated wallet entries carry ADDRESS_V2 credentials by default,
        // binding the wallet address into the signed preimage
        // (ENVELOPE_TYPE_SOROBAN_AUTHORIZATION_WITH_ADDRESS). The config
        // opt-out builds the legacy ADDRESS arm for wallet software that
        // cannot sign the address-bound preimage type.
        final signedDelegatedEntry = await _authorizeInvocation(
          publicKey: selectedSigner.address,
          validUntilLedgerSeq: expirationLedger,
          invocation: checkAuthInvocation,
          useUpgradedAuth: _kit.config.useUpgradedAuthForWalletSigners,
          signer: (preimage) async {
            final stream = XdrDataOutputStream();
            XdrHashIDPreimage.encode(stream, preimage);
            final preimageXdr = base64Encode(stream.bytes);
            final result = await _kit.externalSigners.signAuthEntry(
              selectedSigner.address,
              preimageXdr,
            );
            final sigBytes = base64Decode(result.signedAuthEntry);
            final sigSignerAddress =
                result.signerAddress ?? selectedSigner.address;
            return _AuthSignature(
              publicKey: sigSignerAddress,
              signature: Uint8List.fromList(sigBytes),
            );
          },
        );
        signedAuthEntries.add(signedDelegatedEntry);

        final delegatedSigner = OZDelegatedSigner(selectedSigner.address);
        signedEntry = OZSmartAccountAuth.addRawSignatureMapEntry(
          entry: signedEntry,
          signerKey: delegatedSigner.toScVal(),
          signatureValue: XdrSCVal.forBytes(Uint8List(0)),
          contextRuleIds: resolvedContextRuleIds,
        );
      }

      // Step 4c: per-Ed25519 signer signing.
      signedEntry = await _signEntryWithEd25519Signers(
        workingEntry: signedEntry,
        authDigest: authDigest,
        expirationLedger: expirationLedger,
        resolvedContextRuleIds: resolvedContextRuleIds,
        ed25519Signers: ed25519Signers,
      );

      signedAuthEntries.add(signedEntry);
    }

    // Update lastUsedAt for each passkey signer that participated.
    for (final signer in selectedSigners) {
      if (signer is OZSelectedSignerPasskey && signer.credentialId != null) {
        try {
          await _kit.credentialManager.updateLastUsed(signer.credentialId!);
        } catch (_) {
          // why: credential metadata tracking is best-effort.
        }
      }
    }

    // Step 5: re-simulate the signed transaction. In Mode 1 the relayer
    // submits only the host function and the auth entries, so the envelope
    // serves the re-simulation alone; a sent envelope needs the latest
    // sequence of the deployer account.
    final envelopeSource = sendsEnvelope
        ? await _fetchAccount(deployer.accountId)
        : Account(deployer.accountId, BigInt.zero);

    final signedOperation = InvokeHostFunctionOperation(
      HostFunction.fromXdr(frozenHostFunction),
      auth: signedAuthEntries
          .map(SorobanAuthorizationEntry.fromXdr)
          .toList(growable: false),
    );
    final signedTransaction = TransactionBuilder(envelopeSource)
        .setMaxOperationFee(AbstractTransaction.MIN_BASE_FEE)
        .addOperation(signedOperation)
        .addMemo(Memo.none())
        .addPreconditions(
          buildTimeoutPreconditions(_kit.config.timeoutInSeconds),
        )
        .build();

    final SimulateTransactionResponse reSimulation;
    try {
      reSimulation = await _kit.sorobanServer.simulateTransaction(
        SimulateTransactionRequest(
          signedTransaction,
          useUpgradedAuth: _kit.config.useUpgradedAuth,
        ),
      );
    } catch (e) {
      throw SmartAccountTransactionException.simulationFailed(
        'Failed to re-simulate signed multi-signer transaction: $e',
        cause: e,
      );
    }

    final reSimError = _simulationErrorMessage(reSimulation);
    if (reSimError != null) {
      throw SmartAccountTransactionException.simulationFailedFor(
        'Re-simulation error: $reSimError',
        reSimulation,
      );
    }

    // Step 6: delegate to single-signer infrastructure for submission.
    return _kit.transactionOperations.submitMultiSignerTransaction(
      hostFunction: frozenHostFunction,
      signedAuthEntries: signedAuthEntries,
      signedTransaction: signedTransaction,
      simulation: reSimulation,
      forceMethod: forceMethod,
      onSubmitted: onSubmitted,
      onOutcome: onOutcome,
    );
  }

  // -------------------------------------------------------------------------
  // Private helpers
  // -------------------------------------------------------------------------

  /// Validates each [OZSelectedSignerEd25519] in [ed25519Signers] against the
  /// registered signing sources in [extManager].
  ///
  /// Checks (in order per signer):
  /// 1. [OZSelectedSignerEd25519.verifierAddress] is a valid C-strkey.
  /// 2. [OZSelectedSignerEd25519.publicKey] is exactly
  ///    [SmartAccountConstants.ed25519PublicKeySize] bytes.
  /// 3. [extManager.canSignEd25519For] returns true (keypair or adapter
  ///    registered).
  ///
  /// Throws [SmartAccountValidationException.invalidInput] on the first violation found.
  /// All checks run synchronously via the manager's in-memory registry, so
  /// the method returns quickly before any RPC call is made.
  Future<void> _validateEd25519Signers(
    OZExternalSignerManager extManager,
    List<OZSelectedSignerEd25519> ed25519Signers,
  ) async {
    for (final ed25519Signer in ed25519Signers) {
      if (!StrKey.isValidContractId(ed25519Signer.verifierAddress)) {
        throw SmartAccountValidationException.invalidInput(
          'selectedSigners',
          'Ed25519 signer has an invalid verifier address (must be a C... '
              'contract strkey): ${keyForMessage(ed25519Signer.verifierAddress)}',
        );
      }

      if (ed25519Signer.publicKey.length !=
          SmartAccountConstants.ed25519PublicKeySize) {
        throw SmartAccountValidationException.invalidInput(
          'selectedSigners',
          'Ed25519 signer public key must be exactly '
              '${SmartAccountConstants.ed25519PublicKeySize} bytes, '
              'got ${ed25519Signer.publicKey.length}',
        );
      }

      final canSign = extManager.canSignEd25519For(
        verifierAddress: ed25519Signer.verifierAddress,
        publicKey: ed25519Signer.publicKey,
      );
      if (!canSign) {
        final prefix = SmartAccountUtils.truncateForLog(
          ed25519Signer.verifierAddress,
        );
        throw SmartAccountValidationException.invalidInput(
          'selectedSigners',
          'Ed25519 signer (verifier=$prefix...) has no registered signing '
              'source. Register an in-memory key via '
              'kit.externalSigners.addEd25519FromRawKey(...), '
              'or supply config.externalEd25519Adapter at kit construction.',
        );
      }
    }
  }

  /// Collects one Ed25519 signature per [OZSelectedSignerEd25519] entry in
  /// declaration order and chains each onto [workingEntry]'s signature map.
  ///
  /// The signing source is resolved via the adapter-first precedence rule
  /// documented on [OZExternalSignerManager.signEd25519AuthDigest]. After the
  /// adapter or in-memory keypair returns the 64-byte signature, the pipeline
  /// locally verifies it before accepting it. This prevents a signing source
  /// that returns a wrong signature from causing an opaque on-chain failure
  /// after submission.
  ///
  /// Non-Ed25519 entries in [selectedSigners] are skipped. When no Ed25519
  /// entries are present, [workingEntry] is returned unchanged.
  Future<XdrSorobanAuthorizationEntry> _signEntryWithEd25519Signers({
    required XdrSorobanAuthorizationEntry workingEntry,
    required Uint8List authDigest,
    required int expirationLedger,
    required List<int> resolvedContextRuleIds,
    required List<OZSelectedSignerEd25519> ed25519Signers,
  }) async {
    var currentEntry = workingEntry;

    if (ed25519Signers.isEmpty) return currentEntry;

    final extManager = _kit.externalSigners;

    for (final selectedSigner in ed25519Signers) {
      final verifierAddress = selectedSigner.verifierAddress;
      final publicKey = selectedSigner.publicKey;

      // Request the 64-byte signature from the external signer manager. The
      // manager implements adapter-first precedence internally.
      final rawSignature = await extManager.signEd25519AuthDigest(
        verifierAddress: verifierAddress,
        publicKey: publicKey,
        authDigest: authDigest,
      );

      // Local signature verification: ensure the returned signature verifies
      // against the registered public key before trusting it downstream. This
      // makes failures actionable before submission rather than producing an
      // opaque on-chain auth failure.
      if (rawSignature.length != SmartAccountConstants.ed25519SignatureSize) {
        throw SmartAccountTransactionException.signingFailed(
          'Ed25519 signing source returned ${rawSignature.length} bytes for '
          'verifier $verifierAddress; expected '
          '${SmartAccountConstants.ed25519SignatureSize}',
        );
      }

      // KeyPair.verify takes the raw message bytes (no pre-hashing); it
      // internally constructs the signed-message structure.
      final verifierKeypair = KeyPair.fromPublicKey(publicKey);
      final signatureValid = verifierKeypair.verify(authDigest, rawSignature);
      if (!signatureValid) {
        throw SmartAccountTransactionException.signingFailed(
          'Ed25519 signing source returned a signature that does not verify '
          'against the registered public key for verifier $verifierAddress',
        );
      }

      // Wrap the verified 64-byte signature into the on-chain map shape and
      // attach it to the working entry.
      final ed25519Sig = OZEd25519Signature(
        publicKey: publicKey,
        signature: rawSignature,
      );
      final ed25519Signer = OZExternalSigner.ed25519(
        verifierAddress: verifierAddress,
        publicKey: publicKey,
      );

      currentEntry = await OZSmartAccountAuth.signAuthEntry(
        entry: currentEntry,
        signer: ed25519Signer,
        signature: ed25519Sig,
        expirationLedger: expirationLedger,
        contextRuleIds: resolvedContextRuleIds,
      );
    }

    return currentEntry;
  }

  /// Reads the simulation-result error message, falling back to the JSON-RPC
  /// transport error when the result itself is absent.
  ///
  /// `SimulateTransactionResponse` carries two distinct error fields:
  ///
  /// - `resultError`: the simulation's own error string, populated when the
  ///   RPC call succeeded at the transport level but the contract execution
  ///   inside the simulation returned an error. Diagnostic events, when
  ///   supplied by the RPC, are read from the response event array.
  /// - `error`: the JSON-RPC transport error, populated only when the RPC
  ///   request itself failed (network, parse, generic JSON-RPC error).
  ///
  /// Checking only `error` would miss the simulation-result error and let the
  /// caller proceed to submission with a transaction whose signed auth
  /// entries do not pass enforcement.
  String? _simulationErrorMessage(SimulateTransactionResponse simulation) {
    final resultError = simulation.resultError;
    if (resultError != null && resultError.isNotEmpty) {
      return resultError;
    }
    final rpcError = simulation.error;
    final rpcMessage = rpcError?.message;
    if (rpcMessage != null && rpcMessage.isNotEmpty) {
      return rpcMessage;
    }
    return null;
  }

  void _validateContractCallArgs(
    String target,
    String targetFn,
    List<OZSelectedSigner> selectedSigners,
  ) {
    requireContractAddress(target, fieldName: 'target');
    requireNonBlankFunctionName(targetFn);

    if (selectedSigners.isEmpty) {
      throw SmartAccountValidationException.invalidInput(
        'selectedSigners',
        'At least one signer must be provided',
      );
    }
  }

  Future<XdrSorobanAuthorizationEntry> _signWalletAddressAuthEntry({
    required XdrSorobanAuthorizationEntry entry,
    required OZSelectedSignerWallet walletSigner,
    required int expirationLedger,
  }) async {
    final signedEntry = _cloneEntryWithExpiration(entry, expirationLedger);

    final credentials = _innerAddressCredentialsXdr(signedEntry.credentials);
    if (credentials == null) {
      throw SmartAccountTransactionException.signingFailed(
        'Expected Address credentials on wallet auth entry for '
        '${walletSigner.address}',
      );
    }

    // Build the preimage via the canonical preimage builder so the preimage
    // type matches the credential arm: ADDRESS -> legacy preimage,
    // ADDRESS_V2 -> address-bound preimage.
    final highLevelEntry = SorobanAuthorizationEntry.fromXdr(signedEntry);
    XdrHashIDPreimage preimage;
    try {
      preimage = highLevelEntry.buildPreimage(
        Network(_kit.config.networkPassphrase),
      );
    } catch (e) {
      throw SmartAccountTransactionException.signingFailed(
        'Failed to build preimage for wallet auth entry',
        cause: e,
      );
    }

    final stream = XdrDataOutputStream();
    XdrHashIDPreimage.encode(stream, preimage);
    final preimageXdr = base64Encode(stream.bytes);

    final OZSignAuthEntryResult signResult = await _kit.externalSigners
        .signAuthEntry(walletSigner.address, preimageXdr);

    final signatureBytes = base64Decode(signResult.signedAuthEntry);

    final publicKeyBytes = KeyPair.fromAccountId(
      walletSigner.address,
    ).publicKey;

    final sigMap = <XdrSCMapEntry>[
      XdrSCMapEntry(
        XdrSCVal.forSymbol('public_key'),
        XdrSCVal.forBytes(publicKeyBytes),
      ),
      XdrSCMapEntry(
        XdrSCVal.forSymbol('signature'),
        XdrSCVal.forBytes(Uint8List.fromList(signatureBytes)),
      ),
    ];
    final signatureScVal = XdrSCVal.forVec(<XdrSCVal>[XdrSCVal.forMap(sigMap)]);

    final updatedCredentials = XdrSorobanAddressCredentials(
      credentials.address,
      credentials.nonce,
      credentials.signatureExpirationLedger,
      signatureScVal,
    );

    // Preserve the credential arm on write-back.
    return XdrSorobanAuthorizationEntry(
      _rebuildCredentialsXdr(signedEntry.credentials, updatedCredentials),
      signedEntry.rootInvocation,
    );
  }

  XdrSorobanAuthorizationEntry _cloneEntryWithExpiration(
    XdrSorobanAuthorizationEntry entry,
    int expirationLedger,
  ) {
    final cloned = ozCloneAuthEntry(entry);

    final credentials = _innerAddressCredentialsXdr(cloned.credentials);
    if (credentials == null) return cloned;

    final updated = XdrSorobanAddressCredentials(
      credentials.address,
      credentials.nonce,
      XdrUint32(expirationLedger),
      credentials.signature,
    );

    // Preserve the credential arm: an ADDRESS_V2 entry stays ADDRESS_V2.
    return XdrSorobanAuthorizationEntry(
      _rebuildCredentialsXdr(cloned.credentials, updated),
      cloned.rootInvocation,
    );
  }

  Future<XdrSorobanAuthorizationEntry> _authorizeInvocation({
    required String publicKey,
    required int validUntilLedgerSeq,
    required XdrSorobanAuthorizedInvocation invocation,
    required bool useUpgradedAuth,
    required Future<_AuthSignature> Function(XdrHashIDPreimage preimage) signer,
  }) async {
    final nonce = _generateNonce();

    // Build a fresh entry so the canonical preimage builder can be used.
    // [useUpgradedAuth] selects the credential arm: ADDRESS_V2 binds
    // [publicKey] into the signed preimage, the legacy ADDRESS arm leaves the
    // preimage address-independent.
    final addressCredentials = XdrSorobanAddressCredentials(
      Address.forAccountId(publicKey).toXdr(),
      nonce,
      XdrUint32(validUntilLedgerSeq),
      XdrSCVal.forVoid(),
    );
    final freshEntry = XdrSorobanAuthorizationEntry(
      _delegatedCredentialsXdr(addressCredentials, useUpgradedAuth),
      invocation,
    );

    // Build the preimage via the canonical builder so preimage type always
    // follows the credential arm.
    final highLevelEntry = SorobanAuthorizationEntry.fromXdr(freshEntry);
    XdrHashIDPreimage preimage;
    try {
      preimage = highLevelEntry.buildPreimage(
        Network(_kit.config.networkPassphrase),
      );
    } catch (e) {
      throw SmartAccountTransactionException.signingFailed(
        'Failed to build preimage for __check_auth invocation',
        cause: e,
      );
    }

    final result = await signer(preimage);

    final pubKeyBytes = KeyPair.fromAccountId(result.publicKey).publicKey;

    final sigMap = <XdrSCMapEntry>[
      XdrSCMapEntry(
        XdrSCVal.forSymbol('public_key'),
        XdrSCVal.forBytes(pubKeyBytes),
      ),
      XdrSCMapEntry(
        XdrSCVal.forSymbol('signature'),
        XdrSCVal.forBytes(result.signature),
      ),
    ];
    final signatureScVal = XdrSCVal.forVec(<XdrSCVal>[XdrSCVal.forMap(sigMap)]);

    final credentials = XdrSorobanAddressCredentials(
      Address.forAccountId(publicKey).toXdr(),
      nonce,
      XdrUint32(validUntilLedgerSeq),
      signatureScVal,
    );

    // The signed entry keeps the arm the preimage was built from; an
    // ADDRESS_V2 credential is what lets the host rebuild the address-bound
    // preimage the wallet signed.
    return XdrSorobanAuthorizationEntry(
      _delegatedCredentialsXdr(credentials, useUpgradedAuth),
      invocation,
    );
  }

  /// Wraps [credentials] in the ADDRESS_V2 arm when [useUpgradedAuth] is
  /// `true`, otherwise in the legacy ADDRESS arm.
  static XdrSorobanCredentials _delegatedCredentialsXdr(
    XdrSorobanAddressCredentials credentials,
    bool useUpgradedAuth,
  ) {
    return useUpgradedAuth
        ? XdrSorobanCredentials.forAddressV2Credentials(credentials)
        : XdrSorobanCredentials.forAddressCredentials(credentials);
  }

  /// Returns the inner [XdrSorobanAddressCredentials] for ADDRESS or
  /// ADDRESS_V2 arms, or null for SOURCE_ACCOUNT and unknown arms.
  ///
  /// ADDRESS_WITH_DELEGATES is intentionally excluded: the callers that use
  /// this helper enforce the WITH_DELEGATES restriction before calling.
  static XdrSorobanAddressCredentials? _innerAddressCredentialsXdr(
    XdrSorobanCredentials creds,
  ) {
    switch (creds.discriminant) {
      case XdrSorobanCredentialsType.SOROBAN_CREDENTIALS_ADDRESS:
        return creds.address;
      case XdrSorobanCredentialsType.SOROBAN_CREDENTIALS_ADDRESS_V2:
        return creds.addressV2;
      default:
        return null;
    }
  }

  /// Rebuilds a [XdrSorobanCredentials] wrapper preserving the original
  /// credential arm, replacing the inner credentials with [updated].
  ///
  /// Only ADDRESS and ADDRESS_V2 arms are supported; other arms throw
  /// [SmartAccountTransactionSigningFailed].
  static XdrSorobanCredentials _rebuildCredentialsXdr(
    XdrSorobanCredentials original,
    XdrSorobanAddressCredentials updated,
  ) {
    switch (original.discriminant) {
      case XdrSorobanCredentialsType.SOROBAN_CREDENTIALS_ADDRESS:
        return XdrSorobanCredentials.forAddressCredentials(updated);
      case XdrSorobanCredentialsType.SOROBAN_CREDENTIALS_ADDRESS_V2:
        return XdrSorobanCredentials.forAddressV2Credentials(updated);
      default:
        throw SmartAccountTransactionException.signingFailed(
          'Cannot rebuild credentials for arm: ${original.discriminant}',
        );
    }
  }

  /// Generates an 8-byte cryptographically-random Soroban
  /// address-credentials nonce.
  ///
  /// Delegated to [OZSecureNonce.generate] so this manager and the
  /// single-signer transaction pipeline draw nonces from the exact same
  /// generator; see [OZSecureNonce] for the implementation rationale
  /// (in particular, why the work happens through [BigInt] rather than
  /// native `int` arithmetic).
  @visibleForTesting
  XdrInt64 generateNonceForTest() => _generateNonce();

  XdrInt64 _generateNonce() => OZSecureNonce.generate();

  Future<Account> _fetchAccount(String accountId) async {
    final account = await _kit.sorobanServer.getAccount(accountId);
    if (account == null) throw ozFeePayingAccountMissing(accountId);
    return account;
  }

  XdrSCVal _addressScVal(String address) {
    if (StrKey.isValidContractId(address)) {
      return XdrSCVal.forAddress(Address.forContractId(address).toXdr());
    }
    return XdrSCVal.forAddress(Address.forAccountId(address).toXdr());
  }
}

class _AuthSignature {
  const _AuthSignature({required this.publicKey, required this.signature});
  final String publicKey;
  final Uint8List signature;
}

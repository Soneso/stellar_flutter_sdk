// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:typed_data';

import 'package:meta/meta.dart';

import '../../soroban/soroban_auth.dart';
import '../../util.dart';
import '../../xdr/xdr.dart';
import '../core/smart_account_constants.dart';
import '../core/smart_account_errors.dart';
import '../core/smart_account_utils.dart';
import '../core/web_authn_provider.dart';
import 'oz_base64url.dart';
import 'oz_builders.dart';
import 'oz_contract_error_codes.dart';
import 'oz_internal_pipeline_interfaces.dart';
import 'oz_secure_nonce.dart';
import 'oz_selected_signer.dart';
import 'oz_smart_account_builders.dart';
import 'oz_smart_account_events.dart';
import 'oz_smart_account_types.dart';
import 'oz_storage_adapter.dart';
import 'oz_submission_routing.dart';
import 'oz_transaction_operations.dart';
import 'oz_validation.dart';
import 'oz_wallet_provenance.dart';

/// Result of the [OZSignerManager.addNewPasskeySigner] end-to-end flow.
///
/// Carries the WebAuthn credential information from the registration
/// ceremony together with the on-chain transaction result produced by
/// adding the new passkey as a signer on the smart-account contract.
class OZAddPasskeySignerResult {
  /// Constructs a result wrapping the credential metadata and the
  /// matching transaction outcome.
  const OZAddPasskeySignerResult({
    required this.credentialId,
    required this.publicKey,
    required this.transactionResult,
  });

  /// Base64URL-encoded WebAuthn credential ID. Carries no padding.
  final String credentialId;

  /// Uncompressed secp256r1 public key. 65 bytes starting with `0x04`.
  final Uint8List publicKey;

  /// Transaction result from the on-chain signer addition.
  final OZTransactionResult transactionResult;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! OZAddPasskeySignerResult) return false;
    return other.credentialId == credentialId &&
        Util.constantTimeEquals(other.publicKey, publicKey) &&
        other.transactionResult == transactionResult;
  }

  @override
  int get hashCode =>
      Object.hash(credentialId, Object.hashAll(publicKey), transactionResult);

  @override
  String toString() =>
      'OZAddPasskeySignerResult(credentialId: $credentialId, '
      'publicKey: ${publicKey.length} bytes, '
      'transactionResult: $transactionResult)';
}

/// Manager for smart-account signer operations.
///
/// Provides high-level operations for adding and removing signers on a
/// smart account. Supports three signer kinds:
///
/// - WebAuthn passkeys: secp256r1 signature verification via the
///   WebAuthn verifier contract.
/// - Delegated signers: Stellar accounts or contracts that authorise via
///   the built-in Soroban `require_auth` mechanism.
/// - Ed25519 signers: traditional Ed25519 keys verified by a deployed
///   Ed25519 verifier contract.
///
/// Each context rule may carry up to 15 signers. Signers are identified
/// on-chain by their representation (address for delegated, verifier
/// plus key data for external).
///
/// Every state-changing method accepts an optional [OZSelectedSigner]
/// list. An empty list (the default) uses the single-signer path,
/// authorising through the connected passkey. A non-empty list routes
/// to [OZMultiSignerManager.submitWithMultipleSigners] for multi-signer
/// authorisation.
class OZSignerManager {
  /// Constructs a signer manager bound to the supplied kit. Marked
  /// [internal] because consumers access the manager via
  /// `kit.signerManager`.
  @internal
  OZSignerManager(this._kit);

  final OZSmartAccountKitInterface _kit;

  /// Generates 32 cryptographically secure random bytes used as a
  /// WebAuthn challenge or user-id.
  ///
  /// Routes through the shared [OZSecureNonce] helper so every CSPRNG
  /// site in the OZ stack draws from the same cached `Random.secure()`
  /// source rather than constructing a fresh secure RNG per call.
  static Uint8List _randomBytes32() => OZSecureNonce.bytes(32);

  /// Registers a new WebAuthn passkey and adds it as a signer to a
  /// context rule.
  ///
  /// Needs a wallet connected with a passkey whose record holds this
  /// device's approval of the connected wallet; the check, and that
  /// [contextRuleId] exists, come before the registration ceremony. The
  /// registered key is validated as `createWallet` validates it.
  ///
  /// The new passkey's record is stored with status `pending`, the rule ID
  /// and the wallet's birth WASM hash, then the transaction hash once known.
  /// When the transaction's outcome is known, the rule is read: a passkey it
  /// holds makes the record approved, also after a failed transaction; a
  /// missing one leaves it `pending` after a successful transaction and
  /// makes it `failed` after a failed one. A refused or unsent transaction
  /// makes the record `failed`, and an unknown outcome leaves it `pending`;
  /// [OZCredentialManager.sync] or a connect approves it once the signer
  /// shows. A `failed` record is retried with [addPasskey].
  ///
  /// Parameters:
  ///
  /// - [contextRuleId]: on-chain id of the context rule the signer is added to.
  /// - [userName]: display name shown in the platform passkey prompt.
  /// - [selectedSigners]: empty routes the single-signer passkey path;
  ///   non-empty routes the multi-signer pipeline.
  /// - [forceMethod]: overrides direct-vs-relayer submission.
  /// - [resolveContextRuleIds]: optional per-entry callback that supplies
  ///   the context rule IDs.
  ///
  /// Throws [SmartAccountWalletNotConnected] when no wallet is connected,
  /// [SmartAccountInvalidInput] on a connection without passkey or when
  /// [contextRuleId] does not exist, [SmartAccountWalletOwnershipUnverified]
  /// when this device holds no approval of the connected passkey for the
  /// wallet, [WebAuthnNotSupported] when no WebAuthn provider is configured,
  /// [WebAuthnCancelled] when the registration prompt is dismissed,
  /// [SmartAccountCredentialAlreadyExists] when the registered passkey has
  /// an approved record, and [SmartAccountException] for downstream storage
  /// or on-chain failures, a failed rule read after the transaction
  /// included. Provider [WebAuthnException]s pass through unchanged; other
  /// registration failures throw [WebAuthnRegistrationFailed].
  ///
  /// Throws [SmartAccountTransactionSubmissionFailed] when a sign-only
  /// deployer would source the transaction; see "Fee sponsoring" in
  /// [OZTransactionOperations]. On the RPC route this comes before the
  /// registration; in relayer Mode 2 it comes before the signing pass, after
  /// the registration.
  Future<OZAddPasskeySignerResult> addNewPasskeySigner({
    required int contextRuleId,
    required String userName,
    List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
    OZSubmissionMethod? forceMethod,
    OZResolveContextRuleIds? resolveContextRuleIds,
  }) async {
    final connectedRecord = await _requireApprovedConnection(
      'addNewPasskeySigner',
      headlessHint:
          ' On a connection without passkey, addPasskey adds a passkey '
          'without a record.',
      ownershipHint:
          ' Connect with an approved passkey, or confirm the connected one '
          'with confirmPasskeySigner.',
    );
    final contractId = connectedRecord.contractId!;

    final webauthnProvider = _kit.config.webauthnProvider;
    if (webauthnProvider == null) {
      throw WebAuthnException.notSupported(
        details:
            'No WebAuthnProvider configured. Set webauthnProvider '
            'in config before calling addNewPasskeySigner().',
      );
    }

    await ozValidateSigningInput(_kit, selectedSigners);
    await ozRefuseDeployerEnvelopeSource(_kit, forceMethod);
    await _requireContextRule(contextRuleId, contractId);

    final challengeData = _randomBytes32();
    final userIdData = _randomBytes32();

    final WebAuthnRegistrationResult registrationResult;
    try {
      registrationResult = await webauthnProvider.register(
        challenge: challengeData,
        userId: userIdData,
        userName: userName,
      );
    } catch (e) {
      if (e is WebAuthnException) rethrow;
      throw WebAuthnException.registrationFailed(e.toString(), cause: e);
    }

    final credentialIdBytes = registrationResult.credentialId;
    final publicKey = SmartAccountUtils.extractPublicKeyFromRegistration(
      publicKey: registrationResult.publicKey,
      attestationObject: registrationResult.attestationObject,
    );
    final keyData = ozWebAuthnKeyData(publicKey, credentialIdBytes);
    final credentialId = ozBase64UrlEncode(credentialIdBytes);

    final existing = await _credentialManager.getCredential(credentialId);
    if (existing != null && ozIsApproved(existing)) {
      throw SmartAccountCredentialException.alreadyExists(credentialId);
    }
    final marker = OZStoredCredential(
      credentialId: credentialId,
      publicKey: publicKey,
      contractId: contractId,
      deploymentStatus: OZCredentialDeploymentStatus.pending,
      contextRuleId: contextRuleId,
      birthWasmHash: connectedRecord.birthWasmHash,
      transports: registrationResult.transports,
      deviceType: registrationResult.deviceType,
      backedUp: registrationResult.backedUp,
    );
    await _credentialManager.saveRecord(marker);

    _kit.events.emit(OZSmartAccountEventCredentialCreated(credential: marker));

    OZSubmissionOutcome? outcome;
    final OZTransactionResult transactionResult;
    try {
      transactionResult = await _addSigner(
        contextRuleId: contextRuleId,
        signer: OZExternalSigner(_kit.config.webauthnVerifierAddress, keyData),
        selectedSigners: selectedSigners,
        forceMethod: forceMethod,
        resolveContextRuleIds: resolveContextRuleIds,
        onSubmitted: (hash) => _updateAddition(
          credentialId,
          (record) => record.copyWith(
            deploymentTransactionHash: hash,
            setDeploymentTransactionHash: true,
          ),
        ),
        onOutcome: (reported) => outcome = reported,
      );
    } on Exception catch (e) {
      // Without an outcome the transaction never left the device.
      if (outcome == null) {
        await _markAdditionFailed(
          credentialId,
          e is SmartAccountException ? e.message : e.toString(),
        );
      }
      rethrow;
    }

    switch (outcome!) {
      case OZSubmissionNotSent(:final error):
        await _markAdditionFailed(credentialId, error.message);
      case OZSubmissionUncertain():
        break;
      case final OZSubmissionKnown known:
        await _settleKnownAddition(
          known,
          contractId: contractId,
          contextRuleId: contextRuleId,
          publicKey: publicKey,
          credentialId: credentialIdBytes,
        );
    }

    return OZAddPasskeySignerResult(
      credentialId: credentialId,
      publicKey: publicKey,
      transactionResult: transactionResult,
    );
  }

  /// Confirms on this device a passkey that is already a signer of the
  /// connected wallet, for example one added on another device, and
  /// returns its approved record. No transaction is sent.
  ///
  /// Needs a wallet connected with a passkey whose record holds this
  /// device's approval of the connected wallet. Reads rule [contextRuleId]
  /// when given, otherwise every rule below `maxContextRuleScanId`. The
  /// External signers whose key data ends with the credential ID must be
  /// one signer of the configured WebAuthn verifier, held exactly once by an
  /// unexpired rule; the lowest such rule ID is stored. A fresh assertion of
  /// the passkey is then verified against that signer's key, and the record
  /// is saved with status `deployed`, the rule ID, the signer's key and the
  /// wallet's birth WASM hash. It replaces any record of the passkey, also
  /// one for another wallet.
  ///
  /// Throws [SmartAccountWalletNotConnected] when no wallet is connected,
  /// [SmartAccountInvalidInput] for an invalid [credentialId], on a
  /// connection without passkey, for the passkey of the wallet's birth
  /// signer, for several signers with this credential ID and for a signer of
  /// another verifier, [SmartAccountWalletOwnershipUnverified] when this
  /// device holds no approval of the connected passkey for the wallet or
  /// the verifier refuses the assertion, [WebAuthnNotSupported] when no
  /// WebAuthn provider is configured, and [SmartAccountSignerNotFound] when
  /// no unexpired rule holds the passkey; that error names
  /// `maxContextRuleScanId` when the wallet holds more rules than the scan
  /// read.
  Future<OZStoredCredential> confirmPasskeySigner({
    required String credentialId,
    int? contextRuleId,
  }) async {
    final canonicalId = ozCanonicalCredentialId(credentialId);
    final connectedRecord = await _requireApprovedConnection(
      'confirmPasskeySigner',
    );
    final contractId = connectedRecord.contractId!;
    if (_kit.config.webauthnProvider == null) {
      throw WebAuthnException.notSupported(
        details:
            'No WebAuthnProvider configured. Set webauthnProvider '
            'in config before calling confirmPasskeySigner().',
      );
    }
    final credentialIdBytes = ozBase64UrlDecode(canonicalId);
    final provenance = OZWalletProvenance(_kit);
    if ((await provenance.derivedAddresses(
      credentialIdBytes,
    )).contains(contractId)) {
      throw SmartAccountValidationException.invalidInput(
        'credentialId',
        'Passkey $canonicalId is the birth signer of wallet $contractId; '
            'a connect approves it.',
      );
    }

    final rules = await _rulesToConfirm(contextRuleId);
    final found = _signerWithCredential(rules, credentialIdBytes, contractId);
    final ruleId = found == null
        ? null
        : await _lowestLiveRule(
            provenance,
            rules,
            found,
            contractId,
            credentialIdBytes,
          );
    if (found == null || ruleId == null) {
      throw await _confirmationSignerNotFound(
        canonicalId,
        contractId,
        rulesRead: contextRuleId == null ? rules.length : null,
      );
    }
    final publicKey = found.publicKey;
    final existing = await _credentialManager.getCredential(canonicalId);
    final assertion = await provenance.requestAssertion(
      credentialIdBytes,
      transports: existing?.transports,
    );
    await provenance.verifyAssertion(
      contractId: contractId,
      challenge: assertion.challenge,
      publicKey: publicKey,
      credentialId: credentialIdBytes,
      signature: ozWebAuthnSignature(assertion.result),
    );

    final confirmed =
        (existing ??
                OZStoredCredential(
                  credentialId: canonicalId,
                  publicKey: publicKey,
                ))
            .copyWith(
              credentialId: canonicalId,
              publicKey: publicKey,
              contractId: contractId,
              setContractId: true,
              deploymentStatus: OZCredentialDeploymentStatus.deployed,
              contextRuleId: ruleId,
              setContextRuleId: true,
              birthWasmHash: connectedRecord.birthWasmHash,
              setBirthWasmHash: true,
              isPrimary: false,
              deploymentError: null,
              setDeploymentError: true,
              deploymentTransactionHash: null,
              setDeploymentTransactionHash: true,
            );
    await _credentialManager.saveRecord(confirmed);
    return confirmed;
  }

  OZWalletCredentialManagerInterface get _credentialManager =>
      _kit.credentialManager as OZWalletCredentialManagerInterface;

  /// Adds a WebAuthn passkey signer to [contextRuleId].
  ///
  /// Validates that [publicKey] is exactly 65 bytes, starts with the
  /// uncompressed-prefix byte `0x04`, and that [credentialId] is
  /// non-empty. Constructs an [OZExternalSigner] for WebAuthn and
  /// delegates to the private [_addSigner] helper.
  ///
  /// Parameters:
  ///
  /// - [contextRuleId]: on-chain id of the context rule the signer is added to.
  /// - [publicKey]: 65-byte uncompressed secp256r1 public key, prefixed with
  ///   `0x04`.
  /// - [credentialId]: WebAuthn credential id bytes returned by the
  ///   registration ceremony.
  /// - [selectedSigners]: empty routes the single-signer passkey path;
  ///   non-empty routes the multi-signer pipeline.
  /// - [forceMethod]: overrides direct-vs-relayer submission.
  /// - [resolveContextRuleIds]: optional per-entry callback that supplies
  ///   the context rule IDs.
  ///
  /// ```dart
  /// await kit.signerManager.addPasskey(
  ///   contextRuleId: 0,
  ///   publicKey: registration.publicKey, // 65 bytes, 0x04-prefixed
  ///   credentialId: registration.credentialId,
  /// );
  /// ```
  ///
  /// Throws [SmartAccountInvalidInput] on validation failure and propagates any
  /// transaction failures from the signing pipeline.
  ///
  /// Throws [SmartAccountTransactionSubmissionFailed] when a sign-only
  /// deployer would source the transaction; see "Fee sponsoring" in
  /// [OZTransactionOperations].
  Future<OZTransactionResult> addPasskey({
    required int contextRuleId,
    required Uint8List publicKey,
    required Uint8List credentialId,
    List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
    OZSubmissionMethod? forceMethod,
    OZResolveContextRuleIds? resolveContextRuleIds,
  }) async {
    await _kit.requireConnected();

    if (publicKey.length != SmartAccountConstants.secp256r1PublicKeySize) {
      throw SmartAccountValidationException.invalidInput(
        'publicKey',
        'Public key must be ${SmartAccountConstants.secp256r1PublicKeySize} '
            'bytes, got: ${publicKey.length}',
      );
    }

    if (publicKey[0] != SmartAccountConstants.uncompressedPubkeyPrefix) {
      throw SmartAccountValidationException.invalidInput(
        'publicKey',
        'Public key must start with 0x04 (uncompressed format), '
            'got: 0x${publicKey[0].toRadixString(16).padLeft(2, '0')}',
      );
    }

    if (credentialId.isEmpty) {
      throw SmartAccountValidationException.invalidInput(
        'credentialId',
        'Credential ID cannot be empty',
      );
    }

    final signer = OZExternalSigner.webAuthn(
      verifierAddress: _kit.config.webauthnVerifierAddress,
      publicKey: publicKey,
      credentialId: credentialId,
    );

    return _addSigner(
      contextRuleId: contextRuleId,
      signer: signer,
      selectedSigners: selectedSigners,
      forceMethod: forceMethod,
      resolveContextRuleIds: resolveContextRuleIds,
    );
  }

  /// Adds a delegated signer to [contextRuleId].
  ///
  /// Builds an [OZDelegatedSigner] for [address] and delegates to
  /// [_addSigner]. The address must be a Stellar account (G-address) other
  /// than the shared default deployer, whose secret derives from a public
  /// string. A contract address, the wallet included, is refused, because a
  /// contract delegate can let anyone authorize the account
  /// (GHSA-jpg9-m7w4-c7wc).
  ///
  /// Parameters:
  ///
  /// - [contextRuleId]: on-chain id of the context rule the signer is added to.
  /// - [address]: the Stellar account address (G-address) of the signer.
  /// - [selectedSigners]: empty routes the single-signer passkey path;
  ///   non-empty routes the multi-signer pipeline.
  /// - [forceMethod]: overrides direct-vs-relayer submission.
  /// - [resolveContextRuleIds]: optional per-entry callback that supplies
  ///   the context rule IDs.
  ///
  /// Throws [SmartAccountInvalidInput] when [address] is the shared default
  /// deployer or the wallet itself, and [SmartAccountInvalidAddress] when it
  /// is any other address that is not a G-address.
  ///
  /// Throws [SmartAccountTransactionSubmissionFailed] when a sign-only
  /// deployer would source the transaction; see "Fee sponsoring" in
  /// [OZTransactionOperations].
  Future<OZTransactionResult> addDelegated({
    required int contextRuleId,
    required String address,
    List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
    OZSubmissionMethod? forceMethod,
    OZResolveContextRuleIds? resolveContextRuleIds,
  }) async {
    await _kit.requireConnected();

    final signer = OZDelegatedSigner(address);

    return _addSigner(
      contextRuleId: contextRuleId,
      signer: signer,
      selectedSigners: selectedSigners,
      forceMethod: forceMethod,
      resolveContextRuleIds: resolveContextRuleIds,
    );
  }

  /// Adds an Ed25519 signer to [contextRuleId].
  ///
  /// Constructs an [OZExternalSigner] via the Ed25519 factory
  /// (validation happens in the factory) and delegates to [_addSigner].
  ///
  /// Parameters:
  ///
  /// - [contextRuleId]: on-chain id of the context rule the signer is added to.
  /// - [verifierAddress]: Ed25519 verifier contract C-address.
  /// - [publicKey]: 32-byte Ed25519 public key.
  /// - [selectedSigners]: empty routes the single-signer passkey path;
  ///   non-empty routes the multi-signer pipeline.
  /// - [forceMethod]: overrides direct-vs-relayer submission.
  /// - [resolveContextRuleIds]: optional per-entry callback that supplies
  ///   the context rule IDs.
  ///
  /// Throws [SmartAccountTransactionSubmissionFailed] when a sign-only
  /// deployer would source the transaction; see "Fee sponsoring" in
  /// [OZTransactionOperations].
  Future<OZTransactionResult> addEd25519({
    required int contextRuleId,
    required String verifierAddress,
    required Uint8List publicKey,
    List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
    OZSubmissionMethod? forceMethod,
    OZResolveContextRuleIds? resolveContextRuleIds,
  }) async {
    await _kit.requireConnected();

    final signer = OZExternalSigner.ed25519(
      verifierAddress: verifierAddress,
      publicKey: publicKey,
    );

    return _addSigner(
      contextRuleId: contextRuleId,
      signer: signer,
      selectedSigners: selectedSigners,
      forceMethod: forceMethod,
      resolveContextRuleIds: resolveContextRuleIds,
    );
  }

  /// Removes a signer from [contextRuleId] by its on-chain ID.
  ///
  /// Builds a `remove_signer(context_rule_id, signer_id)` invocation and
  /// routes through the single-signer or multi-signer path depending
  /// on whether [selectedSigners] is empty.
  ///
  /// IMPORTANT: the contract rejects removing the last signer from a
  /// rule that has no policies. Callers must ensure either at least
  /// one signer remains or that policies provide an authorisation path.
  ///
  /// Parameters:
  ///
  /// - [contextRuleId]: on-chain id of the context rule the signer is on.
  /// - [signerId]: on-chain id of the signer on the rule.
  /// - [selectedSigners]: empty routes the single-signer passkey path;
  ///   non-empty routes the multi-signer pipeline.
  /// - [forceMethod]: overrides direct-vs-relayer submission.
  /// - [resolveContextRuleIds]: optional per-entry callback that supplies
  ///   the context rule IDs.
  ///
  /// Throws [SmartAccountTransactionSubmissionFailed] when a sign-only
  /// deployer would source the transaction; see "Fee sponsoring" in
  /// [OZTransactionOperations].
  Future<OZTransactionResult> removeSigner({
    required int contextRuleId,
    required int signerId,
    List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
    OZSubmissionMethod? forceMethod,
    OZResolveContextRuleIds? resolveContextRuleIds,
  }) async {
    final connected = await _kit.requireConnected();

    final functionArgs = <XdrSCVal>[
      XdrSCVal.forU32(contextRuleId),
      XdrSCVal.forU32(signerId),
    ];

    final hostFunction = XdrHostFunction.forInvokingContractWithArgs(
      XdrInvokeContractArgs(
        Address.forContractId(connected.contractId).toXdr(),
        'remove_signer',
        functionArgs,
      ),
    );

    return ozRouteSubmission(
      _kit as OZSmartAccountWalletKitInterface,
      hostFunction,
      selectedSigners,
      forceMethod,
      resolveContextRuleIds,
      mutationIntent: OZMutationIntent.admin,
    );
  }

  /// Removes a signer from [contextRuleId] by matching the [signer]
  /// value.
  ///
  /// Fetches the target rule (single RPC), parses it, finds the
  /// matching signer index by [OZSmartAccountBuilders.signersEqual],
  /// and delegates to the ID-based [removeSigner] overload.
  ///
  /// The `BySigner` suffix distinguishes this from the ID-based
  /// [removeSigner] form (Dart has no overload-by-parameter-type).
  ///
  /// Parameters:
  ///
  /// - [contextRuleId]: on-chain id of the context rule the signer is on.
  /// - [signer]: the [OZSmartAccountSigner] to remove; matched against the
  ///   rule's signers.
  /// - [selectedSigners]: empty routes the single-signer passkey path;
  ///   non-empty routes the multi-signer pipeline.
  /// - [forceMethod]: overrides direct-vs-relayer submission.
  /// - [resolveContextRuleIds]: optional per-entry callback that supplies
  ///   the context rule IDs.
  ///
  /// Throws [SmartAccountInvalidInput] when the signer is not found on the rule or
  /// when the parsed `signerIds` list is shorter than `signers`.
  ///
  /// Throws [SmartAccountTransactionSubmissionFailed] when a sign-only
  /// deployer would source the transaction; see "Fee sponsoring" in
  /// [OZTransactionOperations].
  Future<OZTransactionResult> removeSignerBySigner({
    required int contextRuleId,
    required OZSmartAccountSigner signer,
    List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
    OZSubmissionMethod? forceMethod,
    OZResolveContextRuleIds? resolveContextRuleIds,
  }) async {
    await ozValidateSigningInput(_kit, selectedSigners);
    await ozRefuseDeployerEnvelopeSource(_kit, forceMethod);

    final ruleScVal = await _kit.contextRuleManager.getContextRule(
      contextRuleId,
    );
    final rule = _kit.contextRuleManager.parseContextRule(ruleScVal);

    var signerIndex = -1;
    for (var i = 0; i < rule.signers.length; i++) {
      if (OZSmartAccountBuilders.signersEqual(rule.signers[i], signer)) {
        signerIndex = i;
        break;
      }
    }

    if (signerIndex == -1) {
      throw SmartAccountValidationException.invalidInput(
        'signer',
        'Signer not found on context rule $contextRuleId',
      );
    }

    if (signerIndex >= rule.signerIds.length) {
      throw SmartAccountValidationException.invalidInput(
        'signer',
        'Signer found at index $signerIndex but signerIds has only '
            '${rule.signerIds.length} entries',
      );
    }

    return removeSigner(
      contextRuleId: contextRuleId,
      signerId: rule.signerIds[signerIndex],
      selectedSigners: selectedSigners,
      forceMethod: forceMethod,
      resolveContextRuleIds: resolveContextRuleIds,
    );
  }

  // -------------------------------------------------------------------------
  // Private helpers
  // -------------------------------------------------------------------------

  Future<OZTransactionResult> _addSigner({
    required int contextRuleId,
    required OZSmartAccountSigner signer,
    required List<OZSelectedSigner> selectedSigners,
    required OZSubmissionMethod? forceMethod,
    required OZResolveContextRuleIds? resolveContextRuleIds,
    FutureOr<void> Function(String hash)? onSubmitted,
    void Function(OZSubmissionOutcome outcome)? onOutcome,
  }) async {
    final connected = await _kit.requireConnected();

    await requireValidSigners(<OZSmartAccountSigner>[
      signer,
    ], connected.contractId);

    final signerScVal = signer.toScVal();

    final functionArgs = <XdrSCVal>[
      XdrSCVal.forU32(contextRuleId),
      signerScVal,
    ];

    final hostFunction = XdrHostFunction.forInvokingContractWithArgs(
      XdrInvokeContractArgs(
        Address.forContractId(connected.contractId).toXdr(),
        'add_signer',
        functionArgs,
      ),
    );

    return ozRouteSubmission(
      _kit as OZSmartAccountWalletKitInterface,
      hostFunction,
      selectedSigners,
      forceMethod,
      resolveContextRuleIds,
      mutationIntent: OZMutationIntent.admin,
      onSubmitted: onSubmitted,
      onOutcome: onOutcome,
    );
  }

  /// Returns the record of the connected passkey, which must hold this
  /// device's approval of the connected wallet, for a call of [method].
  /// [headlessHint] and [ownershipHint] end the messages of the refusals.
  Future<OZStoredCredential> _requireApprovedConnection(
    String method, {
    String headlessHint = '',
    String ownershipHint = '',
  }) async {
    final connected = await _kit.requireConnected();
    final credentialId = connected.credentialId;
    if (credentialId == null) {
      throw SmartAccountValidationException.invalidInput(
        'credentialId',
        '$method needs a wallet connected with a passkey.$headlessHint',
      );
    }
    final record = await _credentialManager.getCredential(credentialId);
    if (record == null ||
        !ozIsApproved(record) ||
        record.contractId != connected.contractId) {
      throw SmartAccountWalletException.ownershipUnverified(
        contractId: connected.contractId,
        credentialId: credentialId,
        details:
            'This device holds no approval of the connected passkey '
            '$credentialId for wallet ${connected.contractId}.$ownershipHint',
      );
    }
    return record;
  }

  /// Requires context rule [ruleId] to exist on wallet [contractId].
  Future<void> _requireContextRule(int ruleId, String contractId) async {
    try {
      await _kit.contextRuleManager.getContextRule(ruleId);
    } on SmartAccountTransactionSimulationFailed catch (e) {
      if (e.reportedContractError?.code !=
          OZContractErrorCodes.contextRuleNotFound) {
        rethrow;
      }
      throw SmartAccountValidationException.invalidInput(
        'contextRuleId',
        'Context rule $ruleId does not exist on wallet $contractId',
      );
    }
  }

  /// Settles the record of the passkey [credentialId] added to rule
  /// [contextRuleId] of wallet [contractId] by the applied transaction
  /// [known]: approved when the rule holds the passkey, `failed` when it
  /// does not and the transaction failed.
  Future<void> _settleKnownAddition(
    OZSubmissionKnown known, {
    required String contractId,
    required int contextRuleId,
    required Uint8List publicKey,
    required Uint8List credentialId,
  }) async {
    final holds = await OZWalletProvenance(_kit).holdsLiveRule(
      contractId: contractId,
      ruleId: contextRuleId,
      publicKey: publicKey,
      credentialId: credentialId,
    );
    final id = ozBase64UrlEncode(credentialId);
    if (holds) {
      await _updateAddition(id, ozApprovedAddition);
    } else if (!known.successful) {
      await _markAdditionFailed(
        id,
        'The transaction ${known.hash} that adds the passkey failed.',
      );
    }
  }

  /// Marks the addition record of [credentialId] failed with [error].
  Future<void> _markAdditionFailed(String credentialId, String error) =>
      _updateAddition(
        credentialId,
        (record) => record.copyWith(
          deploymentStatus: OZCredentialDeploymentStatus.failed,
          deploymentError: error,
          setDeploymentError: true,
        ),
      );

  /// Rewrites the addition record of [credentialId] with [change]. Best
  /// effort, so the outcome of the addition reaches the caller.
  Future<void> _updateAddition(
    String credentialId,
    OZStoredCredential Function(OZStoredCredential record) change,
  ) async {
    try {
      final record = await _credentialManager.getCredential(credentialId);
      if (record != null) await _credentialManager.saveRecord(change(record));
    } on Exception {
      // The record keeps its last state; sync settles it later.
    }
  }

  /// Reads rule [contextRuleId] of the connected wallet when given,
  /// otherwise every rule below the scan ceiling. A rule that does not
  /// exist gives none.
  Future<List<OZParsedContextRule>> _rulesToConfirm(int? contextRuleId) async {
    final rules = _kit.contextRuleManager;
    if (contextRuleId == null) return rules.listContextRules();
    try {
      return [
        rules.parseContextRule(await rules.getContextRule(contextRuleId)),
      ];
    } on SmartAccountTransactionSimulationFailed catch (e) {
      if (e.reportedContractError?.code !=
          OZContractErrorCodes.contextRuleNotFound) {
        rethrow;
      }
      return const <OZParsedContextRule>[];
    }
  }

  /// Returns the one External signer in [rules] whose key data ends with
  /// [credentialId], with its public key, or `null` when there is none.
  ///
  /// Throws [SmartAccountInvalidInput] for several such signers, for a key
  /// that is no P-256 point and for a signer of another verifier than the
  /// configured WebAuthn verifier.
  ({OZExternalSigner signer, Uint8List publicKey})? _signerWithCredential(
    List<OZParsedContextRule> rules,
    Uint8List credentialId,
    String contractId,
  ) {
    final signers = <OZExternalSigner>[];
    for (final signer
        in rules.expand((rule) => rule.signers).whereType<OZExternalSigner>()) {
      final signerCredentialId =
          OZSmartAccountBuilders.getCredentialIdFromSigner(signer);
      if (signerCredentialId != null &&
          Util.constantTimeEquals(signerCredentialId, credentialId) &&
          !signers.any(
            (known) => OZSmartAccountBuilders.signersEqual(known, signer),
          )) {
        signers.add(signer);
      }
    }
    if (signers.isEmpty) return null;
    final id = ozBase64UrlEncode(credentialId);
    if (signers.length > 1) {
      throw SmartAccountValidationException.invalidInput(
        'credentialId',
        'Wallet $contractId holds ${signers.length} distinct signers with '
            'credential ID $id.',
      );
    }
    final signer = signers.single;
    final publicKey = OZSmartAccountBuilders.getPublicKeyFromSigner(signer)!;
    ozWebAuthnKeyData(publicKey, credentialId);
    if (signer.verifierAddress != _kit.config.webauthnVerifierAddress) {
      throw SmartAccountValidationException.invalidInput(
        'credentialId',
        'The signer with credential ID $id on wallet $contractId uses the '
            'verifier ${signer.verifierAddress}, not the configured WebAuthn '
            'verifier.',
      );
    }
    return (signer: signer, publicKey: publicKey);
  }

  /// Returns the lowest ID of the rules in [rules] that hold [found] and,
  /// read again, are unexpired and hold it exactly once; `null` when none
  /// does.
  Future<int?> _lowestLiveRule(
    OZWalletProvenance provenance,
    List<OZParsedContextRule> rules,
    ({OZExternalSigner signer, Uint8List publicKey}) found,
    String contractId,
    Uint8List credentialId,
  ) async {
    final holders =
        rules
            .where(
              (rule) => rule.signers.any(
                (s) => OZSmartAccountBuilders.signersEqual(s, found.signer),
              ),
            )
            .map((rule) => rule.id)
            .toList()
          ..sort();
    for (final id in holders) {
      if (await provenance.holdsLiveRule(
        contractId: contractId,
        ruleId: id,
        publicKey: found.publicKey,
        credentialId: credentialId,
      )) {
        return id;
      }
    }
    return null;
  }

  /// The error for a passkey [credentialId] that no unexpired rule of
  /// wallet [contractId] holds exactly once. [rulesRead], the number of
  /// rules a scan read, names the scan bound when the wallet holds more.
  Future<SmartAccountSignerNotFound> _confirmationSignerNotFound(
    String credentialId,
    String contractId, {
    required int? rulesRead,
  }) async {
    if (rulesRead != null &&
        await _kit.contextRuleManager.getContextRulesCount() > rulesRead) {
      return SmartAccountSignerException.notFound(
        '$credentialId: no unexpired context rule below '
        'maxContextRuleScanId (${_kit.config.maxContextRuleScanId}) holds it '
        'exactly once, and wallet $contractId holds more rules. Raise '
        'maxContextRuleScanId or name the rule.',
      );
    }
    return SmartAccountSignerException.notFound(
      '$credentialId: no unexpired context rule of wallet $contractId holds '
      'it exactly once.',
    );
  }
}

// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:typed_data';

import 'package:meta/meta.dart';

import '../../soroban/soroban_auth.dart';
import '../../util.dart';
import '../../xdr/xdr.dart';
import '../core/smart_account_constants.dart';
import '../core/smart_account_errors.dart';
import '../core/web_authn_provider.dart';
import 'oz_base64url.dart';
import 'oz_internal_pipeline_interfaces.dart';
import 'oz_secure_nonce.dart';
import 'oz_selected_signer.dart';
import 'oz_smart_account_builders.dart';
import 'oz_smart_account_events.dart';
import 'oz_smart_account_types.dart';
import 'oz_submission_routing.dart';
import 'oz_transaction_operations.dart';
import 'oz_validation.dart';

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
  /// Triggers the platform WebAuthn registration ceremony, persists the
  /// credential locally, and adds the passkey signer on-chain via
  /// [addPasskey].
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
  /// Throws [WebAuthnNotSupported] when no WebAuthn provider is configured,
  /// [SmartAccountWalletNotConnected] when no wallet is connected,
  /// [WebAuthnCancelled] when the registration prompt is dismissed, and
  /// [SmartAccountException] for downstream storage or on-chain failures.
  /// Provider [WebAuthnException]s pass through unchanged; other registration
  /// failures throw [WebAuthnRegistrationFailed].
  ///
  /// Throws [SmartAccountTransactionSubmissionFailed] when the shared default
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
    final connected = await _kit.requireConnected();

    final webauthnProvider = _kit.config.webauthnProvider;
    if (webauthnProvider == null) {
      throw WebAuthnException.notSupported(
        details:
            'No WebAuthnProvider configured. Set webauthnProvider '
            'in config before calling addNewPasskeySigner().',
      );
    }

    await ozValidateSigningInput(_kit, selectedSigners);
    await ozRefuseSharedDeployerSource(_kit, forceMethod);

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

    final credentialIdBase64url = ozBase64UrlEncode(
      registrationResult.credentialId,
    );

    final credential = await _credentialManager.createPendingCredential(
      credentialId: credentialIdBase64url,
      publicKey: registrationResult.publicKey,
      contractId: connected.contractId,
      transports: registrationResult.transports,
      deviceType: registrationResult.deviceType,
      backedUp: registrationResult.backedUp,
    );

    _kit.events.emit(
      OZSmartAccountEventCredentialCreated(credential: credential),
    );

    final transactionResult = await addPasskey(
      contextRuleId: contextRuleId,
      publicKey: registrationResult.publicKey,
      credentialId: registrationResult.credentialId,
      selectedSigners: selectedSigners,
      forceMethod: forceMethod,
      resolveContextRuleIds: resolveContextRuleIds,
    );

    return OZAddPasskeySignerResult(
      credentialId: credentialIdBase64url,
      publicKey: registrationResult.publicKey,
      transactionResult: transactionResult,
    );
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
  /// Throws [SmartAccountTransactionSubmissionFailed] when the shared default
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
  /// Throws [SmartAccountTransactionSubmissionFailed] when the shared default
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
  /// Throws [SmartAccountTransactionSubmissionFailed] when the shared default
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
  /// Throws [SmartAccountTransactionSubmissionFailed] when the shared default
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
  /// Throws [SmartAccountTransactionSubmissionFailed] when the shared default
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
    await ozRefuseSharedDeployerSource(_kit, forceMethod);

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
    );
  }
}

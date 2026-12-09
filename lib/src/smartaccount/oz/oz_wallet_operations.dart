// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:dio/dio.dart' as dio;
import 'package:meta/meta.dart';

import '../../account.dart';
import '../../invoke_host_function_operation.dart';
import '../../key_pair.dart';
import '../../memo.dart';
import '../../muxed_account.dart';
import '../../network.dart';
import '../../soroban/contract_address_guard.dart';
import '../../soroban/soroban_auth.dart';
import '../../soroban/soroban_server.dart';
import '../../transaction.dart';
import '../../util.dart';
import '../../xdr/xdr.dart';
import '../core/allow_credential.dart';
import '../core/smart_account_errors.dart';
import '../core/smart_account_utils.dart';
import '../core/web_authn_provider.dart';
import 'oz_auth_digest_scheme.dart';
import 'oz_base64url.dart';
import 'oz_cancellation.dart';
import 'oz_constants.dart';
import 'oz_internal_pipeline_interfaces.dart';
import 'oz_policy_manager.dart';
import 'oz_relayer_client.dart';
import 'oz_secure_nonce.dart';
import 'oz_smart_account_config.dart';
import 'oz_smart_account_events.dart';
import 'oz_smart_account_signatures.dart';
import 'oz_smart_account_types.dart';
import 'oz_storage_adapter.dart';
import 'oz_submission_routing.dart';
import 'oz_transaction_operations.dart';
import 'oz_transaction_timeout.dart';
import 'oz_validation.dart';

typedef _DeployBuild = ({
  Transaction? transaction,
  _DeployAuthorization? relayerPayload,
  XdrCreateContractArgsV2 creationArgs,
});

typedef _DeployAuthorization = ({
  XdrHostFunction func,
  XdrSorobanAuthorizationEntry auth,
});

OZRelayerDeploymentPayload? _encodeDeploymentPayload(
  _DeployAuthorization? payload,
) => payload == null
    ? null
    : OZRelayerDeploymentPayload(
        func: payload.func.toBase64EncodedXdrString(),
        auth: [payload.auth.toBase64EncodedXdrString()],
      );

// Public result types

/// Signed deployment authorization for submission through a relayer.
class OZRelayerDeploymentPayload {
  /// Constructs a payload containing a host function and its signed auth entries.
  OZRelayerDeploymentPayload({required this.func, required List<String> auth})
    : auth = List.unmodifiable(auth);

  /// Base64-encoded host function XDR.
  final String func;

  /// Base64-encoded authorization entry XDRs.
  final List<String> auth;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is OZRelayerDeploymentPayload &&
          func == other.func &&
          const ListEquality<String>().equals(auth, other.auth);

  @override
  int get hashCode =>
      Object.hash(func, const ListEquality<String>().hash(auth));
}

/// Result of a wallet creation operation.
///
/// Exactly one deployment carrier is populated: [signedTransactionXdr] for
/// a deployer with a secret or [relayerPayload] for the shared default
/// deployer or a `deployerSigner`.
/// The carrier is built also when `autoSubmit` is false.
class OZCreateWalletResult {
  /// Constructs a wallet-creation result.
  const OZCreateWalletResult({
    required this.credentialId,
    required this.contractId,
    required this.publicKey,
    this.signedTransactionXdr,
    this.relayerPayload,
    this.fundResult,
    this.transactionHash,
    this.nickname,
  }) : assert((signedTransactionXdr == null) != (relayerPayload == null));

  /// Base64URL-encoded WebAuthn credential ID (no padding).
  final String credentialId;

  /// Smart account contract address (C-address).
  final String contractId;

  /// Uncompressed secp256r1 public key (65 bytes starting with `0x04`).
  final Uint8List publicKey;

  /// Base64-encoded signed deploy envelope for a deployer with a secret.
  final String? signedTransactionXdr;

  /// Signed authorization payload for the shared default deployer or a
  /// `deployerSigner`.
  final OZRelayerDeploymentPayload? relayerPayload;

  /// Funding outcome when automatic funding follows a confirmed deployment.
  final OZFundWalletResult? fundResult;

  /// Transaction hash when the wallet was auto-submitted, `null` otherwise.
  final String? transactionHash;

  /// User display name supplied at wallet-creation time.
  final String? nickname;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! OZCreateWalletResult) return false;
    return credentialId == other.credentialId &&
        contractId == other.contractId &&
        Util.constantTimeEquals(publicKey, other.publicKey) &&
        signedTransactionXdr == other.signedTransactionXdr &&
        relayerPayload == other.relayerPayload &&
        fundResult == other.fundResult &&
        transactionHash == other.transactionHash &&
        nickname == other.nickname;
  }

  @override
  int get hashCode {
    var result = credentialId.hashCode;
    result = 31 * result + contractId.hashCode;
    result = 31 * result + _byteListContentHash(publicKey);
    result = 31 * result + signedTransactionXdr.hashCode;
    result = 31 * result + relayerPayload.hashCode;
    result = 31 * result + fundResult.hashCode;
    result = 31 * result + (transactionHash?.hashCode ?? 0);
    result = 31 * result + (nickname?.hashCode ?? 0);
    return result;
  }
}

/// Result of deploying a previously-pending credential.
///
/// Returned by [OZWalletOperations.deployPendingCredential] when retrying a
/// failed or deferred wallet deployment.
class OZDeployPendingResult {
  /// Constructs a deploy-pending result.
  const OZDeployPendingResult({
    required this.contractId,
    this.signedTransactionXdr,
    this.relayerPayload,
    this.fundResult,
    this.transactionHash,
  }) : assert((signedTransactionXdr == null) != (relayerPayload == null));

  /// Smart account contract address (C-address).
  final String contractId;

  /// Base64-encoded signed deploy envelope for a deployer with a secret.
  final String? signedTransactionXdr;

  /// Signed authorization payload for the shared default deployer or a
  /// `deployerSigner`.
  final OZRelayerDeploymentPayload? relayerPayload;

  /// Funding outcome when automatic funding follows a confirmed deployment.
  final OZFundWalletResult? fundResult;

  /// Transaction hash when the deployment was auto-submitted, `null` when
  /// `autoSubmit` was false.
  final String? transactionHash;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! OZDeployPendingResult) return false;
    return contractId == other.contractId &&
        signedTransactionXdr == other.signedTransactionXdr &&
        relayerPayload == other.relayerPayload &&
        fundResult == other.fundResult &&
        transactionHash == other.transactionHash;
  }

  @override
  int get hashCode => Object.hash(
    contractId,
    signedTransactionXdr,
    relayerPayload,
    fundResult,
    transactionHash,
  );
}

/// Result of a wallet connection attempt.
///
/// `connectWallet` returns one of two arms:
///
/// - [OZConnectWalletConnected]: a single contract was resolved for the
///   credential. The kit's connection state has been set and a session has
///   been saved.
/// - [OZConnectWalletAmbiguous]: the indexer reported multiple contracts for
///   the credential (the passkey is registered as a signer on more than
///   one contract). The kit's connection state has NOT been set — the
///   caller must let the user pick a contract and re-call `connectWallet`
///   with the chosen `contractId` to finalise.
///
/// [OZConnectWalletAmbiguous] is by construction unreachable when an
/// explicit `contractId` is supplied.
sealed class OZConnectWalletResult {
  /// Base sealed-class constructor.
  const OZConnectWalletResult();

  /// The credential ID (Base64URL-encoded, no padding).
  String get credentialId;
}

/// Wallet connection succeeded — a single contract resolved.
final class OZConnectWalletConnected extends OZConnectWalletResult {
  /// Constructs an [OZConnectWalletConnected] result.
  const OZConnectWalletConnected({
    required this.credentialId,
    required this.contractId,
    required this.restoredFromSession,
  });

  @override
  final String credentialId;

  /// Smart account contract address (C-address).
  final String contractId;

  /// Whether the connection was restored from a saved session.
  final bool restoredFromSession;

  /// Returns a copy of this result with the supplied fields replaced.
  OZConnectWalletConnected copyWith({
    String? credentialId,
    String? contractId,
    bool? restoredFromSession,
  }) {
    return OZConnectWalletConnected(
      credentialId: credentialId ?? this.credentialId,
      contractId: contractId ?? this.contractId,
      restoredFromSession: restoredFromSession ?? this.restoredFromSession,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! OZConnectWalletConnected) return false;
    return credentialId == other.credentialId &&
        contractId == other.contractId &&
        restoredFromSession == other.restoredFromSession;
  }

  @override
  int get hashCode =>
      Object.hash(credentialId, contractId, restoredFromSession);
}

/// Wallet connection produced multiple candidate contracts.
///
/// The kit's connected state is NOT set. Render a picker over [candidates]
/// and re-call `connectWallet` with the chosen contract.
final class OZConnectWalletAmbiguous extends OZConnectWalletResult {
  /// Constructs an [OZConnectWalletAmbiguous] result with the supplied
  /// candidates.
  const OZConnectWalletAmbiguous({
    required this.credentialId,
    required this.candidates,
  });

  @override
  final String credentialId;

  /// Candidate contract addresses returned by the indexer.
  final List<String> candidates;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! OZConnectWalletAmbiguous) return false;
    return credentialId == other.credentialId &&
        _stringListEquals(candidates, other.candidates);
  }

  @override
  int get hashCode => Object.hash(credentialId, Object.hashAll(candidates));
}

/// Result of a successful headless [OZWalletOperations.connectToContract].
///
/// Carries only the connected contract address. Unlike
/// [OZConnectWalletConnected] there is no credential field: a headless
/// connection holds no passkey credential.
class OZConnectToContractResult {
  /// Constructs a headless connect result for [contractId].
  const OZConnectToContractResult({required this.contractId});

  /// Smart-account contract address now connected (C-address).
  final String contractId;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! OZConnectToContractResult) return false;
    return contractId == other.contractId;
  }

  @override
  int get hashCode => contractId.hashCode;
}

/// Result of standalone passkey authentication.
///
/// Contains the credential ID, normalised signature, and public key from a
/// WebAuthn authentication ceremony without connecting to a specific
/// wallet contract.
///
/// Use this with indexer lookups, manual contract connection, or
/// multi-signer flows that need pre-authenticated signatures.
class OZAuthenticatePasskeyResult {
  /// Constructs an authentication-result record.
  const OZAuthenticatePasskeyResult({
    required this.credentialId,
    required this.signature,
    required this.publicKey,
  });

  /// Base64URL-encoded credential ID (no padding).
  final String credentialId;

  /// WebAuthn signature with the normalised compact (low-S) signature.
  final OZWebAuthnSignature signature;

  /// Uncompressed secp256r1 public key (65 bytes) when the credential is in
  /// local storage; otherwise an empty list.
  final Uint8List publicKey;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! OZAuthenticatePasskeyResult) return false;
    return credentialId == other.credentialId &&
        signature == other.signature &&
        Util.constantTimeEquals(publicKey, other.publicKey);
  }

  @override
  int get hashCode {
    var result = credentialId.hashCode;
    result = 31 * result + signature.hashCode;
    result = 31 * result + _byteListContentHash(publicKey);
    return result;
  }
}

/// Options for connecting to an existing wallet.
///
/// These options control how wallet connection is performed:
///
/// | Options                              | Behaviour |
/// |--------------------------------------|-----------|
/// | (default)                            | Silent session restore; returns null if no session |
/// | credentialId and/or contractId       | Direct connection; skips session check |
/// | fresh = true                         | Skip session; always WebAuthn |
/// | prompt = true                        | Session restore with WebAuthn fallback |
/// | fresh = true, prompt = true          | fresh takes priority; always WebAuthn |
class OZConnectWalletOptions {
  /// Constructs connection options with the supplied fields.
  const OZConnectWalletOptions({
    this.credentialId,
    this.contractId,
    this.fresh = false,
    this.prompt = false,
  });

  /// Connect directly with this credential ID. When non-null the cascade
  /// looks up the contract via storage, derivation, or indexer (subject to
  /// any explicit [contractId]).
  final String? credentialId;

  /// Connect directly to this contract. Must be accompanied by
  /// [credentialId]; supplying [contractId] alone is rejected.
  final String? contractId;

  /// Force fresh WebAuthn authentication, bypassing session restore.
  final bool fresh;

  /// Trigger WebAuthn when no valid session exists. When false (default)
  /// the absence of a session causes [OZWalletOperations.connectWallet] to
  /// return `null`.
  final bool prompt;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! OZConnectWalletOptions) return false;
    return credentialId == other.credentialId &&
        contractId == other.contractId &&
        fresh == other.fresh &&
        prompt == other.prompt;
  }

  @override
  int get hashCode => Object.hash(credentialId, contractId, fresh, prompt);
}

// OZWalletOperations

/// Operations for creating, connecting to, and deploying OpenZeppelin smart
/// account wallets.
///
/// Provides high-level lifecycle management:
///
/// - Wallet creation with WebAuthn passkey generation.
/// - Contract deployment with deterministic address derivation.
/// - Wallet connection via session restoration or credential lookup
///   (storage → derivation → indexer cascade).
/// - Standalone passkey authentication for pre-connection flows.
/// - Retrying failed deployments via deploy-pending-credential.
///
/// Methods taking a `cancelToken` end a cancelled call with
/// [SmartAccountTransactionSubmissionFailed] (5003), with the message
/// "Transaction submission failed: Operation cancelled" and the token's
/// [dio.DioException] as cause, in place of a result or an [Exception]. An
/// [Error] passes unchanged. After observing cancellation, the call starts no
/// passkey prompt, connection, session write, credential write or deletion,
/// or FAILED mark. Work already started may complete and is not undone;
/// a submitted transaction stays submitted.
///
/// A completed registration is saved as a pending credential even when the
/// token is cancelled during the ceremony. [createWallet] and
/// [deployPendingCredential] emit no
/// [OZSmartAccountEventTransactionSubmitted] for the deployment.
///
/// Requires a WebAuthn provider to be configured on the kit before any
/// passkey-driven operation. The class works in tandem with the
/// smart-account kit; consumers reach it via `kit.walletOperations`.
class OZWalletOperations {
  /// Constructs the wallet-operations facade against the supplied kit.
  ///
  /// Marked [internal] to indicate consumers should reach this object via
  /// `kit.walletOperations` rather than constructing one directly. The kit
  /// retains a strong reference; the lifetime of this object is bound to
  /// the kit's lifetime.
  @internal
  OZWalletOperations(this._kit)
    : _now = DateTime.now,
      _delay = Future<void>.delayed;

  /// Uses a controllable clock and delay for deployment and visibility tests.
  @visibleForTesting
  OZWalletOperations.withTiming(
    this._kit, {
    required DateTime Function() now,
    required Future<void> Function(Duration) delay,
  }) : _now = now,
       _delay = delay;

  final DateTime Function() _now;
  final Future<void> Function(Duration) _delay;

  final OZSmartAccountWalletKitInterface _kit;

  OZWalletCredentialManagerInterface get _credentialManager =>
      _kit.credentialManager;

  // Public API: create wallet

  /// Creates a new smart account wallet with WebAuthn passkey authentication.
  ///
  /// Registers a WebAuthn credential, derives the deterministic contract
  /// address, optionally deploys and funds the contract, then returns a
  /// [OZCreateWalletResult] containing the deployment carrier and the
  /// new contract address.
  ///
  /// The kit connects to the wallet, emits [OZSmartAccountEventWalletConnected]
  /// and saves a session only after the network confirms that the submitted
  /// transaction holds exactly this wallet creation. With [autoSubmit] `false`
  /// the kit does not connect.
  ///
  /// [autoFund] requires [autoSubmit] to be `true` and a non-null
  /// [nativeTokenContract]; funding uses Friendbot and is testnet-only.
  /// Funding and visibility failures are returned in [OZCreateWalletResult.fundResult]
  /// after a confirmed deployment, with the wallet connected and its credential
  /// deleted. Cancellation throws.
  ///
  /// The optional [policies] map installs policies on the new wallet's
  /// default context rule at deploy time (through the account constructor),
  /// keyed by policy contract address (C...) with the policy's install
  /// parameters as the value. When `null`,
  /// [OZSmartAccountConfig.defaultPolicies] applies; pass a map (including
  /// an empty one) to override it. At most [OZConstants.maxPolicies].
  /// Validated and encoded before the passkey ceremony, so an invalid
  /// policy configuration (including structurally invalid install
  /// parameters) fails without creating an orphaned credential.
  ///
  /// The optional [cancelToken] follows the cancellation rules of
  /// [OZWalletOperations].
  /// Response failures throw [SmartAccountTransactionSimulationFailed] with
  /// diagnostic data. Its reported code is a heuristic selection; see
  /// [SimulateTransactionResponse.reportedContractError] for its limits.
  ///
  /// Throws [SmartAccountWalletCodeNotAccepted] if the deployed account runs
  /// code that is not in `acceptedWasmHashes`; checked when funding waits for
  /// the deployed instance. Throws [SmartAccountTransactionSubmissionFailed]
  /// if the confirmed transaction does not hold exactly the wallet creation
  /// this call built.
  /// Throws [SmartAccountTransactionSubmissionFailed] when [autoSubmit] is
  /// true and the shared default deployer or a `deployerSigner` has no
  /// configured relayer route, or when the deployer keypair holds no secret.
  Future<OZCreateWalletResult> createWallet({
    String userName = 'Smart Account User',
    bool autoSubmit = false,
    bool autoFund = false,
    String? nativeTokenContract,
    OZSubmissionMethod? forceMethod,
    Map<String, OZPolicyInstallParams>? policies,
    dio.CancelToken? cancelToken,
  }) => ozEndCancelledCall(
    cancelToken,
    () => _createWallet(
      userName: userName,
      autoSubmit: autoSubmit,
      autoFund: autoFund,
      nativeTokenContract: nativeTokenContract,
      forceMethod: forceMethod,
      policies: policies,
      cancelToken: cancelToken,
    ),
  );

  Future<OZCreateWalletResult> _createWallet({
    required String userName,
    required bool autoSubmit,
    required bool autoFund,
    required String? nativeTokenContract,
    required OZSubmissionMethod? forceMethod,
    required Map<String, OZPolicyInstallParams>? policies,
    required dio.CancelToken? cancelToken,
  }) async {
    final webauthnProvider = _kit.config.webauthnProvider;
    if (webauthnProvider == null) {
      throw WebAuthnException.notSupported(
        details:
            'No WebAuthnProvider configured. Set webauthnProvider in config before calling createWallet().',
      );
    }

    if (autoFund && nativeTokenContract == null) {
      throw SmartAccountValidationException.invalidInput(
        'nativeTokenContract',
        'nativeTokenContract is required when autoFund is true',
      );
    }

    // Resolve, validate, and encode constructor policies before the passkey
    // ceremony, so an invalid policy configuration never orphans a freshly
    // created credential. Encoding runs here because the install params
    // validate their own structure in toScVal.
    final effectivePolicies = policies ?? _kit.config.defaultPolicies;
    requireValidPolicies(effectivePolicies);
    final encodedPolicies = <String, XdrSCVal>{
      for (final entry in effectivePolicies.entries)
        entry.key: entry.value.toScVal(),
    };
    _requireDeploymentSigning();
    if (autoSubmit) await _requireDeploymentRoute(forceMethod);

    ozCheckCancellation(cancelToken);

    final challengeData = _secureRandomBytes(32);
    final userIdData = _secureRandomBytes(32);

    final WebAuthnRegistrationResult registrationResult;
    try {
      registrationResult = await webauthnProvider.register(
        challenge: challengeData,
        userId: userIdData,
        userName: userName,
      );
    } catch (e) {
      if (e is WebAuthnException) rethrow;
      throw WebAuthnException.registrationFailed(
        'WebAuthn registration failed: $e',
        cause: e,
      );
    }

    final publicKey = SmartAccountUtils.extractPublicKeyFromRegistration(
      publicKey: registrationResult.publicKey,
      attestationObject: registrationResult.attestationObject,
    );

    final contractId = await _deriveWalletAddress(
      registrationResult.credentialId,
    );

    final credentialIdBase64url = ozBase64UrlEncode(
      registrationResult.credentialId,
    );

    final OZStoredCredential credential;
    try {
      credential = await _credentialManager.createPendingCredential(
        credentialId: credentialIdBase64url,
        publicKey: publicKey,
        contractId: contractId,
        nickname: userName,
        transports: registrationResult.transports,
        deviceType: registrationResult.deviceType,
        backedUp: registrationResult.backedUp,
      );
    } on SmartAccountCredentialException {
      rethrow;
    } on SmartAccountStorageException {
      rethrow;
    } catch (e) {
      throw SmartAccountStorageException.writeFailed(
        credentialIdBase64url,
        cause: e,
      );
    }

    // Best-effort: marking the credential as primary is metadata-only.
    ozCheckCancellation(cancelToken);
    try {
      await _credentialManager.setPrimary(credentialIdBase64url);
    } catch (e) {
      ozCheckCancellation(cancelToken, e);
      // Non-critical — isPrimary is metadata only.
    }

    _kit.events.emit(
      OZSmartAccountEventCredentialCreated(credential: credential),
    );

    ozCheckCancellation(cancelToken);

    final _DeployBuild deployment;
    try {
      deployment = await _buildDeployTransaction(
        publicKey: publicKey,
        credentialId: registrationResult.credentialId,
        policies: encodedPolicies,
        forceMethod: forceMethod,
      );
    } catch (e) {
      ozCheckCancellation(cancelToken, e);
      await _recordDeploymentOutcome(
        credentialId: credentialIdBase64url,
        error: e is SmartAccountException ? e.message : 'Build failed: $e',
        cancelToken: cancelToken,
      );
      if (e is SmartAccountException) rethrow;
      throw SmartAccountTransactionException.submissionFailed(
        'Failed to build deploy transaction: $e',
        cause: e,
      );
    }
    final signedTxXdr = deployment.transaction?.toEnvelopeXdrBase64();

    String? transactionHash;
    OZFundWalletResult? fundResult;
    if (autoSubmit) {
      ozCheckCancellation(cancelToken);
      transactionHash = await _submitDeployTransaction(
        transaction: deployment.transaction,
        relayerPayload: deployment.relayerPayload,
        expectedCreation: deployment.creationArgs,
        credentialIdBase64url: credentialIdBase64url,
        forceMethod: forceMethod,
        cancelToken: cancelToken,
      );
      // A cancelled confirmation must leave the previous connection intact.
      ozCheckCancellation(cancelToken);
      await _connect(
        cancelToken: cancelToken,
        credentialId: credentialIdBase64url,
        contractId: contractId,
      );

      if (autoFund) {
        fundResult = await _fundDeployedWallet(
          contractId,
          nativeTokenContract!,
          forceMethod,
          cancelToken,
        );
      }

      // Keep the credential if cancellation precedes deletion.
      ozCheckCancellation(cancelToken);
      try {
        await _credentialManager.deleteCredential(
          credentialId: credentialIdBase64url,
        );
      } catch (e) {
        ozCheckCancellation(cancelToken, e);
        // Non-critical — credential is transitional after successful deploy.
      }
    }

    return OZCreateWalletResult(
      credentialId: credentialIdBase64url,
      contractId: contractId,
      publicKey: publicKey,
      signedTransactionXdr: signedTxXdr,
      relayerPayload: _encodeDeploymentPayload(deployment.relayerPayload),
      transactionHash: transactionHash,
      fundResult: fundResult,
      nickname: userName,
    );
  }

  // Public API: connect wallet

  /// Connects to an existing smart account wallet.
  ///
  /// Returns an [OZConnectWalletResult] on success, or `null` when no valid
  /// session exists and neither [OZConnectWalletOptions.prompt] nor
  /// [OZConnectWalletOptions.fresh] is set.
  ///
  /// Resolution order: stored session → credential/contract hint →
  /// WebAuthn authentication → credential cascade (storage → derivation →
  /// indexer). When the indexer returns multiple candidates,
  /// [OZConnectWalletAmbiguous] is returned without setting connection state.
  ///
  /// A stored credential whose deployment failed connects like a pending one
  /// when its contract is on chain. Otherwise a connect by credential ID without
  /// a contract ID, or through the passkey prompt, throws
  /// [SmartAccountWalletNotFound] with a recovery hint.
  ///
  /// The optional [cancelToken] follows the cancellation rules of
  /// [OZWalletOperations].
  ///
  /// Throws [SmartAccountWalletCodeNotAccepted] if the smart account runs code
  /// that is not in `acceptedWasmHashes`, or no WASM code. A session restore
  /// does not throw in that case: it clears the stored session and continues
  /// as for a wallet that is not on-chain. Throws
  /// [SmartAccountTransactionSubmissionFailed] if the instance entry cannot be
  /// decoded; a session restore propagates it and keeps the stored session.
  Future<OZConnectWalletResult?> connectWallet({
    OZConnectWalletOptions options = const OZConnectWalletOptions(),
    dio.CancelToken? cancelToken,
  }) => ozEndCancelledCall(
    cancelToken,
    () => _connectWallet(options: options, cancelToken: cancelToken),
  );

  Future<OZConnectWalletResult?> _connectWallet({
    required OZConnectWalletOptions options,
    required dio.CancelToken? cancelToken,
  }) async {
    ozCheckCancellation(cancelToken);

    if (options.credentialId != null || options.contractId != null) {
      return _connectWithCredentials(
        credentialId: options.credentialId,
        contractId: options.contractId,
        cancelToken: cancelToken,
      );
    }

    if (!options.fresh) {
      OZStoredSession? session;
      try {
        session = await _kit.getStorage().getSession();
      } catch (_) {
        session = null;
      }

      if (session != null && !session.isExpired) {
        try {
          final result = await _connectWithCredentials(
            credentialId: session.credentialId,
            contractId: session.contractId,
            cancelToken: cancelToken,
          );
          if (result is OZConnectWalletConnected) {
            return result.copyWith(restoredFromSession: true);
          }
          // why: the session-restore path supplies an explicit contractId,
          // which bypasses the cascade and never returns
          // OZConnectWalletAmbiguous. This branch is therefore unreachable
          // in practice but surfaces a distinctive error if anything ever
          // changes the contract above.
          throw StateError(
            'Unreachable: connectWithCredentials with explicit contractId never returns OZConnectWalletAmbiguous',
          );
        } on SmartAccountWalletNotFound {
          // The stored contract is not on-chain. Clear the stale session and
          // fall through to the WebAuthn fallback below.
          ozCheckCancellation(cancelToken);
          await _clearRestoredSession(session.contractId);
        } on SmartAccountWalletCodeNotAccepted {
          // A wallet whose code is not accepted is treated like a missing one.
          // The session is cleared and the caller sees the error on the next
          // explicit connect.
          ozCheckCancellation(cancelToken);
          await _clearRestoredSession(session.contractId);
        }
      }

      if (session != null && session.isExpired) {
        _kit.events.emit(
          OZSmartAccountEventSessionExpired(
            contractId: session.contractId,
            credentialId: session.credentialId,
          ),
        );
        ozCheckCancellation(cancelToken);
        try {
          await _kit.getStorage().clearSession();
        } catch (_) {
          // Non-critical — clearing is best-effort.
        }
      }

      if (!options.prompt) {
        return null;
      }
    }

    final webauthnProvider = _kit.config.webauthnProvider;
    if (webauthnProvider == null) {
      throw WebAuthnException.notSupported(
        details:
            'No WebAuthnProvider configured. Set webauthnProvider in config before calling connectWallet().',
      );
    }

    final challengeData = _secureRandomBytes(32);

    final WebAuthnAuthenticationResult authenticationResult;
    ozCheckCancellation(cancelToken);
    try {
      authenticationResult = await webauthnProvider.authenticate(
        challenge: challengeData,
      );
    } catch (e) {
      if (e is WebAuthnException) rethrow;
      throw WebAuthnException.authenticationFailed(
        'WebAuthn authentication failed: $e',
        cause: e,
      );
    }

    final credentialIdBase64url = ozBase64UrlEncode(
      authenticationResult.credentialId,
    );

    ozCheckCancellation(cancelToken);

    final storedCredential = await _resolveViaStorage(credentialIdBase64url);
    String? contractId = storedCredential?.contractId;

    if (contractId == null) {
      contractId = await _resolveViaDerivation(
        authenticationResult.credentialId,
      );
    }

    ozCheckCancellation(cancelToken);

    if (contractId == null) {
      final indexerResolution = await _resolveViaIndexer(credentialIdBase64url);
      switch (indexerResolution) {
        case _IndexerResolvedSingle(:final contractId):
          // ignore: parameter_assignments
          // single-candidate hit: continue to end-of-cascade verify.
          return _finalizeConnect(
            credentialIdBase64url: credentialIdBase64url,
            finalContractId: contractId,
            cancelToken: cancelToken,
          );
        case _IndexerResolvedAmbiguous(:final candidates):
          return OZConnectWalletAmbiguous(
            credentialId: credentialIdBase64url,
            candidates: candidates,
          );
      }
    }

    return _finalizeConnect(
      credentialIdBase64url: credentialIdBase64url,
      finalContractId: contractId,
      cancelToken: cancelToken,
      storedDeploymentFailed:
          storedCredential?.deploymentStatus ==
          OZCredentialDeploymentStatus.failed,
    );
  }

  /// Connects to an existing smart account by contract address alone, with no
  /// passkey credential.
  ///
  /// Intended for autonomous signing processes and backend services
  /// that operate a smart account through the multi-signer / external-signer
  /// path. Unlike [connectWallet], this method performs no WebAuthn ceremony,
  /// consults no indexer, and persists no session — it sets the in-memory
  /// connected state and returns.
  ///
  /// The resulting connection supports ONLY the multi-signer / external-signer
  /// pipeline (calls made with an explicit, non-empty `selectedSigners` list).
  /// The single-passkey operations — [OZTransactionOperations.submit],
  /// [OZTransactionOperations.executeAndSubmit],
  /// [OZTransactionOperations.transfer], [OZTransactionOperations.contractCall],
  /// and any manager call left at the default empty `selectedSigners` — throw
  /// [SmartAccountValidationException] because there is no passkey credential
  /// to sign with.
  ///
  /// Behaviour:
  /// 1. Validates [contractId] is a Stellar contract address (C-address).
  /// 2. Verifies the contract exists on-chain via the same instance-ledger
  ///    check used by [connectWallet].
  /// 3. Clears any persisted session (best-effort) so a later silent
  ///    reconnect does not resurrect a stale passkey session. Clearing is
  ///    best-effort: a persistent-storage write failure is swallowed rather
  ///    than failing the connect, so on such a failure a stale session may
  ///    survive and a later [connectWallet] could still restore it.
  /// 4. Sets the headless connected state: [contractId] is bound but no
  ///    passkey credential is present, so [OZSmartAccountKit.credentialId]
  ///    and [OZConnectedState.credentialId] read as `null` and
  ///    [OZSmartAccountKit.isHeadless] reads as `true`.
  /// 5. Emits [OZSmartAccountEventHeadlessConnected] (carrying only the
  ///    contract address — no credential).
  ///
  /// Does NOT save a session and does NOT touch the credential manager.
  ///
  /// The optional [cancelToken] follows the cancellation rules of
  /// [OZWalletOperations].
  ///
  /// Throws [SmartAccountInvalidAddress] when [contractId] is not a valid
  /// C-address, and [SmartAccountWalletException.notFound] when no contract
  /// exists at [contractId]. Throws [SmartAccountWalletCodeNotAccepted] if the
  /// smart account runs code that is not in `acceptedWasmHashes`, or no WASM
  /// code. Throws [SmartAccountTransactionSubmissionFailed] if the instance
  /// entry cannot be decoded.
  Future<OZConnectToContractResult> connectToContract(
    String contractId, {
    dio.CancelToken? cancelToken,
  }) => ozEndCancelledCall(
    cancelToken,
    () => _connectToContract(contractId, cancelToken: cancelToken),
  );

  Future<OZConnectToContractResult> _connectToContract(
    String contractId, {
    required dio.CancelToken? cancelToken,
  }) async {
    ozCheckCancellation(cancelToken);

    // 1. Validate the address shape (CRC16-checked C-address).
    requireContractAddress(contractId, fieldName: 'contractId');

    // 2. Verify the contract exists on-chain (reuse the existing check).
    final instanceEntry = await _verifyContractExists(contractId);
    // The address alone does not identify the code. An upgrade or a deployment
    // by another party can put other code at it.
    await _requireAcceptedWalletCode(contractId, instanceEntry, cancelToken);

    // 3. Clear any persisted session so a later silent connectWallet() restore
    //    cannot resurrect a stale passkey session that contradicts this
    //    headless in-memory state. Best-effort; a storage failure must not
    //    leave the kit unconnected.
    ozCheckCancellation(cancelToken);
    try {
      await _kit.getStorage().clearSession();
    } catch (_) {
      // Non-critical — clearing is best-effort.
    }

    // 4. Set the headless connected state: the contract address is bound but
    //    no passkey credential is present, so credentialId reads as null.
    ozCheckCancellation(cancelToken);
    await _kit.setHeadlessConnectedState(contractId: contractId);

    // 5. Emit the dedicated headless event. No WalletConnected event (its
    //    credentialId field is for passkey connections), no session save, no
    //    credential manager write.
    _kit.events.emit(
      OZSmartAccountEventHeadlessConnected(contractId: contractId),
    );

    return OZConnectToContractResult(contractId: contractId);
  }

  /// Performs the post-cascade verify, credential cleanup, state set,
  /// event emit, and session save. Used by both the WebAuthn cascade and
  /// (indirectly) by `_connectWithCredentials`.
  Future<OZConnectWalletConnected> _finalizeConnect({
    required String credentialIdBase64url,
    required String finalContractId,
    required dio.CancelToken? cancelToken,
    bool storedDeploymentFailed = false,
  }) async {
    // End-of-cascade verify. Redundant for the derivation/indexer arms
    // but mandatory for storage hits and explicit-contractId paths.
    final LedgerEntry instanceEntry;
    try {
      instanceEntry = await _verifyContractExists(finalContractId);
    } on SmartAccountWalletNotFound {
      // A missing failed deployment keeps the credential's recovery hint.
      if (storedDeploymentFailed) {
        throw _failedDeploymentNotFound(credentialIdBase64url);
      }
      rethrow;
    }
    await _requireAcceptedWalletCode(
      finalContractId,
      instanceEntry,
      cancelToken,
    );

    ozCheckCancellation(cancelToken);
    try {
      await _credentialManager.deleteCredential(
        credentialId: credentialIdBase64url,
      );
    } catch (_) {
      // Non-critical — credential is transitional once connected.
    }

    ozCheckCancellation(cancelToken);
    await _connect(
      cancelToken: cancelToken,
      credentialId: credentialIdBase64url,
      contractId: finalContractId,
    );

    return OZConnectWalletConnected(
      credentialId: credentialIdBase64url,
      contractId: finalContractId,
      restoredFromSession: false,
    );
  }

  // Public API: authenticate passkey

  /// Authenticates with a passkey without connecting to a wallet.
  ///
  /// Performs a WebAuthn authentication ceremony and returns the credential
  /// ID, normalised signature, and public key (when available locally)
  /// without modifying the kit's connection state.
  ///
  /// Typical usage patterns:
  ///
  /// 1. Authenticate, then discover contracts via the indexer.
  /// 2. Pre-authenticate before contract selection.
  /// 3. Authenticate for multi-signer operations that need a signature but
  ///    not a connected wallet state.
  ///
  /// The optional [cancelToken] follows the cancellation rules of
  /// [OZWalletOperations].
  Future<OZAuthenticatePasskeyResult> authenticatePasskey({
    Uint8List? challenge,
    List<String>? credentialIds,
    dio.CancelToken? cancelToken,
  }) => ozEndCancelledCall(
    cancelToken,
    () => _authenticatePasskey(
      challenge: challenge,
      credentialIds: credentialIds,
      cancelToken: cancelToken,
    ),
  );

  Future<OZAuthenticatePasskeyResult> _authenticatePasskey({
    required Uint8List? challenge,
    required List<String>? credentialIds,
    required dio.CancelToken? cancelToken,
  }) async {
    final webauthnProvider = _kit.config.webauthnProvider;
    if (webauthnProvider == null) {
      throw WebAuthnException.notSupported(
        details:
            'No WebAuthnProvider configured. Set webauthnProvider in config before calling authenticatePasskey().',
      );
    }

    ozCheckCancellation(cancelToken);

    final challengeData = challenge ?? _secureRandomBytes(32);

    List<WebAuthnAllowCredential>? allowCredentials;
    if (credentialIds != null) {
      allowCredentials = <WebAuthnAllowCredential>[];
      for (final rawCredIdStr in credentialIds) {
        ozCheckCancellation(cancelToken);
        // why: storage entries are keyed under the unpadded Base64URL form
        // produced by the connect path. Normalise here so a padded caller
        // input still hits the matching storage entry for transport hints.
        final credIdStr = ozStripBase64UrlPadding(rawCredIdStr);
        final idBytes = ozBase64UrlDecode(credIdStr);
        OZStoredCredential? stored;
        try {
          stored = await _kit.getStorage().get(credIdStr);
        } catch (_) {
          stored = null;
        }
        allowCredentials.add(
          WebAuthnAllowCredential(id: idBytes, transports: stored?.transports),
        );
      }
    }

    ozCheckCancellation(cancelToken);

    final WebAuthnAuthenticationResult authenticationResult;
    try {
      authenticationResult = await webauthnProvider.authenticate(
        challenge: challengeData,
        allowCredentials: allowCredentials,
      );
    } catch (e) {
      if (e is WebAuthnException) rethrow;
      throw WebAuthnException.authenticationFailed(
        'WebAuthn authentication failed: $e',
        cause: e,
      );
    }

    // why: when the caller restricted the authentication to specific
    // credentialIds, verify the returned credentialId is in the list — a
    // misbehaving provider could otherwise hand back a signature from a
    // credential the caller didn't authorise.
    if (allowCredentials != null && allowCredentials.isNotEmpty) {
      var matched = false;
      for (final allow in allowCredentials) {
        if (Util.constantTimeEquals(
          allow.id,
          authenticationResult.credentialId,
        )) {
          matched = true;
          break;
        }
      }
      if (!matched) {
        throw SmartAccountCredentialException.invalid(
          'WebAuthn provider returned a signature for a credential not in the requested allowCredentials set',
        );
      }
    }

    final credentialIdBase64url = ozBase64UrlEncode(
      authenticationResult.credentialId,
    );

    final Uint8List normalizedSignature;
    try {
      normalizedSignature = SmartAccountUtils.normalizeSignature(
        authenticationResult.signature,
      );
    } on SmartAccountValidationException {
      rethrow;
    } catch (e) {
      throw SmartAccountValidationException.invalidInput(
        'signature',
        'Failed to normalize WebAuthn signature: $e',
        cause: e,
      );
    }

    final OZWebAuthnSignature webAuthnSignature;
    try {
      webAuthnSignature = OZWebAuthnSignature(
        authenticatorData: authenticationResult.authenticatorData,
        clientData: authenticationResult.clientDataJSON,
        signature: normalizedSignature,
      );
    } on SmartAccountValidationException {
      rethrow;
    } catch (e) {
      throw SmartAccountValidationException.invalidInput(
        'signature',
        'Failed to build WebAuthn signature: $e',
        cause: e,
      );
    }

    var publicKey = Uint8List(0);
    try {
      final storedCredential = await _credentialManager.getCredential(
        credentialIdBase64url,
      );
      if (storedCredential != null) {
        publicKey = storedCredential.publicKey;
      }
    } catch (_) {
      // Storage lookup failed — continue with an empty public key. Callers
      // can retrieve it from the indexer or chain state.
    }

    return OZAuthenticatePasskeyResult(
      credentialId: credentialIdBase64url,
      signature: webAuthnSignature,
      publicKey: publicKey,
    );
  }

  // Public API: deploy pending credential

  /// Deploys a wallet from a previously-created pending credential.
  ///
  /// Use this to retry a failed deployment, or to submit a wallet that was
  /// created with `autoSubmit = false`. The credential must already exist
  /// in local storage with a non-empty `publicKey` and `contractId`.
  ///
  /// The stored `contractId` must equal the address derived from the
  /// credential ID and the configured deployer. The kit connects only after
  /// the network confirms the wallet creation; with [autoSubmit] `false` it
  /// does not connect.
  ///
  /// The optional [policies] map installs policies on the wallet's default
  /// context rule at deploy time (through the account constructor), keyed
  /// by policy contract address (C...). When `null`,
  /// [OZSmartAccountConfig.defaultPolicies] applies; pass a map (including
  /// an empty one) to override it. At most [OZConstants.maxPolicies].
  /// Constructor arguments are not part of the contract-address preimage,
  /// so the derived address is unchanged by the policies.
  ///
  /// The optional [cancelToken] follows the cancellation rules of
  /// [OZWalletOperations].
  /// Response failures throw [SmartAccountTransactionSimulationFailed] with
  /// diagnostic data. Its reported code is a heuristic selection; see
  /// [SimulateTransactionResponse.reportedContractError] for its limits.
  ///
  /// Throws [SmartAccountWalletCodeNotAccepted] if the deployed account runs
  /// code that is not in `acceptedWasmHashes`; checked when funding waits for
  /// the deployed instance. Funding and visibility failures are returned in
  /// [OZDeployPendingResult.fundResult]; cancellation throws.
  /// Throws [SmartAccountTransactionSubmissionFailed] if the confirmed
  /// transaction does not hold exactly the wallet creation this call built.
  /// Throws [SmartAccountTransactionSubmissionFailed] when [autoSubmit] is
  /// true and the shared default deployer or a `deployerSigner` has no
  /// configured relayer route, or when the deployer keypair holds no secret.
  Future<OZDeployPendingResult> deployPendingCredential({
    required String credentialId,
    bool autoSubmit = true,
    bool autoFund = false,
    String? nativeTokenContract,
    OZSubmissionMethod? forceMethod,
    Map<String, OZPolicyInstallParams>? policies,
    dio.CancelToken? cancelToken,
  }) => ozEndCancelledCall(
    cancelToken,
    () => _deployPendingCredential(
      credentialId: credentialId,
      autoSubmit: autoSubmit,
      autoFund: autoFund,
      nativeTokenContract: nativeTokenContract,
      forceMethod: forceMethod,
      policies: policies,
      cancelToken: cancelToken,
    ),
  );

  Future<OZDeployPendingResult> _deployPendingCredential({
    required String credentialId,
    required bool autoSubmit,
    required bool autoFund,
    required String? nativeTokenContract,
    required OZSubmissionMethod? forceMethod,
    required Map<String, OZPolicyInstallParams>? policies,
    required dio.CancelToken? cancelToken,
  }) async {
    if (autoFund && nativeTokenContract == null) {
      throw SmartAccountValidationException.invalidInput(
        'nativeTokenContract',
        'nativeTokenContract is required when autoFund is true',
      );
    }

    // Resolve, validate, and encode constructor policies early, before any
    // storage or network access. Encoding runs here because the install
    // params validate their own structure in toScVal.
    final effectivePolicies = policies ?? _kit.config.defaultPolicies;
    requireValidPolicies(effectivePolicies);
    final encodedPolicies = <String, XdrSCVal>{
      for (final entry in effectivePolicies.entries)
        entry.key: entry.value.toScVal(),
    };

    // Normalise to the canonical unpadded Base64URL form; see
    // ozStripBase64UrlPadding.
    credentialId = ozStripBase64UrlPadding(credentialId);

    ozCheckCancellation(cancelToken);

    final credential = await _credentialManager.getCredential(credentialId);
    if (credential == null) {
      throw SmartAccountCredentialException.notFound(credentialId);
    }

    final publicKey = credential.publicKey;
    if (publicKey.isEmpty) {
      throw SmartAccountCredentialException.invalid(
        "Credential '$credentialId' is missing publicKey",
      );
    }
    final contractId = credential.contractId;
    if (contractId == null || contractId.isEmpty) {
      throw SmartAccountCredentialException.invalid(
        "Credential '$credentialId' is missing contractId",
      );
    }

    final Uint8List credentialIdBytes;
    try {
      credentialIdBytes = ozBase64UrlDecode(credentialId);
    } catch (e) {
      throw SmartAccountCredentialException.invalid(
        'Invalid Base64URL-encoded credential ID: $credentialId',
        cause: e,
      );
    }

    final derivedContractId = await _deriveWalletAddress(credentialIdBytes);
    // The rebuilt creation uses the configured deployer; a stored address
    // from another deployer names another contract.
    if (contractId != derivedContractId) {
      throw SmartAccountCredentialException.invalid(
        "Stored credential '$credentialId' contractId (${keyForMessage(contractId)}) "
        'does not match deterministically derived contractId ($derivedContractId); '
        'refusing to deploy against a divergent address.',
      );
    }

    _requireDeploymentSigning();
    if (autoSubmit) await _requireDeploymentRoute(forceMethod);

    final _DeployBuild deployment;
    try {
      deployment = await _buildDeployTransaction(
        publicKey: publicKey,
        credentialId: credentialIdBytes,
        policies: encodedPolicies,
        forceMethod: forceMethod,
      );
    } catch (e) {
      ozCheckCancellation(cancelToken, e);
      await _recordDeploymentOutcome(
        credentialId: credentialId,
        error: e is SmartAccountException ? e.message : 'Build failed: $e',
        cancelToken: cancelToken,
      );
      if (e is SmartAccountException) rethrow;
      throw SmartAccountTransactionException.submissionFailed(
        'Failed to build deploy transaction: $e',
        cause: e,
      );
    }
    final signedTxXdr = deployment.transaction?.toEnvelopeXdrBase64();

    if (!autoSubmit) {
      return OZDeployPendingResult(
        contractId: contractId,
        signedTransactionXdr: signedTxXdr,
        relayerPayload: _encodeDeploymentPayload(deployment.relayerPayload),
      );
    }

    ozCheckCancellation(cancelToken);

    final hash = await _submitDeployTransaction(
      transaction: deployment.transaction,
      relayerPayload: deployment.relayerPayload,
      expectedCreation: deployment.creationArgs,
      credentialIdBase64url: credentialId,
      forceMethod: forceMethod,
      cancelToken: cancelToken,
    );
    // A cancelled confirmation must leave the previous connection intact.
    ozCheckCancellation(cancelToken);
    await _connect(
      credentialId: credentialId,
      contractId: contractId,
      cancelToken: cancelToken,
    );

    final fundResult = autoFund
        ? await _fundDeployedWallet(
            contractId,
            nativeTokenContract!,
            forceMethod,
            cancelToken,
          )
        : null;

    // Keep the credential if cancellation precedes deletion.
    ozCheckCancellation(cancelToken);
    try {
      await _credentialManager.deleteCredential(credentialId: credentialId);
    } catch (e) {
      ozCheckCancellation(cancelToken, e);
      // Non-critical — credential is transitional after a successful deploy.
    }

    return OZDeployPendingResult(
      contractId: contractId,
      signedTransactionXdr: signedTxXdr,
      relayerPayload: _encodeDeploymentPayload(deployment.relayerPayload),
      transactionHash: hash,
      fundResult: fundResult,
    );
  }

  Future<OZFundWalletResult> _fundDeployedWallet(
    String contractId,
    String nativeTokenContract,
    OZSubmissionMethod? forceMethod,
    dio.CancelToken? cancelToken,
  ) async {
    try {
      // Wait for RPC visibility before fundWallet simulates against the
      // deployed instance; simulation can lag behind confirmation.
      final instance = await waitForContractVisibleToRpc(
        contractId,
        cancelToken,
      );
      // Cancellation must not trigger refusal cleanup of a completed connection.
      ozCheckCancellation(cancelToken);
      await _requireAcceptedWalletCode(contractId, instance, cancelToken);
      return await _kit.transactionOperations.fundWalletWithResult(
        nativeTokenContract: nativeTokenContract,
        forceMethod: forceMethod,
        cancelToken: cancelToken,
      );
    } catch (e) {
      ozCheckCancellation(cancelToken, e);
      if (e is SmartAccountWalletCodeNotAccepted) rethrow;
      return OZFundWalletResult(
        success: false,
        error: OZTransactionOperations.fundingError(e),
      );
    }
  }

  /// Refuses a configured deployer keypair without a secret: nothing could
  /// sign the deployment.
  void _requireDeploymentSigning() {
    final deployer = _kit.config.deployerKeypair;
    if (deployer != null && !deployer.canSign()) {
      throw SmartAccountTransactionException.submissionFailed(
        'The deployer ${deployer.accountId} holds no secret. Configure a '
        '`deployerSigner` or a `deployerKeypair` with its secret.',
      );
    }
  }

  Future<void> _requireDeploymentRoute(OZSubmissionMethod? forceMethod) async {
    final deployer = await _kit.getDeployer();
    if (ozSendsDeployerEnvelope(_kit, forceMethod) &&
        await _kit.config.isSignOnlyDeployer(deployer)) {
      final kind = _kit.config.deployerSigner == null
          ? 'shared default deployer'
          : '`deployerSigner` deployer';
      throw SmartAccountTransactionException.submissionFailed(
        'Refusing to source a smart-account deployment from the $kind '
        '${deployer.accountId}. It is sign-only: it may sign the deploy '
        'authorization entry, but must never provide the transaction sequence or '
        'fees. Configure a `relayerUrl`, or set a dedicated '
        '`deployerKeypair` you control.',
      );
    }
  }

  // Private: connect-with-credentials (the cascade implementation)

  Future<OZConnectWalletResult> _connectWithCredentials({
    String? credentialId,
    String? contractId,
    dio.CancelToken? cancelToken,
  }) async {
    if (contractId != null && credentialId == null) {
      throw SmartAccountValidationException.invalidInput(
        'contractId',
        'contractId option requires credentialId to be provided',
      );
    }

    // Normalise to the canonical unpadded Base64URL form; see
    // ozStripBase64UrlPadding.
    if (credentialId != null) {
      credentialId = ozStripBase64UrlPadding(credentialId);
    }

    String? finalContractId = contractId;
    var storedDeploymentFailed = false;

    ozCheckCancellation(cancelToken);

    if (credentialId != null && finalContractId == null) {
      // Storage stage: fetch the credential only when no explicit address is given.
      final storedCredential = await _fetchStoredCredential(credentialId);
      if (storedCredential != null) {
        finalContractId = storedCredential.contractId;
        storedDeploymentFailed =
            storedCredential.deploymentStatus ==
            OZCredentialDeploymentStatus.failed;
        // A failed deployment without an address cannot be recovered by discovery.
        if (storedDeploymentFailed &&
            (finalContractId == null || finalContractId.isEmpty)) {
          throw _failedDeploymentNotFound(credentialId);
        }
      }

      if (finalContractId == null) {
        final Uint8List credentialIdBytes;
        try {
          credentialIdBytes = ozBase64UrlDecode(credentialId);
        } catch (e) {
          throw SmartAccountValidationException.invalidInput(
            'credentialId',
            'Invalid Base64URL-encoded credential ID',
            cause: e,
          );
        }
        finalContractId = await _resolveViaDerivation(credentialIdBytes);
      }

      ozCheckCancellation(cancelToken);

      if (finalContractId == null) {
        final indexerResolution = await _resolveViaIndexer(credentialId);
        switch (indexerResolution) {
          case _IndexerResolvedSingle(:final contractId):
            finalContractId = contractId;
          case _IndexerResolvedAmbiguous(:final candidates):
            return OZConnectWalletAmbiguous(
              credentialId: credentialId,
              candidates: candidates,
            );
        }
      }
    }

    if (credentialId == null || finalContractId == null) {
      throw SmartAccountWalletException.notFound(
        'Could not determine credential ID or contract ID',
      );
    }

    return _finalizeConnect(
      credentialIdBase64url: credentialId,
      finalContractId: finalContractId,
      cancelToken: cancelToken,
      storedDeploymentFailed: storedDeploymentFailed,
    );
  }

  // Private: cascade-stage helpers

  /// Returns the stored credential under [credentialId] or `null` when
  /// storage misses or raises. Swallows storage exceptions because storage
  /// is an optional cache for the credential lifecycle.
  Future<OZStoredCredential?> _fetchStoredCredential(
    String credentialId,
  ) async {
    try {
      return await _credentialManager.getCredential(credentialId);
    } catch (_) {
      return null;
    }
  }

  /// Stage A of the credential cascade: storage lookup.
  ///
  /// Returns the stored credential under [credentialIdBase64url], or `null` when
  /// storage misses or raises. Throws [SmartAccountWalletNotFound] with a recovery
  /// hint for a failed credential with a null or empty contract ID.
  Future<OZStoredCredential?> _resolveViaStorage(
    String credentialIdBase64url,
  ) async {
    final stored = await _fetchStoredCredential(credentialIdBase64url);
    if (stored == null) return null;
    // A failed deployment without an address cannot be recovered by discovery.
    if (stored.deploymentStatus == OZCredentialDeploymentStatus.failed &&
        (stored.contractId == null || stored.contractId!.isEmpty)) {
      throw _failedDeploymentNotFound(credentialIdBase64url);
    }
    return stored;
  }

  SmartAccountWalletNotFound _failedDeploymentNotFound(
    String credentialId,
  ) => SmartAccountWalletException.notFound(
    'Smart account deployment previously failed for credential $credentialId. '
    'Call deployPendingCredential() to retry, or deleteCredential() to start over.',
  );

  /// Stage B of the credential cascade: deterministic address derivation.
  ///
  /// Returns the derived `contractId` when the on-chain instance exists;
  /// returns `null` when the derived address has no contract (Stage C
  /// fallback). Errors other than [SmartAccountWalletNotFound] propagate so callers
  /// can distinguish "not deployed" from "lookup failed".
  Future<String?> _resolveViaDerivation(Uint8List credentialIdBytes) async {
    final deployer = await _kit.getDeployer();
    final derivedContractId = SmartAccountUtils.deriveContractAddress(
      credentialId: credentialIdBytes,
      deployerPublicKey: deployer.accountId,
      networkPassphrase: _kit.config.networkPassphrase,
    );
    try {
      await _verifyContractExists(derivedContractId);
      return derivedContractId;
    } on SmartAccountWalletNotFound {
      return null;
    }
  }

  /// Stage C of the credential cascade: indexer lookup.
  ///
  /// Filters the indexer's candidate set through [_verifyContractExists];
  /// returns an [_IndexerResolvedSingle] when exactly one candidate
  /// verifies, or an [_IndexerResolvedAmbiguous] when two or more do.
  /// Throws [SmartAccountWalletException.notFound] when no indexer is configured, the
  /// indexer returned no candidates, or every candidate failed to verify.
  Future<_IndexerResolved> _resolveViaIndexer(String credentialId) async {
    final indexer = _kit.indexerClient;
    if (indexer == null) {
      throw SmartAccountWalletException.notFound(
        'Could not resolve contract for credential $credentialId. '
        'No contract was found at the derived address and no indexer is configured.',
      );
    }
    final response = await indexer.lookupByCredentialId(credentialId);
    final candidates = response.contracts;
    if (candidates.isEmpty) {
      throw SmartAccountWalletException.notFound(
        'No contract found for credential $credentialId.',
      );
    }
    if (candidates.length == 1) {
      final candidate = candidates.first.contractId;
      await _verifyContractExists(candidate);
      return _IndexerResolvedSingle(candidate);
    }
    // why: indexer results may include candidates that no longer
    // exist on-chain. Verify each candidate; collapse to a single
    // hit when only one verifies, treat an empty set as not-found,
    // and surface Ambiguous only when two or more remain.
    final verifiedCandidates = await _filterVerifiedCandidates(
      candidates.map((c) => c.contractId),
    );
    if (verifiedCandidates.isEmpty) {
      throw SmartAccountWalletException.notFound(
        'No on-chain contract found for credential $credentialId.',
      );
    }
    if (verifiedCandidates.length == 1) {
      return _IndexerResolvedSingle(verifiedCandidates.first);
    }
    return _IndexerResolvedAmbiguous(
      List<String>.unmodifiable(verifiedCandidates),
    );
  }

  // Private: verify contract on-chain

  /// Returns the subset of [candidateContractIds] whose contracts can be
  /// confirmed to exist on-chain via [_verifyContractExists].
  ///
  /// Candidates whose verification raises [SmartAccountWalletNotFound] are silently
  /// dropped; other errors propagate so callers can distinguish "missing
  /// on-chain" from "inconclusive lookup".
  Future<List<String>> _filterVerifiedCandidates(
    Iterable<String> candidateContractIds,
  ) async {
    final verified = <String>[];
    for (final id in candidateContractIds) {
      try {
        await _verifyContractExists(id);
        verified.add(id);
      } on SmartAccountWalletNotFound {
        // Indexer surfaced a stale or unmaterialised contract; skip it.
      }
    }
    return verified;
  }

  /// Verifies a smart account contract exists on-chain by checking its
  /// instance ledger entry.
  ///
  /// Returns the instance entry, live or archived: the RPC's
  /// `getLedgerEntries` surfaces archived entries as real entries.
  /// Throws [SmartAccountWalletNotFound] only for an invalid contract address
  /// or an empty lookup. Every exception from the lookup propagates unchanged
  /// so the caller can distinguish "not on-chain" from "inconclusive lookup".
  Future<LedgerEntry> _verifyContractExists(String contractId) async {
    try {
      checkContractAddress(contractId, 'The contract data owner');
    } on ArgumentError catch (e) {
      throw SmartAccountWalletException.notFound(
        'Invalid contract address: ${e.message}',
      );
    }
    final instanceEntry = await _kit.sorobanServer.getContractData(
      contractId,
      XdrSCVal.forLedgerKeyContractInstance(),
      XdrContractDataDurability.PERSISTENT,
    );
    if (instanceEntry == null) {
      throw SmartAccountWalletException.notFound(
        'Contract not found at address: $contractId',
      );
    }
    return instanceEntry;
  }

  /// Checks the code of the instance entry. On a refusal it disconnects the
  /// kit from the contract and removes its stored session. A decode failure
  /// throws [SmartAccountTransactionSubmissionFailed] with the decoder error as
  /// cause without disconnecting or removing a stored session: it says nothing
  /// about the code.
  Future<void> _requireAcceptedWalletCode(
    String contractId,
    LedgerEntry instanceEntry,
    dio.CancelToken? cancelToken,
  ) async {
    final XdrLedgerEntryData data;
    try {
      data = instanceEntry.ledgerEntryDataXdr;
    } catch (e) {
      throw SmartAccountTransactionException.submissionFailed(
        'Contract lookup failed for $contractId: failed to decode the instance entry',
        cause: e,
      );
    }
    final executable = data.contractData?.val.instance?.executable;
    try {
      ozCheckAcceptedWalletCode(_kit.config, contractId, executable);
    } on SmartAccountWalletCodeNotAccepted {
      ozCheckCancellation(cancelToken);
      await _kit.dropRefusedWallet(contractId);
      rethrow;
    }
  }

  Future<void> _clearRestoredSession(String contractId) async {
    try {
      await _kit.removeSessionIfFor(contractId);
    } catch (_) {
      // Non-critical: clearing is best-effort.
    }
  }

  // Private: wallet address, connection, and session persistence

  Future<String> _deriveWalletAddress(Uint8List credentialId) async {
    final deployer = await _kit.getDeployer();
    try {
      return SmartAccountUtils.deriveContractAddress(
        credentialId: credentialId,
        deployerPublicKey: deployer.accountId,
        networkPassphrase: _kit.config.networkPassphrase,
      );
    } on SmartAccountValidationException {
      rethrow;
    } on SmartAccountTransactionException {
      rethrow;
    } catch (e) {
      throw SmartAccountTransactionException.signingFailed(
        'Failed to derive contract address: $e',
        cause: e,
      );
    }
  }

  Future<void> _connect({
    required dio.CancelToken? cancelToken,
    required String credentialId,
    required String contractId,
  }) async {
    await _kit.setConnectedState(
      credentialId: credentialId,
      contractId: contractId,
    );
    _kit.events.emit(
      OZSmartAccountEventWalletConnected(
        contractId: contractId,
        credentialId: credentialId,
      ),
    );
    // Event listeners can cancel after the connection is established.
    ozCheckCancellation(cancelToken);
    await _saveSession(credentialId: credentialId, contractId: contractId);
  }

  Future<void> _saveSession({
    required String credentialId,
    required String contractId,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final session = OZStoredSession(
      credentialId: credentialId,
      contractId: contractId,
      connectedAt: now,
      expiresAt: now + _kit.config.sessionExpiryMs,
    );
    await _kit.getStorage().saveSession(session);
  }

  // Private: build deploy transaction

  /// Builds and simulates the deployment, then signs its submission carrier.
  ///
  /// Side-effect-free: callers handle failure-marking outside this method.
  /// A sign-only deployer signs only an address authorization entry, through
  /// [OZSmartAccountConfig.deployerSigner] when one is set. Any other
  /// deployer signs an envelope; on its relayer route the inner fee equals
  /// the resource fee because the relayer supplies the outer fee bump.
  ///
  /// [policies] carries the pre-validated and pre-encoded constructor
  /// policies for the default context rule (policy contract address to
  /// encoded install-param ScVal); an empty map
  /// installs none.
  Future<_DeployBuild> _buildDeployTransaction({
    required Uint8List publicKey,
    required Uint8List credentialId,
    required Map<String, XdrSCVal> policies,
    OZSubmissionMethod? forceMethod,
  }) async {
    final keyData = Uint8List(publicKey.length + credentialId.length)
      ..setRange(0, publicKey.length, publicKey)
      ..setRange(
        publicKey.length,
        publicKey.length + credentialId.length,
        credentialId,
      );

    final OZExternalSigner webauthnSigner;
    try {
      webauthnSigner = OZExternalSigner(
        _kit.config.webauthnVerifierAddress,
        keyData,
      );
    } catch (e) {
      throw SmartAccountTransactionException.signingFailed(
        'Failed to create WebAuthn signer: $e',
        cause: e,
      );
    }

    final XdrSCVal signersScVal;
    try {
      signersScVal = XdrSCVal.forVec(<XdrSCVal>[webauthnSigner.toScVal()]);
    } catch (e) {
      throw SmartAccountTransactionException.signingFailed(
        'Failed to convert signer to ScVal: $e',
        cause: e,
      );
    }

    // Policies installed on the default context rule, keyed by policy
    // contract address and sorted into the host's ScMap key order. The keys
    // were validated and the values encoded before this method runs.
    final policiesScVal = OZPolicyManager.policiesToScVal(policies);

    final constructorArgs = <XdrSCVal>[signersScVal, policiesScVal];

    final deployer = await _kit.getDeployer();
    final signOnly = await _kit.config.isSignOnlyDeployer(deployer);
    final salt = SmartAccountUtils.getContractSalt(credentialId);

    final deployerSCAddress = Address.forAccountId(deployer.accountId).toXdr();
    final contractIdPreimage = XdrContractIDPreimage.forAddress(
      deployerSCAddress,
      salt,
    );

    final wasmHashBytes = Util.hexToBytes(_kit.config.accountWasmHash);
    final contractExecutable = XdrContractExecutable.forWasm(wasmHashBytes);

    final createContractArgs = XdrCreateContractArgsV2(
      contractIdPreimage,
      contractExecutable,
      constructorArgs,
    );
    final hostFunction = XdrHostFunction(
      XdrHostFunctionType.HOST_FUNCTION_TYPE_CREATE_CONTRACT_V2,
    );
    hostFunction.createContractV2 = createContractArgs;

    final operation = InvokeHostFunctionOperation(
      HostFunction.fromXdr(hostFunction),
      auth: const <SorobanAuthorizationEntry>[],
    );
    if (!signOnly)
      operation.sourceAccount = MuxedAccount.fromAccountId(deployer.accountId);

    final Account deployerAccount;
    if (signOnly) {
      // The null account provides simulation input only, never sequence or fees.
      deployerAccount = ozSimulationSource();
    } else {
      try {
        final fetched = await _kit.sorobanServer.getAccount(deployer.accountId);
        if (fetched == null) {
          throw SmartAccountTransactionException.submissionFailed(
            'Deployer account not found: ${deployer.accountId}',
          );
        }
        deployerAccount = fetched;
      } catch (e) {
        if (e is SmartAccountTransactionException) rethrow;
        throw SmartAccountTransactionException.submissionFailed(
          'Failed to fetch deployer account: $e',
          cause: e,
        );
      }
    }

    final Transaction transaction;
    try {
      transaction = TransactionBuilder(deployerAccount)
          .setMaxOperationFee(AbstractTransaction.MIN_BASE_FEE)
          .addOperation(operation)
          .addMemo(Memo.none())
          .addPreconditions(
            buildTimeoutPreconditions(_kit.config.timeoutInSeconds),
          )
          .build();
    } catch (e) {
      throw SmartAccountTransactionException.signingFailed(
        'Failed to build transaction: $e',
        cause: e,
      );
    }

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
        'Failed to simulate deployment transaction: $e',
        cause: e,
      );
    }

    final simError = simulation.resultError ?? simulation.error?.message;
    if (simError != null && simError.isNotEmpty) {
      throw SmartAccountTransactionException.simulationFailedFor(
        'Simulation error: $simError',
        simulation,
      );
    }

    if (signOnly) {
      final auth = simulation.results?.singleOrNull?.auth ?? [];
      final latestLedger = simulation.latestLedger;
      if (transaction.operations.length != 1 ||
          transaction.operations.single is! InvokeHostFunctionOperation ||
          auth.length != 1 ||
          latestLedger == null) {
        throw SmartAccountTransactionException.submissionFailed(
          'Deploy simulation did not return one create-contract authorization entry',
        );
      }
      final SorobanAuthorizedInvocation invocation;
      try {
        invocation = SorobanAuthorizationEntry.fromBase64EncodedXdr(
          auth.single,
        ).rootInvocation;
      } catch (e) {
        throw SmartAccountTransactionException.submissionFailed(
          'Deploy simulation returned authorization for the wrong deployer',
          cause: e,
        );
      }
      final authorized = invocation.function.toXdr();
      final create =
          authorized.discriminant ==
              XdrSorobanAuthorizedFunctionType
                  .SOROBAN_AUTHORIZED_FUNCTION_TYPE_CREATE_CONTRACT_V2_HOST_FN
          ? authorized.createContractV2HostFn
          : null;
      if (create == null ||
          create.toBase64EncodedXdrString() !=
              createContractArgs.toBase64EncodedXdrString() ||
          invocation.subInvocations.isNotEmpty) {
        throw SmartAccountTransactionException.submissionFailed(
          'Deploy simulation returned authorization for the wrong deployer',
        );
      }
      final signed = SorobanAuthorizationEntry(
        SorobanCredentials.forAddressLegacy(
          Address.forAccountId(deployer.accountId),
          OZSecureNonce.generateBigInt(),
          latestLedger + Util.ledgersPerHour,
          XdrSCVal.forVoid(),
        ),
        invocation,
      );
      final deployerSigner = _kit.config.deployerSigner;
      if (deployerSigner == null) {
        signed.sign(deployer, Network(_kit.config.networkPassphrase));
      } else {
        await _signWithDeployerSigner(signed, deployerSigner, deployer);
      }
      return (
        transaction: null,
        relayerPayload: (func: hostFunction, auth: signed.toXdr()),
        creationArgs: createContractArgs,
      );
    }

    final minResourceFee = simulation.minResourceFee;
    if (minResourceFee == null) {
      throw SmartAccountTransactionException.submissionFailed(
        'Failed to get min resource fee from simulation',
      );
    }

    final useRelayer =
        ozResolveSubmissionMethod(_kit, forceMethod) ==
        OZSubmissionMethod.relayer;

    if (simulation.transactionData != null) {
      transaction.sorobanTransactionData = simulation.transactionData;
    }
    final sorobanAuth = simulation.getSorobanAuth();
    if (sorobanAuth != null) {
      transaction.setSorobanAuth(sorobanAuth);
    }

    if (useRelayer) {
      // why: the relayer wraps the inner transaction in a fee-bump, so the
      // inner fee must equal exactly the resource fee (the relayer pays the
      // base fee on the outer fee bump). Without this adjustment the
      // relayer-bumped envelope double-charges the base fee.
      transaction.fee = minResourceFee;
    } else {
      transaction.addResourceFee(minResourceFee);
    }

    try {
      transaction.sign(deployer, Network(_kit.config.networkPassphrase));
    } catch (e) {
      throw SmartAccountTransactionException.signingFailed(
        'Failed to sign transaction: $e',
        cause: e,
      );
    }

    return (
      transaction: transaction,
      relayerPayload: null,
      creationArgs: createContractArgs,
    );
  }

  /// Signs [entry] for [deployer] through [signer] and sets the signature
  /// once it is checked. With `autoSubmit` false the entry leaves the SDK
  /// unsimulated, so a bad signature must fail here.
  Future<void> _signWithDeployerSigner(
    SorobanAuthorizationEntry entry,
    OZDeployerSigner signer,
    KeyPair deployer,
  ) async {
    final stream = XdrDataOutputStream();
    XdrHashIDPreimage.encode(
      stream,
      entry.buildPreimage(Network(_kit.config.networkPassphrase)),
    );
    final preimage = Uint8List.fromList(stream.bytes);
    Never fail(String reason, [Object? cause]) =>
        throw SmartAccountTransactionException.signingFailed(
          'deployerSigner $reason',
          cause: cause,
        );
    final OZSignAuthEntryResult result;
    try {
      result = await signer.signAuthEntry(
        base64Encode(preimage),
        options: OZSignAuthEntryOptions(
          networkPassphrase: _kit.config.networkPassphrase,
          address: deployer.accountId,
        ),
      );
    } catch (e) {
      fail('failed to sign the deployment authorization: $e', e);
    }
    Uint8List? signature;
    try {
      signature = base64Decode(result.signedAuthEntry);
    } on FormatException {
      signature = null;
    }
    if (signature == null || signature.length != 64) {
      fail('returned no 64-byte base64 signature');
    }
    final signerAddress = result.signerAddress;
    if (signerAddress != null && signerAddress != deployer.accountId) {
      fail(
        'reported the signer ${keyForMessage(signerAddress)} instead of the '
        'deployer ${deployer.accountId}',
      );
    }
    if (!deployer.verify(Util.hash(preimage), signature)) {
      fail('signature does not verify for ${deployer.accountId}');
    }
    entry.credentials.addressCredentials!.signature = XdrSCVal.forVec([
      AccountEd25519Signature(deployer.xdrPublicKey, signature).toXdrSCVal(),
    ]);
  }

  // Private: submit deploy transaction

  /// Submits a deployment carrier and polls for on-chain confirmation.
  /// Records a failed outcome on rejection or on-chain failure, and a pending
  /// outcome when confirmation is uncertain, unless [cancelToken] is cancelled. Returns
  /// the transaction hash once the confirmed transaction holds exactly the
  /// built wallet creation.
  Future<String> _submitDeployTransaction({
    required Transaction? transaction,
    required _DeployAuthorization? relayerPayload,
    required XdrCreateContractArgsV2 expectedCreation,
    required String credentialIdBase64url,
    OZSubmissionMethod? forceMethod,
    dio.CancelToken? cancelToken,
  }) async {
    await _requireDeploymentRoute(forceMethod);
    final useRelayer =
        ozResolveSubmissionMethod(_kit, forceMethod) ==
        OZSubmissionMethod.relayer;

    final String transactionHash;
    if (useRelayer) {
      final relayer = _kit.relayerClient;
      if (relayer == null) {
        throw SmartAccountTransactionException.submissionFailed(
          'Relayer was selected but no relayer is configured',
        );
      }
      final OZRelayerResponse relayerResponse;
      try {
        relayerResponse = relayerPayload != null
            ? await relayer.send(relayerPayload.func, [
                relayerPayload.auth,
              ], cancelToken: cancelToken)
            : await relayer.sendXdr(
                transaction!.toEnvelopeXdr(),
                cancelToken: cancelToken,
              );
      } catch (e) {
        await _recordDeploymentOutcome(
          credentialId: credentialIdBase64url,
          error: 'Relayer submission failed: $e',
          cancelToken: cancelToken,
        );
        throw SmartAccountTransactionException.submissionFailed(
          'Failed to submit deployment via relayer: $e',
          cause: e,
        );
      }

      if (!relayerResponse.success) {
        final errorMsg = relayerResponse.error ?? 'Relayer submission failed';
        await _recordDeploymentOutcome(
          credentialId: credentialIdBase64url,
          error: 'Relayer error: $errorMsg',
          cancelToken: cancelToken,
        );
        throw SmartAccountTransactionException.submissionFailed(
          'Deployment relayer error: $errorMsg',
        );
      }

      final hash = relayerResponse.hash;
      if (hash == null || hash.isEmpty) {
        await _failDeployment(
          credentialIdBase64url,
          'No transaction hash returned from relayer',
          cancelToken,
        );
      }
      transactionHash = hash;
    } else {
      // A custom deployer supplies the sequence and fees for RPC submission.
      final SendTransactionResponse sendResult;
      try {
        sendResult = await _kit.sorobanServer.sendTransaction(transaction!);
      } catch (e) {
        ozCheckCancellation(cancelToken, e);
        await _recordDeploymentOutcome(
          credentialId: credentialIdBase64url,
          error: 'Failed to send transaction: $e',
          cancelToken: cancelToken,
        );
        throw SmartAccountTransactionException.submissionFailed(
          'Failed to send deployment transaction: $e',
          cause: e,
        );
      }

      // A PENDING submission was accepted into the network's transaction
      // queue and a DUPLICATE one names a transaction already in that queue,
      // so both poll to the true outcome below. Any other status reports a
      // submission the network did not queue, so polling its hash cannot
      // find a result.
      final sendStatus = sendResult.status;
      if (sendStatus != SendTransactionResponse.STATUS_PENDING &&
          sendStatus != SendTransactionResponse.STATUS_DUPLICATE) {
        var error = 'Deployment transaction failed with status: $sendStatus';
        if (sendResult.errorResultXdr != null) {
          error +=
              ', error transaction result xdr: ${sendResult.errorResultXdr}';
        }
        await _recordDeploymentOutcome(
          credentialId: credentialIdBase64url,
          error: error,
          cancelToken: cancelToken,
        );
        throw SmartAccountTransactionException.submissionFailed(error);
      }

      final hash = sendResult.hash;
      if (hash == null || hash.isEmpty) {
        await _failDeployment(
          credentialIdBase64url,
          'No transaction hash returned from submission',
          cancelToken,
        );
      }
      transactionHash = hash;
    }

    // Hand-rolled poll loop — 10 attempts × 2-second delay.
    //
    // why: deploy operations finalise faster than complex contract calls;
    // a tighter polling budget (20s) is appropriate. The transaction-result
    // pipeline uses the SDK's pollTransaction with a longer 90s budget.
    var confirmed = false;
    for (var attempt = 1; attempt <= 10; attempt++) {
      await _cancellableDelay(const Duration(milliseconds: 2000), cancelToken);

      final GetTransactionResponse txStatus;
      try {
        txStatus = await _kit.sorobanServer.getTransaction(transactionHash);
      } catch (e) {
        ozCheckCancellation(cancelToken, e);
        if (attempt < 10) continue;
        await _recordDeploymentOutcome(
          credentialId: credentialIdBase64url,
          error:
              'Deployment confirmation timed out (transaction $transactionHash)',
          transactionHash: transactionHash,
          status: OZCredentialDeploymentStatus.pending,
          cancelToken: cancelToken,
        );
        throw SmartAccountTransactionException.timeout(
          details:
              'Deployment confirmation timed out (transaction $transactionHash)',
        );
      }

      switch (txStatus.status) {
        case GetTransactionResponse.STATUS_SUCCESS:
          await _confirmWalletCreation(
            txStatus,
            transactionHash: transactionHash,
            expectedCreation: relayerPayload == null
                ? expectedCreation
                : relayerPayload.func.createContractV2!,
            credentialId: credentialIdBase64url,
            cancelToken: cancelToken,
          );
          confirmed = true;
          break;
        case GetTransactionResponse.STATUS_FAILED:
          await _recordDeploymentOutcome(
            credentialId: credentialIdBase64url,
            error:
                '${txStatus.resultXdr ?? 'Deployment failed on-chain'} (transaction $transactionHash)',
            transactionHash: transactionHash,
            cancelToken: cancelToken,
          );
          throw SmartAccountTransactionException.submissionFailed(
            'Deployment failed: ${txStatus.resultXdr ?? 'unknown'} (transaction $transactionHash)',
          );
        default:
          // NOT_FOUND or unknown — continue polling.
          continue;
      }

      if (confirmed) break;
    }

    if (!confirmed) {
      await _recordDeploymentOutcome(
        credentialId: credentialIdBase64url,
        error:
            'Deployment confirmation timed out (transaction $transactionHash)',
        transactionHash: transactionHash,
        status: OZCredentialDeploymentStatus.pending,
        cancelToken: cancelToken,
      );
      throw SmartAccountTransactionException.timeout(
        details:
            'Deployment confirmation timed out (transaction $transactionHash)',
      );
    }

    return transactionHash;
  }

  Future<void> _recordDeploymentOutcome({
    required String credentialId,
    required String error,
    required dio.CancelToken? cancelToken,
    OZCredentialDeploymentStatus status = OZCredentialDeploymentStatus.failed,
    String? transactionHash,
  }) async {
    // Cancellation preserves the credential's status until marking has started.
    ozCheckCancellation(cancelToken);
    try {
      await _credentialManager.recordDeploymentOutcome(
        credentialId: credentialId,
        error: error,
        status: status,
        transactionHash: transactionHash,
      );
    } catch (e) {
      ozCheckCancellation(cancelToken, e);
      // Non-critical: failure-marking is best-effort.
    }
  }

  Future<Never> _failDeployment(
    String credentialId,
    String reason,
    dio.CancelToken? cancelToken, {
    String? transactionHash,
  }) async {
    await _recordDeploymentOutcome(
      credentialId: credentialId,
      error: reason,
      cancelToken: cancelToken,
      transactionHash: transactionHash,
      status: transactionHash == null
          ? OZCredentialDeploymentStatus.failed
          : OZCredentialDeploymentStatus.pending,
    );
    throw SmartAccountTransactionException.submissionFailed(reason);
  }

  Future<void> _confirmWalletCreation(
    GetTransactionResponse response, {
    required String transactionHash,
    required XdrCreateContractArgsV2 expectedCreation,
    required String credentialId,
    required dio.CancelToken? cancelToken,
  }) async {
    final unavailable =
        'The confirmed deployment transaction is unavailable (transaction $transactionHash)';
    final xdr = response.envelopeXdr;
    if (xdr == null) {
      await _failDeployment(
        credentialId,
        unavailable,
        cancelToken,
        transactionHash: transactionHash,
      );
    }

    final XdrTransactionEnvelope envelope;
    try {
      envelope = XdrTransactionEnvelope.fromBase64EncodedXdrString(xdr);
    } catch (_) {
      await _failDeployment(
        credentialId,
        unavailable,
        cancelToken,
        transactionHash: transactionHash,
      );
    }

    final wrongCreation =
        'The confirmed transaction does not contain the expected wallet deployment (transaction $transactionHash)';
    // V0 has no Soroban data and cannot contain a wallet creation.
    if (envelope.discriminant == XdrEnvelopeType.ENVELOPE_TYPE_TX_V0) {
      await _failDeployment(
        credentialId,
        wrongCreation,
        cancelToken,
        transactionHash: transactionHash,
      );
    }

    final tagged = XdrTransactionSignaturePayloadTaggedTransaction(
      envelope.discriminant,
    );
    final List<XdrOperation> operations;
    if (envelope.discriminant == XdrEnvelopeType.ENVELOPE_TYPE_TX) {
      tagged.tx = envelope.v1!.tx;
      operations = envelope.v1!.tx.operations;
    } else {
      tagged.feeBump = envelope.feeBump!.tx;
      operations = envelope.feeBump!.tx.innerTx.v1!.tx.operations;
    }
    // The decoded XDR encodes to the bytes the network hashed; a parsed
    // Transaction re-encodes its own objects.
    final payload = XdrTransactionSignaturePayload(
      XdrHash(Network(_kit.config.networkPassphrase).networkId),
      tagged,
    );
    final payloadStream = XdrDataOutputStream();
    XdrTransactionSignaturePayload.encode(payloadStream, payload);
    final actualHash = Util.bytesToHex(
      Util.hash(Uint8List.fromList(payloadStream.bytes)),
    );
    if (actualHash != transactionHash.toLowerCase()) {
      await _failDeployment(
        credentialId,
        'The confirmed deployment envelope has the wrong transaction hash (transaction $transactionHash)',
        cancelToken,
        transactionHash: transactionHash,
      );
    }

    Uint8List encodeCreation(XdrCreateContractArgsV2 args) {
      final stream = XdrDataOutputStream();
      XdrCreateContractArgsV2.encode(stream, args);
      return Uint8List.fromList(stream.bytes);
    }

    final expectedEncoding = encodeCreation(expectedCreation);
    final matches = operations.where((operation) {
      final function = operation.body.invokeHostFunctionOp?.function;
      return function?.type ==
              XdrHostFunctionType.HOST_FUNCTION_TYPE_CREATE_CONTRACT_V2 &&
          Util.constantTimeEquals(
            encodeCreation(function!.createContractV2!),
            expectedEncoding,
          );
    }).length;
    if (matches != 1) {
      await _failDeployment(
        credentialId,
        wrongCreation,
        cancelToken,
        transactionHash: transactionHash,
      );
    }
  }

  // Private: post-deploy contract visibility wait

  /// Polls the Soroban RPC until the deployed smart-account contract instance
  /// identified by [contractId] is visible as a persistent contract-data
  /// ledger entry, then returns.
  ///
  /// The deploy transaction confirms once the network applies it, but the
  /// Soroban RPC simulation endpoint can lag behind by one or more ledger
  /// closes under testnet congestion. Simulating against the contract (as the
  /// autoFund flow does via `fundWallet`) before the RPC has applied the deploy
  /// ledger fails because the contract instance is not yet in the RPC's view,
  /// so callers must wait until the RPC sees the instance entry.
  ///
  /// [SorobanServer.getContractData] queries the RPC's `getLedgerEntries` for
  /// the contract's instance ledger key (the contract-data entry keyed by
  /// [XdrSCVal.forLedgerKeyContractInstance] under
  /// [XdrContractDataDurability.PERSISTENT]). It returns `null` while the entry
  /// is not yet present; a non-null result is the visibility signal polled
  /// here. The poll runs every [pollInterval] up to [timeout]; both default to
  /// the [OZConstants.rpcVisibilityPollIntervalMs] /
  /// [OZConstants.rpcVisibilityTimeoutSeconds] budgets and are overridable so
  /// the behaviour can be exercised in tests.
  ///
  /// RPC exceptions, including JSON-RPC error answers, are treated as
  /// transient and retried until the deadline, except for cancellation.
  /// The most recent exception is attached to the timeout error as its cause.
  ///
  /// [cancelToken] is observed before each poll, during each inter-poll sleep,
  /// on a read exception, and before the timeout. A cancelled token or a Dio
  /// cancellation (the read error itself or the first Dio cancellation along
  /// its [SmartAccountException.cause] chain) throws
  /// [SmartAccountTransactionSubmissionFailed] without retrying.
  /// Returns the instance entry that ended the wait. Throws
  /// [SmartAccountTransactionException.timeout] when the contract does not
  /// become visible within [timeout].
  @visibleForTesting
  Future<LedgerEntry> waitForContractVisibleToRpc(
    String contractId,
    dio.CancelToken? cancelToken, {
    Duration pollInterval = const Duration(
      milliseconds: OZConstants.rpcVisibilityPollIntervalMs,
    ),
    Duration timeout = const Duration(
      seconds: OZConstants.rpcVisibilityTimeoutSeconds,
    ),
  }) async {
    final deadline = _now().add(timeout);
    Object? lastError;
    while (true) {
      ozCheckCancellation(cancelToken);
      try {
        checkContractDataOwnerAsFormat(contractId);
        final entry = await _kit.sorobanServer.getContractData(
          contractId,
          XdrSCVal.forLedgerKeyContractInstance(),
          XdrContractDataDurability.PERSISTENT,
        );
        if (entry != null) {
          return entry;
        }
      } on Exception catch (e) {
        ozCheckCancellation(cancelToken, e);
        // Transient RPC exceptions are treated as "not yet visible" and
        // retried until the deadline; the most recent one is surfaced as the
        // timeout cause. The production caller always passes a freshly-deployed
        // contractId, so in practice these are RPC-level failures (congestion,
        // 5xx). Error subclasses (programmer/RPC-client bugs) are not caught
        // here, so they propagate immediately instead of being masked for the
        // full timeout budget.
        lastError = e;
      }
      if (!_now().isBefore(deadline)) {
        break;
      }
      await _cancellableDelay(pollInterval, cancelToken);
    }
    ozCheckCancellation(cancelToken);
    final timeoutLabel = timeout.inSeconds >= 1
        ? '${timeout.inSeconds}s'
        : '${timeout.inMilliseconds}ms';
    throw SmartAccountTransactionException.timeout(
      details:
          'Smart-account contract ${keyForMessage(contractId)} not visible to the Soroban '
          'RPC within $timeoutLabel after deployment; testnet propagation may '
          'be delayed. Retry shortly.',
      cause: lastError,
    );
  }

  // Private: cancellation plumbing

  /// Sleeps for [duration] while observing [cancelToken]. Throws via
  /// [ozCheckCancellation] when the wait races a cancellation.
  Future<void> _cancellableDelay(
    Duration duration,
    dio.CancelToken? cancelToken,
  ) async {
    if (cancelToken == null) {
      await _delay(duration);
      return;
    }
    final end = _now().add(duration);
    while (_now().isBefore(end)) {
      ozCheckCancellation(cancelToken);
      final remaining = end.difference(_now());
      final step = remaining < const Duration(milliseconds: 100)
          ? remaining
          : const Duration(milliseconds: 100);
      await _delay(step);
    }
    ozCheckCancellation(cancelToken);
  }

  /// Draws from the shared cached CSPRNG via [OZSecureNonce.bytes].
  Uint8List _secureRandomBytes(int length) => OZSecureNonce.bytes(length);
}

// File-private helpers

int _byteListContentHash(Uint8List bytes) {
  var hash = 1;
  for (final b in bytes) {
    hash = 0x1fffffff & (31 * hash + (b & 0xFF));
  }
  return hash;
}

bool _stringListEquals(List<String> a, List<String> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

// File-private sealed types for the cascade-stage helpers

/// Outcome of the indexer-resolution stage. Either a single verified
/// candidate contractId or a list of candidates that all verified.
sealed class _IndexerResolved {
  const _IndexerResolved();
}

final class _IndexerResolvedSingle extends _IndexerResolved {
  const _IndexerResolvedSingle(this.contractId);
  final String contractId;
}

final class _IndexerResolvedAmbiguous extends _IndexerResolved {
  const _IndexerResolvedAmbiguous(this.candidates);
  final List<String> candidates;
}

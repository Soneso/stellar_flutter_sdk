// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:dio/dio.dart' as dio;
import 'package:meta/meta.dart';

import '../../account.dart';
import '../../invoke_host_function_operation.dart';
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
import 'oz_wallet_provenance.dart';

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
///
/// A non-null [sessionSaveError] means the kit is connected to the new
/// wallet but its session was not confirmed as saved.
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
    this.sessionSaveError,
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

  /// The [SmartAccountStorageWriteFailed] that the session save after the
  /// confirmed creation threw, when the call was not cancelled; `null` when
  /// the session was saved or `autoSubmit` was false.
  ///
  /// When set, the kit is connected to the new wallet and usable in this
  /// process, but the session was not confirmed as saved, so the next app
  /// start may not restore this wallet by itself.
  final SmartAccountStorageException? sessionSaveError;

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
        nickname == other.nickname &&
        sessionSaveError?.code == other.sessionSaveError?.code &&
        sessionSaveError?.message == other.sessionSaveError?.message;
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
    result = 31 * result + (sessionSaveError?.code.hashCode ?? 0);
    result = 31 * result + (sessionSaveError?.message.hashCode ?? 0);
    return result;
  }
}

/// Result of deploying a previously-pending credential.
///
/// Returned by [OZWalletOperations.deployPendingCredential] when retrying a
/// failed or deferred wallet deployment. A non-null [sessionSaveError] means
/// the kit is connected to the wallet but its session was not confirmed as
/// saved.
class OZDeployPendingResult {
  /// Constructs a deploy-pending result.
  const OZDeployPendingResult({
    required this.contractId,
    this.signedTransactionXdr,
    this.relayerPayload,
    this.fundResult,
    this.transactionHash,
    this.sessionSaveError,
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

  /// The [SmartAccountStorageWriteFailed] that the session save after the
  /// confirmed creation threw, when the call was not cancelled; `null` when
  /// the session was saved or `autoSubmit` was false.
  ///
  /// When set, the kit is connected to the wallet and usable in this
  /// process, but the session was not confirmed as saved, so the next app
  /// start may not restore this wallet by itself.
  final SmartAccountStorageException? sessionSaveError;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! OZDeployPendingResult) return false;
    return contractId == other.contractId &&
        signedTransactionXdr == other.signedTransactionXdr &&
        relayerPayload == other.relayerPayload &&
        fundResult == other.fundResult &&
        transactionHash == other.transactionHash &&
        sessionSaveError?.code == other.sessionSaveError?.code &&
        sessionSaveError?.message == other.sessionSaveError?.message;
  }

  @override
  int get hashCode => Object.hash(
    contractId,
    signedTransactionXdr,
    relayerPayload,
    fundResult,
    transactionHash,
    sessionSaveError?.code,
    sessionSaveError?.message,
  );
}

/// Result of a wallet connection attempt.
///
/// `connectWallet` returns one of two arms:
///
/// - [OZConnectWalletConnected]: a single contract was resolved for the
///   credential. The kit's connection state has been set and a session has
///   been saved. When the passkey's approved record belongs to another
///   wallet, the kit clears the stored session and connects without one.
/// - [OZConnectWalletAmbiguous]: contracts exist at more than one address
///   derived from the passkey for the configured deployer and
///   `acceptedDeployers`. The kit's connection state has NOT been set: the
///   caller lets the user pick a contract and calls `connectWallet` again
///   with the chosen `contractId`, which verifies it.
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

  /// The derived addresses that hold a contract. They are not verified.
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
/// Use this with multi-signer flows that need pre-authenticated signatures.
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
/// | credentialId and/or contractId       | Direct connection; skips session check; WebAuthn without an approval on this device |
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

  /// Connect directly with this credential ID. Without [contractId] its
  /// stored record or its derived addresses name the wallet.
  final String? credentialId;

  /// Connect directly to this contract. Must be accompanied by
  /// [credentialId]; supplying [contractId] alone is rejected.
  final String? contractId;

  /// Force fresh WebAuthn authentication, bypassing session restore; with
  /// [credentialId], also when this device approved the wallet.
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
/// - Wallet connection via session restoration or a passkey, verified
///   against the wallet's birth or this device's approval.
/// - Standalone passkey authentication for multi-signer flows.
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
  /// The credential record is kept. Once the network confirms that the
  /// submitted transaction holds exactly this wallet creation, the record
  /// becomes approved (status `deployed` with the birth WASM hash); then the
  /// kit connects, emits [OZSmartAccountEventWalletConnected] and saves a
  /// session. When that session save throws [SmartAccountStorageWriteFailed]
  /// and the call is not cancelled, the call still returns, funds with
  /// [autoFund], and reports the error in
  /// [OZCreateWalletResult.sessionSaveError]; other errors of the save
  /// throw. The wallet is then connected and usable in this process, but the
  /// next app start may not restore it by itself. With [autoSubmit] `false`
  /// the kit does not connect. A creation that cannot have landed marks the
  /// record `failed`, unless the address already holds a contract; an
  /// uncertain one leaves it `pending` with the transaction hash.
  ///
  /// [autoFund] requires [autoSubmit] to be `true` and a non-null
  /// [nativeTokenContract]; funding uses Friendbot and is testnet-only.
  /// Funding and visibility failures are returned in [OZCreateWalletResult.fundResult]
  /// after a confirmed deployment, with the wallet connected. Cancellation
  /// throws.
  ///
  /// The optional [policies] map installs policies on the new wallet's
  /// default context rule at deploy time (through the account constructor),
  /// keyed by policy contract address (C...) with the policy's install
  /// parameters as the value. When `null`,
  /// [OZSmartAccountConfig.defaultPolicies] applies; a map must equal
  /// `defaultPolicies` or one of [OZSmartAccountConfig.acceptedPolicySets],
  /// so that every device accepts the wallet. Checked before the passkey
  /// ceremony, so a refused policy configuration fails without creating an
  /// orphaned credential; it throws [SmartAccountInvalidInput].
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

    // The policies are checked before the passkey ceremony, so a refused
    // configuration never orphans a freshly created credential.
    final encodedPolicies = _creationPolicies(policies);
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
    final keyData = ozWebAuthnKeyData(
      publicKey,
      registrationResult.credentialId,
    );

    final contractId = await _deriveWalletAddress(
      registrationResult.credentialId,
    );

    final credentialIdBase64url = ozBase64UrlEncode(
      registrationResult.credentialId,
    );

    final credential = OZStoredCredential(
      credentialId: credentialIdBase64url,
      publicKey: publicKey,
      contractId: contractId,
      isPrimary: true,
      nickname: userName,
      transports: registrationResult.transports,
      deviceType: registrationResult.deviceType,
      backedUp: registrationResult.backedUp,
    );
    try {
      await _credentialManager.saveNewRecord(credential);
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

    _kit.events.emit(
      OZSmartAccountEventCredentialCreated(credential: credential),
    );

    ozCheckCancellation(cancelToken);

    final deployment = await _buildCreation(
      keyData: keyData,
      credentialId: registrationResult.credentialId,
      contractId: contractId,
      policies: encodedPolicies,
      forceMethod: forceMethod,
      cancelToken: cancelToken,
    );
    final signedTxXdr = deployment.transaction?.toEnvelopeXdrBase64();

    String? transactionHash;
    OZFundWalletResult? fundResult;
    SmartAccountStorageException? sessionSaveError;
    if (autoSubmit) {
      ozCheckCancellation(cancelToken);
      transactionHash = await _submitCreation(
        deployment: deployment,
        credentialId: credentialIdBase64url,
        contractId: contractId,
        forceMethod: forceMethod,
        cancelToken: cancelToken,
      );
      // A cancelled confirmation must leave the previous connection intact.
      ozCheckCancellation(cancelToken);
      sessionSaveError = await _connectCreatedWallet(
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
      sessionSaveError: sessionSaveError,
    );
  }

  // Public API: connect wallet

  /// Connects to an existing smart account wallet.
  ///
  /// Returns an [OZConnectWalletResult] on success, or `null` when no valid
  /// session exists and neither [OZConnectWalletOptions.prompt] nor
  /// [OZConnectWalletOptions.fresh] is set.
  ///
  /// The wallet is the named contract, the wallet of the passkey's record,
  /// or the one address derived from the passkey for the configured
  /// deployer and `acceptedDeployers` that holds a contract; several give
  /// [OZConnectWalletAmbiguous] without setting connection state. Every
  /// connect checks the wallet's code and the passkey's context rule on
  /// chain: rule 0 for the wallet's birth signer, the stored rule for an
  /// added passkey. With this device's approval of the wallet in the
  /// passkey's record, that is all. Otherwise the kit verifies the wallet's
  /// creation transaction (from the record's hash, else the indexer, read
  /// through RPC and Horizon) and a fresh WebAuthn assertion through the
  /// configured verifier, then stores the approval. The record is saved
  /// before the session. When the connect saves a session, it saves it
  /// before it connects the kit and emits
  /// [OZSmartAccountEventWalletConnected], so a failed session write keeps
  /// the previous connection. An approval of another wallet in the record
  /// stays, and the connect then saves no session.
  ///
  /// A session restore connects only with an approval or an addition marker
  /// of this device. A session that lacks both stays stored, expired or not,
  /// and the restore makes no network read: a connection with its credential
  /// and contract ends, then [OZSmartAccountEventWalletDisconnected] is
  /// emitted. An expired session with either, and a restore refused as below
  /// or whose wallet is gone, end the session: it is
  /// cleared, a connection with its credential and contract ends, then
  /// [OZSmartAccountEventSessionExpired] is emitted for an expired session
  /// and [OZSmartAccountEventWalletDisconnected] when the connection ended.
  /// The restore then returns `null`, or prompts with
  /// [OZConnectWalletOptions.prompt]. A connection that replaced the
  /// restored one while the restore ran stays, as does a stored session
  /// replaced before the restore reads it a second time; a session saved
  /// after that read can be cleared. Other errors propagate without this
  /// cleanup. A failed storage call leaves the stored session as the adapter
  /// left it.
  ///
  /// The optional [cancelToken] follows the cancellation rules of
  /// [OZWalletOperations]. A cancellation after the session write ends the
  /// call once the kit is connected and the event emitted.
  ///
  /// Throws [SmartAccountWalletProvenanceUnverified] when the wallet's birth
  /// cannot be verified, [SmartAccountWalletOwnershipUnverified] when the
  /// passkey does not prove that it is the wallet's signer,
  /// [SmartAccountWalletIndexerBehind] when the indexer has not caught up
  /// with the wallet, and [SmartAccountWalletCodeNotAccepted] if the smart
  /// account runs code that is not in `acceptedWasmHashes`. An explicit or
  /// prompted connect refused with the provenance, ownership or code error
  /// ends the connection to that wallet; a connection to another wallet
  /// stays. [SmartAccountWalletIndexerBehind] propagates without cleanup. A
  /// session restore handles refusals as described above. Throws
  /// [SmartAccountWalletNotFound] when no wallet is on chain. A failed request and a failed storage read throw
  /// and keep the session. A failed session write, and a restore's failed
  /// clear of the session, throw the storage error and emit no event.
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

    final credentialId = options.credentialId;
    final contractId = options.contractId;
    if (credentialId != null || contractId != null) {
      if (credentialId == null) {
        throw SmartAccountValidationException.invalidInput(
          'contractId',
          'contractId option requires credentialId to be provided',
        );
      }
      final canonicalId = ozCanonicalCredentialId(credentialId);
      if (contractId != null) {
        requireContractAddress(contractId, fieldName: 'contractId');
      }
      return _connectPasskey(
        credentialId: canonicalId,
        namedContract: contractId,
        record: await _credentialManager.getCredential(canonicalId),
        assertion: null,
        fresh: options.fresh,
        cancelToken: cancelToken,
      );
    }

    if (!options.fresh) {
      final restored = await _restoreSession(cancelToken);
      if (restored != null || !options.prompt) return restored;
    }

    final assertion = await OZWalletProvenance(
      _kit,
    ).requestAssertion(null, cancelToken: cancelToken);
    final promptedId = ozBase64UrlEncode(assertion.result.credentialId);
    return _connectPasskey(
      credentialId: promptedId,
      namedContract: null,
      record: await _credentialManager.getCredential(promptedId),
      assertion: assertion,
      fresh: false,
      cancelToken: cancelToken,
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
  /// It checks the address, the contract's existence and its code only. It
  /// verifies neither the wallet's birth nor that any passkey controls the
  /// wallet, so an app must not show such a wallet as a verified deposit
  /// address. A passkey that signs through this connection with
  /// `selectedSigners` passed no connect check. It is the only access to a
  /// wallet that [connectWallet] refuses. The connection carries no
  /// credential and saves no session, which marks it as unverified;
  /// [OZSignerManager.addNewPasskeySigner] and
  /// [OZSignerManager.confirmPasskeySigner] are refused on it.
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

  // Public API: authenticate passkey

  /// Authenticates with a passkey without connecting to a wallet.
  ///
  /// Performs a WebAuthn authentication ceremony and returns the credential
  /// ID, normalised signature, and public key (when available locally)
  /// without modifying the kit's connection state.
  ///
  /// Use it for multi-signer operations that need a signature but not a
  /// connected wallet state.
  ///
  /// The result is no proof for a connect, which runs its own ceremony.
  ///
  /// The optional [cancelToken] follows the cancellation rules of
  /// [OZWalletOperations].
  ///
  /// Throws [SmartAccountStorageReadFailed] when reading the stored transport
  /// hints or the public key fails.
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
        final credentialId = ozCanonicalCredentialId(rawCredIdStr);
        final stored = await _credentialManager.getCredential(credentialId);
        allowCredentials.add(
          WebAuthnAllowCredential(
            id: ozBase64UrlDecode(credentialId),
            transports: stored?.transports,
          ),
        );
      }
    }

    final authenticationResult = await ozWebAuthnAuthenticate(
      webauthnProvider,
      challenge: challengeData,
      allowCredentials: allowCredentials,
      cancelToken: cancelToken,
    );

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

    final webAuthnSignature = ozWebAuthnSignature(authenticationResult);
    final storedCredential = await _credentialManager.getCredential(
      credentialIdBase64url,
    );

    return OZAuthenticatePasskeyResult(
      credentialId: credentialIdBase64url,
      signature: webAuthnSignature,
      publicKey: storedCredential?.publicKey ?? Uint8List(0),
    );
  }

  // Public API: deploy pending credential

  /// Deploys a wallet from a previously-created pending credential.
  ///
  /// Use this to retry a failed deployment, or to submit a wallet that was
  /// created with `autoSubmit = false`. The credential must exist in local
  /// storage with a valid public key, without this device's approval of a
  /// wallet and without a context rule ID; its stored `contractId` must be
  /// empty or the address derived from the credential ID and the configured
  /// deployer. Other records throw [SmartAccountCredentialInvalid].
  ///
  /// The record follows the creation as in
  /// [OZWalletOperations.createWallet]: approved once the network confirms
  /// the wallet creation, then the kit connects; with [autoSubmit] `false`
  /// it does not connect. A session save that throws
  /// [SmartAccountStorageWriteFailed] is reported in
  /// [OZDeployPendingResult.sessionSaveError] unless the call is cancelled,
  /// as for `createWallet`.
  ///
  /// The optional [policies] map installs policies on the wallet's default
  /// context rule at deploy time (through the account constructor), keyed
  /// by policy contract address (C...). When `null`,
  /// [OZSmartAccountConfig.defaultPolicies] applies; a map must equal
  /// `defaultPolicies` or one of [OZSmartAccountConfig.acceptedPolicySets]
  /// and is checked before any storage or network access. Constructor
  /// arguments are not part of the contract-address preimage, so the derived
  /// address is unchanged by the policies.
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

    // The policies are checked before any storage or network access.
    final encodedPolicies = _creationPolicies(policies);
    final canonicalId = ozCanonicalCredentialId(credentialId);

    ozCheckCancellation(cancelToken);

    final credential = await _credentialManager.getCredential(canonicalId);
    if (credential == null) {
      throw SmartAccountCredentialException.notFound(canonicalId);
    }

    final credentialIdBytes = ozBase64UrlDecode(canonicalId);
    final keyData = ozWebAuthnKeyData(credential.publicKey, credentialIdBytes);
    final contractId = await _deriveWalletAddress(credentialIdBytes);
    final storedContractId = credential.contractId ?? '';
    // Deploying the record of an added passkey or of a verified wallet would
    // create a second wallet and lose the record; the rebuilt creation uses
    // the configured deployer, so another stored address names another
    // contract.
    final refusal = ozIsApproved(credential)
        ? 'this device approved it for wallet ${keyForMessage(storedContractId)}'
        : credential.contextRuleId != null
        ? 'it marks a passkey added to wallet ${keyForMessage(storedContractId)}'
        : storedContractId.isNotEmpty && storedContractId != contractId
        ? 'its contractId (${keyForMessage(storedContractId)}) is not the '
              'address derived for the configured deployer ($contractId)'
        : null;
    if (refusal != null) {
      throw SmartAccountCredentialException.invalid(
        "Refusing to deploy credential '$canonicalId': $refusal.",
      );
    }

    _requireDeploymentSigning();
    if (autoSubmit) await _requireDeploymentRoute(forceMethod);

    final deployment = await _buildCreation(
      keyData: keyData,
      credentialId: credentialIdBytes,
      contractId: contractId,
      policies: encodedPolicies,
      forceMethod: forceMethod,
      cancelToken: cancelToken,
    );
    final signedTxXdr = deployment.transaction?.toEnvelopeXdrBase64();

    if (!autoSubmit) {
      return OZDeployPendingResult(
        contractId: contractId,
        signedTransactionXdr: signedTxXdr,
        relayerPayload: _encodeDeploymentPayload(deployment.relayerPayload),
      );
    }

    ozCheckCancellation(cancelToken);

    final hash = await _submitCreation(
      deployment: deployment,
      credentialId: canonicalId,
      contractId: contractId,
      forceMethod: forceMethod,
      cancelToken: cancelToken,
    );
    // A cancelled confirmation must leave the previous connection intact.
    ozCheckCancellation(cancelToken);
    final sessionSaveError = await _connectCreatedWallet(
      credentialId: canonicalId,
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

    return OZDeployPendingResult(
      contractId: contractId,
      signedTransactionXdr: signedTxXdr,
      relayerPayload: _encodeDeploymentPayload(deployment.relayerPayload),
      transactionHash: hash,
      fundResult: fundResult,
      sessionSaveError: sessionSaveError,
    );
  }

  /// Validates and encodes the constructor policies of a creation:
  /// [policies], or `defaultPolicies` when `null`. Every device verifies a
  /// wallet's birth against `defaultPolicies` and `acceptedPolicySets`, so
  /// other policies are refused.
  XdrSCVal _creationPolicies(Map<String, OZPolicyInstallParams>? policies) {
    if (policies == null) return _kit.config.encodedDefaultPolicies;
    requireValidPolicies(policies);
    final encoded = OZPolicyManager.policiesToScVal({
      for (final entry in policies.entries) entry.key: entry.value.toScVal(),
    });
    if (!ozIsAcceptedPolicySet(_kit.config, encoded)) {
      throw SmartAccountValidationException.invalidInput(
        'policies',
        'The policies are neither defaultPolicies nor one of '
            'acceptedPolicySets. List them in acceptedPolicySets to create '
            'wallets with them.',
      );
    }
    return encoded;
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
        'The deployer ${deployer.accountId} holds no secret key, so it '
        'cannot sign its deployment authorization entry. Set a '
        '`deployerSigner` for this account instead of the `deployerKeypair`.',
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
        'fees. $ozRelayerRouteAdvice',
      );
    }
  }

  // Private: passkey connect

  /// Restores the stored session. Returns `null` when there is none. A
  /// session that lacks this device's approval or addition marker stays
  /// stored, expired or not; a connection with its credential and contract
  /// that has not changed since the restore began ends with
  /// [OZSmartAccountEventWalletDisconnected], then `null` is returned. Returns
  /// `null` after [_endStaleSession] for an expired session that has either,
  /// or one whose connect was refused with
  /// [SmartAccountWalletProvenanceUnverified],
  /// [SmartAccountWalletOwnershipUnverified],
  /// [SmartAccountWalletCodeNotAccepted] or [SmartAccountWalletNotFound].
  /// Other errors propagate without that cleanup.
  Future<OZConnectWalletConnected?> _restoreSession(
    dio.CancelToken? cancelToken,
  ) async {
    final generation = _kit.connectionGeneration;
    final session = await _kit.getStorage().getSession();
    if (session == null) return null;

    final record = await _credentialManager.getCredential(session.credentialId);
    // Without an approval or an addition marker a restore would need the
    // passkey prompt, which only `prompt` allows. The session stays: it may be
    // the only stored copy of the wallet's address.
    if (record == null ||
        record.contractId != session.contractId ||
        !(ozIsApproved(record) || ozIsAdditionMarker(record))) {
      ozCheckCancellation(cancelToken);
      if (await _kit.endConnectionIf(
        generation: generation,
        credentialId: session.credentialId,
        contractId: session.contractId,
      )) {
        _kit.events.emit(
          OZSmartAccountEventWalletDisconnected(contractId: session.contractId),
        );
      }
      return null;
    }
    if (session.isExpired) {
      await _endStaleSession(session, generation, cancelToken, expired: true);
      return null;
    }
    try {
      final result = await _connectPasskey(
        credentialId: ozCanonicalCredentialId(session.credentialId),
        namedContract: session.contractId,
        record: record,
        assertion: null,
        fresh: false,
        cancelToken: cancelToken,
        restoring: true,
      );
      return (result as OZConnectWalletConnected).copyWith(
        restoredFromSession: true,
      );
    } on SmartAccountException catch (e) {
      if (e is! SmartAccountWalletProvenanceUnverified &&
          e is! SmartAccountWalletOwnershipUnverified &&
          e is! SmartAccountWalletCodeNotAccepted &&
          e is! SmartAccountWalletNotFound) {
        rethrow;
      }
      await _endStaleSession(session, generation, cancelToken, error: e);
      return null;
    }
  }

  /// Ends the restored [session]: clears the stored session, ends a
  /// connection with its credential and contract that no state write has
  /// replaced since [generation], then emits
  /// [OZSmartAccountEventSessionExpired] for an [expired] session and
  /// [OZSmartAccountEventWalletDisconnected] when the connection ended.
  ///
  /// Does nothing when the connection state changed since [generation] or
  /// the stored session, read a second time, is no longer [session]. A
  /// session saved after that second read can be cleared while its
  /// connection stays. Checks [cancelToken], and [error] for a cancellation,
  /// once before any of it. A failed read or clear of the session throws; the
  /// connection then stays, no event is emitted, and the stored session is
  /// as the adapter left it.
  Future<void> _endStaleSession(
    OZStoredSession session,
    int generation,
    dio.CancelToken? cancelToken, {
    bool expired = false,
    Object? error,
  }) async {
    ozCheckCancellation(cancelToken, error);
    if (_kit.connectionGeneration != generation) return;
    final storage = _kit.getStorage();
    final stored = await storage.getSession();
    if (_kit.connectionGeneration != generation || stored != session) return;
    // No lock spans storage and state: a session saved after the read above
    // is cleared here.
    await storage.clearSession();
    final ended = await _kit.endConnectionIf(
      generation: generation,
      credentialId: session.credentialId,
      contractId: session.contractId,
    );
    if (expired) {
      _kit.events.emit(
        OZSmartAccountEventSessionExpired(
          contractId: session.contractId,
          credentialId: session.credentialId,
        ),
      );
    }
    if (ended) {
      _kit.events.emit(
        OZSmartAccountEventWalletDisconnected(contractId: session.contractId),
      );
    }
  }

  /// Connects the passkey [credentialId] to its wallet: [namedContract] or
  /// the wallet its [record] or its derived addresses name. Local refusals
  /// come before any network read; then the wallet's code, its birth or
  /// this device's approval, the passkey's live context rule and, without an
  /// approval or with [fresh], a fresh assertion are checked. A refusal
  /// ends the connection to the wallet; in a session restore ([restoring])
  /// the restore ends it instead.
  Future<OZConnectWalletResult> _connectPasskey({
    required String credentialId,
    required String? namedContract,
    required OZStoredCredential? record,
    required OZAssertion? assertion,
    required bool fresh,
    required dio.CancelToken? cancelToken,
    bool restoring = false,
  }) async {
    final provenance = OZWalletProvenance(_kit);
    final credentialIdBytes = ozBase64UrlDecode(credentialId);
    final derived = await provenance.derivedAddresses(credentialIdBytes);
    final recordContract = record?.contractId ?? '';
    if (namedContract != null &&
        !derived.contains(namedContract) &&
        namedContract != recordContract) {
      await _kit.dropRefusedWallet(namedContract);
      throw SmartAccountWalletException.provenanceUnverified(
        contractId: namedContract,
        reason: SmartAccountWalletProvenanceReason.notDerivedAddress,
        details:
            'It is neither at an address derived from passkey $credentialId '
            'for the configured deployer or acceptedDeployers nor the wallet '
            'of its record. A passkey added to it on another device connects '
            'after confirmPasskeySigner.',
      );
    }
    final target =
        namedContract ?? (recordContract.isEmpty ? null : recordContract);
    // A record counts only for the wallet it names; a record without a
    // wallet counts for the derived address that holds one.
    final counted =
        record != null &&
            (recordContract == target ||
                (target == null && recordContract.isEmpty))
        ? record
        : null;
    if (counted != null &&
        ozRecordKind(counted, derived) == OZRecordKind.neither) {
      if (!restoring) await _kit.dropRefusedWallet(recordContract);
      throw SmartAccountWalletException.ownershipUnverified(
        contractId: recordContract,
        credentialId: credentialId,
        details:
            'The record of passkey $credentialId names wallet $recordContract, '
            'which is at no address derived from it for the configured '
            'deployer or acceptedDeployers. List the wallet\'s deployer in '
            'acceptedDeployers, or confirm the passkey with '
            'confirmPasskeySigner.',
      );
    }

    ozCheckCancellation(cancelToken);
    final instances = await provenance.readInstances(
      target == null ? derived : [target],
    );
    ozCheckCancellation(cancelToken);
    final String contractId;
    if (target != null) {
      if (!instances.entries.containsKey(target)) {
        throw _walletNotFound(credentialId, counted, target);
      }
      contractId = target;
    } else {
      final existing = derived
          .where(instances.entries.containsKey)
          .toList(growable: false);
      if (existing.isEmpty) throw _walletNotFound(credentialId, counted, null);
      if (existing.length > 1) {
        return OZConnectWalletAmbiguous(
          credentialId: credentialId,
          candidates: List<String>.unmodifiable(existing),
        );
      }
      contractId = existing.single;
    }

    try {
      await _requireAcceptedWalletCode(
        contractId,
        instances.entries[contractId]!,
        cancelToken,
        dropRefused: !restoring,
      );
      final verified = await _verifyPasskeyWallet(
        provenance: provenance,
        contractId: contractId,
        credentialIdBytes: credentialIdBytes,
        record: counted,
        latestLedger: instances.latestLedger,
      );
      if (fresh || !verified.approved || assertion != null) {
        final checked =
            assertion ??
            await provenance.requestAssertion(
              credentialIdBytes,
              transports: record?.transports,
              cancelToken: cancelToken,
            );
        await provenance.verifyAssertion(
          contractId: contractId,
          challenge: checked.challenge,
          publicKey: verified.publicKey,
          credentialId: credentialIdBytes,
          signature: ozWebAuthnSignature(checked.result),
        );
      }
      ozCheckCancellation(cancelToken);
      await _saveConnectRecord(
        record: record,
        counted: counted,
        credentialId: credentialId,
        contractId: contractId,
        verified: verified,
        cancelToken: cancelToken,
      );
    } on SmartAccountException catch (e) {
      if (!restoring &&
          (e is SmartAccountWalletProvenanceUnverified ||
              e is SmartAccountWalletOwnershipUnverified)) {
        ozCheckCancellation(cancelToken, e);
        await _kit.dropRefusedWallet(contractId);
      }
      rethrow;
    }
    return OZConnectWalletConnected(
      credentialId: credentialId,
      contractId: contractId,
      restoredFromSession: false,
    );
  }

  /// Checks the passkey's claim on wallet [contractId]: with an approval or
  /// an addition marker in [record] the build it was born with, otherwise
  /// its birth; then the passkey's live context rule. Returns the passkey's
  /// key, the wallet's birth WASM and whether this device approved it.
  Future<_VerifiedPasskey> _verifyPasskeyWallet({
    required OZWalletProvenance provenance,
    required String contractId,
    required Uint8List credentialIdBytes,
    required OZStoredCredential? record,
    required int latestLedger,
  }) async {
    final approved = record != null && ozIsApproved(record);
    final marker = record != null && ozIsAdditionMarker(record);
    final ruleId = record?.contextRuleId;
    if (ruleId != null && !approved && !marker) {
      throw SmartAccountWalletException.ownershipUnverified(
        contractId: contractId,
        credentialId: ozBase64UrlEncode(credentialIdBytes),
        details:
            'This device holds no approval of passkey '
            '${ozBase64UrlEncode(credentialIdBytes)} for wallet $contractId. '
            'Confirm it with confirmPasskeySigner.',
      );
    }
    final _VerifiedPasskey verified;
    if (approved || marker) {
      final birthWasmHash = record.birthWasmHash!;
      if (!_kit.config.acceptedBirthWasmHashes.contains(birthWasmHash)) {
        throw SmartAccountWalletException.provenanceUnverified(
          contractId: contractId,
          reason: SmartAccountWalletProvenanceReason.birthBuildNotAccepted,
          details:
              'It was created from the WASM $birthWasmHash, which is not in '
              'acceptedBirthWasmHashes.',
        );
      }
      verified = (
        publicKey: record.publicKey,
        birthWasmHash: birthWasmHash,
        approved: true,
      );
    } else {
      final birth = await provenance.verifyBirth(
        contractId: contractId,
        credentialId: credentialIdBytes,
        publicKey: record?.publicKey,
        localHash: record?.deploymentTransactionHash,
        latestLedger: latestLedger,
      );
      verified = (
        publicKey: birth.birthSignerKey,
        birthWasmHash: birth.birthWasmHash,
        approved: false,
      );
    }
    await provenance.requireLiveRule(
      contractId: contractId,
      ruleId: ruleId ?? 0,
      publicKey: verified.publicKey,
      credentialId: credentialIdBytes,
    );
    return verified;
  }

  /// Saves the record of a verified connect, then saves the session and
  /// connects. A birth signer's record becomes approved, unless [record]
  /// holds this device's approval of another wallet: that record stays, the
  /// previous session is cleared and none is saved. An addition marker
  /// becomes approved; an approved secondary record stays.
  Future<void> _saveConnectRecord({
    required OZStoredCredential? record,
    required OZStoredCredential? counted,
    required String credentialId,
    required String contractId,
    required _VerifiedPasskey verified,
    required dio.CancelToken? cancelToken,
  }) async {
    if (counted?.contextRuleId != null) {
      if (!ozIsApproved(counted!)) {
        await _credentialManager.saveRecord(ozApprovedAddition(counted));
      }
    } else if (record != null &&
        counted == null &&
        (record.contractId ?? '').isNotEmpty &&
        ozIsApproved(record)) {
      await _kit.getStorage().clearSession();
      await _setConnected(credentialId: credentialId, contractId: contractId);
      return;
    } else {
      await _credentialManager.saveRecord(
        _approvedBirthRecord(
          record ??
              OZStoredCredential(
                credentialId: credentialId,
                publicKey: verified.publicKey,
              ),
          publicKey: verified.publicKey,
          contractId: contractId,
          birthWasmHash: verified.birthWasmHash,
        ),
      );
    }
    ozCheckCancellation(cancelToken);
    await _saveSession(credentialId: credentialId, contractId: contractId);
    // With the session saved, the state and the event follow even when a
    // listener cancels the call.
    await _setConnected(credentialId: credentialId, contractId: contractId);
  }

  /// Returns [record] as the approved record of the birth signer of wallet
  /// [contractId], with the app's metadata kept and no context rule ID,
  /// deployment error or transaction hash.
  OZStoredCredential _approvedBirthRecord(
    OZStoredCredential record, {
    required Uint8List publicKey,
    required String contractId,
    required String birthWasmHash,
  }) => record.copyWith(
    publicKey: publicKey,
    contractId: contractId,
    setContractId: true,
    deploymentStatus: OZCredentialDeploymentStatus.deployed,
    birthWasmHash: birthWasmHash,
    setBirthWasmHash: true,
    isPrimary: true,
    setContextRuleId: true,
    setDeploymentError: true,
    setDeploymentTransactionHash: true,
  );

  SmartAccountWalletNotFound _walletNotFound(
    String credentialId,
    OZStoredCredential? record,
    String? contractId,
  ) => SmartAccountWalletException.notFound(
    record == null
        ? 'No wallet of passkey $credentialId is on chain'
              '${contractId == null ? ' at its derived addresses' : ' at $contractId'}. '
              'A passkey added to a wallet on another device connects after '
              'confirmPasskeySigner; connectToContract connects a wallet by '
              'its address.'
        : 'The wallet of credential $credentialId is not on chain. Call '
              'deployPendingCredential() to retry its creation, or '
              'deleteCredential() to start over.',
  );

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

  /// Checks the code of the instance entry. On a refusal with [dropRefused]
  /// it disconnects the kit from the contract and removes its stored session.
  /// A decode failure throws [SmartAccountTransactionSubmissionFailed] with
  /// the decoder error as cause without disconnecting or removing a stored
  /// session: it says nothing about the code.
  Future<void> _requireAcceptedWalletCode(
    String contractId,
    LedgerEntry instanceEntry,
    dio.CancelToken? cancelToken, {
    bool dropRefused = true,
  }) async {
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
      if (dropRefused) {
        ozCheckCancellation(cancelToken);
        await _kit.dropRefusedWallet(contractId);
      }
      rethrow;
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

  /// Connects the kit to a confirmed new wallet, then saves its session.
  /// Returns the [SmartAccountStorageWriteFailed] of a failed save, `null`
  /// after a saved one; the connection stays either way. A write failure
  /// that carries a cancellation throws the cancellation.
  Future<SmartAccountStorageException?> _connectCreatedWallet({
    required dio.CancelToken? cancelToken,
    required String credentialId,
    required String contractId,
  }) async {
    await _setConnected(credentialId: credentialId, contractId: contractId);
    // Event listeners can cancel after the connection is established.
    ozCheckCancellation(cancelToken);
    try {
      await _saveSession(credentialId: credentialId, contractId: contractId);
    } on SmartAccountStorageWriteFailed catch (e) {
      ozCheckCancellation(cancelToken, e);
      return e;
    }
    return null;
  }

  /// Sets the connected state and emits [OZSmartAccountEventWalletConnected].
  Future<void> _setConnected({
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

  /// Builds the creation of wallet [contractId] and stores the hash of its
  /// signed transaction, when there is one, in the record of
  /// [credentialId]. A failed build marks the record failed, unless the
  /// address already holds a contract.
  Future<_DeployBuild> _buildCreation({
    required Uint8List keyData,
    required Uint8List credentialId,
    required String contractId,
    required XdrSCVal policies,
    required OZSubmissionMethod? forceMethod,
    required dio.CancelToken? cancelToken,
  }) async {
    final credentialIdBase64url = ozBase64UrlEncode(credentialId);
    final _DeployBuild deployment;
    try {
      deployment = await _buildDeployTransaction(
        keyData: keyData,
        credentialId: credentialId,
        policies: policies,
        forceMethod: forceMethod,
      );
    } catch (e) {
      ozCheckCancellation(cancelToken, e);
      await _markCreationFailed(
        credentialIdBase64url,
        contractId,
        e is SmartAccountException ? e.message : 'Build failed: $e',
        cancelToken,
      );
      if (e is SmartAccountException) rethrow;
      throw SmartAccountTransactionException.submissionFailed(
        'Failed to build deploy transaction: $e',
        cause: e,
      );
    }
    final transaction = deployment.transaction;
    if (transaction != null) {
      await _writeCreationRecord(
        credentialIdBase64url,
        (record) => record.copyWith(
          deploymentTransactionHash: _transactionHash(transaction),
          setDeploymentTransactionHash: true,
        ),
        cancelToken,
      );
    }
    return deployment;
  }

  /// Builds and simulates the deployment, then signs its submission carrier.
  ///
  /// Side-effect-free: callers handle failure-marking outside this method.
  /// A sign-only deployer signs only an address authorization entry, through
  /// [OZSmartAccountConfig.deployerSigner] when one is set. Any other
  /// deployer signs an envelope; on its relayer route the inner fee equals
  /// the resource fee because the relayer supplies the outer fee bump.
  ///
  /// [keyData] is the birth signer's key data and [policies] the encoded
  /// constructor policy map of the default context rule.
  Future<_DeployBuild> _buildDeployTransaction({
    required Uint8List keyData,
    required Uint8List credentialId,
    required XdrSCVal policies,
    OZSubmissionMethod? forceMethod,
  }) async {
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

    final constructorArgs = <XdrSCVal>[signersScVal, policies];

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
      final entry = SorobanAuthorizationEntry(
        SorobanCredentials.forAddressLegacy(
          Address.forAccountId(deployer.accountId),
          OZSecureNonce.generateBigInt(),
          latestLedger + Util.ledgersPerHour,
          XdrSCVal.forVoid(),
        ),
        invocation,
      );
      final deployerSigner = _kit.config.deployerSigner;
      final XdrSorobanAuthorizationEntry deployerAuth;
      if (deployerSigner == null) {
        entry.sign(deployer, Network(_kit.config.networkPassphrase));
        deployerAuth = entry.toXdr();
      } else {
        deployerAuth = await _signWithDeployerSigner(entry, deployerSigner);
      }
      return (
        transaction: null,
        relayerPayload: (func: hostFunction, auth: deployerAuth),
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

  /// Hands the unsigned [entry] to [signer] and returns the entry it
  /// answers with, unchanged.
  Future<XdrSorobanAuthorizationEntry> _signWithDeployerSigner(
    SorobanAuthorizationEntry entry,
    OZDeployerSigner signer,
  ) async {
    final String answer;
    try {
      answer = await signer.signAuthEntry(entry.toBase64EncodedXdrString());
    } catch (e) {
      throw SmartAccountTransactionException.signingFailed(
        'deployerSigner failed to sign the deployment authorization entry '
        'of ${signer.address}: $e',
        cause: e,
      );
    }
    try {
      return XdrSorobanAuthorizationEntry.fromBase64EncodedXdrString(answer);
    } catch (e) {
      throw SmartAccountTransactionException.signingFailed(
        'deployerSigner returned a value that is not a base64 '
        'SorobanAuthorizationEntry XDR for the deployer ${signer.address}',
        cause: e,
      );
    }
  }

  // Private: submit deploy transaction

  /// Submits a built creation and waits for its outcome. Returns the
  /// transaction hash once the confirmed transaction holds exactly the
  /// built creation, after the record of [credentialId] is approved.
  ///
  /// A creation that cannot have landed marks the record failed, unless
  /// [contractId] already holds a contract; an uncertain one leaves it
  /// pending with the hash when known. Unless [cancelToken] is cancelled.
  Future<String> _submitCreation({
    required _DeployBuild deployment,
    required String credentialId,
    required String contractId,
    required OZSubmissionMethod? forceMethod,
    required dio.CancelToken? cancelToken,
  }) async {
    final outcome = await _sendCreation(
      deployment: deployment,
      credentialId: credentialId,
      forceMethod: forceMethod,
      cancelToken: cancelToken,
    );
    switch (outcome) {
      case OZSubmissionNotSent(:final error):
        await _markCreationFailed(
          credentialId,
          contractId,
          error.message,
          cancelToken,
        );
        throw error;
      case OZSubmissionUncertain(:final hash, :final error):
        if (hash == null) {
          await _markCreationFailed(
            credentialId,
            contractId,
            error.message,
            cancelToken,
          );
        } else {
          await _markCreationPending(
            credentialId,
            hash,
            error.message,
            cancelToken,
          );
        }
        throw error;
      case OZSubmissionKnown(:final hash, :final response)
          when !outcome.successful:
        final error = SmartAccountTransactionException.submissionFailed(
          'Deployment failed: ${response.resultXdr ?? 'unknown'} '
          '(transaction $hash)',
        );
        await _markCreationFailed(
          credentialId,
          contractId,
          error.message,
          cancelToken,
          hash: hash,
        );
        throw error;
      case OZSubmissionKnown(:final hash, :final response):
        final expected = deployment.creationArgs;
        final mismatch = _creationMismatch(response, hash, expected);
        if (mismatch != null) {
          final error = SmartAccountTransactionException.submissionFailed(
            mismatch,
          );
          await _markCreationPending(
            credentialId,
            hash,
            error.message,
            cancelToken,
          );
          throw error;
        }
        ozCheckCancellation(cancelToken);
        final record = await _credentialManager.getCredential(credentialId);
        if (record == null) {
          throw SmartAccountCredentialException.notFound(credentialId);
        }
        await _credentialManager.saveRecord(
          _approvedBirthRecord(
            record,
            publicKey: record.publicKey,
            contractId: contractId,
            birthWasmHash: Util.bytesToHex(expected.executable.wasmHash!.hash),
          ),
        );
        return hash;
    }
  }

  /// Sends a built creation through the relayer or the RPC and polls for
  /// its result. A hash the relayer returns is stored in the record of
  /// [credentialId] at once.
  Future<OZSubmissionOutcome> _sendCreation({
    required _DeployBuild deployment,
    required String credentialId,
    required OZSubmissionMethod? forceMethod,
    required dio.CancelToken? cancelToken,
  }) async {
    final transaction = deployment.transaction;
    final builtHash = transaction == null
        ? null
        : _transactionHash(transaction);

    final String hash;
    if (ozResolveSubmissionMethod(_kit, forceMethod) ==
        OZSubmissionMethod.relayer) {
      final relayer = _kit.relayerClient;
      if (relayer == null) {
        return OZSubmissionNotSent(
          SmartAccountTransactionException.submissionFailed(
            'Relayer was selected but no relayer is configured',
          ),
        );
      }
      final payload = deployment.relayerPayload;
      final sent = payload != null
          ? await relayer.sendClassified(payload.func, [
              payload.auth,
            ], cancelToken: cancelToken)
          : await relayer.sendXdrClassified(
              transaction!.toEnvelopeXdr(),
              cancelToken: cancelToken,
            );
      final response = sent.response;
      final error = SmartAccountTransactionException.submissionFailed(
        'Deployment relayer error: '
        '${response.error ?? 'Relayer submission failed'}',
      );
      if (sent.uncertain) return OZSubmissionUncertain(builtHash, error);
      if (!response.success) return OZSubmissionNotSent(error);
      final relayedHash = response.hash;
      if (relayedHash == null || relayedHash.isEmpty) {
        return OZSubmissionUncertain(
          builtHash,
          SmartAccountTransactionException.submissionFailed(
            'No transaction hash returned from relayer',
          ),
        );
      }
      hash = relayedHash;
      await _writeCreationRecord(
        credentialId,
        (record) => record.copyWith(
          deploymentTransactionHash: hash,
          setDeploymentTransactionHash: true,
        ),
        cancelToken,
      );
    } else {
      // A custom deployer supplies the sequence and fees for RPC submission.
      final SendTransactionResponse sendResult;
      try {
        sendResult = await _kit.sorobanServer.sendTransaction(transaction!);
      } catch (e) {
        ozCheckCancellation(cancelToken, e);
        return OZSubmissionUncertain(
          builtHash,
          SmartAccountTransactionException.submissionFailed(
            'Failed to send deployment transaction: $e',
            cause: e,
          ),
        );
      }
      // A PENDING submission was accepted into the network's transaction
      // queue and a DUPLICATE one names a transaction already in that queue,
      // so both poll to the true outcome below. Any other status reports a
      // submission the network did not queue.
      final sendStatus = sendResult.status;
      if (sendStatus != SendTransactionResponse.STATUS_PENDING &&
          sendStatus != SendTransactionResponse.STATUS_DUPLICATE) {
        var error = 'Deployment transaction failed with status: $sendStatus';
        if (sendResult.errorResultXdr != null) {
          error +=
              ', error transaction result xdr: ${sendResult.errorResultXdr}';
        }
        return OZSubmissionNotSent(
          SmartAccountTransactionException.submissionFailed(error),
        );
      }
      final reportedHash = sendResult.hash;
      if (reportedHash == null || reportedHash.isEmpty) {
        return OZSubmissionUncertain(
          builtHash,
          SmartAccountTransactionException.submissionFailed(
            'No transaction hash returned from submission',
          ),
        );
      }
      hash = reportedHash;
    }
    return _pollCreation(hash, cancelToken);
  }

  /// Polls the RPC for transaction [hash], 10 attempts 2 seconds apart.
  ///
  /// Deploy operations finalise faster than complex contract calls, so the
  /// budget (20 s) is tighter than the 90 s of the transaction pipeline.
  Future<OZSubmissionOutcome> _pollCreation(
    String hash,
    dio.CancelToken? cancelToken,
  ) async {
    for (var attempt = 1; attempt <= 10; attempt++) {
      await _cancellableDelay(const Duration(milliseconds: 2000), cancelToken);
      final GetTransactionResponse txStatus;
      try {
        txStatus = await _kit.sorobanServer.getTransaction(hash);
      } catch (e) {
        ozCheckCancellation(cancelToken, e);
        continue;
      }
      if (txStatus.status == GetTransactionResponse.STATUS_SUCCESS ||
          txStatus.status == GetTransactionResponse.STATUS_FAILED) {
        return OZSubmissionKnown(hash, txStatus);
      }
    }
    return OZSubmissionUncertain(
      hash,
      SmartAccountTransactionException.timeout(
        details: 'Deployment confirmation timed out (transaction $hash)',
      ),
    );
  }

  /// Returns why the successful transaction [hash] does not confirm the
  /// creation [expected], or `null` when it holds exactly that creation in
  /// a ledger from 1 on.
  String? _creationMismatch(
    GetTransactionResponse response,
    String hash,
    XdrCreateContractArgsV2 expected,
  ) {
    final XdrTransactionEnvelope envelope;
    try {
      envelope = XdrTransactionEnvelope.fromBase64EncodedXdrString(
        response.envelopeXdr!,
      );
    } catch (_) {
      return 'The confirmed deployment transaction is unavailable '
          '(transaction $hash)';
    }
    final hashes = ozEnvelopeHashes(envelope, _kit.config.networkPassphrase);
    if (hashes.outer != hash.toLowerCase() &&
        hashes.inner != hash.toLowerCase()) {
      return 'The confirmed deployment envelope has the wrong transaction '
          'hash (transaction $hash)';
    }
    final ledger = response.ledger;
    if (ledger == null || ledger < 1) {
      return 'The confirmed deployment transaction names no ledger '
          '(transaction $hash)';
    }
    final expectedEncoding = expected.toBase64EncodedXdrString();
    final matches = ozEnvelopeOperations(envelope).where((operation) {
      final function = operation.body.invokeHostFunctionOp?.function;
      return function?.type ==
              XdrHostFunctionType.HOST_FUNCTION_TYPE_CREATE_CONTRACT_V2 &&
          function!.createContractV2!.toBase64EncodedXdrString() ==
              expectedEncoding;
    }).length;
    return matches == 1
        ? null
        : 'The confirmed transaction does not contain the expected wallet '
              'deployment (transaction $hash)';
  }

  /// Marks the creation record of [credentialId] failed with [error] and,
  /// when given, the [hash] of the failed transaction, unless [contractId]
  /// holds a contract: sync or a connect then verifies that wallet.
  Future<void> _markCreationFailed(
    String credentialId,
    String contractId,
    String error,
    dio.CancelToken? cancelToken, {
    String? hash,
  }) async {
    ozCheckCancellation(cancelToken);
    var occupied = false;
    try {
      occupied = (await OZWalletProvenance(
        _kit,
      ).readInstances([contractId])).entries.isNotEmpty;
    } catch (e) {
      ozCheckCancellation(cancelToken, e);
      // A failed read counts as an empty address: a creation that cannot
      // have landed must not stay pending; sync recovers a wallet found later.
    }
    if (occupied) return;
    await _writeCreationRecord(
      credentialId,
      (record) => record.copyWith(
        deploymentStatus: OZCredentialDeploymentStatus.failed,
        deploymentError: error,
        setDeploymentError: true,
        deploymentTransactionHash: hash ?? record.deploymentTransactionHash,
        setDeploymentTransactionHash: true,
      ),
      cancelToken,
    );
  }

  /// Leaves the creation record of [credentialId] pending with the
  /// transaction [hash] of a creation that may still land.
  Future<void> _markCreationPending(
    String credentialId,
    String hash,
    String error,
    dio.CancelToken? cancelToken,
  ) => _writeCreationRecord(
    credentialId,
    (record) => record.copyWith(
      deploymentStatus: OZCredentialDeploymentStatus.pending,
      deploymentError: error,
      setDeploymentError: true,
      deploymentTransactionHash: hash,
      setDeploymentTransactionHash: true,
    ),
    cancelToken,
  );

  /// Rewrites the creation record of [credentialId] with [change]. Best
  /// effort, so the error that ends the creation reaches the caller; a
  /// cancelled [cancelToken] keeps the record unchanged.
  Future<void> _writeCreationRecord(
    String credentialId,
    OZStoredCredential Function(OZStoredCredential record) change,
    dio.CancelToken? cancelToken,
  ) async {
    ozCheckCancellation(cancelToken);
    try {
      final record = await _credentialManager.getCredential(credentialId);
      if (record != null) await _credentialManager.saveRecord(change(record));
    } catch (e) {
      ozCheckCancellation(cancelToken, e);
    }
  }

  String _transactionHash(Transaction transaction) =>
      Util.bytesToHex(transaction.hash(Network(_kit.config.networkPassphrase)));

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

/// What a connect learned about the passkey's claim on a wallet.
typedef _VerifiedPasskey = ({
  Uint8List publicKey,
  String birthWasmHash,
  bool approved,
});

// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'package:meta/meta.dart';

import '../../soroban/contract_address_guard.dart';
import '../../soroban/soroban_transaction_responses.dart';
import '../../xdr/xdr_diagnostic_event.dart';

/// Numeric error codes for Smart Account operations.
///
/// Codes are partitioned into ranges by category so a numeric value identifies
/// the failure domain at a glance:
///
/// - `1xxx` Configuration errors
/// - `2xxx` Wallet state errors
/// - `3xxx` Credential errors
/// - `4xxx` WebAuthn errors
/// - `5xxx` Transaction errors
/// - `6xxx` Signer errors
/// - `7xxx` Validation errors
/// - `8xxx` Storage errors
/// - `9xxx` Session errors
/// - `10xxx` Indexer errors
enum SmartAccountErrorCode {
  /// Configuration is structurally invalid.
  invalidConfig(1001),

  /// A required configuration parameter is missing.
  missingConfig(1002),

  /// Operation requires a connected wallet, but none is connected.
  walletNotConnected(2001),

  /// A wallet with the same identifier already exists.
  walletAlreadyExists(2002),

  walletNotFound(2003),

  /// The smart account runs code the config does not accept.
  walletCodeNotAccepted(2005),

  /// The wallet's creation could not be verified against the configured
  /// birth profile.
  walletProvenanceUnverified(2006),

  /// The passkey could not prove that it controls a signer of the wallet.
  walletOwnershipUnverified(2007),

  /// The indexer has not yet indexed the ledger range that holds the
  /// wallet's creation.
  walletIndexerBehind(2008),

  credentialNotFound(3001),

  /// A credential with the same identifier already exists.
  credentialAlreadyExists(3002),

  credentialInvalid(3003),

  credentialDeploymentFailed(3004),

  webauthnRegistrationFailed(4001),

  webauthnAuthenticationFailed(4002),

  webauthnNotSupported(4003),

  webauthnCancelled(4004),

  transactionSimulationFailed(5001),

  transactionSigningFailed(5002),

  transactionSubmissionFailed(5003),

  /// Transaction did not reach a final state within the allotted time.
  transactionTimeout(5004),

  signerNotFound(6001),

  signerInvalid(6002),

  /// The supplied address is not a valid Stellar address.
  invalidAddress(7001),

  invalidAmount(7002),

  invalidInput(7003),

  storageReadFailed(8001),

  storageWriteFailed(8002),

  sessionExpired(9001),

  sessionInvalid(9002),

  indexerRequestFailed(10001),

  indexerTimeout(10002);

  const SmartAccountErrorCode(this.code);

  /// Numeric error code suitable for programmatic comparison and diagnostics.
  final int code;
}

/// Base sealed class for Smart Account exceptions.
///
/// Catch [SmartAccountException] for general handling; switch on concrete
/// subtypes when fine-grained recovery is required:
///
/// ```dart
/// try {
///   final result = await kit.walletOperations.createWallet(userName: 'My Wallet');
///   print('Wallet created: ${result.contractId}');
/// } on WebAuthnException catch (e) {
///   // ... handle WebAuthn-specific errors
/// } on SmartAccountException catch (e) {
///   print('Error ${e.code.code}: ${e.message}');
/// }
/// ```
sealed class SmartAccountException implements Exception {
  /// Constructs a `SmartAccountException` with its categorised error [code],
  /// a human-readable [message], and an optional underlying [cause].
  const SmartAccountException(this.code, this.message, [this.cause]);

  /// The categorised error code for this exception.
  final SmartAccountErrorCode code;

  /// A human-readable error message describing the failure.
  final String message;

  /// The original throwable that triggered this exception, if any.
  ///
  /// Preserved so failure reports can show the upstream stack trace
  /// or platform-specific error information.
  final Object? cause;

  @override
  String toString() {
    final causeMessage = _causeMessage(cause);
    if (causeMessage != null) {
      return 'SmartAccountException [${code.code}]: $message '
          '(caused by: $causeMessage)';
    }
    return 'SmartAccountException [${code.code}]: $message';
  }

  /// Wraps an arbitrary throwable into a [SmartAccountException].
  ///
  /// If [err] is already a [SmartAccountException] it is returned unchanged.
  /// Otherwise the throwable's message (or `toString()` representation when
  /// no message is available) is wrapped in the [SmartAccountException]
  /// subclass corresponding to [defaultCode], preserving the original
  /// throwable as the [cause].
  ///
  /// Use this helper inside boundary code (HTTP clients, RPC adapters,
  /// platform-specific bindings) to ensure every error surfaced from the
  /// Smart Account Kit is consistently typed.
  static SmartAccountException wrapError(
    Object err, {
    SmartAccountErrorCode defaultCode = SmartAccountErrorCode.invalidInput,
  }) {
    if (err is SmartAccountException) {
      return err;
    }
    final message = _extractMessage(err);
    switch (defaultCode) {
      case SmartAccountErrorCode.invalidConfig:
        return SmartAccountInvalidConfig(message, err);
      case SmartAccountErrorCode.missingConfig:
        return SmartAccountMissingConfig(message, err);
      case SmartAccountErrorCode.walletNotConnected:
        return SmartAccountWalletNotConnected(message: message, cause: err);
      case SmartAccountErrorCode.walletAlreadyExists:
        return SmartAccountWalletAlreadyExists(message, err);
      case SmartAccountErrorCode.walletNotFound:
        return SmartAccountWalletNotFound(message, err);
      case SmartAccountErrorCode.walletCodeNotAccepted:
        return SmartAccountWalletCodeNotAccepted(message, err);
      case SmartAccountErrorCode.walletProvenanceUnverified:
        return SmartAccountWalletProvenanceUnverified(message, err);
      case SmartAccountErrorCode.walletOwnershipUnverified:
        return SmartAccountWalletOwnershipUnverified(message, err);
      case SmartAccountErrorCode.walletIndexerBehind:
        return SmartAccountWalletIndexerBehind(message, err);
      case SmartAccountErrorCode.credentialNotFound:
        return SmartAccountCredentialNotFound(message, err);
      case SmartAccountErrorCode.credentialAlreadyExists:
        return SmartAccountCredentialAlreadyExists(message, err);
      case SmartAccountErrorCode.credentialInvalid:
        return SmartAccountCredentialInvalid(message, err);
      case SmartAccountErrorCode.credentialDeploymentFailed:
        return SmartAccountCredentialDeploymentFailed(message, err);
      case SmartAccountErrorCode.webauthnRegistrationFailed:
        return WebAuthnRegistrationFailed(message, err);
      case SmartAccountErrorCode.webauthnAuthenticationFailed:
        return WebAuthnAuthenticationFailed(message, err);
      case SmartAccountErrorCode.webauthnNotSupported:
        return WebAuthnNotSupported(message: message, cause: err);
      case SmartAccountErrorCode.webauthnCancelled:
        return WebAuthnCancelled(message: message, cause: err);
      case SmartAccountErrorCode.transactionSimulationFailed:
        return SmartAccountTransactionSimulationFailed(message, err);
      case SmartAccountErrorCode.transactionSigningFailed:
        return SmartAccountTransactionSigningFailed(message, err);
      case SmartAccountErrorCode.transactionSubmissionFailed:
        return SmartAccountTransactionSubmissionFailed(message, err);
      case SmartAccountErrorCode.transactionTimeout:
        return SmartAccountTransactionTimeout(message: message, cause: err);
      case SmartAccountErrorCode.signerNotFound:
        return SmartAccountSignerNotFound(message, err);
      case SmartAccountErrorCode.signerInvalid:
        return SmartAccountSignerInvalid(message, err);
      case SmartAccountErrorCode.invalidAddress:
        return SmartAccountInvalidAddress(message, err);
      case SmartAccountErrorCode.invalidAmount:
        return SmartAccountInvalidAmount(message, err);
      case SmartAccountErrorCode.invalidInput:
        return SmartAccountInvalidInput(message, err);
      case SmartAccountErrorCode.storageReadFailed:
        return SmartAccountStorageReadFailed(message, err);
      case SmartAccountErrorCode.storageWriteFailed:
        return SmartAccountStorageWriteFailed(message, err);
      case SmartAccountErrorCode.sessionExpired:
        return SmartAccountSessionExpired(message: message, cause: err);
      case SmartAccountErrorCode.sessionInvalid:
        return SmartAccountSessionInvalid(message, err);
      case SmartAccountErrorCode.indexerRequestFailed:
        return SmartAccountIndexerRequestFailed(message, err);
      case SmartAccountErrorCode.indexerTimeout:
        return SmartAccountIndexerTimeout(message, err);
    }
  }

  static String _extractMessage(Object err) {
    if (err is Exception) {
      final asString = err.toString();
      if (asString.isNotEmpty) {
        return asString;
      }
    }
    if (err is Error) {
      final asString = err.toString();
      if (asString.isNotEmpty) {
        return asString;
      }
    }
    return err.toString();
  }

  static String? _causeMessage(Object? cause) {
    if (cause == null) {
      return null;
    }
    if (cause is SmartAccountException) {
      return cause.message;
    }
    final text = cause.toString();
    return text.isEmpty ? null : text;
  }
}

/// Configuration-related errors (1xxx range).
sealed class SmartAccountConfigurationException extends SmartAccountException {
  const SmartAccountConfigurationException(
    super.code,
    super.message, [
    super.cause,
  ]);

  /// Creates an invalid configuration error using the standard message format
  /// `"Invalid configuration: <details>"`.
  static SmartAccountInvalidConfig invalidConfig(
    String details, {
    Object? cause,
  }) => SmartAccountInvalidConfig('Invalid configuration: $details', cause);

  /// Creates a missing configuration error using the standard message format
  /// `"Missing required configuration: <param>"`.
  static SmartAccountMissingConfig missingConfig(
    String param, {
    Object? cause,
  }) => SmartAccountMissingConfig(
    'Missing required configuration: $param',
    cause,
  );
}

/// Configuration is structurally invalid.
final class SmartAccountInvalidConfig
    extends SmartAccountConfigurationException {
  const SmartAccountInvalidConfig(String message, [Object? cause])
    : super(SmartAccountErrorCode.invalidConfig, message, cause);
}

/// A required configuration parameter is missing.
final class SmartAccountMissingConfig
    extends SmartAccountConfigurationException {
  const SmartAccountMissingConfig(String message, [Object? cause])
    : super(SmartAccountErrorCode.missingConfig, message, cause);
}

/// Wallet state-related errors (2xxx range).
sealed class SmartAccountWalletException extends SmartAccountException {
  const SmartAccountWalletException(super.code, super.message, [super.cause]);

  /// Creates a wallet-not-connected error. When [details] is omitted the
  /// default message `"Wallet is not connected"` is used.
  static SmartAccountWalletNotConnected notConnected({
    String? details,
    Object? cause,
  }) => SmartAccountWalletNotConnected(
    message: details ?? 'Wallet is not connected',
    cause: cause,
  );

  /// Creates a wallet-already-exists error using the message format
  /// `"Wallet already exists: <identifier>"`.
  static SmartAccountWalletAlreadyExists alreadyExists(
    String identifier, {
    Object? cause,
  }) => SmartAccountWalletAlreadyExists(
    'Wallet already exists: $identifier',
    cause,
  );

  /// Creates a wallet-not-found error using the message format
  /// `"Wallet not found: <identifier>"`.
  static SmartAccountWalletNotFound notFound(
    String identifier, {
    Object? cause,
  }) => SmartAccountWalletNotFound('Wallet not found: $identifier', cause);

  /// Creates the code identity error for a smart account whose code the config
  /// does not accept.
  static SmartAccountWalletCodeNotAccepted codeNotAccepted({
    required String contractId,
    required String? actualWasmHash,
    required List<String> acceptedWasmHashes,
  }) {
    final normalizedActual = actualWasmHash?.toLowerCase();
    final normalizedAccepted = List<String>.unmodifiable(
      acceptedWasmHashes.map((h) => h.toLowerCase()),
    );
    final message = normalizedActual != null
        ? 'Smart account $contractId runs code $normalizedActual that is not '
              'in acceptedWasmHashes. If the account was upgraded on purpose, '
              'add this hash to acceptedWasmHashes.'
        : 'Smart account $contractId runs no WASM code, so it cannot match '
              'acceptedWasmHashes.';
    return SmartAccountWalletCodeNotAccepted._(
      message,
      contractId: contractId,
      actualWasmHash: normalizedActual,
      acceptedWasmHashes: normalizedAccepted,
    );
  }

  /// Creates the error for a wallet whose creation could not be verified,
  /// with the message `"Wallet <contractId> has unverified birth provenance.
  /// <details>"`.
  static SmartAccountWalletProvenanceUnverified provenanceUnverified({
    required String contractId,
    required SmartAccountWalletProvenanceReason reason,
    required String details,
    Object? cause,
  }) => SmartAccountWalletProvenanceUnverified._(
    'Wallet $contractId has unverified birth provenance. $details',
    contractId: contractId,
    reason: reason,
    cause: cause,
  );

  /// Creates the error for a passkey that could not prove that it controls
  /// a signer of the wallet [contractId]; [details] is the message.
  static SmartAccountWalletOwnershipUnverified ownershipUnverified({
    required String contractId,
    required String? credentialId,
    required String details,
    Object? cause,
  }) => SmartAccountWalletOwnershipUnverified._(
    details,
    contractId: contractId,
    credentialId: credentialId,
    cause: cause,
  );

  /// Creates the error for a wallet missing from an indexer answer that is
  /// behind the latest ledger.
  static SmartAccountWalletIndexerBehind indexerBehind({
    required String contractId,
    required int indexedThroughLedger,
    required int latestLedger,
  }) => SmartAccountWalletIndexerBehind._(
    'Wallet $contractId is not in the indexer answer, which covers the '
    'ledgers through $indexedThroughLedger while the latest ledger is '
    '$latestLedger. Connect again once the indexer has caught up.',
    contractId: contractId,
    indexedThroughLedger: indexedThroughLedger,
    latestLedger: latestLedger,
  );
}

/// Why the creation of a wallet could not be verified.
enum SmartAccountWalletProvenanceReason {
  /// The named contract is neither at an address derived from the passkey
  /// for an accepted deployer nor the contract of the passkey's record.
  notDerivedAddress(isPermanent: false),

  /// The wallet was created with a WASM hash outside
  /// `acceptedBirthWasmHashes`.
  birthBuildNotAccepted(isPermanent: false),

  /// The creation contradicts the birth profile: a CreateContract (v1)
  /// operation, or a deployer, salt or constructor that does not fit.
  birthProfileMismatch(isPermanent: false),

  /// The claimed creation transaction does not match: another hash, a
  /// failed transaction, another ledger or WASM, or not exactly one creation
  /// of the wallet.
  claimMismatch(isPermanent: false),

  /// The claimed transaction succeeded but creates the wallet only inside a
  /// contract call, which its envelope cannot prove.
  notTopLevelCreation(isPermanent: true),

  /// The creation transaction from the history could not be decoded.
  historyUndecodable(isPermanent: false),

  /// No creation hash is known and no indexer is configured.
  creationHashUnknown(isPermanent: true),

  /// Neither the RPC nor Horizon holds the creation transaction.
  creationHistoryUnavailable(isPermanent: true),

  /// The indexer answer is not a valid schema-2 answer.
  indexerMalformed(isPermanent: false),

  /// The indexer reports reducer errors and does not list the wallet, without
  /// being behind.
  indexerReducerErrors(isPermanent: false),

  /// The indexer marks the wallet's entry incomplete, or the entry lies
  /// beyond the indexed ledgers.
  indexerTargetIncomplete(isPermanent: false),

  /// The indexer answer lists the wallet more than once.
  indexerTargetDuplicate(isPermanent: false),

  /// The wallet is missing from an indexer answer that is current.
  indexerTargetMissing(isPermanent: true);

  const SmartAccountWalletProvenanceReason({required this.isPermanent});

  /// Whether a later attempt cannot verify the creation either, so the
  /// credential's record may be deleted.
  final bool isPermanent;
}

/// Operation requires a connected wallet, but none is connected.
final class SmartAccountWalletNotConnected extends SmartAccountWalletException {
  const SmartAccountWalletNotConnected({
    String message = 'Wallet is not connected',
    Object? cause,
  }) : super(SmartAccountErrorCode.walletNotConnected, message, cause);
}

/// A wallet with the same identifier already exists.
final class SmartAccountWalletAlreadyExists
    extends SmartAccountWalletException {
  const SmartAccountWalletAlreadyExists(String message, [Object? cause])
    : super(SmartAccountErrorCode.walletAlreadyExists, message, cause);
}

/// The requested wallet could not be found.
final class SmartAccountWalletNotFound extends SmartAccountWalletException {
  const SmartAccountWalletNotFound(String message, [Object? cause])
    : super(SmartAccountErrorCode.walletNotFound, message, cause);
}

/// The smart account runs code that is not in `acceptedWasmHashes`, or no
/// WASM code. An instance made by [SmartAccountException.wrapError] carries no
/// contract ID, no hash and an empty list.
final class SmartAccountWalletCodeNotAccepted
    extends SmartAccountWalletException {
  /// The refused smart account; `null` for an instance made by
  /// [SmartAccountException.wrapError].
  final String? contractId;

  /// The WASM hash the account runs, in lowercase hex; `null` when it runs no
  /// WASM code or the instance was made by [SmartAccountException.wrapError].
  final String? actualWasmHash;

  /// The accepted hashes the check applied, in lowercase; empty for an instance
  /// made by [SmartAccountException.wrapError].
  final List<String> acceptedWasmHashes;

  /// Creates the error without a contract ID, a hash and a list;
  /// [SmartAccountException.wrapError] uses it.
  const SmartAccountWalletCodeNotAccepted(String message, [Object? cause])
    : contractId = null,
      actualWasmHash = null,
      acceptedWasmHashes = const <String>[],
      super(SmartAccountErrorCode.walletCodeNotAccepted, message, cause);

  const SmartAccountWalletCodeNotAccepted._(
    String message, {
    required String this.contractId,
    required this.actualWasmHash,
    required this.acceptedWasmHashes,
  }) : super(SmartAccountErrorCode.walletCodeNotAccepted, message);
}

/// The creation of a wallet could not be verified against the configured
/// birth profile. An instance made by [SmartAccountException.wrapError]
/// carries no contract ID and no reason.
final class SmartAccountWalletProvenanceUnverified
    extends SmartAccountWalletException {
  /// The wallet whose creation was checked; `null` for an instance made by
  /// [SmartAccountException.wrapError].
  final String? contractId;

  /// Why the check failed; `null` for an instance made by
  /// [SmartAccountException.wrapError].
  final SmartAccountWalletProvenanceReason? reason;

  /// Creates the error without a contract ID and a reason;
  /// [SmartAccountException.wrapError] uses it.
  const SmartAccountWalletProvenanceUnverified(String message, [Object? cause])
    : contractId = null,
      reason = null,
      super(SmartAccountErrorCode.walletProvenanceUnverified, message, cause);

  const SmartAccountWalletProvenanceUnverified._(
    String message, {
    required String this.contractId,
    required SmartAccountWalletProvenanceReason this.reason,
    Object? cause,
  }) : super(SmartAccountErrorCode.walletProvenanceUnverified, message, cause);
}

/// The passkey could not prove that it controls a signer of the wallet. An
/// instance made by [SmartAccountException.wrapError] carries no contract ID
/// and no credential ID.
final class SmartAccountWalletOwnershipUnverified
    extends SmartAccountWalletException {
  /// The wallet the passkey was checked against; `null` for an instance made
  /// by [SmartAccountException.wrapError].
  final String? contractId;

  /// The checked passkey's credential ID; `null` when no passkey was named
  /// or for an instance made by [SmartAccountException.wrapError].
  final String? credentialId;

  /// Creates the error without a contract ID and a credential ID;
  /// [SmartAccountException.wrapError] uses it.
  const SmartAccountWalletOwnershipUnverified(String message, [Object? cause])
    : contractId = null,
      credentialId = null,
      super(SmartAccountErrorCode.walletOwnershipUnverified, message, cause);

  const SmartAccountWalletOwnershipUnverified._(
    String message, {
    required String this.contractId,
    required this.credentialId,
    Object? cause,
  }) : super(SmartAccountErrorCode.walletOwnershipUnverified, message, cause);
}

/// The wallet is missing from an indexer answer that does not yet cover the
/// latest ledger. An instance made by [SmartAccountException.wrapError]
/// carries no contract ID and no ledgers.
final class SmartAccountWalletIndexerBehind
    extends SmartAccountWalletException {
  /// The wallet that was looked up; `null` for an instance made by
  /// [SmartAccountException.wrapError].
  final String? contractId;

  /// The last ledger the indexer had indexed; `null` for an instance made by
  /// [SmartAccountException.wrapError].
  final int? indexedThroughLedger;

  /// The latest ledger of the network at the lookup; `null` for an instance
  /// made by [SmartAccountException.wrapError].
  final int? latestLedger;

  /// Creates the error without a contract ID and ledgers;
  /// [SmartAccountException.wrapError] uses it.
  const SmartAccountWalletIndexerBehind(String message, [Object? cause])
    : contractId = null,
      indexedThroughLedger = null,
      latestLedger = null,
      super(SmartAccountErrorCode.walletIndexerBehind, message, cause);

  const SmartAccountWalletIndexerBehind._(
    String message, {
    required String this.contractId,
    required int this.indexedThroughLedger,
    required int this.latestLedger,
  }) : super(SmartAccountErrorCode.walletIndexerBehind, message);
}

/// Credential-related errors (3xxx range).
sealed class SmartAccountCredentialException extends SmartAccountException {
  const SmartAccountCredentialException(
    super.code,
    super.message, [
    super.cause,
  ]);

  /// Creates a credential-not-found error using the message format
  /// `"Credential not found: <credentialId>"`. A [credentialId] that starts
  /// with `S` or `s` may be a secret seed passed by mistake, so the message
  /// describes it in place of showing it.
  static SmartAccountCredentialNotFound notFound(
    String credentialId, {
    Object? cause,
  }) => SmartAccountCredentialNotFound(
    'Credential not found: ${keyForMessage(credentialId)}',
    cause,
  );

  /// Creates a credential-already-exists error using the message format
  /// `"Credential already exists: <credentialId>"`.
  static SmartAccountCredentialAlreadyExists alreadyExists(
    String credentialId, {
    Object? cause,
  }) => SmartAccountCredentialAlreadyExists(
    'Credential already exists: $credentialId',
    cause,
  );

  /// Creates an invalid-credential error using the message format
  /// `"Invalid credential: <reason>"`.
  static SmartAccountCredentialInvalid invalid(
    String reason, {
    Object? cause,
  }) => SmartAccountCredentialInvalid('Invalid credential: $reason', cause);

  /// Creates a credential-deployment-failed error using the message format
  /// `"Credential deployment failed: <reason>"`.
  static SmartAccountCredentialDeploymentFailed deploymentFailed(
    String reason, {
    Object? cause,
  }) => SmartAccountCredentialDeploymentFailed(
    'Credential deployment failed: $reason',
    cause,
  );
}

/// The requested credential could not be found.
final class SmartAccountCredentialNotFound
    extends SmartAccountCredentialException {
  const SmartAccountCredentialNotFound(String message, [Object? cause])
    : super(SmartAccountErrorCode.credentialNotFound, message, cause);
}

/// A credential with the same identifier already exists.
final class SmartAccountCredentialAlreadyExists
    extends SmartAccountCredentialException {
  const SmartAccountCredentialAlreadyExists(String message, [Object? cause])
    : super(SmartAccountErrorCode.credentialAlreadyExists, message, cause);
}

/// The credential is invalid or malformed.
final class SmartAccountCredentialInvalid
    extends SmartAccountCredentialException {
  const SmartAccountCredentialInvalid(String message, [Object? cause])
    : super(SmartAccountErrorCode.credentialInvalid, message, cause);
}

/// Credential deployment failed.
final class SmartAccountCredentialDeploymentFailed
    extends SmartAccountCredentialException {
  const SmartAccountCredentialDeploymentFailed(String message, [Object? cause])
    : super(SmartAccountErrorCode.credentialDeploymentFailed, message, cause);
}

/// WebAuthn-related errors (4xxx range).
sealed class WebAuthnException extends SmartAccountException {
  const WebAuthnException(super.code, super.message, [super.cause]);

  /// Creates a WebAuthn registration-failed error using the message format
  /// `"WebAuthn registration failed: <reason>"`.
  static WebAuthnRegistrationFailed registrationFailed(
    String reason, {
    Object? cause,
  }) => WebAuthnRegistrationFailed(
    'WebAuthn registration failed: $reason',
    cause,
  );

  /// Creates a WebAuthn authentication-failed error using the message format
  /// `"WebAuthn authentication failed: <reason>"`.
  static WebAuthnAuthenticationFailed authenticationFailed(
    String reason, {
    Object? cause,
  }) => WebAuthnAuthenticationFailed(
    'WebAuthn authentication failed: $reason',
    cause,
  );

  /// Creates a WebAuthn-not-supported error. When [details] is omitted the
  /// default message `"WebAuthn is not supported on this platform"` is used.
  static WebAuthnNotSupported notSupported({String? details, Object? cause}) =>
      WebAuthnNotSupported(
        message: details ?? 'WebAuthn is not supported on this platform',
        cause: cause,
      );

  /// Creates a user-cancelled WebAuthn operation error with the default
  /// message `"User cancelled WebAuthn operation"`.
  static WebAuthnCancelled cancelled({Object? cause}) =>
      WebAuthnCancelled(cause: cause);
}

/// WebAuthn registration failed.
final class WebAuthnRegistrationFailed extends WebAuthnException {
  const WebAuthnRegistrationFailed(String message, [Object? cause])
    : super(SmartAccountErrorCode.webauthnRegistrationFailed, message, cause);
}

/// WebAuthn authentication failed.
final class WebAuthnAuthenticationFailed extends WebAuthnException {
  const WebAuthnAuthenticationFailed(String message, [Object? cause])
    : super(SmartAccountErrorCode.webauthnAuthenticationFailed, message, cause);
}

/// WebAuthn is not supported on the current platform.
final class WebAuthnNotSupported extends WebAuthnException {
  const WebAuthnNotSupported({
    String message = 'WebAuthn is not supported on this platform',
    Object? cause,
  }) : super(SmartAccountErrorCode.webauthnNotSupported, message, cause);
}

/// The user cancelled the WebAuthn operation.
final class WebAuthnCancelled extends WebAuthnException {
  const WebAuthnCancelled({
    String message = 'User cancelled WebAuthn operation',
    Object? cause,
  }) : super(SmartAccountErrorCode.webauthnCancelled, message, cause);
}

/// Transaction-related errors (5xxx range).
sealed class SmartAccountTransactionException extends SmartAccountException {
  const SmartAccountTransactionException(
    super.code,
    super.message, [
    super.cause,
  ]);

  /// Creates a transaction-simulation-failed error using the message format
  /// `"Transaction simulation failed: <reason>"`.
  static SmartAccountTransactionSimulationFailed simulationFailed(
    String reason, {
    Object? cause,
  }) => SmartAccountTransactionSimulationFailed(
    'Transaction simulation failed: $reason',
    cause,
  );

  /// Creates a failure with the response's event snapshot and reported code.
  @internal
  static SmartAccountTransactionSimulationFailed simulationFailedFor(
    String reason,
    SimulateTransactionResponse response,
  ) => SmartAccountTransactionSimulationFailed.withSimulationData(
    'Transaction simulation failed: $reason',
    diagnosticEventsXdr: response.resultError == null
        ? const <String>[]
        : response.events ?? const <String>[],
    reportedContractError: response.reportedContractError(),
  );

  /// Creates a transaction-signing-failed error using the message format
  /// `"Transaction signing failed: <reason>"`.
  static SmartAccountTransactionSigningFailed signingFailed(
    String reason, {
    Object? cause,
  }) => SmartAccountTransactionSigningFailed(
    'Transaction signing failed: $reason',
    cause,
  );

  /// Creates a transaction-submission-failed error using the message format
  /// `"Transaction submission failed: <reason>"`.
  static SmartAccountTransactionSubmissionFailed submissionFailed(
    String reason, {
    Object? cause,
  }) => SmartAccountTransactionSubmissionFailed(
    'Transaction submission failed: $reason',
    cause,
  );

  /// Creates a transaction-timeout error. When [details] is omitted the
  /// default message `"Transaction timed out"` is used.
  static SmartAccountTransactionTimeout timeout({
    String? details,
    Object? cause,
  }) => SmartAccountTransactionTimeout(
    message: details ?? 'Transaction timed out',
    cause: cause,
  );
}

/// Transaction simulation failed.
final class SmartAccountTransactionSimulationFailed
    extends SmartAccountTransactionException {
  /// Immutable snapshot of base64 [XdrDiagnosticEvent] strings in emission
  /// order, including duplicates and entries that cannot be decoded.
  final List<String> diagnosticEventsXdr;

  /// The heuristic selection from [SimulateTransactionResponse.reportedContractError].
  /// Without RPC debug events, only a contract-error header supplies a code.
  final ReportedContractError? reportedContractError;

  /// Creates a simulation failure without diagnostic data.
  const SmartAccountTransactionSimulationFailed(String message, [Object? cause])
    : diagnosticEventsXdr = const <String>[],
      reportedContractError = null,
      super(SmartAccountErrorCode.transactionSimulationFailed, message, cause);

  /// Creates a failure with a copied event snapshot and a reported code.
  ///
  /// Diagnostic provenance appends the code and optional contract ID to
  /// [message]. The inherited SDK [code] remains independent of the contract
  /// code. See [SimulateTransactionResponse.reportedContractError] for the
  /// heuristic's limits, including earlier caught or rolled-back errors.
  SmartAccountTransactionSimulationFailed.withSimulationData(
    String message, {
    required List<String> diagnosticEventsXdr,
    required this.reportedContractError,
    Object? cause,
  }) : diagnosticEventsXdr = List<String>.unmodifiable(diagnosticEventsXdr),
       super(
         SmartAccountErrorCode.transactionSimulationFailed,
         reportedContractError?.appendToMessage(message) ?? message,
         cause,
       );
}

/// Transaction signing failed.
final class SmartAccountTransactionSigningFailed
    extends SmartAccountTransactionException {
  const SmartAccountTransactionSigningFailed(String message, [Object? cause])
    : super(SmartAccountErrorCode.transactionSigningFailed, message, cause);
}

/// Transaction submission failed.
final class SmartAccountTransactionSubmissionFailed
    extends SmartAccountTransactionException {
  const SmartAccountTransactionSubmissionFailed(String message, [Object? cause])
    : super(SmartAccountErrorCode.transactionSubmissionFailed, message, cause);
}

/// Transaction did not reach a final state within the allotted time.
final class SmartAccountTransactionTimeout
    extends SmartAccountTransactionException {
  const SmartAccountTransactionTimeout({
    String message = 'Transaction timed out',
    Object? cause,
  }) : super(SmartAccountErrorCode.transactionTimeout, message, cause);
}

/// Signer-related errors (6xxx range).
sealed class SmartAccountSignerException extends SmartAccountException {
  const SmartAccountSignerException(super.code, super.message, [super.cause]);

  /// Creates a signer-not-found error using the message format
  /// `"Signer not found: <signerId>"`.
  static SmartAccountSignerNotFound notFound(
    String signerId, {
    Object? cause,
  }) => SmartAccountSignerNotFound('Signer not found: $signerId', cause);

  /// Creates an invalid-signer error using the message format
  /// `"Invalid signer: <reason>"`.
  static SmartAccountSignerInvalid invalid(String reason, {Object? cause}) =>
      SmartAccountSignerInvalid('Invalid signer: $reason', cause);
}

/// The requested signer could not be found.
final class SmartAccountSignerNotFound extends SmartAccountSignerException {
  const SmartAccountSignerNotFound(String message, [Object? cause])
    : super(SmartAccountErrorCode.signerNotFound, message, cause);
}

/// The signer is invalid or malformed.
final class SmartAccountSignerInvalid extends SmartAccountSignerException {
  const SmartAccountSignerInvalid(String message, [Object? cause])
    : super(SmartAccountErrorCode.signerInvalid, message, cause);
}

/// Validation-related errors (7xxx range).
sealed class SmartAccountValidationException extends SmartAccountException {
  const SmartAccountValidationException(
    super.code,
    super.message, [
    super.cause,
  ]);

  /// Creates an invalid-address error using the message format
  /// `"Invalid address: <address>"`.
  static SmartAccountInvalidAddress invalidAddress(
    String address, {
    Object? cause,
  }) => SmartAccountInvalidAddress('Invalid address: $address', cause);

  /// Creates an invalid-amount error using the message format
  /// `"Invalid amount: <amount>"`, optionally followed by ` - <reason>`
  /// when [reason] is supplied.
  static SmartAccountInvalidAmount invalidAmount(
    String amount, {
    String? reason,
    Object? cause,
  }) {
    final suffix = reason == null ? '' : ' - $reason';
    return SmartAccountInvalidAmount('Invalid amount: $amount$suffix', cause);
  }

  /// Creates an invalid-input error using the message format
  /// `"Invalid input for <field>: <reason>"`.
  static SmartAccountInvalidInput invalidInput(
    String field,
    String reason, {
    Object? cause,
  }) => SmartAccountInvalidInput('Invalid input for $field: $reason', cause);
}

/// The supplied address is not a valid Stellar address.
final class SmartAccountInvalidAddress extends SmartAccountValidationException {
  const SmartAccountInvalidAddress(String message, [Object? cause])
    : super(SmartAccountErrorCode.invalidAddress, message, cause);
}

/// The supplied amount is not valid.
final class SmartAccountInvalidAmount extends SmartAccountValidationException {
  const SmartAccountInvalidAmount(String message, [Object? cause])
    : super(SmartAccountErrorCode.invalidAmount, message, cause);
}

/// The supplied input is not valid.
final class SmartAccountInvalidInput extends SmartAccountValidationException {
  const SmartAccountInvalidInput(String message, [Object? cause])
    : super(SmartAccountErrorCode.invalidInput, message, cause);
}

/// Storage-related errors (8xxx range).
sealed class SmartAccountStorageException extends SmartAccountException {
  const SmartAccountStorageException(super.code, super.message, [super.cause]);

  /// Creates a storage-read-failed error using the message format
  /// `"Storage read failed for key: <key>"`.
  static SmartAccountStorageReadFailed readFailed(
    String key, {
    Object? cause,
  }) =>
      SmartAccountStorageReadFailed('Storage read failed for key: $key', cause);

  /// Creates a storage-write-failed error using the message format
  /// `"Storage write failed for key: <key>"`.
  static SmartAccountStorageWriteFailed writeFailed(
    String key, {
    Object? cause,
  }) => SmartAccountStorageWriteFailed(
    'Storage write failed for key: $key',
    cause,
  );
}

/// Reading from the storage backend failed.
final class SmartAccountStorageReadFailed extends SmartAccountStorageException {
  const SmartAccountStorageReadFailed(String message, [Object? cause])
    : super(SmartAccountErrorCode.storageReadFailed, message, cause);
}

/// Writing to the storage backend failed.
final class SmartAccountStorageWriteFailed
    extends SmartAccountStorageException {
  const SmartAccountStorageWriteFailed(String message, [Object? cause])
    : super(SmartAccountErrorCode.storageWriteFailed, message, cause);
}

/// Session-related errors (9xxx range).
sealed class SmartAccountSessionException extends SmartAccountException {
  const SmartAccountSessionException(super.code, super.message, [super.cause]);

  /// Creates a session-expired error. When [sessionId] is provided the
  /// message format is `"Session expired: <sessionId>"`; otherwise the
  /// default message `"Session has expired"` is used.
  static SmartAccountSessionExpired expired({
    String? sessionId,
    Object? cause,
  }) => SmartAccountSessionExpired(
    message: sessionId == null
        ? 'Session has expired'
        : 'Session expired: $sessionId',
    cause: cause,
  );

  /// Creates an invalid-session error using the message format
  /// `"Invalid session: <reason>"`.
  static SmartAccountSessionInvalid invalid(String reason, {Object? cause}) =>
      SmartAccountSessionInvalid('Invalid session: $reason', cause);
}

/// Session has expired.
final class SmartAccountSessionExpired extends SmartAccountSessionException {
  const SmartAccountSessionExpired({
    String message = 'Session has expired',
    Object? cause,
  }) : super(SmartAccountErrorCode.sessionExpired, message, cause);
}

/// Session is invalid or malformed.
final class SmartAccountSessionInvalid extends SmartAccountSessionException {
  const SmartAccountSessionInvalid(String message, [Object? cause])
    : super(SmartAccountErrorCode.sessionInvalid, message, cause);
}

/// Indexer-related errors (10xxx range).
sealed class SmartAccountIndexerException extends SmartAccountException {
  const SmartAccountIndexerException(super.code, super.message, [super.cause]);

  /// Creates an indexer request-failed error using the message format
  /// `"Indexer request failed: <reason>"`.
  static SmartAccountIndexerRequestFailed requestFailed(
    String reason, {
    Object? cause,
  }) => SmartAccountIndexerRequestFailed(
    'Indexer request failed: $reason',
    cause,
  );

  /// Creates an indexer timeout error using the message format
  /// `"Indexer request timed out: <url>"`.
  static SmartAccountIndexerTimeout timeout(String url, {Object? cause}) =>
      SmartAccountIndexerTimeout('Indexer request timed out: $url', cause);
}

/// The indexer request failed (network error or non-success HTTP status).
final class SmartAccountIndexerRequestFailed
    extends SmartAccountIndexerException {
  const SmartAccountIndexerRequestFailed(String message, [Object? cause])
    : super(SmartAccountErrorCode.indexerRequestFailed, message, cause);
}

/// The indexer request timed out.
final class SmartAccountIndexerTimeout extends SmartAccountIndexerException {
  const SmartAccountIndexerTimeout(String message, [Object? cause])
    : super(SmartAccountErrorCode.indexerTimeout, message, cause);
}

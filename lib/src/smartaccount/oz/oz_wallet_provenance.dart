// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:dio/dio.dart' as dio;
import 'package:meta/meta.dart';

import '../../invoke_host_function_operation.dart';
import '../../key_pair.dart';
import '../../memo.dart';
import '../../network.dart';
import '../../requests/request_builder.dart';
import '../../soroban/soroban_auth.dart';
import '../../soroban/soroban_server.dart';
import '../../transaction.dart';
import '../../util.dart';
import '../../xdr/xdr.dart';
import '../core/allow_credential.dart';
import '../core/smart_account_constants.dart';
import '../core/smart_account_errors.dart';
import '../core/smart_account_utils.dart';
import '../core/web_authn_provider.dart';
import 'oz_base64url.dart';
import 'oz_builders.dart';
import 'oz_cancellation.dart';
import 'oz_constants.dart';
import 'oz_contract_error_codes.dart';
import 'oz_indexer_client.dart';
import 'oz_internal_pipeline_interfaces.dart';
import 'oz_secure_nonce.dart';
import 'oz_smart_account_config.dart';
import 'oz_smart_account_signatures.dart';
import 'oz_smart_account_types.dart';
import 'oz_storage_adapter.dart';
import 'oz_submission_routing.dart';
import 'oz_transaction_timeout.dart';
import 'oz_validation.dart';

/// How a credential record relates to the wallet it names.
@internal
enum OZRecordKind {
  /// Names a wallet at an address derived from its credential, or no
  /// wallet, and has no context rule ID: the record of a wallet's birth
  /// signer.
  birthSigner,

  /// Has a context rule ID: the record of a passkey added to a wallet.
  secondary,

  /// Names a wallet off the derived addresses and has no context rule ID.
  neither,
}

/// Whether this device verified the wallet of [record].
@internal
bool ozIsApproved(OZStoredCredential record) =>
    record.deploymentStatus == OZCredentialDeploymentStatus.deployed &&
    record.birthWasmHash != null &&
    (record.contractId ?? '').isNotEmpty;

/// Whether [record] marks a passkey this device added to a wallet without
/// approving it yet.
@internal
bool ozIsAdditionMarker(OZStoredCredential record) =>
    record.contextRuleId != null &&
    record.birthWasmHash != null &&
    record.deploymentStatus != OZCredentialDeploymentStatus.deployed;

/// Returns [record], the record of a passkey added to its wallet, approved
/// for that wallet.
@internal
OZStoredCredential ozApprovedAddition(OZStoredCredential record) =>
    record.copyWith(
      deploymentStatus: OZCredentialDeploymentStatus.deployed,
      deploymentError: null,
      setDeploymentError: true,
    );

/// Returns the kind of [record], given the addresses derived from its
/// credential for every accepted deployer.
@internal
OZRecordKind ozRecordKind(
  OZStoredCredential record,
  List<String> derivedAddresses,
) {
  if (record.contextRuleId != null) return OZRecordKind.secondary;
  final contractId = record.contractId;
  return contractId == null ||
          contractId.isEmpty ||
          derivedAddresses.contains(contractId)
      ? OZRecordKind.birthSigner
      : OZRecordKind.neither;
}

/// Whether [policies], a constructor policy map, equals `defaultPolicies` or
/// one of the `acceptedPolicySets` of [config], compared by XDR encoding.
@internal
bool ozIsAcceptedPolicySet(OZSmartAccountConfig config, XdrSCVal policies) {
  final encoded = policies.toBase64EncodedXdrString();
  return [
    config.encodedDefaultPolicies,
    ...config.encodedAcceptedPolicySets,
  ].any((set) => set.toBase64EncodedXdrString() == encoded);
}

/// Returns the key data of a WebAuthn signer: the 65-byte uncompressed
/// [publicKey] followed by [credentialId].
///
/// Throws [SmartAccountInvalidInput] for a key that is no P-256 point, an
/// empty [credentialId], or key data longer than the account contract
/// accepts.
@internal
Uint8List ozWebAuthnKeyData(Uint8List publicKey, Uint8List credentialId) {
  SmartAccountUtils.requireUncompressedPublicKey(publicKey);
  if (credentialId.isEmpty ||
      publicKey.length + credentialId.length > OZConstants.maxExternalKeySize) {
    throw SmartAccountValidationException.invalidInput(
      'credentialId',
      'A WebAuthn credential ID must hold 1 to '
          '${OZConstants.maxExternalKeySize - publicKey.length} bytes, got: '
          '${credentialId.length}',
    );
  }
  return Uint8List.fromList([...publicKey, ...credentialId]);
}

/// Returns the hash of [envelope] on the network of [networkPassphrase] and,
/// for a fee bump, the hash of its inner transaction, both as lowercase hex.
/// A V0 envelope has no inner hash.
@internal
({String outer, String? inner}) ozEnvelopeHashes(
  XdrTransactionEnvelope envelope,
  String networkPassphrase,
) {
  final networkId = XdrHash(Network(networkPassphrase).networkId);
  String hashOf(XdrTransactionSignaturePayloadTaggedTransaction tagged) {
    // The decoded XDR encodes to the bytes the network hashed; a parsed
    // Transaction re-encodes its own objects.
    final stream = XdrDataOutputStream();
    XdrTransactionSignaturePayload.encode(
      stream,
      XdrTransactionSignaturePayload(networkId, tagged),
    );
    return Util.bytesToHex(Util.hash(Uint8List.fromList(stream.bytes)));
  }

  XdrTransactionSignaturePayloadTaggedTransaction v1(XdrTransaction tx) =>
      XdrTransactionSignaturePayloadTaggedTransaction(
        XdrEnvelopeType.ENVELOPE_TYPE_TX,
      )..tx = tx;

  switch (envelope.discriminant) {
    case XdrEnvelopeType.ENVELOPE_TYPE_TX:
      return (outer: hashOf(v1(envelope.v1!.tx)), inner: null);
    case XdrEnvelopeType.ENVELOPE_TYPE_TX_FEE_BUMP:
      final feeBump = envelope.feeBump!.tx;
      return (
        outer: hashOf(
          XdrTransactionSignaturePayloadTaggedTransaction(
            XdrEnvelopeType.ENVELOPE_TYPE_TX_FEE_BUMP,
          )..feeBump = feeBump,
        ),
        inner: hashOf(v1(feeBump.innerTx.v1!.tx)),
      );
    default:
      return (
        outer: Util.bytesToHex(
          Transaction.fromV0EnvelopeXdr(
            envelope.v0!,
          ).hash(Network(networkPassphrase)),
        ),
        inner: null,
      );
  }
}

/// Returns the operations of the transaction in [envelope] that can create
/// a contract: those of a V1 transaction, the inner one's for a fee bump. A
/// V0 transaction carries no Soroban data, so none of its operations can.
@internal
List<XdrOperation> ozEnvelopeOperations(XdrTransactionEnvelope envelope) =>
    switch (envelope.discriminant) {
      XdrEnvelopeType.ENVELOPE_TYPE_TX => envelope.v1!.tx.operations,
      XdrEnvelopeType.ENVELOPE_TYPE_TX_FEE_BUMP =>
        envelope.feeBump!.tx.innerTx.v1!.tx.operations,
      _ => const <XdrOperation>[],
    };

/// Builds the signature of an assertion, its DER signature normalised to
/// the compact low-S form.
///
/// Throws [SmartAccountInvalidInput] for a DER signature that does not parse
/// strictly.
@internal
OZWebAuthnSignature ozWebAuthnSignature(WebAuthnAuthenticationResult result) =>
    OZWebAuthnSignature(
      authenticatorData: result.authenticatorData,
      clientData: result.clientDataJSON,
      signature: SmartAccountUtils.normalizeSignature(result.signature),
    );

/// Runs the WebAuthn prompt of [provider] over [challenge], restricted to
/// [allowCredentials] when given, after checking [cancelToken].
///
/// A [WebAuthnException] of the provider passes unchanged; any other error
/// becomes [WebAuthnAuthenticationFailed] with the message
/// `'$failureMessage: <error>'` and the error as cause.
@internal
Future<WebAuthnAuthenticationResult> ozWebAuthnAuthenticate(
  WebAuthnProvider provider, {
  required Uint8List challenge,
  List<WebAuthnAllowCredential>? allowCredentials,
  dio.CancelToken? cancelToken,
  String failureMessage = 'WebAuthn authentication failed',
}) async {
  ozCheckCancellation(cancelToken);
  try {
    return await provider.authenticate(
      challenge: challenge,
      allowCredentials: allowCredentials,
    );
  } catch (e) {
    if (e is WebAuthnException) rethrow;
    throw WebAuthnException.authenticationFailed(
      '$failureMessage: $e',
      cause: e,
    );
  }
}

/// A WebAuthn assertion and the challenge it signs.
@internal
typedef OZAssertion = ({
  Uint8List challenge,
  WebAuthnAuthenticationResult result,
});

/// A wallet birth verified from its creation transaction.
@internal
typedef OZVerifiedBirth = ({String birthWasmHash, Uint8List birthSignerKey});

/// A creation transaction read from RPC or Horizon.
typedef _FetchedTransaction = ({
  String? envelopeXdr,
  int? ledger,
  bool successful,
});

/// The creation claim of an indexer candidate.
typedef _IndexerClaim = ({String hash, int ledger, String birthWasmHash});

/// The creations of a target contract among a transaction's top-level
/// operations.
typedef _TargetCreations = ({
  List<XdrCreateContractArgsV2> v2,
  bool v1,
  ({String outer, String? inner}) hashes,
});

final RegExp _hashHex = RegExp(r'^[0-9a-f]{64}$');

/// Reads and checks what passkey connects, sync, adding and confirming a
/// passkey need: contract instances, a wallet's birth, a live context rule,
/// a transaction's outcome, and a fresh WebAuthn assertion verified through
/// the configured verifier.
@internal
class OZWalletProvenance {
  /// Creates the routines for the kit [_kit].
  OZWalletProvenance(this._kit);

  final OZSmartAccountKitInterface _kit;

  OZSmartAccountConfig get _config => _kit.config;

  /// Returns the addresses derived from [credentialId] for the configured
  /// deployer and every accepted deployer, the configured one first.
  Future<List<String>> derivedAddresses(Uint8List credentialId) async {
    final deployers = await _acceptedDeployers();
    return deployers
        .map(
          (deployer) => SmartAccountUtils.deriveContractAddress(
            credentialId: credentialId,
            deployerPublicKey: deployer,
            networkPassphrase: _config.networkPassphrase,
          ),
        )
        .toSet()
        .toList(growable: false);
  }

  Future<List<String>> _acceptedDeployers() async => [
    (await _kit.getDeployer()).accountId,
    ..._config.acceptedDeployers,
  ];

  /// Reads the instance entries of [contractIds] in one request. Returns the
  /// entries found, keyed by contract, and the RPC's latest ledger.
  ///
  /// Throws [SmartAccountTransactionSubmissionFailed] when the RPC answers
  /// with an error; a failed request throws unchanged.
  Future<({Map<String, LedgerEntry> entries, int latestLedger})> readInstances(
    List<String> contractIds,
  ) async {
    final keys = {
      for (final contractId in contractIds)
        (XdrLedgerKey(XdrLedgerEntryType.CONTRACT_DATA)
                  ..contractData = XdrLedgerKeyContractData(
                    Address.forContractId(contractId).toXdr(),
                    XdrSCVal.forLedgerKeyContractInstance(),
                    XdrContractDataDurability.PERSISTENT,
                  ))
                .toBase64EncodedXdrString():
            contractId,
    };
    final response = await _kit.sorobanServer.getLedgerEntries(
      keys.keys.toList(growable: false),
    );
    final latestLedger = response.latestLedger;
    if (response.error != null || latestLedger == null) {
      throw SmartAccountTransactionException.submissionFailed(
        'Contract lookup failed for ${contractIds.join(', ')}: '
        '${response.error?.message ?? 'no latest ledger in the answer'}',
      );
    }
    return (
      entries: {
        for (final entry in response.entries ?? const <LedgerEntry>[])
          if (keys[entry.key] != null) keys[entry.key]!: entry,
      },
      latestLedger: latestLedger,
    );
  }

  /// Verifies the birth of the wallet [contractId] from its creation
  /// transaction and returns its birth WASM and birth signer key.
  ///
  /// [localHash], the hash a record of this device holds, is tried first:
  /// when it names a successful transaction that creates [contractId] at
  /// top level, that transaction decides. Otherwise the indexer names the
  /// creation, checked against [latestLedger]. The birth signer must be the
  /// passkey [credentialId] and, when given, have [publicKey].
  ///
  /// Throws [SmartAccountWalletProvenanceUnverified] when the birth cannot
  /// be verified or contradicts the birth profile,
  /// [SmartAccountWalletOwnershipUnverified] when another passkey is the
  /// birth signer, and [SmartAccountWalletIndexerBehind] when the wallet is
  /// missing from an indexer answer that is behind. A failed request
  /// throws unchanged.
  Future<OZVerifiedBirth> verifyBirth({
    required String contractId,
    required Uint8List credentialId,
    required Uint8List? publicKey,
    required String? localHash,
    required int latestLedger,
  }) async {
    _FetchedTransaction? local;
    if (localHash != null) {
      local = await _fetchTransaction(localHash);
      if (local != null && local.successful) {
        final creations = _targetCreations(contractId, local);
        if (creations.v1 || creations.v2.isNotEmpty) {
          return _verifyCreation(
            contractId: contractId,
            transaction: local,
            creations: creations,
            claimedHash: localHash,
            credentialId: credentialId,
            publicKey: publicKey,
          );
        }
      }
    }
    final indexer = _kit.indexerClient;
    if (indexer == null) {
      if (localHash != null && local == null) {
        throw _historyUnavailable(contractId, localHash);
      }
      throw _provenance(
        contractId,
        SmartAccountWalletProvenanceReason.creationHashUnknown,
        localHash == null
            ? 'No hash of its creation transaction is known: this device '
                  'holds none, and no indexer is configured.'
            : 'No usable hash of its creation transaction is known on this '
                  'device: its transaction $localHash failed or holds no '
                  'creation of it, and no indexer is configured.',
      );
    }
    final claim = await _indexerClaim(
      indexer,
      contractId,
      credentialId,
      latestLedger,
    );
    final fetched = await _fetchTransaction(claim.hash);
    if (fetched == null) throw _historyUnavailable(contractId, claim.hash);
    return _verifyCreation(
      contractId: contractId,
      transaction: fetched,
      creations: _targetCreations(contractId, fetched),
      claimedHash: claim.hash,
      claimedLedger: claim.ledger,
      claimedWasmHash: claim.birthWasmHash,
      credentialId: credentialId,
      publicKey: publicKey,
    );
  }

  /// Reads transaction [hash] from RPC, then from Horizon. Returns `null`
  /// when neither holds it.
  Future<_FetchedTransaction?> _fetchTransaction(String hash) async {
    final rpc = await _kit.sorobanServer.getTransaction(hash);
    final rpcError = rpc.error;
    if (rpcError != null) {
      throw SmartAccountTransactionException.submissionFailed(
        'Transaction lookup failed for $hash: RPC error ${rpcError.code}: '
        '${rpcError.message}',
      );
    }
    switch (rpc.status) {
      case GetTransactionResponse.STATUS_SUCCESS:
      case GetTransactionResponse.STATUS_FAILED:
        return (
          envelopeXdr: rpc.envelopeXdr,
          ledger: rpc.ledger,
          successful: rpc.status == GetTransactionResponse.STATUS_SUCCESS,
        );
      case GetTransactionResponse.STATUS_NOT_FOUND:
        break;
      default:
        throw SmartAccountTransactionException.submissionFailed(
          'Transaction lookup failed for $hash: unknown RPC status '
          '${rpc.status}',
        );
    }
    final horizon = _kit.horizon;
    if (horizon == null) return null;
    try {
      final transaction = await horizon.transactions.transaction(hash);
      return (
        envelopeXdr: transaction.envelopeXdr,
        ledger: transaction.ledger,
        successful: transaction.successful,
      );
    } on ErrorResponse catch (e) {
      // 404: unknown there; 410: older than the history the server keeps.
      if (e.code == 404 || e.code == 410) return null;
      rethrow;
    }
  }

  /// Decodes [transaction] and returns its top-level operations that create
  /// [contractId].
  _TargetCreations _targetCreations(
    String contractId,
    _FetchedTransaction transaction,
  ) {
    final XdrTransactionEnvelope envelope;
    try {
      envelope = XdrTransactionEnvelope.fromBase64EncodedXdrString(
        transaction.envelopeXdr!,
      );
    } catch (e) {
      throw _provenance(
        contractId,
        SmartAccountWalletProvenanceReason.historyUndecodable,
        'Its creation transaction cannot be decoded.',
        cause: e,
      );
    }
    bool creates(XdrContractIDPreimage preimage) =>
        SmartAccountUtils.contractIdFromPreimage(
          preimage,
          _config.networkPassphrase,
        ) ==
        contractId;
    final v2 = <XdrCreateContractArgsV2>[];
    var v1 = false;
    for (final operation in ozEnvelopeOperations(envelope)) {
      final function = operation.body.invokeHostFunctionOp?.function;
      switch (function?.type) {
        case XdrHostFunctionType.HOST_FUNCTION_TYPE_CREATE_CONTRACT_V2
            when creates(function!.createContractV2!.contractIDPreimage):
          v2.add(function.createContractV2!);
        case XdrHostFunctionType.HOST_FUNCTION_TYPE_CREATE_CONTRACT
            when creates(function!.createContract!.contractIDPreimage):
          v1 = true;
      }
    }
    return (
      v2: v2,
      v1: v1,
      hashes: ozEnvelopeHashes(envelope, _config.networkPassphrase),
    );
  }

  Future<OZVerifiedBirth> _verifyCreation({
    required String contractId,
    required _FetchedTransaction transaction,
    required _TargetCreations creations,
    required String claimedHash,
    int? claimedLedger,
    String? claimedWasmHash,
    required Uint8List credentialId,
    required Uint8List? publicKey,
  }) async {
    Never refuse(SmartAccountWalletProvenanceReason reason, String details) =>
        throw _provenance(contractId, reason, details);
    final hash = claimedHash.toLowerCase();
    if (hash != creations.hashes.outer && hash != creations.hashes.inner) {
      refuse(
        SmartAccountWalletProvenanceReason.claimMismatch,
        'The transaction read for $hash hashes to ${creations.hashes.outer}.',
      );
    }
    final ledger = transaction.ledger;
    if (!transaction.successful ||
        ledger == null ||
        ledger < 1 ||
        (claimedLedger != null && ledger != claimedLedger)) {
      refuse(
        SmartAccountWalletProvenanceReason.claimMismatch,
        'Its creation transaction $hash is not a successful transaction '
        'in ledger ${claimedLedger ?? 'from 1 on'}.',
      );
    }
    if (creations.v1) {
      refuse(
        SmartAccountWalletProvenanceReason.birthProfileMismatch,
        'Transaction $hash creates it without constructor arguments.',
      );
    }
    if (creations.v2.isEmpty) {
      refuse(
        SmartAccountWalletProvenanceReason.notTopLevelCreation,
        'Transaction $hash creates it inside a contract call, which its '
        'envelope cannot prove.',
      );
    }
    if (creations.v2.length > 1) {
      refuse(
        SmartAccountWalletProvenanceReason.claimMismatch,
        'Transaction $hash holds more than one creation of it.',
      );
    }
    final creation = creations.v2.single;
    final wasmHash = creation.executable.wasmHash == null
        ? null
        : Util.bytesToHex(creation.executable.wasmHash!.hash);
    if (wasmHash == null ||
        (claimedWasmHash != null && wasmHash != claimedWasmHash)) {
      refuse(
        SmartAccountWalletProvenanceReason.claimMismatch,
        'Transaction $hash does not create it from the WASM '
        '${claimedWasmHash ?? 'of an uploaded contract'}.',
      );
    }
    final preimageAddress = creation.contractIDPreimage.fromAddress?.address;
    final deployer =
        preimageAddress?.discriminant ==
            XdrSCAddressType.SC_ADDRESS_TYPE_ACCOUNT
        ? preimageAddress!.toStrKey()
        : null;
    if (deployer == null || !(await _acceptedDeployers()).contains(deployer)) {
      refuse(
        SmartAccountWalletProvenanceReason.birthProfileMismatch,
        'Its deployer ${deployer ?? 'is no account and'} is neither the '
        'configured deployer nor in acceptedDeployers.',
      );
    }
    if (!_config.acceptedBirthWasmHashes.contains(wasmHash)) {
      refuse(
        SmartAccountWalletProvenanceReason.birthBuildNotAccepted,
        'It was created from the WASM $wasmHash, which is not in '
        'acceptedBirthWasmHashes.',
      );
    }
    final birthSigner = _birthSigner(creation.constructorArgs);
    if (birthSigner == null ||
        !Util.constantTimeEquals(
          creation.contractIDPreimage.fromAddress!.salt.uint256,
          SmartAccountUtils.getContractSalt(birthSigner.credentialId),
        )) {
      refuse(
        SmartAccountWalletProvenanceReason.birthProfileMismatch,
        'Its constructor arguments do not fit the birth profile: one '
        'WebAuthn signer of the configured verifier whose credential ID '
        'gives the salt, and defaultPolicies or one of acceptedPolicySets.',
      );
    }
    if (!Util.constantTimeEquals(birthSigner.credentialId, credentialId) ||
        (publicKey != null &&
            !Util.constantTimeEquals(birthSigner.publicKey, publicKey))) {
      throw SmartAccountWalletException.ownershipUnverified(
        contractId: contractId,
        credentialId: ozBase64UrlEncode(credentialId),
        details:
            'The passkey ${ozBase64UrlEncode(credentialId)} is not the birth '
            'signer of wallet $contractId.',
      );
    }
    return (birthWasmHash: wasmHash, birthSignerKey: birthSigner.publicKey);
  }

  /// Returns the birth signer of constructor [args] when they fit the birth
  /// profile: one signer vector with one WebAuthn signer of the configured
  /// verifier, and an accepted policy map.
  ({Uint8List publicKey, Uint8List credentialId})? _birthSigner(
    List<XdrSCVal> args,
  ) {
    if (args.length != 2) return null;
    final signers = args[0].vec;
    if (signers == null ||
        signers.length != 1 ||
        !ozIsAcceptedPolicySet(_config, args[1])) {
      return null;
    }
    final signer = signers.single.vec;
    final verifier = signer != null && signer.length == 3
        ? signer[1].address
        : null;
    final keyData = signer?[2].bytes?.sCBytes;
    if (ozUtf8Text(signer?[0].symBytes) != 'External' ||
        verifier?.discriminant != XdrSCAddressType.SC_ADDRESS_TYPE_CONTRACT ||
        verifier!.toStrKey() != _config.webauthnVerifierAddress ||
        keyData == null ||
        keyData.length <= SmartAccountConstants.secp256r1PublicKeySize) {
      return null;
    }
    final publicKey = Uint8List.fromList(
      keyData.sublist(0, SmartAccountConstants.secp256r1PublicKeySize),
    );
    try {
      SmartAccountUtils.requireUncompressedPublicKey(publicKey);
    } on SmartAccountValidationException {
      return null;
    }
    return (
      publicKey: publicKey,
      credentialId: Uint8List.fromList(
        keyData.sublist(SmartAccountConstants.secp256r1PublicKeySize),
      ),
    );
  }

  /// Asks the indexer for the creation of [contractId] and checks the
  /// wallet's candidate in the answer. Reducer errors and a lag do not refuse
  /// a complete candidate, since only its own creation is used and checked.
  Future<_IndexerClaim> _indexerClaim(
    OZIndexerClient indexer,
    String contractId,
    Uint8List credentialId,
    int latestLedger,
  ) async {
    Never refuse(SmartAccountWalletProvenanceReason reason, String details) =>
        throw _provenance(contractId, reason, details);
    final OZCredentialLookupResponse answer;
    try {
      answer = await indexer.lookupByCredentialId(
        ozBase64UrlEncode(credentialId),
      );
    } on SmartAccountIndexerRequestFailed catch (e) {
      if (e.cause is! OZIndexerMalformedResponse) rethrow;
      throw _provenance(
        contractId,
        SmartAccountWalletProvenanceReason.indexerMalformed,
        'The indexer answer is malformed: ${e.message}',
        cause: e,
      );
    }
    final reasons = answer.incompleteReasons ?? const <String>[];
    final reducerErrors = reasons.contains('reducer_errors');
    final behind =
        reasons.contains('index_behind') ||
        answer.indexedThroughLedger < latestLedger;
    if (!answer.complete &&
        !behind &&
        !reducerErrors &&
        answer.contracts.every((c) => _parseCandidate(c) != null)) {
      refuse(
        SmartAccountWalletProvenanceReason.indexerMalformed,
        'The indexer answer is incomplete without being behind, holding an '
        'incomplete contract or reporting reducer errors.',
      );
    }
    final entries = answer.contracts
        .where((c) => c.contractId == contractId)
        .toList(growable: false);
    if (entries.isEmpty) {
      if (behind) {
        throw SmartAccountWalletException.indexerBehind(
          contractId: contractId,
          indexedThroughLedger: answer.indexedThroughLedger,
          latestLedger: latestLedger,
        );
      }
      if (reducerErrors) {
        refuse(
          SmartAccountWalletProvenanceReason.indexerReducerErrors,
          'The indexer reports reducer errors and does not hold it.',
        );
      }
      refuse(
        SmartAccountWalletProvenanceReason.indexerTargetMissing,
        'The indexer answer, current through ledger '
        '${answer.indexedThroughLedger}, does not hold it.',
      );
    }
    if (entries.length > 1) {
      refuse(
        SmartAccountWalletProvenanceReason.indexerTargetDuplicate,
        'The indexer answer holds it more than once.',
      );
    }
    final claim = _parseCandidate(entries.single);
    if (claim == null || claim.ledger > answer.indexedThroughLedger) {
      refuse(
        SmartAccountWalletProvenanceReason.indexerTargetIncomplete,
        'The indexer does not hold its complete creation'
        '${entries.single.incompleteReasons == null ? '' : ' (${entries.single.incompleteReasons!.join(', ')})'}.',
      );
    }
    return claim;
  }

  /// Returns the creation claim of [candidate] when every schema-2 fact is
  /// present and valid, as smart-account-kit requires of a candidate.
  _IndexerClaim? _parseCandidate(OZIndexedContractSummary candidate) {
    String? hash(String? value) {
      final normalized = value?.toLowerCase();
      final hex = normalized != null && normalized.startsWith('0x')
          ? normalized.substring(2)
          : normalized;
      return hex != null && _hashHex.hasMatch(hex) ? hex : null;
    }

    final birthWasmHash = hash(candidate.birthWasmHash);
    final creationHash = hash(candidate.creationTransactionHash);
    final creationLedger = candidate.creationLedger;
    if (!StrKey.isValidContractId(candidate.contractId) ||
        birthWasmHash == null ||
        creationHash == null ||
        creationLedger == null ||
        creationLedger < 1 ||
        hash(candidate.currentWasmHash) == null ||
        candidate.derivedAddress == null ||
        candidate.collision == null ||
        candidate.incomplete != false) {
      return null;
    }
    return (
      hash: creationHash,
      ledger: creationLedger,
      birthWasmHash: birthWasmHash,
    );
  }

  /// Requires rule [ruleId] of wallet [contractId] to be unexpired and to
  /// hold exactly one signer of the configured verifier with the key data of
  /// [publicKey] and [credentialId].
  ///
  /// Throws [SmartAccountWalletOwnershipUnverified] when the rule does not
  /// exist, cannot be decoded, has expired or lacks that signer. Other
  /// simulation failures throw [SmartAccountTransactionSimulationFailed]; a
  /// failed request throws unchanged.
  Future<void> requireLiveRule({
    required String contractId,
    required int ruleId,
    required Uint8List publicKey,
    required Uint8List credentialId,
  }) async {
    Never refuse(String details, [Object? cause]) =>
        throw SmartAccountWalletException.ownershipUnverified(
          contractId: contractId,
          credentialId: ozBase64UrlEncode(credentialId),
          details: 'Context rule $ruleId of wallet $contractId $details',
          cause: cause,
        );
    final simulation = await _simulate(contractId, 'get_context_rule', [
      XdrSCVal.forU32(ruleId),
    ]);
    if (simulation.reportedContractError()?.code ==
        OZContractErrorCodes.contextRuleNotFound) {
      refuse('does not exist.');
    }
    final value = _requireResult(simulation);
    final OZParsedContextRule rule;
    try {
      rule = _kit.contextRuleManager.parseContextRule(value);
    } on SmartAccountValidationException catch (e) {
      refuse('cannot be decoded: ${e.message}', e);
    }
    final latestLedger = simulation.latestLedger!;
    final validUntil = rule.validUntil;
    if (validUntil != null && validUntil < latestLedger) {
      refuse('expired at ledger $validUntil.');
    }
    final keyData = ozWebAuthnKeyData(publicKey, credentialId);
    final matches = rule.signers.where(
      (signer) =>
          signer is OZExternalSigner &&
          signer.verifierAddress == _config.webauthnVerifierAddress &&
          Util.constantTimeEquals(signer.keyData, keyData),
    );
    if (matches.length != 1) {
      refuse('does not hold the passkey exactly once.');
    }
  }

  /// Whether rule [ruleId] of wallet [contractId] is unexpired and holds
  /// exactly one signer of the configured verifier with the key data of
  /// [publicKey] and [credentialId]; a rule that does not exist or cannot be
  /// decoded holds none.
  ///
  /// Simulation failures other than a missing rule throw
  /// [SmartAccountTransactionSimulationFailed]; a failed request throws
  /// unchanged.
  Future<bool> holdsLiveRule({
    required String contractId,
    required int ruleId,
    required Uint8List publicKey,
    required Uint8List credentialId,
  }) async {
    try {
      await requireLiveRule(
        contractId: contractId,
        ruleId: ruleId,
        publicKey: publicKey,
        credentialId: credentialId,
      );
      return true;
    } on SmartAccountWalletOwnershipUnverified {
      return false;
    }
  }

  /// Whether transaction [hash] succeeded, read from RPC, then from Horizon;
  /// `null` when neither holds it.
  ///
  /// Throws [SmartAccountTransactionSubmissionFailed] when the RPC answers
  /// with an error; any other failed request throws unchanged.
  Future<bool?> transactionSucceeded(String hash) async =>
      (await _fetchTransaction(hash))?.successful;

  /// Runs the WebAuthn ceremony over a fresh challenge, restricted to
  /// [credentialId] when given; the assertion must then come from that
  /// credential. [transports] are the stored transport hints of that
  /// credential.
  Future<OZAssertion> requestAssertion(
    Uint8List? credentialId, {
    List<String>? transports,
    dio.CancelToken? cancelToken,
  }) async {
    final webauthnProvider = _config.webauthnProvider;
    if (webauthnProvider == null) {
      throw WebAuthnException.notSupported(
        details:
            'No WebAuthnProvider configured. Set webauthnProvider in config.',
      );
    }
    final challenge = OZSecureNonce.bytes(32);
    final result = await ozWebAuthnAuthenticate(
      webauthnProvider,
      challenge: challenge,
      allowCredentials: credentialId == null
          ? null
          : [WebAuthnAllowCredential(id: credentialId, transports: transports)],
      cancelToken: cancelToken,
    );
    if (credentialId != null &&
        !Util.constantTimeEquals(result.credentialId, credentialId)) {
      throw SmartAccountValidationException.invalidInput(
        'credentialId',
        'The WebAuthn provider returned an assertion of another credential '
            'than ${ozBase64UrlEncode(credentialId)}',
      );
    }
    ozCheckCancellation(cancelToken);
    return (challenge: challenge, result: result);
  }

  /// Verifies a WebAuthn assertion over [challenge] by simulating `verify`
  /// of the configured verifier with the key data of [publicKey] and
  /// [credentialId].
  ///
  /// Throws [SmartAccountWalletOwnershipUnverified] when the verifier
  /// refuses the assertion: it returns `false`, fails with a contract error
  /// or the host's signature check fails. A restore preamble and other
  /// simulation failures throw [SmartAccountTransactionSimulationFailed]; a
  /// failed request throws unchanged.
  Future<void> verifyAssertion({
    required String contractId,
    required Uint8List challenge,
    required Uint8List publicKey,
    required Uint8List credentialId,
    required OZWebAuthnSignature signature,
  }) async {
    Never refuse(String details) =>
        throw SmartAccountWalletException.ownershipUnverified(
          contractId: contractId,
          credentialId: ozBase64UrlEncode(credentialId),
          details:
              'The WebAuthn verifier did not verify the assertion of passkey '
              '${ozBase64UrlEncode(credentialId)}: $details',
        );
    final simulation =
        await _simulate(_config.webauthnVerifierAddress, 'verify', [
          XdrSCVal.forBytes(challenge),
          XdrSCVal.forBytes(ozWebAuthnKeyData(publicKey, credentialId)),
          XdrSCVal.forBytes(signature.toAuthPayloadBytes()),
        ]);
    final error = simulation.resultError;
    // Contract errors are the verifier's own refusals; Crypto errors are the
    // host's failed signature check. Other host errors say nothing about the
    // assertion.
    if (error != null &&
        RegExp(
          r'^\s*(?:HostError:\s*)?Error\(\s*(?:Contract|Crypto)\s*,',
        ).hasMatch(error)) {
      refuse(error);
    }
    final result = _requireResult(simulation);
    if (result.discriminant == XdrSCValType.SCV_BOOL && result.b == false) {
      refuse('it returned false.');
    }
    if (result.discriminant != XdrSCValType.SCV_BOOL) {
      throw SmartAccountTransactionException.simulationFailedFor(
        'The WebAuthn verifier returned no boolean: $result',
        simulation,
      );
    }
  }

  /// Returns the return value of [simulation], or throws
  /// [SmartAccountTransactionSimulationFailed] for a failed simulation, a
  /// restore preamble, or an answer without a value.
  XdrSCVal _requireResult(SimulateTransactionResponse simulation) {
    final error = simulation.resultError;
    final value = simulation.results?.singleOrNull?.resultValue;
    if (error != null ||
        simulation.restorePreamble != null ||
        value == null ||
        simulation.latestLedger == null) {
      throw SmartAccountTransactionException.simulationFailedFor(
        'Simulation error: '
        '${error ?? (simulation.restorePreamble != null ? 'restore preamble' : 'no result')}',
        simulation,
      );
    }
    return value;
  }

  /// Simulates calling [function] of [contractId] with [args]. Throws
  /// [SmartAccountTransactionSimulationFailed] when the RPC answers with an
  /// error; a failed request throws unchanged.
  Future<SimulateTransactionResponse> _simulate(
    String contractId,
    String function,
    List<XdrSCVal> args,
  ) async {
    final transaction = TransactionBuilder(ozSimulationSource())
        .setMaxOperationFee(AbstractTransaction.MIN_BASE_FEE)
        .addOperation(
          InvokeHostFunctionOperation(
            HostFunction.fromXdr(
              XdrHostFunction.forInvokingContractWithArgs(
                XdrInvokeContractArgs(
                  Address.forContractId(contractId).toXdr(),
                  function,
                  args,
                ),
              ),
            ),
            auth: const <SorobanAuthorizationEntry>[],
          ),
        )
        .addMemo(Memo.none())
        .addPreconditions(buildTimeoutPreconditions(_config.timeoutInSeconds))
        .build();
    final simulation = await _kit.sorobanServer.simulateTransaction(
      SimulateTransactionRequest(
        transaction,
        useUpgradedAuth: _config.useUpgradedAuth,
      ),
    );
    final rpcError = simulation.error;
    if (rpcError != null) {
      throw SmartAccountTransactionException.simulationFailed(
        'Simulation request for $function failed: RPC error '
        '${rpcError.code}: ${rpcError.message}',
      );
    }
    return simulation;
  }

  SmartAccountWalletProvenanceUnverified _provenance(
    String contractId,
    SmartAccountWalletProvenanceReason reason,
    String details, {
    Object? cause,
  }) => SmartAccountWalletException.provenanceUnverified(
    contractId: contractId,
    reason: reason,
    details: details,
    cause: cause,
  );

  SmartAccountWalletProvenanceUnverified _historyUnavailable(
    String contractId,
    String hash,
  ) => _provenance(
    contractId,
    SmartAccountWalletProvenanceReason.creationHistoryUnavailable,
    'Its creation transaction $hash is available neither from the RPC nor '
    'from the configured Horizon server. Configure a full-history Horizon '
    'server as horizonUrl.',
  );
}

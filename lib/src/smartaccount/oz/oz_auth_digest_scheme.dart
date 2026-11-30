// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:typed_data';

import 'package:meta/meta.dart';

import '../../soroban/soroban_auth.dart';
import '../../soroban/soroban_server.dart';
import '../../util.dart';
import '../../xdr/xdr.dart';
import '../core/smart_account_errors.dart';
import 'oz_address_strkey.dart';
import 'oz_internal_pipeline_interfaces.dart';
import 'oz_smart_account_auth.dart';
import 'oz_smart_account_config.dart';
import 'oz_validation.dart';

// The auth digest internals of the signing pipelines: the stellar-accounts
// 0.8.0 preimage and the read of the wallet's code before any signer is
// asked. Not re-exported by the public barrel.

const int _signaturePayloadSize = 32;

/// Encodes the `AuthDigestPreimage` contract struct of stellar-accounts
/// 0.8.0: an `ScVal::Map` with the Symbol keys in name order, `account`,
/// `context_rule_ids` and `signature_payload`.
///
/// [account] is the smart account performing the authorization check,
/// [signaturePayload] the 32-byte payload the host passes to `__check_auth`
/// and [contextRuleIds] the context rule IDs, one per auth context, encoded
/// as `U32`; the caller passes u32 values.
///
/// Throws [ArgumentError] when [signaturePayload] is not 32 bytes.
@internal
XdrSCVal ozBuildAuthDigestPreimage(
  XdrSCAddress account,
  Uint8List signaturePayload,
  List<int> contextRuleIds,
) {
  if (signaturePayload.length != _signaturePayloadSize) {
    throw ArgumentError(
      'Signature payload must be $_signaturePayloadSize bytes, '
      'got ${signaturePayload.length}',
    );
  }
  return XdrSCVal.forMap(<XdrSCMapEntry>[
    XdrSCMapEntry(XdrSCVal.forSymbol('account'), XdrSCVal.forAddress(account)),
    XdrSCMapEntry(
      XdrSCVal.forSymbol('context_rule_ids'),
      XdrSCVal.forVec(
        contextRuleIds.map(XdrSCVal.forU32).toList(growable: false),
      ),
    ),
    XdrSCMapEntry(
      XdrSCVal.forSymbol('signature_payload'),
      XdrSCVal.forBytes(signaturePayload),
    ),
  ]);
}

/// The state one signing operation signs against, read before any signer is
/// asked.
@internal
class OZSigningOperationState {
  /// Constructs the state of one signing operation.
  const OZSigningOperationState({
    required this.authDigestScheme,
    required this.expirationLedger,
    required this.latestLedger,
  });

  /// The digest scheme of the wallet's code, or `null` when no auth entry
  /// belongs to the wallet and no instance read was made.
  final OZAuthDigestScheme? authDigestScheme;

  /// The ledger at which the signatures expire.
  final int expirationLedger;

  /// The latest ledger the signing read reported; expired context rules
  /// are judged against it.
  final int latestLedger;
}

/// Validates [authEntries] before any signer is asked: checks that every
/// ADDRESS and ADDRESS_V2 credential address is an account or contract
/// address ([requireAccountOrContractAddress]), then runs the wallet mutation
/// guard ([requireWalletMutationIntent]) and added-signer validation
/// ([requireValidAddedSigners]) over every entry of [contractId] in list
/// order.
///
/// Returns the entries that belong to [contractId]. Makes no RPC request.
@internal
Future<List<XdrSorobanAuthorizationEntry>> ozValidateSigningAuthEntries(
  OZSmartAccountConfig config,
  String contractId,
  List<XdrSorobanAuthorizationEntry> authEntries,
  XdrHostFunction? adminHostFunction,
) async {
  for (final entry in authEntries) {
    final inner = _addressCredentials(entry);
    if (inner != null) {
      requireAccountOrContractAddress(
        inner.address,
        'Auth entry credential address',
      );
    }
  }
  final walletEntries = authEntries
      .where((entry) => _belongsTo(entry, contractId))
      .toList(growable: false);
  for (final entry in walletEntries) {
    requireWalletMutationIntent(
      entry,
      contractId,
      adminHostFunction,
      config.acceptedWasmHashes,
    );
    await requireValidAddedSigners(entry, contractId);
  }
  return walletEntries;
}

/// Prepares one signing operation over the simulated [authEntries] for the
/// smart account [contractId]. Both signing pipelines call it once, before
/// they ask any signer.
///
/// Checks that every ADDRESS and ADDRESS_V2 credential address is an account
/// or contract address ([requireAccountOrContractAddress]). Then, for each
/// auth entry of the smart account, enforces the wallet mutation guard
/// against [adminHostFunction] ([requireWalletMutationIntent]) and validates
/// the signers its root call adds to the wallet
/// ([requireValidAddedSigners]). With at least one such entry, reads the
/// wallet's instance once and takes the signature expiration from the latest
/// ledger of that response; otherwise reads the latest ledger alone and makes
/// no instance read.
///
/// Throws [SmartAccountValidationException] when a credential or invocation
/// target address has an unsupported type, a wallet mutation or upgrade
/// target is refused, or an added signer is refused,
/// [SmartAccountTransactionSigningFailed] when an added signer is malformed,
/// the RPC returns no instance entry, or the entry cannot be read as a
/// contract instance, [SmartAccountWalletCodeNotAccepted] when the smart
/// account runs code that is not accepted, and
/// [SmartAccountTransactionSubmissionFailed] when the RPC reports an error
/// or no latest ledger.
@internal
Future<OZSigningOperationState> ozPrepareSigningOperation(
  OZSmartAccountKitInterface kit,
  String contractId,
  List<XdrSorobanAuthorizationEntry> authEntries,
  XdrHostFunction? adminHostFunction,
) async {
  final walletEntries = await ozValidateSigningAuthEntries(
    kit.config,
    contractId,
    authEntries,
    adminHostFunction,
  );

  final expirationLedgers = kit.config.signatureExpirationLedgers;
  if (walletEntries.isEmpty) {
    final latestLedger = await kit.sorobanServer.getLatestLedger();
    final sequence = latestLedger.sequence;
    if (sequence == null) {
      throw SmartAccountTransactionException.submissionFailed(
        'Failed to fetch latest ledger sequence',
      );
    }
    return OZSigningOperationState(
      authDigestScheme: null,
      expirationLedger: sequence + expirationLedgers,
      latestLedger: sequence,
    );
  }

  final read = await _readAuthDigestScheme(kit, contractId);
  return OZSigningOperationState(
    authDigestScheme: read.scheme,
    expirationLedger: read.latestLedger + expirationLedgers,
    latestLedger: read.latestLedger,
  );
}

/// Returns the inner address credentials for ADDRESS and ADDRESS_V2 arms, or
/// `null` for source-account and ADDRESS_WITH_DELEGATES entries.
XdrSorobanAddressCredentials? _addressCredentials(
  XdrSorobanAuthorizationEntry entry,
) {
  final credentials = entry.credentials;
  switch (credentials.discriminant) {
    case XdrSorobanCredentialsType.SOROBAN_CREDENTIALS_ADDRESS:
      return credentials.address;
    case XdrSorobanCredentialsType.SOROBAN_CREDENTIALS_ADDRESS_V2:
      return credentials.addressV2;
    default:
      return null;
  }
}

/// Whether the signing pipelines sign [entry] for the smart account
/// [contractId]: ADDRESS or ADDRESS_V2 credentials of its address. The
/// pipelines refuse ADDRESS_WITH_DELEGATES entries without signing them.
bool _belongsTo(XdrSorobanAuthorizationEntry entry, String contractId) {
  final inner = _addressCredentials(entry);
  return inner != null && OZAddressStrKey.fromXdr(inner.address) == contractId;
}

/// Returns the digest scheme of the code the smart account runs. Throws
/// [SmartAccountWalletCodeNotAccepted] when the executable is not a WASM hash
/// or its hash is not accepted. Makes no request.
@internal
OZAuthDigestScheme ozCheckAcceptedWalletCode(
  OZSmartAccountConfig config,
  String contractId,
  XdrContractExecutable? executable,
) {
  final wasmHash = executable?.wasmHash;
  if (wasmHash == null) {
    throw SmartAccountWalletException.codeNotAccepted(
      contractId: contractId,
      actualWasmHash: null,
      acceptedWasmHashes: config.acceptedWasmHashes,
    );
  }
  final hashHex = Util.bytesToHex(wasmHash.hash);
  final scheme = config.acceptedCodeSchemes[hashHex];
  if (scheme == null) {
    throw SmartAccountWalletException.codeNotAccepted(
      contractId: contractId,
      actualWasmHash: hashHex,
      acceptedWasmHashes: config.acceptedWasmHashes,
    );
  }
  return scheme;
}

/// Reads the persistent contract instance entry of [contractId] in one
/// `getLedgerEntries` request and checks its code with
/// [ozCheckAcceptedWalletCode].
///
/// The RPC client returns errors inside the response, so an error response
/// throws here and is never read as a missing entry.
Future<({OZAuthDigestScheme scheme, int latestLedger})> _readAuthDigestScheme(
  OZSmartAccountKitInterface kit,
  String contractId,
) async {
  final ledgerKey = XdrLedgerKey(XdrLedgerEntryType.CONTRACT_DATA)
    ..contractData = XdrLedgerKeyContractData(
      Address.forContractId(contractId).toXdr(),
      XdrSCVal.forLedgerKeyContractInstance(),
      XdrContractDataDurability.PERSISTENT,
    );
  final response = await kit.sorobanServer.getLedgerEntries(<String>[
    ledgerKey.toBase64EncodedXdrString(),
  ]);

  final error = response.error;
  if (error != null) {
    throw SmartAccountTransactionException.submissionFailed(
      'Failed to read the instance of $contractId to select its auth digest '
      'scheme: RPC error ${error.code}: ${error.message}',
    );
  }
  final latestLedger = response.latestLedger;
  if (latestLedger == null) {
    throw SmartAccountTransactionException.submissionFailed(
      'The instance read of $contractId reported no latest ledger',
    );
  }

  final entries = response.entries ?? const <LedgerEntry>[];
  if (entries.isEmpty) {
    throw SmartAccountTransactionException.signingFailed(
      'Smart account $contractId has no contract instance entry, so its code '
      'cannot be checked before signing',
    );
  }

  final XdrLedgerEntryData data;
  try {
    data = entries.first.ledgerEntryDataXdr;
  } catch (e) {
    throw SmartAccountTransactionException.signingFailed(
      'Failed to decode the instance entry of $contractId to read its code: '
      '$e',
      cause: e,
    );
  }
  final instance = data.contractData?.val.instance;
  if (instance == null) {
    throw SmartAccountTransactionException.signingFailed(
      'The instance entry of $contractId is not a contract instance '
      '(${data.discriminant.enumName()})',
    );
  }

  final scheme = ozCheckAcceptedWalletCode(
    kit.config,
    contractId,
    instance.executable,
  );
  return (scheme: scheme, latestLedger: latestLedger);
}

/// Returns a copy of [hostFunction] made by an XDR round trip, so that later
/// changes to the original reach neither the guard nor the submission.
@internal
XdrHostFunction ozCloneHostFunction(XdrHostFunction hostFunction) {
  final stream = XdrDataOutputStream();
  XdrHostFunction.encode(stream, hostFunction);
  return XdrHostFunction.decode(
    XdrDataInputStream(Uint8List.fromList(stream.bytes)),
  );
}

/// Returns a copy of [entry] made by an XDR round trip, which can be changed
/// without touching the original.
@internal
XdrSorobanAuthorizationEntry ozCloneAuthEntry(
  XdrSorobanAuthorizationEntry entry,
) {
  final stream = XdrDataOutputStream();
  XdrSorobanAuthorizationEntry.encode(stream, entry);
  return XdrSorobanAuthorizationEntry.decode(
    XdrDataInputStream(Uint8List.fromList(stream.bytes)),
  );
}

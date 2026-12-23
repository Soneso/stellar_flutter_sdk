// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart' as dio;
import 'package:flutter_test/flutter_test.dart' show Matcher, isA, same;
import 'package:stellar_flutter_sdk/src/account.dart';
import 'package:stellar_flutter_sdk/src/key_pair.dart';
import 'package:stellar_flutter_sdk/src/smartaccount/core/allow_credential.dart';
import 'package:stellar_flutter_sdk/src/smartaccount/core/smart_account_errors.dart';
import 'package:stellar_flutter_sdk/src/smartaccount/core/smart_account_utils.dart';
import 'package:stellar_flutter_sdk/src/smartaccount/core/web_authn_provider.dart';
import 'package:stellar_flutter_sdk/src/smartaccount/oz/oz_internal_pipeline_interfaces.dart';
import 'package:stellar_flutter_sdk/src/smartaccount/oz/oz_smart_account_events.dart';
import 'package:stellar_flutter_sdk/src/smartaccount/oz/oz_smart_account_types.dart';
import 'package:stellar_flutter_sdk/src/smartaccount/oz/oz_storage_adapter.dart';
import 'package:stellar_flutter_sdk/src/smartaccount/oz/oz_transaction_operations.dart';
import 'package:stellar_flutter_sdk/src/smartaccount/oz/oz_wallet_operations.dart';
import 'package:stellar_flutter_sdk/src/soroban/soroban_server.dart';
import 'package:stellar_flutter_sdk/src/transaction.dart';
import 'package:stellar_flutter_sdk/src/util.dart';
import 'package:stellar_flutter_sdk/src/xdr/xdr.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart'
    show
        OZSmartAccountEventWalletDisconnected,
        OZStoredCredential,
        OZInMemoryStorageAdapter,
        OZStorageAdapter,
        OZSmartAccountConfig,
        OZDeployerSigner,
        OZExternalSignerManager,
        OZIndexerClient,
        OZRelayerClient,
        OZSmartAccountSigner,
        OZExternalWalletAdapter,
        OZParsedContextRule,
        Network,
        HostFunction,
        SorobanAuthorizationEntry,
        InvokeHostFunctionOperation,
        SACClient,
        SmartAccountCredentialException,
        StellarSDK,
        MuxedAccount,
        Memo,
        OZContextRuleManager,
        OZCredentialDeploymentStatus;

import '../core/mock_webauthn_provider.dart' show p256GeneratorPublicKey;

export '../core/mock_webauthn_provider.dart' show p256GeneratorPublicKey;

/// Test fixture: a fake transaction-operations kit that supplies just enough
/// surface to drive pipeline-level test cases without opening real network
/// connections. The default [_sorobanServer] is a [_NullSorobanServer] that
/// raises [UnsupportedError] on every call; tests that exercise the
/// pipeline supply a [MockSorobanServer] or alternative double.
class FakePipelineKit implements OZSmartAccountWalletKitInterface {
  FakePipelineKit({
    OZSmartAccountConfig? config,
    SorobanServer? sorobanServer,
    OZIndexerClient? indexerClient,
    OZRelayerClient? relayerClient,
    KeyPair? deployer,
    OZWalletCredentialManagerInterface? credentialManager,
    OZContextRuleManagerInterface? contextRuleManager,
    OZStorageAdapter? storage,
    OZTransactionOperations? transactionOperations,
    Object? multiSignerManager,
    OZExternalSignerManager? externalSigners,
    StellarSDK? horizon,
  }) : horizon = horizon,
       _config =
           config ??
           OZSmartAccountConfig(
             rpcUrl: 'https://soroban-testnet.stellar.org',
             networkPassphrase: Network.TESTNET.networkPassphrase,
             accountWasmHash:
                 '1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a',
             webauthnVerifierAddress:
                 'CDCYWK73YTYFJZZSJ5V7EDFNHYBG4QN3VUNG2IGD27KJDDPNCZKBCBXK',
           ),
       _sorobanServer = sorobanServer ?? _NullSorobanServer(),
       _indexerClient = indexerClient,
       _relayerClient = relayerClient,
       _deployer = deployer ?? KeyPair.random(),
       _credentialManager = credentialManager ?? StubCredentialManager(),
       _contextRuleManager = contextRuleManager ?? StubContextRuleManager(),
       _storage = storage ?? OZInMemoryStorageAdapter(),
       _events = OZSmartAccountEventEmitter(),
       _injectedMultiSignerManager = multiSignerManager,
       _externalSigners =
           externalSigners ??
           OZExternalSignerManager(
             networkPassphrase: Network.TESTNET.networkPassphrase,
           ) {
    _transactionOperations =
        transactionOperations ?? OZTransactionOperations(this);
  }

  OZSmartAccountConfig _config;
  final SorobanServer _sorobanServer;
  final OZIndexerClient? _indexerClient;
  final OZRelayerClient? _relayerClient;
  @override
  final StellarSDK? horizon;
  final KeyPair _deployer;
  final OZWalletCredentialManagerInterface _credentialManager;
  final OZContextRuleManagerInterface _contextRuleManager;
  OZStorageAdapter _storage;
  final OZSmartAccountEventEmitter _events;
  late OZTransactionOperations _transactionOperations;
  Object? _injectedMultiSignerManager;
  OZExternalSignerManager _externalSigners;

  /// Test-only setter for the injected multi-signer manager. Lets tests
  /// rebind the kit's `multiSignerManager` accessor after construction
  /// (useful when the manager itself depends on the constructed kit).
  void setMultiSignerManager(Object manager) {
    _injectedMultiSignerManager = manager;
  }

  /// Test-only setter for the external-signer manager.
  void setExternalSigners(OZExternalSignerManager manager) {
    _externalSigners = manager;
  }

  /// Test-only helper that replaces the kit's external-signer manager with a
  /// new instance wrapping [adapter]. Preserves the config's network
  /// passphrase; any previously registered in-memory keypairs are lost.
  void setExternalWallet(OZExternalWalletAdapter? adapter) {
    _externalSigners = OZExternalSignerManager(
      networkPassphrase: _config.networkPassphrase,
      walletAdapter: adapter,
    );
  }

  /// Test-only setter for the transaction operations exposed via the
  /// `OZSmartAccountWalletKitInterface` accessor. The state-changing
  /// manager tests inject [MockOZTransactionOperations] after
  /// construction so the per-test mock is bound to the real kit
  /// reference.
  void setTransactionOperations(OZTransactionOperations operations) {
    _transactionOperations = operations;
  }

  String? _connectedCredentialId;
  String? _connectedContractId;
  int _connectionGeneration = 0;
  final List<String> droppedRefusedWallets = <String>[];
  final List<String> removedSessionForCalls = <String>[];

  /// Writes the connected state and raises the connection generation, as
  /// every state write of the real kit does.
  void _writeState(String? credentialId, String? contractId) {
    _connectedCredentialId = credentialId;
    _connectedContractId = contractId;
    _connectionGeneration++;
  }

  /// Sets the connected state directly without going through the wallet
  /// lifecycle, useful for validation tests.
  void setConnected({
    required String credentialId,
    required String contractId,
  }) => _writeState(credentialId, contractId);

  /// Allows tests to inject a freshly-rebuilt config (e.g. when toggling
  /// the WebAuthn provider on or off mid-test).
  void replaceConfig(OZSmartAccountConfig config) {
    _config = config;
  }

  /// Allows tests to inject a different storage adapter.
  void replaceStorage(OZStorageAdapter storage) {
    _storage = storage;
  }

  /// Test-only `disconnect()`. Clears the connected state, emits the
  /// `WalletDisconnected` event whenever a contract was bound at call time
  /// (independent of credential), and clears the session entry from storage.
  Future<void> disconnect() async {
    final priorContractId = _connectedContractId;
    _writeState(null, null);
    try {
      await _storage.clearSession();
    } catch (_) {
      // Non-critical — clearing is best-effort.
    }
    if (priorContractId != null) {
      _events.emit(
        OZSmartAccountEventWalletDisconnected(contractId: priorContractId),
      );
    }
  }

  @override
  OZSmartAccountConfig get config => _config;

  @override
  SorobanServer get sorobanServer => _sorobanServer;

  @override
  OZSmartAccountEventEmitter get events => _events;

  @override
  OZIndexerClient? get indexerClient => _indexerClient;

  @override
  OZRelayerClient? get relayerClient => _relayerClient;

  @override
  OZWalletCredentialManagerInterface get credentialManager =>
      _credentialManager;

  @override
  OZContextRuleManagerInterface get contextRuleManager => _contextRuleManager;

  @override
  Future<KeyPair> getDeployer() async => _deployer;

  @override
  OZStorageAdapter getStorage() => _storage;

  void Function()? onRequireConnected;

  @override
  Future<OZConnectedState> requireConnected() async {
    onRequireConnected?.call();
    final cid = _connectedCredentialId;
    final ctr = _connectedContractId;
    if (ctr == null) {
      throw SmartAccountWalletException.notConnected();
    }
    return OZConnectedState(credentialId: cid, contractId: ctr);
  }

  @override
  Future<void> setConnectedState({
    required String credentialId,
    required String contractId,
  }) async => _writeState(credentialId, contractId);

  @override
  Future<void> setHeadlessConnectedState({required String contractId}) async =>
      _writeState(null, contractId);

  @override
  Future<void> dropRefusedWallet(String contractId) async {
    droppedRefusedWallets.add(contractId);
    final cleared = _connectedContractId == contractId;
    if (cleared) _writeState(null, null);
    try {
      await removeSessionIfFor(contractId);
    } catch (_) {}
    if (cleared) {
      _events.emit(
        OZSmartAccountEventWalletDisconnected(contractId: contractId),
      );
    }
  }

  @override
  Future<void> removeSessionIfFor(String contractId) async {
    removedSessionForCalls.add(contractId);
    final session = await _storage.getSession();
    if (session?.contractId == contractId) {
      await _storage.clearSession();
    }
  }

  @override
  Future<void> endConnection() async {
    final endedContractId = _connectedContractId;
    _writeState(null, null);
    if (endedContractId != null) {
      _events.emit(
        OZSmartAccountEventWalletDisconnected(contractId: endedContractId),
      );
    }
  }

  @override
  int get connectionGeneration => _connectionGeneration;

  @override
  Future<bool> endConnectionIf({
    required int generation,
    required String credentialId,
    required String contractId,
  }) async {
    if (_connectionGeneration != generation ||
        _connectedCredentialId != credentialId ||
        _connectedContractId != contractId) {
      return false;
    }
    _writeState(null, null);
    return true;
  }

  @override
  OZTransactionOperations get transactionOperations => _transactionOperations;

  @override
  String? get contractId => _connectedContractId;

  /// Mirrors the real kit's connection-state surface so headless-connect
  /// tests can assert it directly. `true` when a contract address is bound,
  /// covering both a passkey and a headless connection.
  bool get isConnected => _connectedContractId != null;

  /// Mirrors the real kit's [OZSmartAccountKit.credentialId]: the bound
  /// passkey credential ID, or `null` when disconnected or connected
  /// headlessly.
  String? get credentialId => _connectedCredentialId;

  /// Mirrors the real kit's [OZSmartAccountKit.isHeadless]: `true` exactly
  /// when a contract address is bound while no passkey credential is present.
  bool get isHeadless =>
      _connectedContractId != null && _connectedCredentialId == null;

  @override
  OZExternalSignerManager get externalSigners => _externalSigners;

  @override
  Object get multiSignerManager {
    final injected = _injectedMultiSignerManager;
    if (injected != null) return injected;
    throw UnsupportedError(
      'FakePipelineKit does not provide a multi-signer manager by '
      'default; tests that exercise multi-signer routing should '
      'inject one via the constructor or `setMultiSignerManager`.',
    );
  }
}

/// Stub credential manager exposed for tests that need to inject stored
/// credentials directly or assert on stored state after operations.
class StubCredentialManager implements OZWalletCredentialManagerInterface {
  final Map<String, OZStoredCredential> _store = {};

  Object? createPendingError;
  Object? getCredentialError;
  void Function()? onGetCredential;
  Object? saveRecordError;

  /// Thrown by `saveRecord` for a write that [recordedOutcomes] records.
  Object? markError;
  Object? deleteCredentialError;
  void Function()? onDeleteCredential;

  /// Records every record written through `saveNewRecord` and `saveRecord`,
  /// in order.
  final List<OZStoredCredential> savedRecords = <OZStoredCredential>[];

  /// The `saveRecord` writes that marked a stored record failed or pending
  /// with a changed status or error, in order.
  final List<OZStoredCredential> recordedOutcomes = <OZStoredCredential>[];

  /// Records every `deleteCredential` call.
  final List<String> deletedCredentialIds = <String>[];

  @override
  Future<OZStoredCredential?> getCredential(String credentialId) async {
    onGetCredential?.call();
    if (getCredentialError != null) throw getCredentialError!;
    return _store[credentialId];
  }

  @override
  Future<void> updateLastUsed(String credentialId) async {
    final existing = _store[credentialId];
    if (existing != null) {
      _store[credentialId] = existing.copyWith(
        lastUsedAt: DateTime.now().millisecondsSinceEpoch,
      );
    }
  }

  @override
  Future<OZStoredCredential> createPendingCredential({
    required String credentialId,
    required Uint8List publicKey,
    required String contractId,
    String? nickname,
    List<String>? transports,
    String? deviceType,
    bool? backedUp,
  }) async {
    if (createPendingError != null) throw createPendingError!;
    final c = OZStoredCredential(
      credentialId: credentialId,
      publicKey: publicKey,
      contractId: contractId,
      nickname: nickname,
      transports: transports,
      deviceType: deviceType,
      backedUp: backedUp,
    );
    _store[credentialId] = c;
    return c;
  }

  @override
  Future<void> saveNewRecord(OZStoredCredential record) async {
    if (createPendingError != null) throw createPendingError!;
    if (_store.containsKey(record.credentialId)) {
      throw SmartAccountCredentialException.alreadyExists(record.credentialId);
    }
    savedRecords.add(record);
    _store[record.credentialId] = record;
  }

  @override
  Future<void> saveRecord(OZStoredCredential record) async {
    if (saveRecordError != null) throw saveRecordError!;
    savedRecords.add(record);
    final previous = _store[record.credentialId];
    if (previous != null &&
        record.deploymentStatus != OZCredentialDeploymentStatus.deployed &&
        (previous.deploymentStatus != record.deploymentStatus ||
            previous.deploymentError != record.deploymentError)) {
      recordedOutcomes.add(record);
      if (markError != null) throw markError!;
    }
    _store[record.credentialId] = record;
  }

  @override
  Future<void> deleteCredential({required String credentialId}) async {
    deletedCredentialIds.add(credentialId);
    onDeleteCredential?.call();
    if (deleteCredentialError != null) throw deleteCredentialError!;
    _store.remove(credentialId);
  }

  /// Test-only: directly inject a stored credential.
  void inject(OZStoredCredential credential) {
    _store[credential.credentialId] = credential;
  }

  /// Test-only: returns the credential currently stored under
  /// [credentialId], or `null`.
  OZStoredCredential? peek(String credentialId) => _store[credentialId];

  /// Test-only: every credential ID currently held in the store.
  Iterable<String> get storedCredentialIds => _store.keys;
}

/// Stub context-rule manager exposed for tests that need to inject
/// context-rule state without standing up the full rule manager.
class StubContextRuleManager implements OZContextRuleManagerInterface {
  List<OZParsedContextRule> rules = const <OZParsedContextRule>[];
  List<XdrSCVal> allRules = const <XdrSCVal>[];
  List<int> resolved = const <int>[];

  /// Per-rule-id lookup table consumed by [getContextRule]. When unset,
  /// [getContextRule] throws to mirror the contract's "rule not found"
  /// behaviour.
  Map<int, XdrSCVal> contextRulesById = const <int, XdrSCVal>{};

  /// Pre-set table consumed by [parseContextRule]. When unset, the
  /// stub throws to surface accidental parser invocations during
  /// pipeline tests.
  Map<XdrSCVal, OZParsedContextRule> parsedContextRules =
      const <XdrSCVal, OZParsedContextRule>{};

  @override
  Future<List<OZParsedContextRule>> listContextRules() async => rules;

  @override
  Future<List<int>> resolveContextRuleIdsForEntry(
    XdrSorobanAuthorizationEntry entry,
    List<OZSmartAccountSigner> signers,
    List<OZParsedContextRule> contextRules, {
    int? latestLedger,
  }) async {
    return resolved;
  }

  @override
  Future<List<XdrSCVal>> getAllContextRules({int? maxScanId}) async => allRules;

  @override
  Future<int> getContextRulesCount() async => allRules.length;

  @override
  Future<XdrSCVal> getContextRule(int id) async {
    final scVal = contextRulesById[id];
    if (scVal == null) {
      throw StateError(
        'StubContextRuleManager.getContextRule called with id=$id but '
        'no entry was set in contextRulesById.',
      );
    }
    return scVal;
  }

  @override
  OZParsedContextRule parseContextRule(XdrSCVal scVal) {
    final rule = parsedContextRules[scVal];
    if (rule == null) {
      throw StateError(
        'StubContextRuleManager.parseContextRule called for an '
        'unregistered ScVal; populate parsedContextRules in the test '
        'fixture.',
      );
    }
    return rule;
  }
}

/// Test-only credential manager exposure for tests that need stub-level
/// behaviour mutation (no public API on the kit interface).
OZWalletCredentialManagerInterface stubCredentialManager() =>
    StubCredentialManager();

/// Test-only context-rule manager exposure.
OZContextRuleManagerInterface stubContextRuleManager() =>
    StubContextRuleManager();

// ---------------------------------------------------------------------------
// Mock SorobanServer infrastructure for the pipeline tests.
// ---------------------------------------------------------------------------

/// A [SorobanServer] subclass that throws [UnsupportedError] on every
/// method. Used as the FakePipelineKit default so validation-only tests
/// never make accidental network calls.
class _NullSorobanServer extends SorobanServer {
  _NullSorobanServer() : super('https://unused.test/');

  Never _unsupported() => throw UnsupportedError(
    'Test fixture has no SorobanServer configured; supply a '
    'MockSorobanServer or alternative double to exercise this path.',
  );

  @override
  Future<GetHealthResponse> getHealth() => _unsupported();

  @override
  Future<GetVersionInfoResponse> getVersionInfo() => _unsupported();

  @override
  Future<GetFeeStatsResponse> getFeeStats() => _unsupported();

  @override
  Future<GetLatestLedgerResponse> getLatestLedger() => _unsupported();

  @override
  Future<GetLedgerEntriesResponse> getLedgerEntries(List<String> base64keys) =>
      _unsupported();

  @override
  Future<Account?> getAccount(String accountId) => _unsupported();

  @override
  Future<LedgerEntry?> getContractData(
    String contractId,
    XdrSCVal key,
    XdrContractDataDurability durability,
  ) => _unsupported();

  @override
  Future<SimulateTransactionResponse> simulateTransaction(
    SimulateTransactionRequest request,
  ) => _unsupported();

  @override
  Future<SendTransactionResponse> sendTransaction(Transaction transaction) =>
      _unsupported();

  @override
  Future<GetTransactionResponse> getTransaction(String transactionHash) =>
      _unsupported();

  @override
  Future<GetTransactionResponse> pollTransaction(
    String transactionHash, {
    int maxAttempts = 30,
    Duration Function(int)? sleepStrategy,
  }) => _unsupported();
}

/// A scriptable [SorobanServer] subclass used by pipeline tests.
///
/// Tests populate the [simulateResponses], [sendResponses], and
/// [getTransactionResponses] queues with the canned responses each call
/// should return. The mock records every invocation in the corresponding
/// `*Calls` list so tests can assert on call order, payloads, and counts.
class MockSorobanServer extends SorobanServer {
  MockSorobanServer() : super('https://unused.test/');

  /// Queue of simulation outcomes returned in order. When the queue is
  /// exhausted the mock falls back to [simulateDefault] (when set) or
  /// raises [StateError].
  final List<Object> simulateResponses = <Object>[];

  /// Optional fallback response when [simulateResponses] is empty.
  Object? simulateDefault;

  /// Captures every `simulateTransaction` invocation in order.
  final List<SimulateTransactionRequest> simulateCalls =
      <SimulateTransactionRequest>[];

  /// Queue of `sendTransaction` outcomes returned in order.
  final List<Object> sendResponses = <Object>[];

  /// Fallback `sendTransaction` outcome when [sendResponses] is empty.
  Object? sendDefault;

  /// Captures every `sendTransaction` invocation.
  final List<Transaction> sendCalls = <Transaction>[];

  /// Queue of `getTransaction` outcomes.
  final List<Object> getTransactionResponses = <Object>[];

  /// Fallback `getTransaction` outcome.
  Object? getTransactionDefault;

  /// Captures every `getTransaction` invocation.
  final List<String> getTransactionCalls = <String>[];

  /// Queue of `getLatestLedger` outcomes.
  final List<Object> latestLedgerResponses = <Object>[];

  /// Fallback `getLatestLedger` outcome.
  Object? latestLedgerDefault;

  /// Number of `getLatestLedger` invocations.
  int latestLedgerCallCount = 0;

  /// Queue of `getLedgerEntries` outcomes; a signing operation with a wallet
  /// entry reads the wallet's instance through it (see
  /// [walletInstanceLedgerEntries]).
  final List<Object> ledgerEntriesResponses = <Object>[];

  /// Fallback `getLedgerEntries` outcome.
  Object? ledgerEntriesDefault;

  /// Captures the base64 ledger keys of every `getLedgerEntries` invocation.
  final List<List<String>> ledgerEntriesCalls = <List<String>>[];

  /// Queue of `getAccount` outcomes.
  final List<Object> getAccountResponses = <Object>[];

  /// Fallback `getAccount` outcome.
  Object? getAccountDefault;

  /// Captures every `getAccount` invocation.
  final List<String> getAccountCalls = <String>[];

  /// Queue of `getContractData` outcomes. May contain a [LedgerEntry], a
  /// [Function] returning one, an exception to throw, or a plain `null`
  /// (`null` is used to signal "no entry on-chain" so the SDK throws
  /// [SmartAccountWalletException.notFound] in `_verifyContractExists`).
  final List<Object?> getContractDataResponses = <Object?>[];

  /// Fallback `getContractData` outcome.
  Object? getContractDataDefault;

  /// Captures every `getContractData` invocation as
  /// `(contractId, key, durability)`.
  final List<
    ({String contractId, XdrSCVal key, XdrContractDataDurability durability})
  >
  getContractDataCalls =
      <
        ({
          String contractId,
          XdrSCVal key,
          XdrContractDataDurability durability,
        })
      >[];

  /// Queue of `pollTransaction` outcomes.
  final List<Object> pollResponses = <Object>[];

  /// Fallback `pollTransaction` outcome.
  Object? pollDefault;

  /// Captures every `pollTransaction` invocation.
  final List<String> pollCalls = <String>[];

  T _next<T>(List<Object> queue, Object? fallback, String methodName) {
    if (queue.isNotEmpty) {
      final v = queue.removeAt(0);
      return _materialise<T>(v, methodName);
    }
    if (fallback != null) {
      return _materialise<T>(fallback, methodName);
    }
    throw StateError(
      'MockSorobanServer.$methodName called but no response queued',
    );
  }

  T _materialise<T>(Object v, String methodName) {
    if (v is Object? Function()) {
      return v() as T;
    }
    if (v is Exception || v is Error) {
      throw v;
    }
    return v as T;
  }

  @override
  Future<SimulateTransactionResponse> simulateTransaction(
    SimulateTransactionRequest request,
  ) async {
    simulateCalls.add(request);
    return _next<SimulateTransactionResponse>(
      simulateResponses,
      simulateDefault,
      'simulateTransaction',
    );
  }

  @override
  Future<SendTransactionResponse> sendTransaction(
    Transaction transaction,
  ) async {
    sendCalls.add(transaction);
    return _next<SendTransactionResponse>(
      sendResponses,
      sendDefault,
      'sendTransaction',
    );
  }

  @override
  Future<GetTransactionResponse> getTransaction(String transactionHash) async {
    getTransactionCalls.add(transactionHash);
    return _next<GetTransactionResponse>(
      getTransactionResponses,
      getTransactionDefault,
      'getTransaction',
    );
  }

  @override
  Future<GetLatestLedgerResponse> getLatestLedger() async {
    latestLedgerCallCount++;
    return _next<GetLatestLedgerResponse>(
      latestLedgerResponses,
      latestLedgerDefault,
      'getLatestLedger',
    );
  }

  @override
  Future<GetLedgerEntriesResponse> getLedgerEntries(
    List<String> base64EncodedKeys,
  ) async {
    ledgerEntriesCalls.add(List<String>.of(base64EncodedKeys));
    return _next<GetLedgerEntriesResponse>(
      ledgerEntriesResponses,
      ledgerEntriesDefault,
      'getLedgerEntries',
    );
  }

  @override
  Future<Account?> getAccount(String accountId) async {
    getAccountCalls.add(accountId);
    return _next<Account?>(
      getAccountResponses,
      getAccountDefault,
      'getAccount',
    );
  }

  @override
  Future<LedgerEntry?> getContractData(
    String contractId,
    XdrSCVal key,
    XdrContractDataDurability durability,
  ) async {
    getContractDataCalls.add((
      contractId: contractId,
      key: key,
      durability: durability,
    ));
    return _nextNullable<LedgerEntry?>(
      getContractDataResponses,
      getContractDataDefault,
      'getContractData',
    );
  }

  /// Variant of [_next] that allows a `null` queue entry (used by
  /// [getContractData] to express "no on-chain entry").
  T _nextNullable<T>(List<Object?> queue, Object? fallback, String methodName) {
    if (queue.isNotEmpty) {
      final v = queue.removeAt(0);
      if (v == null) return null as T;
      return _materialise<T>(v, methodName);
    }
    if (fallback != null) {
      return _materialise<T>(fallback, methodName);
    }
    throw StateError(
      'MockSorobanServer.$methodName called but no response queued',
    );
  }

  @override
  Future<GetTransactionResponse> pollTransaction(
    String transactionHash, {
    int maxAttempts = 30,
    Duration Function(int)? sleepStrategy,
  }) async {
    pollCalls.add(transactionHash);
    return _next<GetTransactionResponse>(
      pollResponses,
      pollDefault,
      'pollTransaction',
    );
  }
}

/// The contract call the single operation of [transaction] invokes.
XdrInvokeContractArgs invokedContractCall(Transaction transaction) =>
    (transaction.operations.single as InvokeHostFunctionOperation).function
        .toXdr()
        .invokeContract!;

/// Queues on [mock] the answers one `fundWallet` run consumes after
/// Friendbot: account lookups that return the requested account, so the
/// temporary account resolves; a balance read of [balanceStroops] (1005 XLM
/// by default); the transfer simulation with a source-account entry for the
/// simulated call and a resource fee of [resourceFee]; the latest ledger 4000;
/// the re-simulation with a resource fee of [resimulatedResourceFee]; the RPC
/// send as [hash]; and a successful poll at ledger 4100.
void queueFundWalletAnswers(
  MockSorobanServer mock, {
  required String hash,
  BigInt? balanceStroops,
  int resourceFee = 100,
  int resimulatedResourceFee = 120,
}) {
  mock.getAccountDefault = () =>
      Account(mock.getAccountCalls.last, BigInt.from(7));
  final balance = Util.bigIntToI128ScVal(
    balanceStroops ?? BigInt.from(1005) * BigInt.from(Util.stroopsPerXlm),
  );
  mock.simulateResponses.addAll(<Object>[
    SimulateTransactionResponse(<String, dynamic>{})
      ..results = <SimulateTransactionResult>[
        SimulateTransactionResult(
          balance.toBase64EncodedXdrString(),
          <String>[],
        ),
      ],
    () {
      final transferEntry = XdrSorobanAuthorizationEntry(
        XdrSorobanCredentials.forSourceAccount(),
        XdrSorobanAuthorizedInvocation(
          XdrSorobanAuthorizedFunction.forInvokeContractArgs(
            invokedContractCall(mock.simulateCalls.last.transaction),
          ),
          const <XdrSorobanAuthorizedInvocation>[],
        ),
      );
      return SimulateTransactionResponse(<String, dynamic>{})
        ..results = <SimulateTransactionResult>[
          SimulateTransactionResult('', <String>[
            transferEntry.toBase64EncodedXdrString(),
          ]),
        ]
        ..minResourceFee = resourceFee;
    },
    SimulateTransactionResponse(<String, dynamic>{})
      ..results = <SimulateTransactionResult>[]
      ..minResourceFee = resimulatedResourceFee,
  ]);
  mock.latestLedgerResponses.add(
    GetLatestLedgerResponse(<String, dynamic>{})..sequence = 4000,
  );
  mock.sendResponses.add(
    SendTransactionResponse(<String, dynamic>{})
      ..hash = hash
      ..status = SendTransactionResponse.STATUS_PENDING,
  );
  mock.pollResponses.add(
    GetTransactionResponse(<String, dynamic>{})
      ..status = GetTransactionResponse.STATUS_SUCCESS
      ..ledger = 4100,
  );
}

/// The WASM hash of the stellar-accounts 0.8.0 build, which signs the
/// preimage digest.
const String v080AccountWasmHash =
    'c514d35ea67eaea9bfc1fb3327854c0c06111bc1ddebd4fe217c504c1004b9e1';

/// The answer to the instance read for the wallet [contractId]: its
/// persistent instance entry with [entryXdr] as the base64 ledger entry
/// data, passed as given and not decoded here, reported at [latestLedger].
GetLedgerEntriesResponse rawWalletInstanceLedgerEntries(
  String contractId,
  String entryXdr, {
  int latestLedger = 1000,
}) {
  final contract = XdrSCAddress.forContractId(contractId);
  final instanceKey = XdrLedgerKey(XdrLedgerEntryType.CONTRACT_DATA)
    ..contractData = XdrLedgerKeyContractData(
      contract,
      XdrSCVal.forLedgerKeyContractInstance(),
      XdrContractDataDurability.PERSISTENT,
    );
  return GetLedgerEntriesResponse(<String, dynamic>{})
    ..entries = <LedgerEntry>[
      LedgerEntry(
        instanceKey.toBase64EncodedXdrString(),
        entryXdr,
        latestLedger,
        latestLedger + 1000,
        null,
      ),
    ]
    ..latestLedger = latestLedger;
}

/// The answer to an instance read that finds no contract, at [latestLedger].
GetLedgerEntriesResponse noLedgerEntries({int latestLedger = 1000}) =>
    GetLedgerEntriesResponse(<String, dynamic>{})
      ..entries = const <LedgerEntry>[]
      ..latestLedger = latestLedger;

/// The error the SDK's decoder throws for [entryXdr] as ledger entry data.
/// Throws [StateError] when [entryXdr] decodes.
Object ledgerEntryDataDecodeError(String entryXdr) {
  try {
    XdrLedgerEntryData.fromBase64EncodedXdrString(entryXdr);
  } catch (e) {
    return e;
  }
  throw StateError('$entryXdr decodes as ledger entry data');
}

/// Matches the error a connect throws when the instance entry [entryXdr] of
/// [contractId] does not decode: a [SmartAccountTransactionSubmissionFailed]
/// with the lookup message, whose cause is the decoder's own error.
Matcher instanceEntryDecodeFailed(String contractId, String entryXdr) {
  final decodeError = ledgerEntryDataDecodeError(entryXdr);
  return isA<SmartAccountTransactionSubmissionFailed>()
      .having(
        (e) => e.code,
        'code',
        SmartAccountErrorCode.transactionSubmissionFailed,
      )
      .having(
        (e) => e.message,
        'message',
        'Transaction submission failed: '
            'Contract lookup failed for $contractId: '
            'failed to decode the instance entry',
      )
      .having(
        (e) => e.cause,
        'cause',
        isA<Object>()
            .having((c) => c.runtimeType, 'type', decodeError.runtimeType)
            .having((c) => '$c', 'text', '$decodeError'),
      );
}

/// The answer to the instance read a signing operation makes for the wallet
/// [contractId]: its persistent instance entry running [executable] (by
/// default the stellar-contracts 1e513890 build, which signs the legacy
/// digest), reported at [latestLedger].
GetLedgerEntriesResponse walletInstanceLedgerEntries(
  String contractId, {
  XdrContractExecutable? executable,
  int latestLedger = 1000,
}) {
  final contract = XdrSCAddress.forContractId(contractId);
  final data = XdrLedgerEntryData(XdrLedgerEntryType.CONTRACT_DATA)
    ..contractData = XdrContractDataEntry(
      XdrExtensionPoint(0),
      contract,
      XdrSCVal.forLedgerKeyContractInstance(),
      XdrContractDataDurability.PERSISTENT,
      XdrSCVal.forContractInstance(
        XdrSCContractInstance(
          executable ??
              XdrContractExecutable.forWasm(
                Util.hexToBytes(
                  '1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a',
                ),
              ),
          null,
        ),
      ),
    );
  return rawWalletInstanceLedgerEntries(
    contractId,
    data.toBase64EncodedXdrString(),
    latestLedger: latestLedger,
  );
}

// ---------------------------------------------------------------------------
// Recording WebAuthn provider — minimal stub for signing tests.
// ---------------------------------------------------------------------------

/// Records every `register`/`authenticate` call and returns canned
/// responses populated by the test.
class RecordingWebAuthnProvider implements WebAuthnProvider {
  final List<({Uint8List challenge, Uint8List userId, String userName})>
  registerCalls =
      <({Uint8List challenge, Uint8List userId, String userName})>[];

  final List<
    ({Uint8List challenge, List<WebAuthnAllowCredential>? allowCredentials})
  >
  authenticateCalls =
      <
        ({Uint8List challenge, List<WebAuthnAllowCredential>? allowCredentials})
      >[];

  /// Queue of registration outcomes; can hold [WebAuthnRegistrationResult]
  /// or an exception to throw.
  final List<Object> registerResponses = <Object>[];

  /// Queue of authentication outcomes.
  final List<Object> authenticateResponses = <Object>[];

  T _next<T>(List<Object> queue, String methodName) {
    if (queue.isEmpty) {
      throw StateError(
        'RecordingWebAuthnProvider.$methodName called but no response queued',
      );
    }
    final v = queue.removeAt(0);
    if (v is Object Function()) return v() as T;
    if (v is Exception || v is Error) {
      throw v;
    }
    return v as T;
  }

  @override
  Future<WebAuthnRegistrationResult> register({
    required Uint8List challenge,
    required Uint8List userId,
    required String userName,
  }) async {
    registerCalls.add((
      challenge: challenge,
      userId: userId,
      userName: userName,
    ));
    return _next<WebAuthnRegistrationResult>(registerResponses, 'register');
  }

  @override
  Future<WebAuthnAuthenticationResult> authenticate({
    required Uint8List challenge,
    List<WebAuthnAllowCredential>? allowCredentials,
  }) async {
    authenticateCalls.add((
      challenge: challenge,
      allowCredentials: allowCredentials,
    ));
    return _next<WebAuthnAuthenticationResult>(
      authenticateResponses,
      'authenticate',
    );
  }
}

// ---------------------------------------------------------------------------
// Recording OZIndexerClient + OZRelayerClient via dio adapter hooks.
// ---------------------------------------------------------------------------

/// Records every invocation of an [OZIndexerClient] HTTP request and
/// returns canned responses. Drives the indexer-cascade tests without
/// making real network calls.
class RecordingIndexerClient extends OZIndexerClient {
  RecordingIndexerClient._(dio.Dio innerDio)
    : super.withDio('https://indexer.test', innerDio);

  factory RecordingIndexerClient(_RecordingDioAdapter adapter) {
    final inner = dio.Dio()..httpClientAdapter = adapter;
    return RecordingIndexerClient._(inner);
  }
}

/// Records every invocation of an [OZRelayerClient] HTTP request and
/// returns canned responses.
class RecordingRelayerClient extends OZRelayerClient {
  RecordingRelayerClient._(dio.Dio innerDio)
    : super.withDio('https://relayer.test', innerDio);

  factory RecordingRelayerClient(_RecordingDioAdapter adapter) {
    final inner = dio.Dio()..httpClientAdapter = adapter;
    return RecordingRelayerClient._(inner);
  }
}

/// Dio adapter that returns a fixed canned response (or raises a fixed
/// error) and captures the most recent request URL and body so tests can
/// assert the SDK constructed the expected HTTP request.
class _RecordingDioAdapter implements dio.HttpClientAdapter {
  _RecordingDioAdapter({
    required this.responseBody,
    this.responseForBody,
    this.statusCode = 200,
    this.throwError,
  });

  String responseBody;
  final String Function(String? body)? responseForBody;
  int statusCode;
  Object? throwError;

  /// Captures every URL accessed in order.
  final List<String> capturedUrls = <String>[];

  /// Captures every body sent in order (decoded as UTF-8).
  final List<String?> capturedBodies = <String?>[];

  @override
  Future<dio.ResponseBody> fetch(
    dio.RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    capturedUrls.add(options.uri.toString());
    if (requestStream != null) {
      final chunks = <int>[];
      await for (final chunk in requestStream) {
        chunks.addAll(chunk);
      }
      capturedBodies.add(String.fromCharCodes(chunks));
    } else {
      capturedBodies.add(null);
    }
    final error = throwError;
    if (error != null) {
      if (error is dio.DioException) {
        throw dio.DioException(
          requestOptions: options,
          type: error.type,
          error: error.error,
          message: error.message,
          response: error.response,
        );
      }
      throw error;
    }
    return dio.ResponseBody.fromString(
      responseForBody?.call(capturedBodies.last) ?? responseBody,
      statusCode,
      headers: <String, List<String>>{
        'content-type': <String>['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

/// Public factory that constructs a [_RecordingDioAdapter] and an
/// associated [RecordingIndexerClient]. Returned as a record so tests
/// can manipulate the adapter and assert on captured calls.
typedef IndexerHarness = ({
  RecordingIndexerClient client,
  _RecordingDioAdapter adapter,
});

IndexerHarness buildIndexerHarness({
  String responseBody = '{}',
  int statusCode = 200,
  Object? throwError,
}) {
  final adapter = _RecordingDioAdapter(
    responseBody: responseBody,
    statusCode: statusCode,
    throwError: throwError,
  );
  return (client: RecordingIndexerClient(adapter), adapter: adapter);
}

/// Public factory for the relayer harness.
typedef RelayerHarness = ({
  RecordingRelayerClient client,
  _RecordingDioAdapter adapter,
});

RelayerHarness buildRelayerHarness({
  String responseBody = '{"success":true,"hash":"deadbeef","status":"SUCCESS"}',
  String Function(String? body)? responseForBody,
  int statusCode = 200,
  Object? throwError,
}) {
  final adapter = _RecordingDioAdapter(
    responseBody: responseBody,
    responseForBody: responseForBody,
    statusCode: statusCode,
    throwError: throwError,
  );
  return (client: RecordingRelayerClient(adapter), adapter: adapter);
}

/// Derives a wallet address from its stored credential ID and deployer.
String deriveWalletAddress(
  String credentialId,
  KeyPair deployer, {
  String? networkPassphrase,
}) => SmartAccountUtils.deriveContractAddress(
  credentialId: base64Url.decode(base64Url.normalize(credentialId)),
  deployerPublicKey: deployer.accountId,
  networkPassphrase: networkPassphrase ?? Network.TESTNET.networkPassphrase,
);

/// Decodes the signed transaction sent in a relayer request body.
Transaction decodeRelayerTransaction(String? body) =>
    AbstractTransaction.fromEnvelopeXdrString(
          (jsonDecode(body!) as Map<String, dynamic>)['xdr'] as String,
        )
        as Transaction;

/// Builds a creation with explicitly chosen arguments for confirmation tests.
Transaction buildCreationTransaction({
  required Transaction submitted,
  required XdrContractIDPreimage preimage,
  required Uint8List wasmHash,
  required List<XdrSCVal> constructorArgs,
  int copies = 1,
}) {
  final function =
      XdrHostFunction(XdrHostFunctionType.HOST_FUNCTION_TYPE_CREATE_CONTRACT_V2)
        ..createContractV2 = XdrCreateContractArgsV2(
          preimage,
          XdrContractExecutable.forWasm(wasmHash),
          constructorArgs,
        );
  return Transaction(
    submitted.sourceAccount,
    submitted.fee,
    submitted.sequenceNumber,
    List.generate(
      copies,
      (_) => InvokeHostFunctionOperation(HostFunction.fromXdr(function)),
    ),
    submitted.memo,
    submitted.preconditions,
    sorobanTransactionData: submitted.sorobanTransactionData,
  );
}

/// Wraps a submitted creation with a distinct outer transaction hash.
FeeBumpTransaction wrapDeploymentFeeBump(Transaction submitted) =>
    FeeBumpTransactionBuilder(submitted)
        .setBaseFee(submitted.fee + 100)
        .setFeeAccount(submitted.sourceAccount.accountId)
        .build();

/// Matches the refusal of the shared default deployer [accountId] as the
/// source or fee payer of a transaction envelope, for a call that needs the
/// deployer's [sourceAuthorization] or not.
Matcher sharedDeployerSourceRefused(
  String accountId, {
  bool sourceAuthorization = false,
}) => _envelopeSourceRefused(
  'The shared default deployer, whose key is public, $accountId',
  sourceAuthorization,
);

/// Matches the refusal of the `deployerSigner` deployer [accountId] as the
/// source or fee payer of a transaction envelope, for a call that needs the
/// deployer's [sourceAuthorization] or not.
Matcher signerDeployerSourceRefused(
  String accountId, {
  bool sourceAuthorization = false,
}) => _envelopeSourceRefused(
  'The `deployerSigner` deployer $accountId',
  sourceAuthorization,
);

/// Matches the refusal of the keypair [accountId] without a secret as the
/// source or fee payer of a transaction envelope, for a call that needs the
/// deployer's [sourceAuthorization] or not.
Matcher secretlessSourceRefused(
  String accountId, {
  bool sourceAuthorization = false,
}) => _envelopeSourceRefused(
  'The deployer without a secret $accountId',
  sourceAuthorization,
);

Matcher _envelopeSourceRefused(String deployer, bool sourceAuthorization) {
  final advice = sourceAuthorization
      ? "This call needs the deployer's source-account authorization, which "
            'a relayer cannot replace: set a `deployerKeypair` with its secret '
            'key.'
      : 'Configure a `relayerUrl` and submit through the relayer.';
  return isA<SmartAccountTransactionSubmissionFailed>()
      .having((e) => e.code.code, 'code', 5003)
      .having(
        (e) => e.message,
        'message',
        'Transaction submission failed: $deployer cannot source or pay a '
            'transaction. $advice',
      );
}

/// A deployer whose envelope the SDK refuses to source: the deployer
/// keypair the kit returns, the [signer] its config carries, and the matcher
/// of its refusal.
typedef SignOnlyDeployer = ({
  KeyPair deployer,
  RecordingDeployerSigner? signer,
  Matcher Function(String accountId, {bool sourceAuthorization}) refused,
});

/// The kinds of [signOnlyDeployer].
const signOnlyDeployerKinds = [
  'shared deployer',
  'deployerSigner deployer',
  'deployer without secret',
];

/// The shared default deployer, a `deployerSigner` deployer or a deployer
/// keypair without a secret, by its [kind] in [signOnlyDeployerKinds].
Future<SignOnlyDeployer> signOnlyDeployer(String kind) async {
  final key = KeyPair.random();
  return switch (kind) {
    'shared deployer' => (
      deployer: await OZSmartAccountConfig.createDefaultDeployer(),
      signer: null,
      refused: sharedDeployerSourceRefused,
    ),
    'deployerSigner deployer' => (
      deployer: KeyPair.fromAccountId(key.accountId),
      signer: RecordingDeployerSigner(key),
      refused: signerDeployerSourceRefused,
    ),
    _ => (
      deployer: KeyPair.fromAccountId(key.accountId),
      signer: null,
      refused: secretlessSourceRefused,
    ),
  };
}

/// An [OZDeployerSigner] for the account of a key that signs each entry with
/// [keys], by default that key alone, and records each entry it receives;
/// [respond], when set, answers in its place.
class RecordingDeployerSigner extends OZDeployerSigner {
  RecordingDeployerSigner(KeyPair key, {List<KeyPair>? keys})
    : address = key.accountId,
      keys = keys ?? [key];

  @override
  final String address;

  /// The keys that sign, in the order the entry function appends them.
  List<KeyPair> keys;

  /// The entries handed to [signAuthEntry], one per call.
  final calls = <String>[];

  FutureOr<String> Function(String entryXdr)? respond;

  /// [entryXdr] signed for testnet with each of [keys].
  String sign(String entryXdr) {
    final entry = SorobanAuthorizationEntry.fromBase64EncodedXdr(entryXdr);
    for (final key in keys) {
      entry.sign(key, Network.TESTNET);
    }
    return entry.toBase64EncodedXdrString();
  }

  @override
  Future<String> signAuthEntry(String entryXdr) async {
    calls.add(entryXdr);
    return await (respond ?? sign)(entryXdr);
  }
}

/// [keys] in ascending order of their raw public keys, the order in which
/// the network takes the signatures of an account.
List<KeyPair> inAscendingKeyOrder(Iterable<KeyPair> keys) =>
    keys.toList()..sort((a, b) {
      for (var i = 0; i < a.publicKey.length; i++) {
        final order = a.publicKey[i].compareTo(b.publicKey[i]);
        if (order != 0) return order;
      }
      return 0;
    });

/// Matches the failure for the missing deployer account [accountId] that
/// would source the transaction.
Matcher sourceAccountMissing(String accountId) =>
    isA<SmartAccountTransactionSubmissionFailed>()
        .having((e) => e.code.code, 'code', 5003)
        .having(
          (e) => e.message,
          'message',
          "Transaction submission failed: The transaction's source account "
              '$accountId must exist on-chain. Fund this account. A call that '
              "does not need this account's authorization can go through a "
              'relayer instead.',
        );

/// Matches a simulation request whose transaction was built from [accountId]
/// with sequence [sequence] (the source account's sequence plus one).
Matcher simulatedFrom(String accountId, int sequence) =>
    isA<SimulateTransactionRequest>()
        .having(
          (r) => r.transaction.sourceAccount.accountId,
          'source',
          accountId,
        )
        .having(
          (r) => r.transaction.sequenceNumber,
          'sequence',
          BigInt.from(sequence),
        );

/// Matches a simulation request built from the null placeholder account with
/// sequence 0.
final Matcher simulatedFromPlaceholder = simulatedFrom(
  SACClient.READ_ONLY_SOURCE_ACCOUNT_ID,
  1,
);

/// Matches the public cancellation failure and the original Dio cause.
Matcher cancelledFailure(dio.DioException cause) =>
    isA<SmartAccountTransactionSubmissionFailed>()
        .having((e) => e.code.code, 'code', 5003)
        .having(
          (e) => e.message,
          'message',
          'Transaction submission failed: Operation cancelled',
        )
        .having((e) => e.cause, 'cause', same(cause));

Future<Object?> captureError(Future<Object?> Function() call) async {
  try {
    await call();
    return null;
  } catch (e) {
    return e;
  }
}

Future<OZStoredSession> connectPrevious(
  FakePipelineKit kit, {
  required String contractId,
}) async {
  kit.setConnected(credentialId: 'previous', contractId: contractId);
  final session = OZStoredSession(
    credentialId: 'previous',
    contractId: contractId,
    connectedAt: 1,
    expiresAt: 9999999999999,
  );
  await kit.getStorage().saveSession(session);
  return session;
}

/// Keeps expired sessions visible so wallet expiration handling can be tested.
class RecordingSessionStorage extends OZInMemoryStorageAdapter {
  RecordingSessionStorage([this.onSave]);
  final void Function()? onSave;
  void Function()? onRead;
  void Function()? onClear;
  int clearAttempts = 0;
  OZStoredSession? _recordedSession;

  @override
  Future<OZStoredSession?> getSession() async {
    onRead?.call();
    return _recordedSession;
  }

  @override
  Future<void> clearSession() async {
    clearAttempts++;
    onClear?.call();
    _recordedSession = null;
  }

  @override
  Future<void> saveSession(OZStoredSession session) async {
    onSave?.call();
    _recordedSession = session;
  }
}

/// Wallet operations whose polling and visibility waits advance a fake clock.
class TestWalletOperations extends OZWalletOperations {
  TestWalletOperations(OZSmartAccountWalletKitInterface kit)
    : this._(kit, _PipelineClock());

  TestWalletOperations._(
    OZSmartAccountWalletKitInterface kit,
    _PipelineClock clock,
  ) : super.withTiming(kit, now: clock.now, delay: clock.delay);
}

class _PipelineClock {
  DateTime _now = DateTime.utc(2026);

  DateTime now() => _now;

  Future<void> delay(Duration duration) async {
    _now = _now.add(duration);
  }
}

// ---------------------------------------------------------------------------
// Wallet birth: creation transactions, indexer answers and context rules.
// ---------------------------------------------------------------------------

/// The WebAuthn verifier and account WASM of [FakePipelineKit]'s default
/// configuration.
const String fakeKitVerifier =
    'CDCYWK73YTYFJZZSJ5V7EDFNHYBG4QN3VUNG2IGD27KJDDPNCZKBCBXK';
const String fakeKitWasmHash =
    '1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a';

/// The signer vector of an account constructor: one WebAuthn signer of
/// [verifier] with the key data of [publicKey] and [credentialId].
XdrSCVal webAuthnSignersScVal(
  Uint8List publicKey,
  Uint8List credentialId, {
  String verifier = fakeKitVerifier,
}) => XdrSCVal.forVec([
  OZExternalSigner(
    verifier,
    Uint8List.fromList([...publicKey, ...credentialId]),
  ).toScVal(),
]);

/// A transaction of [deployer] that creates the wallet of [credentialId] as
/// the kit builds it, with each part replaceable to break the birth
/// profile; [copies] repeats the creation.
Transaction walletCreation({
  required KeyPair deployer,
  required Uint8List credentialId,
  Uint8List? publicKey,
  String wasmHash = fakeKitWasmHash,
  List<XdrSCVal>? constructorArgs,
  Uint8List? salt,
  int copies = 1,
}) {
  final preimage =
      XdrContractIDPreimage(
          XdrContractIDPreimageType.CONTRACT_ID_PREIMAGE_FROM_ADDRESS,
        )
        ..fromAddress = XdrContractIDPreimageFromAddress(
          XdrSCAddress.forAccountId(deployer.accountId),
          XdrUint256(salt ?? SmartAccountUtils.getContractSalt(credentialId)),
        );
  final function =
      XdrHostFunction(XdrHostFunctionType.HOST_FUNCTION_TYPE_CREATE_CONTRACT_V2)
        ..createContractV2 = XdrCreateContractArgsV2(
          preimage,
          XdrContractExecutable.forWasm(Util.hexToBytes(wasmHash)),
          constructorArgs ??
              [
                webAuthnSignersScVal(
                  publicKey ?? p256GeneratorPublicKey(),
                  credentialId,
                ),
                XdrSCVal.forMap(<XdrSCMapEntry>[]),
              ],
        );
  return Transaction(
    MuxedAccount.fromAccountId(deployer.accountId)!,
    100,
    BigInt.one,
    List.generate(
      copies,
      (_) => InvokeHostFunctionOperation(HostFunction.fromXdr(function)),
    ),
    Memo.none(),
    null,
  );
}

/// The hash of [transaction] on testnet, as lowercase hex.
String testnetHash(AbstractTransaction transaction) =>
    Util.bytesToHex(transaction.hash(Network.TESTNET));

/// The RPC answer for an applied [transaction].
GetTransactionResponse transactionFound(
  AbstractTransaction transaction, {
  bool successful = true,
  int? ledger = 50,
}) => GetTransactionResponse(<String, dynamic>{})
  ..status = successful
      ? GetTransactionResponse.STATUS_SUCCESS
      : GetTransactionResponse.STATUS_FAILED
  ..envelopeXdr = transaction.toEnvelopeXdrBase64()
  ..ledger = ledger;

/// The RPC answer for a transaction it does not hold.
GetTransactionResponse transactionNotFound() =>
    GetTransactionResponse(<String, dynamic>{})
      ..status = GetTransactionResponse.STATUS_NOT_FOUND;

/// A schema-2 indexer answer for [credentialId] holding [contracts].
String indexerAnswer(
  Uint8List credentialId, {
  List<Map<String, Object?>> contracts = const [],
  bool complete = true,
  int indexedThroughLedger = 1000,
  List<String>? incompleteReasons,
}) => jsonEncode({
  'schema': 2,
  'complete': complete,
  'indexed_through_ledger': indexedThroughLedger,
  'credentialId': Util.bytesToHex(credentialId),
  'contracts': contracts,
  'count': contracts.length,
  if (incompleteReasons != null) 'incompleteReasons': incompleteReasons,
});

/// A complete indexer candidate for [contractId] created by [creationHash]
/// in [creationLedger].
Map<String, Object?> indexerCandidate(
  String contractId, {
  required String creationHash,
  int creationLedger = 50,
  String birthWasmHash = fakeKitWasmHash,
}) => {
  'contract_id': contractId,
  'context_rule_count': 1,
  'external_signer_count': 1,
  'delegated_signer_count': 0,
  'native_signer_count': 0,
  'first_seen_ledger': creationLedger,
  'last_seen_ledger': creationLedger,
  'context_rule_ids': [0],
  'birth_wasm_hash': birthWasmHash,
  'creation_transaction_hash': creationHash,
  'creation_ledger': creationLedger,
  'current_wasm_hash': fakeKitWasmHash,
  'derived_address': true,
  'collision': false,
  'incomplete': false,
};

/// The contract call a simulation [request] makes.
XdrInvokeContractArgs simulatedInvocation(SimulateTransactionRequest request) =>
    (request.transaction.operations.single as InvokeHostFunctionOperation)
        .function
        .toXdr()
        .invokeContract!;

/// A context rule as `get_context_rule` returns it.
XdrSCVal contextRuleScVal({
  int id = 0,
  required List<XdrSCVal> signers,
  int? validUntil,
}) => XdrSCVal.forMap([
  XdrSCMapEntry(
    XdrSCVal.forSymbol('context_type'),
    XdrSCVal.forVec([XdrSCVal.forSymbol('Default')]),
  ),
  XdrSCMapEntry(XdrSCVal.forSymbol('id'), XdrSCVal.forU32(id)),
  XdrSCMapEntry(XdrSCVal.forSymbol('name'), XdrSCVal.forString('default')),
  XdrSCMapEntry(XdrSCVal.forSymbol('policies'), XdrSCVal.forVec([])),
  XdrSCMapEntry(XdrSCVal.forSymbol('policy_ids'), XdrSCVal.forVec([])),
  XdrSCMapEntry(XdrSCVal.forSymbol('signer_ids'), XdrSCVal.forVec([])),
  XdrSCMapEntry(XdrSCVal.forSymbol('signers'), XdrSCVal.forVec(signers)),
  XdrSCMapEntry(
    XdrSCVal.forSymbol('valid_until'),
    validUntil == null ? XdrSCVal.forVoid() : XdrSCVal.forU32(validUntil),
  ),
]);

/// A simulation that returns [value] at [latestLedger].
SimulateTransactionResponse simulationReturning(
  XdrSCVal value, {
  int latestLedger = 1000,
}) => SimulateTransactionResponse(<String, dynamic>{})
  ..results = [SimulateTransactionResult(value.toBase64EncodedXdrString(), [])]
  ..latestLedger = latestLedger;

/// A simulation that fails with [error] at [latestLedger].
SimulateTransactionResponse simulationFailing(
  String error, {
  int latestLedger = 1000,
}) => SimulateTransactionResponse(<String, dynamic>{})
  ..resultError = error
  ..latestLedger = latestLedger;

/// A wallet whose birth signer is the passkey [credentialId], created by
/// [deployer] as the kit creates it, with the answers a verified connect
/// reads queued on demand.
class ConnectableWallet {
  ConnectableWallet({KeyPair? deployer, Uint8List? credentialId})
    : deployer = deployer ?? KeyPair.random(),
      credentialId =
          credentialId ??
          Uint8List.fromList(utf8.encode('connectable-passkey'));

  final KeyPair deployer;
  final Uint8List credentialId;

  /// The credential ID as the SDK stores it.
  String get credentialIdB64 =>
      base64Url.encode(credentialId).replaceAll('=', '');

  Uint8List get publicKey => p256GeneratorPublicKey();

  String get contractId => SmartAccountUtils.deriveContractAddress(
    credentialId: credentialId,
    deployerPublicKey: deployer.accountId,
    networkPassphrase: Network.TESTNET.networkPassphrase,
  );

  Transaction get creation =>
      walletCreation(deployer: deployer, credentialId: credentialId);

  /// The record of the birth signer approved on this device.
  OZStoredCredential approvedRecord() => OZStoredCredential(
    credentialId: credentialIdB64,
    publicKey: publicKey,
    contractId: contractId,
    deploymentStatus: OZCredentialDeploymentStatus.deployed,
    birthWasmHash: fakeKitWasmHash,
    isPrimary: true,
  );

  /// The indexer answer that names the wallet's creation.
  String get indexerBody => indexerAnswer(
    credentialId,
    contracts: [
      indexerCandidate(contractId, creationHash: testnetHash(creation)),
    ],
  );

  /// A passkey assertion of the wallet's passkey with a minimal DER
  /// signature; the simulated verifier decides whether it verifies.
  WebAuthnAuthenticationResult assertion() => WebAuthnAuthenticationResult(
    credentialId: credentialId,
    authenticatorData: Uint8List(37),
    clientDataJSON: Uint8List.fromList(utf8.encode('{}')),
    signature: Uint8List.fromList([0x30, 6, 2, 1, 1, 2, 1, 1]),
  );

  /// Queues the read of the wallet's instance, running [executable].
  void queueInstance(
    MockSorobanServer rpc, {
    XdrContractExecutable? executable,
    int latestLedger = 1000,
  }) => rpc.ledgerEntriesResponses.add(
    walletInstanceLedgerEntries(
      contractId,
      executable: executable,
      latestLedger: latestLedger,
    ),
  );

  /// Queues the RPC answer for the wallet's creation transaction.
  void queueCreation(MockSorobanServer rpc) =>
      rpc.getTransactionResponses.add(transactionFound(creation));

  /// Queues rule 0 holding the passkey, expiring at [validUntil].
  void queueRule(MockSorobanServer rpc, {int? validUntil}) =>
      rpc.simulateResponses.add(
        simulationReturning(
          contextRuleScVal(
            signers: webAuthnSignersScVal(publicKey, credentialId).vec!,
            validUntil: validUntil,
          ),
        ),
      );

  /// Queues the verifier's answer for an assertion.
  void queueVerifier(MockSorobanServer rpc, {bool verified = true}) => rpc
      .simulateResponses
      .add(simulationReturning(XdrSCVal.forBool(verified)));

  /// Queues every answer of a first connect on a device without a record:
  /// instance, creation, rule and verifier.
  void queueFirstConnect(MockSorobanServer rpc) {
    queueInstance(rpc);
    queueCreation(rpc);
    queueRule(rpc);
    queueVerifier(rpc);
  }

  /// A kit whose configured deployer created the wallet, with a real
  /// context-rule parser and an indexer that names the creation.
  FakePipelineKit kit({
    required MockSorobanServer rpc,
    OZStorageAdapter? storage,
    OZWalletCredentialManagerInterface? credentialManager,
    WebAuthnProvider? webauthnProvider,
  }) {
    final kit = FakePipelineKit(
      sorobanServer: rpc,
      deployer: deployer,
      storage: storage,
      credentialManager: credentialManager,
      indexerClient: buildIndexerHarness(responseBody: indexerBody).client,
      contextRuleManager: OZContextRuleManager(FakePipelineKit()),
    );
    if (webauthnProvider != null) {
      kit.replaceConfig(
        kit.config.copyWith(webauthnProvider: webauthnProvider),
      );
    }
    return kit;
  }
}

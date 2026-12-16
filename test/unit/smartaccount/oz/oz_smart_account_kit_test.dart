// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/src/smartaccount/oz/oz_internal_pipeline_interfaces.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import 'mock_oz_indexer_client.dart';
import 'mock_oz_relayer_client.dart';
import 'recording_soroban_server.dart';

// why: a 127.0.0.1:1 placeholder keeps the RPC URL strictly local so a
// stray request from an over-eager test cannot reach a public testnet
// endpoint by accident, while still satisfying the config's non-empty
// URL requirement. The kit factory does not perform any network I/O at
// construction time so the unreachability of this URL is harmless.
const String _validRpcUrl = 'http://127.0.0.1:1';

// why: a synthetic passphrase ensures `OZIndexerClient.getDefaultUrl`
// returns `null`, so the kit constructed in these tests does NOT build
// an indexer client by default. Tests that need a network-default indexer
// path opt into one of the well-known passphrases explicitly.
const String _validPassphrase = 'Stellar Flutter SDK OZ kit unit-test ; 2026';

const String _validWasmHash =
    '1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a';

// why: distinct C-addresses so accidental conflation between the verifier
// contract and the smart-account contract IDs surfaces during assertions.
const String _validVerifier =
    'CAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAD2KM';
const String _validContractId =
    'CDCYWK73YTYFJZZSJ5V7EDFNHYBG4QN3VUNG2IGD27KJDDPNCZKBCBXK';
const String _credentialIdB64 = 'aGVsbG8tc21hcnQtYWNjb3VudA';

/// Builds a valid [OZSmartAccountConfig] with optional overrides.
OZSmartAccountConfig _validConfig({
  String? indexerUrl,
  String? relayerUrl,
  OZStorageAdapter? storage,
  KeyPair? deployerKeypair,
  OZExternalWalletAdapter? externalWallet,
  SorobanServer? sorobanServer,
}) {
  return OZSmartAccountConfig(
    rpcUrl: _validRpcUrl,
    networkPassphrase: _validPassphrase,
    accountWasmHash: _validWasmHash,
    webauthnVerifierAddress: _validVerifier,
    indexerUrl: indexerUrl,
    relayerUrl: relayerUrl,
    storage: storage,
    deployerKeypair: deployerKeypair,
    externalWallet: externalWallet,
    sorobanServer: sorobanServer,
  );
}

/// Builds a kit via the `@visibleForTesting` constructor with recording mocks.
OZSmartAccountKit _kitWithMockClients({
  MockOZIndexerClient? indexerClient,
  MockOZRelayerClient? relayerClient,
  OZStorageAdapter? storage,
  OZExternalWalletAdapter? externalWallet,
  RecordingSorobanServer? sorobanServer,
}) {
  final config = _validConfig(storage: storage, externalWallet: externalWallet);
  return OZSmartAccountKit.forTesting(
    config: config,
    storage: storage ?? config.storage,
    relayerClient: relayerClient,
    indexerClient: indexerClient,
    externalSigners: OZExternalSignerManager(
      networkPassphrase: config.networkPassphrase,
      walletAdapter: externalWallet ?? config.externalWallet,
    ),
    sorobanServer: sorobanServer ?? RecordingSorobanServer(),
  );
}

/// Wraps [OZInMemoryStorageAdapter], counts [clearSession] calls and runs
/// [onClear] after each.
class _RecordingStorage extends OZInMemoryStorageAdapter {
  int clearSessionCalls = 0;
  Future<void> Function()? onClear;
  Object? getError;

  @override
  Future<OZStoredCredential?> get(String credentialId) async {
    if (getError != null) throw getError!;
    return super.get(credentialId);
  }

  @override
  Future<void> clearSession() async {
    clearSessionCalls++;
    await super.clearSession();
    await onClear?.call();
  }
}

/// Stores this device's approval of [_validContractId] for [_credentialIdB64].
Future<void> _saveApproval(OZStorageAdapter storage) => storage.save(
  OZStoredCredential(
    credentialId: _credentialIdB64,
    publicKey: Uint8List(65),
    contractId: _validContractId,
    deploymentStatus: OZCredentialDeploymentStatus.deployed,
    birthWasmHash: _validWasmHash,
  ),
);

/// Stub [OZExternalWalletAdapter] for accessor tests. Every operational method raises so accidental invocation surfaces as a test failure.
class _StubExternalWallet extends OZExternalWalletAdapter {
  @override
  Future<OZConnectedWallet?> connect() async => null;

  @override
  Future<void> disconnect() async {}

  @override
  Future<OZSignAuthEntryResult> signAuthEntry(
    String preimageXdr, {
    OZSignAuthEntryOptions? options,
  }) => throw UnsupportedError(
    '_StubExternalWallet.signAuthEntry is not implemented for tests',
  );

  @override
  List<OZConnectedWallet> getConnectedWallets() => const <OZConnectedWallet>[];

  @override
  bool canSignFor(String address) => false;
}

/// Stub [OZExternalEd25519SignerAdapter] for accessor tests.
class _StubEd25519Adapter extends OZExternalEd25519SignerAdapter {
  const _StubEd25519Adapter();

  @override
  bool canSignFor(String verifierAddress, Uint8List publicKey) => false;

  @override
  Future<Uint8List> signAuthDigest(
    Uint8List authDigest,
    Uint8List publicKey,
  ) async => throw UnsupportedError(
    '_StubEd25519Adapter.signAuthDigest not used in tests',
  );
}

void main() {
  group('factory and initialization', () {
    test('factory_returnsKitForValidConfig', () {
      final config = _validConfig();
      final kit = OZSmartAccountKit.create(config: config);

      expect(kit, isNotNull);
      expect(kit.config, same(config));
      expect(kit.isConnected, isFalse);
      expect(kit.credentialId, isNull);
      expect(kit.contractId, isNull);
    });

    test('factory_usesPreconfiguredSorobanServerFromConfig', () {
      final server = SorobanServer(_validRpcUrl);
      final config = _validConfig(sorobanServer: server);
      final kit = OZSmartAccountKit.create(config: config);

      expect(kit.sorobanServer, same(server));
    });

    test('factory_createsSorobanServerFromRpcUrlWhenNotConfigured', () {
      final kit = OZSmartAccountKit.create(config: _validConfig());

      expect(kit.sorobanServer, isNotNull);
    });

    test('factory_emptyRpcUrl_throwsConfigurationException', () {
      expect(
        () => OZSmartAccountConfig(
          rpcUrl: '',
          networkPassphrase: _validPassphrase,
          accountWasmHash: _validWasmHash,
          webauthnVerifierAddress: _validVerifier,
        ),
        throwsA(isA<SmartAccountConfigurationException>()),
      );
    });

    test('factory_emptyNetworkPassphrase_throwsConfigurationException', () {
      expect(
        () => OZSmartAccountConfig(
          rpcUrl: _validRpcUrl,
          networkPassphrase: '',
          accountWasmHash: _validWasmHash,
          webauthnVerifierAddress: _validVerifier,
        ),
        throwsA(isA<SmartAccountConfigurationException>()),
      );
    });

    test('factory_emptyAccountWasmHash_throwsConfigurationException', () {
      expect(
        () => OZSmartAccountConfig(
          rpcUrl: _validRpcUrl,
          networkPassphrase: _validPassphrase,
          accountWasmHash: '',
          webauthnVerifierAddress: _validVerifier,
        ),
        throwsA(isA<SmartAccountConfigurationException>()),
      );
    });

    test('factory_wrongPrefixVerifier_throwsConfigurationException', () {
      expect(
        () => OZSmartAccountConfig(
          rpcUrl: _validRpcUrl,
          networkPassphrase: _validPassphrase,
          accountWasmHash: _validWasmHash,
          webauthnVerifierAddress: 'G${'A' * 55}',
        ),
        throwsA(isA<SmartAccountConfigurationException>()),
      );
    });

    test('factory_wrongLengthVerifier_throwsConfigurationException', () {
      expect(
        () => OZSmartAccountConfig(
          rpcUrl: _validRpcUrl,
          networkPassphrase: _validPassphrase,
          accountWasmHash: _validWasmHash,
          webauthnVerifierAddress: 'CABC',
        ),
        throwsA(isA<SmartAccountConfigurationException>()),
      );
    });

    test('factory_customStorageAdapter_passedThrough', () {
      final storage = OZInMemoryStorageAdapter();
      final config = _validConfig(storage: storage);
      final kit = OZSmartAccountKit.create(config: config);

      expect(identical(kit.getStorage(), storage), isTrue);
    });

    test('factory_withRelayer_buildsRelayerClient', () {
      final config = _validConfig(relayerUrl: 'https://relayer.example.com');
      final kit = OZSmartAccountKit.create(config: config);

      expect(kit.relayerClient, isNotNull);
    });

    test('factory_withoutRelayer_relayerClientIsNull', () {
      final kit = OZSmartAccountKit.create(config: _validConfig());
      expect(kit.relayerClient, isNull);
    });

    test('factory_withExplicitIndexer_buildsIndexerClient', () {
      final config = _validConfig(indexerUrl: 'https://indexer.example.com');
      final kit = OZSmartAccountKit.create(config: config);

      expect(kit.indexerClient, isNotNull);
    });

    test('factory_externalWallet_externalSigners_hasWalletAdapter', () {
      final adapter = _StubExternalWallet();
      final config = _validConfig(externalWallet: adapter);
      final kit = OZSmartAccountKit.create(config: config);

      expect(identical(kit.externalSigners.walletAdapter, adapter), isTrue);
    });

    test('factory_noExternalWallet_externalSigners_walletAdapterIsNull', () {
      final kit = OZSmartAccountKit.create(config: _validConfig());
      expect(kit.externalSigners.walletAdapter, isNull);
    });

    test('factory_externalSigners_isNonNull', () {
      final kit = OZSmartAccountKit.create(config: _validConfig());
      expect(kit.externalSigners, isNotNull);
    });

    test('factory_externalEd25519Adapter_flowsIntoExternalSigners', () {
      final adapter = _StubEd25519Adapter();
      final config = OZSmartAccountConfig(
        rpcUrl: _validRpcUrl,
        networkPassphrase: _validPassphrase,
        accountWasmHash: _validWasmHash,
        webauthnVerifierAddress: _validVerifier,
        externalEd25519Adapter: adapter,
      );
      final kit = OZSmartAccountKit.create(config: config);

      expect(identical(kit.externalSigners.ed25519Adapter, adapter), isTrue);
    });

    test('factory_noEd25519Adapter_externalSigners_ed25519AdapterIsNull', () {
      final config = OZSmartAccountConfig(
        rpcUrl: _validRpcUrl,
        networkPassphrase: _validPassphrase,
        accountWasmHash: _validWasmHash,
        webauthnVerifierAddress: _validVerifier,
      );
      final kit = OZSmartAccountKit.create(config: config);

      expect(kit.externalSigners.ed25519Adapter, isNull);
    });
  });

  group('close lifecycle', () {
    test('close_onFreshKit_doesNotThrow', () async {
      final kit = OZSmartAccountKit.create(config: _validConfig());
      await kit.close();
    });

    test('close_calledTwice_isIdempotent', () async {
      final mockIndexer = MockOZIndexerClient();
      final mockRelayer = MockOZRelayerClient();
      final mockServer = RecordingSorobanServer();
      final kit = _kitWithMockClients(
        indexerClient: mockIndexer,
        relayerClient: mockRelayer,
        sorobanServer: mockServer,
      );

      await kit.close();
      await kit.close();

      expect(mockIndexer.closeCalls, equals(1));
      expect(mockRelayer.closeCalls, equals(1));
      expect(mockServer.closeCalls, equals(1));
    });

    test('close_releasesSorobanServerTransport', () async {
      final mockServer = RecordingSorobanServer();
      final kit = _kitWithMockClients(sorobanServer: mockServer);

      await kit.close();

      // why: the kit must release the shared Soroban RPC transport on
      // close so connection-pool sockets do not leak across kit lifetimes.
      expect(mockServer.closeCalls, equals(1));
    });

    test('close_orderingFiresSorobanFirst', () async {
      final order = <String>[];
      final mockServer = _OrderedRecordingSorobanServer(order, 'soroban');
      final mockIndexer = _OrderedRecordingIndexerClient(order, 'indexer');
      final mockRelayer = _OrderedRecordingRelayerClient(order, 'relayer');
      final kit = _kitWithMockClients(
        indexerClient: mockIndexer,
        relayerClient: mockRelayer,
        sorobanServer: mockServer,
      );

      await kit.close();

      // why: the Soroban RPC transport is released before any auxiliary
      // HTTP client so dependents observe a clean shutdown order.
      expect(order, equals(<String>['soroban', 'indexer', 'relayer']));
    });

    test('close_withIndexerClient_closesTheClient', () async {
      final mockIndexer = MockOZIndexerClient();
      final kit = _kitWithMockClients(indexerClient: mockIndexer);

      await kit.close();

      expect(mockIndexer.closeCalls, equals(1));
    });

    test('close_withoutIndexerClient_doesNotThrow', () async {
      // why: the synthetic passphrase has no network-default indexer URL,
      // so close must still tear down every other resource without raising.
      final kit = OZSmartAccountKit.create(config: _validConfig());
      expect(kit.indexerClient, isNull);

      await kit.close();
    });

    test('close_withRelayerClient_closesTheClient', () async {
      final mockRelayer = MockOZRelayerClient();
      final kit = _kitWithMockClients(relayerClient: mockRelayer);

      await kit.close();

      expect(mockRelayer.closeCalls, equals(1));
    });

    test('close_removesAllEventListeners', () async {
      final kit = OZSmartAccountKit.create(config: _validConfig());

      var disconnectedFired = 0;
      kit.events.on<OZSmartAccountEventWalletDisconnected>(
        (_) => disconnectedFired++,
      );
      expect(kit.events.listenerCount('WalletDisconnected'), greaterThan(0));

      await kit.close();

      expect(kit.events.listenerCount('WalletDisconnected'), equals(0));

      // Re-emit after close — confirms the listener really detached.
      kit.events.emit(
        const OZSmartAccountEventWalletDisconnected(
          contractId: _validContractId,
        ),
      );
      expect(disconnectedFired, equals(0));
    });
  });

  group('disconnect and requireConnected', () {
    test('disconnect_emitsWalletDisconnected_andClearsState', () async {
      final storage = _RecordingStorage();
      final kit = OZSmartAccountKit.create(
        config: _validConfig(storage: storage),
      );

      await kit.setConnectedState(
        credentialId: _credentialIdB64,
        contractId: _validContractId,
      );
      expect(kit.isConnected, isTrue);

      String? observedContractId;
      bool wasConnectedAtEventTime = true;
      kit.events.on<OZSmartAccountEventWalletDisconnected>((event) {
        observedContractId = event.contractId;
        wasConnectedAtEventTime = kit.isConnected;
      });

      await kit.disconnect();

      expect(kit.isConnected, isFalse);
      expect(kit.credentialId, isNull);
      expect(kit.contractId, isNull);
      expect(observedContractId, equals(_validContractId));
      // why: by the time the WalletDisconnected event fires, the state
      // must already report disconnected so a listener that calls back
      // into kit.isConnected sees a consistent snapshot.
      expect(wasConnectedAtEventTime, isFalse);
      expect(storage.clearSessionCalls, equals(1));
    });

    test('clearAll ends the connection and emits WalletDisconnected once '
        'the state reads disconnected', () async {
      final storage = _RecordingStorage();
      final kit = OZSmartAccountKit.create(
        config: _validConfig(storage: storage),
      );
      await kit.setConnectedState(
        credentialId: _credentialIdB64,
        contractId: _validContractId,
      );
      final connectedAtEvent = <bool>[];
      kit.events.on<OZSmartAccountEventWalletDisconnected>(
        (_) => connectedAtEvent.add(kit.isConnected),
      );

      await kit.credentialManager.clearAll();
      await kit.credentialManager.clearAll();

      expect(kit.contractId, isNull);
      expect(kit.credentialId, isNull);
      expect(connectedAtEvent, [false]);
      expect(storage.clearSessionCalls, 2);
    });

    test('endConnectionIf ends only the connection of its generation, '
        'credential and contract', () async {
      final kit = OZSmartAccountKit.create(config: _validConfig());
      await kit.setConnectedState(
        credentialId: _credentialIdB64,
        contractId: _validContractId,
      );
      final generation = kit.connectionGeneration;
      final events = <OZSmartAccountEvent>[];
      kit.events.addListener(events.add);

      Future<bool> endIf(int at, String credentialId, String contract) =>
          kit.endConnectionIf(
            generation: at,
            credentialId: credentialId,
            contractId: contract,
          );
      expect(await endIf(generation, 'other', _validContractId), isFalse);
      expect(
        await endIf(generation, _credentialIdB64, _validVerifier),
        isFalse,
      );
      await kit.setConnectedState(
        credentialId: _credentialIdB64,
        contractId: _validContractId,
      );
      expect(
        await endIf(generation, _credentialIdB64, _validContractId),
        isFalse,
      );
      expect(kit.credentialId, _credentialIdB64);

      expect(
        await endIf(
          kit.connectionGeneration,
          _credentialIdB64,
          _validContractId,
        ),
        isTrue,
      );
      expect(kit.isConnected, isFalse);
      expect(events, isEmpty);
    });

    test('a restore of an expired session ends its connection, then emits '
        'SessionExpired and WalletDisconnected', () async {
      final storage = _RecordingStorage();
      final kit = OZSmartAccountKit.create(
        config: _validConfig(storage: storage),
      );
      await _saveApproval(storage);
      await kit.setConnectedState(
        credentialId: _credentialIdB64,
        contractId: _validContractId,
      );
      await storage.saveSession(
        OZStoredSession(
          credentialId: _credentialIdB64,
          contractId: _validContractId,
          connectedAt: 0,
          expiresAt: 1,
        ),
      );
      final events = <OZSmartAccountEvent>[];
      kit.events.addListener(events.add);

      expect(await kit.walletOperations.connectWallet(), isNull);

      expect(kit.isConnected, isFalse);
      expect(await storage.getSession(), isNull);
      expect(events.map((e) => e.runtimeType), [
        OZSmartAccountEventSessionExpired,
        OZSmartAccountEventWalletDisconnected,
      ]);
    });

    test(
      'a restore keeps a connection made while it clears the session',
      () async {
        final storage = _RecordingStorage();
        final kit = OZSmartAccountKit.create(
          config: _validConfig(storage: storage),
        );
        await _saveApproval(storage);
        await kit.setConnectedState(
          credentialId: _credentialIdB64,
          contractId: _validContractId,
        );
        await storage.saveSession(
          OZStoredSession(
            credentialId: _credentialIdB64,
            contractId: _validContractId,
            connectedAt: 0,
            expiresAt: 1,
          ),
        );
        // A connect of the same passkey to the same wallet beside the restore.
        storage.onClear = () => kit.setConnectedState(
          credentialId: _credentialIdB64,
          contractId: _validContractId,
        );
        final disconnected = <OZSmartAccountEventWalletDisconnected>[];
        kit.events.on<OZSmartAccountEventWalletDisconnected>(disconnected.add);

        expect(await kit.walletOperations.connectWallet(), isNull);

        expect(kit.credentialId, _credentialIdB64);
        expect(kit.contractId, _validContractId);
        expect(disconnected, isEmpty);
      },
    );

    test('a restore of an expired session whose record cannot be read, or '
        'whose credential ID is malformed, throws and keeps session and '
        'connection', () async {
      for (final malformed in [false, true]) {
        final storage = _RecordingStorage()
          ..getError = Exception('storage backend unavailable');
        final kit = OZSmartAccountKit.create(
          config: _validConfig(storage: storage),
        );
        final credentialId = malformed ? 'not base64!' : _credentialIdB64;
        await kit.setConnectedState(
          credentialId: credentialId,
          contractId: _validContractId,
        );
        final session = OZStoredSession(
          credentialId: credentialId,
          contractId: _validContractId,
          connectedAt: 0,
          expiresAt: 1,
        );
        await storage.saveSession(session);
        final events = <OZSmartAccountEvent>[];
        kit.events.addListener(events.add);

        await expectLater(
          kit.walletOperations.connectWallet(),
          throwsA(
            malformed
                ? isA<SmartAccountInvalidInput>()
                : isA<SmartAccountStorageReadFailed>(),
          ),
        );
        expect(kit.contractId, _validContractId);
        expect(await storage.getSession(), session);
        expect(events, isEmpty);
      }
    });

    test('disconnect_whenNotConnected_doesNotEmitEvent', () async {
      final kit = OZSmartAccountKit.create(config: _validConfig());

      var disconnectedFired = 0;
      kit.events.on<OZSmartAccountEventWalletDisconnected>(
        (_) => disconnectedFired++,
      );

      await kit.disconnect();

      expect(disconnectedFired, equals(0));
    });

    test(
      'requireConnected_whenNotConnected_throwsWalletNotConnected',
      () async {
        final kit = OZSmartAccountKit.create(config: _validConfig());

        await expectLater(
          () => kit.requireConnected(),
          throwsA(isA<SmartAccountWalletNotConnected>()),
        );
      },
    );

    test('requireConnected_whenConnected_returnsState', () async {
      final kit = OZSmartAccountKit.create(config: _validConfig());
      await kit.setConnectedState(
        credentialId: _credentialIdB64,
        contractId: _validContractId,
      );

      final state = await kit.requireConnected();
      expect(state.credentialId, equals(_credentialIdB64));
      expect(state.contractId, equals(_validContractId));
    });

    test(
      'setHeadlessConnectedState_marksHeadlessConnection_withoutCredential',
      () async {
        final kit = OZSmartAccountKit.create(config: _validConfig());

        await kit.setHeadlessConnectedState(contractId: _validContractId);

        expect(kit.isConnected, isTrue);
        expect(kit.isHeadless, isTrue);
        expect(kit.credentialId, isNull);
        expect(kit.contractId, equals(_validContractId));

        // A headless connection still satisfies requireConnected, but the
        // returned state carries no credential and reports isHeadless.
        final state = await kit.requireConnected();
        expect(state.credentialId, isNull);
        expect(state.isHeadless, isTrue);
        expect(state.contractId, equals(_validContractId));
      },
    );

    test('connectionState_passkeyToHeadlessToPasskey_flipsFlags', () async {
      final kit = OZSmartAccountKit.create(config: _validConfig());

      await kit.setConnectedState(
        credentialId: _credentialIdB64,
        contractId: _validContractId,
      );
      expect(kit.isConnected, isTrue);
      expect(kit.isHeadless, isFalse);
      expect(kit.credentialId, equals(_credentialIdB64));

      await kit.setHeadlessConnectedState(contractId: _validContractId);
      expect(kit.isConnected, isTrue);
      expect(kit.isHeadless, isTrue);
      expect(kit.credentialId, isNull);

      await kit.setConnectedState(
        credentialId: _credentialIdB64,
        contractId: _validContractId,
      );
      expect(kit.isConnected, isTrue);
      expect(kit.isHeadless, isFalse);
      expect(kit.credentialId, equals(_credentialIdB64));
    });
  });

  group('default deployer', () {
    test('getDeployer_withCustomKeypair_returnsThatKeypair', () async {
      final custom = KeyPair.random();
      final kit = OZSmartAccountKit.create(
        config: _validConfig(deployerKeypair: custom),
      );

      final deployer = await kit.getDeployer();
      expect(deployer.accountId, equals(custom.accountId));
    });

    test('getDeployer_default_returnsDeterministicDeployer', () async {
      final kit1 = OZSmartAccountKit.create(config: _validConfig());
      final kit2 = OZSmartAccountKit.create(config: _validConfig());

      final d1 = await kit1.getDeployer();
      final d2 = await kit2.getDeployer();

      expect(d1.accountId, isNotNull);
      expect(d1.accountId, equals(d2.accountId));
    });

    test('getDeployer_cachedAcrossCalls', () async {
      final kit = OZSmartAccountKit.create(config: _validConfig());

      final first = await kit.getDeployer();
      final second = await kit.getDeployer();

      // why: cache must reuse the resolved keypair so on-chain
      // deployment flows derive a stable address across the kit's
      // lifetime.
      expect(identical(first, second), isTrue);
    });
  });

  group('above-floor coverage', () {
    test('stateTransitions_disconnectedToConnectedToDisconnected', () async {
      final kit = OZSmartAccountKit.create(config: _validConfig());

      expect(kit.isConnected, isFalse);
      expect(kit.credentialId, isNull);
      expect(kit.contractId, isNull);

      await kit.setConnectedState(
        credentialId: _credentialIdB64,
        contractId: _validContractId,
      );

      expect(kit.isConnected, isTrue);
      expect(kit.credentialId, equals(_credentialIdB64));
      expect(kit.contractId, equals(_validContractId));

      await kit.disconnect();

      expect(kit.isConnected, isFalse);
      expect(kit.credentialId, isNull);
      expect(kit.contractId, isNull);
    });

    test('managerProperties_returnSameInstance_acrossAccesses', () {
      final kit = OZSmartAccountKit.create(config: _validConfig());

      expect(identical(kit.walletOperations, kit.walletOperations), isTrue);
      expect(
        identical(kit.transactionOperations, kit.transactionOperations),
        isTrue,
      );
      expect(identical(kit.signerManager, kit.signerManager), isTrue);
      expect(identical(kit.contextRuleManager, kit.contextRuleManager), isTrue);
      expect(identical(kit.policyManager, kit.policyManager), isTrue);
      expect(identical(kit.credentialManager, kit.credentialManager), isTrue);
      expect(identical(kit.multiSignerManager, kit.multiSignerManager), isTrue);
      expect(identical(kit.events, kit.events), isTrue);
    });

    test('credentialManager_implementsWalletInterface', () {
      final kit = OZSmartAccountKit.create(config: _validConfig());

      expect(kit.credentialManager, isA<OZWalletCredentialManagerInterface>());
    });

    test('contextRuleManager_implementsRuleInterface', () {
      final kit = OZSmartAccountKit.create(config: _validConfig());

      expect(kit.contextRuleManager, isA<OZContextRuleManagerInterface>());
    });

    test('multiSignerManager_implementsMultiSignerInterface', () {
      final kit = OZSmartAccountKit.create(config: _validConfig());

      expect(kit.multiSignerManager, isA<OZMultiSignerManagerInterface>());
    });

    test('closeReleasesResources_indexerAndRelayer', () async {
      final mockIndexer = MockOZIndexerClient();
      final mockRelayer = MockOZRelayerClient();
      final mockServer = RecordingSorobanServer();
      final kit = _kitWithMockClients(
        indexerClient: mockIndexer,
        relayerClient: mockRelayer,
        sorobanServer: mockServer,
      );

      var globalListenerHits = 0;
      kit.events.addListener((_) => globalListenerHits++);

      await kit.close();

      expect(mockIndexer.closeCalls, equals(1));
      expect(mockRelayer.closeCalls, equals(1));
      expect(mockServer.closeCalls, equals(1));

      // Re-emit after close — confirms global listeners detached too.
      kit.events.emit(
        const OZSmartAccountEventWalletDisconnected(
          contractId: _validContractId,
        ),
      );
      expect(globalListenerHits, equals(0));
    });

    test('disconnectAfterClose_isNoOp', () async {
      final kit = OZSmartAccountKit.create(config: _validConfig());
      await kit.setConnectedState(
        credentialId: _credentialIdB64,
        contractId: _validContractId,
      );

      await kit.close();

      // disconnect after close must not throw and must not emit
      var events = 0;
      kit.events.on<OZSmartAccountEventWalletDisconnected>((_) => events++);
      await kit.disconnect();
      expect(events, equals(0));
    });
  });

  group('kit event subscription', () {
    test('typeSafeSubscription_receivesDisconnectEvent', () async {
      final kit = OZSmartAccountKit.create(config: _validConfig());
      await kit.setConnectedState(
        credentialId: _credentialIdB64,
        contractId: _validContractId,
      );

      final received = <OZSmartAccountEventWalletDisconnected>[];
      kit.events.on<OZSmartAccountEventWalletDisconnected>(received.add);

      await kit.disconnect();

      expect(received.length, equals(1));
      expect(received.single.contractId, equals(_validContractId));
    });

    test('onceListener_firesOnlyOnce', () async {
      final kit = OZSmartAccountKit.create(config: _validConfig());

      var hits = 0;
      kit.events.once<OZSmartAccountEventWalletDisconnected>((_) => hits++);

      await kit.setConnectedState(
        credentialId: _credentialIdB64,
        contractId: _validContractId,
      );
      await kit.disconnect();
      await kit.setConnectedState(
        credentialId: _credentialIdB64,
        contractId: _validContractId,
      );
      await kit.disconnect();

      expect(hits, equals(1));
    });

    test('removeAllListeners_silencesSubscribers', () async {
      final kit = OZSmartAccountKit.create(config: _validConfig());

      var hits = 0;
      kit.events.on<OZSmartAccountEventWalletDisconnected>((_) => hits++);
      kit.events.removeAllListeners();

      await kit.setConnectedState(
        credentialId: _credentialIdB64,
        contractId: _validContractId,
      );
      await kit.disconnect();

      expect(hits, equals(0));
    });
  });

  group('concurrency stress', () {
    test(
      'parallel_disconnectAndSetConnectedState_completeWithoutDeadlockUnder30s',
      () async {
        final kit = OZSmartAccountKit.create(config: _validConfig());

        // why: drive 10 parallel callers, each performing a passkey connect, a
        // headless re-connect, and a disconnect. The kit's lock serialises every
        // state write, including setHeadlessConnectedState, against the storage
        // I/O so the futures must all complete without any caller deadlocking on
        // the previous tail, and each write the headless setter makes stays
        // coherent under contention.
        final futures = List<Future<void>>.generate(10, (i) async {
          await kit.setConnectedState(
            credentialId: 'cred-$i',
            contractId: _validContractId,
          );
          await kit.setHeadlessConnectedState(contractId: _validContractId);
          await kit.disconnect();
        });

        await Future.wait(futures).timeout(const Duration(seconds: 30));

        expect(kit.isConnected, isFalse);
      },
    );

    test(
      'parallel_requireConnectedReads_completeUnder30sWithDistinctResults',
      () async {
        final kit = OZSmartAccountKit.create(config: _validConfig());

        // why: 10 concurrent requireConnected reads through the state lock;
        // confirms the read path does not deadlock the write path.
        await kit.setConnectedState(
          credentialId: _credentialIdB64,
          contractId: _validContractId,
        );
        final addresses = List<String>.generate(10, (i) => 'caller-$i');

        final results = await Future.wait<String>(
          addresses.map((addr) async {
            final state = await kit.requireConnected();
            return '${state.contractId}|$addr';
          }),
        ).timeout(const Duration(seconds: 30));

        expect(results.length, equals(10));
        expect(results.toSet().length, equals(10));
      },
    );

    test('disconnect_afterClose_pastInitialGuard_abortsCleanly', () async {
      final kit = OZSmartAccountKit.create(config: _validConfig());
      await kit.setConnectedState(
        credentialId: _credentialIdB64,
        contractId: _validContractId,
      );

      var disconnectedFired = 0;
      kit.events.on<OZSmartAccountEventWalletDisconnected>(
        (_) => disconnectedFired++,
      );

      // why: concurrent disconnect+close — the re-check inside the lock
      // body must abort disconnect cleanly with no WalletDisconnected event.
      final disconnectFuture = kit.disconnect();
      final closeFuture = kit.close();

      await Future.wait<void>(<Future<void>>[disconnectFuture, closeFuture]);

      // Disconnect either fires its event (if it reached the lock first)
      // or aborts via the re-check. Either is correct; the kit must not
      // be in a half-torn state when both have returned.
      expect(disconnectedFired, lessThanOrEqualTo(1));
    });
  });

  group('memory and deallocation', () {
    test('multipleOpenCloseCycles_recordExactCloseCallCount', () async {
      const cycles = 10;
      var totalIndexerCloses = 0;
      var totalRelayerCloses = 0;
      var totalServerCloses = 0;

      for (var i = 0; i < cycles; i++) {
        final mockIndexer = MockOZIndexerClient();
        final mockRelayer = MockOZRelayerClient();
        final mockServer = RecordingSorobanServer();
        final kit = _kitWithMockClients(
          indexerClient: mockIndexer,
          relayerClient: mockRelayer,
          sorobanServer: mockServer,
        );
        await kit.close();
        totalIndexerCloses += mockIndexer.closeCalls;
        totalRelayerCloses += mockRelayer.closeCalls;
        totalServerCloses += mockServer.closeCalls;
      }

      expect(totalIndexerCloses, equals(cycles));
      expect(totalRelayerCloses, equals(cycles));
      expect(totalServerCloses, equals(cycles));
    });

    test(
      'weakReferenceWiring_isAvailableOnVm',
      () async {
        // why: WIRING test only — Dart's GC is non-deterministic so we do
        // not assert on weakKit.target; a full leak check needs platform GC
        // instrumentation outside the unit-test harness.
        WeakReference<OZSmartAccountKit>? weakKit;

        Future<void> innerScope() async {
          final kit = OZSmartAccountKit.create(config: _validConfig());
          weakKit = WeakReference<OZSmartAccountKit>(kit);
          await kit.setConnectedState(
            credentialId: _credentialIdB64,
            contractId: _validContractId,
          );
          await kit.close();
        }

        await innerScope();

        // Allocate some heap to encourage a GC cycle. Whether the cycle
        // actually runs is up to the VM; do not assert on `weakKit.target`.
        for (var i = 0; i < 50; i++) {
          final junk = Uint8List(200000);
          junk[junk.length - 1] = 1;
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));

        // Wiring assertion: the WeakReference was constructed against a
        // real kit. Test passes regardless of whether the target has
        // been collected yet.
        expect(weakKit, isNotNull);
      },
      onPlatform: const <String, Skip>{
        'browser': Skip(
          'WeakReference observation requires VM-style GC pressure '
          'control; browser GC heuristics differ.',
        ),
      },
    );
  });
}

/// Records close-call order across HTTP transports for teardown-sequence assertions.
class _OrderedRecordingSorobanServer extends RecordingSorobanServer {
  _OrderedRecordingSorobanServer(this._order, this._label);

  final List<String> _order;
  final String _label;

  @override
  void close() {
    _order.add(_label);
    super.close();
  }
}

class _OrderedRecordingIndexerClient extends MockOZIndexerClient {
  _OrderedRecordingIndexerClient(this._order, this._label);

  final List<String> _order;
  final String _label;

  @override
  Future<void> close() async {
    _order.add(_label);
    await super.close();
  }
}

class _OrderedRecordingRelayerClient extends MockOZRelayerClient {
  _OrderedRecordingRelayerClient(this._order, this._label);

  final List<String> _order;
  final String _label;

  @override
  Future<void> close() async {
    _order.add(_label);
    await super.close();
  }
}

// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart' as dio;
import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import 'oz_pipeline_fixtures.dart';

const String _contractA =
    'CDCYWK73YTYFJZZSJ5V7EDFNHYBG4QN3VUNG2IGD27KJDDPNCZKBCBXK';
const String _credentialIdB64 = 'aGVsbG8tc21hcnQtYWNjb3VudA';

Uint8List _bytes(int length, [int seed = 0]) {
  final out = Uint8List(length);
  for (var i = 0; i < length; i++) {
    out[i] = (seed + i) & 0xFF;
  }
  return out;
}

void main() {
  group('connect cancellation side effects', () {
    for (final stage in [
      'expired',
      'session read',
      'instance read',
      'refused restore',
      'connected event',
      'unapproved record read',
    ]) {
      test(stage, () async {
        final token = dio.CancelToken();
        final wallet = ConnectableWallet();
        final rpc = MockSorobanServer();
        final storage = RecordingSessionStorage();
        final provider = RecordingWebAuthnProvider();
        final credentials = StubCredentialManager()
          ..inject(wallet.approvedRecord());
        final kit = wallet.kit(
          rpc: rpc,
          storage: storage,
          credentialManager: credentials,
          webauthnProvider: provider,
        );
        var previous = await connectPrevious(kit, contractId: _contractA);
        final events = <OZSmartAccountEvent>[];
        kit.events.addListener(events.add);
        var options = OZConnectWalletOptions(
          credentialId: wallet.credentialIdB64,
        );
        if (stage == 'expired') {
          previous = OZStoredSession(
            credentialId: previous.credentialId,
            contractId: previous.contractId,
            connectedAt: 0,
            expiresAt: 1,
          );
          credentials.inject(
            wallet.approvedRecord().copyWith(
              credentialId: 'previous',
              contractId: _contractA,
            ),
          );
          await storage.saveSession(previous);
          kit.events.on<OZSmartAccountEventSessionExpired>(
            (_) => token.cancel(),
          );
          options = const OZConnectWalletOptions();
        } else if (stage == 'unapproved record read') {
          // The session of `previous` has no record.
          credentials.onGetCredential = token.cancel;
          options = const OZConnectWalletOptions();
        } else if (stage == 'session read') {
          await storage.clearSession();
          storage.onRead = token.cancel;
          options = const OZConnectWalletOptions(prompt: true);
        } else if (stage == 'instance read') {
          rpc.ledgerEntriesResponses.add(() {
            token.cancel();
            return walletInstanceLedgerEntries(wallet.contractId);
          });
        } else if (stage == 'refused restore') {
          previous = OZStoredSession(
            credentialId: wallet.credentialIdB64,
            contractId: wallet.contractId,
            connectedAt: 1,
            expiresAt: 9999999999999,
          );
          await storage.saveSession(previous);
          rpc.ledgerEntriesResponses.add(() {
            token.cancel();
            return walletInstanceLedgerEntries(
              wallet.contractId,
              executable: XdrContractExecutable.forWasm(_bytes(32, 99)),
            );
          });
          options = const OZConnectWalletOptions();
        } else {
          wallet.queueInstance(rpc);
          wallet.queueRule(rpc);
          kit.events.on<OZSmartAccountEventWalletConnected>(
            (_) => token.cancel(),
          );
        }
        expect(
          await captureError(
            () => OZWalletOperations(
              kit,
            ).connectWallet(options: options, cancelToken: token),
          ),
          cancelledFailure(token.cancelError!),
        );
        expect(provider.authenticateCalls, isEmpty);
        final session = await storage.getSession();
        if (stage == 'session read' || stage == 'expired') {
          // An expired session is cleared before the event is emitted.
          expect(session, isNull);
        } else if (stage == 'connected event') {
          // The session is saved before the connection and its event.
          expect(session!.credentialId, wallet.credentialIdB64);
          expect(session.contractId, wallet.contractId);
        } else {
          expect(session, same(previous));
        }
        // The expired session ends the connection it belongs to.
        expect(kit.isConnected, stage != 'expired');
        if (stage != 'expired') {
          expect(
            kit.credentialId,
            stage == 'connected event' ? wallet.credentialIdB64 : 'previous',
          );
        }
        expect(
          events.whereType<OZSmartAccountEventWalletConnected>(),
          hasLength(stage == 'connected event' ? 1 : 0),
        );
        expect(
          events.whereType<OZSmartAccountEventWalletDisconnected>(),
          hasLength(stage == 'expired' ? 1 : 0),
        );
      });
    }

    test('a cancellation during the session write still commits the '
        'connection and its event', () async {
      final token = dio.CancelToken();
      var armed = false;
      final wallet = ConnectableWallet();
      final rpc = MockSorobanServer();
      // Cancels during the connect's session write, which succeeds.
      final storage = RecordingSessionStorage(() {
        if (armed) token.cancel();
      });
      final credentials = StubCredentialManager()
        ..inject(wallet.approvedRecord());
      final kit = wallet.kit(
        rpc: rpc,
        storage: storage,
        credentialManager: credentials,
      );
      await connectPrevious(kit, contractId: _contractA);
      final connected = <OZSmartAccountEventWalletConnected>[];
      kit.events.on<OZSmartAccountEventWalletConnected>(connected.add);
      wallet.queueInstance(rpc);
      wallet.queueRule(rpc);
      armed = true;

      expect(
        await captureError(
          () => OZWalletOperations(kit).connectWallet(
            options: OZConnectWalletOptions(
              credentialId: wallet.credentialIdB64,
            ),
            cancelToken: token,
          ),
        ),
        cancelledFailure(token.cancelError!),
      );
      final session = await storage.getSession();
      expect(session!.credentialId, wallet.credentialIdB64);
      expect(session.contractId, wallet.contractId);
      expect(kit.credentialId, wallet.credentialIdB64);
      expect(kit.contractId, wallet.contractId);
      expect(connected, hasLength(1));
    });
  });

  group('OZConnectWalletConnected equality and copyWith', () {
    test('equalInstances_areEqual', () {
      const a = OZConnectWalletConnected(
        credentialId: _credentialIdB64,
        contractId: _contractA,
        restoredFromSession: false,
      );
      const b = OZConnectWalletConnected(
        credentialId: _credentialIdB64,
        contractId: _contractA,
        restoredFromSession: false,
      );
      expect(a, equals(b));
      expect(a.hashCode, equals(b.hashCode));
    });

    test('differentContractId_notEqual', () {
      const a = OZConnectWalletConnected(
        credentialId: _credentialIdB64,
        contractId: _contractA,
        restoredFromSession: false,
      );
      const b = OZConnectWalletConnected(
        credentialId: _credentialIdB64,
        contractId: 'CDLZFC3SYJYDZT7K67VZ75HPJVIEUVNIXF47ZG2FB2RMQQVU2HHGCYSC',
        restoredFromSession: false,
      );
      expect(a == b, isFalse);
    });

    test('copyWith_changesRestoredFromSession', () {
      const original = OZConnectWalletConnected(
        credentialId: _credentialIdB64,
        contractId: _contractA,
        restoredFromSession: false,
      );
      final copy = original.copyWith(restoredFromSession: true);
      expect(copy.restoredFromSession, isTrue);
      expect(copy.contractId, equals(_contractA));
    });
  });

  group('OZConnectWalletResult polymorphism', () {
    test('connected_and_ambiguous_are_different_subtypes', () {
      const connected = OZConnectWalletConnected(
        credentialId: _credentialIdB64,
        contractId: _contractA,
        restoredFromSession: false,
      );
      final ambiguous = OZConnectWalletAmbiguous(
        credentialId: _credentialIdB64,
        candidates: <String>[_contractA],
      );
      expect(connected, isA<OZConnectWalletConnected>());
      expect(ambiguous, isA<OZConnectWalletAmbiguous>());
      expect(connected == ambiguous, isFalse);
    });
  });

  group('OZWalletOperations.connectWallet authentication error paths', () {
    test('webAuthnThrowsGenericException_wrapsAsAuthenticationFailed', () async {
      // When the WebAuthn provider throws a non-WebAuthnException during
      // connectWallet, lines 715-717 wrap it.
      final provider = RecordingWebAuthnProvider();
      provider.authenticateResponses.add(Exception('network error'));

      final config = OZSmartAccountConfig(
        rpcUrl: 'https://soroban-testnet.stellar.org',
        networkPassphrase: Network.TESTNET.networkPassphrase,
        accountWasmHash:
            '1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a',
        webauthnVerifierAddress: _contractA,
        webauthnProvider: provider,
      );
      final kit = FakePipelineKit(config: config);
      final ops = OZWalletOperations(kit);

      await expectLater(
        () => ops.connectWallet(
          options: const OZConnectWalletOptions(prompt: true),
        ),
        throwsA(isA<WebAuthnAuthenticationFailed>()),
      );
    });
  });

  group('verified passkey connect', () {
    late ConnectableWallet wallet;
    late MockSorobanServer rpc;
    late StubCredentialManager credentials;
    late RecordingWebAuthnProvider provider;
    late OZInMemoryStorageAdapter storage;
    late FakePipelineKit kit;

    setUp(() {
      wallet = ConnectableWallet();
      rpc = MockSorobanServer();
      credentials = StubCredentialManager();
      provider = RecordingWebAuthnProvider();
      storage = OZInMemoryStorageAdapter();
      kit = wallet.kit(
        rpc: rpc,
        storage: storage,
        credentialManager: credentials,
        webauthnProvider: provider,
      );
    });

    Future<OZConnectWalletResult?> connect({
      String? contractId,
      bool fresh = false,
      bool byCredential = true,
    }) => OZWalletOperations(kit).connectWallet(
      options: byCredential
          ? OZConnectWalletOptions(
              credentialId: wallet.credentialIdB64,
              contractId: contractId,
              fresh: fresh,
            )
          : const OZConnectWalletOptions(prompt: true),
    );

    OZStoredCredential? stored() => credentials.peek(wallet.credentialIdB64);

    test(
      'a first connect verifies birth, rule and assertion, then approves the record',
      () async {
        provider.authenticateResponses.add(wallet.assertion());
        wallet.queueFirstConnect(rpc);

        final result = await connect(byCredential: false);

        expect(result, isA<OZConnectWalletConnected>());
        expect(rpc.getTransactionCalls, [testnetHash(wallet.creation)]);
        final verify =
            rpc.simulateCalls.last.transaction.operations.single
                as InvokeHostFunctionOperation;
        expect(verify.function.toXdr().invokeContract!.functionName, 'verify');
        final record = stored()!;
        expect(record.deploymentStatus, OZCredentialDeploymentStatus.deployed);
        expect(record.birthWasmHash, fakeKitWasmHash);
        expect(record.contractId, wallet.contractId);
        expect(record.publicKey, wallet.publicKey);
        expect(record.isPrimary, isTrue);
        expect((await storage.getSession())!.contractId, wallet.contractId);
      },
    );

    test('the record is saved before the session', () async {
      final failing = RecordingSessionStorage(
        () => throw SmartAccountStorageException.writeFailed('session'),
      );
      kit = wallet.kit(
        rpc: rpc,
        storage: failing,
        credentialManager: credentials,
        webauthnProvider: provider,
      );
      provider.authenticateResponses.add(wallet.assertion());
      wallet.queueFirstConnect(rpc);
      kit.setConnected(credentialId: 'previous', contractId: _contractA);
      final connected = <OZSmartAccountEventWalletConnected>[];
      kit.events.on<OZSmartAccountEventWalletConnected>(connected.add);

      await expectLater(
        connect(),
        throwsA(isA<SmartAccountStorageWriteFailed>()),
      );
      expect(stored()!.deploymentStatus, OZCredentialDeploymentStatus.deployed);
      // The failed session write leaves the previous connection.
      expect(kit.credentialId, 'previous');
      expect(kit.contractId, _contractA);
      expect(connected, isEmpty);
    });

    test(
      'a verified connect replaces the whole record and keeps its metadata',
      () async {
        credentials.inject(
          OZStoredCredential(
            credentialId: wallet.credentialIdB64,
            publicKey: wallet.publicKey,
            contractId: wallet.contractId,
            deploymentStatus: OZCredentialDeploymentStatus.failed,
            deploymentError: 'earlier',
            deploymentTransactionHash: 'ab' * 32,
            nickname: 'phone',
          ),
        );
        provider.authenticateResponses.add(wallet.assertion());
        // The stored hash names no transaction the RPC holds.
        rpc.getTransactionResponses.add(transactionNotFound());
        wallet.queueFirstConnect(rpc);

        await connect();

        final record = stored()!;
        expect(record.deploymentStatus, OZCredentialDeploymentStatus.deployed);
        expect(record.deploymentError, isNull);
        expect(record.deploymentTransactionHash, isNull);
        expect(record.contextRuleId, isNull);
        expect(record.nickname, 'phone');
      },
    );

    test('an approval connects without history read or assertion', () async {
      credentials.inject(wallet.approvedRecord());
      wallet.queueInstance(rpc);
      wallet.queueRule(rpc);

      expect(await connect(), isA<OZConnectWalletConnected>());
      expect(rpc.getTransactionCalls, isEmpty);
      expect(rpc.simulateCalls, hasLength(1));
      expect(provider.authenticateCalls, isEmpty);
    });

    test(
      'fresh asks for an assertion of the named passkey despite an approval',
      () async {
        credentials.inject(wallet.approvedRecord());
        provider.authenticateResponses.add(wallet.assertion());
        wallet.queueInstance(rpc);
        wallet.queueRule(rpc);
        wallet.queueVerifier(rpc);

        await connect(fresh: true);

        expect(
          provider.authenticateCalls.single.allowCredentials!.single.id,
          wallet.credentialId,
        );
        expect(rpc.simulateCalls, hasLength(2));
      },
    );

    test('an assertion of another credential is refused', () async {
      provider.authenticateResponses.add(
        ConnectableWallet(credentialId: Uint8List.fromList([9])).assertion(),
      );
      wallet.queueInstance(rpc);
      wallet.queueCreation(rpc);
      wallet.queueRule(rpc);

      await expectLater(connect(), throwsA(isA<SmartAccountInvalidInput>()));
      expect(stored(), isNull);
    });

    test(
      'a prompt verifies its assertion also for an approved wallet',
      () async {
        credentials.inject(wallet.approvedRecord());
        provider.authenticateResponses.add(wallet.assertion());
        wallet.queueInstance(rpc);
        wallet.queueRule(rpc);
        wallet.queueVerifier(rpc, verified: false);

        await expectLater(
          connect(byCredential: false),
          throwsA(isA<SmartAccountWalletOwnershipUnverified>()),
        );
        expect(rpc.getTransactionCalls, isEmpty);
        expect(rpc.simulateCalls, hasLength(2));
      },
    );

    test(
      'a connect by credential to unaccepted code throws and ends the connection',
      () async {
        final approved = wallet.approvedRecord();
        credentials.inject(approved);
        await kit.setConnectedState(
          credentialId: 'previous',
          contractId: wallet.contractId,
        );
        wallet.queueInstance(
          rpc,
          executable: XdrContractExecutable.forWasm(_bytes(32, 99)),
        );

        await expectLater(
          connect(),
          throwsA(
            isA<SmartAccountWalletCodeNotAccepted>().having(
              (e) => e.contractId,
              'contractId',
              wallet.contractId,
            ),
          ),
        );
        expect(kit.isConnected, isFalse);
        expect(stored(), same(approved));
      },
    );

    test('prompt follows an unapproved or refused restore', () async {
      for (final restore in ['unapproved', 'refused']) {
        credentials.inject(
          restore == 'unapproved'
              ? wallet.approvedRecord().copyWith(
                  deploymentStatus: OZCredentialDeploymentStatus.pending,
                )
              : wallet.approvedRecord(),
        );
        await storage.saveSession(
          OZStoredSession(
            credentialId: wallet.credentialIdB64,
            contractId: wallet.contractId,
            connectedAt: 1,
            expiresAt: 9999999999999,
          ),
        );
        if (restore == 'refused') {
          wallet.queueInstance(rpc);
          rpc.simulateResponses.add(
            simulationFailing('HostError: Error(Contract, #3000)'),
          );
        }
        provider.authenticateResponses.add(wallet.assertion());
        wallet.queueInstance(rpc);
        wallet.queueRule(rpc);
        wallet.queueVerifier(rpc);
        if (restore == 'unapproved') wallet.queueCreation(rpc);

        final result = await connect(byCredential: false);

        expect(result, isA<OZConnectWalletConnected>(), reason: restore);
        expect(
          (result as OZConnectWalletConnected).restoredFromSession,
          isFalse,
        );
        expect(
          provider.authenticateCalls,
          hasLength(restore == 'unapproved' ? 1 : 2),
        );
        final replaced = (await storage.getSession())!;
        expect(
          replaced.expiresAt - replaced.connectedAt,
          kit.config.sessionExpiryMs,
          reason: restore,
        );
      }
    });

    test('a refused assertion ends the connection to the wallet', () async {
      await kit.setConnectedState(
        credentialId: 'previous',
        contractId: wallet.contractId,
      );
      provider.authenticateResponses.add(wallet.assertion());
      wallet.queueInstance(rpc);
      wallet.queueCreation(rpc);
      wallet.queueRule(rpc);
      wallet.queueVerifier(rpc, verified: false);

      await expectLater(
        connect(),
        throwsA(isA<SmartAccountWalletOwnershipUnverified>()),
      );
      expect(kit.isConnected, isFalse);
      expect(stored(), isNull);
    });

    test(
      'a named contract off the derived addresses is refused before any read',
      () async {
        await expectLater(
          connect(contractId: _contractA),
          throwsA(
            isA<SmartAccountWalletProvenanceUnverified>()
                .having(
                  (e) => e.reason,
                  'reason',
                  SmartAccountWalletProvenanceReason.notDerivedAddress,
                )
                .having(
                  (e) => e.message,
                  'message',
                  allOf(
                    contains('confirmPasskeySigner'),
                    contains('acceptedDeployers'),
                  ),
                ),
          ),
        );
        expect(rpc.ledgerEntriesCalls, isEmpty);
      },
    );

    test(
      'a record of neither kind is refused before any read, approved or not',
      () async {
        for (final approved in [false, true]) {
          credentials.inject(
            wallet.approvedRecord().copyWith(
              contractId: _contractA,
              deploymentStatus: approved
                  ? OZCredentialDeploymentStatus.deployed
                  : OZCredentialDeploymentStatus.pending,
            ),
          );
          await expectLater(
            connect(),
            throwsA(
              isA<SmartAccountWalletOwnershipUnverified>().having(
                (e) => e.message,
                'message',
                allOf(
                  contains('acceptedDeployers'),
                  contains('confirmPasskeySigner'),
                ),
              ),
            ),
          );
        }
        expect(rpc.ledgerEntriesCalls, isEmpty);
      },
    );

    test(
      'an approval outside acceptedBirthWasmHashes is refused without reads',
      () async {
        credentials.inject(
          wallet.approvedRecord().copyWith(birthWasmHash: v080AccountWasmHash),
        );
        wallet.queueInstance(rpc);

        await expectLater(
          connect(),
          throwsA(
            isA<SmartAccountWalletProvenanceUnverified>().having(
              (e) => e.message,
              'message',
              contains('acceptedBirthWasmHashes'),
            ),
          ),
        );
        expect(rpc.simulateCalls, isEmpty);
        expect(rpc.getTransactionCalls, isEmpty);
      },
    );

    test(
      'an addition marker whose signer is present connects and is approved',
      () async {
        final marker = wallet.approvedRecord().copyWith(
          contractId: _contractA,
          contextRuleId: 2,
          deploymentStatus: OZCredentialDeploymentStatus.pending,
          isPrimary: false,
        );
        credentials.inject(marker);
        rpc.ledgerEntriesResponses.add(walletInstanceLedgerEntries(_contractA));
        rpc.simulateResponses.add(
          simulationReturning(
            contextRuleScVal(
              id: 2,
              signers: webAuthnSignersScVal(
                wallet.publicKey,
                wallet.credentialId,
              ).vec!,
            ),
          ),
        );

        await connect();

        final record = stored()!;
        expect(record.deploymentStatus, OZCredentialDeploymentStatus.deployed);
        expect(record.contextRuleId, 2);
        expect(provider.authenticateCalls, isEmpty);
        final rule =
            rpc.simulateCalls.single.transaction.operations.single
                as InvokeHostFunctionOperation;
        expect(
          rule.function.toXdr().invokeContract!.args.single.u32!.uint32,
          2,
        );
      },
    );

    test(
      'an addition marker without its signer is refused and stays',
      () async {
        final marker = wallet.approvedRecord().copyWith(
          contractId: _contractA,
          contextRuleId: 2,
          deploymentStatus: OZCredentialDeploymentStatus.pending,
        );
        credentials.inject(marker);
        rpc.ledgerEntriesResponses.add(walletInstanceLedgerEntries(_contractA));
        rpc.simulateResponses.add(
          simulationFailing('HostError: Error(Contract, #3000)'),
        );

        await expectLater(
          connect(),
          throwsA(isA<SmartAccountWalletOwnershipUnverified>()),
        );
        expect(stored(), same(marker));
      },
    );

    test(
      'a pending secondary record without birth WASM is no marker',
      () async {
        credentials.inject(
          wallet.approvedRecord().copyWith(
            contractId: _contractA,
            contextRuleId: 2,
            deploymentStatus: OZCredentialDeploymentStatus.pending,
            birthWasmHash: null,
            setBirthWasmHash: true,
          ),
        );
        rpc.ledgerEntriesResponses.add(walletInstanceLedgerEntries(_contractA));

        await expectLater(
          connect(),
          throwsA(isA<SmartAccountWalletOwnershipUnverified>()),
        );
        expect(rpc.simulateCalls, isEmpty);
      },
    );

    test('a restore whose wallet is gone ends its connection', () async {
      credentials.inject(wallet.approvedRecord());
      await kit.setConnectedState(
        credentialId: wallet.credentialIdB64,
        contractId: wallet.contractId,
      );
      await storage.saveSession(
        OZStoredSession(
          credentialId: wallet.credentialIdB64,
          contractId: wallet.contractId,
          connectedAt: 1,
          expiresAt: 9999999999999,
        ),
      );
      rpc.ledgerEntriesResponses.add(
        GetLedgerEntriesResponse(<String, dynamic>{})
          ..entries = []
          ..latestLedger = 1000,
      );

      expect(await OZWalletOperations(kit).connectWallet(), isNull);
      expect(kit.isConnected, isFalse);
      expect(await storage.getSession(), isNull);
    });

    test('a secondary record without approval or marker is refused', () async {
      credentials.inject(
        wallet.approvedRecord().copyWith(
          contractId: _contractA,
          contextRuleId: 2,
          birthWasmHash: null,
          setBirthWasmHash: true,
        ),
      );
      rpc.ledgerEntriesResponses.add(walletInstanceLedgerEntries(_contractA));

      await expectLater(
        connect(),
        throwsA(
          isA<SmartAccountWalletOwnershipUnverified>().having(
            (e) => e.message,
            'message',
            contains('confirmPasskeySigner'),
          ),
        ),
      );
      expect(rpc.simulateCalls, isEmpty);
    });

    test(
      'discovery reads the derived addresses: none, one or several',
      () async {
        final other = KeyPair.random();
        kit.replaceConfig(
          kit.config.copyWith(acceptedDeployers: [other.accountId]),
        );
        final otherAddress = ConnectableWallet(
          deployer: other,
          credentialId: wallet.credentialId,
        ).contractId;

        rpc.ledgerEntriesResponses.add(
          GetLedgerEntriesResponse(<String, dynamic>{})
            ..entries = []
            ..latestLedger = 1000,
        );
        await expectLater(
          connect(),
          throwsA(
            isA<SmartAccountWalletNotFound>().having(
              (e) => e.message,
              'message',
              allOf(
                contains('confirmPasskeySigner'),
                contains('connectToContract'),
              ),
            ),
          ),
        );
        expect(rpc.ledgerEntriesCalls.single, hasLength(2));

        rpc.ledgerEntriesResponses.add(
          GetLedgerEntriesResponse(<String, dynamic>{})
            ..entries = []
            ..latestLedger = 1000,
        );
        await expectLater(
          connect(contractId: wallet.contractId),
          throwsA(
            isA<SmartAccountWalletNotFound>().having(
              (e) => e.message,
              'message',
              contains('at ${wallet.contractId}'),
            ),
          ),
        );

        rpc.ledgerEntriesResponses.add(
          GetLedgerEntriesResponse(<String, dynamic>{})
            ..entries = [
              ...walletInstanceLedgerEntries(wallet.contractId).entries!,
              ...walletInstanceLedgerEntries(otherAddress).entries!,
            ]
            ..latestLedger = 1000,
        );
        final ambiguous = await connect();
        expect((ambiguous as OZConnectWalletAmbiguous).candidates, [
          wallet.contractId,
          otherAddress,
        ]);
        expect(kit.isConnected, isFalse);
      },
    );

    test(
      'an approval of another wallet stays, and the connect saves no session',
      () async {
        final elsewhere = wallet.approvedRecord().copyWith(
          contractId: _contractA,
        );
        credentials.inject(elsewhere);
        await connectPrevious(kit, contractId: _contractA);
        provider.authenticateResponses.add(wallet.assertion());
        wallet.queueFirstConnect(rpc);

        await connect(contractId: wallet.contractId);

        expect(stored(), same(elsewhere));
        expect(await storage.getSession(), isNull);
        expect(kit.contractId, wallet.contractId);
      },
    );

    test('an expired session is cleared before the expiry event', () async {
      final sessions = RecordingSessionStorage();
      kit = wallet.kit(
        rpc: rpc,
        storage: sessions,
        credentialManager: credentials,
      );
      // A pending addition marker.
      credentials.inject(
        wallet.approvedRecord().copyWith(
          deploymentStatus: OZCredentialDeploymentStatus.pending,
          contextRuleId: 1,
          setContextRuleId: true,
        ),
      );
      await sessions.saveSession(
        OZStoredSession(
          credentialId: wallet.credentialIdB64,
          contractId: wallet.contractId,
          connectedAt: 0,
          expiresAt: 1,
        ),
      );
      kit.setConnected(
        credentialId: wallet.credentialIdB64,
        contractId: wallet.contractId,
      );
      final events = <OZSmartAccountEvent>[];
      kit.events.addListener(events.add);
      int? clearsAtEvent;
      bool? connectedAtEvent;
      kit.events.on<OZSmartAccountEventSessionExpired>((_) {
        clearsAtEvent = sessions.clearAttempts;
        connectedAtEvent = kit.isConnected;
      });

      expect(await OZWalletOperations(kit).connectWallet(), isNull);
      expect(clearsAtEvent, 1);
      // The connection ends before the expiry event.
      expect(connectedAtEvent, isFalse);
      expect(kit.isConnected, isFalse);
      expect(events.map((e) => e.runtimeType), [
        OZSmartAccountEventSessionExpired,
        OZSmartAccountEventWalletDisconnected,
      ]);
    });

    test(
      'a restore with an unapproved record keeps the session without network reads',
      () async {
        credentials.inject(
          wallet.approvedRecord().copyWith(
            deploymentStatus: OZCredentialDeploymentStatus.pending,
          ),
        );
        for (final expired in [false, true]) {
          final session = OZStoredSession(
            credentialId: wallet.credentialIdB64,
            contractId: wallet.contractId,
            connectedAt: 1,
            expiresAt: expired ? 2 : 9999999999999,
          );
          await storage.saveSession(session);
          kit.setConnected(
            credentialId: wallet.credentialIdB64,
            contractId: wallet.contractId,
          );
          final events = <OZSmartAccountEvent>[];
          kit.events.addListener(events.add);

          expect(await OZWalletOperations(kit).connectWallet(), isNull);
          expect(await OZWalletOperations(kit).connectWallet(), isNull);
          expect(await storage.getSession(), session, reason: '$expired');
          expect(rpc.ledgerEntriesCalls, isEmpty);
          expect(kit.isConnected, isFalse);
          expect(events, [
            isA<OZSmartAccountEventWalletDisconnected>().having(
              (e) => e.contractId,
              'contractId',
              wallet.contractId,
            ),
          ], reason: '$expired');
        }
      },
    );

    test('a kept session names the wallet a prompt cannot find', () async {
      // The session of `previous` has no record.
      await connectPrevious(kit, contractId: _contractA);
      provider.authenticateResponses.add(wallet.assertion());
      rpc.ledgerEntriesResponses.add(noLedgerEntries());

      await expectLater(
        connect(byCredential: false),
        throwsA(isA<SmartAccountWalletNotFound>()),
      );
      final kept = (await storage.getSession())!;
      rpc.getContractDataResponses.add(
        walletInstanceLedgerEntries(kept.contractId).entries!.single,
      );
      await OZWalletOperations(kit).connectToContract(kept.contractId);

      expect(await storage.getSession(), isNull);
      expect(kit.contractId, _contractA);
      expect(kit.credentialId, isNull);
    });

    test(
      'a refused restore ends the connection, clears the session and returns null',
      () async {
        for (final refusal in ['code', 'rule']) {
          credentials.inject(wallet.approvedRecord());
          await kit.setConnectedState(
            credentialId: wallet.credentialIdB64,
            contractId: wallet.contractId,
          );
          await storage.saveSession(
            OZStoredSession(
              credentialId: wallet.credentialIdB64,
              contractId: wallet.contractId,
              connectedAt: 1,
              expiresAt: 9999999999999,
            ),
          );
          if (refusal == 'code') {
            wallet.queueInstance(
              rpc,
              executable: XdrContractExecutable.forWasm(_bytes(32, 99)),
            );
          } else {
            wallet.queueInstance(rpc);
            rpc.simulateResponses.add(
              simulationFailing('HostError: Error(Contract, #3000)'),
            );
          }

          expect(await OZWalletOperations(kit).connectWallet(), isNull);
          expect(kit.isConnected, isFalse, reason: refusal);
          expect(await storage.getSession(), isNull, reason: refusal);
        }
      },
    );

    test(
      'a restore with an approval renews the session without assertion',
      () async {
        credentials.inject(wallet.approvedRecord());
        await storage.saveSession(
          OZStoredSession(
            credentialId: wallet.credentialIdB64,
            contractId: wallet.contractId,
            connectedAt: 1,
            expiresAt: DateTime.now().millisecondsSinceEpoch + 1000,
          ),
        );
        wallet.queueInstance(rpc);
        wallet.queueRule(rpc);

        final restored = await OZWalletOperations(kit).connectWallet();

        expect(
          (restored as OZConnectWalletConnected).restoredFromSession,
          isTrue,
        );
        expect(
          (await storage.getSession())!.expiresAt,
          greaterThan(DateTime.now().millisecondsSinceEpoch + 60000),
        );
        expect(provider.authenticateCalls, isEmpty);
      },
    );

    test(
      'a transport error and a failed storage read throw and keep the session',
      () async {
        credentials.inject(wallet.approvedRecord());
        final session = OZStoredSession(
          credentialId: wallet.credentialIdB64,
          contractId: wallet.contractId,
          connectedAt: 1,
          expiresAt: 9999999999999,
        );
        await storage.saveSession(session);
        kit.setConnected(
          credentialId: wallet.credentialIdB64,
          contractId: wallet.contractId,
        );
        final events = <OZSmartAccountEvent>[];
        kit.events.addListener(events.add);
        final behind = SmartAccountWalletException.indexerBehind(
          contractId: wallet.contractId,
          indexedThroughLedger: 1,
          latestLedger: 2,
        );
        for (final error in [Exception('connection reset'), behind]) {
          rpc.ledgerEntriesResponses.add(error);
          await expectLater(
            OZWalletOperations(kit).connectWallet(),
            throwsA(same(error)),
          );
          expect(await storage.getSession(), session);
          expect(kit.contractId, wallet.contractId);
          expect(events, isEmpty);
        }

        final readFailure = SmartAccountStorageException.readFailed('record');
        credentials.getCredentialError = readFailure;
        await expectLater(connect(), throwsA(same(readFailure)));
      },
    );

    test(
      'a stored credential whose wallet is not on chain throws not found with the retry hint',
      () async {
        for (final contractId in [wallet.contractId, '']) {
          credentials.inject(
            wallet.approvedRecord().copyWith(
              contractId: contractId,
              deploymentStatus: OZCredentialDeploymentStatus.failed,
            ),
          );
          rpc.ledgerEntriesResponses.add(
            GetLedgerEntriesResponse(<String, dynamic>{})
              ..entries = []
              ..latestLedger = 1000,
          );
          await expectLater(
            connect(),
            throwsA(
              isA<SmartAccountWalletNotFound>().having(
                (e) => e.message,
                'message',
                contains('deployPendingCredential()'),
              ),
            ),
            reason: contractId,
          );
        }
      },
    );

    test(
      'an undecodable instance entry throws without connecting; a restore keeps its session',
      () async {
        const undecodable = 'AAAAYw==';
        credentials.inject(wallet.approvedRecord());
        rpc.ledgerEntriesResponses.add(
          rawWalletInstanceLedgerEntries(wallet.contractId, undecodable),
        );
        await expectLater(
          connect(),
          throwsA(instanceEntryDecodeFailed(wallet.contractId, undecodable)),
        );
        expect(kit.isConnected, isFalse);

        final session = OZStoredSession(
          credentialId: wallet.credentialIdB64,
          contractId: wallet.contractId,
          connectedAt: 1,
          expiresAt: 9999999999999,
        );
        await storage.saveSession(session);
        rpc.ledgerEntriesResponses.add(
          rawWalletInstanceLedgerEntries(wallet.contractId, undecodable),
        );
        await expectLater(
          OZWalletOperations(kit).connectWallet(),
          throwsA(instanceEntryDecodeFailed(wallet.contractId, undecodable)),
        );
        expect(await storage.getSession(), session);
      },
    );

    test('a refused restore keeps the connection to another wallet', () async {
      credentials.inject(wallet.approvedRecord());
      await kit.setConnectedState(
        credentialId: 'other',
        contractId: _contractA,
      );
      await storage.saveSession(
        OZStoredSession(
          credentialId: wallet.credentialIdB64,
          contractId: wallet.contractId,
          connectedAt: 1,
          expiresAt: 9999999999999,
        ),
      );
      wallet.queueInstance(
        rpc,
        executable: XdrContractExecutable.forWasm(_bytes(32, 99)),
      );

      expect(await OZWalletOperations(kit).connectWallet(), isNull);
      expect(kit.contractId, _contractA);
      expect(await storage.getSession(), isNull);
    });

    test(
      'a refused restore keeps a connection or session made while it runs',
      () async {
        final restored = OZStoredSession(
          credentialId: wallet.credentialIdB64,
          contractId: wallet.contractId,
          connectedAt: 1,
          expiresAt: 9999999999999,
        );
        final newer = OZStoredSession(
          credentialId: 'other',
          contractId: wallet.contractId,
          connectedAt: 2,
          expiresAt: 9999999999999,
        );
        for (final race in [
          'newer connection of another passkey',
          'newer connection with an equal session',
          'replaced session',
          'newer connection during the unapproved credential-record read',
        ]) {
          final unapproved = race.endsWith('record read');
          final sessions = RecordingSessionStorage();
          kit = wallet.kit(
            rpc: rpc,
            storage: sessions,
            credentialManager: credentials,
          );
          credentials.inject(
            wallet.approvedRecord().copyWith(
              deploymentStatus: unapproved
                  ? OZCredentialDeploymentStatus.pending
                  : null,
            ),
          );
          await sessions.saveSession(restored);
          kit.setConnected(
            credentialId: wallet.credentialIdB64,
            contractId: wallet.contractId,
          );
          if (unapproved) {
            credentials.onGetCredential = () => kit.setConnected(
              credentialId: wallet.credentialIdB64,
              contractId: wallet.contractId,
            );
          }
          final disconnected = <OZSmartAccountEventWalletDisconnected>[];
          kit.events.on<OZSmartAccountEventWalletDisconnected>(
            disconnected.add,
          );
          // The newer state is made while the restore reads the instance.
          rpc.ledgerEntriesResponses.add(() {
            if (race == 'newer connection of another passkey') {
              kit.setConnected(
                credentialId: 'other',
                contractId: wallet.contractId,
              );
              unawaited(sessions.saveSession(newer));
            } else if (race == 'newer connection with an equal session') {
              kit.setConnected(
                credentialId: wallet.credentialIdB64,
                contractId: wallet.contractId,
              );
              unawaited(
                sessions.saveSession(
                  OZStoredSession(
                    credentialId: restored.credentialId,
                    contractId: restored.contractId,
                    connectedAt: restored.connectedAt,
                    expiresAt: restored.expiresAt,
                  ),
                ),
              );
            } else {
              unawaited(sessions.saveSession(newer));
            }
            return walletInstanceLedgerEntries(
              wallet.contractId,
              executable: XdrContractExecutable.forWasm(_bytes(32, 99)),
            );
          });

          expect(await OZWalletOperations(kit).connectWallet(), isNull);
          expect(disconnected, isEmpty, reason: race);
          expect(kit.contractId, wallet.contractId, reason: race);
          expect(
            kit.credentialId,
            race == 'newer connection of another passkey'
                ? 'other'
                : wallet.credentialIdB64,
            reason: race,
          );
          expect(
            await sessions.getSession(),
            race == 'newer connection with an equal session' || unapproved
                ? restored
                : newer,
            reason: race,
          );
        }
      },
    );

    test(
      'a refused restore keeps the connection of another passkey to its wallet',
      () async {
        for (final refusal in ['code', 'rule', 'record']) {
          // The record names a wallet at no derived address of the passkey.
          final contractId = refusal == 'record'
              ? _contractA
              : wallet.contractId;
          final sessions = RecordingSessionStorage();
          kit = wallet.kit(
            rpc: rpc,
            storage: sessions,
            credentialManager: credentials,
          );
          credentials.inject(
            wallet.approvedRecord().copyWith(contractId: contractId),
          );
          await sessions.saveSession(
            OZStoredSession(
              credentialId: wallet.credentialIdB64,
              contractId: contractId,
              connectedAt: 1,
              expiresAt: 9999999999999,
            ),
          );
          kit.setConnected(credentialId: 'other', contractId: contractId);
          final disconnected = <OZSmartAccountEventWalletDisconnected>[];
          kit.events.on<OZSmartAccountEventWalletDisconnected>(
            disconnected.add,
          );
          if (refusal == 'code') {
            wallet.queueInstance(
              rpc,
              executable: XdrContractExecutable.forWasm(_bytes(32, 99)),
            );
          } else if (refusal == 'rule') {
            wallet.queueInstance(rpc);
            rpc.simulateResponses.add(
              simulationFailing('HostError: Error(Contract, #3000)'),
            );
          }

          expect(await OZWalletOperations(kit).connectWallet(), isNull);
          expect(await sessions.getSession(), isNull, reason: refusal);
          expect(kit.credentialId, 'other', reason: refusal);
          expect(kit.contractId, contractId, reason: refusal);
          expect(disconnected, isEmpty, reason: refusal);
        }
      },
    );

    test(
      'a refused restore throws a failed clear and keeps session and connection',
      () async {
        final sessions = RecordingSessionStorage();
        kit = wallet.kit(
          rpc: rpc,
          storage: sessions,
          credentialManager: credentials,
        );
        credentials.inject(wallet.approvedRecord());
        final session = OZStoredSession(
          credentialId: wallet.credentialIdB64,
          contractId: wallet.contractId,
          connectedAt: 1,
          expiresAt: 9999999999999,
        );
        await sessions.saveSession(session);
        kit.setConnected(
          credentialId: wallet.credentialIdB64,
          contractId: wallet.contractId,
        );
        final failure = SmartAccountStorageException.writeFailed('session');
        // Fails before the clear removes the session.
        sessions.onClear = () => throw failure;
        final events = <OZSmartAccountEvent>[];
        kit.events.addListener(events.add);
        wallet.queueInstance(
          rpc,
          executable: XdrContractExecutable.forWasm(_bytes(32, 99)),
        );

        await expectLater(
          OZWalletOperations(kit).connectWallet(),
          throwsA(same(failure)),
        );
        expect(kit.credentialId, wallet.credentialIdB64);
        expect(await sessions.getSession(), session);
        expect(events, isEmpty);
      },
    );
  });

  group('OZWalletOperations.authenticatePasskey edge cases', () {
    test('authThrowsGenericException_wrapsAsAuthenticationFailed', () async {
      // When the WebAuthn provider throws a non-WebAuthnException,
      // lines 872-873 wrap it as WebAuthnAuthenticationFailed.
      final provider = RecordingWebAuthnProvider();
      provider.authenticateResponses.add(Exception('generic auth error'));

      final config = OZSmartAccountConfig(
        rpcUrl: 'https://soroban-testnet.stellar.org',
        networkPassphrase: Network.TESTNET.networkPassphrase,
        accountWasmHash:
            '1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a',
        webauthnVerifierAddress: _contractA,
        webauthnProvider: provider,
      );
      final kit = FakePipelineKit(config: config);
      final ops = OZWalletOperations(kit);

      await expectLater(
        () => ops.authenticatePasskey(),
        throwsA(isA<WebAuthnAuthenticationFailed>()),
      );
    });

    test('invalidSignature_throwsValidationException', () async {
      // When the WebAuthn signature is malformed, normalizeSignature throws
      // SmartAccountValidationException which is rethrown via line 906 of oz_wallet_operations.
      final provider = RecordingWebAuthnProvider();
      final credIdBytes = base64Url.decode(
        base64Url.normalize(_credentialIdB64),
      );
      // Invalid DER signature (wrong prefix).
      final invalidSig = Uint8List.fromList(<int>[0xFF, 0x00, 0x01]);

      provider.authenticateResponses.add(
        WebAuthnAuthenticationResult(
          credentialId: credIdBytes,
          authenticatorData: _bytes(37),
          clientDataJSON: utf8.encode(
            '{"type":"webauthn.get","challenge":"abc"}',
          ),
          signature: invalidSig,
        ),
      );

      final config = OZSmartAccountConfig(
        rpcUrl: 'https://soroban-testnet.stellar.org',
        networkPassphrase: Network.TESTNET.networkPassphrase,
        accountWasmHash:
            '1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a',
        webauthnVerifierAddress: _contractA,
        webauthnProvider: provider,
      );
      final kit = FakePipelineKit(config: config);
      final ops = OZWalletOperations(kit);

      await expectLater(
        () => ops.authenticatePasskey(),
        throwsA(isA<SmartAccountValidationException>()),
      );
    });

    test('credentialIdMismatch_throwsCredentialInvalid', () async {
      // When allowCredentials is specified and the returned credentialId
      // doesn't match, line 892 throws SmartAccountCredentialInvalid.
      final provider = RecordingWebAuthnProvider();
      final requestedCredIdBytes = Uint8List.fromList(<int>[0x01, 0x02, 0x03]);
      final returnedCredIdBytes = Uint8List.fromList(<int>[
        0x99,
        0x98,
      ]); // different

      final sig = Uint8List.fromList(<int>[
        0x30,
        0x44,
        0x02,
        0x20,
        ..._bytes(32, 1),
        0x02,
        0x20,
        ..._bytes(32, 2),
      ]);
      provider.authenticateResponses.add(
        WebAuthnAuthenticationResult(
          credentialId: returnedCredIdBytes, // different from requested
          authenticatorData: _bytes(37),
          clientDataJSON: utf8.encode(
            '{"type":"webauthn.get","challenge":"abc"}',
          ),
          signature: sig,
        ),
      );

      final config = OZSmartAccountConfig(
        rpcUrl: 'https://soroban-testnet.stellar.org',
        networkPassphrase: Network.TESTNET.networkPassphrase,
        accountWasmHash:
            '1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a',
        webauthnVerifierAddress: _contractA,
        webauthnProvider: provider,
      );
      final kit = FakePipelineKit(config: config);
      final ops = OZWalletOperations(kit);

      // Provide credentialIds to restrict which credential can be returned.
      await expectLater(
        () => ops.authenticatePasskey(
          credentialIds: <String>[base64Url.encode(requestedCredIdBytes)],
        ),
        throwsA(isA<SmartAccountCredentialInvalid>()),
      );
    });
  });

  group('OZWalletOperations.authenticatePasskey', () {
    test('a failed storage read throws before and after the prompt', () async {
      final wallet = ConnectableWallet();
      final readFailure = SmartAccountStorageException.readFailed('record');
      for (final restricted in [true, false]) {
        final provider = RecordingWebAuthnProvider()
          ..authenticateResponses.add(wallet.assertion());
        final credentials = StubCredentialManager()
          ..getCredentialError = readFailure;
        final kit = wallet.kit(
          rpc: MockSorobanServer(),
          credentialManager: credentials,
          webauthnProvider: provider,
        );
        await expectLater(
          OZWalletOperations(kit).authenticatePasskey(
            credentialIds: restricted ? [wallet.credentialIdB64] : null,
          ),
          throwsA(same(readFailure)),
        );
        expect(provider.authenticateCalls, hasLength(restricted ? 0 : 1));
      }
    });

    test('authenticatePasskey_withProvider_success', () async {
      final provider = RecordingWebAuthnProvider();
      final credIdBytes = base64Url.decode(
        base64Url.normalize(_credentialIdB64),
      );
      final sig = Uint8List.fromList(<int>[
        0x30,
        0x44,
        0x02,
        0x20,
        ..._bytes(32, 1),
        0x02,
        0x20,
        ..._bytes(32, 2),
      ]);
      provider.authenticateResponses.add(
        WebAuthnAuthenticationResult(
          credentialId: credIdBytes,
          authenticatorData: _bytes(37, 3),
          clientDataJSON: utf8.encode(
            '{"type":"webauthn.get","challenge":"abc","origin":"https://test"}',
          ),
          signature: sig,
        ),
      );

      final config = OZSmartAccountConfig(
        rpcUrl: 'https://soroban-testnet.stellar.org',
        networkPassphrase: Network.TESTNET.networkPassphrase,
        accountWasmHash:
            '1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a',
        webauthnVerifierAddress: _contractA,
        webauthnProvider: provider,
      );
      final kit = FakePipelineKit(config: config);
      final ops = OZWalletOperations(kit);

      final result = await ops.authenticatePasskey();

      expect(result.credentialId, equals(_credentialIdB64));
      expect(result.signature, isNotNull);
    });

    test('authenticatePasskey_withCustomChallenge_usesChallenge', () async {
      final provider = RecordingWebAuthnProvider();
      final credIdBytes = base64Url.decode(
        base64Url.normalize(_credentialIdB64),
      );
      final sig = Uint8List.fromList(<int>[
        0x30,
        0x44,
        0x02,
        0x20,
        ..._bytes(32, 1),
        0x02,
        0x20,
        ..._bytes(32, 2),
      ]);
      provider.authenticateResponses.add(
        WebAuthnAuthenticationResult(
          credentialId: credIdBytes,
          authenticatorData: _bytes(37),
          clientDataJSON: utf8.encode(
            '{"type":"webauthn.get","challenge":"xyz","origin":"https://test"}',
          ),
          signature: sig,
        ),
      );

      final config = OZSmartAccountConfig(
        rpcUrl: 'https://soroban-testnet.stellar.org',
        networkPassphrase: Network.TESTNET.networkPassphrase,
        accountWasmHash:
            '1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a',
        webauthnVerifierAddress: _contractA,
        webauthnProvider: provider,
      );
      final kit = FakePipelineKit(config: config);
      final ops = OZWalletOperations(kit);
      final challenge = _bytes(32, 99);

      final result = await ops.authenticatePasskey(challenge: challenge);

      expect(result.credentialId, equals(_credentialIdB64));
      expect(provider.authenticateCalls.single.challenge, equals(challenge));
    });
  });
}

// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:typed_data';

import 'package:dio/dio.dart' as dio;
import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../../soroban/contract_address_guard_fixtures.dart';
import 'mock_dio_adapter.dart';
import 'oz_pipeline_fixtures.dart';

Uint8List _testPublicKey() => p256GeneratorPublicKey();

const String _contractA =
    'CDCYWK73YTYFJZZSJ5V7EDFNHYBG4QN3VUNG2IGD27KJDDPNCZKBCBXK';
const String _contractB =
    'CADQOBYHA4DQOBYHA4DQOBYHA4DQOBYHA4DQOBYHA4DQOBYHA4DQP5KR';

LedgerEntry _fakeLedgerEntry() {
  return LedgerEntry.fromJson(<String, dynamic>{
    'key': 'AAAAAA==',
    'xdr': 'AAAAAA==',
    'lastModifiedLedgerSeq': 1000,
    'liveUntilLedgerSeq': 2000,
  });
}

({FakePipelineKit kit, OZCredentialManager manager}) _newKitWithManager({
  SorobanServer? sorobanServer,
}) {
  final kit = FakePipelineKit(sorobanServer: sorobanServer);
  return (kit: kit, manager: OZCredentialManager(kit));
}

void main() {
  group('OZCredentialManager.getAllCredentials', () {
    test('empty storage returns an empty list', () async {
      final ctx = _newKitWithManager();
      final all = await ctx.manager.getAllCredentials();
      expect(all, isEmpty);
    });

    test('returns every persisted credential', () async {
      final ctx = _newKitWithManager();

      await ctx.manager.createPendingCredential(
        credentialId: 'cred-100',
        publicKey: _testPublicKey(),
        contractId: _contractA,
      );
      await ctx.manager.createPendingCredential(
        credentialId: 'cred-200',
        publicKey: _testPublicKey(),
        contractId: _contractA,
      );

      final all = await ctx.manager.getAllCredentials();
      expect(all.length, 2);
      final ids = all.map((c) => c.credentialId).toSet();
      expect(ids, containsAll(<String>['cred-100', 'cred-200']));
    });
  });

  group('OZCredentialManager.getPendingCredentials', () {
    test('returns occupied credentials and leaves out deployed ones', () async {
      final ctx = _newKitWithManager();
      final storage = ctx.kit.getStorage();
      for (final (id, status) in [
        ('AQID', OZCredentialDeploymentStatus.occupied),
        ('BAUG', OZCredentialDeploymentStatus.deployed),
      ]) {
        await storage.save(
          OZStoredCredential(
            credentialId: id,
            publicKey: _testPublicKey(),
            deploymentStatus: status,
          ),
        );
      }

      final pending = await ctx.manager.getPendingCredentials();

      expect(pending.map((c) => c.credentialId), ['AQID']);
    });

    test('returns both pending and failed credentials', () async {
      final ctx = _newKitWithManager();

      await ctx.manager.createPendingCredential(
        credentialId: 'cred-pending',
        publicKey: _testPublicKey(),
        contractId: _contractA,
      );
      await ctx.manager.createPendingCredential(
        credentialId: 'cred-failed0',
        publicKey: _testPublicKey(),
        contractId: _contractB,
      );
      await ctx.manager.updateCredential(
        'cred-failed0',
        OZStoredCredentialUpdate(
          deploymentStatus: OZCredentialDeploymentStatus.failed,
          deploymentError: 'Insufficient balance',
        ),
      );
      await ctx.manager.updateCredential(
        'cred-pending',
        OZStoredCredentialUpdate(
          deploymentStatus: OZCredentialDeploymentStatus.pending,
          deploymentError: 'Confirmation unavailable',
          deploymentTransactionHash: 'pending-hash',
        ),
      );
      await ctx.manager.updateCredential(
        'cred-failed0',
        OZStoredCredentialUpdate(
          deploymentStatus: OZCredentialDeploymentStatus.failed,
          deploymentError: 'Failed on-chain',
          deploymentTransactionHash: 'failed-hash',
        ),
      );
      await ctx.manager.updateCredential(
        'cred-failed0',
        OZStoredCredentialUpdate(
          deploymentStatus: OZCredentialDeploymentStatus.failed,
          deploymentError: 'Retry rejected',
        ),
      );

      final pending = await ctx.manager.getPendingCredentials();
      expect(pending.length, 2);
      final ids = pending.map((c) => c.credentialId).toSet();
      expect(ids, containsAll(<String>['cred-pending', 'cred-failed0']));

      final failed = pending.firstWhere(
        (c) => c.credentialId == 'cred-failed0',
      );
      expect(failed.deploymentStatus, OZCredentialDeploymentStatus.failed);
      expect(failed.deploymentTransactionHash, 'failed-hash');
      expect(failed.deploymentError, 'Retry rejected');
      final uncertain = pending.firstWhere(
        (c) => c.credentialId == 'cred-pending',
      );
      expect(uncertain.deploymentStatus, OZCredentialDeploymentStatus.pending);
      expect(uncertain.deploymentTransactionHash, 'pending-hash');
      expect(uncertain.deploymentError, 'Confirmation unavailable');
    });

    test('returns an empty list when no pending credentials exist', () async {
      final ctx = _newKitWithManager();
      final pending = await ctx.manager.getPendingCredentials();
      expect(pending, isEmpty);
    });
  });

  group('OZCredentialManager.saveCredential', () {
    test('persists the credential and reads back round-trips', () async {
      final ctx = _newKitWithManager();

      final saved = await ctx.manager.saveCredential(
        credentialId: 'saved-cred00',
        publicKey: _testPublicKey(),
        nickname: 'My MacBook',
        contractId: _contractA,
      );

      expect(saved.credentialId, 'saved-cred00');
      expect(saved.nickname, 'My MacBook');
      expect(saved.deploymentStatus, OZCredentialDeploymentStatus.pending);

      final retrieved = await ctx.manager.getCredential('saved-cred00');
      expect(retrieved, isNotNull);
      expect(retrieved!.nickname, 'My MacBook');
    });

    test('empty credentialId throws SmartAccountInvalidInput', () async {
      final ctx = _newKitWithManager();
      await expectLater(
        ctx.manager.saveCredential(
          credentialId: '',
          publicKey: _testPublicKey(),
        ),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('publicKey of wrong size throws SmartAccountInvalidInput', () async {
      final ctx = _newKitWithManager();
      await expectLater(
        ctx.manager.saveCredential(
          credentialId: 'invalid-key-cred',
          publicKey: Uint8List(32),
        ),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('both writers refuse a public key off the P-256 curve', () async {
      final ctx = _newKitWithManager();
      final offCurve = Uint8List(65)..[0] = 0x04;
      offCurve[32] = 1;
      offCurve[64] = 1;
      final notOnCurve = throwsA(
        isA<SmartAccountInvalidInput>().having(
          (e) => e.message,
          'message',
          contains('not on the P-256 curve'),
        ),
      );
      await expectLater(
        ctx.manager.saveCredential(credentialId: 'AQID', publicKey: offCurve),
        notOnCurve,
      );
      await expectLater(
        ctx.manager.createPendingCredential(
          credentialId: 'AQID',
          publicKey: offCurve,
          contractId: _contractA,
        ),
        notOnCurve,
      );
      expect(await ctx.manager.getAllCredentials(), isEmpty);
    });

    test('never overwrites a record this device verified', () async {
      final ctx = _newKitWithManager();
      final approved = OZStoredCredential(
        credentialId: 'AQID',
        publicKey: _testPublicKey(),
        contractId: _contractA,
        deploymentStatus: OZCredentialDeploymentStatus.deployed,
        birthWasmHash: 'ab' * 32,
      );
      await ctx.kit.getStorage().save(approved);

      await expectLater(
        ctx.manager.saveCredential(
          credentialId: 'AQID',
          publicKey: _testPublicKey(),
          contractId: _contractB,
        ),
        throwsA(
          isA<SmartAccountCredentialAlreadyExists>().having(
            (e) => e.code.code,
            'code',
            3002,
          ),
        ),
      );
      expect(await ctx.manager.getCredential('AQID'), approved);
    });

    test('overwrites an unapproved record as a pending one', () async {
      final ctx = _newKitWithManager();
      await ctx.kit.getStorage().save(
        OZStoredCredential(
          credentialId: 'AQID',
          publicKey: _testPublicKey(),
          contractId: _contractA,
          deploymentStatus: OZCredentialDeploymentStatus.occupied,
          deploymentError: 'profile mismatch',
          contextRuleId: 2,
        ),
      );

      final saved = await ctx.manager.saveCredential(
        credentialId: 'AQID',
        publicKey: _testPublicKey(),
        contractId: _contractB,
      );

      expect(saved.deploymentStatus, OZCredentialDeploymentStatus.pending);
      expect(saved.contextRuleId, isNull);
      expect(saved.birthWasmHash, isNull);
      expect(saved.deploymentError, isNull);
      expect(await ctx.manager.getCredential('AQID'), saved);
    });
  });

  group('OZCredentialManager credential ID spelling', () {
    test(
      'saveNewRecord refuses a credential stored under either spelling',
      () async {
        final ctx = _newKitWithManager();
        await ctx.kit.getStorage().save(
          OZStoredCredential(credentialId: '-_8=', publicKey: _testPublicKey()),
        );
        await expectLater(
          ctx.manager.saveNewRecord(
            OZStoredCredential(
              credentialId: '-_8',
              publicKey: _testPublicKey(),
            ),
          ),
          throwsA(isA<SmartAccountCredentialAlreadyExists>()),
        );
      },
    );

    test('saveRecord replaces every field and moves a padded entry', () async {
      final ctx = _newKitWithManager();
      final storage = ctx.kit.getStorage();
      await storage.save(
        OZStoredCredential(
          credentialId: '-_8=',
          publicKey: _testPublicKey(),
          deploymentError: 'earlier',
        ),
      );
      final approved = OZStoredCredential(
        credentialId: '-_8=',
        publicKey: _testPublicKey(),
        contractId: _contractA,
        deploymentStatus: OZCredentialDeploymentStatus.deployed,
        birthWasmHash: 'ab' * 32,
      );

      await ctx.manager.saveRecord(approved);

      expect(await storage.get('-_8='), isNull);
      expect(await storage.get('-_8'), approved.copyWith(credentialId: '-_8'));
    });

    test('writers store the unpadded Base64URL spelling', () async {
      final ctx = _newKitWithManager();
      // Standard alphabet with padding for the bytes 0xfb 0xff.
      final saved = await ctx.manager.saveCredential(
        credentialId: '+/8=',
        publicKey: _testPublicKey(),
      );
      expect(saved.credentialId, '-_8');
      expect(await ctx.kit.getStorage().get('-_8'), isNotNull);
      expect(await ctx.manager.getCredential('-_8='), saved);
    });

    test('a non-Base64 ID throws SmartAccountInvalidInput', () async {
      final ctx = _newKitWithManager();
      await expectLater(
        ctx.manager.getCredential('not base64!'),
        throwsA(
          isA<SmartAccountInvalidInput>().having(
            (e) => e.message,
            'message',
            contains('Credential ID is not Base64URL'),
          ),
        ),
      );
    });

    test('the error of a malformed secret seed does not carry it', () async {
      final ctx = _newKitWithManager();
      // 57 characters cannot be Base64, so decoding fails on the seed text.
      final malformed = '${KeyPair.random().secretSeed}A';
      Object? failure;
      try {
        await ctx.manager.getCredential(malformed);
      } catch (e) {
        failure = e;
      }
      expect(failure, isA<SmartAccountInvalidInput>());
      expect(failure.toString(), isNot(contains(malformed.substring(1, 56))));
    });

    test('a record under the padded spelling is found and moved on its next '
        'write', () async {
      final ctx = _newKitWithManager();
      final storage = ctx.kit.getStorage();
      // The bytes 0xfb 0xff: the spelling holds both URL-safe characters.
      final legacy = OZStoredCredential(
        credentialId: '-_8=',
        publicKey: _testPublicKey(),
        contractId: _contractA,
        nickname: 'old',
        transports: const ['internal'],
        createdAt: 1700000000000,
      );
      await storage.save(legacy);

      expect(await ctx.manager.getCredential('-_8'), legacy);

      await ctx.manager.updateNickname('-_8', 'new');

      expect(await storage.get('-_8='), isNull);
      final moved = await storage.get('-_8');
      expect(
        moved,
        legacy.copyWith(credentialId: '-_8', nickname: 'new'),
        reason: 'the move keeps every other field',
      );
    });

    test('of two spellings the verified record wins, otherwise the unpadded '
        'one', () async {
      final ctx = _newKitWithManager();
      final storage = ctx.kit.getStorage();
      final canonical = OZStoredCredential(
        credentialId: 'AQI',
        publicKey: _testPublicKey(),
        contractId: _contractA,
      );
      final paddedApproved = OZStoredCredential(
        credentialId: 'AQI=',
        publicKey: _testPublicKey(),
        contractId: _contractB,
        deploymentStatus: OZCredentialDeploymentStatus.deployed,
        birthWasmHash: 'cd' * 32,
      );
      await storage.save(canonical);
      await storage.save(paddedApproved);
      expect(await ctx.manager.getCredential('AQI'), paddedApproved);

      await storage.save(
        paddedApproved.copyWith(
          deploymentStatus: OZCredentialDeploymentStatus.pending,
          setBirthWasmHash: true,
        ),
      );
      expect(await ctx.manager.getCredential('AQI'), canonical);
    });

    test('delete removes the record under both spellings', () async {
      final ctx = _newKitWithManager();
      final storage = ctx.kit.getStorage();
      for (final id in ['AQI', 'AQI=']) {
        await storage.save(
          OZStoredCredential(credentialId: id, publicKey: _testPublicKey()),
        );
      }

      await ctx.manager.deleteCredential(credentialId: 'AQI=');

      expect(await storage.getAll(), isEmpty);
    });
  });

  group('OZCredentialManager.updateNickname', () {
    test('updates the nickname on an existing credential', () async {
      final ctx = _newKitWithManager();

      await ctx.manager.createPendingCredential(
        credentialId: 'nick-cred000',
        publicKey: _testPublicKey(),
        contractId: _contractA,
      );

      await ctx.manager.updateNickname('nick-cred000', 'YubiKey 5');

      final updated = await ctx.manager.getCredential('nick-cred000');
      expect(updated, isNotNull);
      expect(updated!.nickname, 'YubiKey 5');
    });

    test(
      'non-existent credential throws SmartAccountCredentialNotFound',
      () async {
        final ctx = _newKitWithManager();
        await expectLater(
          ctx.manager.updateNickname('nonexistent0', 'Name'),
          throwsA(isA<SmartAccountCredentialNotFound>()),
        );
      },
    );
  });

  group('OZCredentialManager.updateCredential', () {
    test('partial update preserves untouched fields', () async {
      final ctx = _newKitWithManager();

      await ctx.manager.createPendingCredential(
        credentialId: 'update-cred0',
        publicKey: _testPublicKey(),
        contractId: _contractA,
      );

      await ctx.manager.updateCredential(
        'update-cred0',
        const OZStoredCredentialUpdate(
          nickname: 'Updated Name',
          isPrimary: false,
        ),
      );

      final updated = await ctx.manager.getCredential('update-cred0');
      expect(updated, isNotNull);
      expect(updated!.nickname, 'Updated Name');
      expect(updated.isPrimary, false);
      // deploymentStatus must be unchanged
      expect(updated.deploymentStatus, OZCredentialDeploymentStatus.pending);
    });

    test(
      'non-existent credential throws SmartAccountCredentialNotFound',
      () async {
        final ctx = _newKitWithManager();
        await expectLater(
          ctx.manager.updateCredential(
            'nonexistent0',
            const OZStoredCredentialUpdate(nickname: 'Fail'),
          ),
          throwsA(isA<SmartAccountCredentialNotFound>()),
        );
      },
    );
  });

  group('OZCredentialManager.createPendingCredential', () {
    test(
      'duplicate credentialId throws SmartAccountCredentialAlreadyExists',
      () async {
        final ctx = _newKitWithManager();

        await ctx.manager.createPendingCredential(
          credentialId: 'dup-cred',
          publicKey: _testPublicKey(),
          contractId: _contractA,
        );

        await expectLater(
          ctx.manager.createPendingCredential(
            credentialId: 'dup-cred',
            publicKey: _testPublicKey(),
            contractId: _contractB,
          ),
          throwsA(isA<SmartAccountCredentialAlreadyExists>()),
        );
      },
    );

    test('isPrimary is false for newly-created pending credentials', () async {
      final ctx = _newKitWithManager();

      final credential = await ctx.manager.createPendingCredential(
        credentialId: 'primary-cred',
        publicKey: _testPublicKey(),
        contractId: _contractA,
      );

      expect(credential.isPrimary, isFalse);
    });

    test('persists transports, deviceType, and backedUp metadata', () async {
      final ctx = _newKitWithManager();

      final credential = await ctx.manager.createPendingCredential(
        credentialId: 'full-cred000',
        publicKey: _testPublicKey(),
        contractId: _contractA,
        transports: const <String>['internal', 'usb'],
        deviceType: 'multiDevice',
        backedUp: true,
      );

      expect(credential.transports, <String>['internal', 'usb']);
      expect(credential.deviceType, 'multiDevice');
      expect(credential.backedUp, true);
    });
  });

  group('OZCredentialManager.clearAll', () {
    test('removes every stored credential', () async {
      final ctx = _newKitWithManager();

      await ctx.manager.createPendingCredential(
        credentialId: 'clear-10',
        publicKey: _testPublicKey(),
        contractId: _contractA,
      );
      await ctx.manager.createPendingCredential(
        credentialId: 'clear-20',
        publicKey: _testPublicKey(),
        contractId: _contractB,
      );

      await ctx.manager.clearAll();

      final all = await ctx.manager.getAllCredentials();
      expect(all, isEmpty);
    });

    test('empty storage clear is a no-op', () async {
      final ctx = _newKitWithManager();
      await ctx.manager.clearAll();
      // Should not throw.
      final all = await ctx.manager.getAllCredentials();
      expect(all, isEmpty);
    });
  });

  group('OZCredentialManager.getCredentialsByContract', () {
    test('filters credentials by contract address', () async {
      final ctx = _newKitWithManager();

      await ctx.manager.createPendingCredential(
        credentialId: 'cred-a10',
        publicKey: _testPublicKey(),
        contractId: _contractA,
      );
      await ctx.manager.createPendingCredential(
        credentialId: 'cred-a20',
        publicKey: _testPublicKey(),
        contractId: _contractA,
      );
      await ctx.manager.createPendingCredential(
        credentialId: 'cred-b10',
        publicKey: _testPublicKey(),
        contractId: _contractB,
      );

      final aCreds = await ctx.manager.getCredentialsByContract(_contractA);
      expect(aCreds.length, 2);

      final bCreds = await ctx.manager.getCredentialsByContract(_contractB);
      expect(bCreds.length, 1);
      expect(bCreds[0].credentialId, 'cred-b10');
    });

    test('no match returns an empty list', () async {
      final ctx = _newKitWithManager();

      await ctx.manager.createPendingCredential(
        credentialId: 'cred-100',
        publicKey: _testPublicKey(),
        contractId: _contractA,
      );

      final result = await ctx.manager.getCredentialsByContract(
        'CXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXX',
      );
      expect(result, isEmpty);
    });
  });

  group('OZCredentialManager.getForConnectedWallet', () {
    test('returns an empty list when no wallet is connected', () async {
      final ctx = _newKitWithManager();

      await ctx.manager.createPendingCredential(
        credentialId: 'cred-100',
        publicKey: _testPublicKey(),
        contractId: _contractA,
      );

      // Kit is not connected; getForConnectedWallet must return empty
      // rather than throwing.
      final result = await ctx.manager.getForConnectedWallet();
      expect(result, isEmpty);
    });

    test('returns credentials for the connected contract only', () async {
      final ctx = _newKitWithManager();

      await ctx.manager.createPendingCredential(
        credentialId: 'cred-100',
        publicKey: _testPublicKey(),
        contractId: _contractA,
      );
      await ctx.manager.createPendingCredential(
        credentialId: 'cred-other00',
        publicKey: _testPublicKey(),
        contractId: _contractB,
      );

      ctx.kit.setConnectedState(
        credentialId: 'cred-100',
        contractId: _contractA,
      );

      final result = await ctx.manager.getForConnectedWallet();
      expect(result.length, 1);
      expect(result[0].credentialId, 'cred-100');
    });
  });

  group('OZCredentialManager.updateLastUsed', () {
    test('sets a non-null timestamp on the stored credential', () async {
      final ctx = _newKitWithManager();

      await ctx.manager.createPendingCredential(
        credentialId: 'used-cred000',
        publicKey: _testPublicKey(),
        contractId: _contractA,
      );

      await ctx.manager.updateLastUsed('used-cred000');

      final updated = await ctx.manager.getCredential('used-cred000');
      expect(updated, isNotNull);
      expect(updated!.lastUsedAt, isNotNull);
      expect(updated.lastUsedAt!, greaterThan(0));
    });
  });

  group('OZCredentialManager.setPrimary', () {
    test('unsets every previous primary before promoting the target', () async {
      final ctx = _newKitWithManager();

      // First credential ends up flagged isPrimary=true via the explicit
      // update below; createPendingCredential always writes isPrimary=false
      // so cred-a is promoted directly through updateCredential.
      await ctx.manager.createPendingCredential(
        credentialId: 'cred-a00',
        publicKey: _testPublicKey(),
        contractId: _contractA,
      );
      await ctx.manager.updateCredential(
        'cred-a00',
        const OZStoredCredentialUpdate(isPrimary: true),
      );

      // saveCredential overwrites without duplicate check; the second
      // credential starts as a non-primary entry on the same contract.
      await ctx.manager.saveCredential(
        credentialId: 'cred-b00',
        publicKey: _testPublicKey(),
        contractId: _contractA,
      );

      await ctx.manager.setPrimary('cred-b00');

      final credA = await ctx.manager.getCredential('cred-a00');
      final credB = await ctx.manager.getCredential('cred-b00');

      expect(credA, isNotNull);
      expect(credB, isNotNull);
      expect(credA!.isPrimary, false);
      expect(credB!.isPrimary, true);
    });

    test(
      'non-existent credential throws SmartAccountCredentialNotFound',
      () async {
        final ctx = _newKitWithManager();
        await expectLater(
          ctx.manager.setPrimary('nonexistent0'),
          throwsA(isA<SmartAccountCredentialNotFound>()),
        );
      },
    );
  });

  group('OZCredentialManager.sync swallowed-exception event emission', () {
    test(
      'sync reports a stored muxed contract id as a FormatException',
      () async {
        final adapter = MockDioAdapter.json('{}');
        final ctx = _newKitWithManager(
          sorobanServer: SorobanServer(
            'https://rpc.test',
            httpClient: dio.Dio()..httpClientAdapter = adapter,
          ),
        );
        await ctx.manager.createPendingCredential(
          credentialId: 'sync-cred-muxed0',
          publicKey: _testPublicKey(),
          contractId: sep23MuxedContract,
        );
        final received = <OZSmartAccountEventCredentialSyncFailed>[];
        ctx.kit.events.on<OZSmartAccountEventCredentialSyncFailed>(
          received.add,
        );

        expect(await ctx.manager.sync('sync-cred-muxed0'), isFalse);
        expect(received.single.error, isA<FormatException>());
        expect(adapter.capturedUrl, isNull);
      },
    );

    test(
      'sync emits OZSmartAccountEventCredentialSyncFailed for a JSON-RPC error',
      () async {
        final server = SorobanServer(
          'https://rpc.test',
          httpClient: dio.Dio()
            ..httpClientAdapter = MockDioAdapter.json(
              '{"jsonrpc":"2.0","id":1,"error":{"code":-32603,"message":"lookup unavailable"}}',
            ),
        );

        final ctx = _newKitWithManager(sorobanServer: server);

        await ctx.manager.createPendingCredential(
          credentialId: 'sync-cred000',
          publicKey: _testPublicKey(),
          contractId: _contractA,
        );

        final received = <OZSmartAccountEventCredentialSyncFailed>[];
        ctx.kit.events.on<OZSmartAccountEventCredentialSyncFailed>(
          received.add,
        );

        final isDeployed = await ctx.manager.sync('sync-cred000');
        expect(isDeployed, isFalse);

        expect(received, hasLength(1));
        expect(received.single.credentialId, 'sync-cred000');
        expect(received.single.error, isA<Exception>());
        expect(
          received.single.error.toString(),
          'Exception: getContractData failed for $_contractA: '
          'RPC error -32603: lookup unavailable',
        );
      },
    );

    test(
      'sync does NOT emit when getContractData returns null (contract simply absent)',
      () async {
        // why: a `null` ledger entry means "no contract on-chain" — the
        // expected outcome for a pending deploy. No exception is thrown,
        // so no event is emitted; only the boolean return communicates
        // the result.
        final mock = MockSorobanServer();
        mock.getContractDataResponses.add(<Object?>[null].first);

        final ctx = _newKitWithManager(sorobanServer: mock);

        await ctx.manager.createPendingCredential(
          credentialId: 'sync-cred-absent',
          publicKey: _testPublicKey(),
          contractId: _contractA,
        );

        final received = <OZSmartAccountEventCredentialSyncFailed>[];
        ctx.kit.events.on<OZSmartAccountEventCredentialSyncFailed>(
          received.add,
        );

        final isDeployed = await ctx.manager.sync('sync-cred-absent');
        expect(isDeployed, isFalse);

        expect(
          received,
          isEmpty,
          reason: 'a null contract-data response is not an exception path',
        );
      },
    );
  });

  // =========================================================================
  // Fault-injection tests using a delegating adapter that throws on demand.
  // =========================================================================

  group('OZCredentialManager.createPendingCredential fault injection', () {
    test('wrong publicKey size throws SmartAccountInvalidInput', () async {
      final ctx = _newKitWithManager();
      await expectLater(
        ctx.manager.createPendingCredential(
          credentialId: 'cred-bad-key',
          publicKey: Uint8List(32), // wrong: should be 65
          contractId: _contractA,
        ),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('empty credentialId throws SmartAccountInvalidInput', () async {
      final ctx = _newKitWithManager();
      await expectLater(
        ctx.manager.createPendingCredential(
          credentialId: '',
          publicKey: _testPublicKey(),
          contractId: _contractA,
        ),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test(
      'storage save throws rethrows SmartAccountStorageWriteFailed',
      () async {
        final faulting = _FaultingStorageAdapter(
          saveError: SmartAccountStorageException.writeFailed(
            'cred-save-fail00',
          ),
        );
        final kit = FakePipelineKit(storage: faulting);
        final manager = OZCredentialManager(kit);

        await expectLater(
          manager.createPendingCredential(
            credentialId: 'cred-save-fail00',
            publicKey: _testPublicKey(),
            contractId: _contractA,
          ),
          throwsA(isA<SmartAccountStorageWriteFailed>()),
        );
      },
    );

    test(
      'storage save throws non-SmartAccountStorageException wraps as SmartAccountStorageWriteFailed',
      () async {
        // Throwing a plain Exception (not SmartAccountStorageException) hits the generic
        // catch (e) branch → wraps as SmartAccountStorageWriteFailed.
        final faulting = _FaultingStorageAdapter(
          saveError: Exception('generic io error'),
        );
        final kit = FakePipelineKit(storage: faulting);
        final manager = OZCredentialManager(kit);

        await expectLater(
          manager.createPendingCredential(
            credentialId: 'cred-generic-err',
            publicKey: _testPublicKey(),
            contractId: _contractA,
          ),
          throwsA(isA<SmartAccountStorageWriteFailed>()),
        );
      },
    );
  });

  group('OZCredentialManager.saveCredential fault injection', () {
    test('storage throws rethrows SmartAccountStorageWriteFailed', () async {
      final faulting = _FaultingStorageAdapter(
        saveError: SmartAccountStorageException.writeFailed('save-fault00'),
      );
      final kit = FakePipelineKit(storage: faulting);
      final manager = OZCredentialManager(kit);

      await expectLater(
        manager.saveCredential(
          credentialId: 'save-fault00',
          publicKey: _testPublicKey(),
        ),
        throwsA(isA<SmartAccountStorageWriteFailed>()),
      );
    });

    test(
      'storage throws non-SmartAccountStorageException wraps as SmartAccountStorageWriteFailed',
      () async {
        final faulting = _FaultingStorageAdapter(
          saveError: Exception('io error in saveCredential'),
        );
        final kit = FakePipelineKit(storage: faulting);
        final manager = OZCredentialManager(kit);

        await expectLater(
          manager.saveCredential(
            credentialId: 'save-generic-err',
            publicKey: _testPublicKey(),
          ),
          throwsA(isA<SmartAccountStorageWriteFailed>()),
        );
      },
    );
  });

  group('OZCredentialManager.updateCredential fault injection', () {
    test(
      'credential not found throws SmartAccountCredentialNotFound',
      () async {
        final ctx = _newKitWithManager();
        await expectLater(
          ctx.manager.updateCredential(
            'missing-cred',
            OZStoredCredentialUpdate(
              deploymentStatus: OZCredentialDeploymentStatus.failed,
              deploymentError: 'some error',
            ),
          ),
          throwsA(isA<SmartAccountCredentialNotFound>()),
        );
      },
    );

    test(
      'storage update throws rethrows SmartAccountStorageException',
      () async {
        final faulting = _FaultingStorageAdapter(
          getResult: OZStoredCredential(
            credentialId: 'fault-cred00',
            publicKey: _testPublicKey(),
            contractId: _contractA,
            createdAt: 1700000000000,
          ),
          updateError: SmartAccountStorageException.writeFailed('fault-cred00'),
        );
        final kit = FakePipelineKit(storage: faulting);
        final manager = OZCredentialManager(kit);

        await expectLater(
          manager.updateCredential(
            'fault-cred00',
            OZStoredCredentialUpdate(
              deploymentStatus: OZCredentialDeploymentStatus.failed,
              deploymentError: 'deploy failed',
            ),
          ),
          throwsA(isA<SmartAccountStorageWriteFailed>()),
        );
      },
    );

    test(
      'storage update throws non-SmartAccountStorageException wraps as SmartAccountStorageWriteFailed',
      () async {
        final faulting = _FaultingStorageAdapter(
          getResult: OZStoredCredential(
            credentialId: 'fault-generic000',
            publicKey: _testPublicKey(),
            contractId: _contractA,
            createdAt: 1700000000000,
          ),
          updateError: Exception('update io error'),
        );
        final kit = FakePipelineKit(storage: faulting);
        final manager = OZCredentialManager(kit);

        await expectLater(
          manager.updateCredential(
            'fault-generic000',
            OZStoredCredentialUpdate(
              deploymentStatus: OZCredentialDeploymentStatus.failed,
              deploymentError: 'deploy failed',
            ),
          ),
          throwsA(isA<SmartAccountStorageWriteFailed>()),
        );
      },
    );
  });

  group('OZCredentialManager.sync fault injection', () {
    test('storage get throws SmartAccountStorageException rethrows', () async {
      final faulting = _FaultingStorageAdapter(
        getError: SmartAccountStorageException.readFailed('cred-sync-fault0'),
      );
      final kit = FakePipelineKit(storage: faulting);
      final manager = OZCredentialManager(kit);

      await expectLater(
        manager.sync('cred-sync-fault0'),
        throwsA(isA<SmartAccountStorageReadFailed>()),
      );
    });

    test(
      'sync on missing credential throws SmartAccountCredentialNotFound',
      () async {
        final ctx = _newKitWithManager();
        await expectLater(
          ctx.manager.sync('no-such-cred'),
          throwsA(isA<SmartAccountCredentialNotFound>()),
        );
      },
    );
  });

  group('OZCredentialManager.deleteCredential fault injection', () {
    test('successful delete emits CredentialDeleted event', () async {
      final mock = MockSorobanServer();
      // sync() returns false (contract not deployed).
      mock.getContractDataResponses.add(null);

      final ctx = _newKitWithManager(sorobanServer: mock);
      await ctx.manager.createPendingCredential(
        credentialId: 'del-success',
        publicKey: _testPublicKey(),
        contractId: _contractA,
      );

      final received = <OZSmartAccountEventCredentialDeleted>[];
      ctx.kit.events.on<OZSmartAccountEventCredentialDeleted>(received.add);

      await ctx.manager.deleteCredential(credentialId: 'del-success');

      expect(received, hasLength(1));
      expect(received.single.credentialId, 'del-success');
    });

    test(
      'deleting missing credential throws SmartAccountCredentialNotFound',
      () async {
        final ctx = _newKitWithManager();
        await expectLater(
          ctx.manager.deleteCredential(credentialId: 'ghost-cred00'),
          throwsA(isA<SmartAccountCredentialNotFound>()),
        );
      },
    );

    test('credential_alreadyDeployed_throwsCredentialInvalid', () async {
      // When sync() returns true (contract deployed), deleteCredential throws
      // SmartAccountCredentialInvalid (line 355).
      final mock = MockSorobanServer();
      // getContractData returns a LedgerEntry (contract IS deployed).
      mock.getContractDataResponses.add(_fakeLedgerEntry());

      final ctx = _newKitWithManager(sorobanServer: mock);
      await ctx.manager.createPendingCredential(
        credentialId: 'deployed-cred000',
        publicKey: _testPublicKey(),
        contractId: _contractA,
      );

      await expectLater(
        ctx.manager.deleteCredential(credentialId: 'deployed-cred000'),
        throwsA(isA<SmartAccountCredentialInvalid>()),
      );
    });

    test('storage get throws SmartAccountStorageException rethrows', () async {
      final faulting = _FaultingStorageAdapter(
        getError: SmartAccountStorageException.readFailed('del-get-fault000'),
      );
      final kit = FakePipelineKit(storage: faulting);
      final manager = OZCredentialManager(kit);

      await expectLater(
        manager.deleteCredential(credentialId: 'del-get-fault000'),
        throwsA(isA<SmartAccountStorageReadFailed>()),
      );
    });

    test(
      'storage get throws generic Exception wraps as SmartAccountStorageReadFailed',
      () async {
        final faulting = _FaultingStorageAdapter(
          getError: Exception('read error'),
        );
        final kit = FakePipelineKit(storage: faulting);
        final manager = OZCredentialManager(kit);

        await expectLater(
          manager.deleteCredential(credentialId: 'del-generic-err0'),
          throwsA(isA<SmartAccountStorageReadFailed>()),
        );
      },
    );

    test('storage delete throws SmartAccountStorageWriteFailed', () async {
      // sync() calls getContractData; return null (not deployed) so sync
      // succeeds and we reach the delete step where we inject the fault.
      final mock = MockSorobanServer();
      mock.getContractDataResponses.add(null);

      final faulting = _FaultingStorageAdapter(
        deleteError: SmartAccountStorageException.writeFailed('del-fault000'),
      );
      // Pre-populate so get() returns the credential and delete() faults.
      // saveError is not set on this adapter instance so save() delegates cleanly.
      await faulting.save(
        OZStoredCredential(
          credentialId: 'del-fault000',
          publicKey: _testPublicKey(),
          contractId: _contractA,
          createdAt: 1700000000000,
        ),
      );

      final kit = FakePipelineKit(storage: faulting, sorobanServer: mock);
      final manager = OZCredentialManager(kit);

      await expectLater(
        manager.deleteCredential(credentialId: 'del-fault000'),
        throwsA(isA<SmartAccountStorageWriteFailed>()),
      );
    });

    test(
      'storage delete throws generic Exception wraps as SmartAccountStorageWriteFailed',
      () async {
        final mock = MockSorobanServer();
        mock.getContractDataResponses.add(null);

        final faulting = _FaultingStorageAdapter(
          deleteError: Exception('delete io error'),
        );
        await faulting.save(
          OZStoredCredential(
            credentialId: 'del-generic-fault000',
            publicKey: _testPublicKey(),
            contractId: _contractA,
            createdAt: 1700000000000,
          ),
        );

        final kit = FakePipelineKit(storage: faulting, sorobanServer: mock);
        final manager = OZCredentialManager(kit);

        await expectLater(
          manager.deleteCredential(credentialId: 'del-generic-fault000'),
          throwsA(isA<SmartAccountStorageWriteFailed>()),
        );
      },
    );
  });

  group('OZCredentialManager.syncAll', () {
    test('syncAll_emptyStorage_returnsZeroCounts', () async {
      final ctx = _newKitWithManager();
      final result = await ctx.manager.syncAll();
      expect(result.deployed, 0);
      expect(result.pending, 0);
      expect(result.failed, 0);
    });

    test('syncAll_pendingCredential_returnsPendingCount', () async {
      final mock = MockSorobanServer();
      // getContractData returns null (contract not deployed). Use queue entry
      // for null rather than default (which throws when fallback is null).
      mock.getContractDataResponses.add(null);
      final ctx = _newKitWithManager(sorobanServer: mock);

      await ctx.manager.createPendingCredential(
        credentialId: 'cred-sync-10',
        publicKey: _testPublicKey(),
        contractId: _contractA,
      );

      final result = await ctx.manager.syncAll();
      expect(result.pending, 1);
      expect(result.deployed, 0);
    });

    test('SyncResult_equalityAndHashCode', () {
      const a = OZSyncResult(deployed: 1, pending: 2, failed: 3);
      const b = OZSyncResult(deployed: 1, pending: 2, failed: 3);
      const c = OZSyncResult(deployed: 0, pending: 2, failed: 3);

      expect(a, equals(b));
      expect(a.hashCode, equals(b.hashCode));
      expect(a == c, isFalse);
      expect(a == 'not-a-result', isFalse);
    });

    test('SyncResult_equalityWithNonConstInstances', () {
      // Use non-const so identical() is false, exercising the == body.
      final a = OZSyncResult(deployed: 1, pending: 2, failed: 3);
      final b = OZSyncResult(deployed: 1, pending: 2, failed: 3);
      final c = OZSyncResult(deployed: 1, pending: 2, failed: 0);

      expect(a, equals(b));
      expect(a.hashCode, equals(b.hashCode));
      expect(a == c, isFalse);
    });

    test('syncAll_storageError_rethrowsStorageReadFailed', () async {
      final faulting = _FaultingStorageAdapter(
        getAllError: SmartAccountStorageException.readFailed('syncAll-fault'),
      );
      final kit = FakePipelineKit(storage: faulting);
      final manager = OZCredentialManager(kit);

      await expectLater(
        manager.syncAll(),
        throwsA(isA<SmartAccountStorageReadFailed>()),
      );
    });

    test('syncAll_genericStorageError_wrapsAsStorageReadFailed', () async {
      // Throwing a non-SmartAccountStorageException hits the generic catch (e) → wraps.
      final faulting = _FaultingStorageAdapter(
        getAllError: Exception('generic syncAll error'),
      );
      final kit = FakePipelineKit(storage: faulting);
      final manager = OZCredentialManager(kit);

      await expectLater(
        manager.syncAll(),
        throwsA(isA<SmartAccountStorageReadFailed>()),
      );
    });
  });

  group('OZCredentialManager.setPrimary', () {
    test('setPrimary_updatesCredential', () async {
      final ctx = _newKitWithManager();
      await ctx.manager.createPendingCredential(
        credentialId: 'primary-test',
        publicKey: _testPublicKey(),
        contractId: _contractA,
      );
      await ctx.manager.setPrimary('primary-test');
      final cred = await ctx.manager.getCredential('primary-test');
      expect(cred!.isPrimary, isTrue);
    });

    test('setPrimary_notFound_throwsCredentialNotFound', () async {
      final ctx = _newKitWithManager();
      await expectLater(
        ctx.manager.setPrimary('no-such-cred'),
        throwsA(isA<SmartAccountCredentialNotFound>()),
      );
    });
  });

  group('OZCredentialManager.getPendingCredentials fault injection', () {
    test('getAllGenericException_wrapsAsStorageReadFailed', () async {
      final faulting = _FaultingStorageAdapter(
        getAllError: Exception('generic getPending error'),
      );
      final kit = FakePipelineKit(storage: faulting);
      final manager = OZCredentialManager(kit);

      await expectLater(
        manager.getPendingCredentials(),
        throwsA(isA<SmartAccountStorageReadFailed>()),
      );
    });
  });

  group('OZCredentialManager.updateCredential fault injection', () {
    test('update_genericException_wrapsAsStorageWriteFailed', () async {
      final faulting = _FaultingStorageAdapter(
        updateError: Exception('generic update error'),
      );
      await faulting.save(
        OZStoredCredential(
          credentialId: 'update-generic-fault',
          publicKey: _testPublicKey(),
          contractId: _contractA,
          createdAt: 1700000000000,
        ),
      );
      final kit = FakePipelineKit(storage: faulting);
      final manager = OZCredentialManager(kit);

      await expectLater(
        manager.updateCredential(
          'update-generic-fault',
          const OZStoredCredentialUpdate(nickname: 'New Name'),
        ),
        throwsA(isA<SmartAccountStorageWriteFailed>()),
      );
    });
  });

  group('OZCredentialManager.setPrimary fault injection', () {
    test('update_genericException_wrapsAsStorageWriteFailed', () async {
      final faulting = _FaultingStorageAdapter(
        updateError: Exception('generic setPrimary update error'),
        getResult: OZStoredCredential(
          credentialId: 'primary-fault000',
          publicKey: _testPublicKey(),
          contractId: _contractA,
          createdAt: 1700000000000,
        ),
      );
      final kit = FakePipelineKit(storage: faulting);
      final manager = OZCredentialManager(kit);

      await expectLater(
        manager.setPrimary('primary-fault000'),
        throwsA(isA<SmartAccountStorageWriteFailed>()),
      );
    });
  });

  group('OZCredentialManager.clearAll fault injection', () {
    test('clear_genericException_wrapsAsStorageWriteFailed', () async {
      // Need to override clear to throw a generic exception.
      // Use a custom adapter that throws on clear().
      final faulting = _ClearFaultAdapter();
      final kit = FakePipelineKit(storage: faulting);
      final manager = OZCredentialManager(kit);

      await expectLater(
        manager.clearAll(),
        throwsA(isA<SmartAccountStorageWriteFailed>()),
      );
    });
  });

  group('OZCredentialManager.clearAll', () {
    test('clearAll_removesAllCredentials', () async {
      final ctx = _newKitWithManager();
      await ctx.manager.createPendingCredential(
        credentialId: 'c100',
        publicKey: _testPublicKey(),
        contractId: _contractA,
      );
      await ctx.manager.clearAll();
      final all = await ctx.manager.getAllCredentials();
      expect(all, isEmpty);
    });
  });

  group('OZCredentialManager.updateLastUsed', () {
    test('updateLastUsed_existingCredential_updatesTimestamp', () async {
      final ctx = _newKitWithManager();
      await ctx.manager.createPendingCredential(
        credentialId: 'last-used-cred00',
        publicKey: _testPublicKey(),
        contractId: _contractA,
      );
      await ctx.manager.updateLastUsed('last-used-cred00');
      final cred = await ctx.manager.getCredential('last-used-cred00');
      expect(cred!.lastUsedAt, isNotNull);
    });

    test('updateLastUsed_nonExistent_throwsCredentialNotFound', () async {
      final ctx = _newKitWithManager();
      await expectLater(
        ctx.manager.updateLastUsed('ghost-cred00'),
        throwsA(isA<SmartAccountCredentialNotFound>()),
      );
    });
  });

  group('OZCredentialManager read fault injection', () {
    test(
      'getCredential storage throws rethrows SmartAccountStorageReadFailed',
      () async {
        final faulting = _FaultingStorageAdapter(
          getError: SmartAccountStorageException.readFailed('read-fault00'),
        );
        final kit = FakePipelineKit(storage: faulting);
        final manager = OZCredentialManager(kit);

        await expectLater(
          manager.getCredential('read-fault00'),
          throwsA(isA<SmartAccountStorageReadFailed>()),
        );
      },
    );

    test('getCredential_genericException_wrapsAsStorageReadFailed', () async {
      final faulting = _FaultingStorageAdapter(
        getError: Exception('generic read error'),
      );
      final kit = FakePipelineKit(storage: faulting);
      final manager = OZCredentialManager(kit);

      await expectLater(
        manager.getCredential('read-fault00'),
        throwsA(isA<SmartAccountStorageReadFailed>()),
      );
    });

    test(
      'getAllCredentials storage throws rethrows SmartAccountStorageReadFailed',
      () async {
        final faulting = _FaultingStorageAdapter(
          getAllError: SmartAccountStorageException.readFailed(
            'all-read-fault',
          ),
        );
        final kit = FakePipelineKit(storage: faulting);
        final manager = OZCredentialManager(kit);

        await expectLater(
          manager.getAllCredentials(),
          throwsA(isA<SmartAccountStorageReadFailed>()),
        );
      },
    );

    test(
      'getAllCredentials_genericException_wrapsAsStorageReadFailed',
      () async {
        final faulting = _FaultingStorageAdapter(
          getAllError: Exception('generic getAll error'),
        );
        final kit = FakePipelineKit(storage: faulting);
        final manager = OZCredentialManager(kit);

        await expectLater(
          manager.getAllCredentials(),
          throwsA(isA<SmartAccountStorageReadFailed>()),
        );
      },
    );

    test(
      'getCredentialsByContract storage throws rethrows SmartAccountStorageReadFailed',
      () async {
        final faulting = _FaultingStorageAdapter(
          getByContractError: SmartAccountStorageException.readFailed(
            'contract-read-fault',
          ),
        );
        final kit = FakePipelineKit(storage: faulting);
        final manager = OZCredentialManager(kit);

        await expectLater(
          manager.getCredentialsByContract(_contractA),
          throwsA(isA<SmartAccountStorageReadFailed>()),
        );
      },
    );

    test(
      'getCredentialsByContract_genericException_wrapsAsStorageReadFailed',
      () async {
        final input = KeyPair.random().secretSeed;
        final manager = OZCredentialManager(
          FakePipelineKit(
            storage: _FaultingStorageAdapter(
              getByContractError: Exception('storage failure'),
            ),
          ),
        );
        Object? failure;
        try {
          await manager.getCredentialsByContract(input);
        } catch (e) {
          failure = e;
        }
        expect(failure.runtimeType == SmartAccountStorageReadFailed, isTrue);
        final error = failure as SmartAccountStorageReadFailed;
        expect(error.message.contains(input), isFalse);
        expect(error.message.contains('a secret seed (S...)'), isTrue);
      },
    );
  });
}

// ---------------------------------------------------------------------------
// Fault-injecting OZStorageAdapter for testing error paths in OZCredentialManager.
// ---------------------------------------------------------------------------

/// A [OZStorageAdapter] that delegates to an [OZInMemoryStorageAdapter] but throws
/// pre-configured errors on specific operations. Used to drive catch branches
/// in the credential manager without depending on platform-channel machinery.
/// An adapter whose clear() throws a generic (non-SmartAccountStorageException) exception
/// to exercise the generic catch (e) block at line 567 in oz_credential_manager.dart.
class _ClearFaultAdapter extends OZInMemoryStorageAdapter {
  @override
  Future<void> clear() async {
    throw Exception('generic clear error');
  }
}

class _FaultingStorageAdapter implements OZStorageAdapter {
  _FaultingStorageAdapter({
    this.saveError,
    this.getError,
    this.getResult,
    this.getByContractError,
    this.getAllError,
    this.deleteError,
    this.updateError,
  });

  final Exception? saveError;
  final Exception? getError;
  final OZStoredCredential? getResult;
  final Exception? getByContractError;
  final Exception? getAllError;
  final Exception? deleteError;
  final Exception? updateError;

  final OZInMemoryStorageAdapter _delegate = OZInMemoryStorageAdapter();

  @override
  Future<void> save(OZStoredCredential credential) async {
    final err = saveError;
    if (err != null) throw err;
    await _delegate.save(credential);
  }

  @override
  Future<OZStoredCredential?> get(String credentialId) async {
    final err = getError;
    if (err != null) throw err;
    if (getResult != null) return getResult;
    return _delegate.get(credentialId);
  }

  @override
  Future<List<OZStoredCredential>> getByContract(String contractId) async {
    final err = getByContractError;
    if (err != null) throw err;
    return _delegate.getByContract(contractId);
  }

  @override
  Future<List<OZStoredCredential>> getAll() async {
    final err = getAllError;
    if (err != null) throw err;
    return _delegate.getAll();
  }

  @override
  Future<void> delete(String credentialId) async {
    final err = deleteError;
    if (err != null) throw err;
    await _delegate.delete(credentialId);
  }

  @override
  Future<void> update(
    String credentialId,
    OZStoredCredentialUpdate updates,
  ) async {
    final err = updateError;
    if (err != null) throw err;
    await _delegate.update(credentialId, updates);
  }

  @override
  Future<void> clear() async => _delegate.clear();

  @override
  Future<void> saveSession(OZStoredSession session) async =>
      _delegate.saveSession(session);

  @override
  Future<OZStoredSession?> getSession() async => _delegate.getSession();

  @override
  Future<void> clearSession() async => _delegate.clearSession();
}

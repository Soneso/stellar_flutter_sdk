// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import 'oz_pipeline_fixtures.dart';

Uint8List _testPublicKey() => p256GeneratorPublicKey();

const String _contractA =
    'CDCYWK73YTYFJZZSJ5V7EDFNHYBG4QN3VUNG2IGD27KJDDPNCZKBCBXK';
const String _contractB =
    'CADQOBYHA4DQOBYHA4DQOBYHA4DQOBYHA4DQOBYHA4DQOBYHA4DQP5KR';

/// The ledger key of the instance of [contractId], as a read requests it.
String _instanceKey(String contractId) =>
    (XdrLedgerKey(XdrLedgerEntryType.CONTRACT_DATA)
          ..contractData = XdrLedgerKeyContractData(
            Address.forContractId(contractId).toXdr(),
            XdrSCVal.forLedgerKeyContractInstance(),
            XdrContractDataDurability.PERSISTENT,
          ))
        .toBase64EncodedXdrString();

/// A wallet created as the kit creates it, and a credential manager on a
/// kit whose configured deployer created it, with an indexer that names the
/// creation unless [indexer] is false.
class _SyncWallet {
  _SyncWallet({bool indexer = true}) : _indexer = indexer;

  final bool _indexer;
  final wallet = ConnectableWallet();
  final rpc = MockSorobanServer();

  /// The indexer answer, the wallet's creation unless set before the kit is
  /// first used.
  String? indexerBody;

  late final FakePipelineKit kit = FakePipelineKit(
    sorobanServer: rpc,
    deployer: wallet.deployer,
    indexerClient: _indexer
        ? buildIndexerHarness(
            responseBody: indexerBody ?? wallet.indexerBody,
          ).client
        : null,
    contextRuleManager: OZContextRuleManager(FakePipelineKit()),
  );
  late final OZCredentialManager manager = OZCredentialManager(kit);

  String get id => wallet.credentialIdB64;
  String get contractId => wallet.contractId;

  /// The unapproved record of the wallet's birth signer.
  OZStoredCredential pending({String? contractId}) => OZStoredCredential(
    credentialId: id,
    publicKey: wallet.publicKey,
    contractId: contractId ?? this.contractId,
  );

  /// The record of a passkey added to rule 1 of the wallet, by default an
  /// addition marker.
  OZStoredCredential addition({
    String credentialId = 'BAQ',
    OZCredentialDeploymentStatus status = OZCredentialDeploymentStatus.pending,
    String? error,
    String? hash,
  }) => OZStoredCredential(
    credentialId: credentialId,
    publicKey: p256GeneratorPublicKey(),
    contractId: contractId,
    deploymentStatus: status,
    deploymentError: error,
    deploymentTransactionHash: hash,
    contextRuleId: 1,
    birthWasmHash: fakeKitWasmHash,
  );

  /// Queues rule 1 holding the passkey of [addition].
  void queueAdditionRule() => rpc.simulateResponses.add(
    simulationReturning(
      contextRuleScVal(
        id: 1,
        signers: webAuthnSignersScVal(
          p256GeneratorPublicKey(),
          base64Url.decode(base64Url.normalize('BAQ')),
        ).vec!,
      ),
    ),
  );

  Future<void> store(OZStoredCredential record) =>
      kit.getStorage().save(record);

  Future<OZStoredCredential?> stored([String? credentialId]) =>
      kit.getStorage().get(credentialId ?? id);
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
      final ctx = _newKitWithManager(
        sorobanServer: MockSorobanServer()
          ..ledgerEntriesDefault = noLedgerEntries(),
      );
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

  group('OZCredentialManager.sync by record kind', () {
    test('a record without a wallet is checked at the configured derived '
        'address', () async {
      final w = _SyncWallet();
      await w.store(w.pending(contractId: ''));
      w.wallet.queueInstance(w.rpc);
      w.wallet.queueCreation(w.rpc);
      w.wallet.queueRule(w.rpc);

      expect(await w.manager.sync(w.id), isTrue);
      expect(w.rpc.ledgerEntriesCalls.single, [_instanceKey(w.contractId)]);
    });

    test('a birth signer record without its wallet on chain gives false and '
        'stays unchanged', () async {
      final w = _SyncWallet();
      final record = w.pending();
      await w.store(record);
      w.rpc.ledgerEntriesResponses.add(noLedgerEntries());

      expect(await w.manager.sync(w.id), isFalse);
      expect(await w.stored(), record);
      expect(w.rpc.getTransactionCalls, isEmpty);
    });

    test(
      'an approved birth signer record reads rule 0 and no history',
      () async {
        final w = _SyncWallet();
        await w.store(w.wallet.approvedRecord());
        w.wallet.queueInstance(w.rpc);
        w.wallet.queueRule(w.rpc);

        expect(await w.manager.sync(w.id), isTrue);
        expect(w.rpc.getTransactionCalls, isEmpty);
        expect(
          simulatedInvocation(
            w.rpc.simulateCalls.single,
          ).args.single.u32!.uint32,
          0,
        );
      },
    );

    test('an approved birth signer record whose rule does not hold the '
        'passkey gives false and stays unchanged', () async {
      final cases = <String, void Function(_SyncWallet)>{
        'missing rule': (w) => w.rpc.simulateResponses.add(
          simulationFailing('HostError: Error(Contract, #3000)'),
        ),
        'expired rule': (w) => w.wallet.queueRule(w.rpc, validUntil: 999),
        'no exact signer': (w) => w.rpc.simulateResponses.add(
          simulationReturning(contextRuleScVal(signers: const [])),
        ),
      };
      for (final entry in cases.entries) {
        final w = _SyncWallet();
        final record = w.wallet.approvedRecord();
        await w.store(record);
        w.wallet.queueInstance(w.rpc);
        entry.value(w);

        expect(await w.manager.sync(w.id), isFalse, reason: entry.key);
        expect(await w.stored(), record, reason: entry.key);
      }
    });

    test('an unapproved birth signer record whose birth verifies gives true '
        'without an approval', () async {
      final w = _SyncWallet();
      final record = w.pending();
      await w.store(record);
      w.wallet.queueInstance(w.rpc);
      w.wallet.queueCreation(w.rpc);
      w.wallet.queueRule(w.rpc);

      expect(await w.manager.sync(w.id), isTrue);
      expect(await w.stored(), record);
    });

    test('a failed or occupied birth signer record whose birth verifies '
        'returns to pending without its error', () async {
      for (final status in [
        OZCredentialDeploymentStatus.failed,
        OZCredentialDeploymentStatus.occupied,
      ]) {
        final w = _SyncWallet();
        final record = w.pending().copyWith(
          deploymentStatus: status,
          deploymentError: 'earlier error',
        );
        await w.store(record);
        w.wallet.queueInstance(w.rpc);
        w.wallet.queueCreation(w.rpc);
        w.wallet.queueRule(w.rpc);

        expect(await w.manager.sync(w.id), isTrue, reason: '$status');
        expect(
          await w.stored(),
          record.copyWith(
            deploymentStatus: OZCredentialDeploymentStatus.pending,
            setDeploymentError: true,
          ),
          reason: '$status',
        );
      }
    });

    test('a creation that contradicts the record marks it occupied', () async {
      final otherKey = Uint8List.fromList(p256GeneratorPublicKey())..[64] ^= 1;
      final cases = <String, (Transaction Function(_SyncWallet), String)>{
        'birth profile': (
          (w) => walletCreation(
            deployer: w.wallet.deployer,
            credentialId: w.wallet.credentialId,
            constructorArgs: [
              webAuthnSignersScVal(w.wallet.publicKey, w.wallet.credentialId),
              XdrSCVal.forMap([
                XdrSCMapEntry(
                  XdrSCVal.forAddress(
                    Address.forContractId(_contractB).toXdr(),
                  ),
                  XdrSCVal.forVoid(),
                ),
              ]),
            ],
          ),
          'do not fit the birth profile',
        ),
        'birth build': (
          (w) => walletCreation(
            deployer: w.wallet.deployer,
            credentialId: w.wallet.credentialId,
            wasmHash: v080AccountWasmHash,
          ),
          'not in acceptedBirthWasmHashes',
        ),
        'birth signer key': (
          (w) => w.wallet.creation,
          'is not the birth signer',
        ),
      };
      for (final entry in cases.entries) {
        final w = _SyncWallet();
        final creation = entry.value.$1(w);
        final record = w.pending().copyWith(
          publicKey: entry.key == 'birth signer key' ? otherKey : null,
          deploymentTransactionHash: testnetHash(creation),
        );
        await w.store(record);
        w.wallet.queueInstance(w.rpc);
        w.rpc.getTransactionResponses.add(transactionFound(creation));

        expect(await w.manager.sync(w.id), isFalse, reason: entry.key);
        final stored = (await w.stored())!;
        expect(
          stored.deploymentStatus,
          OZCredentialDeploymentStatus.occupied,
          reason: entry.key,
        );
        expect(
          stored.deploymentError,
          contains(entry.value.$2),
          reason: entry.key,
        );
        expect(w.rpc.simulateCalls, isEmpty, reason: entry.key);
      }
    });

    test('a birth that cannot be verified throws, emits the sync failure and '
        'leaves the record unchanged', () async {
      final cases = <String, (void Function(_SyncWallet), Matcher)>{
        'claim of another transaction': (
          (w) => w.rpc.getTransactionResponses.add(
            transactionFound(
              walletCreation(
                deployer: w.wallet.deployer,
                credentialId: w.wallet.credentialId,
                copies: 2,
              ),
            ),
          ),
          isA<SmartAccountWalletProvenanceUnverified>().having(
            (e) => e.reason,
            'reason',
            SmartAccountWalletProvenanceReason.claimMismatch,
          ),
        ),
        'indexer behind': (
          (w) => w.indexerBody = indexerAnswer(
            w.wallet.credentialId,
            complete: false,
            indexedThroughLedger: 900,
            incompleteReasons: ['index_behind'],
          ),
          isA<SmartAccountWalletIndexerBehind>(),
        ),
        'failed request': (
          (w) => w.rpc.getTransactionResponses.add(
            SmartAccountTransactionException.submissionFailed('rpc down'),
          ),
          isA<SmartAccountTransactionSubmissionFailed>(),
        ),
      };
      for (final entry in cases.entries) {
        final w = _SyncWallet();
        entry.value.$1(w);
        final record = w.pending();
        await w.store(record);
        w.wallet.queueInstance(w.rpc);
        final events = <OZSmartAccountEventCredentialSyncFailed>[];
        w.kit.events.on<OZSmartAccountEventCredentialSyncFailed>(events.add);

        Object? thrown;
        try {
          await w.manager.sync(w.id);
        } catch (e) {
          thrown = e;
        }
        expect(thrown, entry.value.$2, reason: entry.key);
        expect(events.single.error, same(thrown), reason: entry.key);
        expect(events.single.credentialId, w.id, reason: entry.key);
        expect(await w.stored(), record, reason: entry.key);
      }
    });

    test('an added passkey whose wallet is absent gives false', () async {
      final w = _SyncWallet();
      final record = w.addition();
      await w.store(record);
      w.rpc.ledgerEntriesResponses.add(noLedgerEntries());

      expect(await w.manager.sync(record.credentialId), isFalse);
      expect(await w.stored(record.credentialId), record);
      expect(w.rpc.simulateCalls, isEmpty);
    });

    test('an added passkey found in its rule approves an addition marker, '
        'also after a failed addition', () async {
      for (final status in [
        OZCredentialDeploymentStatus.pending,
        OZCredentialDeploymentStatus.failed,
      ]) {
        final w = _SyncWallet();
        final record = w.addition(status: status, error: 'earlier error');
        await w.store(record);
        w.wallet.queueInstance(w.rpc);
        w.queueAdditionRule();

        expect(await w.manager.sync(record.credentialId), isTrue);
        expect(
          await w.stored(record.credentialId),
          record.copyWith(
            deploymentStatus: OZCredentialDeploymentStatus.deployed,
            setDeploymentError: true,
          ),
          reason: '$status',
        );
        expect(w.rpc.getTransactionCalls, isEmpty, reason: '$status');
      }
    });

    test('an approved added passkey whose rule lacks it is reported as an '
        'absent signer and stays approved', () async {
      final w = _SyncWallet();
      final record = w.addition(
        status: OZCredentialDeploymentStatus.deployed,
        hash: 'ab' * 32,
      );
      await w.store(record);
      w.wallet.queueInstance(w.rpc);
      w.rpc.simulateResponses.add(
        simulationFailing('HostError: Error(Contract, #3000)'),
      );

      final result = await w.manager.syncAll();
      expect(result.outcomes, {
        record.credentialId: OZCredentialSyncOutcome.signerAbsent,
      });
      expect(result.signerAbsent, 1);
      expect(await w.stored(record.credentialId), record);
      expect(w.rpc.getTransactionCalls, isEmpty);
    });

    test('an added passkey missing from its rule becomes failed when its '
        'addition failed', () async {
      final w = _SyncWallet();
      final addition = walletCreation(
        deployer: KeyPair.random(),
        credentialId: Uint8List.fromList([9]),
      );
      final hash = testnetHash(addition);
      final record = w.addition(hash: hash);
      await w.store(record);
      w.wallet.queueInstance(w.rpc);
      w.rpc.simulateResponses.add(
        simulationReturning(contextRuleScVal(id: 1, signers: const [])),
      );
      w.rpc.getTransactionResponses.add(
        transactionFound(addition, successful: false),
      );

      expect(await w.manager.sync(record.credentialId), isFalse);
      expect(
        await w.stored(record.credentialId),
        record.copyWith(
          deploymentStatus: OZCredentialDeploymentStatus.failed,
          deploymentError:
              'The transaction $hash that adds the passkey failed.',
        ),
      );
      expect(w.rpc.getTransactionCalls, [hash]);
    });

    test('an added passkey missing from its rule stays unchanged when its '
        'addition succeeded, is unknown or is not stored', () async {
      final addition = walletCreation(
        deployer: KeyPair.random(),
        credentialId: Uint8List.fromList([9]),
      );
      final cases = <String, (String?, Object?)>{
        'succeeded': (testnetHash(addition), transactionFound(addition)),
        'unknown': (testnetHash(addition), transactionNotFound()),
        'no hash': (null, null),
      };
      for (final entry in cases.entries) {
        final w = _SyncWallet();
        final record = w.addition(hash: entry.value.$1);
        await w.store(record);
        w.wallet.queueInstance(w.rpc);
        w.rpc.simulateResponses.add(
          simulationFailing('HostError: Error(Contract, #3000)'),
        );
        if (entry.value.$2 != null) {
          w.rpc.getTransactionResponses.add(entry.value.$2!);
        }

        expect(
          await w.manager.sync(record.credentialId),
          isFalse,
          reason: entry.key,
        );
        expect(await w.stored(record.credentialId), record, reason: entry.key);
      }
    });

    test('a failed rule read of an added passkey throws', () async {
      final w = _SyncWallet();
      final record = w.addition();
      await w.store(record);
      w.wallet.queueInstance(w.rpc);
      w.rpc.simulateResponses.add(
        simulationFailing('HostError: Error(WasmVm, InvalidAction)'),
      );

      await expectLater(
        w.manager.sync(record.credentialId),
        throwsA(isA<SmartAccountTransactionSimulationFailed>()),
      );
      expect(await w.stored(record.credentialId), record);
    });

    test(
      'a record of neither kind gives false without a network read',
      () async {
        final w = _SyncWallet();
        final record = w.pending(contractId: _contractB);
        await w.store(record);

        expect(await w.manager.sync(w.id), isFalse);
        expect(w.rpc.ledgerEntriesCalls, isEmpty);
        expect(await w.stored(), record);
      },
    );
  });

  group('OZCredentialManager.sync of an unapproved birth signer record whose '
      'birth verifies', () {
    const neitherId = 'AQI';
    OZStoredCredential unchanged(OZStoredCredential record) => record;
    OZStoredCredential toPending(OZStoredCredential record) => record.copyWith(
      deploymentStatus: OZCredentialDeploymentStatus.pending,
      setDeploymentError: true,
    );

    // Per start state: the stored status, the record after a sync whose
    // rule read does not throw, and the outcome when rule 0 does not hold
    // the passkey exactly once. The deployed record has no birth WASM hash.
    final starts =
        <
          OZCredentialDeploymentStatus,
          (
            OZStoredCredential Function(OZStoredCredential),
            OZCredentialSyncOutcome,
          )
        >{
          OZCredentialDeploymentStatus.pending: (
            unchanged,
            OZCredentialSyncOutcome.pending,
          ),
          OZCredentialDeploymentStatus.failed: (
            toPending,
            OZCredentialSyncOutcome.pending,
          ),
          OZCredentialDeploymentStatus.occupied: (
            toPending,
            OZCredentialSyncOutcome.pending,
          ),
          OZCredentialDeploymentStatus.deployed: (
            unchanged,
            OZCredentialSyncOutcome.signerAbsent,
          ),
        };

    // Answers of rule 0 that do not hold the passkey exactly once.
    final notHeld = <String, void Function(_SyncWallet)>{
      'signer absent': (w) => w.rpc.simulateResponses.add(
        simulationReturning(contextRuleScVal(signers: const [])),
      ),
      'rule expired': (w) => w.wallet.queueRule(w.rpc, validUntil: 999),
      'rule missing': (w) => w.rpc.simulateResponses.add(
        simulationFailing('HostError: Error(Contract, #3000)'),
      ),
      'rule undecodable': (w) =>
          w.rpc.simulateResponses.add(simulationReturning(XdrSCVal.forU32(7))),
      'signer twice': (w) {
        final signer = webAuthnSignersScVal(
          w.wallet.publicKey,
          w.wallet.credentialId,
        ).vec!;
        w.rpc.simulateResponses.add(
          simulationReturning(
            contextRuleScVal(signers: [...signer, ...signer]),
          ),
        );
      },
    };

    void ruleReadFails(_SyncWallet w) => w.rpc.simulateResponses.add(
      simulationFailing('HostError: Error(WasmVm, InvalidAction)'),
    );

    // A wallet whose birth verifies and whose rule 0 [rule] answers, with
    // the unapproved record of its birth signer in [status] stored and a
    // record of neither kind stored after it.
    Future<(_SyncWallet, OZStoredCredential)> walletWith(
      OZCredentialDeploymentStatus status,
      void Function(_SyncWallet) rule,
    ) async {
      final w = _SyncWallet();
      final record = w.pending().copyWith(
        deploymentStatus: status,
        deploymentError:
            status == OZCredentialDeploymentStatus.failed ||
                status == OZCredentialDeploymentStatus.occupied
            ? 'earlier error'
            : null,
      );
      await w.store(record);
      await w.store(
        OZStoredCredential(
          credentialId: neitherId,
          publicKey: _testPublicKey(),
          contractId: _contractB,
        ),
      );
      w.wallet.queueInstance(w.rpc);
      w.wallet.queueCreation(w.rpc);
      rule(w);
      return (w, record);
    }

    OZSyncResult syncResult(
      String id,
      OZCredentialSyncOutcome outcome, {
      Object? error,
    }) => OZSyncResult(
      deployed: outcome == OZCredentialSyncOutcome.deployed ? 1 : 0,
      pending: outcome == OZCredentialSyncOutcome.pending ? 1 : 0,
      failed: 0,
      signerAbsent: outcome == OZCredentialSyncOutcome.signerAbsent ? 1 : 0,
      notApplicable: 1,
      outcomes: {id: outcome, neitherId: OZCredentialSyncOutcome.notApplicable},
      errors: error == null ? const {} : {id: error},
    );

    test('a live rule 0 gives true, and a failed or occupied record returns '
        'to pending without an approval', () async {
      for (final start in starts.entries) {
        final reason = start.key.name;
        final after = start.value.$1;
        final (w, record) = await walletWith(
          start.key,
          (w) => w.wallet.queueRule(w.rpc),
        );

        expect(await w.manager.sync(w.id), isTrue, reason: reason);
        expect(await w.stored(), after(record), reason: reason);
        expect(
          simulatedInvocation(
            w.rpc.simulateCalls.single,
          ).args.single.u32!.uint32,
          0,
          reason: reason,
        );

        final (all, allRecord) = await walletWith(
          start.key,
          (w) => w.wallet.queueRule(w.rpc),
        );
        expect(
          await all.manager.syncAll(),
          syncResult(all.id, OZCredentialSyncOutcome.deployed),
          reason: reason,
        );
        expect(await all.stored(), after(allRecord), reason: reason);
      }
    });

    test('rule 0 without the passkey exactly once gives false, and a failed '
        'or occupied record returns to pending', () async {
      for (final start in starts.entries) {
        final (after, outcome) = start.value;
        for (final rule in notHeld.entries) {
          final reason = '${start.key.name}, ${rule.key}';
          final (w, record) = await walletWith(start.key, rule.value);

          expect(await w.manager.sync(w.id), isFalse, reason: reason);
          expect(await w.stored(), after(record), reason: reason);

          final (all, allRecord) = await walletWith(start.key, rule.value);
          expect(
            await all.manager.syncAll(),
            syncResult(all.id, outcome),
            reason: reason,
          );
          expect(await all.stored(), after(allRecord), reason: reason);
        }
      }
    });

    test('a rule read that throws makes the sync throw, emits the sync '
        'failure and leaves the record unchanged', () async {
      for (final status in starts.keys) {
        final reason = status.name;
        final (w, record) = await walletWith(status, ruleReadFails);
        final events = <OZSmartAccountEventCredentialSyncFailed>[];
        w.kit.events.on<OZSmartAccountEventCredentialSyncFailed>(events.add);

        Object? thrown;
        try {
          await w.manager.sync(w.id);
        } catch (e) {
          thrown = e;
        }
        expect(
          thrown,
          isA<SmartAccountTransactionSimulationFailed>(),
          reason: reason,
        );
        expect(events.single.error, same(thrown), reason: reason);
        expect(await w.stored(), record, reason: reason);

        final (all, allRecord) = await walletWith(status, ruleReadFails);
        final result = await all.manager.syncAll();
        expect(
          result.errors[all.id],
          isA<SmartAccountTransactionSimulationFailed>(),
          reason: reason,
        );
        expect(
          result,
          syncResult(
            all.id,
            OZCredentialSyncOutcome.error,
            error: result.errors[all.id],
          ),
          reason: reason,
        );
        expect(await all.stored(), allRecord, reason: reason);
      }
    });
  });

  group('OZCredentialManager.syncAll outcomes', () {
    test('reports and counts every credential, a thrown sync with its error, '
        'and continues', () async {
      final w = _SyncWallet();
      final occupiedWallet = ConnectableWallet(
        deployer: w.wallet.deployer,
        credentialId: Uint8List.fromList(utf8.encode('second-passkey')),
      );
      final creation = walletCreation(
        deployer: occupiedWallet.deployer,
        credentialId: occupiedWallet.credentialId,
        wasmHash: v080AccountWasmHash,
      );
      final neither = OZStoredCredential(
        credentialId: 'AQI',
        publicKey: _testPublicKey(),
        contractId: _contractB,
      );
      final failedAddition = w.addition(
        status: OZCredentialDeploymentStatus.failed,
        error: 'refused',
      );
      final pendingAddition = w.addition(credentialId: 'BAU');
      final unreadable = w.addition(credentialId: 'BAY');
      // syncAll walks storage in insertion order.
      await w.store(w.wallet.approvedRecord());
      await w.store(neither);
      await w.store(
        OZStoredCredential(
          credentialId: occupiedWallet.credentialIdB64,
          publicKey: occupiedWallet.publicKey,
          contractId: occupiedWallet.contractId,
          deploymentTransactionHash: testnetHash(creation),
        ),
      );
      await w.store(failedAddition);
      await w.store(unreadable);
      await w.store(pendingAddition);
      final failure = SmartAccountTransactionException.submissionFailed(
        'rpc down',
      );
      final missingRule = simulationFailing(
        'HostError: Error(Contract, #3000)',
      );
      w.wallet.queueInstance(w.rpc);
      w.wallet.queueRule(w.rpc);
      occupiedWallet.queueInstance(w.rpc);
      w.rpc.getTransactionResponses.add(transactionFound(creation));
      w.wallet.queueInstance(w.rpc);
      w.rpc.simulateResponses.add(missingRule);
      // The unreadable record fails before the pending one is synced.
      w.rpc.ledgerEntriesResponses.add(failure);
      w.wallet.queueInstance(w.rpc);
      w.rpc.simulateResponses.add(missingRule);

      final result = await w.manager.syncAll();

      expect(
        result,
        OZSyncResult(
          deployed: 1,
          pending: 1,
          failed: 1,
          occupied: 1,
          notApplicable: 1,
          outcomes: {
            w.id: OZCredentialSyncOutcome.deployed,
            'AQI': OZCredentialSyncOutcome.notApplicable,
            occupiedWallet.credentialIdB64: OZCredentialSyncOutcome.occupied,
            failedAddition.credentialId: OZCredentialSyncOutcome.failed,
            'BAU': OZCredentialSyncOutcome.pending,
            'BAY': OZCredentialSyncOutcome.error,
          },
          errors: {'BAY': failure},
        ),
      );
    });

    test(
      'syncs the padded and the unpadded entry of one credential once',
      () async {
        final w = _SyncWallet();
        w.rpc.ledgerEntriesDefault = noLedgerEntries();
        for (final id in ['AQI', 'AQI=']) {
          await w.kit.getStorage().save(
            OZStoredCredential(credentialId: id, publicKey: _testPublicKey()),
          );
        }

        final result = await w.manager.syncAll();

        expect(result.outcomes, {'AQI': OZCredentialSyncOutcome.pending});
        expect(result.pending, 1);
        expect(w.rpc.ledgerEntriesCalls, hasLength(1));
      },
    );
  });

  group('OZCredentialManager.deleteCredential by sync outcome', () {
    test('refuses a record whose passkey is a signer of its wallet', () async {
      final w = _SyncWallet();
      await w.store(w.wallet.approvedRecord());
      w.wallet.queueInstance(w.rpc);
      w.wallet.queueRule(w.rpc);

      await expectLater(
        w.manager.deleteCredential(credentialId: w.id),
        throwsA(isA<SmartAccountCredentialInvalid>()),
      );
      expect(await w.stored(), isNotNull);
    });

    test('refuses a record whose sync throws', () async {
      final w = _SyncWallet();
      w.indexerBody = indexerAnswer(
        w.wallet.credentialId,
        complete: false,
        incompleteReasons: ['reducer_errors'],
      );
      await w.store(w.pending());
      w.wallet.queueInstance(w.rpc);

      await expectLater(
        w.manager.deleteCredential(credentialId: w.id),
        throwsA(
          isA<SmartAccountWalletProvenanceUnverified>().having(
            (e) => e.reason,
            'reason',
            SmartAccountWalletProvenanceReason.indexerReducerErrors,
          ),
        ),
      );
      expect(await w.stored(), isNotNull);
    });

    test(
      'deletes a record whose wallet creation can never be verified',
      () async {
        final w = _SyncWallet(indexer: false);
        await w.store(w.pending());
        w.wallet.queueInstance(w.rpc);
        final deleted = <OZSmartAccountEventCredentialDeleted>[];
        w.kit.events.on<OZSmartAccountEventCredentialDeleted>(deleted.add);

        await w.manager.deleteCredential(credentialId: w.id);

        expect(await w.stored(), isNull);
        expect(deleted.single.credentialId, w.id);
      },
    );

    test('deletes an unapproved birth signer record whose verified wallet '
        'does not hold its passkey in rule 0', () async {
      final w = _SyncWallet();
      await w.store(w.pending());
      void queueSync() {
        w.wallet.queueInstance(w.rpc);
        w.wallet.queueCreation(w.rpc);
        w.rpc.simulateResponses.add(
          simulationFailing('HostError: Error(Contract, #3000)'),
        );
      }

      queueSync();
      expect(await w.manager.sync(w.id), isFalse);
      queueSync();
      final deleted = <OZSmartAccountEventCredentialDeleted>[];
      w.kit.events.on<OZSmartAccountEventCredentialDeleted>(deleted.add);

      await w.manager.deleteCredential(credentialId: w.id);

      expect(await w.stored(), isNull);
      expect(deleted.single.credentialId, w.id);
    });

    test('refuses an unapproved birth signer record whose rule read '
        'throws', () async {
      final w = _SyncWallet();
      final record = w.pending();
      await w.store(record);
      void queueSync() {
        w.wallet.queueInstance(w.rpc);
        w.wallet.queueCreation(w.rpc);
        w.rpc.simulateResponses.add(
          simulationFailing('HostError: Error(WasmVm, InvalidAction)'),
        );
      }

      queueSync();
      await expectLater(
        w.manager.sync(w.id),
        throwsA(isA<SmartAccountTransactionSimulationFailed>()),
      );
      queueSync();

      await expectLater(
        w.manager.deleteCredential(credentialId: w.id),
        throwsA(isA<SmartAccountTransactionSimulationFailed>()),
      );
      expect(await w.stored(), record);
    });

    test('names clearAll when the record cannot be read', () async {
      final faulting = _FaultingStorageAdapter(getError: Exception('corrupt'));
      final manager = OZCredentialManager(FakePipelineKit(storage: faulting));

      await expectLater(
        manager.deleteCredential(credentialId: 'AQI'),
        throwsA(
          isA<SmartAccountStorageReadFailed>().having(
            (e) => e.message,
            'message',
            contains('clearAll()'),
          ),
        ),
      );
    });
  });

  group('OZCredentialManager.clearAll resets the connection', () {
    test('emits no event without a connection', () async {
      final ctx = _newKitWithManager();
      final disconnected = <OZSmartAccountEventWalletDisconnected>[];
      ctx.kit.events.on<OZSmartAccountEventWalletDisconnected>(
        disconnected.add,
      );

      await ctx.manager.clearAll();

      expect(disconnected, isEmpty);
    });

    test(
      'a failing session clear still ends the connection and throws',
      () async {
        final storage = _FaultingStorageAdapter(
          clearSessionError: Exception('keychain locked'),
        );
        final kit = FakePipelineKit(storage: storage)
          ..setConnected(credentialId: 'AQI', contractId: _contractA);
        await storage.save(
          OZStoredCredential(credentialId: 'AQI', publicKey: _testPublicKey()),
        );

        await expectLater(
          OZCredentialManager(kit).clearAll(),
          throwsA(isA<SmartAccountStorageWriteFailed>()),
        );
        expect(await storage.getAll(), isEmpty);
        expect(kit.isConnected, isFalse);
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
      final ctx = _newKitWithManager();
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

      final kit = FakePipelineKit(storage: faulting);
      final manager = OZCredentialManager(kit);

      await expectLater(
        manager.deleteCredential(credentialId: 'del-fault000'),
        throwsA(isA<SmartAccountStorageWriteFailed>()),
      );
    });

    test(
      'storage delete throws generic Exception wraps as SmartAccountStorageWriteFailed',
      () async {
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

        final kit = FakePipelineKit(storage: faulting);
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

    test('SyncResult_equalityAndHashCode', () {
      const a = OZSyncResult(deployed: 1, pending: 2, failed: 3);
      const b = OZSyncResult(deployed: 1, pending: 2, failed: 3);
      const c = OZSyncResult(deployed: 0, pending: 2, failed: 3);

      expect(a, equals(b));
      expect(a.hashCode, equals(b.hashCode));
      expect(a == c, isFalse);
      expect(a == 'not-a-result', isFalse);
    });

    test('SyncResult equality covers every count, outcome and error', () {
      final error = Exception('rpc down');
      OZSyncResult result({
        int occupied = 1,
        int signerAbsent = 1,
        int notApplicable = 1,
        OZCredentialSyncOutcome outcome = OZCredentialSyncOutcome.error,
        Object? failure,
      }) => OZSyncResult(
        deployed: 0,
        pending: 0,
        failed: 0,
        occupied: occupied,
        signerAbsent: signerAbsent,
        notApplicable: notApplicable,
        outcomes: {'AQI': outcome},
        errors: {'AQI': failure ?? error},
      );

      expect(result(), result());
      expect(result().hashCode, result().hashCode);
      for (final other in [
        result(occupied: 0),
        result(signerAbsent: 0),
        result(notApplicable: 0),
        result(outcome: OZCredentialSyncOutcome.pending),
        result(failure: Exception('other')),
      ]) {
        expect(result() == other, isFalse, reason: '$other');
      }
      expect(
        result().toString(),
        'OZSyncResult(deployed: 0, pending: 0, failed: 0, occupied: 1, '
        'signerAbsent: 1, notApplicable: 1, errors: 1)',
      );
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
    this.clearSessionError,
  });

  final Exception? saveError;
  final Exception? getError;
  final OZStoredCredential? getResult;
  final Exception? getByContractError;
  final Exception? getAllError;
  final Exception? deleteError;
  final Exception? updateError;
  final Exception? clearSessionError;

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
  Future<void> clearSession() async {
    final err = clearSessionError;
    if (err != null) throw err;
    await _delegate.clearSession();
  }
}

// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/src/smartaccount/oz/oz_storage_serialization.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

void main() {
  test('deployment hash survives serialization and partial updates', () async {
    final old = SerializableCredential.fromJson({
      'credentialId': 'hash-record',
      'publicKeyHex': '04aa',
      'createdAt': 1,
    }).toStoredCredential();
    expect(old.deploymentTransactionHash, isNull);
    final stored = old.applyUpdate(
      const OZStoredCredentialUpdate(deploymentTransactionHash: 'first'),
    );
    final json = stored.toSerializable().toJson();
    expect(json['deploymentTransactionHash'], 'first');
    final restored = SerializableCredential.fromJson(json).toStoredCredential();
    expect(restored.deploymentTransactionHash, 'first');
    expect(restored, stored);
    expect(restored.hashCode, stored.hashCode);
    expect(restored, isNot(old));
    expect(restored.hashCode, isNot(old.hashCode));
    final adapter = OZInMemoryStorageAdapter();
    await adapter.save(restored);
    await adapter.update(
      old.credentialId,
      const OZStoredCredentialUpdate(nickname: 'renamed'),
    );
    expect(
      (await adapter.get(old.credentialId))!.deploymentTransactionHash,
      'first',
    );
    await adapter.update(
      old.credentialId,
      const OZStoredCredentialUpdate(deploymentTransactionHash: 'second'),
    );
    expect(
      (await adapter.get(old.credentialId))!.deploymentTransactionHash,
      'second',
    );
  });
  group('_statusFromName via SerializableCredential.toStoredCredential', () {
    test('knownStatus_pending_roundTrips', () {
      final cred = SerializableCredential(
        credentialId: 'cred-001',
        publicKeyHex: '04' + ('aa' * 32),
        deploymentStatus: 'pending',
        createdAt: 1700000000000,
      );
      final stored = cred.toStoredCredential();
      expect(stored.deploymentStatus.name, 'pending');
    });

    test('knownStatus_failed_roundTrips', () {
      final cred = SerializableCredential(
        credentialId: 'cred-001',
        publicKeyHex: '04' + ('aa' * 32),
        deploymentStatus: 'failed',
        createdAt: 1700000000000,
      );
      final stored = cred.toStoredCredential();
      expect(stored.deploymentStatus.name, 'failed');
    });

    test('newStatusesAndRecordFields_roundTrip', () {
      for (final status in [
        OZCredentialDeploymentStatus.deployed,
        OZCredentialDeploymentStatus.occupied,
      ]) {
        final stored = SerializableCredential(
          credentialId: 'cred-001',
          publicKeyHex: '04' + ('aa' * 64),
          deploymentStatus: status.name,
          contextRuleId: 2,
          birthWasmHash: 'bb' * 32,
          createdAt: 1700000000000,
        ).toStoredCredential();
        final json = stored.toSerializable().toJson();
        expect(json['deploymentStatus'], status.name);
        expect(json['contextRuleId'], 2);
        expect(json['birthWasmHash'], 'bb' * 32);
        expect(
          SerializableCredential.fromJson(json).toStoredCredential(),
          stored,
        );
      }
    });

    test('recordOfEarlierRelease_decodesUnapproved', () {
      // JSON written by 3.13.0: no contextRuleId, no birthWasmHash.
      final stored = SerializableCredential.fromJson({
        'credentialId': 'cred-001',
        'publicKeyHex': '04' + ('aa' * 64),
        'contractId':
            'CAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAD2KM',
        'deploymentStatus': 'pending',
        'createdAt': 1700000000000,
        'isPrimary': true,
      }).toStoredCredential();
      expect(stored.deploymentStatus, OZCredentialDeploymentStatus.pending);
      expect(stored.contextRuleId, isNull);
      expect(stored.birthWasmHash, isNull);
      expect(
        stored.toSerializable().toJson().containsKey('contextRuleId'),
        isFalse,
      );
    });

    test('contextRuleId_wrongType_throwsFormatException', () {
      expect(
        () => SerializableCredential.fromJson({
          'credentialId': 'cred-001',
          'publicKeyHex': '04' + ('aa' * 64),
          'createdAt': 1700000000000,
          'contextRuleId': '2',
        }),
        throwsA(isA<FormatException>()),
      );
    });

    test('unknownStatus_throwsArgumentError', () {
      final cred = SerializableCredential(
        credentialId: 'cred-001',
        publicKeyHex: '04' + ('aa' * 32),
        deploymentStatus: 'not_a_real_status',
        createdAt: 1700000000000,
      );
      expect(() => cred.toStoredCredential(), throwsArgumentError);
    });
  });

  group('SerializableCredential.fromJson nullable helpers', () {
    test('nullableString_wrongType_throwsFormatException', () {
      final json = <String, dynamic>{
        'credentialId': 'cred-001',
        'publicKeyHex': '04' + ('aa' * 32),
        'createdAt': 1700000000000,
        'nickname': 42, // wrong type — should be String or null
      };
      expect(
        () => SerializableCredential.fromJson(json),
        throwsA(isA<FormatException>()),
      );
    });

    test('nullableInt_wrongType_throwsFormatException', () {
      final json = <String, dynamic>{
        'credentialId': 'cred-001',
        'publicKeyHex': '04' + ('aa' * 32),
        'createdAt': 1700000000000,
        'lastUsedAt': 'not-an-int', // wrong type
      };
      expect(
        () => SerializableCredential.fromJson(json),
        throwsA(isA<FormatException>()),
      );
    });

    test('nullableBool_wrongType_throwsFormatException', () {
      final json = <String, dynamic>{
        'credentialId': 'cred-001',
        'publicKeyHex': '04' + ('aa' * 32),
        'createdAt': 1700000000000,
        'backedUp': 'yes', // wrong type — should be bool or null
      };
      expect(
        () => SerializableCredential.fromJson(json),
        throwsA(isA<FormatException>()),
      );
    });

    test('nullableStringList_wrongType_throwsFormatException', () {
      final json = <String, dynamic>{
        'credentialId': 'cred-001',
        'publicKeyHex': '04' + ('aa' * 32),
        'createdAt': 1700000000000,
        'transports': 'internal', // wrong type — should be List or null
      };
      expect(
        () => SerializableCredential.fromJson(json),
        throwsA(isA<FormatException>()),
      );
    });

    test('nullableString_null_returnsNull', () {
      final json = <String, dynamic>{
        'credentialId': 'cred-001',
        'publicKeyHex': '04' + ('aa' * 32),
        'createdAt': 1700000000000,
        'nickname': null,
      };
      final cred = SerializableCredential.fromJson(json);
      expect(cred.nickname, isNull);
    });

    test('nullableStringList_null_returnsNull', () {
      final json = <String, dynamic>{
        'credentialId': 'cred-001',
        'publicKeyHex': '04' + ('aa' * 32),
        'createdAt': 1700000000000,
        'transports': null,
      };
      final cred = SerializableCredential.fromJson(json);
      expect(cred.transports, isNull);
    });
  });

  group('SerializableSession.fromJson nullable helpers', () {
    test('session_missingCredentialId_throwsFormatException', () {
      final json = <String, dynamic>{
        'contractId':
            'CAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAD2KM',
        'connectedAt': 1700000000000,
        'expiresAt': 1700604800000,
      };
      expect(
        () => SerializableSession.fromJson(json),
        throwsA(isA<FormatException>()),
      );
    });

    test('session_missingContractId_throwsFormatException', () {
      final json = <String, dynamic>{
        'credentialId': 'cred-001',
        'connectedAt': 1700000000000,
        'expiresAt': 1700604800000,
      };
      expect(
        () => SerializableSession.fromJson(json),
        throwsA(isA<FormatException>()),
      );
    });

    test('session_missingConnectedAt_throwsFormatException', () {
      final json = <String, dynamic>{
        'credentialId': 'cred-001',
        'contractId':
            'CAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAD2KM',
        'expiresAt': 1700604800000,
      };
      expect(
        () => SerializableSession.fromJson(json),
        throwsA(isA<FormatException>()),
      );
    });

    test('session_missingExpiresAt_throwsFormatException', () {
      final json = <String, dynamic>{
        'credentialId': 'cred-001',
        'contractId':
            'CAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAD2KM',
        'connectedAt': 1700000000000,
      };
      expect(
        () => SerializableSession.fromJson(json),
        throwsA(isA<FormatException>()),
      );
    });

    test('session_roundTrip_allFieldsPreserved', () {
      final session = SerializableSession(
        credentialId: 'cred-001',
        contractId: 'CAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAD2KM',
        connectedAt: 1700000000000,
        expiresAt: 1700604800000,
      );
      final json = session.toJson();
      final decoded = SerializableSession.fromJson(json);
      expect(decoded.credentialId, session.credentialId);
      expect(decoded.contractId, session.contractId);
      expect(decoded.connectedAt, session.connectedAt);
      expect(decoded.expiresAt, session.expiresAt);
    });
  });

  group('CredentialIndex.fromJson', () {
    test('missingIds_throwsFormatException', () {
      expect(
        () => CredentialIndex.fromJson(<String, dynamic>{}),
        throwsA(isA<FormatException>()),
      );
    });

    test('nonListIds_throwsFormatException', () {
      expect(
        () => CredentialIndex.fromJson(<String, dynamic>{'ids': 'not-a-list'}),
        throwsA(isA<FormatException>()),
      );
    });

    test('emptyList_succeeds', () {
      final index = CredentialIndex.fromJson(<String, dynamic>{
        'ids': <dynamic>[],
      });
      expect(index.ids, isEmpty);
    });

    test('populatedList_roundTrips', () {
      final original = const CredentialIndex(ids: <String>['cred-1', 'cred-2']);
      final decoded = CredentialIndex.fromJson(original.toJson());
      expect(decoded.ids, <String>['cred-1', 'cred-2']);
    });
  });
}

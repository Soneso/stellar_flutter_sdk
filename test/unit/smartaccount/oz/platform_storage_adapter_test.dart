// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'package:convert/convert.dart' as convert;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channelName =
      'com.soneso.stellar_flutter_sdk/smartaccount/storage.test';

  late MethodChannel channel;
  late List<MethodCall> recordedCalls;
  late Object? Function(MethodCall call) handler;

  setUp(() {
    channel = const MethodChannel(channelName);
    recordedCalls = <MethodCall>[];
    handler = (MethodCall call) => null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
          recordedCalls.add(call);
          return handler(call);
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  OZPlatformStorageAdapter newAdapter() =>
      OZPlatformStorageAdapter(methodChannel: channel);

  Uint8List bytes(List<int> values) => Uint8List.fromList(values);

  OZStoredCredential sampleCredential({
    String id = 'cred-001',
    String? contractId =
        'CBCD0000000000000000000000000000000000000000000000000000',
    bool primary = true,
  }) {
    return OZStoredCredential(
      credentialId: id,
      publicKey: bytes(List<int>.generate(65, (i) => i & 0xff)),
      contractId: contractId,
      deploymentStatus: OZCredentialDeploymentStatus.pending,
      createdAt: 1700000000000,
      lastUsedAt: 1700001000000,
      nickname: 'Test Device',
      isPrimary: primary,
      transports: const <String>['internal'],
      deviceType: 'multiDevice',
      backedUp: true,
    );
  }

  Map<String, Object?> credentialJson(OZStoredCredential credential) {
    return <String, Object?>{
      'credentialId': credential.credentialId,
      'publicKeyHex': convert.hex.encode(credential.publicKey),
      if (credential.contractId != null) 'contractId': credential.contractId,
      'deploymentStatus': credential.deploymentStatus.name,
      if (credential.deploymentError != null)
        'deploymentError': credential.deploymentError,
      if (credential.contextRuleId != null)
        'contextRuleId': credential.contextRuleId,
      if (credential.birthWasmHash != null)
        'birthWasmHash': credential.birthWasmHash,
      'createdAt': credential.createdAt,
      if (credential.lastUsedAt != null) 'lastUsedAt': credential.lastUsedAt,
      if (credential.nickname != null) 'nickname': credential.nickname,
      'isPrimary': credential.isPrimary,
      if (credential.transports != null)
        'transports': List<String>.from(credential.transports!),
      if (credential.deviceType != null) 'deviceType': credential.deviceType,
      if (credential.backedUp != null) 'backedUp': credential.backedUp,
    };
  }

  Map<String, Object?> sessionJson(OZStoredSession session) {
    return <String, Object?>{
      'credentialId': session.credentialId,
      'contractId': session.contractId,
      'connectedAt': session.connectedAt,
      'expiresAt': session.expiresAt,
    };
  }

  group('save / get', () {
    test(
      'deployment hash crosses save get and update channel payloads',
      () async {
        Map<String, Object?>? wire;
        handler = (call) {
          final args = (call.arguments as Map).cast<String, Object?>();
          if (call.method == 'storage.save') {
            wire = (args['credential'] as Map).cast<String, Object?>();
            expect(wire!['deploymentTransactionHash'], 'deployment-hash');
          } else if (call.method == 'storage.update') {
            final updates = (args['updates'] as Map).cast<String, Object?>();
            wire!.addAll(updates);
          } else if (call.method == 'storage.get') {
            return wire;
          }
          return null;
        };
        final adapter = newAdapter();
        await adapter.save(
          sampleCredential().copyWith(
            deploymentTransactionHash: 'deployment-hash',
          ),
        );
        expect(
          (await adapter.get('cred-001'))!.deploymentTransactionHash,
          'deployment-hash',
        );
        await adapter.update(
          'cred-001',
          const OZStoredCredentialUpdate(deploymentTransactionHash: 'next'),
        );
        expect(
          (await adapter.get('cred-001'))!.deploymentTransactionHash,
          'next',
        );
        await adapter.update(
          'cred-001',
          const OZStoredCredentialUpdate(nickname: 'renamed'),
        );
        expect(
          (await adapter.get('cred-001'))!.deploymentTransactionHash,
          'next',
        );
        wire!.remove('deploymentTransactionHash');
        expect(
          (await adapter.get('cred-001'))!.deploymentTransactionHash,
          isNull,
        );
      },
    );
    test('save round trip marshals credential map', () async {
      final credential = sampleCredential();
      handler = (call) {
        expect(call.method, 'storage.save');
        final args = (call.arguments as Map).cast<String, Object?>();
        final wire = (args['credential'] as Map).cast<String, Object?>();
        expect(wire['credentialId'], 'cred-001');
        expect(wire['publicKeyHex'], isA<String>());
        expect(wire['contractId'], isNotNull);
        expect(wire['deploymentStatus'], 'pending');
        expect(wire['isPrimary'], true);
        expect(wire['transports'], <String>['internal']);
        return null;
      };

      await newAdapter().save(credential);
      expect(recordedCalls, hasLength(1));
    });

    test('get returns typed credential when present', () async {
      final credential = sampleCredential();
      handler = (call) {
        expect(call.method, 'storage.get');
        final args = (call.arguments as Map).cast<String, Object?>();
        expect(args['credentialId'], 'cred-001');
        return credentialJson(credential);
      };

      final loaded = await newAdapter().get('cred-001');
      expect(loaded, equals(credential));
    });

    test('get returns null when not found', () async {
      handler = (call) => null;

      final loaded = await newAdapter().get('missing-credential');
      expect(loaded, isNull);
    });

    test('new statuses and record fields cross the channel', () async {
      Map<String, Object?>? wire;
      handler = (call) {
        final args = (call.arguments as Map).cast<String, Object?>();
        if (call.method == 'storage.save') {
          wire = (args['credential'] as Map).cast<String, Object?>();
          return null;
        }
        return wire;
      };
      final adapter = newAdapter();
      for (final status in [
        OZCredentialDeploymentStatus.deployed,
        OZCredentialDeploymentStatus.occupied,
      ]) {
        final credential = sampleCredential().copyWith(
          deploymentStatus: status,
          contextRuleId: 4,
          birthWasmHash: 'ab' * 32,
        );
        await adapter.save(credential);
        expect(wire!['deploymentStatus'], status.name);
        expect(wire!['contextRuleId'], 4);
        expect(wire!['birthWasmHash'], 'ab' * 32);
        expect(await adapter.get('cred-001'), credential);
      }
    });

    test('get throws a typed read failure for an undecodable entry', () async {
      handler = (call) => <String, Object?>{
        ...credentialJson(sampleCredential()),
        'deploymentStatus': 'not_a_status',
      };

      await expectLater(
        newAdapter().get('cred-001'),
        throwsA(
          isA<SmartAccountStorageReadFailed>().having(
            (e) => e.message,
            'message',
            contains('credential:cred-001'),
          ),
        ),
      );
    });
  });

  group('getByContract / getAll', () {
    test('getByContract filters', () async {
      final c1 = sampleCredential(id: 'cred-1');
      final c2 = sampleCredential(id: 'cred-2');
      handler = (call) {
        expect(call.method, 'storage.getByContract');
        final args = (call.arguments as Map).cast<String, Object?>();
        expect(args['contractId'], isNotEmpty);
        return <Object?>[credentialJson(c1), credentialJson(c2)];
      };

      final loaded = await newAdapter().getByContract(c1.contractId!);
      expect(loaded, hasLength(2));
      expect(loaded.map((c) => c.credentialId), <String>['cred-1', 'cred-2']);
    });

    test('list reads throw a typed read failure for a corrupt entry', () async {
      for (final corrupt in <Object?>[
        <String, Object?>{'credentialId': 'cred-2'},
        'not a map',
      ]) {
        handler = (call) => <Object?>[
          credentialJson(sampleCredential(id: 'cred-1')),
          corrupt,
        ];
        final adapter = newAdapter();
        await expectLater(
          adapter.getAll(),
          throwsA(isA<SmartAccountStorageReadFailed>()),
        );
        await expectLater(
          adapter.getByContract('CBCD'),
          throwsA(isA<SmartAccountStorageReadFailed>()),
        );
      }
    });

    test('getAll returns empty list when none', () async {
      handler = (call) {
        expect(call.method, 'storage.getAll');
        return <Object?>[];
      };

      final loaded = await newAdapter().getAll();
      expect(loaded, isEmpty);
    });
  });

  group('delete / clear', () {
    test('delete invokes storage.delete channel', () async {
      handler = (call) {
        expect(call.method, 'storage.delete');
        final args = (call.arguments as Map).cast<String, Object?>();
        expect(args['credentialId'], 'cred-001');
        return null;
      };

      await newAdapter().delete('cred-001');
      expect(recordedCalls, hasLength(1));
    });

    test('clear invokes storage.clear channel', () async {
      handler = (call) {
        expect(call.method, 'storage.clear');
        return null;
      };

      await newAdapter().clear();
      expect(recordedCalls, hasLength(1));
    });
  });

  group('update', () {
    test('marshals partial updates only non null fields', () async {
      handler = (call) {
        expect(call.method, 'storage.update');
        final args = (call.arguments as Map).cast<String, Object?>();
        expect(args['credentialId'], 'cred-001');
        final updates = (args['updates'] as Map).cast<String, Object?>();
        expect(updates['contractId'], 'C-NEW');
        expect(updates['lastUsedAt'], 1700002000000);
        expect(updates['transports'], <String>['internal', 'hybrid']);
        expect(updates.containsKey('isPrimary'), false);
        expect(updates.containsKey('deploymentError'), false);
        return null;
      };

      await newAdapter().update(
        'cred-001',
        const OZStoredCredentialUpdate(
          contractId: 'C-NEW',
          lastUsedAt: 1700002000000,
          transports: <String>['internal', 'hybrid'],
        ),
      );
    });

    test('CREDENTIAL_NOT_FOUND rethrows typed', () async {
      handler = (call) {
        throw PlatformException(
          code: 'CREDENTIAL_NOT_FOUND',
          message: 'Credential not found: cred-001',
        );
      };

      try {
        await newAdapter().update(
          'cred-001',
          const OZStoredCredentialUpdate(nickname: 'New nickname'),
        );
        fail('expected SmartAccountCredentialNotFound');
      } on SmartAccountCredentialNotFound catch (e) {
        expect(e.code.code, 3001);
        expect(e.message, contains('cred-001'));
        expect(e.cause, isA<PlatformException>());
      }
    });

    test('STORAGE_READ_FAILED for corruption rethrows typed', () async {
      handler = (call) {
        throw PlatformException(
          code: 'STORAGE_READ_FAILED',
          message: 'Corrupted JSON during update',
        );
      };

      try {
        await newAdapter().update(
          'cred-001',
          const OZStoredCredentialUpdate(nickname: 'New'),
        );
        fail('expected SmartAccountStorageReadFailed');
      } on SmartAccountStorageReadFailed catch (e) {
        expect(e.code.code, 8001);
        expect(e.message, contains('credential:cred-001'));
      }
    });
  });

  group('session operations', () {
    test('save session round trip', () async {
      final session = OZStoredSession(
        credentialId: 'cred-1',
        contractId: 'CBCD000',
        connectedAt: 1700000000000,
        expiresAt: 1700604800000,
      );
      handler = (call) {
        if (call.method == 'storage.saveSession') {
          final args = (call.arguments as Map).cast<String, Object?>();
          final wire = (args['session'] as Map).cast<String, Object?>();
          expect(wire['credentialId'], 'cred-1');
          expect(wire['contractId'], 'CBCD000');
          expect(wire['connectedAt'], 1700000000000);
          expect(wire['expiresAt'], 1700604800000);
          return null;
        }
        if (call.method == 'storage.getSession') {
          return sessionJson(session);
        }
        fail('unexpected method ${call.method}');
      };

      final adapter = newAdapter();
      await adapter.saveSession(session);
      final loaded = await adapter.getSession();
      expect(loaded, equals(session));
    });

    test('get session returns an expired session', () async {
      const expired = OZStoredSession(
        credentialId: 'cred-1',
        contractId: 'CBCD000',
        connectedAt: 1000,
        expiresAt: 2000,
      );
      handler = (call) {
        expect(call.method, 'storage.getSession');
        return sessionJson(expired);
      };

      final loaded = await newAdapter().getSession();
      expect(loaded, expired);
      expect(loaded!.isExpired, isTrue);
    });

    test('get session throws a typed read failure when undecodable', () async {
      handler = (call) => <String, Object?>{'credentialId': 'cred-1'};

      await expectLater(
        newAdapter().getSession(),
        throwsA(
          isA<SmartAccountStorageReadFailed>().having(
            (e) => e.message,
            'message',
            contains('session'),
          ),
        ),
      );
    });
  });

  group('PlatformException error paths', () {
    test(
      'save PlatformException maps to SmartAccountStorageWriteFailed',
      () async {
        handler = (_) {
          throw PlatformException(
            code: 'STORAGE_WRITE_FAILED',
            message: 'disk full',
          );
        };
        try {
          await newAdapter().save(sampleCredential());
          fail('expected SmartAccountStorageWriteFailed');
        } on SmartAccountStorageWriteFailed catch (e) {
          expect(e.cause, isA<PlatformException>());
        }
      },
    );

    test(
      'get PlatformException maps to SmartAccountStorageReadFailed',
      () async {
        handler = (_) {
          throw PlatformException(
            code: 'STORAGE_READ_FAILED',
            message: 'io error',
          );
        };
        try {
          await newAdapter().get('cred-001');
          fail('expected SmartAccountStorageReadFailed');
        } on SmartAccountStorageReadFailed catch (e) {
          expect(e.cause, isA<PlatformException>());
        }
      },
    );

    test(
      'getByContract PlatformException maps to SmartAccountStorageReadFailed',
      () async {
        final input = KeyPair.random().secretSeed;
        handler = (_) => throw PlatformException(
          code: 'STORAGE_READ_FAILED',
          message: 'io error',
        );
        Object? failure;
        try {
          await newAdapter().getByContract(input);
        } catch (e) {
          failure = e;
        }
        expect(failure.runtimeType == SmartAccountStorageReadFailed, isTrue);
        final error = failure as SmartAccountStorageReadFailed;
        expect(error.message.contains(input), isFalse);
        expect(error.message.contains('a secret seed (S...)'), isTrue);
        expect(error.cause, isA<PlatformException>());
      },
    );

    test(
      'getAll PlatformException maps to SmartAccountStorageReadFailed',
      () async {
        handler = (_) {
          throw PlatformException(
            code: 'STORAGE_READ_FAILED',
            message: 'io error',
          );
        };
        try {
          await newAdapter().getAll();
          fail('expected SmartAccountStorageReadFailed');
        } on SmartAccountStorageReadFailed catch (e) {
          expect(e.cause, isA<PlatformException>());
        }
      },
    );

    test(
      'delete PlatformException maps to SmartAccountStorageWriteFailed',
      () async {
        handler = (_) {
          throw PlatformException(
            code: 'STORAGE_WRITE_FAILED',
            message: 'locked',
          );
        };
        try {
          await newAdapter().delete('cred-001');
          fail('expected SmartAccountStorageWriteFailed');
        } on SmartAccountStorageWriteFailed catch (e) {
          expect(e.cause, isA<PlatformException>());
        }
      },
    );

    test(
      'clear PlatformException maps to SmartAccountStorageWriteFailed',
      () async {
        handler = (_) {
          throw PlatformException(
            code: 'STORAGE_WRITE_FAILED',
            message: 'locked',
          );
        };
        try {
          await newAdapter().clear();
          fail('expected SmartAccountStorageWriteFailed');
        } on SmartAccountStorageWriteFailed catch (e) {
          expect(e.cause, isA<PlatformException>());
        }
      },
    );

    test(
      'saveSession PlatformException maps to SmartAccountStorageWriteFailed',
      () async {
        handler = (_) {
          throw PlatformException(
            code: 'STORAGE_WRITE_FAILED',
            message: 'locked',
          );
        };
        try {
          await newAdapter().saveSession(
            OZStoredSession(
              credentialId: 'c',
              contractId: 'C',
              connectedAt: 1700000000000,
              expiresAt: 1700604800000,
            ),
          );
          fail('expected SmartAccountStorageWriteFailed');
        } on SmartAccountStorageWriteFailed catch (e) {
          expect(e.cause, isA<PlatformException>());
        }
      },
    );

    test(
      'getSession PlatformException maps to SmartAccountStorageReadFailed',
      () async {
        handler = (_) {
          throw PlatformException(
            code: 'STORAGE_READ_FAILED',
            message: 'io error',
          );
        };
        try {
          await newAdapter().getSession();
          fail('expected SmartAccountStorageReadFailed');
        } on SmartAccountStorageReadFailed catch (e) {
          expect(e.cause, isA<PlatformException>());
        }
      },
    );

    test(
      'clearSession PlatformException maps to SmartAccountStorageWriteFailed',
      () async {
        handler = (_) {
          throw PlatformException(
            code: 'STORAGE_WRITE_FAILED',
            message: 'locked',
          );
        };
        try {
          await newAdapter().clearSession();
          fail('expected SmartAccountStorageWriteFailed');
        } on SmartAccountStorageWriteFailed catch (e) {
          expect(e.cause, isA<PlatformException>());
        }
      },
    );

    test(
      'unmapped PlatformException code maps to SmartAccountStorageWriteFailed',
      () async {
        handler = (_) {
          throw PlatformException(code: 'SOMETHING_UNEXPECTED', message: 'bug');
        };
        try {
          await newAdapter().save(sampleCredential());
          fail('expected SmartAccountStorageWriteFailed');
        } on SmartAccountStorageWriteFailed catch (e) {
          expect(e.cause, isA<PlatformException>());
        }
      },
    );
  });
}

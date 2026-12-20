// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/src/smartaccount/oz/oz_validation.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

const String _kValidContractId =
    'CAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAD2KM';

const String _kVerifierContract =
    'CB26VN37RCVNTHJZDEPK6IRO2MMTS3Z2IEO5JD5BINY2OOJ5KKJG7NKY';

const String _kAccountAddress =
    'GA7QYNF7SOWQ3GLR2BGMZEHXAVIRZA4KVWLTJJFC7MGXUA74P7UJVSGZ';

Uint8List _keyData(int length) =>
    Uint8List.fromList(List<int>.filled(length, 0x01));

void main() {
  group('requireContractAddress', () {
    test('test_requireContractAddress_validC_address_returnsNoThrow', () {
      expect(
        () => requireContractAddress(
          _kValidContractId,
          fieldName: 'policyAddress',
        ),
        returnsNormally,
      );
    });

    test(
      'address validation preserves invalidAddress and omits secret seeds',
      () async {
        SmartAccountInvalidAddress? captured;
        try {
          requireContractAddress(
            'not-a-valid-address',
            fieldName: 'policyAddress',
          );
          fail('Expected SmartAccountInvalidAddress to be thrown');
        } on SmartAccountInvalidAddress catch (e) {
          captured = e;
        }
        expect(captured, isA<SmartAccountInvalidAddress>());
        final exception = captured;
        expect(exception.code, SmartAccountErrorCode.invalidAddress);
        expect(exception.code.code, 7001);
        expect(
          exception.message,
          'policyAddress must be a valid contract address (C...), '
          'got: not-a-valid-address',
        );

        for (final (name, type, invoke) in [
          (
            'contract validation',
            SmartAccountInvalidAddress,
            (String input) async {
              requireContractAddress(input, fieldName: 'target');
            },
          ),
          (
            'stellar validation',
            SmartAccountInvalidAddress,
            (String input) async {
              requireStellarAddress(input, fieldName: 'recipient');
            },
          ),
        ]) {
          final input = KeyPair.random().secretSeed;
          Object? failure;
          try {
            await invoke(input);
          } catch (e) {
            failure = e;
          }
          expect(failure.runtimeType == type, isTrue, reason: name);
          final error = failure as SmartAccountException;
          expect(error.message.contains(input), isFalse, reason: name);
          expect(
            error.message.contains('a secret seed (S...)'),
            isTrue,
            reason: name,
          );
        }
      },
    );
  });

  group('requireStellarAddress', () {
    test('test_requireStellarAddress_validG_address_returnsNoThrow', () {
      final accountId = KeyPair.random().accountId;
      expect(
        () => requireStellarAddress(accountId, fieldName: 'recipient'),
        returnsNormally,
      );
    });

    test('test_requireStellarAddress_validC_address_returnsNoThrow', () {
      expect(
        () => requireStellarAddress(_kValidContractId, fieldName: 'recipient'),
        returnsNormally,
      );
    });

    test(
      'test_requireStellarAddress_muxedM_address_throwsInvalidAddress7001',
      () {
        final muxed = MuxedAccount(
          KeyPair.random().accountId,
          BigInt.from(1234),
        );
        final muxedAddress = muxed.accountId;
        expect(
          muxedAddress.startsWith('M'),
          isTrue,
          reason: 'Test fixture must produce an M-prefixed muxed address',
        );

        SmartAccountInvalidAddress? captured;
        try {
          requireStellarAddress(muxedAddress, fieldName: 'recipient');
          fail('Expected SmartAccountInvalidAddress to be thrown');
        } on SmartAccountInvalidAddress catch (e) {
          captured = e;
        }
        expect(captured, isA<SmartAccountInvalidAddress>());
        final exception = captured;
        expect(exception.code, SmartAccountErrorCode.invalidAddress);
        expect(exception.code.code, 7001);
        expect(
          exception.message,
          'recipient must be a valid Stellar address (G... or C...), '
          'got: $muxedAddress',
        );
      },
    );
  });

  group('isLocalhostUrl', () {
    test(
      'test_isLocalhostUrl_localhost_root_localhost_port_localhost_path_accepted_localhostEvilCom_rejected_https_rejected',
      () {
        expect(
          isLocalhostUrl('http://localhost'),
          isTrue,
          reason: 'bare localhost should be accepted',
        );
        expect(
          isLocalhostUrl('http://localhost:8080'),
          isTrue,
          reason: 'localhost with port should be accepted',
        );
        expect(
          isLocalhostUrl('http://localhost/api'),
          isTrue,
          reason: 'localhost with path should be accepted',
        );
        expect(
          isLocalhostUrl('http://localhost.evil.com'),
          isFalse,
          reason: 'localhost.evil.com boundary attack should be rejected',
        );
        expect(
          isLocalhostUrl('https://localhost'),
          isFalse,
          reason: 'https scheme should be rejected',
        );
        expect(
          isLocalhostUrl('http://example.com'),
          isFalse,
          reason: 'non-localhost host should be rejected',
        );
      },
    );

    test('testIsLocalhostUrl_userinfoBypass_rejected', () {
      expect(
        isLocalhostUrl('http://localhost:8080@evil.com/'),
        isFalse,
        reason:
            'userinfo-smuggled host (localhost:8080 as userinfo) must be rejected',
      );
      expect(
        isLocalhostUrl('http://localhost@evil.com'),
        isFalse,
        reason:
            'userinfo-smuggled host (localhost as userinfo) must be rejected',
      );
      expect(
        isLocalhostUrl('http://localhost:1@evil.com/'),
        isFalse,
        reason:
            'userinfo-smuggled host (localhost:1 as userinfo) must be rejected',
      );
    });

    test('testIsLocalhostUrl_loopbackHosts_accepted', () {
      expect(
        isLocalhostUrl('http://127.0.0.1'),
        isTrue,
        reason: 'IPv4 loopback should be accepted',
      );
      expect(
        isLocalhostUrl('http://127.0.0.1:8080'),
        isTrue,
        reason: 'IPv4 loopback with port should be accepted',
      );
      expect(
        isLocalhostUrl('http://[::1]'),
        isTrue,
        reason: 'IPv6 loopback should be accepted',
      );
      expect(
        isLocalhostUrl('http://[::1]:8080'),
        isTrue,
        reason: 'IPv6 loopback with port should be accepted',
      );
    });
  });

  group('requireValidFunctionName', () {
    test('testFunctionName_byteLimit', () {
      final overLimit = throwsA(
        isA<SmartAccountInvalidInput>().having(
          (e) => e.message,
          'message',
          'Invalid input for targetFn: Function name cannot exceed 32 bytes, '
              'got: 33',
        ),
      );
      expect(() => requireValidFunctionName('a' * 33), overLimit);
      // 11 characters of 3 UTF-8 bytes each.
      expect(() => requireValidFunctionName('€' * 11), overLimit);
      expect(() => requireValidFunctionName('a' * 32), returnsNormally);
    });
  });

  group('requireValidContextRuleName', () {
    test('testContextRuleName_empty_throws', () {
      expect(
        () => requireValidContextRuleName(''),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('testContextRuleName_at20Bytes_ok', () {
      // 20 ASCII characters == 20 UTF-8 bytes: at the limit, accepted.
      expect(
        () => requireValidContextRuleName('a' * OZConstants.maxNameSize),
        returnsNormally,
      );
    });

    test('testContextRuleName_21Bytes_throws', () {
      expect(
        () => requireValidContextRuleName('a' * (OZConstants.maxNameSize + 1)),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('testContextRuleName_multiByteUtf8_measuredInBytesNotChars', () {
      // "ä" is 2 UTF-8 bytes. 10 chars == 20 bytes: at the limit, accepted.
      expect(() => requireValidContextRuleName('ä' * 10), returnsNormally);
      // 11 chars == 22 bytes: over the byte limit even though the character
      // count is <= 20.
      expect(
        () => requireValidContextRuleName('ä' * 11),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });
  });

  group('requireValidPolicies', () {
    Map<String, OZPolicyInstallParams> policies(int n) {
      final map = <String, OZPolicyInstallParams>{};
      for (var i = 0; i < n; i++) {
        final bytes = Uint8List.fromList(
          List<int>.generate(32, (j) => (i + j) & 0xFF),
        );
        map[StrKey.encodeContractId(bytes)] =
            const OZSimpleThresholdPolicyParams(threshold: 1);
      }
      return map;
    }

    test('testPolicies_emptyAndAtMax_ok', () {
      expect(
        () => requireValidPolicies(const <String, OZPolicyInstallParams>{}),
        returnsNormally,
      );
      expect(
        () => requireValidPolicies(policies(OZConstants.maxPolicies)),
        returnsNormally,
      );
    });

    test('testPolicies_tooMany_throwsInvalidInput', () {
      SmartAccountInvalidInput? captured;
      try {
        requireValidPolicies(policies(OZConstants.maxPolicies + 1));
        fail('Expected SmartAccountInvalidInput to be thrown');
      } on SmartAccountInvalidInput catch (e) {
        captured = e;
      }
      expect(
        captured.message,
        'Invalid input for policies: Cannot install more than '
        '${OZConstants.maxPolicies} policies, '
        'got: ${OZConstants.maxPolicies + 1}',
      );
    });

    test('testPolicies_invalidAddress_throwsInvalidAddress', () {
      expect(
        () => requireValidPolicies(<String, OZPolicyInstallParams>{
          'not-a-contract-address': const OZSimpleThresholdPolicyParams(
            threshold: 1,
          ),
        }),
        throwsA(isA<SmartAccountInvalidAddress>()),
      );
    });

    test('testPolicies_valuesNotInspected', () {
      // The check validates only the map size and keys; an install-params
      // value that would fail its own encoding (threshold 0) passes here.
      expect(
        () => requireValidPolicies(<String, OZPolicyInstallParams>{
          _kValidContractId: const OZSimpleThresholdPolicyParams(threshold: 0),
        }),
        returnsNormally,
      );
    });
  });

  group('requireValidSigners', () {
    test('testExternalSigner_at256Bytes_ok', () async {
      final signer = OZExternalSigner(
        _kVerifierContract,
        _keyData(OZConstants.maxExternalKeySize),
      );
      await expectLater(
        requireValidSigners(<OZSmartAccountSigner>[signer], _kValidContractId),
        completes,
      );
    });

    test('testExternalSigner_257Bytes_throws', () async {
      final signer = OZExternalSigner(
        _kVerifierContract,
        _keyData(OZConstants.maxExternalKeySize + 1),
      );
      await expectLater(
        requireValidSigners(<OZSmartAccountSigner>[signer], _kValidContractId),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('testDelegatedSigner_hasNoKeyData_skipped', () async {
      // Delegated signers carry no key data and must never trip the
      // external-key check.
      await expectLater(
        requireValidSigners(<OZSmartAccountSigner>[
          OZDelegatedSigner(_kAccountAddress),
        ], _kValidContractId),
        completes,
      );
    });

    test('testMixedSigners_oversizedExternal_throws', () async {
      final delegated = OZDelegatedSigner(_kAccountAddress);
      final oversized = OZExternalSigner(
        _kVerifierContract,
        _keyData(OZConstants.maxExternalKeySize + 1),
      );
      await expectLater(
        requireValidSigners(<OZSmartAccountSigner>[
          delegated,
          oversized,
        ], _kValidContractId),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });
  });
}

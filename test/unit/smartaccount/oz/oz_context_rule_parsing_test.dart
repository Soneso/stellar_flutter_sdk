// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import 'oz_pipeline_fixtures.dart';

const String _validContractAddress =
    'CAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAD2KM';
const String _validContractAddress2 =
    'CDLZFC3SYJYDZT7K67VZ75HPJVIEUVNIXF47ZG2FB2RMQQVU2HHGCYSC';
const String _validAccountAddress =
    'GA7QYNF7SOWQ3GLR2BGMZEHXAVIRZA4KVWLTJJFC7MGXUA74P7UJVSGZ';

String _generateContractAddress(int seed) {
  final bytes = Uint8List(32);
  for (var i = 0; i < 32; i++) {
    bytes[i] = (i + seed) & 0xFF;
  }
  return StrKey.encodeContractId(bytes);
}

FakePipelineKit _buildKit() => FakePipelineKit();

/// Pre-connected kit; lets validation paths past [requireConnected] be reached.
FakePipelineKit _buildConnectedKit() => FakePipelineKit()
  ..setConnected(
    credentialId: 'test-credential-id',
    contractId: _validContractAddress,
  );

OZContextRuleManager _manager(FakePipelineKit kit) => OZContextRuleManager(kit);

/// Builds an `XdrSCVal` Map from (Symbol-key, value) entries.
XdrSCVal _buildMapScVal(List<MapEntry<String, XdrSCVal>> entries) {
  return XdrSCVal.forMap(<XdrSCMapEntry>[
    for (final e in entries) XdrSCMapEntry(XdrSCVal.forSymbol(e.key), e.value),
  ]);
}

XdrSCVal _addressScVal(String contractAddress) {
  return XdrSCVal.forAddress(Address.forContractId(contractAddress).toXdr());
}

/// Encodes `Vec([Symbol("Delegated"), Address])` for a delegated signer.
XdrSCVal _delegatedSignerScVal(String address) {
  final XdrSCAddress scAddress = StrKey.isValidContractId(address)
      ? Address.forContractId(address).toXdr()
      : Address.forAccountId(address).toXdr();
  return XdrSCVal.forVec(<XdrSCVal>[
    XdrSCVal.forSymbol('Delegated'),
    XdrSCVal.forAddress(scAddress),
  ]);
}

/// Encodes `Vec([Symbol("External"), Address, Bytes])` for an external signer.
XdrSCVal _externalSignerScVal(String verifierAddress, Uint8List keyData) {
  return XdrSCVal.forVec(<XdrSCVal>[
    XdrSCVal.forSymbol('External'),
    XdrSCVal.forAddress(Address.forContractId(verifierAddress).toXdr()),
    XdrSCVal.forBytes(keyData),
  ]);
}

XdrSCVal _defaultContextTypeScVal() =>
    XdrSCVal.forVec(<XdrSCVal>[XdrSCVal.forSymbol('Default')]);

XdrSCVal _callContractContextTypeScVal(String contractAddress) {
  return XdrSCVal.forVec(<XdrSCVal>[
    XdrSCVal.forSymbol('CallContract'),
    XdrSCVal.forAddress(Address.forContractId(contractAddress).toXdr()),
  ]);
}

XdrSCVal _createContractContextTypeScVal(Uint8List wasmHash) {
  return XdrSCVal.forVec(<XdrSCVal>[
    XdrSCVal.forSymbol('CreateContract'),
    XdrSCVal.forBytes(wasmHash),
  ]);
}

/// Builds a complete valid context-rule Map `XdrSCVal` with all eight fields.
XdrSCVal _buildFullRuleMap({
  int id = 1,
  String name = 'TestRule',
  XdrSCVal? contextType,
  List<XdrSCVal>? signers,
  List<int>? signerIds,
  List<XdrSCVal>? policies,
  List<int>? policyIds,
  XdrSCVal? validUntil,
}) {
  return _buildMapScVal(<MapEntry<String, XdrSCVal>>[
    MapEntry('id', XdrSCVal.forU32(id)),
    MapEntry('name', XdrSCVal.forString(name)),
    MapEntry('context_type', contextType ?? _defaultContextTypeScVal()),
    MapEntry('signers', XdrSCVal.forVec(signers ?? const <XdrSCVal>[])),
    MapEntry(
      'signer_ids',
      XdrSCVal.forVec(<XdrSCVal>[
        for (final id in signerIds ?? const <int>[]) XdrSCVal.forU32(id),
      ]),
    ),
    MapEntry('policies', XdrSCVal.forVec(policies ?? const <XdrSCVal>[])),
    MapEntry(
      'policy_ids',
      XdrSCVal.forVec(<XdrSCVal>[
        for (final id in policyIds ?? const <int>[]) XdrSCVal.forU32(id),
      ]),
    ),
    MapEntry('valid_until', validUntil ?? XdrSCVal.forVoid()),
  ]);
}

/// A complete rule whose field [key] holds [value], or lacks [key] when
/// [value] is null.
XdrSCVal _ruleWith(String key, XdrSCVal? value) => XdrSCVal.forMap([
  for (final entry in _buildFullRuleMap().map!)
    if (entry.key.sym != key)
      entry
    else if (value != null)
      XdrSCMapEntry(entry.key, value),
]);

Uint8List _secp256r1Key() {
  final key = Uint8List(65);
  key[0] = 0x04; // uncompressed prefix
  for (var i = 1; i < key.length; i++) {
    key[i] = i & 0xFF;
  }
  return key;
}

void main() {
  group('parseContextRule valid rules', () {
    test('validRuleWithAllFields', () {
      final manager = _manager(_buildKit());
      final ruleMap = _buildFullRuleMap(
        id: 42,
        name: 'MyRule',
        contextType: _defaultContextTypeScVal(),
        signers: <XdrSCVal>[_delegatedSignerScVal(_validAccountAddress)],
        signerIds: <int>[10],
        policies: <XdrSCVal>[_addressScVal(_validContractAddress2)],
        policyIds: <int>[20],
        validUntil: XdrSCVal.forU32(999999),
      );

      final result = manager.parseContextRule(ruleMap);

      expect(result.id, 42);
      expect(result.name, 'MyRule');
      expect(result.contextType, isA<OZContextRuleTypeDefault>());
      expect(result.signers.length, 1);
      expect(result.signers[0], isA<OZDelegatedSigner>());
      expect(
        (result.signers[0] as OZDelegatedSigner).address,
        _validAccountAddress,
      );
      expect(result.signerIds, <int>[10]);
      expect(result.policies.length, 1);
      expect(result.policyIds, <int>[20]);
      expect(result.validUntil, 999999);
    });

    test('defaultContextType', () {
      final manager = _manager(_buildKit());
      final result = manager.parseContextRule(
        _buildFullRuleMap(contextType: _defaultContextTypeScVal()),
      );
      expect(result.contextType, isA<OZContextRuleTypeDefault>());
    });

    test('callContractContextType', () {
      final manager = _manager(_buildKit());
      final result = manager.parseContextRule(
        _buildFullRuleMap(
          contextType: _callContractContextTypeScVal(_validContractAddress2),
        ),
      );

      expect(result.contextType, isA<OZContextRuleTypeCallContract>());
      expect(
        (result.contextType as OZContextRuleTypeCallContract).contractAddress,
        _validContractAddress2,
      );
    });

    test('createContractContextType', () {
      final manager = _manager(_buildKit());
      final wasmHash = Uint8List(32);
      for (var i = 0; i < 32; i++) {
        wasmHash[i] = (i + 5) & 0xFF;
      }
      final result = manager.parseContextRule(
        _buildFullRuleMap(
          contextType: _createContractContextTypeScVal(wasmHash),
        ),
      );

      expect(result.contextType, isA<OZContextRuleTypeCreateContract>());
      expect(
        (result.contextType as OZContextRuleTypeCreateContract).wasmHash,
        orderedEquals(wasmHash),
      );
    });

    test('emptySignersAndPolicies', () {
      final manager = _manager(_buildKit());
      final result = manager.parseContextRule(
        _buildFullRuleMap(
          signers: const <XdrSCVal>[],
          signerIds: const <int>[],
          policies: const <XdrSCVal>[],
          policyIds: const <int>[],
        ),
      );

      expect(result.signers, isEmpty);
      expect(result.signerIds, isEmpty);
      expect(result.policies, isEmpty);
      expect(result.policyIds, isEmpty);
    });

    test('multipleSigners_delegatedAndExternal', () {
      final manager = _manager(_buildKit());
      final keyData = _secp256r1Key();
      final result = manager.parseContextRule(
        _buildFullRuleMap(
          signers: <XdrSCVal>[
            _delegatedSignerScVal(_validAccountAddress),
            _externalSignerScVal(_validContractAddress2, keyData),
          ],
          signerIds: <int>[1, 2],
        ),
      );

      expect(result.signers.length, 2);
      expect(result.signers[0], isA<OZDelegatedSigner>());
      expect(result.signers[1], isA<OZExternalSigner>());
      expect(
        (result.signers[0] as OZDelegatedSigner).address,
        _validAccountAddress,
      );
      expect(
        (result.signers[1] as OZExternalSigner).verifierAddress,
        _validContractAddress2,
      );
      expect(
        (result.signers[1] as OZExternalSigner).keyData,
        orderedEquals(keyData),
      );
    });

    test('validUntilVoid_noExpiration', () {
      final manager = _manager(_buildKit());
      final result = manager.parseContextRule(
        _buildFullRuleMap(validUntil: XdrSCVal.forVoid()),
      );
      expect(result.validUntil, isNull);
    });

    test('validUntilU32_hasExpiration', () {
      final manager = _manager(_buildKit());
      final result = manager.parseContextRule(
        _buildFullRuleMap(validUntil: XdrSCVal.forU32(12345678)),
      );
      expect(result.validUntil, 12345678);
    });

    test('signerAndPolicyIdsMissing_readAsEmpty', () {
      final manager = _manager(_buildKit());
      final rule = XdrSCVal.forMap([
        for (final entry in _buildFullRuleMap().map!)
          if (entry.key.sym != 'signer_ids' && entry.key.sym != 'policy_ids')
            entry,
      ]);
      final result = manager.parseContextRule(rule);
      expect(result.signerIds, isEmpty);
      expect(result.policyIds, isEmpty);
    });
  });

  group('parseContextRule missing required fields', () {
    test('missingId_throwsValidationException', () {
      final manager = _manager(_buildKit());
      final ruleMap = _buildMapScVal(<MapEntry<String, XdrSCVal>>[
        MapEntry('name', XdrSCVal.forString('TestRule')),
        MapEntry('context_type', _defaultContextTypeScVal()),
      ]);

      try {
        manager.parseContextRule(ruleMap);
        fail('Expected SmartAccountValidationException');
      } on SmartAccountValidationException catch (e) {
        expect(
          e.message.contains('id'),
          isTrue,
          reason: "Exception message should mention 'id', got: ${e.message}",
        );
      }
    });

    test('missingName_throwsValidationException', () {
      final manager = _manager(_buildKit());
      final ruleMap = _buildMapScVal(<MapEntry<String, XdrSCVal>>[
        MapEntry('id', XdrSCVal.forU32(1)),
        MapEntry('context_type', _defaultContextTypeScVal()),
      ]);

      try {
        manager.parseContextRule(ruleMap);
        fail('Expected SmartAccountValidationException');
      } on SmartAccountValidationException catch (e) {
        expect(
          e.message.contains('name'),
          isTrue,
          reason: "Exception message should mention 'name', got: ${e.message}",
        );
      }
    });

    test('missingContextType_throwsValidationException', () {
      final manager = _manager(_buildKit());
      final ruleMap = _buildMapScVal(<MapEntry<String, XdrSCVal>>[
        MapEntry('id', XdrSCVal.forU32(1)),
        MapEntry('name', XdrSCVal.forString('TestRule')),
      ]);

      try {
        manager.parseContextRule(ruleMap);
        fail('Expected SmartAccountValidationException');
      } on SmartAccountValidationException catch (e) {
        expect(
          e.message.contains('context_type'),
          isTrue,
          reason:
              "Exception message should mention 'context_type', "
              'got: ${e.message}',
        );
      }
    });
  });

  group('parseContextRule invalid field types', () {
    test('idNotU32_throwsValidationException', () {
      final manager = _manager(_buildKit());
      final ruleMap = _buildMapScVal(<MapEntry<String, XdrSCVal>>[
        MapEntry('id', XdrSCVal.forString('not-a-number')),
        MapEntry('name', XdrSCVal.forString('TestRule')),
        MapEntry('context_type', _defaultContextTypeScVal()),
      ]);

      try {
        manager.parseContextRule(ruleMap);
        fail('Expected SmartAccountValidationException');
      } on SmartAccountValidationException catch (e) {
        expect(e.message.contains('id'), isTrue);
      }
    });

    test('nameNotString_throwsValidationException', () {
      final manager = _manager(_buildKit());
      final ruleMap = _buildMapScVal(<MapEntry<String, XdrSCVal>>[
        MapEntry('id', XdrSCVal.forU32(1)),
        MapEntry('name', XdrSCVal.forU32(42)),
        MapEntry('context_type', _defaultContextTypeScVal()),
      ]);

      try {
        manager.parseContextRule(ruleMap);
        fail('Expected SmartAccountValidationException');
      } on SmartAccountValidationException catch (e) {
        expect(e.message.contains('name'), isTrue);
      }
    });

    test('contextTypeNotVec_throwsValidationException', () {
      final manager = _manager(_buildKit());
      final ruleMap = _buildMapScVal(<MapEntry<String, XdrSCVal>>[
        MapEntry('id', XdrSCVal.forU32(1)),
        MapEntry('name', XdrSCVal.forString('TestRule')),
        MapEntry('context_type', XdrSCVal.forString('Default')),
      ]);

      try {
        manager.parseContextRule(ruleMap);
        fail('Expected SmartAccountValidationException');
      } on SmartAccountValidationException catch (e) {
        expect(e.message.contains('context_type'), isTrue);
      }
    });

    test('signersNotVec_throwsValidationException', () {
      final manager = _manager(_buildKit());
      final ruleMap = _buildMapScVal(<MapEntry<String, XdrSCVal>>[
        MapEntry('id', XdrSCVal.forU32(1)),
        MapEntry('name', XdrSCVal.forString('TestRule')),
        MapEntry('context_type', _defaultContextTypeScVal()),
        MapEntry('signers', XdrSCVal.forString('not-a-vec')),
      ]);

      try {
        manager.parseContextRule(ruleMap);
        fail('Expected SmartAccountValidationException');
      } on SmartAccountValidationException catch (e) {
        expect(e.message.contains('signers'), isTrue);
      }
    });

    test('signerIdsEntryNotU32_throwsValidationException', () {
      final manager = _manager(_buildKit());
      final ruleMap = _ruleWith(
        'signer_ids',
        XdrSCVal.forVec(<XdrSCVal>[XdrSCVal.forString('not-a-u32')]),
      );

      try {
        manager.parseContextRule(ruleMap);
        fail('Expected SmartAccountValidationException');
      } on SmartAccountValidationException catch (e) {
        expect(e.message.contains('signer_ids'), isTrue);
      }
    });

    test('validUntilInvalidType_throwsValidationException', () {
      final manager = _manager(_buildKit());
      final ruleMap = _buildFullRuleMap(
        validUntil: XdrSCVal.forString('not-a-u32'),
      );

      try {
        manager.parseContextRule(ruleMap);
        fail('Expected SmartAccountValidationException');
      } on SmartAccountValidationException catch (e) {
        expect(e.message.contains('valid_until'), isTrue);
      }
    });

    test('textNotUtf8_throwsInvalidInput', () {
      final manager = _manager(_buildKit());
      final notUtf8 = Uint8List.fromList(<int>[0x61, 0xFF]);
      expect(
        () => manager.parseContextRule(
          XdrSCVal.forMap(<XdrSCMapEntry>[
            ..._buildFullRuleMap().map!,
            XdrSCMapEntry(XdrSCVal.forSymbolBytes(notUtf8), XdrSCVal.forVoid()),
          ]),
        ),
        throwsA(
          isA<SmartAccountInvalidInput>().having(
            (e) => e.message,
            'message',
            'Invalid input for contextRule: Unexpected context rule key: '
                'invalid UTF-8 symbol 61ff',
          ),
        ),
      );
      final rules = <String, XdrSCVal>{
        'name': _ruleWith('name', XdrSCVal.forStringBytes(notUtf8)),
        'context type': _ruleWith(
          'context_type',
          XdrSCVal.forVec(<XdrSCVal>[XdrSCVal.forSymbolBytes(notUtf8)]),
        ),
        'external-ref tag': _ruleWith(
          'context_type',
          XdrSCVal.forVec(<XdrSCVal>[
            XdrSCVal.forSymbol('CreateContractExternalRef'),
            _addressScVal(_validContractAddress),
            XdrSCVal.forStringBytes(notUtf8),
          ]),
        ),
        'signer': _ruleWith(
          'signers',
          XdrSCVal.forVec(<XdrSCVal>[
            XdrSCVal.forVec(<XdrSCVal>[XdrSCVal.forSymbolBytes(notUtf8)]),
          ]),
        ),
      };
      for (final rule in rules.entries) {
        expect(
          () => manager.parseContextRule(rule.value),
          throwsA(isA<SmartAccountInvalidInput>()),
          reason: rule.key,
        );
      }
    });
  });

  group('parseContextRule non-Map input', () {
    test('nonMapInput_throwsValidationException', () {
      final manager = _manager(_buildKit());
      try {
        manager.parseContextRule(XdrSCVal.forVec(const <XdrSCVal>[]));
        fail('Expected SmartAccountValidationException');
      } on SmartAccountValidationException catch (e) {
        expect(
          e.message.contains('Map'),
          isTrue,
          reason: "Exception message should mention 'Map', got: ${e.message}",
        );
      }
    });

    test('voidInput_throwsValidationException', () {
      final manager = _manager(_buildKit());
      expect(
        () => manager.parseContextRule(XdrSCVal.forVoid()),
        throwsA(isA<SmartAccountValidationException>()),
      );
    });

    test('stringInput_throwsValidationException', () {
      final manager = _manager(_buildKit());
      expect(
        () => manager.parseContextRule(XdrSCVal.forString('not-a-map')),
        throwsA(isA<SmartAccountValidationException>()),
      );
    });
  });

  group('parseContextRule context-type edge cases', () {
    test('emptyContextTypeVec_throwsValidationException', () {
      final manager = _manager(_buildKit());
      final ruleMap = _buildFullRuleMap(
        contextType: XdrSCVal.forVec(const <XdrSCVal>[]),
      );

      try {
        manager.parseContextRule(ruleMap);
        fail('Expected SmartAccountValidationException');
      } on SmartAccountValidationException catch (e) {
        expect(e.message.contains('context_type'), isTrue);
      }
    });

    test('unknownContextTypeDiscriminant_throwsValidationException', () {
      final manager = _manager(_buildKit());
      final unknown = XdrSCVal.forVec(<XdrSCVal>[
        XdrSCVal.forSymbol('Unknown'),
      ]);
      final ruleMap = _buildFullRuleMap(contextType: unknown);

      try {
        manager.parseContextRule(ruleMap);
        fail('Expected SmartAccountValidationException');
      } on SmartAccountValidationException catch (e) {
        expect(
          e.message.contains('Unknown'),
          isTrue,
          reason:
              'Exception message should contain the unknown discriminant, '
              'got: ${e.message}',
        );
      }
    });

    test('callContractMissingAddress_throwsValidationException', () {
      final manager = _manager(_buildKit());
      final bad = XdrSCVal.forVec(<XdrSCVal>[
        XdrSCVal.forSymbol('CallContract'),
      ]);
      final ruleMap = _buildFullRuleMap(contextType: bad);

      try {
        manager.parseContextRule(ruleMap);
        fail('Expected SmartAccountValidationException');
      } on SmartAccountValidationException catch (e) {
        expect(e.message.contains('CallContract'), isTrue);
      }
    });

    test('createContractMissingHash_throwsValidationException', () {
      final manager = _manager(_buildKit());
      final bad = XdrSCVal.forVec(<XdrSCVal>[
        XdrSCVal.forSymbol('CreateContract'),
      ]);
      final ruleMap = _buildFullRuleMap(contextType: bad);

      try {
        manager.parseContextRule(ruleMap);
        fail('Expected SmartAccountValidationException');
      } on SmartAccountValidationException catch (e) {
        expect(e.message.contains('CreateContract'), isTrue);
      }
    });
  });

  group('parseContextRule signer parsing edge cases', () {
    test('unknownSignerDiscriminant_throwsValidationException', () {
      final manager = _manager(_buildKit());
      final unknown = XdrSCVal.forVec(<XdrSCVal>[
        XdrSCVal.forSymbol('UnknownType'),
      ]);
      final ruleMap = _buildFullRuleMap(
        signers: <XdrSCVal>[unknown],
        signerIds: <int>[1],
      );

      try {
        manager.parseContextRule(ruleMap);
        fail('Expected SmartAccountValidationException');
      } on SmartAccountValidationException catch (e) {
        expect(e.message.contains('UnknownType'), isTrue);
      }
    });

    test('emptySignerVec_throwsValidationException', () {
      final manager = _manager(_buildKit());
      final empty = XdrSCVal.forVec(const <XdrSCVal>[]);
      final ruleMap = _buildFullRuleMap(
        signers: <XdrSCVal>[empty],
        signerIds: <int>[1],
      );

      try {
        manager.parseContextRule(ruleMap);
        fail('Expected SmartAccountValidationException');
      } on SmartAccountValidationException catch (e) {
        expect(e.message.contains('signer'), isTrue);
      }
    });

    test('delegatedSignerMissingAddress_throwsValidationException', () {
      final manager = _manager(_buildKit());
      final bad = XdrSCVal.forVec(<XdrSCVal>[XdrSCVal.forSymbol('Delegated')]);
      final ruleMap = _buildFullRuleMap(
        signers: <XdrSCVal>[bad],
        signerIds: <int>[1],
      );

      try {
        manager.parseContextRule(ruleMap);
        fail('Expected SmartAccountValidationException');
      } on SmartAccountValidationException catch (e) {
        expect(e.message.contains('Delegated'), isTrue);
      }
    });

    test('externalSignerMissingKeyData_throwsValidationException', () {
      final manager = _manager(_buildKit());
      final bad = XdrSCVal.forVec(<XdrSCVal>[
        XdrSCVal.forSymbol('External'),
        XdrSCVal.forAddress(
          Address.forContractId(_validContractAddress).toXdr(),
        ),
      ]);
      final ruleMap = _buildFullRuleMap(
        signers: <XdrSCVal>[bad],
        signerIds: <int>[1],
      );

      try {
        manager.parseContextRule(ruleMap);
        fail('Expected SmartAccountValidationException');
      } on SmartAccountValidationException catch (e) {
        expect(e.message.contains('External'), isTrue);
      }
    });

    test('externalSignerVerifierIsAccount_throwsValidationException', () {
      // The OZ contract ABI requires the External signer's verifier to be a
      // contract C-address. A G-address in this slot must surface as a
      // validation error rather than silently constructing a broken signer.
      final manager = _manager(_buildKit());
      final bad = XdrSCVal.forVec(<XdrSCVal>[
        XdrSCVal.forSymbol('External'),
        XdrSCVal.forAddress(Address.forAccountId(_validAccountAddress).toXdr()),
        XdrSCVal.forBytes(_secp256r1Key()),
      ]);
      final ruleMap = _buildFullRuleMap(
        signers: <XdrSCVal>[bad],
        signerIds: <int>[1],
      );

      try {
        manager.parseContextRule(ruleMap);
        fail('Expected SmartAccountValidationException');
      } on SmartAccountValidationException catch (e) {
        expect(
          e.message.toLowerCase().contains('contract'),
          isTrue,
          reason:
              'Exception should mention the contract-address requirement, '
              'got: ${e.message}',
        );
        expect(
          e.message.contains(_validAccountAddress),
          isTrue,
          reason:
              'Exception should include the offending address, '
              'got: ${e.message}',
        );
      }
    });
  });

  group('OZContextRuleType toScVal', () {
    test('defaultToScVal', () {
      final scVal = const OZContextRuleTypeDefault().toScVal();
      expect(scVal.discriminant, XdrSCValType.SCV_VEC);
      final elements = scVal.vec!;
      expect(elements.length, 1);
      expect(elements[0].sym, 'Default');
    });

    test('callContractToScVal', () {
      final scVal = const OZContextRuleTypeCallContract(
        _validContractAddress2,
      ).toScVal();
      expect(scVal.discriminant, XdrSCValType.SCV_VEC);
      final elements = scVal.vec!;
      expect(elements.length, 2);
      expect(elements[0].sym, 'CallContract');
      expect(elements[1].discriminant, XdrSCValType.SCV_ADDRESS);

      // Round-trip the address.
      final parsedAddress = Address.fromXdr(elements[1].address!);
      final hex = parsedAddress.contractId;
      expect(hex, isNotNull);
      final encoded = hex!.startsWith('C')
          ? hex
          : StrKey.encodeContractId(Util.hexToBytes(hex.toUpperCase()));
      expect(encoded, _validContractAddress2);
    });

    test('createContractToScVal', () {
      final wasmHash = Uint8List(32);
      for (var i = 0; i < 32; i++) {
        wasmHash[i] = (i * 3) & 0xFF;
      }
      final scVal = OZContextRuleTypeCreateContract(wasmHash).toScVal();
      expect(scVal.discriminant, XdrSCValType.SCV_VEC);
      final elements = scVal.vec!;
      expect(elements.length, 2);
      expect(elements[0].sym, 'CreateContract');
      expect(elements[1].discriminant, XdrSCValType.SCV_BYTES);
      expect(elements[1].bytes!.sCBytes, orderedEquals(wasmHash));
    });

    test('callContractInvalidAddress_throwsValidationException', () {
      expect(
        () => const OZContextRuleTypeCallContract('INVALID_ADDRESS').toScVal(),
        throwsA(isA<SmartAccountValidationException>()),
      );
    });
  });

  group('OZContextRuleType equality', () {
    test('defaultEquality', () {
      const a = OZContextRuleTypeDefault();
      const b = OZContextRuleTypeDefault();
      expect(a, b);
    });

    test('callContractEquality', () {
      const a = OZContextRuleTypeCallContract(_validContractAddress);
      const b = OZContextRuleTypeCallContract(_validContractAddress);
      expect(a, b);
      expect(a.hashCode, b.hashCode);
    });

    test('createContractEquality', () {
      final hash = Uint8List(32);
      for (var i = 0; i < 32; i++) {
        hash[i] = i & 0xFF;
      }
      final a = OZContextRuleTypeCreateContract(Uint8List.fromList(hash));
      final b = OZContextRuleTypeCreateContract(Uint8List.fromList(hash));
      expect(a, b);
      expect(a.hashCode, b.hashCode);
    });
  });

  group('OZParsedContextRule data class', () {
    test('constructionAndFieldAccess', () {
      final signer = OZDelegatedSigner(_validAccountAddress);
      final rule = OZParsedContextRule(
        id: 5,
        contextType: const OZContextRuleTypeDefault(),
        name: 'TestRule',
        signers: <OZSmartAccountSigner>[signer],
        signerIds: const <int>[10],
        policies: <String>[_validContractAddress2],
        policyIds: const <int>[20],
        validUntil: 100,
      );

      expect(rule.id, 5);
      expect(rule.contextType, isA<OZContextRuleTypeDefault>());
      expect(rule.name, 'TestRule');
      expect(rule.signers.length, 1);
      expect(rule.signerIds, <int>[10]);
      expect(rule.policies, <String>[_validContractAddress2]);
      expect(rule.policyIds, <int>[20]);
      expect(rule.validUntil, 100);
    });

    test('nullValidUntil', () {
      final rule = OZParsedContextRule(
        id: 0,
        contextType: const OZContextRuleTypeDefault(),
        name: 'NoExpiry',
        signers: const <OZSmartAccountSigner>[],
        signerIds: const <int>[],
        policies: const <String>[],
        policyIds: const <int>[],
      );
      expect(rule.validUntil, isNull);
    });

    test('valueClassEquality', () {
      final a = OZParsedContextRule(
        id: 1,
        contextType: const OZContextRuleTypeDefault(),
        name: 'Rule',
        signers: const <OZSmartAccountSigner>[],
        signerIds: const <int>[],
        policies: const <String>[],
        policyIds: const <int>[],
      );
      final b = OZParsedContextRule(
        id: 1,
        contextType: const OZContextRuleTypeDefault(),
        name: 'Rule',
        signers: const <OZSmartAccountSigner>[],
        signerIds: const <int>[],
        policies: const <String>[],
        policyIds: const <int>[],
      );
      expect(a, b);
      expect(a.hashCode, b.hashCode);
    });
  });

  group('addContextRule input validation', () {
    test('notConnected_throwsWalletNotConnected', () async {
      final manager = _manager(_buildKit());
      await expectLater(
        () => manager.addContextRule(
          contextType: const OZContextRuleTypeDefault(),
          name: 'Rule',
          signers: <OZSmartAccountSigner>[
            OZDelegatedSigner(_validAccountAddress),
          ],
        ),
        throwsA(isA<SmartAccountWalletNotConnected>()),
      );
    });

    test('emptyName_throwsValidationException', () async {
      final manager = _manager(_buildConnectedKit());
      try {
        await manager.addContextRule(
          contextType: const OZContextRuleTypeDefault(),
          name: '',
          signers: <OZSmartAccountSigner>[
            OZDelegatedSigner(_validAccountAddress),
          ],
        );
        fail('Expected SmartAccountValidationException');
      } on SmartAccountValidationException catch (e) {
        expect(e.message.contains('name'), isTrue);
      }
    });

    test('emptySignersAndPolicies_throwsValidationException', () async {
      final manager = _manager(_buildConnectedKit());
      try {
        await manager.addContextRule(
          contextType: const OZContextRuleTypeDefault(),
          name: 'EmptyRule',
          signers: const <OZSmartAccountSigner>[],
          policies: const <String, OZPolicyInstallParams>{},
        );
        fail('Expected SmartAccountValidationException');
      } on SmartAccountValidationException catch (e) {
        expect(
          e.message.contains('signer') || e.message.contains('policy'),
          isTrue,
          reason:
              'Exception message should mention signers or policies, '
              'got: ${e.message}',
        );
      }
    });

    test('tooManySigners_throwsValidationException', () async {
      final manager = _manager(_buildConnectedKit());
      // OZConstants.maxSigners is 15; passing 16 must reject.
      final signers = <OZSmartAccountSigner>[
        for (var i = 0; i < 16; i++) OZDelegatedSigner(_validAccountAddress),
      ];

      try {
        await manager.addContextRule(
          contextType: const OZContextRuleTypeDefault(),
          name: 'TooManySigners',
          signers: signers,
        );
        fail('Expected SmartAccountValidationException');
      } on SmartAccountValidationException catch (e) {
        expect(
          e.message.contains('15') || e.message.contains('signers'),
          isTrue,
          reason:
              'Exception message should mention signer limit, '
              'got: ${e.message}',
        );
      }
    });

    test('tooManyPolicies_throwsValidationException', () async {
      final manager = _manager(_buildConnectedKit());
      // OZConstants.maxPolicies is 5; supply 6 unique valid C-addresses.
      final policies = <String, OZPolicyInstallParams>{
        for (var i = 0; i < 6; i++)
          _generateContractAddress(i * 10): OZRawPolicyParams(
            XdrSCVal.forVoid(),
          ),
      };
      expect(
        policies.length,
        6,
        reason: 'Precondition: must have 6 unique policy addresses',
      );

      try {
        await manager.addContextRule(
          contextType: const OZContextRuleTypeDefault(),
          name: 'TooManyPolicies',
          signers: <OZSmartAccountSigner>[
            OZDelegatedSigner(_validAccountAddress),
          ],
          policies: policies,
        );
        fail('Expected SmartAccountValidationException');
      } on SmartAccountValidationException catch (e) {
        expect(
          e.message.contains('5') || e.message.contains('policies'),
          isTrue,
          reason:
              'Exception message should mention policy limit, '
              'got: ${e.message}',
        );
      }
    });

    test('invalidPolicyAddress_throwsValidationException', () async {
      final manager = _manager(_buildConnectedKit());
      try {
        await manager.addContextRule(
          contextType: const OZContextRuleTypeDefault(),
          name: 'BadPolicy',
          signers: <OZSmartAccountSigner>[
            OZDelegatedSigner(_validAccountAddress),
          ],
          policies: <String, OZPolicyInstallParams>{
            'INVALID_ADDRESS': OZRawPolicyParams(XdrSCVal.forVoid()),
          },
        );
        fail('Expected SmartAccountValidationException');
      } on SmartAccountValidationException catch (e) {
        expect(
          e.message.toLowerCase().contains('address'),
          isTrue,
          reason:
              'Exception message should mention address validation, '
              'got: ${e.message}',
        );
      }
    });

    test('gAddressAsPolicy_throwsValidationException', () async {
      final manager = _manager(_buildConnectedKit());
      // Policy addresses must be C-addresses (contracts), not G-addresses.
      try {
        await manager.addContextRule(
          contextType: const OZContextRuleTypeDefault(),
          name: 'GAddressPolicy',
          signers: <OZSmartAccountSigner>[
            OZDelegatedSigner(_validAccountAddress),
          ],
          policies: <String, OZPolicyInstallParams>{
            _validAccountAddress: OZRawPolicyParams(XdrSCVal.forVoid()),
          },
        );
        fail('Expected SmartAccountValidationException');
      } on SmartAccountValidationException catch (e) {
        expect(e.message, isNotEmpty);
      }
    });
  });

  group('parseContextRule round-trip', () {
    test('defaultContextType', () {
      final manager = _manager(_buildKit());
      final scVal = const OZContextRuleTypeDefault().toScVal();
      final ruleMap = _buildFullRuleMap(contextType: scVal);
      final parsed = manager.parseContextRule(ruleMap);
      expect(parsed.contextType, isA<OZContextRuleTypeDefault>());
    });

    test('callContractContextType', () {
      final manager = _manager(_buildKit());
      final scVal = const OZContextRuleTypeCallContract(
        _validContractAddress2,
      ).toScVal();
      final ruleMap = _buildFullRuleMap(contextType: scVal);
      final parsed = manager.parseContextRule(ruleMap);
      expect(parsed.contextType, isA<OZContextRuleTypeCallContract>());
      expect(
        (parsed.contextType as OZContextRuleTypeCallContract).contractAddress,
        _validContractAddress2,
      );
    });

    test('createContractContextType', () {
      final manager = _manager(_buildKit());
      final wasmHash = Uint8List(32);
      for (var i = 0; i < 32; i++) {
        wasmHash[i] = (i * 7) & 0xFF;
      }
      final scVal = OZContextRuleTypeCreateContract(wasmHash).toScVal();
      final ruleMap = _buildFullRuleMap(contextType: scVal);
      final parsed = manager.parseContextRule(ruleMap);
      expect(parsed.contextType, isA<OZContextRuleTypeCreateContract>());
      expect(
        (parsed.contextType as OZContextRuleTypeCreateContract).wasmHash,
        orderedEquals(wasmHash),
      );
    });
  });

  group('parseContextRule multiple policies', () {
    test('multiplePolicies', () {
      final manager = _manager(_buildKit());
      final result = manager.parseContextRule(
        _buildFullRuleMap(
          policies: <XdrSCVal>[
            _addressScVal(_validContractAddress),
            _addressScVal(_validContractAddress2),
          ],
          policyIds: <int>[10, 20],
        ),
      );

      expect(result.policies.length, 2);
      expect(result.policyIds.length, 2);
      expect(result.policyIds[0], 10);
      expect(result.policyIds[1], 20);
    });
  });

  group('parseContextRule field-name lookup', () {
    test('fieldsInNonAlphabeticalOrder', () {
      final manager = _manager(_buildKit());
      final ruleMap = _buildMapScVal(<MapEntry<String, XdrSCVal>>[
        MapEntry('valid_until', XdrSCVal.forVoid()),
        MapEntry('signers', XdrSCVal.forVec(const <XdrSCVal>[])),
        MapEntry('signer_ids', XdrSCVal.forVec(const <XdrSCVal>[])),
        MapEntry('policies', XdrSCVal.forVec(const <XdrSCVal>[])),
        MapEntry('policy_ids', XdrSCVal.forVec(const <XdrSCVal>[])),
        MapEntry('name', XdrSCVal.forString('ReversedFields')),
        MapEntry('id', XdrSCVal.forU32(99)),
        MapEntry('context_type', _defaultContextTypeScVal()),
      ]);

      final result = manager.parseContextRule(ruleMap);
      expect(result.id, 99);
      expect(result.name, 'ReversedFields');
      expect(result.contextType, isA<OZContextRuleTypeDefault>());
    });
  });

  group('parseContextRule strict keys', () {
    test('missingFieldsOtherThanIds_throw', () {
      final manager = _manager(_buildKit());
      for (final key in ['valid_until', 'signers', 'policies']) {
        expect(
          () => manager.parseContextRule(_ruleWith(key, null)),
          throwsA(
            isA<SmartAccountValidationException>().having(
              (e) => e.message,
              'message',
              contains('Missing required field: $key'),
            ),
          ),
          reason: key,
        );
      }
    });

    test('nonSymbolOrUnknownKey_throws', () {
      final manager = _manager(_buildKit());
      for (final key in [XdrSCVal.forU32(0), XdrSCVal.forSymbol('extra')]) {
        final rule = XdrSCVal.forMap([
          ..._buildFullRuleMap().map!,
          XdrSCMapEntry(key, XdrSCVal.forVoid()),
        ]);
        expect(
          () => manager.parseContextRule(rule),
          throwsA(
            isA<SmartAccountValidationException>().having(
              (e) => e.message,
              'message',
              contains('Unexpected context rule key'),
            ),
          ),
        );
      }
    });
  });

  group('parseContextRule policy parsing errors', () {
    test('policiesEntryNotAddress_throwsValidationException', () {
      final manager = _manager(_buildKit());
      final ruleMap = _ruleWith(
        'policies',
        XdrSCVal.forVec(<XdrSCVal>[XdrSCVal.forString('not-an-address')]),
      );

      try {
        manager.parseContextRule(ruleMap);
        fail('Expected SmartAccountValidationException');
      } on SmartAccountValidationException catch (e) {
        expect(e.message.contains('policies'), isTrue);
      }
    });

    test('policyIdsNotVec_throwsValidationException', () {
      final manager = _manager(_buildKit());
      final ruleMap = _ruleWith('policy_ids', XdrSCVal.forString('not-a-vec'));

      try {
        manager.parseContextRule(ruleMap);
        fail('Expected SmartAccountValidationException');
      } on SmartAccountValidationException catch (e) {
        expect(e.message.contains('policy_ids'), isTrue);
      }
    });

    test('policyIdsEntryNotU32_throwsValidationException', () {
      final manager = _manager(_buildKit());
      final ruleMap = _ruleWith(
        'policy_ids',
        XdrSCVal.forVec(<XdrSCVal>[XdrSCVal.forString('not-a-u32')]),
      );

      try {
        manager.parseContextRule(ruleMap);
        fail('Expected SmartAccountValidationException');
      } on SmartAccountValidationException catch (e) {
        expect(e.message.contains('policy_ids'), isTrue);
      }
    });
  });

  group('parseContextRule signer not a Vec', () {
    test('signerEntryNotVec_throwsValidationException', () {
      final manager = _manager(_buildKit());
      final ruleMap = _buildMapScVal(<MapEntry<String, XdrSCVal>>[
        MapEntry('id', XdrSCVal.forU32(1)),
        MapEntry('name', XdrSCVal.forString('BadSigner')),
        MapEntry('context_type', _defaultContextTypeScVal()),
        MapEntry(
          'signers',
          XdrSCVal.forVec(<XdrSCVal>[XdrSCVal.forString('not-a-signer-vec')]),
        ),
      ]);

      try {
        manager.parseContextRule(ruleMap);
        fail('Expected SmartAccountValidationException');
      } on SmartAccountValidationException catch (e) {
        expect(e.message.contains('signer'), isTrue);
      }
    });
  });

  group('parseContextRule discriminant not a Symbol', () {
    test('contextTypeDiscriminantNotSymbol_throwsValidationException', () {
      final manager = _manager(_buildKit());
      final bad = XdrSCVal.forVec(<XdrSCVal>[XdrSCVal.forU32(42)]);
      final ruleMap = _buildFullRuleMap(contextType: bad);

      try {
        manager.parseContextRule(ruleMap);
        fail('Expected SmartAccountValidationException');
      } on SmartAccountValidationException catch (e) {
        expect(e.message.contains('context_type'), isTrue);
      }
    });
  });

  // ==========================================================================
  // resolveContextRuleIdsForEntry: tiered rule resolution
  //
  // The Flutter implementation exposes the resolution via the
  // synchronous `resolveContextRuleIdsForEntryWithRules(entry, signers,
  // rules)` accessor on the concrete `OZContextRuleManager` class. The
  // tests below construct synthetic CallContract auth entries paired with
  // pre-built `OZParsedContextRule` lists to exercise each tier directly.
  //
  // - Tier 1: exact bidirectional signer-set match.
  // - Tier 2: rule signers subset of selected, no policies.
  // - Tier 3: rules with policies whose signers include every selected
  //   signer, when tier 2 matched no rule.
  // - Empty-candidates throws with the "Add a Default rule" hint.
  // - Several candidates that no tier decides throw with the rule-id list.
  // ==========================================================================

  /// Builds a synthetic auth entry whose root invocation is a contract call
  /// to [targetContract].`noop()`. Used to exercise the resolver against
  /// CallContract context-type rules.
  XdrSorobanAuthorizationEntry buildCallContractEntry({
    String targetContract = _validContractAddress2,
    String fn = 'noop',
  }) {
    final invokeArgs = XdrInvokeContractArgs(
      Address.forContractId(targetContract).toXdr(),
      fn,
      const <XdrSCVal>[],
    );
    final invocation = XdrSorobanAuthorizedInvocation(
      XdrSorobanAuthorizedFunction.forInvokeContractArgs(invokeArgs),
      <XdrSorobanAuthorizedInvocation>[],
    );
    final addressCreds = XdrSorobanAddressCredentials(
      Address.forContractId(_validContractAddress).toXdr(),
      XdrInt64(BigInt.zero),
      XdrUint32(0),
      XdrSCVal.forVoid(),
    );
    return XdrSorobanAuthorizationEntry(
      XdrSorobanCredentials.forAddressCredentials(addressCreds),
      invocation,
    );
  }

  OZParsedContextRule buildRule({
    required int id,
    required OZContextRuleType contextType,
    List<OZSmartAccountSigner> signers = const <OZSmartAccountSigner>[],
    List<String> policies = const <String>[],
    List<int> signerIds = const <int>[],
    List<int> policyIds = const <int>[],
  }) {
    return OZParsedContextRule(
      id: id,
      contextType: contextType,
      name: 'rule-$id',
      signers: signers,
      signerIds: signerIds,
      policies: policies,
      policyIds: policyIds,
    );
  }

  group('resolveContextRuleIdsForEntry tier 1 (exact match)', () {
    test('singleSignerExactMatch_returnsRuleId', () {
      final manager = _manager(_buildKit());
      final signer = OZDelegatedSigner(_validAccountAddress);
      final rule = buildRule(
        id: 11,
        contextType: const OZContextRuleTypeDefault(),
        signers: <OZSmartAccountSigner>[signer],
      );
      // Add a second matching candidate so single-candidate fast-path
      // is bypassed and Tier 1 is the resolver branch under test.
      final decoy = buildRule(
        id: 12,
        contextType: const OZContextRuleTypeDefault(),
        signers: <OZSmartAccountSigner>[
          OZDelegatedSigner(
            'GBVRV25F7XA5I2L3ILSA6XW3OCWLKGGLG4OP2EHKTWC5IHQ3EV26FQLS',
          ),
        ],
      );
      final entry = buildCallContractEntry();
      final ids = manager.resolveContextRuleIdsForEntryWithRules(
        entry,
        <OZSmartAccountSigner>[signer],
        <OZParsedContextRule>[rule, decoy],
        latestLedger: null,
      );
      expect(ids, <int>[11]);
    });

    test('multiSignerExactMatch_returnsRuleId', () {
      final manager = _manager(_buildKit());
      final s1 = OZDelegatedSigner(_validAccountAddress);
      final s2 = OZDelegatedSigner(
        'GBVRV25F7XA5I2L3ILSA6XW3OCWLKGGLG4OP2EHKTWC5IHQ3EV26FQLS',
      );
      final rule = buildRule(
        id: 21,
        contextType: const OZContextRuleTypeDefault(),
        signers: <OZSmartAccountSigner>[s1, s2],
      );
      final decoy = buildRule(
        id: 22,
        contextType: const OZContextRuleTypeDefault(),
        signers: <OZSmartAccountSigner>[s1],
      );
      final entry = buildCallContractEntry();
      final ids = manager.resolveContextRuleIdsForEntryWithRules(
        entry,
        <OZSmartAccountSigner>[s1, s2],
        <OZParsedContextRule>[rule, decoy],
        latestLedger: null,
      );
      expect(ids, <int>[21]);
    });

    test('bidirectionalContainmentEnforced', () {
      final manager = _manager(_buildKit());
      final s1 = OZDelegatedSigner(_validAccountAddress);
      final s2 = OZDelegatedSigner(
        'GBVRV25F7XA5I2L3ILSA6XW3OCWLKGGLG4OP2EHKTWC5IHQ3EV26FQLS',
      );
      // Rule has [s1, s2]; selected has [s1]. Sizes differ, so the exact tier
      // does not match it; s2 is not selected, so the rule-subset tier does
      // not match it; it has no policies, so tier 3 does not match it either.
      final rule1 = buildRule(
        id: 31,
        contextType: const OZContextRuleTypeDefault(),
        signers: <OZSmartAccountSigner>[s1, s2],
      );
      final rule2 = buildRule(
        id: 32,
        contextType: const OZContextRuleTypeDefault(),
        // Different signer set so subset and exact tiers do not pick it.
        signers: <OZSmartAccountSigner>[s2],
      );
      final entry = buildCallContractEntry();
      // No tier decides: the resolver asks for the rule IDs.
      expect(
        () => manager.resolveContextRuleIdsForEntryWithRules(
          entry,
          <OZSmartAccountSigner>[s1],
          <OZParsedContextRule>[rule1, rule2],
          latestLedger: null,
        ),
        throwsA(
          isA<SmartAccountValidationException>().having(
            (e) => e.message,
            'message',
            allOf(
              contains('Unable to resolve a unique context rule for '),
              contains(
                'Pass the rule IDs through resolveContextRuleIds. '
                'Matched 2 rules: 31, 32.',
              ),
            ),
          ),
        ),
      );
    });

    test('sizeMismatchSkipsTier1', () {
      final manager = _manager(_buildKit());
      final s1 = OZDelegatedSigner(_validAccountAddress);
      final s2 = OZDelegatedSigner(
        'GBVRV25F7XA5I2L3ILSA6XW3OCWLKGGLG4OP2EHKTWC5IHQ3EV26FQLS',
      );
      // The exact tier misses on size, and the rule-subset tier misses because
      // s2 and the decoy's signer are not selected. Tier 3 misses because
      // neither rule has policies.
      final rule = buildRule(
        id: 41,
        contextType: const OZContextRuleTypeDefault(),
        signers: <OZSmartAccountSigner>[s1, s2],
      );
      final decoy = buildRule(
        id: 42,
        contextType: const OZContextRuleTypeDefault(),
        signers: <OZSmartAccountSigner>[
          OZDelegatedSigner(
            'GADQQCIKBMGA2DQPCAIREEYUCULBOGAZDINRYHI6D4QCCIRDEQSSMYVS',
          ),
        ],
      );
      final entry = buildCallContractEntry();
      expect(
        () => manager.resolveContextRuleIdsForEntryWithRules(
          entry,
          <OZSmartAccountSigner>[s1],
          <OZParsedContextRule>[rule, decoy],
          latestLedger: null,
        ),
        throwsA(
          isA<SmartAccountValidationException>().having(
            (e) => e.message,
            'message',
            allOf(
              contains('Unable to resolve a unique context rule for '),
              contains(
                'Pass the rule IDs through resolveContextRuleIds. '
                'Matched 2 rules: 41, 42.',
              ),
            ),
          ),
        ),
      );
    });
  });

  group('resolveContextRuleIdsForEntry tier 2 (subset, no policies)', () {
    test('ruleSignersSubsetSelected_noPolicies_matches', () {
      final manager = _manager(_buildKit());
      final s1 = OZDelegatedSigner(_validAccountAddress);
      final s2 = OZDelegatedSigner(
        'GBVRV25F7XA5I2L3ILSA6XW3OCWLKGGLG4OP2EHKTWC5IHQ3EV26FQLS',
      );
      // Tier 2 rule: subset of selected, no policies.
      final tier2 = buildRule(
        id: 51,
        contextType: const OZContextRuleTypeDefault(),
        signers: <OZSmartAccountSigner>[s1],
      );
      // Decoy: doesn't qualify for Tier 1 (size mismatch) and has policies.
      final decoy = buildRule(
        id: 52,
        contextType: const OZContextRuleTypeDefault(),
        signers: <OZSmartAccountSigner>[s2],
        policies: <String>[_validContractAddress2],
      );
      final entry = buildCallContractEntry();
      final ids = manager.resolveContextRuleIdsForEntryWithRules(
        entry,
        <OZSmartAccountSigner>[s1, s2],
        <OZParsedContextRule>[tier2, decoy],
        latestLedger: null,
      );
      expect(ids, <int>[51]);
    });

    test(
      'ruleSignersSubsetSelected_withPolicies_tier1FiresOnExactMatchRule',
      () {
        final manager = _manager(_buildKit());
        final s1 = OZDelegatedSigner(_validAccountAddress);
        final s2 = OZDelegatedSigner(
          'GBVRV25F7XA5I2L3ILSA6XW3OCWLKGGLG4OP2EHKTWC5IHQ3EV26FQLS',
        );
        // Tier 1 picks rule 61 because its signer set is bidirectionally equal
        // to selected; rule 62 fails Tier 1 (size mismatch) and Tier 2
        // (policies present).
        final ruleA = buildRule(
          id: 61,
          contextType: const OZContextRuleTypeDefault(),
          signers: <OZSmartAccountSigner>[s1],
          policies: <String>[_validContractAddress2],
        );
        final ruleB = buildRule(
          id: 62,
          contextType: const OZContextRuleTypeDefault(),
          signers: <OZSmartAccountSigner>[s1, s2],
          policies: <String>[_validContractAddress2],
        );
        final entry = buildCallContractEntry();
        final ids = manager.resolveContextRuleIdsForEntryWithRules(
          entry,
          <OZSmartAccountSigner>[s1],
          <OZParsedContextRule>[ruleA, ruleB],
          latestLedger: null,
        );
        // Rule 61: signers [s1], size 1 == selected size 1 -> Tier 1 match.
        // Rule 62: signers [s1, s2], size 2 != selected size 1 -> Tier 1 miss.
        expect(ids, <int>[61]);
      },
    );
  });

  group(
    'resolveContextRuleIdsForEntry tier 3 (selected signers inside rules with policies)',
    () {
      test('selectedSubsetOfPolicyRule_picksThatRule', () {
        final manager = _manager(_buildKit());
        final s1 = OZDelegatedSigner(_validAccountAddress);
        final s2 = OZDelegatedSigner(
          'GBVRV25F7XA5I2L3ILSA6XW3OCWLKGGLG4OP2EHKTWC5IHQ3EV26FQLS',
        );
        final s3 = OZDelegatedSigner(
          'GADQQCIKBMGA2DQPCAIREEYUCULBOGAZDINRYHI6D4QCCIRDEQSSMYVS',
        );
        final s4 = OZDelegatedSigner(
          'GAHA6EARCIJRIFIWC4MBSGQ3DQOR4HZAEERCGJBFEYTSQKJKFMWC34NB',
        );
        // A Default rule for one other signer, and a token rule with three
        // signers and a threshold policy.
        final rules = <OZParsedContextRule>[
          buildRule(
            id: 0,
            contextType: const OZContextRuleTypeDefault(),
            signers: <OZSmartAccountSigner>[s4],
          ),
          buildRule(
            id: 1,
            contextType: const OZContextRuleTypeCallContract(
              _validContractAddress2,
            ),
            signers: <OZSmartAccountSigner>[s1, s2, s3],
            policies: <String>[_validContractAddress],
          ),
        ];
        final entry = buildCallContractEntry();
        expect(
          manager.resolveContextRuleIdsForEntryWithRules(
            entry,
            <OZSmartAccountSigner>[s2, s3],
            rules,
            latestLedger: null,
          ),
          <int>[1],
        );
        // The resolver does not evaluate policies, so one selected signer
        // also picks the rule.
        expect(
          manager.resolveContextRuleIdsForEntryWithRules(
            entry,
            <OZSmartAccountSigner>[s2],
            rules,
            latestLedger: null,
          ),
          <int>[1],
        );
      });

      test('selectedSubsetOfMultipleRules_throwsAmbiguous', () {
        final manager = _manager(_buildKit());
        final s1 = OZDelegatedSigner(_validAccountAddress);
        final s2 = OZDelegatedSigner(
          'GBVRV25F7XA5I2L3ILSA6XW3OCWLKGGLG4OP2EHKTWC5IHQ3EV26FQLS',
        );
        final s3 = OZDelegatedSigner(
          'GADQQCIKBMGA2DQPCAIREEYUCULBOGAZDINRYHI6D4QCCIRDEQSSMYVS',
        );
        // Two rules where selected [s1] is a subset of both.
        final ruleA = buildRule(
          id: 81,
          contextType: const OZContextRuleTypeDefault(),
          signers: <OZSmartAccountSigner>[s1, s2],
          policies: <String>[_validContractAddress2],
        );
        final ruleB = buildRule(
          id: 82,
          contextType: const OZContextRuleTypeDefault(),
          signers: <OZSmartAccountSigner>[s1, s3],
          policies: <String>[_validContractAddress2],
        );
        final entry = buildCallContractEntry();
        try {
          manager.resolveContextRuleIdsForEntryWithRules(
            entry,
            <OZSmartAccountSigner>[s1],
            <OZParsedContextRule>[ruleA, ruleB],
            latestLedger: null,
          );
          fail('Expected SmartAccountValidationException');
        } on SmartAccountValidationException catch (e) {
          expect(
            e.message,
            contains(
              'Pass the rule IDs through resolveContextRuleIds. '
              'Matched 2 rules: 81, 82.',
            ),
          );
        }
      });
    },
  );

  group('resolveContextRuleIdsForEntry empty candidates', () {
    test('noMatchingRule_throwsWithDefaultRuleHint', () {
      final manager = _manager(_buildKit());
      // Provide a rule that does not match the CallContract context type
      // and is also not a Default rule, so candidates is empty.
      final unrelated = buildRule(
        id: 91,
        contextType: OZContextRuleTypeCallContract(_validContractAddress),
        signers: <OZSmartAccountSigner>[
          OZDelegatedSigner(_validAccountAddress),
        ],
      );
      final unrelated2 = buildRule(
        id: 92,
        contextType: OZContextRuleTypeCallContract(_validContractAddress),
        signers: <OZSmartAccountSigner>[
          OZDelegatedSigner(_validAccountAddress),
        ],
      );
      // Entry targets _validContractAddress2; neither rule matches.
      final entry = buildCallContractEntry(
        targetContract: _validContractAddress2,
      );
      try {
        manager.resolveContextRuleIdsForEntryWithRules(
          entry,
          <OZSmartAccountSigner>[OZDelegatedSigner(_validAccountAddress)],
          <OZParsedContextRule>[unrelated, unrelated2],
          latestLedger: null,
        );
        fail('Expected SmartAccountValidationException');
      } on SmartAccountValidationException catch (e) {
        expect(
          e.message.contains('Default'),
          isTrue,
          reason: 'Should mention Default-rule hint, got: ${e.message}',
        );
      }
    });
  });
}

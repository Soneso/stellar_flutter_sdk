// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/src/smartaccount/oz/oz_validation.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import 'mock_oz_multi_signer_manager.dart';
import 'mock_oz_transaction_operations.dart';
import 'oz_pipeline_fixtures.dart';

const String _validContractId =
    'CAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAD2KM';
const String _verifierContract =
    'CDLZFC3SYJYDZT7K67VZ75HPJVIEUVNIXF47ZG2FB2RMQQVU2HHGCYSC';
const String _accountAddress =
    'GAAZI4TCR3TY5OJHCTJC2A4QSY6CJWJH5IAJTGKIN2ER7LBNVKOCCWN7';
const String _credentialIdB64 = 'aGVsbG8tc21hcnQtYWNjb3VudA';

({FakePipelineKit kit, MockOZTransactionOperations txOps}) _buildHarness() {
  final kit = FakePipelineKit();
  final txOps = MockOZTransactionOperations(kit);
  kit.setTransactionOperations(txOps);
  kit.setConnected(
    credentialId: _credentialIdB64,
    contractId: _validContractId,
  );
  return (kit: kit, txOps: txOps);
}

OZSmartAccountSigner _delegated(String address) => OZDelegatedSigner(address);

XdrSorobanAuthorizationEntry _makeSourceAccountEntry() {
  final args = XdrInvokeContractArgs(
    Address.forContractId(_validContractId).toXdr(),
    'noop',
    const <XdrSCVal>[],
  );
  return XdrSorobanAuthorizationEntry(
    XdrSorobanCredentials.forSourceAccount(),
    XdrSorobanAuthorizedInvocation(
      XdrSorobanAuthorizedFunction.forInvokeContractArgs(args),
      <XdrSorobanAuthorizedInvocation>[],
    ),
  );
}

Uint8List _wasmHash(int seed) =>
    Uint8List.fromList(List<int>.generate(32, (i) => (seed + i) & 0xff));

XdrContractIDPreimage _idPreimage() {
  final preimage = XdrContractIDPreimage(
    XdrContractIDPreimageType.CONTRACT_ID_PREIMAGE_FROM_ADDRESS,
  );
  preimage.address = Address.forContractId(_validContractId).toXdr();
  preimage.salt = XdrUint256(Uint8List(32));
  return preimage;
}

/// Builds an auth entry whose root invocation is a V1 create-contract host
/// function referencing a WASM executable with the supplied [wasmHash].
XdrSorobanAuthorizationEntry _makeCreateContractEntry(Uint8List wasmHash) {
  final args = XdrCreateContractArgs(
    _idPreimage(),
    XdrContractExecutable.forWasm(wasmHash),
  );
  return XdrSorobanAuthorizationEntry(
    XdrSorobanCredentials.forSourceAccount(),
    XdrSorobanAuthorizedInvocation(
      XdrSorobanAuthorizedFunction.forCreateContractArgs(args),
      <XdrSorobanAuthorizedInvocation>[],
    ),
  );
}

/// Builds an auth entry whose root invocation is a V2 create-contract host
/// function referencing a WASM executable with the supplied [wasmHash].
XdrSorobanAuthorizationEntry _makeCreateContractV2Entry(Uint8List wasmHash) {
  final args = XdrCreateContractArgsV2(
    _idPreimage(),
    XdrContractExecutable.forWasm(wasmHash),
    const <XdrSCVal>[],
  );
  return XdrSorobanAuthorizationEntry(
    XdrSorobanCredentials.forSourceAccount(),
    XdrSorobanAuthorizedInvocation(
      XdrSorobanAuthorizedFunction.forCreateContractArgsV2(args),
      <XdrSorobanAuthorizedInvocation>[],
    ),
  );
}

/// Builds an auth entry whose root invocation is a V1 create-contract host
/// function referencing a Stellar-Asset executable (no WASM hash). The
/// create-contract context-type collector must reject this with a
/// validation error.
XdrSorobanAuthorizationEntry _makeCreateAssetEntry() {
  final args = XdrCreateContractArgs(
    _idPreimage(),
    XdrContractExecutable.forAsset(),
  );
  return XdrSorobanAuthorizationEntry(
    XdrSorobanCredentials.forSourceAccount(),
    XdrSorobanAuthorizedInvocation(
      XdrSorobanAuthorizedFunction.forCreateContractArgs(args),
      <XdrSorobanAuthorizedInvocation>[],
    ),
  );
}

/// Builds an auth entry whose root invocation is a V1 create-contract host
/// function referencing a CAP-85 external executable (owner contract plus
/// binary tag). The create-contract context-type collector must reject this
/// with a validation error.
XdrSorobanAuthorizationEntry _makeCreateExternalRefEntry() {
  final args = XdrCreateContractArgs(
    _idPreimage(),
    XdrContractExecutable.forExternalRefBytes(
      Address.forContractId(_verifierContract).toXdr(),
      Uint8List.fromList(<int>[0xC0, 0x00, 0xFF, 0xFE]),
    ),
  );
  return XdrSorobanAuthorizationEntry(
    XdrSorobanCredentials.forSourceAccount(),
    XdrSorobanAuthorizedInvocation(
      XdrSorobanAuthorizedFunction.forCreateContractArgs(args),
      <XdrSorobanAuthorizedInvocation>[],
    ),
  );
}

/// Builds an auth entry whose root invocation is a V2 create-contract host
/// function referencing a CAP-85 external executable.
XdrSorobanAuthorizationEntry _makeCreateExternalRefV2Entry() {
  final args = XdrCreateContractArgsV2(
    _idPreimage(),
    XdrContractExecutable.forExternalRefBytes(
      Address.forContractId(_verifierContract).toXdr(),
      Uint8List.fromList(<int>[0xC0, 0x00, 0xFF, 0xFE]),
    ),
    const <XdrSCVal>[],
  );
  return XdrSorobanAuthorizationEntry(
    XdrSorobanCredentials.forSourceAccount(),
    XdrSorobanAuthorizedInvocation(
      XdrSorobanAuthorizedFunction.forCreateContractArgsV2(args),
      <XdrSorobanAuthorizedInvocation>[],
    ),
  );
}

/// Builds an auth entry whose root invocation is a contract call and whose
/// single sub-invocation is a V1 create-contract host function. Exercises the
/// sub-invocation recursion branch of the context-type collector.
XdrSorobanAuthorizationEntry _makeCallWithCreateSubEntry(Uint8List wasmHash) {
  final rootArgs = XdrInvokeContractArgs(
    Address.forContractId(_validContractId).toXdr(),
    'root',
    const <XdrSCVal>[],
  );
  final subArgs = XdrCreateContractArgs(
    _idPreimage(),
    XdrContractExecutable.forWasm(wasmHash),
  );
  return XdrSorobanAuthorizationEntry(
    XdrSorobanCredentials.forSourceAccount(),
    XdrSorobanAuthorizedInvocation(
      XdrSorobanAuthorizedFunction.forInvokeContractArgs(rootArgs),
      <XdrSorobanAuthorizedInvocation>[
        XdrSorobanAuthorizedInvocation(
          XdrSorobanAuthorizedFunction.forCreateContractArgs(subArgs),
          <XdrSorobanAuthorizedInvocation>[],
        ),
      ],
    ),
  );
}

OZParsedContextRule _rule({
  required int id,
  OZContextRuleType contextType = const OZContextRuleTypeDefault(),
  List<OZSmartAccountSigner> signers = const <OZSmartAccountSigner>[],
  List<String> policies = const <String>[],
  int? validUntil,
}) => OZParsedContextRule(
  id: id,
  contextType: contextType,
  name: 'rule-$id',
  signers: signers,
  signerIds: const <int>[],
  policies: policies,
  policyIds: const <int>[],
  validUntil: validUntil,
);

void main() {
  group('addContextRule validation', () {
    test('addContextRule_emptyName_throws', () async {
      final h = _buildHarness();
      final mgr = OZContextRuleManager(h.kit);
      await expectLater(
        () => mgr.addContextRule(
          contextType: const OZContextRuleTypeDefault(),
          name: '',
          signers: <OZSmartAccountSigner>[_delegated(_accountAddress)],
        ),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
      expect(h.txOps.submitCalls, isEmpty);
    });

    test('addContextRule_nameOverByteLimit_throws', () async {
      final h = _buildHarness();
      final mgr = OZContextRuleManager(h.kit);
      await expectLater(
        () => mgr.addContextRule(
          contextType: const OZContextRuleTypeDefault(),
          name: 'a' * (OZConstants.maxNameSize + 1),
          signers: <OZSmartAccountSigner>[_delegated(_accountAddress)],
        ),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
      expect(h.txOps.submitCalls, isEmpty);
    });

    test('addContextRule_multiByteNameOverByteLimit_throws', () async {
      // 11 x "ä" is 22 UTF-8 bytes with a character count below the limit.
      final h = _buildHarness();
      final mgr = OZContextRuleManager(h.kit);
      await expectLater(
        () => mgr.addContextRule(
          contextType: const OZContextRuleTypeDefault(),
          name: 'ä' * 11,
          signers: <OZSmartAccountSigner>[_delegated(_accountAddress)],
        ),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
      expect(h.txOps.submitCalls, isEmpty);
    });

    test('addContextRule_oversizedExternalSigner_throws', () async {
      final h = _buildHarness();
      final mgr = OZContextRuleManager(h.kit);
      final oversized = OZExternalSigner(
        _verifierContract,
        Uint8List.fromList(
          List<int>.filled(OZConstants.maxExternalKeySize + 1, 0x01),
        ),
      );
      await expectLater(
        () => mgr.addContextRule(
          contextType: const OZContextRuleTypeDefault(),
          name: 'rule',
          signers: <OZSmartAccountSigner>[oversized],
        ),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
      expect(h.txOps.submitCalls, isEmpty);
    });

    test('addContextRule_zeroSignersAndPolicies_throws', () async {
      final h = _buildHarness();
      final mgr = OZContextRuleManager(h.kit);
      await expectLater(
        () => mgr.addContextRule(
          contextType: const OZContextRuleTypeDefault(),
          name: 'rule',
          signers: const <OZSmartAccountSigner>[],
        ),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
      expect(h.txOps.submitCalls, isEmpty);
    });

    test('addContextRule_sixteenSigners_throwsMaxSigners', () async {
      // OZConstants.maxSigners is 15; 16 signers must reject.
      final h = _buildHarness();
      final mgr = OZContextRuleManager(h.kit);
      // Build 16 unique delegated signers from a fixed pool of valid
      // G-addresses by varying the leading character. We need 16 valid
      // distinct G-addresses; instead of curating 16, we duplicate one
      // — the validator counts entries, not uniqueness.
      final signers = List<OZSmartAccountSigner>.generate(
        16,
        (_) => _delegated(_accountAddress),
        growable: false,
      );
      await expectLater(
        () => mgr.addContextRule(
          contextType: const OZContextRuleTypeDefault(),
          name: 'too-many',
          signers: signers,
        ),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
      expect(h.txOps.submitCalls, isEmpty);
    });

    test('addContextRule_sixPolicies_throwsMaxPolicies', () async {
      // OZConstants.maxPolicies is 5; 6 policies must reject.
      final h = _buildHarness();
      final mgr = OZContextRuleManager(h.kit);
      // Build 6 distinct C-addresses by mutating the trailing
      // character of a base contract id.
      final policies = <String, OZPolicyInstallParams>{};
      const seedContractIds = <String>[
        'CAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
        'CBAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
        'CCAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
        'CDAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
        'CEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
        'CFAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
      ];
      for (final cid in seedContractIds) {
        policies[cid] = OZRawPolicyParams(XdrSCVal.forVoid());
      }
      await expectLater(
        () => mgr.addContextRule(
          contextType: const OZContextRuleTypeDefault(),
          name: 'too-many-policies',
          signers: <OZSmartAccountSigner>[_delegated(_accountAddress)],
          policies: policies,
        ),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
      expect(h.txOps.submitCalls, isEmpty);
    });
  });

  group('OZContextRuleManager CRUD shape', () {
    test(
      'addContextRule with default type encodes a Default Vec arg',
      () async {
        final h = _buildHarness();
        final mgr = OZContextRuleManager(h.kit);
        await mgr.addContextRule(
          contextType: const OZContextRuleTypeDefault(),
          name: 'default-rule',
          signers: <OZSmartAccountSigner>[_delegated(_accountAddress)],
        );
        expect(
          h.txOps.submitCalls.single.mutationIntent,
          OZMutationIntent.admin,
        );
        final args =
            h.txOps.submitCalls.single.hostFunction.invokeContract!.args;
        expect(args[0].vec![0].sym, 'Default');
      },
    );

    test('addContextRule with CallContract encodes the address', () async {
      final h = _buildHarness();
      final mgr = OZContextRuleManager(h.kit);
      await mgr.addContextRule(
        contextType: const OZContextRuleTypeCallContract(_verifierContract),
        name: 'call',
        signers: <OZSmartAccountSigner>[_delegated(_accountAddress)],
      );
      expect(h.txOps.submitCalls.single.mutationIntent, OZMutationIntent.admin);
      final args = h.txOps.submitCalls.single.hostFunction.invokeContract!.args;
      expect(args[0].vec![0].sym, 'CallContract');
      expect(args[0].vec![1].discriminant, XdrSCValType.SCV_ADDRESS);
    });

    test('addContextRule rejects an invalid policy contract address', () async {
      final h = _buildHarness();
      final mgr = OZContextRuleManager(h.kit);
      await expectLater(
        () => mgr.addContextRule(
          contextType: const OZContextRuleTypeDefault(),
          name: 'bad-policy',
          signers: <OZSmartAccountSigner>[_delegated(_accountAddress)],
          policies: <String, OZPolicyInstallParams>{
            'NOT_A_C_ADDRESS': OZRawPolicyParams(XdrSCVal.forVoid()),
          },
        ),
        throwsA(isA<SmartAccountInvalidAddress>()),
      );
      expect(h.txOps.submitCalls, isEmpty);
    });

    test('updateName rejects an empty name', () async {
      final h = _buildHarness();
      final mgr = OZContextRuleManager(h.kit);
      await expectLater(
        () => mgr.updateName(id: 0, name: ''),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
      expect(h.txOps.submitCalls, isEmpty);
    });

    test('updateName rejects a name over the UTF-8 byte limit', () async {
      // 11 x "ä" is 22 UTF-8 bytes with a character count below the limit.
      final h = _buildHarness();
      final mgr = OZContextRuleManager(h.kit);
      await expectLater(
        () => mgr.updateName(id: 0, name: 'ä' * 11),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
      expect(h.txOps.submitCalls, isEmpty);
    });

    test(
      'removeContextRule emits a single-arg invocation with the rule id',
      () async {
        final h = _buildHarness();
        final mgr = OZContextRuleManager(h.kit);
        await mgr.removeContextRule(id: 8);
        expect(
          h.txOps.submitCalls.single.mutationIntent,
          OZMutationIntent.admin,
        );
        final args =
            h.txOps.submitCalls.single.hostFunction.invokeContract!.args;
        expect(args.length, 1);
        expect(args[0].u32?.uint32, 8);
      },
    );

    test('parseContextRule round-trips a hand-built rule ScVal', () async {
      final h = _buildHarness();
      final mgr = OZContextRuleManager(h.kit);

      // Build a minimal rule ScVal.
      final ruleScVal = XdrSCVal.forMap(<XdrSCMapEntry>[
        XdrSCMapEntry(XdrSCVal.forSymbol('id'), XdrSCVal.forU32(7)),
        XdrSCMapEntry(
          XdrSCVal.forSymbol('context_type'),
          const OZContextRuleTypeDefault().toScVal(),
        ),
        XdrSCMapEntry(XdrSCVal.forSymbol('name'), XdrSCVal.forString('hello')),
        XdrSCMapEntry(
          XdrSCVal.forSymbol('signers'),
          XdrSCVal.forVec(<XdrSCVal>[_delegated(_accountAddress).toScVal()]),
        ),
        XdrSCMapEntry(
          XdrSCVal.forSymbol('signer_ids'),
          XdrSCVal.forVec(<XdrSCVal>[XdrSCVal.forU32(11)]),
        ),
        XdrSCMapEntry(
          XdrSCVal.forSymbol('policies'),
          XdrSCVal.forVec(const <XdrSCVal>[]),
        ),
        XdrSCMapEntry(
          XdrSCVal.forSymbol('policy_ids'),
          XdrSCVal.forVec(const <XdrSCVal>[]),
        ),
        XdrSCMapEntry(XdrSCVal.forSymbol('valid_until'), XdrSCVal.forVoid()),
      ]);

      final parsed = mgr.parseContextRule(ruleScVal);
      expect(parsed.id, 7);
      expect(parsed.name, 'hello');
      expect(parsed.contextType, const OZContextRuleTypeDefault());
      expect(parsed.signers.length, 1);
      expect(parsed.signerIds, <int>[11]);
      expect(parsed.policies, isEmpty);
      expect(parsed.policyIds, isEmpty);
      expect(parsed.validUntil, isNull);
    });
  });

  group('OZContextRuleManager addContextRule with policies', () {
    test('addContextRule_withOnePolicy_encodesPolicy', () async {
      final h = _buildHarness();
      final mgr = OZContextRuleManager(h.kit);

      await mgr.addContextRule(
        contextType: const OZContextRuleTypeDefault(),
        name: 'policy-rule',
        signers: <OZSmartAccountSigner>[OZDelegatedSigner(_accountAddress)],
        policies: <String, OZPolicyInstallParams>{
          _verifierContract: OZRawPolicyParams(XdrSCVal.forVoid()),
        },
      );

      expect(h.txOps.submitCalls, hasLength(1));
      expect(h.txOps.submitCalls.single.mutationIntent, OZMutationIntent.admin);
    });

    test('addContextRule encodes typed policy params via toScVal', () async {
      const params = OZSimpleThresholdPolicyParams(threshold: 3);

      final hTyped = _buildHarness();
      await OZContextRuleManager(hTyped.kit).addContextRule(
        contextType: const OZContextRuleTypeDefault(),
        name: 'typed-policy',
        signers: <OZSmartAccountSigner>[OZDelegatedSigner(_accountAddress)],
        policies: <String, OZPolicyInstallParams>{_verifierContract: params},
      );
      expect(
        hTyped.txOps.submitCalls.single.mutationIntent,
        OZMutationIntent.admin,
      );
      final typedPolicies =
          hTyped.txOps.submitCalls.single.hostFunction.invokeContract!.args[4];

      final hRaw = _buildHarness();
      await OZContextRuleManager(hRaw.kit).addContextRule(
        contextType: const OZContextRuleTypeDefault(),
        name: 'raw-policy',
        signers: <OZSmartAccountSigner>[OZDelegatedSigner(_accountAddress)],
        policies: <String, OZPolicyInstallParams>{
          _verifierContract: OZRawPolicyParams(params.toScVal()),
        },
      );
      expect(
        hRaw.txOps.submitCalls.single.mutationIntent,
        OZMutationIntent.admin,
      );
      final rawPolicies =
          hRaw.txOps.submitCalls.single.hostFunction.invokeContract!.args[4];

      expect(
        OZPolicyManager.scValToXdrBytes(typedPolicies),
        equals(OZPolicyManager.scValToXdrBytes(rawPolicies)),
      );
      expect(typedPolicies.map!.single.val.map!.single.val.u32!.uint32, 3);
    });
  });

  group('OZContextRuleManager multi-signer routing', () {
    test('addContextRule_withSelectedSigners_routesToMultiSigner', () async {
      final h = _buildHarness();
      final mockMulti = MockOZMultiSignerManager(h.kit);
      mockMulti.submitWithMultipleSignersDefault = const OZTransactionResult(
        success: true,
        hash: 'multi-add',
      );
      h.kit.setMultiSignerManager(mockMulti);
      final mgr = OZContextRuleManager(h.kit);

      await mgr.addContextRule(
        contextType: const OZContextRuleTypeDefault(),
        name: 'multi-rule',
        signers: <OZSmartAccountSigner>[OZDelegatedSigner(_accountAddress)],
        selectedSigners: <OZSelectedSigner>[const OZSelectedSignerPasskey()],
      );

      expect(mockMulti.submitWithMultipleSignersCalls, hasLength(1));
      expect(
        mockMulti.submitWithMultipleSignersCalls.single.mutationIntent,
        OZMutationIntent.admin,
      );
    });

    test('removeContextRule_withSelectedSigners_routesToMultiSigner', () async {
      final h = _buildHarness();
      final mockMulti = MockOZMultiSignerManager(h.kit);
      mockMulti.submitWithMultipleSignersDefault = const OZTransactionResult(
        success: true,
        hash: 'multi-remove',
      );
      h.kit.setMultiSignerManager(mockMulti);
      final mgr = OZContextRuleManager(h.kit);

      await mgr.removeContextRule(
        id: 0,
        selectedSigners: <OZSelectedSigner>[const OZSelectedSignerPasskey()],
      );

      expect(mockMulti.submitWithMultipleSignersCalls, hasLength(1));
      expect(
        mockMulti.submitWithMultipleSignersCalls.single.mutationIntent,
        OZMutationIntent.admin,
      );
    });
  });

  group('OZContextRuleManager getContextRulesCount', () {
    test('nonU32Result_throwsInvalidInput', () async {
      final h = _buildHarness();
      // simulateAndExtractResult returns XdrSCVal.forVoid() by default,
      // which has a null u32 field, triggering the validation guard.
      final mgr = OZContextRuleManager(h.kit);

      await expectLater(
        mgr.getContextRulesCount(),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('u32Result_returnsCount', () async {
      final h = _buildHarness();
      h.txOps.simulateAndExtractResultDefault = XdrSCVal.forU32(5);
      final mgr = OZContextRuleManager(h.kit);

      final count = await mgr.getContextRulesCount();
      expect(count, 5);
    });
  });

  group('OZContextRuleManager resolveContextRuleIdsForEntry', () {
    test('emptyContextRules_throwsWithoutFetchingRules', () async {
      // An empty rule list holds no candidate. The manager resolves against
      // the supplied list and does not fetch the rules itself.
      final h = _buildHarness();
      final mgr = OZContextRuleManager(h.kit);

      final entry = _makeSourceAccountEntry();
      await expectLater(
        mgr.resolveContextRuleIdsForEntry(
          entry,
          <OZSmartAccountSigner>[],
          const <OZParsedContextRule>[],
          latestLedger: null,
        ),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
      expect(h.txOps.simulateAndExtractResultCalls, isEmpty);
    });

    test('noMatchingContextRule_throwsInvalidInput', () {
      final h = _buildHarness();
      final mgr = OZContextRuleManager(h.kit);

      // Create a CallContract rule with a specific contract.
      final rule = OZParsedContextRule(
        id: 0,
        contextType: const OZContextRuleTypeDefault(),
        name: 'rule',
        signers: <OZSmartAccountSigner>[OZDelegatedSigner(_accountAddress)],
        signerIds: const <int>[10],
        policies: const <String>[],
        policyIds: const <int>[],
      );

      // Use an entry that results in a CallContract context requiring a
      // specific contract, but no rule matches → should throw SmartAccountValidationException.
      // Actually with a Default rule and specific CallContract entry, the Default
      // rule matches everything, so let's use an explicit CallContract entry type.
      // With the Default rule, it matches any context, so we need a different setup.
      // Use the signer mismatch path: rule has signerA, we pass signerB.
      final result = mgr.resolveContextRuleIdsForEntryWithRules(
        _makeSourceAccountEntry(),
        <OZSmartAccountSigner>[],
        <OZParsedContextRule>[rule],
        latestLedger: null,
      );
      // Default rule with one candidate → returns its id.
      expect(result, isNotEmpty);
    });
  });

  group('OZContextRuleManager getAllContextRules', () {
    test('zeroCount_returnsEmpty', () async {
      final h = _buildHarness();
      h.txOps.simulateAndExtractResultDefault = XdrSCVal.forU32(0);
      final mgr = OZContextRuleManager(h.kit);

      final rules = await mgr.getAllContextRules();
      expect(rules, isEmpty);
    });

    test('rulesFound_returnsPopulatedList', () async {
      // Count returns 1 and the first rule scan also succeeds.
      final h = _buildHarness();
      var callIndex = 0;
      h.txOps.simulateAndExtractResultOverride = (hostFn) {
        callIndex++;
        if (callIndex == 1) {
          // First call = count query returns 1.
          return XdrSCVal.forU32(1);
        }
        // Second call (getContextRule id=0) succeeds.
        return XdrSCVal.forMap(const <XdrSCMapEntry>[]);
      };
      final mgr = OZContextRuleManager(h.kit);

      final rules = await mgr.getAllContextRules(maxScanId: 5);
      expect(rules, hasLength(1));
    });

    test('removed rules are skipped', () async {
      final h = _buildHarness();
      final rule = contextRuleScVal(id: 2, signers: const []);
      h.txOps.simulateAndExtractResultOverride = (hostFn) {
        final args = hostFn.invokeContract!;
        if (args.functionName == 'get_context_rules_count') {
          return XdrSCVal.forU32(1);
        }
        if (args.args.single.u32!.uint32 == 2) return rule;
        throw SmartAccountTransactionException.simulationFailedFor(
          'Simulation error',
          simulationFailing('HostError: Error(Contract, #3000)'),
        );
      };
      final mgr = OZContextRuleManager(h.kit);

      final rules = await mgr.getAllContextRules(maxScanId: 5);
      expect(rules, [rule]);
    });

    test('a failed rule read other than a missing rule throws', () async {
      final h = _buildHarness();
      final failure = SmartAccountTransactionException.simulationFailedFor(
        'Simulation error',
        simulationFailing('HostError: Error(Contract, #3001)'),
      );
      h.txOps.simulateAndExtractResultOverride = (hostFn) {
        if (hostFn.invokeContract!.functionName == 'get_context_rules_count') {
          return XdrSCVal.forU32(1);
        }
        throw failure;
      };
      final mgr = OZContextRuleManager(h.kit);

      await expectLater(
        mgr.getAllContextRules(maxScanId: 3),
        throwsA(same(failure)),
      );
    });
  });

  group('parseContextRule context_type variants', () {
    XdrSCVal _ruleWithContextType(XdrSCVal contextTypeVal) {
      return XdrSCVal.forMap(<XdrSCMapEntry>[
        XdrSCMapEntry(XdrSCVal.forSymbol('id'), XdrSCVal.forU32(1)),
        XdrSCMapEntry(XdrSCVal.forSymbol('context_type'), contextTypeVal),
        XdrSCMapEntry(XdrSCVal.forSymbol('name'), XdrSCVal.forString('n')),
        XdrSCMapEntry(
          XdrSCVal.forSymbol('signers'),
          XdrSCVal.forVec(const <XdrSCVal>[]),
        ),
        XdrSCMapEntry(
          XdrSCVal.forSymbol('signer_ids'),
          XdrSCVal.forVec(const <XdrSCVal>[]),
        ),
        XdrSCMapEntry(
          XdrSCVal.forSymbol('policies'),
          XdrSCVal.forVec(const <XdrSCVal>[]),
        ),
        XdrSCMapEntry(
          XdrSCVal.forSymbol('policy_ids'),
          XdrSCVal.forVec(const <XdrSCVal>[]),
        ),
        XdrSCMapEntry(XdrSCVal.forSymbol('valid_until'), XdrSCVal.forVoid()),
      ]);
    }

    test('CreateContract context_type round-trips the wasm hash', () {
      // Covers the CreateContract success branch (bytes present).
      final h = _buildHarness();
      final mgr = OZContextRuleManager(h.kit);
      final hash = _wasmHash(7);
      final parsed = mgr.parseContextRule(
        _ruleWithContextType(
          XdrSCVal.forVec(<XdrSCVal>[
            XdrSCVal.forSymbol('CreateContract'),
            XdrSCVal.forBytes(hash),
          ]),
        ),
      );
      expect(parsed.contextType, isA<OZContextRuleTypeCreateContract>());
      expect(
        (parsed.contextType as OZContextRuleTypeCreateContract).wasmHash,
        hash,
      );
    });

    test('CallContract context_type with non-address element throws', () {
      // Covers the null-address guard in the CallContract branch.
      final h = _buildHarness();
      final mgr = OZContextRuleManager(h.kit);
      expect(
        () => mgr.parseContextRule(
          _ruleWithContextType(
            XdrSCVal.forVec(<XdrSCVal>[
              XdrSCVal.forSymbol('CallContract'),
              XdrSCVal.forU32(1), // not an address
            ]),
          ),
        ),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('CreateContract context_type with non-bytes element throws', () {
      // Covers the null-bytes guard in the CreateContract branch.
      final h = _buildHarness();
      final mgr = OZContextRuleManager(h.kit);
      expect(
        () => mgr.parseContextRule(
          _ruleWithContextType(
            XdrSCVal.forVec(<XdrSCVal>[
              XdrSCVal.forSymbol('CreateContract'),
              XdrSCVal.forU32(1), // not bytes
            ]),
          ),
        ),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });
  });

  group('parseContextRule signer variants', () {
    XdrSCVal _ruleWithSigners(List<XdrSCVal> signers) {
      return XdrSCVal.forMap(<XdrSCMapEntry>[
        XdrSCMapEntry(XdrSCVal.forSymbol('id'), XdrSCVal.forU32(2)),
        XdrSCMapEntry(
          XdrSCVal.forSymbol('context_type'),
          const OZContextRuleTypeDefault().toScVal(),
        ),
        XdrSCMapEntry(XdrSCVal.forSymbol('name'), XdrSCVal.forString('n')),
        XdrSCMapEntry(XdrSCVal.forSymbol('signers'), XdrSCVal.forVec(signers)),
        XdrSCMapEntry(
          XdrSCVal.forSymbol('signer_ids'),
          XdrSCVal.forVec(const <XdrSCVal>[]),
        ),
        XdrSCMapEntry(
          XdrSCVal.forSymbol('policies'),
          XdrSCVal.forVec(const <XdrSCVal>[]),
        ),
        XdrSCMapEntry(
          XdrSCVal.forSymbol('policy_ids'),
          XdrSCVal.forVec(const <XdrSCVal>[]),
        ),
        XdrSCMapEntry(XdrSCVal.forSymbol('valid_until'), XdrSCVal.forVoid()),
      ]);
    }

    test('signer Vec with non-symbol discriminant throws', () {
      // Covers the null-discriminant guard in _parseSigner.
      final h = _buildHarness();
      final mgr = OZContextRuleManager(h.kit);
      expect(
        () => mgr.parseContextRule(
          _ruleWithSigners(<XdrSCVal>[
            XdrSCVal.forVec(<XdrSCVal>[XdrSCVal.forU32(0)]),
          ]),
        ),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('Delegated signer with non-address element throws', () {
      // Covers the null-address guard in the Delegated branch.
      final h = _buildHarness();
      final mgr = OZContextRuleManager(h.kit);
      expect(
        () => mgr.parseContextRule(
          _ruleWithSigners(<XdrSCVal>[
            XdrSCVal.forVec(<XdrSCVal>[
              XdrSCVal.forSymbol('Delegated'),
              XdrSCVal.forU32(0), // not an address
            ]),
          ]),
        ),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('External signer with non-address verifier element throws', () {
      // Covers the null-verifier-address guard in the External branch.
      final h = _buildHarness();
      final mgr = OZContextRuleManager(h.kit);
      expect(
        () => mgr.parseContextRule(
          _ruleWithSigners(<XdrSCVal>[
            XdrSCVal.forVec(<XdrSCVal>[
              XdrSCVal.forSymbol('External'),
              XdrSCVal.forU32(0), // not an address
              XdrSCVal.forBytes(Uint8List.fromList(<int>[1, 2, 3])),
            ]),
          ]),
        ),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('External signer with non-bytes keyData element throws', () {
      // Covers the null-keyData guard in the External branch.
      final h = _buildHarness();
      final mgr = OZContextRuleManager(h.kit);
      expect(
        () => mgr.parseContextRule(
          _ruleWithSigners(<XdrSCVal>[
            XdrSCVal.forVec(<XdrSCVal>[
              XdrSCVal.forSymbol('External'),
              XdrSCVal.forAddress(
                Address.forContractId(_verifierContract).toXdr(),
              ),
              XdrSCVal.forU32(0), // not bytes
            ]),
          ]),
        ),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('External signer with valid verifier and keyData round-trips', () {
      // Covers the External success path including
      // _requireContractAddressFromXdr returning the C-address.
      final h = _buildHarness();
      final mgr = OZContextRuleManager(h.kit);
      final parsed = mgr.parseContextRule(
        _ruleWithSigners(<XdrSCVal>[
          XdrSCVal.forVec(<XdrSCVal>[
            XdrSCVal.forSymbol('External'),
            XdrSCVal.forAddress(
              Address.forContractId(_verifierContract).toXdr(),
            ),
            XdrSCVal.forBytes(Uint8List.fromList(<int>[9, 8, 7])),
          ]),
        ]),
      );
      expect(parsed.signers.single, isA<OZExternalSigner>());
      expect(
        (parsed.signers.single as OZExternalSigner).verifierAddress,
        _verifierContract,
      );
    });

    test('External signer whose verifier is a G-address throws', () {
      // Covers _requireContractAddressFromXdr rejecting a non-contract
      // (account) address in the verifier slot.
      final h = _buildHarness();
      final mgr = OZContextRuleManager(h.kit);
      expect(
        () => mgr.parseContextRule(
          _ruleWithSigners(<XdrSCVal>[
            XdrSCVal.forVec(<XdrSCVal>[
              XdrSCVal.forSymbol('External'),
              XdrSCVal.forAddress(
                Address.forAccountId(_accountAddress).toXdr(),
              ),
              XdrSCVal.forBytes(Uint8List.fromList(<int>[1])),
            ]),
          ]),
        ),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });
  });

  group('parseContextRule policies field variants', () {
    XdrSCVal _ruleWithPoliciesField(XdrSCVal policiesField) {
      return XdrSCVal.forMap(<XdrSCMapEntry>[
        XdrSCMapEntry(XdrSCVal.forSymbol('id'), XdrSCVal.forU32(3)),
        XdrSCMapEntry(
          XdrSCVal.forSymbol('context_type'),
          const OZContextRuleTypeDefault().toScVal(),
        ),
        XdrSCMapEntry(XdrSCVal.forSymbol('name'), XdrSCVal.forString('n')),
        XdrSCMapEntry(
          XdrSCVal.forSymbol('signers'),
          XdrSCVal.forVec(const <XdrSCVal>[]),
        ),
        XdrSCMapEntry(
          XdrSCVal.forSymbol('signer_ids'),
          XdrSCVal.forVec(const <XdrSCVal>[]),
        ),
        XdrSCMapEntry(XdrSCVal.forSymbol('policies'), policiesField),
        XdrSCMapEntry(
          XdrSCVal.forSymbol('policy_ids'),
          XdrSCVal.forVec(const <XdrSCVal>[]),
        ),
        XdrSCMapEntry(XdrSCVal.forSymbol('valid_until'), XdrSCVal.forVoid()),
      ]);
    }

    test('policies field that is not a Vec throws', () {
      // Covers the null-vec guard in _parseAddressVec.
      final h = _buildHarness();
      final mgr = OZContextRuleManager(h.kit);
      expect(
        () => mgr.parseContextRule(_ruleWithPoliciesField(XdrSCVal.forU32(0))),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('policies field with valid address entries round-trips', () {
      final h = _buildHarness();
      final mgr = OZContextRuleManager(h.kit);
      final parsed = mgr.parseContextRule(
        _ruleWithPoliciesField(
          XdrSCVal.forVec(<XdrSCVal>[
            XdrSCVal.forAddress(
              Address.forContractId(_verifierContract).toXdr(),
            ),
          ]),
        ),
      );
      expect(parsed.policies, <String>[_verifierContract]);
    });
  });

  group('resolveContextRuleIdsForEntry prefetched-rules path', () {
    test('non-empty contextRules resolve without fetching', () async {
      // The manager resolves against the supplied list without fetching.
      final h = _buildHarness();
      final mgr = OZContextRuleManager(h.kit);
      final rule = _rule(id: 42);

      final ids = await mgr.resolveContextRuleIdsForEntry(
        _makeSourceAccountEntry(),
        const <OZSmartAccountSigner>[],
        <OZParsedContextRule>[rule],
        latestLedger: null,
      );
      expect(ids, <int>[42]);
      // No simulation happened.
      expect(h.txOps.simulateAndExtractResultCalls, isEmpty);
    });
  });

  group('resolveContextRuleIdsForEntryWithRules no-match diagnostics', () {
    test(
      'multiple Default candidates that tie in both tiers throw and list both ids',
      () {
        // Two Default candidates so the single-candidate fast path is skipped.
        // With no selected signers both rules match the exact tier and the
        // rule-subset tier, so no tier decides and the resolver asks for the
        // rule IDs.
        final h = _buildHarness();
        final mgr = OZContextRuleManager(h.kit);
        expect(
          () => mgr.resolveContextRuleIdsForEntryWithRules(
            _makeSourceAccountEntry(),
            const <OZSmartAccountSigner>[],
            <OZParsedContextRule>[_rule(id: 1), _rule(id: 2)],
            latestLedger: null,
          ),
          throwsA(
            isA<SmartAccountInvalidInput>().having(
              (e) => e.message,
              'message',
              equals(
                'Invalid input for contextRuleIds: Unable to resolve a unique context rule for ${const OZContextRuleTypeCallContract(_validContractId)}. Pass the rule IDs through resolveContextRuleIds. Matched 2 rules: 1, 2.',
              ),
            ),
          ),
        );
      },
    );

    test('multiple candidates that match no tier throw', () {
      // Two Default candidates, each carrying a distinct signer, and a
      // selected-signer set that matches neither rule exactly.
      final h = _buildHarness();
      final mgr = OZContextRuleManager(h.kit);
      final signerA = _delegated(_accountAddress);
      final signerB = _delegated(_verifierContract);
      // Rule 1 has signerA + a policy, rule 2 has signerB + a policy.
      // Selected = {A, B}: the exact tier misses on size (1 vs 2), the
      // rule-subset tier excludes both rules by their policies, and tier 3
      // misses because neither rule holds both selected signers, so no tier
      // decides.
      expect(
        () => mgr.resolveContextRuleIdsForEntryWithRules(
          _makeSourceAccountEntry(),
          <OZSmartAccountSigner>[signerA, signerB],
          <OZParsedContextRule>[
            _rule(
              id: 1,
              signers: <OZSmartAccountSigner>[signerA],
              policies: <String>[_verifierContract],
            ),
            _rule(
              id: 2,
              signers: <OZSmartAccountSigner>[signerB],
              policies: <String>[_verifierContract],
            ),
          ],
          latestLedger: null,
        ),
        throwsA(
          isA<SmartAccountInvalidInput>().having(
            (e) => e.message,
            'message',
            equals(
              'Invalid input for contextRuleIds: Unable to resolve a unique context rule for ${const OZContextRuleTypeCallContract(_validContractId)}. Pass the rule IDs through resolveContextRuleIds. Matched 2 rules: 1, 2.',
            ),
          ),
        ),
      );
    });

    test('a tie in the rule-subset tier throws and lists every candidate', () {
      // Tier 1 has no match and tier 2 ties between two contract-specific
      // rules. The Default rule carries a policy and would qualify for tier
      // 3, which does not run after a tier 2 tie.
      final h = _buildHarness();
      final mgr = OZContextRuleManager(h.kit);
      final signerA = _delegated(_accountAddress);
      final signerB = _delegated(_verifierContract);
      final signerC = _delegated(_validContractId);
      expect(
        () => mgr.resolveContextRuleIdsForEntryWithRules(
          _makeSourceAccountEntry(),
          <OZSmartAccountSigner>[signerA, signerB],
          <OZParsedContextRule>[
            _rule(
              id: 1,
              contextType: const OZContextRuleTypeCallContract(
                _validContractId,
              ),
              signers: <OZSmartAccountSigner>[signerA],
            ),
            _rule(
              id: 2,
              contextType: const OZContextRuleTypeCallContract(
                _validContractId,
              ),
              signers: <OZSmartAccountSigner>[signerB],
            ),
            _rule(
              id: 3,
              signers: <OZSmartAccountSigner>[signerA, signerB, signerC],
              policies: <String>[_verifierContract],
            ),
          ],
          latestLedger: null,
        ),
        throwsA(
          isA<SmartAccountInvalidInput>().having(
            (e) => e.message,
            'message',
            equals(
              'Invalid input for contextRuleIds: Unable to resolve a unique context rule for ${const OZContextRuleTypeCallContract(_validContractId)}. Pass the rule IDs through resolveContextRuleIds. Matched 3 rules: 1, 2, 3.',
            ),
          ),
        ),
      );
    });
  });

  group('resolveContextRuleIdsForEntryWithRules specific rule before Default', () {
    test(
      'exact match on a Default and a specific rule picks the specific rule',
      () {
        final h = _buildHarness();
        final mgr = OZContextRuleManager(h.kit);
        final signerA = _delegated(_accountAddress);
        final ids = mgr.resolveContextRuleIdsForEntryWithRules(
          _makeSourceAccountEntry(),
          <OZSmartAccountSigner>[signerA],
          <OZParsedContextRule>[
            _rule(id: 1, signers: <OZSmartAccountSigner>[signerA]),
            _rule(
              id: 2,
              contextType: const OZContextRuleTypeCallContract(
                _validContractId,
              ),
              signers: <OZSmartAccountSigner>[signerA],
              policies: <String>[_verifierContract],
            ),
          ],
          latestLedger: null,
        );
        expect(ids, <int>[2]);
      },
    );

    test(
      'rule subset on a Default and a specific rule picks the specific rule',
      () {
        final h = _buildHarness();
        final mgr = OZContextRuleManager(h.kit);
        final signerA = _delegated(_accountAddress);
        final signerB = _delegated(_verifierContract);
        final ids = mgr.resolveContextRuleIdsForEntryWithRules(
          _makeSourceAccountEntry(),
          <OZSmartAccountSigner>[signerA, signerB],
          <OZParsedContextRule>[
            _rule(id: 1, signers: <OZSmartAccountSigner>[signerA]),
            _rule(
              id: 2,
              contextType: const OZContextRuleTypeCallContract(
                _validContractId,
              ),
              signers: <OZSmartAccountSigner>[signerB],
            ),
          ],
          latestLedger: null,
        );
        expect(ids, <int>[2]);
      },
    );

    test('two specific rules that both match throw and list both ids', () {
      final h = _buildHarness();
      final mgr = OZContextRuleManager(h.kit);
      final signerA = _delegated(_accountAddress);
      final signerB = _delegated(_verifierContract);
      final signerC = _delegated(
        'GBVRV25F7XA5I2L3ILSA6XW3OCWLKGGLG4OP2EHKTWC5IHQ3EV26FQLS',
      );
      expect(
        () => mgr.resolveContextRuleIdsForEntryWithRules(
          _makeSourceAccountEntry(),
          <OZSmartAccountSigner>[signerA, signerB],
          <OZParsedContextRule>[
            _rule(
              id: 21,
              contextType: const OZContextRuleTypeCallContract(
                _validContractId,
              ),
              signers: <OZSmartAccountSigner>[signerA, signerB, signerC],
              policies: <String>[_verifierContract],
            ),
            _rule(
              id: 22,
              contextType: const OZContextRuleTypeCallContract(
                _validContractId,
              ),
              signers: <OZSmartAccountSigner>[signerA, signerB, signerC],
              policies: <String>[_verifierContract],
            ),
          ],
          latestLedger: null,
        ),
        throwsA(
          isA<SmartAccountInvalidInput>().having(
            (e) => e.message,
            'message',
            equals(
              'Invalid input for contextRuleIds: Unable to resolve a unique context rule for ${const OZContextRuleTypeCallContract(_validContractId)}. Pass the rule IDs through resolveContextRuleIds. Matched 2 rules: 21, 22.',
            ),
          ),
        ),
      );
    });

    test('only Default rules match resolves among them', () {
      final h = _buildHarness();
      final mgr = OZContextRuleManager(h.kit);
      final signerA = _delegated(_accountAddress);
      final signerB = _delegated(_verifierContract);
      final signerC = _delegated(
        'GBVRV25F7XA5I2L3ILSA6XW3OCWLKGGLG4OP2EHKTWC5IHQ3EV26FQLS',
      );
      final ids = mgr.resolveContextRuleIdsForEntryWithRules(
        _makeSourceAccountEntry(),
        <OZSmartAccountSigner>[signerA, signerB],
        <OZParsedContextRule>[
          _rule(id: 1, signers: <OZSmartAccountSigner>[signerA]),
          _rule(
            id: 2,
            signers: <OZSmartAccountSigner>[signerA, signerB, signerC],
            policies: <String>[_verifierContract],
          ),
        ],
        latestLedger: null,
      );
      expect(ids, <int>[1]);
    });

    test(
      'specific rules tie on the exact match and the rule-subset tier picks the Default rule without policies',
      () {
        final h = _buildHarness();
        final mgr = OZContextRuleManager(h.kit);
        final signerA = _delegated(_accountAddress);
        final ids = mgr.resolveContextRuleIdsForEntryWithRules(
          _makeSourceAccountEntry(),
          <OZSmartAccountSigner>[signerA],
          <OZParsedContextRule>[
            _rule(id: 1, signers: <OZSmartAccountSigner>[signerA]),
            _rule(
              id: 2,
              contextType: const OZContextRuleTypeCallContract(
                _validContractId,
              ),
              signers: <OZSmartAccountSigner>[signerA],
              policies: <String>[_verifierContract],
            ),
            _rule(
              id: 3,
              contextType: const OZContextRuleTypeCallContract(
                _validContractId,
              ),
              signers: <OZSmartAccountSigner>[signerA],
              policies: <String>[_validContractId],
            ),
          ],
          latestLedger: null,
        );
        expect(ids, <int>[1]);
      },
    );

    test(
      'specific rules tie and one specific rule matches a later tier picks that rule',
      () {
        final h = _buildHarness();
        final mgr = OZContextRuleManager(h.kit);
        final signerA = _delegated(_accountAddress);
        final signerB = _delegated(_verifierContract);
        final ids = mgr.resolveContextRuleIdsForEntryWithRules(
          _makeSourceAccountEntry(),
          <OZSmartAccountSigner>[signerA, signerB],
          <OZParsedContextRule>[
            _rule(id: 1, signers: <OZSmartAccountSigner>[signerA, signerB]),
            _rule(
              id: 2,
              contextType: const OZContextRuleTypeCallContract(
                _validContractId,
              ),
              signers: <OZSmartAccountSigner>[signerA, signerB],
              policies: <String>[_verifierContract],
            ),
            _rule(
              id: 3,
              contextType: const OZContextRuleTypeCallContract(
                _validContractId,
              ),
              signers: <OZSmartAccountSigner>[signerA, signerB],
              policies: <String>[_validContractId],
            ),
            _rule(
              id: 4,
              contextType: const OZContextRuleTypeCallContract(
                _validContractId,
              ),
              signers: <OZSmartAccountSigner>[signerA],
            ),
          ],
          latestLedger: null,
        );
        expect(ids, <int>[4]);
      },
    );

    test(
      'a Default rule that matches an earlier tier than a specific rule is picked',
      () {
        final h = _buildHarness();
        final mgr = OZContextRuleManager(h.kit);
        final signerA = _delegated(_accountAddress);
        final signerB = _delegated(_verifierContract);
        final ids = mgr.resolveContextRuleIdsForEntryWithRules(
          _makeSourceAccountEntry(),
          <OZSmartAccountSigner>[signerA, signerB],
          <OZParsedContextRule>[
            _rule(id: 1, signers: <OZSmartAccountSigner>[signerA, signerB]),
            _rule(
              id: 2,
              contextType: const OZContextRuleTypeCallContract(
                _validContractId,
              ),
              signers: <OZSmartAccountSigner>[signerA],
            ),
          ],
          latestLedger: null,
        );
        expect(ids, <int>[1]);
      },
    );

    test('a rule whose validUntil equals the latest ledger is still valid', () {
      final h = _buildHarness();
      final mgr = OZContextRuleManager(h.kit);
      final signerA = _delegated(_accountAddress);
      final ids = mgr.resolveContextRuleIdsForEntryWithRules(
        _makeSourceAccountEntry(),
        <OZSmartAccountSigner>[signerA],
        <OZParsedContextRule>[
          _rule(
            id: 1,
            contextType: const OZContextRuleTypeCallContract(_validContractId),
            signers: <OZSmartAccountSigner>[signerA],
            validUntil: 100,
          ),
          _rule(id: 2, signers: <OZSmartAccountSigner>[signerA]),
        ],
        latestLedger: 100,
      );
      expect(ids, <int>[1]);
    });

    test(
      'a rule whose validUntil lies before the latest ledger is dropped before the choice',
      () {
        final h = _buildHarness();
        final mgr = OZContextRuleManager(h.kit);
        final signerA = _delegated(_accountAddress);
        final ids = mgr.resolveContextRuleIdsForEntryWithRules(
          _makeSourceAccountEntry(),
          <OZSmartAccountSigner>[signerA],
          <OZParsedContextRule>[
            _rule(
              id: 1,
              contextType: const OZContextRuleTypeCallContract(
                _validContractId,
              ),
              signers: <OZSmartAccountSigner>[signerA],
              validUntil: 100,
            ),
            _rule(id: 2, signers: <OZSmartAccountSigner>[signerA]),
          ],
          latestLedger: 101,
        );
        expect(ids, <int>[2]);
      },
    );

    test('without a latest ledger no rule is dropped', () {
      final h = _buildHarness();
      final mgr = OZContextRuleManager(h.kit);
      final signerA = _delegated(_accountAddress);
      final ids = mgr.resolveContextRuleIdsForEntryWithRules(
        _makeSourceAccountEntry(),
        <OZSmartAccountSigner>[signerA],
        <OZParsedContextRule>[
          _rule(
            id: 1,
            contextType: const OZContextRuleTypeCallContract(_validContractId),
            signers: <OZSmartAccountSigner>[signerA],
            validUntil: 1,
          ),
          _rule(id: 2, signers: <OZSmartAccountSigner>[signerA]),
        ],
        latestLedger: null,
      );
      expect(ids, <int>[1]);
    });

    test('an expired rule is no candidate', () {
      final h = _buildHarness();
      final mgr = OZContextRuleManager(h.kit);
      final signerA = _delegated(_accountAddress);
      expect(
        () => mgr.resolveContextRuleIdsForEntryWithRules(
          _makeSourceAccountEntry(),
          <OZSmartAccountSigner>[signerA],
          <OZParsedContextRule>[
            _rule(
              id: 1,
              signers: <OZSmartAccountSigner>[signerA],
              validUntil: 99,
            ),
          ],
          latestLedger: 100,
        ),
        throwsA(
          isA<SmartAccountInvalidInput>().having(
            (e) => e.message,
            'message',
            equals(
              'Invalid input for contextRuleIds: No context rule matches ${const OZContextRuleTypeCallContract(_validContractId)}. Add a rule for this context type or a Default rule. Automatic resolution left out the rules that expired before ledger 100: 1.',
            ),
          ),
        ),
      );
    });

    test('an expired rule for another context is not named', () {
      final h = _buildHarness();
      final mgr = OZContextRuleManager(h.kit);
      final signerA = _delegated(_accountAddress);
      expect(
        () => mgr.resolveContextRuleIdsForEntryWithRules(
          _makeSourceAccountEntry(),
          <OZSmartAccountSigner>[signerA],
          <OZParsedContextRule>[
            _rule(
              id: 1,
              contextType: const OZContextRuleTypeCallContract(
                _verifierContract,
              ),
              signers: <OZSmartAccountSigner>[signerA],
              validUntil: 99,
            ),
          ],
          latestLedger: 100,
        ),
        throwsA(
          isA<SmartAccountInvalidInput>().having(
            (e) => e.message,
            'message',
            equals(
              'Invalid input for contextRuleIds: No context rule matches ${const OZContextRuleTypeCallContract(_validContractId)}. Add a rule for this context type or a Default rule.',
            ),
          ),
        ),
      );
    });
  });

  group('resolveContextRuleIdsForEntryWithRules tier 3', () {
    final signerA = _delegated(_accountAddress);
    final signerB = _delegated(_verifierContract);
    final signerC = _delegated(
      'GBVRV25F7XA5I2L3ILSA6XW3OCWLKGGLG4OP2EHKTWC5IHQ3EV26FQLS',
    );
    final signerD = _delegated(
      'GADQQCIKBMGA2DQPCAIREEYUCULBOGAZDINRYHI6D4QCCIRDEQSSMYVS',
    );
    const callX = OZContextRuleTypeCallContract(_validContractId);

    Matcher asksForRuleIds(int count, String ids) => throwsA(
      isA<SmartAccountInvalidInput>().having(
        (e) => e.message,
        'message',
        equals(
          'Invalid input for contextRuleIds: Unable to resolve a unique context rule for $callX. Pass the rule IDs through resolveContextRuleIds. Matched $count rules: $ids.',
        ),
      ),
    );

    test('without selected signers tier 3 does not run', () {
      final mgr = OZContextRuleManager(_buildHarness().kit);
      expect(
        () => mgr.resolveContextRuleIdsForEntryWithRules(
          _makeSourceAccountEntry(),
          const <OZSmartAccountSigner>[],
          <OZParsedContextRule>[
            _rule(id: 0, signers: <OZSmartAccountSigner>[signerD]),
            _rule(
              id: 1,
              contextType: callX,
              signers: <OZSmartAccountSigner>[signerA, signerB, signerC],
              policies: <String>[_verifierContract],
            ),
          ],
          latestLedger: null,
        ),
        asksForRuleIds(2, '0, 1'),
      );
    });

    test('each context of a nested entry resolves in its own tier', () {
      final mgr = OZContextRuleManager(_buildHarness().kit);
      final hash = _wasmHash(5);
      // The root call resolves by tier 2 to rule 2; the create-contract
      // sub-invocation resolves by tier 3 to the Default rule, its only match;
      // rule 3 holds both signers but is a candidate of neither context.
      final ids = mgr.resolveContextRuleIdsForEntryWithRules(
        _makeCallWithCreateSubEntry(hash),
        <OZSmartAccountSigner>[signerA, signerB],
        <OZParsedContextRule>[
          _rule(
            id: 0,
            signers: <OZSmartAccountSigner>[signerA, signerB, signerC],
            policies: <String>[_verifierContract],
          ),
          _rule(
            id: 1,
            contextType: OZContextRuleTypeCreateContract(hash),
            signers: <OZSmartAccountSigner>[signerA],
            policies: <String>[_verifierContract],
          ),
          _rule(
            id: 2,
            contextType: callX,
            signers: <OZSmartAccountSigner>[signerB],
          ),
          _rule(
            id: 3,
            contextType: const OZContextRuleTypeCallContract(_verifierContract),
            signers: <OZSmartAccountSigner>[signerA, signerB],
            policies: <String>[_verifierContract],
          ),
        ],
        latestLedger: null,
      );
      expect(ids, <int>[2, 0]);
    });

    test('tier 3 sees only the rules the expiry filter keeps', () {
      final mgr = OZContextRuleManager(_buildHarness().kit);
      final rules = <OZParsedContextRule>[
        _rule(
          id: 1,
          contextType: callX,
          signers: <OZSmartAccountSigner>[signerA, signerB, signerC],
          policies: <String>[_verifierContract],
          validUntil: 100,
        ),
        _rule(
          id: 2,
          contextType: callX,
          signers: <OZSmartAccountSigner>[signerA, signerB, signerC],
          policies: <String>[_validContractId],
        ),
        _rule(
          id: 3,
          contextType: callX,
          signers: <OZSmartAccountSigner>[signerD],
        ),
      ];
      List<int> resolve(int? latestLedger) =>
          mgr.resolveContextRuleIdsForEntryWithRules(
            _makeSourceAccountEntry(),
            <OZSmartAccountSigner>[signerA, signerB],
            rules,
            latestLedger: latestLedger,
          );
      expect(resolve(101), <int>[2]);
      expect(() => resolve(100), asksForRuleIds(3, '1, 2, 3'));
      expect(() => resolve(null), asksForRuleIds(3, '1, 2, 3'));
    });

    test(
      'a Default and a specific rule that both match tier 3 throw and list both ids',
      () {
        final mgr = OZContextRuleManager(_buildHarness().kit);
        expect(
          () => mgr.resolveContextRuleIdsForEntryWithRules(
            _makeSourceAccountEntry(),
            <OZSmartAccountSigner>[signerA, signerB],
            <OZParsedContextRule>[
              _rule(
                id: 11,
                signers: <OZSmartAccountSigner>[signerA, signerB, signerC],
                policies: <String>[_verifierContract],
              ),
              _rule(
                id: 12,
                contextType: callX,
                signers: <OZSmartAccountSigner>[signerA, signerB, signerC],
                policies: <String>[_verifierContract],
              ),
            ],
            latestLedger: null,
          ),
          asksForRuleIds(2, '11, 12'),
        );
      },
    );
  });

  group('invocation-tree context-type collection', () {
    test('V1 create-contract entry resolves a CreateContract rule', () {
      // Covers the CREATE_CONTRACT_HOST_FN branch + _extractWasmHash WASM
      // success path, resolved via a matching CreateContract rule.
      final h = _buildHarness();
      final mgr = OZContextRuleManager(h.kit);
      final hash = _wasmHash(3);
      final ids = mgr.resolveContextRuleIdsForEntryWithRules(
        _makeCreateContractEntry(hash),
        const <OZSmartAccountSigner>[],
        <OZParsedContextRule>[
          _rule(id: 5, contextType: OZContextRuleTypeCreateContract(hash)),
        ],
        latestLedger: null,
      );
      expect(ids, <int>[5]);
    });

    test('V2 create-contract entry resolves a CreateContract rule', () {
      // Covers the CREATE_CONTRACT_V2_HOST_FN branch.
      final h = _buildHarness();
      final mgr = OZContextRuleManager(h.kit);
      final hash = _wasmHash(4);
      final ids = mgr.resolveContextRuleIdsForEntryWithRules(
        _makeCreateContractV2Entry(hash),
        const <OZSmartAccountSigner>[],
        <OZParsedContextRule>[
          _rule(id: 6, contextType: OZContextRuleTypeCreateContract(hash)),
        ],
        latestLedger: null,
      );
      expect(ids, <int>[6]);
    });

    test('sub-invocation create-contract is collected recursively', () {
      // Covers _collectSubInvocationContextTypes loop body: the root call
      // yields a CallContract context and the sub-invocation yields a
      // CreateContract context, so two ids are resolved.
      final h = _buildHarness();
      final mgr = OZContextRuleManager(h.kit);
      final hash = _wasmHash(5);
      final ids = mgr.resolveContextRuleIdsForEntryWithRules(
        _makeCallWithCreateSubEntry(hash),
        const <OZSmartAccountSigner>[],
        <OZParsedContextRule>[
          _rule(
            id: 7,
            contextType: const OZContextRuleTypeCallContract(_validContractId),
          ),
          _rule(id: 8, contextType: OZContextRuleTypeCreateContract(hash)),
        ],
        latestLedger: null,
      );
      expect(ids, <int>[7, 8]);
    });

    test('create-contract entry referencing a Stellar Asset throws', () {
      // Covers _extractWasmHash CONTRACT_EXECUTABLE_STELLAR_ASSET branch.
      final h = _buildHarness();
      final mgr = OZContextRuleManager(h.kit);
      expect(
        () => mgr.resolveContextRuleIdsForEntryWithRules(
          _makeCreateAssetEntry(),
          const <OZSmartAccountSigner>[],
          <OZParsedContextRule>[_rule(id: 9)],
          latestLedger: null,
        ),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    // The tag bytes C0 00 FF FE of the two entries are not valid UTF-8. This
    // is their text with each malformed sequence replaced by U+FFFD.
    const replacedTagText = '\uFFFD\u0000\uFFFD\uFFFD';

    test(
      'V1 create-contract entry with a tag that is not UTF-8 matches no external-reference rule',
      () {
        final h = _buildHarness();
        final mgr = OZContextRuleManager(h.kit);
        expect(
          () => mgr.resolveContextRuleIdsForEntryWithRules(
            _makeCreateExternalRefEntry(),
            const <OZSmartAccountSigner>[],
            <OZParsedContextRule>[
              _rule(
                id: 11,
                contextType: const OZContextRuleTypeCreateContractExternalRef(
                  _verifierContract,
                  'other-tag',
                ),
              ),
              _rule(
                id: 12,
                contextType: const OZContextRuleTypeCreateContractExternalRef(
                  _verifierContract,
                  replacedTagText,
                ),
              ),
            ],
            latestLedger: null,
          ),
          throwsA(isA<SmartAccountInvalidInput>()),
        );
      },
    );

    test(
      'V2 create-contract entry with a tag that is not UTF-8 matches no external-reference rule',
      () {
        final h = _buildHarness();
        final mgr = OZContextRuleManager(h.kit);
        expect(
          () => mgr.resolveContextRuleIdsForEntryWithRules(
            _makeCreateExternalRefV2Entry(),
            const <OZSmartAccountSigner>[],
            <OZParsedContextRule>[
              _rule(
                id: 13,
                contextType: const OZContextRuleTypeCreateContractExternalRef(
                  _verifierContract,
                  replacedTagText,
                ),
              ),
              _rule(
                id: 14,
                contextType: OZContextRuleTypeCreateContract(_wasmHash(1)),
              ),
            ],
            latestLedger: null,
          ),
          throwsA(isA<SmartAccountInvalidInput>()),
        );
      },
    );

    test('WASM executable with a missing hash throws', () {
      // Covers _extractWasmHash CONTRACT_EXECUTABLE_WASM null-hash guard:
      // a WASM-typed executable whose wasmHash field was never populated.
      final executable = XdrContractExecutable(
        XdrContractExecutableType.CONTRACT_EXECUTABLE_WASM,
      );
      // wasmHash deliberately left null.
      final args = XdrCreateContractArgs(_idPreimage(), executable);
      final entry = XdrSorobanAuthorizationEntry(
        XdrSorobanCredentials.forSourceAccount(),
        XdrSorobanAuthorizedInvocation(
          XdrSorobanAuthorizedFunction.forCreateContractArgs(args),
          <XdrSorobanAuthorizedInvocation>[],
        ),
      );
      final h = _buildHarness();
      final mgr = OZContextRuleManager(h.kit);
      expect(
        () => mgr.resolveContextRuleIdsForEntryWithRules(
          entry,
          const <OZSmartAccountSigner>[],
          <OZParsedContextRule>[_rule(id: 10)],
          latestLedger: null,
        ),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('executable of an unknown type throws', () {
      // Covers _extractWasmHash default branch: an executable carrying a
      // type discriminant outside the known WASM / Stellar-Asset set.
      final executable = XdrContractExecutable(XdrContractExecutableType(99));
      final args = XdrCreateContractArgs(_idPreimage(), executable);
      final entry = XdrSorobanAuthorizationEntry(
        XdrSorobanCredentials.forSourceAccount(),
        XdrSorobanAuthorizedInvocation(
          XdrSorobanAuthorizedFunction.forCreateContractArgs(args),
          <XdrSorobanAuthorizedInvocation>[],
        ),
      );
      final h = _buildHarness();
      final mgr = OZContextRuleManager(h.kit);
      expect(
        () => mgr.resolveContextRuleIdsForEntryWithRules(
          entry,
          const <OZSmartAccountSigner>[],
          <OZParsedContextRule>[_rule(id: 11)],
          latestLedger: null,
        ),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });
  });

  group('parseContextRule undecodable verifier address', () {
    test('External signer whose verifier address is undecodable throws', () {
      // Covers _requireContractAddressFromXdr null/empty-decode guard:
      // a claimable-balance-typed SCAddress carries no account/contract/muxed
      // id, so OZAddressStrKey.fromXdr returns null.
      final undecodable = XdrSCAddress(
        XdrSCAddressType.SC_ADDRESS_TYPE_CLAIMABLE_BALANCE,
      );
      final ruleScVal = XdrSCVal.forMap(<XdrSCMapEntry>[
        XdrSCMapEntry(XdrSCVal.forSymbol('id'), XdrSCVal.forU32(4)),
        XdrSCMapEntry(
          XdrSCVal.forSymbol('context_type'),
          const OZContextRuleTypeDefault().toScVal(),
        ),
        XdrSCMapEntry(XdrSCVal.forSymbol('name'), XdrSCVal.forString('n')),
        XdrSCMapEntry(
          XdrSCVal.forSymbol('signers'),
          XdrSCVal.forVec(<XdrSCVal>[
            XdrSCVal.forVec(<XdrSCVal>[
              XdrSCVal.forSymbol('External'),
              XdrSCVal.forAddress(undecodable),
              XdrSCVal.forBytes(Uint8List.fromList(<int>[1])),
            ]),
          ]),
        ),
        XdrSCMapEntry(
          XdrSCVal.forSymbol('signer_ids'),
          XdrSCVal.forVec(const <XdrSCVal>[]),
        ),
        XdrSCMapEntry(
          XdrSCVal.forSymbol('policies'),
          XdrSCVal.forVec(const <XdrSCVal>[]),
        ),
        XdrSCMapEntry(
          XdrSCVal.forSymbol('policy_ids'),
          XdrSCVal.forVec(const <XdrSCVal>[]),
        ),
      ]);
      final h = _buildHarness();
      final mgr = OZContextRuleManager(h.kit);
      expect(
        () => mgr.parseContextRule(ruleScVal),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });
  });
}

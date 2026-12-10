// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pointycastle/export.dart' as pc;
import 'package:stellar_flutter_sdk/src/smartaccount/oz/oz_internal_pipeline_interfaces.dart';
import 'package:stellar_flutter_sdk/src/smartaccount/oz/oz_submission_routing.dart';
import 'package:stellar_flutter_sdk/src/smartaccount/oz/oz_validation.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import 'mock_oz_multi_signer_manager.dart';
import 'mock_oz_transaction_operations.dart';
import 'oz_pipeline_fixtures.dart';

const String _validContractId =
    'CAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAD2KM';
const String _verifierContract =
    'CDLZFC3SYJYDZT7K67VZ75HPJVIEUVNIXF47ZG2FB2RMQQVU2HHGCYSC';
const String _accountAddressA =
    'GAAZI4TCR3TY5OJHCTJC2A4QSY6CJWJH5IAJTGKIN2ER7LBNVKOCCWN7';
const String _accountAddressB =
    'GBVRV25F7XA5I2L3ILSA6XW3OCWLKGGLG4OP2EHKTWC5IHQ3EV26FQLS';
const String _accountAddressC =
    'GDUKMGUGDZQK6YHYA5Z6AY2G4XDSZPSZ3SW5UN3ARVMO6QSRDWP5YLEX';
const String _credentialIdB64 = 'aGVsbG8tc21hcnQtYWNjb3VudA';

/// Builds a connected kit with the supplied [contextRuleManager] and a
/// mock transaction-operations layer. Returns the harness so tests can
/// inspect captured submissions.
({FakePipelineKit kit, MockOZTransactionOperations txOps}) _buildHarness({
  OZContextRuleManagerInterface? contextRuleManager,
}) {
  final kit = FakePipelineKit(contextRuleManager: contextRuleManager);
  final txOps = MockOZTransactionOperations(kit);
  kit.setTransactionOperations(txOps);
  kit.setConnected(
    credentialId: _credentialIdB64,
    contractId: _validContractId,
  );
  return (kit: kit, txOps: txOps);
}

/// Stub context-rule manager that returns a pre-baked [OZParsedContextRule]
/// for any rule id, so `removeSignerBySigner` can resolve a value to an
/// id without going on-chain.
class _ScriptedRuleManager implements OZContextRuleManagerInterface {
  _ScriptedRuleManager(this._rule);

  final OZParsedContextRule _rule;

  @override
  Future<List<OZParsedContextRule>> listContextRules() async =>
      <OZParsedContextRule>[_rule];

  @override
  Future<List<int>> resolveContextRuleIdsForEntry(
    XdrSorobanAuthorizationEntry entry,
    List<OZSmartAccountSigner> signers,
    List<OZParsedContextRule> contextRules, {
    int? latestLedger,
  }) async => <int>[_rule.id];

  @override
  Future<List<XdrSCVal>> getAllContextRules({int? maxScanId}) async =>
      <XdrSCVal>[XdrSCVal.forVoid()];

  @override
  Future<int> getContextRulesCount() async => 1;

  @override
  Future<XdrSCVal> getContextRule(int id) async => XdrSCVal.forVoid();

  @override
  OZParsedContextRule parseContextRule(XdrSCVal scVal) => _rule;
}

/// A wallet whose birth signer is connected with this device's approval
/// unless [noRecord], a signer manager on it, scripted rule reads and
/// submissions, and the passkey [addedId] that tests add or confirm.
class _PasskeyHarness {
  _PasskeyHarness({
    OZStoredCredential? connectedRecord,
    bool noRecord = false,
  }) {
    final ruleKit = FakePipelineKit()
      ..setConnected(
        credentialId: wallet.credentialIdB64,
        contractId: wallet.contractId,
      );
    final ruleOps = MockOZTransactionOperations(ruleKit)
      ..simulateAndExtractResultOverride = _readRule;
    ruleKit.setTransactionOperations(ruleOps);
    kit = FakePipelineKit(
      sorobanServer: rpc,
      deployer: wallet.deployer,
      credentialManager: credentials,
      contextRuleManager: OZContextRuleManager(ruleKit),
    );
    kit.replaceConfig(kit.config.copyWith(webauthnProvider: webauthn));
    txOps = MockOZTransactionOperations(kit);
    kit.setTransactionOperations(txOps);
    kit.setConnected(
      credentialId: wallet.credentialIdB64,
      contractId: wallet.contractId,
    );
    if (!noRecord) {
      credentials.inject(connectedRecord ?? wallet.approvedRecord());
    }
  }

  /// The wallet of every harness: tests build records for it before the
  /// harness exists.
  static final ConnectableWallet fixedWallet = ConnectableWallet(
    deployer: KeyPair.fromSecretSeedList(
      Uint8List.fromList(List.filled(32, 7)),
    ),
  );
  static final Uint8List addedId = Uint8List.fromList(
    utf8.encode('added-passkey'),
  );

  /// The key of the passkey [addedId], another point than the birth
  /// signer's key.
  static final Uint8List addedKey = Uint8List.fromList(
    (pc.ECCurve_secp256r1().G * BigInt.two)!.getEncoded(false),
  );
  static final String addedIdB64 = base64Url
      .encode(addedId)
      .replaceAll('=', '');

  /// The rule the tests add the passkey to.
  static const int ruleId = 1;

  ConnectableWallet get wallet => fixedWallet;

  final rpc = MockSorobanServer();
  final webauthn = RecordingWebAuthnProvider();
  final credentials = StubCredentialManager();
  late final FakePipelineKit kit;
  late final MockOZTransactionOperations txOps;

  /// The rules `get_context_rule` answers by ID; another ID answers #3000.
  final Map<int, XdrSCVal> rules = {
    0: contextRuleScVal(
      signers: webAuthnSignersScVal(
        fixedWallet.publicKey,
        fixedWallet.credentialId,
      ).vec!,
    ),
    ruleId: contextRuleScVal(id: ruleId, signers: const []),
  };

  /// The rule count `get_context_rules_count` answers; the number of
  /// [rules] unless set.
  int? ruleCount;

  /// The error every `get_context_rule` read fails with, when set.
  String? ruleReadFailure;

  /// Every rule read, in order: `'count'` or the rule ID.
  final List<Object> ruleReads = [];

  OZExternalSigner get addedSigner => OZExternalSigner(
    fakeKitVerifier,
    Uint8List.fromList([...addedKey, ...addedId]),
  );

  OZStoredCredential? get added => credentials.peek(addedIdB64);

  /// The addition marker of the passkey [addedId].
  OZStoredCredential marker() => OZStoredCredential(
    credentialId: addedIdB64,
    publicKey: addedKey,
    contractId: wallet.contractId,
    contextRuleId: ruleId,
    birthWasmHash: fakeKitWasmHash,
    createdAt: added?.createdAt,
  );

  XdrSCVal ruleWith({
    required int id,
    required List<OZExternalSigner> signers,
    int? validUntil,
  }) => contextRuleScVal(
    id: id,
    signers: [for (final signer in signers) signer.toScVal()],
    validUntil: validUntil,
  );

  XdrSCVal _readRule(XdrHostFunction hostFunction) {
    final call = hostFunction.invokeContract!;
    if (call.functionName == 'get_context_rules_count') {
      ruleReads.add('count');
      return XdrSCVal.forU32(ruleCount ?? rules.length);
    }
    final id = call.args.single.u32!.uint32;
    ruleReads.add(id);
    final rule = rules[id];
    if (ruleReadFailure != null || rule == null) {
      throw SmartAccountTransactionException.simulationFailedFor(
        'Simulation error',
        simulationFailing(
          ruleReadFailure ?? 'HostError: Error(Contract, #3000)',
        ),
      );
    }
    return rule;
  }

  /// Queues the registration of the passkey [addedId] with [publicKey].
  void register({Uint8List? publicKey}) => webauthn.registerResponses.add(
    WebAuthnRegistrationResult(
      credentialId: addedId,
      publicKey: publicKey ?? addedKey,
      attestationObject: Uint8List(0),
    ),
  );

  /// Queues an assertion of the passkey [addedId].
  void queueAssertion() => webauthn.authenticateResponses.add(
    WebAuthnAuthenticationResult(
      credentialId: addedId,
      authenticatorData: Uint8List(37),
      clientDataJSON: Uint8List.fromList(utf8.encode('{}')),
      signature: Uint8List.fromList([0x30, 6, 2, 1, 1, 2, 1, 1]),
    ),
  );

  /// Queues the rule read after an addition, finding the added passkey.
  void queueAddedRule() => rpc.simulateResponses.add(
    simulationReturning(ruleWith(id: ruleId, signers: [addedSigner])),
  );

  /// Makes the submission report [outcome] and answer with [success].
  void report(OZSubmissionOutcome outcome, {required bool success}) {
    txOps.onSubmit = (invocation) async => invocation.onOutcome!(outcome);
    txOps.submitDefault = OZTransactionResult(success: success);
  }

  /// The outcome of an applied addition.
  OZSubmissionKnown known({required bool successful}) => OZSubmissionKnown(
    'dd' * 32,
    GetTransactionResponse(<String, dynamic>{})
      ..status = successful
          ? GetTransactionResponse.STATUS_SUCCESS
          : GetTransactionResponse.STATUS_FAILED,
  );

  Future<OZAddPasskeySignerResult> add({int contextRuleId = ruleId}) =>
      OZSignerManager(
        kit,
      ).addNewPasskeySigner(contextRuleId: contextRuleId, userName: 'user');

  Future<OZStoredCredential> confirm({
    String? credentialId,
    int? contextRuleId,
  }) => OZSignerManager(kit).confirmPasskeySigner(
    credentialId: credentialId ?? addedIdB64,
    contextRuleId: contextRuleId,
  );
}

void main() {
  // =======================================================================
  // `removeSignerBySigner` round-trip
  // =======================================================================

  group('removeSignerBySigner', () {
    test(
      'removeSigner_bySignerValue_resolvesToCorrectIdViaListContextRules',
      () async {
        // Given a context rule with three signers and known signerIds,
        // verify that removing by signer value resolves to the correct
        // numeric id and produces an identical XdrHostFunction to the
        // ID-based removeSigner overload for the same target.
        final signerA = OZDelegatedSigner(_accountAddressA);
        final signerB = OZDelegatedSigner(_accountAddressB);
        final signerC = OZDelegatedSigner(_accountAddressC);

        final rule = OZParsedContextRule(
          id: 0,
          contextType: const OZContextRuleTypeDefault(),
          name: 'rule',
          signers: <OZSmartAccountSigner>[signerA, signerB, signerC],
          signerIds: const <int>[10, 20, 30],
          policies: const <String>[],
          policyIds: const <int>[],
        );

        final h = _buildHarness(contextRuleManager: _ScriptedRuleManager(rule));
        final mgr = OZSignerManager(h.kit);

        // Resolve signerB to its id via removeSignerBySigner.
        await mgr.removeSignerBySigner(contextRuleId: 0, signer: signerB);

        // For comparison, call the ID-based overload directly.
        await mgr.removeSigner(contextRuleId: 0, signerId: 20);

        expect(h.txOps.submitCalls.length, 2);
        expect(h.txOps.submitCalls[0].mutationIntent, OZMutationIntent.admin);
        expect(h.txOps.submitCalls[1].mutationIntent, OZMutationIntent.admin);
        final first = h.txOps.submitCalls[0].hostFunction.invokeContract!;
        final second = h.txOps.submitCalls[1].hostFunction.invokeContract!;

        // Same function name, same arg shape (U32, U32), same values.
        expect(first.functionName, second.functionName);
        expect(first.functionName, 'remove_signer');
        expect(first.args.length, 2);
        expect(first.args[0].u32?.uint32, second.args[0].u32?.uint32);
        expect(first.args[1].u32?.uint32, second.args[1].u32?.uint32);
        expect(first.args[1].u32?.uint32, 20);
      },
    );

    test(
      'removeSigner_bySignerValue_signerNotInRule_throwsValidation',
      () async {
        final ruleSigner = OZDelegatedSigner(_accountAddressA);
        final missingSigner = OZDelegatedSigner(_accountAddressB);

        final rule = OZParsedContextRule(
          id: 0,
          contextType: const OZContextRuleTypeDefault(),
          name: 'rule',
          signers: <OZSmartAccountSigner>[ruleSigner],
          signerIds: const <int>[10],
          policies: const <String>[],
          policyIds: const <int>[],
        );

        final h = _buildHarness(contextRuleManager: _ScriptedRuleManager(rule));
        final mgr = OZSignerManager(h.kit);

        await expectLater(
          () =>
              mgr.removeSignerBySigner(contextRuleId: 0, signer: missingSigner),
          throwsA(isA<SmartAccountInvalidInput>()),
        );

        // No submission should have happened.
        expect(h.txOps.submitCalls, isEmpty);
      },
    );
  });

  // =======================================================================
  // Additional signer-manager CRUD coverage worth shipping
  // =======================================================================

  group('OZSignerManager CRUD shape', () {
    test(
      'addPasskey rejects a public key whose first byte is not 0x04',
      () async {
        final h = _buildHarness();
        final mgr = OZSignerManager(h.kit);
        final pk = Uint8List(65);
        pk[0] = 0x05;
        await expectLater(
          () => mgr.addPasskey(
            contextRuleId: 0,
            publicKey: pk,
            credentialId: Uint8List.fromList(<int>[1, 2, 3]),
          ),
          throwsA(isA<SmartAccountInvalidInput>()),
        );
      },
    );

    test('addPasskey rejects an empty credential id', () async {
      final h = _buildHarness();
      final mgr = OZSignerManager(h.kit);
      final pk = Uint8List(65);
      pk[0] = 0x04;
      await expectLater(
        () => mgr.addPasskey(
          contextRuleId: 0,
          publicKey: pk,
          credentialId: Uint8List(0),
        ),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test(
      'addEd25519 rejects a verifier address that is not a C-address',
      () async {
        final h = _buildHarness();
        final mgr = OZSignerManager(h.kit);
        await expectLater(
          () => mgr.addEd25519(
            contextRuleId: 0,
            verifierAddress: _accountAddressA,
            publicKey: Uint8List(32),
          ),
          throwsA(isA<SmartAccountInvalidAddress>()),
        );
      },
    );

    test(
      'addDelegated emits add_signer with the correct address payload',
      () async {
        final h = _buildHarness();
        final mgr = OZSignerManager(h.kit);
        await mgr.addDelegated(contextRuleId: 0, address: _accountAddressA);
        expect(
          h.txOps.submitCalls.single.mutationIntent,
          OZMutationIntent.admin,
        );
        final args =
            h.txOps.submitCalls.single.hostFunction.invokeContract!.args;
        expect(args[1].vec![0].sym, 'Delegated');
        expect(args[1].vec![1].discriminant, XdrSCValType.SCV_ADDRESS);
      },
    );

    test(
      'addEd25519 emits add_signer with External + 32-byte keyData',
      () async {
        final h = _buildHarness();
        final mgr = OZSignerManager(h.kit);
        await mgr.addEd25519(
          contextRuleId: 0,
          verifierAddress: _verifierContract,
          publicKey: Uint8List(32),
        );
        expect(
          h.txOps.submitCalls.single.mutationIntent,
          OZMutationIntent.admin,
        );
        final args =
            h.txOps.submitCalls.single.hostFunction.invokeContract!.args;
        expect(args[1].vec![0].sym, 'External');
        expect(args[1].vec![2].discriminant, XdrSCValType.SCV_BYTES);
        expect(args[1].vec![2].bytes!.sCBytes.length, 32);
      },
    );

    test(
      'addPasskey emits add_signer with External + 65+credentialId.length keyData',
      () async {
        final h = _buildHarness();
        final mgr = OZSignerManager(h.kit);
        final pk = Uint8List(65);
        pk[0] = 0x04;
        final credentialId = Uint8List.fromList(<int>[1, 2, 3, 4, 5]);
        await mgr.addPasskey(
          contextRuleId: 0,
          publicKey: pk,
          credentialId: credentialId,
        );
        expect(
          h.txOps.submitCalls.single.mutationIntent,
          OZMutationIntent.admin,
        );
        final args =
            h.txOps.submitCalls.single.hostFunction.invokeContract!.args;
        expect(args[1].vec![0].sym, 'External');
        // keyData is publicKey || credentialId.
        expect(args[1].vec![2].bytes!.sCBytes.length, 65 + 5);
      },
    );

    test(
      'removeSigner ID-overload arg order is (contextRuleId, signerId)',
      () async {
        final h = _buildHarness();
        final mgr = OZSignerManager(h.kit);
        await mgr.removeSigner(contextRuleId: 9, signerId: 13);
        expect(
          h.txOps.submitCalls.single.mutationIntent,
          OZMutationIntent.admin,
        );
        final args =
            h.txOps.submitCalls.single.hostFunction.invokeContract!.args;
        expect(args.length, 2);
        expect(args[0].u32?.uint32, 9);
        expect(args[1].u32?.uint32, 13);
      },
    );

    test(
      'every submitting method hands resolveContextRuleIds to submit',
      () async {
        final signer = OZDelegatedSigner(_accountAddressA);
        final rule = OZParsedContextRule(
          id: 0,
          contextType: const OZContextRuleTypeDefault(),
          name: 'rule',
          signers: <OZSmartAccountSigner>[signer],
          signerIds: const <int>[7],
          policies: const <String>[_verifierContract],
          policyIds: const <int>[9],
        );
        Future<List<int>> callback(
          XdrSorobanAuthorizationEntry entry,
          int index,
        ) async => <int>[42];
        final publicKey = Uint8List(65)..[0] = 0x04;

        final cases = <String, Future<void> Function(FakePipelineKit kit)>{
          'addPasskey': (kit) => OZSignerManager(kit).addPasskey(
            contextRuleId: 0,
            publicKey: publicKey,
            credentialId: Uint8List(16),
            resolveContextRuleIds: callback,
          ),
          'addDelegated': (kit) => OZSignerManager(kit).addDelegated(
            contextRuleId: 0,
            address: _accountAddressA,
            resolveContextRuleIds: callback,
          ),
          'addEd25519': (kit) => OZSignerManager(kit).addEd25519(
            contextRuleId: 0,
            verifierAddress: _verifierContract,
            publicKey: Uint8List(32)..fillRange(0, 32, 1),
            resolveContextRuleIds: callback,
          ),
          'removeSigner': (kit) => OZSignerManager(kit).removeSigner(
            contextRuleId: 0,
            signerId: 1,
            resolveContextRuleIds: callback,
          ),
          'removeSignerBySigner': (kit) =>
              OZSignerManager(kit).removeSignerBySigner(
                contextRuleId: 0,
                signer: signer,
                resolveContextRuleIds: callback,
              ),
          'addSimpleThreshold': (kit) =>
              OZPolicyManager(kit).addSimpleThreshold(
                contextRuleId: 0,
                policyAddress: _verifierContract,
                threshold: 1,
                resolveContextRuleIds: callback,
              ),
          'addWeightedThreshold': (kit) =>
              OZPolicyManager(kit).addWeightedThreshold(
                contextRuleId: 0,
                policyAddress: _verifierContract,
                signerWeights: <OZSmartAccountSigner, int>{signer: 1},
                threshold: 1,
                resolveContextRuleIds: callback,
              ),
          'addSpendingLimit': (kit) => OZPolicyManager(kit).addSpendingLimit(
            contextRuleId: 0,
            policyAddress: _verifierContract,
            spendingLimit: '10',
            periodLedgers: 100,
            resolveContextRuleIds: callback,
          ),
          'removePolicy': (kit) => OZPolicyManager(kit).removePolicy(
            contextRuleId: 0,
            policyId: 1,
            resolveContextRuleIds: callback,
          ),
          'removePolicyByAddress': (kit) =>
              OZPolicyManager(kit).removePolicyByAddress(
                contextRuleId: 0,
                policyAddress: _verifierContract,
                resolveContextRuleIds: callback,
              ),
          'addPolicy': (kit) => OZPolicyManager(kit).addPolicy(
            contextRuleId: 0,
            policyAddress: _verifierContract,
            installParams: OZRawPolicyParams(XdrSCVal.forVoid()),
            resolveContextRuleIds: callback,
          ),
          'addContextRule': (kit) => OZContextRuleManager(kit).addContextRule(
            contextType: const OZContextRuleTypeDefault(),
            name: 'rule',
            signers: <OZSmartAccountSigner>[signer],
            resolveContextRuleIds: callback,
          ),
          'updateName': (kit) => OZContextRuleManager(
            kit,
          ).updateName(id: 1, name: 'rule', resolveContextRuleIds: callback),
          'updateValidUntil': (kit) =>
              OZContextRuleManager(kit).updateValidUntil(
                id: 1,
                validUntil: 2000,
                resolveContextRuleIds: callback,
              ),
          'removeContextRule': (kit) => OZContextRuleManager(
            kit,
          ).removeContextRule(id: 1, resolveContextRuleIds: callback),
        };

        final failures = <String>[];
        for (final row in cases.entries) {
          final h = _buildHarness(
            contextRuleManager: _ScriptedRuleManager(rule),
          );
          try {
            await row.value(h.kit);
          } on Object catch (e) {
            failures.add('${row.key}: $e');
            continue;
          }
          final calls = h.txOps.submitCalls;
          if (calls.length != 1 ||
              !identical(calls.single.resolveContextRuleIds, callback) ||
              calls.single.mutationIntent != OZMutationIntent.admin) {
            failures.add(
              '${row.key}: submit did not receive the callback and admin intent',
            );
          }
        }
        expect(
          failures,
          isEmpty,
          reason: 'Every submitting method must pass the callback on',
        );
      },
    );

    test(
      'addPasskey rejects a public key whose length is not 65 bytes',
      () async {
        final h = _buildHarness();
        final mgr = OZSignerManager(h.kit);
        final shortKey = Uint8List(64);
        shortKey[0] = 0x04;
        await expectLater(
          () => mgr.addPasskey(
            contextRuleId: 0,
            publicKey: shortKey,
            credentialId: Uint8List.fromList(<int>[1]),
          ),
          throwsA(isA<SmartAccountInvalidInput>()),
        );
        // Repeat with 66 bytes — same expectation.
        final longKey = Uint8List(66);
        longKey[0] = 0x04;
        await expectLater(
          () => mgr.addPasskey(
            contextRuleId: 0,
            publicKey: longKey,
            credentialId: Uint8List.fromList(<int>[1]),
          ),
          throwsA(isA<SmartAccountInvalidInput>()),
        );
      },
    );

    test(
      'addEd25519 rejects a public key whose length is not 32 bytes',
      () async {
        final h = _buildHarness();
        final mgr = OZSignerManager(h.kit);
        await expectLater(
          () => mgr.addEd25519(
            contextRuleId: 0,
            verifierAddress: _verifierContract,
            publicKey: Uint8List(31),
          ),
          throwsA(isA<SmartAccountInvalidInput>()),
        );
        await expectLater(
          () => mgr.addEd25519(
            contextRuleId: 0,
            verifierAddress: _verifierContract,
            publicKey: Uint8List(33),
          ),
          throwsA(isA<SmartAccountInvalidInput>()),
        );
      },
    );

    test('addDelegated rejects an obviously invalid address', () async {
      final h = _buildHarness();
      final mgr = OZSignerManager(h.kit);
      await expectLater(
        () => mgr.addDelegated(contextRuleId: 0, address: 'NOTAVALIDADDRESS'),
        throwsA(isA<SmartAccountInvalidAddress>()),
      );
    });
  });

  // When the parsed context rule has a `signerIds` list shorter than its
  // `signers` list, attempting to look up the matching id by signer
  // value must surface as a [SmartAccountInvalidInput] rather than a generic
  // RangeError.

  group('removeSignerBySigner misaligned signerIds', () {
    test('signerIdsShorterThanSigners_throwsValidation', () async {
      final signerA = OZDelegatedSigner(_accountAddressA);
      final signerB = OZDelegatedSigner(_accountAddressB);

      final rule = OZParsedContextRule(
        id: 0,
        contextType: const OZContextRuleTypeDefault(),
        name: 'rule',
        signers: <OZSmartAccountSigner>[signerA, signerB],
        // signerIds contains only one entry, while signers has two —
        // the mapping for `signerB` is missing.
        signerIds: const <int>[10],
        policies: const <String>[],
        policyIds: const <int>[],
      );

      final h = _buildHarness(contextRuleManager: _ScriptedRuleManager(rule));
      final mgr = OZSignerManager(h.kit);

      await expectLater(
        () => mgr.removeSignerBySigner(contextRuleId: 0, signer: signerB),
        throwsA(isA<SmartAccountInvalidInput>()),
      );

      // No submission should have happened.
      expect(h.txOps.submitCalls, isEmpty);
    });
  });

  // The companion file `oz_manager_selected_signers_test.dart` covers each
  // signer-manager method in its multi-signer (`selectedSigners`-non-empty)
  // form against a disconnected kit. The single-signer branch is asserted
  // here so both submission paths are pinned to the same `SmartAccountWalletNotConnected`
  // failure mode no matter which overload the caller hit.

  group('OZSignerManager not-connected gates (single-signer path)', () {
    test('addPasskey_notConnected_throwsWalletNotConnected', () async {
      // Build a deliberately disconnected harness: skip `setConnected`.
      final kit = FakePipelineKit();
      final txOps = MockOZTransactionOperations(kit);
      kit.setTransactionOperations(txOps);
      final mgr = OZSignerManager(kit);

      final pk = Uint8List(65);
      pk[0] = 0x04;
      await expectLater(
        () => mgr.addPasskey(
          contextRuleId: 0,
          publicKey: pk,
          credentialId: Uint8List.fromList(<int>[1, 2, 3]),
        ),
        throwsA(isA<SmartAccountWalletNotConnected>()),
      );
      expect(txOps.submitCalls, isEmpty);
    });

    test('addDelegated_notConnected_throwsWalletNotConnected', () async {
      final kit = FakePipelineKit();
      final txOps = MockOZTransactionOperations(kit);
      kit.setTransactionOperations(txOps);
      final mgr = OZSignerManager(kit);

      await expectLater(
        () => mgr.addDelegated(contextRuleId: 0, address: _accountAddressA),
        throwsA(isA<SmartAccountWalletNotConnected>()),
      );
      expect(txOps.submitCalls, isEmpty);
    });

    test('addEd25519_notConnected_throwsWalletNotConnected', () async {
      final kit = FakePipelineKit();
      final txOps = MockOZTransactionOperations(kit);
      kit.setTransactionOperations(txOps);
      final mgr = OZSignerManager(kit);

      await expectLater(
        () => mgr.addEd25519(
          contextRuleId: 0,
          verifierAddress: _verifierContract,
          publicKey: Uint8List(32),
        ),
        throwsA(isA<SmartAccountWalletNotConnected>()),
      );
      expect(txOps.submitCalls, isEmpty);
    });

    test('removeSigner_byId_notConnected_throwsWalletNotConnected', () async {
      final kit = FakePipelineKit();
      final txOps = MockOZTransactionOperations(kit);
      kit.setTransactionOperations(txOps);
      final mgr = OZSignerManager(kit);

      await expectLater(
        () => mgr.removeSigner(contextRuleId: 0, signerId: 1),
        throwsA(isA<SmartAccountWalletNotConnected>()),
      );
      expect(txOps.submitCalls, isEmpty);
    });

    test(
      'addNewPasskeySigner_notConnected_throwsWalletNotConnectedBeforeWebAuthn',
      () async {
        // why: addNewPasskeySigner is the end-to-end registration entry
        // point. Pinning the requireConnected gate here keeps it in place
        // even if the kit-side implementation is later refactored to do
        // its WebAuthn ceremony before the connection check.
        final kit = FakePipelineKit();
        final txOps = MockOZTransactionOperations(kit);
        kit.setTransactionOperations(txOps);
        final mgr = OZSignerManager(kit);

        await expectLater(
          () =>
              mgr.addNewPasskeySigner(contextRuleId: 0, userName: 'test-user'),
          throwsA(isA<SmartAccountWalletNotConnected>()),
        );
        expect(txOps.submitCalls, isEmpty);
      },
    );
  });

  group('OZSignerManager.addNewPasskeySigner WebAuthn provider', () {
    test('a kit without a provider is refused before the ceremony', () async {
      final h = _PasskeyHarness();
      h.kit.replaceConfig(h.kit.config.copyWith(setWebauthnProvider: true));

      await expectLater(h.add(), throwsA(isA<WebAuthnNotSupported>()));
      expect(h.ruleReads, isEmpty);
    });

    for (final error in [
      WebAuthnException.registrationFailed('simulated failure'),
      WebAuthnException.cancelled(),
      Exception('provider failed'),
    ]) {
      test(
        'a ${error.runtimeType} from the ceremony '
        '${error is WebAuthnException ? 'passes through' : 'is wrapped'}',
        () async {
          final h = _PasskeyHarness();
          h.webauthn.registerResponses.add(error);

          await expectLater(
            h.add(),
            throwsA(
              error is WebAuthnException
                  ? same(error)
                  : isA<WebAuthnRegistrationFailed>().having(
                      (e) => e.cause,
                      'cause',
                      same(error),
                    ),
            ),
          );
          expect(h.added, isNull);
        },
      );
    }

    test('a resolveContextRuleIds callback reaches the submission', () async {
      final h = _PasskeyHarness();
      h.register();
      h.report(h.known(successful: true), success: true);
      h.queueAddedRule();
      Future<List<int>> callback(
        XdrSorobanAuthorizationEntry entry,
        int index,
      ) async => <int>[42];

      final result = await OZSignerManager(h.kit).addNewPasskeySigner(
        contextRuleId: _PasskeyHarness.ruleId,
        userName: 'alice',
        resolveContextRuleIds: callback,
      );

      expect(result.credentialId, _PasskeyHarness.addedIdB64);
      expect(result.publicKey, _PasskeyHarness.addedKey);
      expect(result.transactionResult.success, isTrue);
      expect(h.txOps.submitCalls.single.resolveContextRuleIds, same(callback));
      expect(h.webauthn.registerCalls.single.userName, 'alice');
    });
  });

  group('OZSignerManager.addNewPasskeySigner checks before the ceremony', () {
    test(
      'a connection without passkey is refused, naming addPasskey',
      () async {
        final h = _PasskeyHarness();
        await h.kit.setHeadlessConnectedState(contractId: h.wallet.contractId);

        await expectLater(
          h.add(),
          throwsA(
            isA<SmartAccountInvalidInput>().having(
              (e) => e.message,
              'message',
              contains('On a connection without passkey, addPasskey'),
            ),
          ),
        );
        expect(h.webauthn.registerCalls, isEmpty);
      },
    );

    test('a connected passkey without this device\'s approval of the wallet '
        'is refused, naming confirmPasskeySigner', () async {
      final approved = _PasskeyHarness.fixedWallet.approvedRecord();
      final cases = <String, OZStoredCredential?>{
        'no record': null,
        'unapproved record': approved.copyWith(
          deploymentStatus: OZCredentialDeploymentStatus.pending,
        ),
        'approval of another wallet': approved.copyWith(
          contractId: _validContractId,
        ),
      };
      for (final entry in cases.entries) {
        final h = _PasskeyHarness(
          connectedRecord: entry.value,
          noRecord: entry.value == null,
        );

        await expectLater(
          h.add(),
          throwsA(
            isA<SmartAccountWalletOwnershipUnverified>().having(
              (e) => e.message,
              'message',
              contains('confirmPasskeySigner'),
            ),
          ),
          reason: entry.key,
        );
        expect(h.webauthn.registerCalls, isEmpty, reason: entry.key);
      }
    });

    test('a missing context rule is refused before the ceremony', () async {
      final h = _PasskeyHarness();

      await expectLater(
        h.add(contextRuleId: 4),
        throwsA(
          isA<SmartAccountInvalidInput>().having(
            (e) => e.message,
            'message',
            contains('Context rule 4 does not exist'),
          ),
        ),
      );
      expect(h.webauthn.registerCalls, isEmpty);
    });

    test('a failed rule read other than a missing rule throws before the '
        'ceremony', () async {
      final h = _PasskeyHarness();
      h.ruleReadFailure = 'HostError: Error(WasmVm, InvalidAction)';

      await expectLater(
        h.add(),
        throwsA(isA<SmartAccountTransactionSimulationFailed>()),
      );
      expect(h.webauthn.registerCalls, isEmpty);
    });
  });

  group('OZSignerManager.addNewPasskeySigner records the addition', () {
    test(
      'a registered key off the curve is refused without a record',
      () async {
        final h = _PasskeyHarness();
        h.register(
          publicKey: Uint8List.fromList(p256GeneratorPublicKey())..[64] ^= 1,
        );

        await expectLater(h.add(), throwsA(isA<SmartAccountInvalidInput>()));
        expect(h.credentials.peek(_PasskeyHarness.addedIdB64), isNull);
        expect(h.txOps.submitCalls, isEmpty);
      },
    );

    test('a passkey with an approved record is refused', () async {
      final h = _PasskeyHarness();
      h.register();
      h.credentials.inject(
        h.marker().copyWith(
          deploymentStatus: OZCredentialDeploymentStatus.deployed,
        ),
      );

      await expectLater(
        h.add(),
        throwsA(isA<SmartAccountCredentialAlreadyExists>()),
      );
      expect(h.txOps.submitCalls, isEmpty);
    });

    test('the addition marker is stored before the hash, the hash before the '
        'outcome', () async {
      final h = _PasskeyHarness();
      h.register();
      final created = <OZSmartAccountEventCredentialCreated>[];
      h.kit.events.on<OZSmartAccountEventCredentialCreated>(created.add);
      OZStoredCredential? beforeHash;
      OZStoredCredential? afterHash;
      h.txOps.onSubmit = (invocation) async {
        beforeHash = h.added;
        await invocation.onSubmitted!('aa' * 32);
        afterHash = h.added;
        invocation.onOutcome!(
          OZSubmissionUncertain(
            'aa' * 32,
            SmartAccountTransactionException.timeout(),
          ),
        );
      };

      await h.add();

      expect(beforeHash, h.marker());
      expect(created.single.credential, h.marker());
      expect(
        afterHash,
        h.marker().copyWith(deploymentTransactionHash: 'aa' * 32),
      );
      expect(h.txOps.submitCalls.single.mutationIntent, OZMutationIntent.admin);
    });

    test('a failed record write keeps the submission result', () async {
      final h = _PasskeyHarness();
      h.register();
      h.txOps.onSubmit = (invocation) async {
        h.credentials.saveRecordError = Exception('disk full');
        await invocation.onSubmitted!('aa' * 32);
        invocation.onOutcome!(
          OZSubmissionNotSent(
            SmartAccountTransactionException.submissionFailed('refused'),
          ),
        );
      };
      h.txOps.submitDefault = const OZTransactionResult(success: false);

      expect((await h.add()).transactionResult.success, isFalse);
      expect(h.added, h.marker());
    });

    test('an error before the transaction left the device marks the record '
        'failed and throws', () async {
      final h = _PasskeyHarness();
      h.register();
      final failure = SmartAccountTransactionException.signingFailed(
        'prompt dismissed',
      );
      h.txOps.onSubmit = (_) async => throw failure;

      await expectLater(h.add(), throwsA(same(failure)));
      expect(
        h.added,
        h.marker().copyWith(
          deploymentStatus: OZCredentialDeploymentStatus.failed,
          deploymentError: failure.message,
        ),
      );
    });

    test('a refused transaction marks the record failed and returns the '
        'result', () async {
      final h = _PasskeyHarness();
      h.register();
      final refusal = SmartAccountTransactionException.submissionFailed(
        'Transaction rejected by network',
      );
      h.report(OZSubmissionNotSent(refusal), success: false);

      final result = await h.add();

      expect(result.transactionResult.success, isFalse);
      expect(
        h.added,
        h.marker().copyWith(
          deploymentStatus: OZCredentialDeploymentStatus.failed,
          deploymentError: refusal.message,
        ),
      );
    });

    test('an unknown outcome leaves the record pending, also when the '
        'submission throws', () async {
      for (final thrown in [false, true]) {
        final h = _PasskeyHarness();
        h.register();
        final timeout = SmartAccountTransactionException.timeout();
        h.txOps.onSubmit = (invocation) async {
          await invocation.onSubmitted!('bb' * 32);
          invocation.onOutcome!(OZSubmissionUncertain('bb' * 32, timeout));
          if (thrown) throw timeout;
        };
        h.txOps.submitDefault = const OZTransactionResult(success: false);

        if (thrown) {
          await expectLater(h.add(), throwsA(same(timeout)));
        } else {
          expect((await h.add()).transactionResult.success, isFalse);
        }
        expect(
          h.added,
          h.marker().copyWith(deploymentTransactionHash: 'bb' * 32),
          reason: 'thrown: $thrown',
        );
        expect(h.rpc.simulateCalls, isEmpty, reason: 'thrown: $thrown');
      }
    });

    test('with selected signers the multi-signer pipeline reports the hash '
        'and the outcome', () async {
      final h = _PasskeyHarness();
      h.register();
      final multi = MockOZMultiSignerManager(h.kit)
        ..onSubmit = (invocation) async {
          await invocation.onSubmitted!('ee' * 32);
          invocation.onOutcome!(
            OZSubmissionUncertain(
              'ee' * 32,
              SmartAccountTransactionException.timeout(),
            ),
          );
        };
      h.kit.setMultiSignerManager(multi);

      await OZSignerManager(h.kit).addNewPasskeySigner(
        contextRuleId: _PasskeyHarness.ruleId,
        userName: 'user',
        selectedSigners: [
          OZSelectedSignerPasskey(keyData: h.addedSigner.keyData),
        ],
      );

      expect(
        multi.submitWithMultipleSignersCalls.single.mutationIntent,
        OZMutationIntent.admin,
      );
      expect(
        h.added,
        h.marker().copyWith(deploymentTransactionHash: 'ee' * 32),
      );
    });

    test('a known outcome approves the record when the rule holds the '
        'passkey, also after a failed transaction', () async {
      for (final successful in [true, false]) {
        final h = _PasskeyHarness();
        h.register();
        h.report(h.known(successful: successful), success: successful);
        h.queueAddedRule();

        await h.add();

        expect(
          h.added,
          h.marker().copyWith(
            deploymentStatus: OZCredentialDeploymentStatus.deployed,
          ),
          reason: 'successful: $successful',
        );
        expect(
          simulatedInvocation(
            h.rpc.simulateCalls.single,
          ).args.single.u32!.uint32,
          _PasskeyHarness.ruleId,
        );
      }
    });

    test('a known outcome without the passkey in the rule leaves the record '
        'pending after success and marks it failed after a failure', () async {
      for (final successful in [true, false]) {
        final h = _PasskeyHarness();
        h.register();
        final known = h.known(successful: successful);
        h.report(known, success: successful);
        h.rpc.simulateResponses.add(
          simulationFailing('HostError: Error(Contract, #3000)'),
        );

        await h.add();

        expect(
          h.added,
          successful
              ? h.marker()
              : h.marker().copyWith(
                  deploymentStatus: OZCredentialDeploymentStatus.failed,
                  deploymentError:
                      'The transaction ${known.hash} that adds the passkey '
                      'failed.',
                ),
          reason: 'successful: $successful',
        );
      }
    });

    test('a failed rule read after a known outcome throws and leaves the '
        'record pending', () async {
      final h = _PasskeyHarness();
      h.register();
      h.report(h.known(successful: true), success: true);
      h.rpc.simulateResponses.add(
        simulationFailing('HostError: Error(WasmVm, InvalidAction)'),
      );

      await expectLater(
        h.add(),
        throwsA(isA<SmartAccountTransactionSimulationFailed>()),
      );
      expect(h.added, h.marker());
    });
  });

  group('OZSignerManager.confirmPasskeySigner', () {
    test('a connection without passkey is refused', () async {
      final h = _PasskeyHarness();
      await h.kit.setHeadlessConnectedState(contractId: h.wallet.contractId);

      await expectLater(
        h.confirm(),
        throwsA(
          isA<SmartAccountInvalidInput>().having(
            (e) => e.message,
            'message',
            'Invalid input for credentialId: confirmPasskeySigner needs a '
                'wallet connected with a passkey.',
          ),
        ),
      );
    });

    test('a connected passkey without this device\'s approval of the wallet '
        'is refused, naming no confirmation method', () async {
      final h = _PasskeyHarness(noRecord: true);

      await expectLater(
        h.confirm(),
        throwsA(
          isA<SmartAccountWalletOwnershipUnverified>().having(
            (e) => e.message,
            'message',
            isNot(contains('confirmPasskeySigner')),
          ),
        ),
      );
      expect(h.ruleReads, isEmpty);
    });

    test(
      'a kit without a WebAuthn provider is refused before any read',
      () async {
        final h = _PasskeyHarness();
        h.kit.replaceConfig(h.kit.config.copyWith(setWebauthnProvider: true));

        await expectLater(h.confirm(), throwsA(isA<WebAuthnNotSupported>()));
        expect(h.ruleReads, isEmpty);
      },
    );

    test('the birth signer\'s passkey is refused', () async {
      final h = _PasskeyHarness();

      await expectLater(
        h.confirm(credentialId: h.wallet.credentialIdB64),
        throwsA(
          isA<SmartAccountInvalidInput>().having(
            (e) => e.message,
            'message',
            contains('is the birth signer'),
          ),
        ),
      );
      expect(h.ruleReads, isEmpty);
    });

    test('confirms the passkey of the lowest unexpired rule that holds it once '
        'and saves the approved record', () async {
      final h = _PasskeyHarness();
      h.rules[1] = h.ruleWith(id: 1, signers: [h.addedSigner]);
      h.rules[2] = h.ruleWith(id: 2, signers: [h.addedSigner]);
      h.rules[3] = h.ruleWith(id: 3, signers: [h.addedSigner]);
      final existing = OZStoredCredential(
        credentialId: _PasskeyHarness.addedIdB64,
        publicKey: p256GeneratorPublicKey(),
        contractId: _validContractId,
        nickname: 'laptop',
        transports: const ['usb'],
        deploymentStatus: OZCredentialDeploymentStatus.failed,
        deploymentError: 'old',
        deploymentTransactionHash: 'cc' * 32,
      );
      h.credentials.inject(existing);
      // Rule 1 expired since the scan; rule 2 holds the passkey.
      h.rpc.simulateResponses.add(
        simulationReturning(
          h.ruleWith(id: 1, signers: [h.addedSigner], validUntil: 999),
        ),
      );
      h.rpc.simulateResponses.add(simulationReturning(h.rules[2]!));
      h.wallet.queueVerifier(h.rpc);
      h.queueAssertion();

      final confirmed = await h.confirm();

      final expected = OZStoredCredential(
        credentialId: _PasskeyHarness.addedIdB64,
        publicKey: _PasskeyHarness.addedKey,
        contractId: h.wallet.contractId,
        nickname: 'laptop',
        transports: const ['usb'],
        deploymentStatus: OZCredentialDeploymentStatus.deployed,
        contextRuleId: 2,
        birthWasmHash: fakeKitWasmHash,
        createdAt: existing.createdAt,
      );
      expect(confirmed, expected);
      expect(h.added, expected);
      expect(h.ruleReads, ['count', 0, 1, 2, 3]);
      expect(
        [
          for (final call in h.rpc.simulateCalls.take(2))
            simulatedInvocation(call).args.single.u32!.uint32,
        ],
        [1, 2],
      );
      final allowed = h.webauthn.authenticateCalls.single.allowCredentials!;
      expect(allowed.single.id, _PasskeyHarness.addedId);
      expect(allowed.single.transports, ['usb']);
      expect(
        simulatedInvocation(h.rpc.simulateCalls.last).args[1].bytes!.sCBytes,
        h.addedSigner.keyData,
      );
    });

    test('a named rule is the only rule read', () async {
      final h = _PasskeyHarness();
      h.rules[5] = h.ruleWith(id: 5, signers: [h.addedSigner]);
      h.rpc.simulateResponses.add(simulationReturning(h.rules[5]!));
      h.wallet.queueVerifier(h.rpc);
      h.queueAssertion();

      expect((await h.confirm(contextRuleId: 5)).contextRuleId, 5);
      expect(h.ruleReads, [5]);
    });

    test(
      'a passkey no unexpired rule holds exactly once is not found',
      () async {
        final duplicate = <String, void Function(_PasskeyHarness)>{
          'no signer': (h) {},
          'held twice': (h) {
            h.rules[1] = h.ruleWith(
              id: 1,
              signers: [h.addedSigner, h.addedSigner],
            );
            h.rpc.simulateResponses.add(simulationReturning(h.rules[1]!));
          },
        };
        for (final entry in duplicate.entries) {
          final h = _PasskeyHarness();
          entry.value(h);

          await expectLater(
            h.confirm(),
            throwsA(
              isA<SmartAccountSignerNotFound>().having(
                (e) => e.message,
                'message',
                isNot(contains('Raise maxContextRuleScanId')),
              ),
            ),
            reason: entry.key,
          );
          expect(h.webauthn.authenticateCalls, isEmpty, reason: entry.key);
        }
      },
    );

    test('a named rule that does not exist gives not found', () async {
      final h = _PasskeyHarness();

      await expectLater(
        h.confirm(contextRuleId: 9),
        throwsA(isA<SmartAccountSignerNotFound>()),
      );
      expect(h.ruleReads, [9]);
    });

    test('names the scan bound when the wallet holds more rules than the scan '
        'read', () async {
      final h = _PasskeyHarness();
      h.ruleCount = 3;

      await expectLater(
        h.confirm(),
        throwsA(
          isA<SmartAccountSignerNotFound>().having(
            (e) => e.message,
            'message',
            contains('maxContextRuleScanId'),
          ),
        ),
      );
    });

    test(
      'several distinct signers with the credential ID are refused',
      () async {
        final h = _PasskeyHarness();
        final other = OZExternalSigner(
          fakeKitVerifier,
          Uint8List.fromList([
            ...(Uint8List.fromList(p256GeneratorPublicKey())..[64] ^= 1),
            ..._PasskeyHarness.addedId,
          ]),
        );
        h.rules[1] = h.ruleWith(id: 1, signers: [h.addedSigner, other]);

        await expectLater(
          h.confirm(),
          throwsA(
            isA<SmartAccountInvalidInput>().having(
              (e) => e.message,
              'message',
              contains('2 distinct signers'),
            ),
          ),
        );
      },
    );

    test('a signer with a key off the curve or of another verifier is '
        'refused', () async {
      final cases = <String, OZExternalSigner>{
        'key off the curve': OZExternalSigner(
          fakeKitVerifier,
          Uint8List.fromList([
            ...(Uint8List.fromList(p256GeneratorPublicKey())..[64] ^= 1),
            ..._PasskeyHarness.addedId,
          ]),
        ),
        'another verifier': OZExternalSigner(
          _verifierContract,
          Uint8List.fromList([
            ...p256GeneratorPublicKey(),
            ..._PasskeyHarness.addedId,
          ]),
        ),
      };
      for (final entry in cases.entries) {
        final h = _PasskeyHarness();
        h.rules[1] = h.ruleWith(id: 1, signers: [entry.value]);

        await expectLater(
          h.confirm(),
          throwsA(isA<SmartAccountInvalidInput>()),
          reason: entry.key,
        );
        expect(h.rpc.simulateCalls, isEmpty, reason: entry.key);
      }
    });

    test('a refused assertion saves nothing', () async {
      final h = _PasskeyHarness();
      h.rules[1] = h.ruleWith(id: 1, signers: [h.addedSigner]);
      h.rpc.simulateResponses.add(simulationReturning(h.rules[1]!));
      h.wallet.queueVerifier(h.rpc, verified: false);
      h.queueAssertion();

      await expectLater(
        h.confirm(),
        throwsA(isA<SmartAccountWalletOwnershipUnverified>()),
      );
      expect(h.added, isNull);
    });
  });

  group('OZAddPasskeySignerResult equality and hashCode', () {
    test('equalWithNonConstInstances', () {
      final pk = Uint8List(65);
      pk[0] = 0x04;
      const txResult = OZTransactionResult(success: true, hash: 'h', ledger: 1);
      final a = OZAddPasskeySignerResult(
        credentialId: 'cred-1',
        publicKey: pk,
        transactionResult: txResult,
      );
      final b = OZAddPasskeySignerResult(
        credentialId: 'cred-1',
        publicKey: Uint8List.fromList(pk),
        transactionResult: txResult,
      );
      final c = OZAddPasskeySignerResult(
        credentialId: 'cred-2',
        publicKey: pk,
        transactionResult: txResult,
      );
      expect(a, equals(b));
      expect(a.hashCode, equals(b.hashCode));
      expect(a == c, isFalse);
      expect(a.toString(), contains('cred-1'));
    });
  });

  group('OZSignerManager.addPasskey validation', () {
    test('wrongKeySize_throwsInvalidInput', () async {
      final h = _buildHarness();
      final mgr = OZSignerManager(h.kit);

      await expectLater(
        () => mgr.addPasskey(
          contextRuleId: 0,
          publicKey: Uint8List(32), // wrong size
          credentialId: Uint8List.fromList(<int>[1, 2, 3]),
        ),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('wrongPrefixByte_throwsInvalidInput', () async {
      final h = _buildHarness();
      final mgr = OZSignerManager(h.kit);

      final badKey = Uint8List(65);
      badKey[0] = 0x02; // compressed prefix, not 0x04

      await expectLater(
        () => mgr.addPasskey(
          contextRuleId: 0,
          publicKey: badKey,
          credentialId: Uint8List.fromList(<int>[1, 2, 3]),
        ),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('emptyCredentialId_throwsInvalidInput', () async {
      final h = _buildHarness();
      final mgr = OZSignerManager(h.kit);

      final validKey = Uint8List(65);
      validKey[0] = 0x04;

      await expectLater(
        () => mgr.addPasskey(
          contextRuleId: 0,
          publicKey: validKey,
          credentialId: Uint8List(0),
        ),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('oversizedCredentialId_throwsInvalidInput', () async {
      final h = _buildHarness();
      final mgr = OZSignerManager(h.kit);

      final validKey = Uint8List(65);
      validKey[0] = 0x04;
      // keyData = publicKey (65) + credentialId (192) = 257 bytes, one over
      // the OZConstants.maxExternalKeySize limit.
      final credentialId = Uint8List(
        OZConstants.maxExternalKeySize + 1 - validKey.length,
      );

      await expectLater(
        () => mgr.addPasskey(
          contextRuleId: 0,
          publicKey: validKey,
          credentialId: credentialId,
        ),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
      expect(h.txOps.submitCalls, isEmpty);
    });
  });

  group('OZSignerManager multi-signer routing', () {
    test('addPasskey_withSelectedSigners_routesToMultiSigner', () async {
      // When selectedSigners is non-empty the _route method delegates
      // to multiSignerManager.submitWithMultipleSigners.  We verify that
      // the kit's multiSignerManager is consulted by supplying a mock.
      final h = _buildHarness();
      final mockMulti = MockOZMultiSignerManager(h.kit);
      mockMulti.submitWithMultipleSignersDefault = const OZTransactionResult(
        success: true,
        hash: 'multi-signer-hash',
      );
      h.kit.setMultiSignerManager(mockMulti);
      final mgr = OZSignerManager(h.kit);

      final validKey = Uint8List(65);
      validKey[0] = 0x04;

      final result = await mgr.addPasskey(
        contextRuleId: 0,
        publicKey: validKey,
        credentialId: Uint8List.fromList(<int>[1, 2, 3]),
        selectedSigners: <OZSelectedSigner>[const OZSelectedSignerPasskey()],
      );

      expect(result.success, isTrue);
      expect(mockMulti.submitWithMultipleSignersCalls, hasLength(1));
      expect(
        mockMulti.submitWithMultipleSignersCalls.single.mutationIntent,
        OZMutationIntent.admin,
      );
    });

    test('addDelegated_withSelectedSigners_routesToMultiSigner', () async {
      final h = _buildHarness();
      final mockMulti = MockOZMultiSignerManager(h.kit);
      mockMulti.submitWithMultipleSignersDefault = const OZTransactionResult(
        success: true,
        hash: 'd',
      );
      h.kit.setMultiSignerManager(mockMulti);
      final mgr = OZSignerManager(h.kit);

      await mgr.addDelegated(
        contextRuleId: 0,
        address: _accountAddressA,
        selectedSigners: <OZSelectedSigner>[const OZSelectedSignerPasskey()],
      );

      expect(mockMulti.submitWithMultipleSignersCalls, hasLength(1));
      expect(
        mockMulti.submitWithMultipleSignersCalls.single.mutationIntent,
        OZMutationIntent.admin,
      );
    });

    test('addEd25519_withSelectedSigners_routesToMultiSigner', () async {
      final h = _buildHarness();
      final mockMulti = MockOZMultiSignerManager(h.kit);
      mockMulti.submitWithMultipleSignersDefault = const OZTransactionResult(
        success: true,
        hash: 'e',
      );
      h.kit.setMultiSignerManager(mockMulti);
      final mgr = OZSignerManager(h.kit);

      await mgr.addEd25519(
        contextRuleId: 0,
        verifierAddress: _verifierContract,
        publicKey: Uint8List(32),
        selectedSigners: <OZSelectedSigner>[const OZSelectedSignerPasskey()],
      );

      expect(mockMulti.submitWithMultipleSignersCalls, hasLength(1));
      expect(
        mockMulti.submitWithMultipleSignersCalls.single.mutationIntent,
        OZMutationIntent.admin,
      );
    });

    test(
      'removeSigner with selectedSigners hands resolveContextRuleIds to submitWithMultipleSigners',
      () async {
        final h = _buildHarness();
        final mockMulti = MockOZMultiSignerManager(h.kit);
        h.kit.setMultiSignerManager(mockMulti);
        final mgr = OZSignerManager(h.kit);
        Future<List<int>> callback(
          XdrSorobanAuthorizationEntry entry,
          int index,
        ) async => <int>[42];
        await mgr.removeSigner(
          contextRuleId: 0,
          signerId: 1,
          selectedSigners: <OZSelectedSigner>[const OZSelectedSignerPasskey()],
          resolveContextRuleIds: callback,
        );
        expect(
          mockMulti.submitWithMultipleSignersCalls.single.mutationIntent,
          OZMutationIntent.admin,
        );
        expect(
          mockMulti.submitWithMultipleSignersCalls.single.resolveContextRuleIds,
          same(callback),
        );
      },
    );
  });
}

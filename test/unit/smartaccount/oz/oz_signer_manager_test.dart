// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/src/smartaccount/oz/oz_internal_pipeline_interfaces.dart';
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
  Future<XdrSCVal> getContextRule(int id) async => XdrSCVal.forVoid();

  @override
  OZParsedContextRule parseContextRule(XdrSCVal scVal) => _rule;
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

    test(
      'addNewPasskeySigner_noWebAuthnProvider_throwsWebAuthnNotSupported',
      () async {
        final h = _buildHarness();
        final mgr = OZSignerManager(h.kit);
        // Kit config has no webauthnProvider (default null).

        await expectLater(
          () => mgr.addNewPasskeySigner(contextRuleId: 0, userName: 'user'),
          throwsA(isA<WebAuthnNotSupported>()),
        );
      },
    );

    for (final error in [
      WebAuthnException.registrationFailed('simulated failure'),
      WebAuthnException.cancelled(),
      Exception('provider failed'),
    ]) {
      test(
        'addNewPasskeySigner_provider_${error.runtimeType}${error is WebAuthnException ? '' : '_guard'}',
        () async {
          final webauthn = RecordingWebAuthnProvider();
          webauthn.registerResponses.add(error);

          final kit = FakePipelineKit(
            config: OZSmartAccountConfig(
              rpcUrl: 'https://soroban-testnet.stellar.org',
              networkPassphrase: Network.TESTNET.networkPassphrase,
              accountWasmHash:
                  '1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a',
              webauthnVerifierAddress:
                  'CDCYWK73YTYFJZZSJ5V7EDFNHYBG4QN3VUNG2IGD27KJDDPNCZKBCBXK',
              webauthnProvider: webauthn,
            ),
          );
          kit.setConnected(
            credentialId: _credentialIdB64,
            contractId: _validContractId,
          );
          final mgr = OZSignerManager(kit);

          await expectLater(
            () => mgr.addNewPasskeySigner(contextRuleId: 0, userName: 'user'),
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
        },
      );
    }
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

  group('OZSignerManager.addNewPasskeySigner success path', () {
    test('successfulRegistration_returnsAddPasskeySignerResult', () async {
      final credIdBytes = Uint8List.fromList(<int>[1, 2, 3, 4, 5]);
      final pubKey = Uint8List(65);
      pubKey[0] = 0x04;
      for (var i = 1; i < 65; i++) pubKey[i] = i & 0xFF;

      final regResult = WebAuthnRegistrationResult(
        credentialId: credIdBytes,
        publicKey: pubKey,
        attestationObject: Uint8List.fromList(<int>[0xAA, 0xBB]),
        transports: <String>['internal'],
        deviceType: 'multiDevice',
        backedUp: true,
      );

      final webauthn = RecordingWebAuthnProvider();
      webauthn.registerResponses.add(regResult);

      final kit = FakePipelineKit(
        config: OZSmartAccountConfig(
          rpcUrl: 'https://soroban-testnet.stellar.org',
          networkPassphrase: Network.TESTNET.networkPassphrase,
          accountWasmHash:
              '1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a',
          webauthnVerifierAddress:
              'CDCYWK73YTYFJZZSJ5V7EDFNHYBG4QN3VUNG2IGD27KJDDPNCZKBCBXK',
          webauthnProvider: webauthn,
        ),
      );
      kit.setConnected(
        credentialId: _credentialIdB64,
        contractId: _validContractId,
      );

      final txOps = MockOZTransactionOperations(kit);
      kit.setTransactionOperations(txOps);

      Future<List<int>> callback(
        XdrSorobanAuthorizationEntry entry,
        int index,
      ) async => <int>[42];
      final mgr = OZSignerManager(kit);
      final result = await mgr.addNewPasskeySigner(
        contextRuleId: 0,
        userName: 'alice',
        resolveContextRuleIds: callback,
      );

      expect(result.publicKey.length, 65);
      expect(result.publicKey[0], 0x04);
      expect(result.transactionResult.success, isTrue);
      // Verify a CredentialCreated event was emitted.
      expect(txOps.submitCalls, hasLength(1));
      expect(txOps.submitCalls.single.mutationIntent, OZMutationIntent.admin);
      expect(txOps.submitCalls.single.resolveContextRuleIds, same(callback));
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

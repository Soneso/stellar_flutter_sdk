// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/src/smartaccount/oz/oz_validation.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import 'oz_pipeline_fixtures.dart';

// ---------------------------------------------------------------------------
// Test fixtures: contract addresses, signers, and recording doubles
// ---------------------------------------------------------------------------

const String _accountContract =
    'CDCYWK73YTYFJZZSJ5V7EDFNHYBG4QN3VUNG2IGD27KJDDPNCZKBCBXK';
const String _policyContractA =
    'CADQOBYHA4DQOBYHA4DQOBYHA4DQOBYHA4DQOBYHA4DQOBYHA4DQP5KR';
const String _policyContractB =
    'CDLZFC3SYJYDZT7K67VZ75HPJVIEUVNIXF47ZG2FB2RMQQVU2HHGCYSC';
const String _credentialId = 'aGVsbG8tcG9saWN5LW1hbmFnZXI';

const String _validG1 =
    'GDUKMGUGDZQK6YHYA5Z6AY2G4XDSZPSZ3SW5UN3ARVMO6QSRDWP5YLEX';

/// Recording transaction operations double. Captures every `submit()` and
/// `submitWithIntent()` call so tests can assert on routing arguments without
/// driving the full Soroban RPC pipeline.
class RecordingTransactionOperations extends OZTransactionOperations {
  RecordingTransactionOperations(super.kit);

  /// Captured calls in invocation order.
  final List<
    ({
      XdrHostFunction hostFunction,
      List<XdrSorobanAuthorizationEntry> auth,
      OZSubmissionMethod? forceMethod,
      OZMutationIntent mutationIntent,
    })
  >
  submitCalls =
      <
        ({
          XdrHostFunction hostFunction,
          List<XdrSorobanAuthorizationEntry> auth,
          OZSubmissionMethod? forceMethod,
          OZMutationIntent mutationIntent,
        })
      >[];

  /// Result returned from every `submit()` / `submitWithIntent()` invocation.
  OZTransactionResult result = const OZTransactionResult(
    success: true,
    hash: 'recorded-tx',
  );

  /// When non-null, raises this error instead of returning [result]. Used by
  /// failure-propagation tests.
  Object? errorToThrow;

  @override
  Future<OZTransactionResult> submit({
    required XdrHostFunction hostFunction,
    required List<XdrSorobanAuthorizationEntry> auth,
    OZSubmissionMethod? forceMethod,
    dynamic resolveContextRuleIds,
    dynamic cancelToken,
  }) => submitWithIntent(
    hostFunction: hostFunction,
    auth: auth,
    forceMethod: forceMethod,
    resolveContextRuleIds: resolveContextRuleIds,
    cancelToken: cancelToken,
    mutationIntent: OZMutationIntent.generic,
  );

  @override
  Future<OZTransactionResult> submitWithIntent({
    required XdrHostFunction hostFunction,
    required List<XdrSorobanAuthorizationEntry> auth,
    OZSubmissionMethod? forceMethod,
    dynamic resolveContextRuleIds,
    dynamic cancelToken,
    required OZMutationIntent mutationIntent,
    dynamic onSubmitted,
    dynamic onOutcome,
  }) async {
    submitCalls.add((
      hostFunction: hostFunction,
      auth: auth,
      forceMethod: forceMethod,
      mutationIntent: mutationIntent,
    ));
    final err = errorToThrow;
    if (err != null) {
      if (err is Exception) throw err;
      if (err is Error) throw err;
    }
    return result;
  }
}

/// Recording multi-signer manager double. Captures every
/// `submitWithMultipleSigners()` and `submitWithMultipleSignersWithIntent()`
/// call so tests can assert on routing arguments when `selectedSigners` is
/// non-empty.
class RecordingMultiSignerManager extends OZMultiSignerManager {
  RecordingMultiSignerManager(super.kit);

  final List<
    ({
      XdrHostFunction hostFunction,
      List<OZSelectedSigner> selectedSigners,
      OZSubmissionMethod? forceMethod,
      OZMutationIntent mutationIntent,
    })
  >
  calls =
      <
        ({
          XdrHostFunction hostFunction,
          List<OZSelectedSigner> selectedSigners,
          OZSubmissionMethod? forceMethod,
          OZMutationIntent mutationIntent,
        })
      >[];

  OZTransactionResult result = const OZTransactionResult(
    success: true,
    hash: 'multi-tx',
  );

  @override
  Future<OZTransactionResult> submitWithMultipleSigners({
    required XdrHostFunction hostFunction,
    required List<OZSelectedSigner> selectedSigners,
    OZSubmissionMethod? forceMethod,
    OZResolveContextRuleIds? resolveContextRuleIds,
  }) => submitWithMultipleSignersWithIntent(
    hostFunction: hostFunction,
    selectedSigners: selectedSigners,
    forceMethod: forceMethod,
    resolveContextRuleIds: resolveContextRuleIds,
    mutationIntent: OZMutationIntent.generic,
  );

  @override
  Future<OZTransactionResult> submitWithMultipleSignersWithIntent({
    required XdrHostFunction hostFunction,
    required List<OZSelectedSigner> selectedSigners,
    OZSubmissionMethod? forceMethod,
    OZResolveContextRuleIds? resolveContextRuleIds,
    required OZMutationIntent mutationIntent,
    dynamic onSubmitted,
    dynamic onOutcome,
  }) async {
    calls.add((
      hostFunction: hostFunction,
      selectedSigners: selectedSigners,
      forceMethod: forceMethod,
      mutationIntent: mutationIntent,
    ));
    return result;
  }
}

/// Pipeline kit subclass that supplies a configurable
/// [multiSignerManager] for the routing tests. The default
/// `FakePipelineKit.multiSignerManager` getter throws; overriding it
/// here allows tests to inject the recording manager.
class _RoutingKit extends FakePipelineKit {
  _RoutingKit({super.contextRuleManager, super.transactionOperations});

  RecordingMultiSignerManager? recordingMulti;

  @override
  Object get multiSignerManager {
    final m = recordingMulti;
    if (m == null) {
      throw StateError('recordingMulti not set');
    }
    return m;
  }
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

/// Constructs a connected routing kit with recording transaction ops and
/// a recording multi-signer manager already wired through the kit.
({
  _RoutingKit kit,
  RecordingTransactionOperations recordingOps,
  RecordingMultiSignerManager recordingMulti,
  StubContextRuleManager ruleManager,
})
_buildKit() {
  final ruleManager = StubContextRuleManager();
  final kit = _RoutingKit(contextRuleManager: ruleManager);
  // Replace transactionOperations with the recording double after the
  // kit is constructed so it owns the new ops object.
  final recordingOps = RecordingTransactionOperations(kit);
  final replaced = _RoutingKit(
    contextRuleManager: ruleManager,
    transactionOperations: recordingOps,
  )..setConnected(credentialId: _credentialId, contractId: _accountContract);
  final recordingMulti = RecordingMultiSignerManager(replaced);
  replaced.recordingMulti = recordingMulti;
  return (
    kit: replaced,
    recordingOps: recordingOps,
    recordingMulti: recordingMulti,
    ruleManager: ruleManager,
  );
}

/// Extracts the function name and args from a host function representing
/// an invocation. Used to verify the manager built the right contract
/// call.
({String fn, List<XdrSCVal> args, String contractIdHex}) _decodeInvoke(
  XdrHostFunction hostFunction,
) {
  final invoke = hostFunction.invokeContract!;
  return (
    fn: invoke.functionName,
    args: invoke.args,
    contractIdHex: Util.bytesToHex(
      invoke.contractAddress.contractId!.hash,
    ).toLowerCase(),
  );
}

/// Returns the hex form of a strkey C-address (lowercase, no padding).
String _contractIdHex(String cAddress) =>
    Util.bytesToHex(StrKey.decodeContractId(cAddress)).toLowerCase();

void main() {
  group('addSimpleThreshold', () {
    test('zero threshold throws SmartAccountValidationException', () async {
      final h = _buildKit();
      await expectLater(
        () => OZPolicyManager(h.kit).addSimpleThreshold(
          contextRuleId: 1,
          policyAddress: _policyContractA,
          threshold: 0,
        ),
        throwsA(isA<SmartAccountValidationException>()),
      );
    });

    test('valid threshold builds add_policy host function', () async {
      final h = _buildKit();
      await OZPolicyManager(h.kit).addSimpleThreshold(
        contextRuleId: 7,
        policyAddress: _policyContractA,
        threshold: 2,
      );

      expect(h.recordingOps.submitCalls.length, equals(1));
      final call = h.recordingOps.submitCalls.single;
      expect(call.mutationIntent, equals(OZMutationIntent.admin));
      final decoded = _decodeInvoke(call.hostFunction);
      expect(decoded.fn, equals('add_policy'));
      expect(decoded.contractIdHex, equals(_contractIdHex(_accountContract)));
      // args[0] = context_rule_id u32, args[1] = policy_address, args[2] = install_params map
      expect(decoded.args.length, equals(3));
      expect(decoded.args[0].discriminant, equals(XdrSCValType.SCV_U32));
      expect(decoded.args[0].u32!.uint32, equals(7));
      expect(decoded.args[1].discriminant, equals(XdrSCValType.SCV_ADDRESS));
      expect(decoded.args[2].discriminant, equals(XdrSCValType.SCV_MAP));
    });

    test('invalid policy address throws SmartAccountInvalidAddress', () async {
      final h = _buildKit();
      await expectLater(
        () => OZPolicyManager(h.kit).addSimpleThreshold(
          contextRuleId: 1,
          policyAddress: 'not-a-c-address',
          threshold: 1,
        ),
        throwsA(isA<SmartAccountInvalidAddress>()),
      );
    });

    test('not connected throws SmartAccountWalletNotConnected', () async {
      final ruleManager = StubContextRuleManager();
      final disconnectedKit = _RoutingKit(contextRuleManager: ruleManager);
      // No setConnected call.
      await expectLater(
        () => OZPolicyManager(disconnectedKit).addSimpleThreshold(
          contextRuleId: 1,
          policyAddress: _policyContractA,
          threshold: 1,
        ),
        throwsA(isA<SmartAccountWalletNotConnected>()),
      );
    });

    test(
      'routes to single-signer submit when selectedSigners is empty',
      () async {
        final h = _buildKit();
        await OZPolicyManager(h.kit).addSimpleThreshold(
          contextRuleId: 1,
          policyAddress: _policyContractA,
          threshold: 1,
        );
        expect(h.recordingOps.submitCalls.length, equals(1));
        expect(
          h.recordingOps.submitCalls.single.mutationIntent,
          equals(OZMutationIntent.admin),
        );
        expect(h.recordingMulti.calls, isEmpty);
      },
    );

    test(
      'routes to multi-signer manager when selectedSigners is non-empty',
      () async {
        final h = _buildKit();
        await OZPolicyManager(h.kit).addSimpleThreshold(
          contextRuleId: 1,
          policyAddress: _policyContractA,
          threshold: 1,
          selectedSigners: const <OZSelectedSigner>[OZSelectedSignerPasskey()],
        );
        expect(h.recordingMulti.calls.length, equals(1));
        expect(
          h.recordingMulti.calls.single.mutationIntent,
          equals(OZMutationIntent.admin),
        );
        expect(h.recordingOps.submitCalls, isEmpty);
        expect(h.recordingMulti.calls.single.selectedSigners.length, equals(1));
      },
    );
  });

  group('addWeightedThreshold', () {
    test(
      'empty signerWeights throws SmartAccountValidationException',
      () async {
        final h = _buildKit();
        await expectLater(
          () => OZPolicyManager(h.kit).addWeightedThreshold(
            contextRuleId: 1,
            policyAddress: _policyContractA,
            signerWeights: const <OZSmartAccountSigner, int>{},
            threshold: 1,
          ),
          throwsA(isA<SmartAccountValidationException>()),
        );
      },
    );

    test('zero threshold throws SmartAccountValidationException', () async {
      final h = _buildKit();
      await expectLater(
        () => OZPolicyManager(h.kit).addWeightedThreshold(
          contextRuleId: 1,
          policyAddress: _policyContractA,
          signerWeights: <OZSmartAccountSigner, int>{
            OZDelegatedSigner(_validG1): 1,
          },
          threshold: 0,
        ),
        throwsA(isA<SmartAccountValidationException>()),
      );
    });

    test('valid input builds add_policy host function', () async {
      final h = _buildKit();
      await OZPolicyManager(h.kit).addWeightedThreshold(
        contextRuleId: 9,
        policyAddress: _policyContractA,
        signerWeights: <OZSmartAccountSigner, int>{
          OZDelegatedSigner(_validG1): 50,
        },
        threshold: 50,
      );
      final call = h.recordingOps.submitCalls.single;
      expect(call.mutationIntent, equals(OZMutationIntent.admin));
      final decoded = _decodeInvoke(call.hostFunction);
      expect(decoded.fn, equals('add_policy'));
      expect(decoded.args.length, equals(3));
      expect(decoded.args[0].u32!.uint32, equals(9));
      expect(decoded.args[2].discriminant, equals(XdrSCValType.SCV_MAP));
      // top-level keys alphabetical: signer_weights, threshold.
      final topKeys = decoded.args[2].map!.map((e) => e.key.sym).toList();
      expect(topKeys, equals(<String>['signer_weights', 'threshold']));
    });

    test('signer_weights inner map is sorted in host key order', () async {
      final h = _buildKit();
      await OZPolicyManager(h.kit).addWeightedThreshold(
        contextRuleId: 1,
        policyAddress: _policyContractA,
        signerWeights: <OZSmartAccountSigner, int>{
          OZDelegatedSigner(_validG1): 30,
          OZDelegatedSigner(
            'GBVRV25F7XA5I2L3ILSA6XW3OCWLKGGLG4OP2EHKTWC5IHQ3EV26FQLS',
          ): 20,
        },
        threshold: 50,
      );
      final call = h.recordingOps.submitCalls.single;
      expect(call.mutationIntent, equals(OZMutationIntent.admin));
      final decoded = _decodeInvoke(call.hostFunction);
      final innerMap = decoded.args[2].map![0].val.map!;
      // Two same-shape delegated-signer keys: fixed-width payloads, so the
      // host content order equals the raw byte order of their encodings.
      final firstBytes = OZPolicyManager.scValToXdrBytes(innerMap[0].key);
      final secondBytes = OZPolicyManager.scValToXdrBytes(innerMap[1].key);
      var less = false;
      final minLen = firstBytes.length < secondBytes.length
          ? firstBytes.length
          : secondBytes.length;
      for (var i = 0; i < minLen; i++) {
        final av = firstBytes[i] & 0xFF;
        final bv = secondBytes[i] & 0xFF;
        if (av != bv) {
          less = av < bv;
          break;
        }
      }
      expect(less, isTrue);
    });

    test('invalid policy address throws SmartAccountInvalidAddress', () async {
      final h = _buildKit();
      await expectLater(
        () => OZPolicyManager(h.kit).addWeightedThreshold(
          contextRuleId: 1,
          policyAddress: 'invalid',
          signerWeights: <OZSmartAccountSigner, int>{
            OZDelegatedSigner(_validG1): 1,
          },
          threshold: 1,
        ),
        throwsA(isA<SmartAccountInvalidAddress>()),
      );
    });

    test('not connected throws SmartAccountWalletNotConnected', () async {
      final ruleManager = StubContextRuleManager();
      final kit = _RoutingKit(contextRuleManager: ruleManager);
      await expectLater(
        () => OZPolicyManager(kit).addWeightedThreshold(
          contextRuleId: 1,
          policyAddress: _policyContractA,
          signerWeights: <OZSmartAccountSigner, int>{
            OZDelegatedSigner(_validG1): 1,
          },
          threshold: 1,
        ),
        throwsA(isA<SmartAccountWalletNotConnected>()),
      );
    });

    test(
      'routes to multi-signer manager when selectedSigners is non-empty',
      () async {
        final h = _buildKit();
        await OZPolicyManager(h.kit).addWeightedThreshold(
          contextRuleId: 1,
          policyAddress: _policyContractA,
          signerWeights: <OZSmartAccountSigner, int>{
            OZDelegatedSigner(_validG1): 1,
          },
          threshold: 1,
          selectedSigners: const <OZSelectedSigner>[OZSelectedSignerPasskey()],
        );
        expect(h.recordingMulti.calls.length, equals(1));
        expect(
          h.recordingMulti.calls.single.mutationIntent,
          equals(OZMutationIntent.admin),
        );
        expect(h.recordingOps.submitCalls, isEmpty);
      },
    );
  });

  group('addSpendingLimit', () {
    test('zero amount string throws field-tagged validation error', () async {
      final h = _buildKit();
      await expectLater(
        () => OZPolicyManager(h.kit).addSpendingLimit(
          contextRuleId: 1,
          policyAddress: _policyContractA,
          spendingLimit: '0',
          periodLedgers: 1,
        ),
        throwsA(
          isA<SmartAccountInvalidInput>().having(
            (e) => e.message,
            'message',
            contains('spendingLimit'),
          ),
        ),
      );
      expect(h.recordingOps.submitCalls, isEmpty);
    });

    test(
      'negative amount string throws field-tagged validation error',
      () async {
        final h = _buildKit();
        await expectLater(
          () => OZPolicyManager(h.kit).addSpendingLimit(
            contextRuleId: 1,
            policyAddress: _policyContractA,
            spendingLimit: '-1',
            periodLedgers: 1,
          ),
          throwsA(
            isA<SmartAccountInvalidInput>().having(
              (e) => e.message,
              'message',
              contains('spendingLimit'),
            ),
          ),
        );
        expect(h.recordingOps.submitCalls, isEmpty);
      },
    );

    test('zero periodLedgers throws SmartAccountValidationException', () async {
      final h = _buildKit();
      await expectLater(
        () => OZPolicyManager(h.kit).addSpendingLimit(
          contextRuleId: 1,
          policyAddress: _policyContractA,
          spendingLimit: '1',
          periodLedgers: 0,
        ),
        throwsA(isA<SmartAccountValidationException>()),
      );
    });

    test(
      'valid input converts decimal amount to base units (default decimals)',
      () async {
        final h = _buildKit();
        await OZPolicyManager(h.kit).addSpendingLimit(
          contextRuleId: 4,
          policyAddress: _policyContractA,
          spendingLimit: '100', // 100 at 7 decimals = 1_000_000_000 base units.
          periodLedgers: 17280,
        );
        final call = h.recordingOps.submitCalls.single;
        expect(call.mutationIntent, equals(OZMutationIntent.admin));
        final decoded = _decodeInvoke(call.hostFunction);
        // Install-params map carries period_ledgers + spending_limit.
        final installParams = decoded.args[2].map!;
        final periodEntry = installParams.firstWhere(
          (e) => e.key.sym == 'period_ledgers',
        );
        final limitEntry = installParams.firstWhere(
          (e) => e.key.sym == 'spending_limit',
        );
        expect(periodEntry.val.u32!.uint32, equals(17280));
        expect(limitEntry.val.discriminant, equals(XdrSCValType.SCV_I128));
        // 100 scaled by 7 decimals fits entirely in the low part.
        expect(limitEntry.val.i128!.lo.uint64, equals(BigInt.from(1000000000)));
      },
    );

    test('explicit non-7 decimals scales the base-units encoding', () async {
      final h = _buildKit();
      await OZPolicyManager(h.kit).addSpendingLimit(
        contextRuleId: 4,
        policyAddress: _policyContractA,
        spendingLimit: '1.5', // 1.5 at 6 decimals = 1_500_000 base units.
        periodLedgers: 100,
        decimals: 6,
      );
      final call = h.recordingOps.submitCalls.single;
      expect(call.mutationIntent, equals(OZMutationIntent.admin));
      final decoded = _decodeInvoke(call.hostFunction);
      final installParams = decoded.args[2].map!;
      final limitEntry = installParams.firstWhere(
        (e) => e.key.sym == 'spending_limit',
      );
      expect(limitEntry.val.discriminant, equals(XdrSCValType.SCV_I128));
      expect(limitEntry.val.i128!.lo.uint64, equals(BigInt.from(1500000)));
    });

    test(
      'excess fractional digits for the scale throw field-tagged error',
      () async {
        final h = _buildKit();
        await expectLater(
          () => OZPolicyManager(h.kit).addSpendingLimit(
            contextRuleId: 1,
            policyAddress: _policyContractA,
            spendingLimit: '1.123', // 3 fractional digits > 2 decimals.
            periodLedgers: 1,
            decimals: 2,
          ),
          throwsA(
            isA<SmartAccountInvalidInput>().having(
              (e) => e.message,
              'message',
              contains('spendingLimit'),
            ),
          ),
        );
        expect(h.recordingOps.submitCalls, isEmpty);
      },
    );

    test('invalid policy address throws SmartAccountInvalidAddress', () async {
      final h = _buildKit();
      await expectLater(
        () => OZPolicyManager(h.kit).addSpendingLimit(
          contextRuleId: 1,
          policyAddress: 'invalid',
          spendingLimit: '1',
          periodLedgers: 1,
        ),
        throwsA(isA<SmartAccountInvalidAddress>()),
      );
    });

    test(
      'routes to multi-signer manager when selectedSigners non-empty',
      () async {
        final h = _buildKit();
        await OZPolicyManager(h.kit).addSpendingLimit(
          contextRuleId: 1,
          policyAddress: _policyContractA,
          spendingLimit: '5',
          periodLedgers: 100,
          selectedSigners: const <OZSelectedSigner>[OZSelectedSignerPasskey()],
        );
        expect(h.recordingMulti.calls.length, equals(1));
        expect(
          h.recordingMulti.calls.single.mutationIntent,
          equals(OZMutationIntent.admin),
        );
        expect(h.recordingOps.submitCalls, isEmpty);
      },
    );
  });

  group('addPolicy', () {
    test('invalid policy address throws SmartAccountInvalidAddress', () async {
      final h = _buildKit();
      await expectLater(
        () => OZPolicyManager(h.kit).addPolicy(
          contextRuleId: 1,
          policyAddress: 'not-c',
          installParams: OZRawPolicyParams(
            XdrSCVal.forMap(const <XdrSCMapEntry>[]),
          ),
        ),
        throwsA(isA<SmartAccountInvalidAddress>()),
      );
    });

    test('not connected throws SmartAccountWalletNotConnected', () async {
      final ruleManager = StubContextRuleManager();
      final kit = _RoutingKit(contextRuleManager: ruleManager);
      await expectLater(
        () => OZPolicyManager(kit).addPolicy(
          contextRuleId: 1,
          policyAddress: _policyContractA,
          installParams: OZRawPolicyParams(
            XdrSCVal.forMap(const <XdrSCMapEntry>[]),
          ),
        ),
        throwsA(isA<SmartAccountWalletNotConnected>()),
      );
    });

    test('valid input builds add_policy host function', () async {
      final h = _buildKit();
      await OZPolicyManager(h.kit).addPolicy(
        contextRuleId: 5,
        policyAddress: _policyContractA,
        installParams: OZRawPolicyParams(XdrSCVal.forSymbol('custom-payload')),
      );
      final call = h.recordingOps.submitCalls.single;
      expect(call.mutationIntent, equals(OZMutationIntent.admin));
      final decoded = _decodeInvoke(call.hostFunction);
      expect(decoded.fn, equals('add_policy'));
      expect(decoded.args.length, equals(3));
      expect(decoded.args[0].u32!.uint32, equals(5));
      expect(decoded.args[1].discriminant, equals(XdrSCValType.SCV_ADDRESS));
      expect(decoded.args[2].discriminant, equals(XdrSCValType.SCV_SYMBOL));
      expect(decoded.args[2].sym, equals('custom-payload'));
    });

    test(
      'routes to single-signer submit when selectedSigners is empty',
      () async {
        final h = _buildKit();
        await OZPolicyManager(h.kit).addPolicy(
          contextRuleId: 1,
          policyAddress: _policyContractA,
          installParams: OZRawPolicyParams(
            XdrSCVal.forMap(const <XdrSCMapEntry>[]),
          ),
        );
        expect(h.recordingOps.submitCalls.length, equals(1));
        expect(
          h.recordingOps.submitCalls.single.mutationIntent,
          equals(OZMutationIntent.admin),
        );
        expect(h.recordingMulti.calls, isEmpty);
      },
    );

    test(
      'routes to multi-signer manager when selectedSigners is non-empty',
      () async {
        final h = _buildKit();
        await OZPolicyManager(h.kit).addPolicy(
          contextRuleId: 1,
          policyAddress: _policyContractA,
          installParams: OZRawPolicyParams(
            XdrSCVal.forMap(const <XdrSCMapEntry>[]),
          ),
          selectedSigners: const <OZSelectedSigner>[OZSelectedSignerPasskey()],
        );
        expect(h.recordingMulti.calls.length, equals(1));
        expect(
          h.recordingMulti.calls.single.mutationIntent,
          equals(OZMutationIntent.admin),
        );
        expect(h.recordingOps.submitCalls, isEmpty);
      },
    );
  });

  group('OZPolicyInstallParams encoding', () {
    test('OZRawPolicyParams.toScVal returns the wrapped ScVal unchanged', () {
      final wrapped = XdrSCVal.forSymbol('custom-payload');
      expect(identical(OZRawPolicyParams(wrapped).toScVal(), wrapped), isTrue);
    });

    test(
      'addPolicy encodes typed params identically to their toScVal',
      () async {
        final params = const OZSimpleThresholdPolicyParams(threshold: 2);

        final typedKit = _buildKit();
        await OZPolicyManager(typedKit.kit).addPolicy(
          contextRuleId: 7,
          policyAddress: _policyContractA,
          installParams: params,
        );
        final typedCall = typedKit.recordingOps.submitCalls.single;
        expect(typedCall.mutationIntent, equals(OZMutationIntent.admin));
        final typedArg = _decodeInvoke(typedCall.hostFunction).args[2];

        final rawKit = _buildKit();
        await OZPolicyManager(rawKit.kit).addPolicy(
          contextRuleId: 7,
          policyAddress: _policyContractA,
          installParams: OZRawPolicyParams(params.toScVal()),
        );
        final rawCall = rawKit.recordingOps.submitCalls.single;
        expect(rawCall.mutationIntent, equals(OZMutationIntent.admin));
        final rawArg = _decodeInvoke(rawCall.hostFunction).args[2];

        expect(
          OZPolicyManager.scValToXdrBytes(typedArg),
          equals(OZPolicyManager.scValToXdrBytes(params.toScVal())),
        );
        expect(
          OZPolicyManager.scValToXdrBytes(typedArg),
          equals(OZPolicyManager.scValToXdrBytes(rawArg)),
        );
      },
    );
  });

  group('removePolicy by ID', () {
    test('not connected throws SmartAccountWalletNotConnected', () async {
      final ruleManager = StubContextRuleManager();
      final kit = _RoutingKit(contextRuleManager: ruleManager);
      await expectLater(
        () => OZPolicyManager(kit).removePolicy(contextRuleId: 1, policyId: 1),
        throwsA(isA<SmartAccountWalletNotConnected>()),
      );
    });

    test(
      'builds remove_policy host function with rule and policy IDs',
      () async {
        final h = _buildKit();
        await OZPolicyManager(
          h.kit,
        ).removePolicy(contextRuleId: 11, policyId: 22);
        final call = h.recordingOps.submitCalls.single;
        expect(call.mutationIntent, equals(OZMutationIntent.admin));
        final decoded = _decodeInvoke(call.hostFunction);
        expect(decoded.fn, equals('remove_policy'));
        expect(decoded.contractIdHex, equals(_contractIdHex(_accountContract)));
        expect(decoded.args.length, equals(2));
        expect(decoded.args[0].u32!.uint32, equals(11));
        expect(decoded.args[1].u32!.uint32, equals(22));
      },
    );

    test(
      'routes to single-signer submit when selectedSigners is empty',
      () async {
        final h = _buildKit();
        await OZPolicyManager(
          h.kit,
        ).removePolicy(contextRuleId: 1, policyId: 1);
        expect(h.recordingOps.submitCalls.length, equals(1));
        expect(
          h.recordingOps.submitCalls.single.mutationIntent,
          equals(OZMutationIntent.admin),
        );
        expect(h.recordingMulti.calls, isEmpty);
      },
    );

    test(
      'routes to multi-signer manager when selectedSigners is non-empty',
      () async {
        final h = _buildKit();
        await OZPolicyManager(h.kit).removePolicy(
          contextRuleId: 1,
          policyId: 1,
          selectedSigners: const <OZSelectedSigner>[OZSelectedSignerPasskey()],
        );
        expect(h.recordingMulti.calls.length, equals(1));
        expect(
          h.recordingMulti.calls.single.mutationIntent,
          equals(OZMutationIntent.admin),
        );
        expect(h.recordingOps.submitCalls, isEmpty);
      },
    );

    test('propagates submit failure to caller', () async {
      final h = _buildKit();
      h.recordingOps.errorToThrow =
          SmartAccountTransactionException.simulationFailed('boom');
      await expectLater(
        () =>
            OZPolicyManager(h.kit).removePolicy(contextRuleId: 1, policyId: 1),
        throwsA(isA<SmartAccountTransactionSimulationFailed>()),
      );
    });
  });

  group('removePolicyByAddress', () {
    /// Pre-populates the stub context-rule manager so [removePolicyByAddress]
    /// resolves the supplied [policies] list (positionally aligned with
    /// [policyIds]).
    void _seedContextRule(
      StubContextRuleManager ruleManager,
      int contextRuleId, {
      required List<String> policies,
      required List<int> policyIds,
    }) {
      // Build a unique synthetic ScVal as the rule key.
      final scVal = XdrSCVal.forU32(contextRuleId);
      ruleManager.contextRulesById = <int, XdrSCVal>{contextRuleId: scVal};
      ruleManager.parsedContextRules = <XdrSCVal, OZParsedContextRule>{
        scVal: OZParsedContextRule(
          id: contextRuleId,
          contextType: const OZContextRuleTypeDefault(),
          name: 'rule-$contextRuleId',
          signers: const <OZSmartAccountSigner>[],
          signerIds: const <int>[],
          policies: policies,
          policyIds: policyIds,
        ),
      };
    }

    test(
      'policy not in rule list throws SmartAccountValidationException',
      () async {
        final h = _buildKit();
        _seedContextRule(
          h.ruleManager,
          1,
          policies: <String>[_policyContractB],
          policyIds: <int>[42],
        );
        await expectLater(
          () => OZPolicyManager(h.kit).removePolicyByAddress(
            contextRuleId: 1,
            policyAddress: _policyContractA,
          ),
          throwsA(isA<SmartAccountValidationException>()),
        );
      },
    );

    test('invalid address throws SmartAccountInvalidAddress', () async {
      final h = _buildKit();
      await expectLater(
        () => OZPolicyManager(h.kit).removePolicyByAddress(
          contextRuleId: 1,
          policyAddress: 'not-a-c-address',
        ),
        throwsA(isA<SmartAccountInvalidAddress>()),
      );
    });

    test('resolves matching policy address to its on-chain ID and '
        'delegates to ID-based removePolicy', () async {
      final h = _buildKit();
      _seedContextRule(
        h.ruleManager,
        7,
        policies: <String>[_policyContractB, _policyContractA],
        policyIds: <int>[100, 200],
      );

      await OZPolicyManager(h.kit).removePolicyByAddress(
        contextRuleId: 7,
        policyAddress: _policyContractA,
      );

      final call = h.recordingOps.submitCalls.single;
      expect(call.mutationIntent, equals(OZMutationIntent.admin));
      final decoded = _decodeInvoke(call.hostFunction);
      expect(decoded.fn, equals('remove_policy'));
      expect(decoded.args[0].u32!.uint32, equals(7));
      // Index 1 -> policy id 200.
      expect(decoded.args[1].u32!.uint32, equals(200));
    });

    test(
      'bounds-check throws when policies / policyIds lengths disagree',
      () async {
        final h = _buildKit();
        _seedContextRule(
          h.ruleManager,
          2,
          policies: <String>[_policyContractA, _policyContractB],
          policyIds: <int>[1], // intentionally too short
        );
        await expectLater(
          () => OZPolicyManager(h.kit).removePolicyByAddress(
            contextRuleId: 2,
            policyAddress: _policyContractB,
          ),
          throwsA(isA<SmartAccountValidationException>()),
        );
      },
    );

    test(
      'delegates to ID-based remove (verified via routed call shape)',
      () async {
        final h = _buildKit();
        _seedContextRule(
          h.ruleManager,
          3,
          policies: <String>[_policyContractA],
          policyIds: <int>[55],
        );

        await OZPolicyManager(h.kit).removePolicyByAddress(
          contextRuleId: 3,
          policyAddress: _policyContractA,
        );

        // Single submit with remove_policy invocation, args[0]==3 args[1]==55.
        final call = h.recordingOps.submitCalls.single;
        expect(call.mutationIntent, equals(OZMutationIntent.admin));
        final decoded = _decodeInvoke(call.hostFunction);
        expect(decoded.fn, equals('remove_policy'));
        expect(decoded.args[0].u32!.uint32, equals(3));
        expect(decoded.args[1].u32!.uint32, equals(55));
      },
    );

    test(
      'empty policies list throws not-found SmartAccountValidationException',
      () async {
        final h = _buildKit();
        _seedContextRule(
          h.ruleManager,
          9,
          policies: const <String>[],
          policyIds: const <int>[],
        );
        await expectLater(
          () => OZPolicyManager(h.kit).removePolicyByAddress(
            contextRuleId: 9,
            policyAddress: _policyContractA,
          ),
          throwsA(isA<SmartAccountValidationException>()),
        );
      },
    );
  });

  // The byte-equivalence assertions for the policy-install ScVal map shape
  // live in `oz_policy_install_params_test.dart`. The cases below cover the
  // sort/encode surface from the policy-manager side so the coverage is
  // self-contained and readable.
  group('sortMapByKeyXdr / scValToXdrBytes', () {
    test('sortMapByKeyXdr: empty input returns empty list', () {
      final sorted = OZPolicyManager.sortMapByKeyXdr(const <XdrSCMapEntry>[]);
      expect(sorted, isEmpty);
    });

    test('sortMapByKeyXdr: single entry returned unchanged', () {
      final entry = XdrSCMapEntry(
        XdrSCVal.forSymbol('only'),
        XdrSCVal.forU32(1),
      );
      final sorted = OZPolicyManager.sortMapByKeyXdr(<XdrSCMapEntry>[entry]);
      expect(sorted, hasLength(1));
      expect(sorted.first.key.sym, equals('only'));
      expect(sorted.first.val.u32!.uint32, equals(1));
    });

    test('sortMapByKeyXdr: multi-entry sorted in host key order', () {
      // Symbol keys sort by content, byte for byte, with length only a
      // tiebreaker on a common prefix — not by the length-major XDR
      // encoding. So "mu" (length 2) sorts between "alpha" and "zeta" on
      // its first byte, despite being the shortest.
      final entries = <XdrSCMapEntry>[
        XdrSCMapEntry(XdrSCVal.forSymbol('zeta'), XdrSCVal.forU32(3)),
        XdrSCMapEntry(XdrSCVal.forSymbol('alpha'), XdrSCVal.forU32(1)),
        XdrSCMapEntry(XdrSCVal.forSymbol('mu'), XdrSCVal.forU32(2)),
      ];
      final sorted = OZPolicyManager.sortMapByKeyXdr(entries);
      expect(sorted.map((e) => e.key.sym).toList(), <String>[
        'alpha',
        'mu',
        'zeta',
      ]);
    });

    test('sortMapByKeyXdr: values are preserved alongside keys', () {
      final e1 = XdrSCMapEntry(XdrSCVal.forSymbol('b'), XdrSCVal.forU32(2));
      final e2 = XdrSCMapEntry(XdrSCVal.forSymbol('a'), XdrSCVal.forU32(1));
      final sorted = OZPolicyManager.sortMapByKeyXdr(<XdrSCMapEntry>[e1, e2]);
      // Keys must match values from the same entry.
      for (final entry in sorted) {
        if (entry.key.sym == 'a') {
          expect(entry.val.u32!.uint32, equals(1));
        } else if (entry.key.sym == 'b') {
          expect(entry.val.u32!.uint32, equals(2));
        }
      }
    });

    test('SimpleThresholdParams_hashCode', () {
      final a = OZSimpleThresholdPolicyParams(threshold: 2);
      final b = OZSimpleThresholdPolicyParams(threshold: 2);
      expect(a.hashCode, equals(b.hashCode));
      expect(a, equals(b));
    });

    test('WeightedThresholdParams_equalityAndHashCode', () {
      final signer = OZDelegatedSigner(
        'GAAZI4TCR3TY5OJHCTJC2A4QSY6CJWJH5IAJTGKIN2ER7LBNVKOCCWN7',
      );
      final a = OZWeightedThresholdPolicyParams(
        signerWeights: <OZSmartAccountSigner, int>{signer: 1},
        threshold: 1,
      );
      final b = OZWeightedThresholdPolicyParams(
        signerWeights: <OZSmartAccountSigner, int>{signer: 1},
        threshold: 1,
      );
      final c = OZWeightedThresholdPolicyParams(
        signerWeights: <OZSmartAccountSigner, int>{signer: 2},
        threshold: 1,
      );
      expect(a, equals(b));
      expect(a.hashCode, equals(b.hashCode));
      expect(a == c, isFalse);
      expect(a == 'not-params', isFalse);
    });

    test('SpendingLimitParams_hashCode', () {
      final a = OZSpendingLimitPolicyParams(
        spendingLimit: BigInt.from(1000000),
        periodLedgers: 100,
      );
      final b = OZSpendingLimitPolicyParams(
        spendingLimit: BigInt.from(1000000),
        periodLedgers: 100,
      );
      expect(a.hashCode, equals(b.hashCode));
      expect(a, equals(b));
    });

    test('scValToXdrBytes: round-trip yields decodable XDR', () {
      const value = 0x0123BABE;
      final scVal = XdrSCVal.forU32(value);
      final bytes = OZPolicyManager.scValToXdrBytes(scVal);
      expect(bytes, isNotEmpty);
      // Decode back via the SDK XDR machinery.
      final stream = XdrDataInputStream(Uint8List.fromList(bytes));
      final decoded = XdrSCVal.decode(stream);
      expect(decoded.discriminant, equals(XdrSCValType.SCV_U32));
      expect(decoded.u32!.uint32, equals(value));
    });
  });
}

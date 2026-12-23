// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/src/smartaccount/oz/oz_wallet_provenance.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import 'oz_pipeline_fixtures.dart';

const String _wallet =
    'CA2LVQXQLGPWHV2QO5ENVAGWM2TYICRMWXW4UXBPVKV26WLKU2V3UTH5';
final Uint8List _challenge = Uint8List.fromList(List.filled(32, 7));
final Uint8List _credentialId = Uint8List.fromList([1, 2, 3]);
final OZWebAuthnSignature _signature = OZWebAuthnSignature(
  authenticatorData: Uint8List(37),
  clientData: Uint8List.fromList([123, 125]),
  signature: Uint8List(64)..[63] = 1,
);

/// Verifies the fixed assertion against a verifier simulated by [answer].
Future<void> _verify(MockSorobanServer rpc, Object answer) {
  rpc.simulateResponses.add(answer);
  return OZWalletProvenance(
    FakePipelineKit(sorobanServer: rpc),
  ).verifyAssertion(
    contractId: _wallet,
    challenge: _challenge,
    publicKey: p256GeneratorPublicKey(),
    credentialId: _credentialId,
    signature: _signature,
  );
}

void main() {
  test(
    'a verifier that returns true passes, called with the assertion',
    () async {
      final rpc = MockSorobanServer();
      await _verify(rpc, simulationReturning(XdrSCVal.forBool(true)));

      final operation =
          rpc.simulateCalls.single.transaction.operations.single
              as InvokeHostFunctionOperation;
      final call = operation.function.toXdr().invokeContract!;
      expect(call.contractAddress.toStrKey(), fakeKitVerifier);
      expect(call.functionName, 'verify');
      expect(call.args.map((a) => a.bytes!.sCBytes).toList(), [
        _challenge,
        [...p256GeneratorPublicKey(), ..._credentialId],
        _signature.toAuthPayloadBytes(),
      ]);
    },
  );

  test('a refusal by the verifier gives ownership with its error', () async {
    final refusals = <String, SimulateTransactionResponse>{
      'false': simulationReturning(XdrSCVal.forBool(false)),
      'contract error': simulationFailing('HostError: Error(Contract, #3117)'),
      'signature check': simulationFailing(
        'HostError: Error(Crypto, InvalidInput)',
      ),
    };
    for (final entry in refusals.entries) {
      await expectLater(
        _verify(MockSorobanServer(), entry.value),
        throwsA(
          isA<SmartAccountWalletOwnershipUnverified>()
              .having((e) => e.contractId, 'contractId', _wallet)
              .having(
                (e) => e.message,
                'message',
                contains(entry.value.resultError ?? 'returned false'),
              ),
        ),
        reason: entry.key,
      );
    }
  });

  test('other simulation failures throw and refuse nothing', () async {
    final failures = <String, SimulateTransactionResponse>{
      'WasmVm': simulationFailing('HostError: Error(WasmVm, InvalidAction)'),
      'Value': simulationFailing('HostError: Error(Value, UnexpectedType)'),
      'not a boolean': simulationReturning(XdrSCVal.forU32(1)),
      'restore preamble': simulationReturning(XdrSCVal.forBool(true))
        ..restorePreamble = RestorePreamble(
          XdrSorobanTransactionData(
            XdrSorobanTransactionDataExt(0),
            XdrSorobanResources(
              XdrLedgerFootprint([], []),
              XdrUint32(0),
              XdrUint32(0),
              XdrUint32(0),
            ),
            XdrInt64(BigInt.zero),
          ),
          100,
        ),
      'RPC error': SimulateTransactionResponse(<String, dynamic>{})
        ..error = SorobanRpcErrorResponse.fromJson({
          'error': {'code': -32600, 'message': 'invalid request'},
        }),
    };
    for (final entry in failures.entries) {
      await expectLater(
        _verify(MockSorobanServer(), entry.value),
        throwsA(isA<SmartAccountTransactionSimulationFailed>()),
        reason: entry.key,
      );
    }
  });

  test('a failed request throws unchanged', () async {
    final failure = Exception('connection reset');
    await expectLater(
      _verify(MockSorobanServer(), failure),
      throwsA(same(failure)),
    );
  });
}

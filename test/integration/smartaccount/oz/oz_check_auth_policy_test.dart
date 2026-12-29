// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

@Timeout(Duration(minutes: 5))
library;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../../soroban_test_support.dart';
import 'oz_testnet_support.dart';

final _server = SorobanServer(testnetRpcUrl);

/// The testnet RPC, keeping the answers to simulations and counting what is
/// sent.
class _RecordingRpc extends SorobanServer {
  _RecordingRpc() : super(testnetRpcUrl);

  final simulations =
      <({String function, SimulateTransactionResponse answer})>[];
  int sentTransactions = 0;

  /// The answers that report an error.
  List<SimulateTransactionResponse> get refusals => [
    for (final (function: _, :answer) in simulations)
      if (answer.resultError != null) answer,
  ];

  @override
  Future<SimulateTransactionResponse> simulateTransaction(
    SimulateTransactionRequest request,
  ) async {
    final answer = await super.simulateTransaction(request);
    final operation =
        request.transaction.operations.single as InvokeHostFunctionOperation;
    final call = operation.function as InvokeContractHostFunction;
    simulations.add((function: call.functionName, answer: answer));
    return answer;
  }

  @override
  Future<SendTransactionResponse> sendTransaction(Transaction transaction) {
    sentTransactions++;
    return super.sendTransaction(transaction);
  }
}

void main() {
  // The recording simulation does not run __check_auth. In the enforcing one
  // the wallet authenticates the one signer, and the policy counts it against
  // its threshold of 2. The host reports Error(Auth, InvalidAction), and only
  // the diagnostic events hold the code of the policy.
  test('a policy that refuses inside __check_auth is reported with its own '
      'error', () async {
    final policy = build070.thresholdPolicy;
    final deployer = await fundedKeyPair(_server);
    final signer = await fundedKeyPair(_server);
    final walletId = await deployWallet(
      _server,
      build070,
      source: deployer,
      signers: [
        OZDelegatedSigner(signer.accountId),
        OZDelegatedSigner(KeyPair.random().accountId),
      ],
      policies: {policy: const OZSimpleThresholdPolicyParams(threshold: 2)},
    );

    final rpc = _RecordingRpc();
    final config = testnetConfig(
      build070,
      deployer: deployer,
      sorobanServer: rpc,
    );
    await withKit(config, (kit) async {
      await kit.walletOperations.connectToContract(walletId);
      await kit.externalSigners.addFromSecret(signer.secretSeed);
      await expectLater(
        kit.contextRuleManager.updateName(
          id: 0,
          name: 'Renamed',
          selectedSigners: [OZSelectedSignerWallet(signer.accountId)],
        ),
        throwsA(
          isA<SmartAccountTransactionSimulationFailed>()
              .having(
                (e) => e.message,
                'message',
                allOf(
                  startsWith(
                    'Transaction simulation failed: Re-simulation error: '
                    'HostError: Error(Auth, InvalidAction)',
                  ),
                  endsWith(
                    ' (contract error in diagnostic events: '
                    'Error(Contract, #3202), contract $policy)',
                  ),
                ),
              )
              .having(
                (e) => e.reportedContractError,
                'reportedContractError',
                isA<ReportedContractError>()
                    .having((error) => error.code, 'code', 3202)
                    .having(
                      (error) => error.provenance,
                      'provenance',
                      ContractErrorProvenance.diagnosticEvents,
                    )
                    .having((error) => error.contractId, 'contractId', policy),
              )
              .having(
                OZContractErrorCodes.decodeFromSimulationException,
                'decoded error',
                const OZContractError(
                  3202,
                  'SimpleThresholdError',
                  'NotAllowed',
                ),
              )
              .having(
                (e) => listEquals(
                  e.diagnosticEventsXdr,
                  rpc.refusals.single.events,
                ),
                'has the events of the refused simulation',
                isTrue,
              ),
        ),
      );
    });

    // The kit also simulates to read the rules of the wallet.
    final renamings = [
      for (final (:function, :answer) in rpc.simulations)
        if (function == 'update_context_rule_name') answer,
    ];
    expect(renamings, hasLength(2));
    final enforcing = renamings.last;
    expect(rpc.refusals, [same(enforcing)]);
    expect(enforcing.events, isNotEmpty);
    expect(rpc.sentTransactions, 0);
  });
}

// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

/// Creating wallets with policies on testnet: the constructor of the wallet
/// installs them on the Default rule.
///
/// The deployer signs the deployment, so no test asks the passkey for a
/// signature.
@Timeout(Duration(minutes: 5))
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../../soroban_test_support.dart';
import 'oz_testnet_support.dart';

final _server = SorobanServer(testnetRpcUrl);

/// A policy for which [threshold] signers of the rule have to sign.
Map<String, OZPolicyInstallParams> _thresholdPolicy(int threshold) => {
  build070.thresholdPolicy: OZSimpleThresholdPolicyParams(threshold: threshold),
};

/// Runs [body] with a kit that has a new account as its deployer and accepts
/// wallets with [policies], and checks that no passkey signature was asked
/// for.
Future<void> _withDeployingKit(
  Future<void> Function(OZSmartAccountKit kit) body, {
  Map<String, OZPolicyInstallParams> policies = const {},
}) async {
  final provider = SoftwareP256WebAuthnProvider();
  final config = testnetConfig(
    build070,
    deployer: await fundedKeyPair(_server),
    webauthnProvider: provider,
    acceptedPolicySets: [policies],
  );
  await withKit(config, body);
  expect(provider.authenticateCalls, 0);
}

void main() {
  test('a kit connects to a wallet with the deployment of its pending '
      'credential', () async {
    await _withDeployingKit((kit) async {
      final created = await kit.walletOperations.createWallet(
        autoSubmit: false,
      );
      expect(kit.isConnected, isFalse);

      final deployed = await kit.walletOperations.deployPendingCredential(
        credentialId: created.credentialId,
      );
      await confirmedTransaction(_server, deployed.transactionHash!);
      expect(deployed.contractId, created.contractId);
      expect(kit.isConnected, isTrue);
      expect(kit.contractId, created.contractId);
      expectApproved(
        await kit.credentialManager.getCredential(created.credentialId),
        created,
        build070,
      );
    });
  });

  test(
    'a new wallet carries its threshold policy on the Default rule',
    () async {
      final policies = _thresholdPolicy(1);
      await _withDeployingKit(policies: policies, (kit) async {
        final created = await kit.walletOperations.createWallet(
          autoSubmit: true,
          policies: policies,
        );
        expectApproved(
          await kit.credentialManager.getCredential(created.credentialId),
          created,
          build070,
        );
        await confirmedTransaction(_server, created.transactionHash!);

        final rules = await kit.contextRuleManager.listContextRules();
        final defaultRule = rules.singleWhere((rule) => rule.id == 0);
        expect(defaultRule.policies, [build070.thresholdPolicy]);
      });
    },
  );

  // The passkey is the only signer of a new wallet. The app accepts the
  // policy, so the policy contract decides in the simulation.
  test('the policy refuses a threshold above the number of signers', () async {
    final policies = _thresholdPolicy(2);
    await _withDeployingKit(policies: policies, (kit) async {
      await expectLater(
        kit.walletOperations.createWallet(
          autoSubmit: false,
          policies: policies,
        ),
        throwsSimulationFailure(
          const OZContractError(
            3201,
            'SimpleThresholdError',
            'InvalidThreshold',
          ),
        ),
      );
    });
  });
}

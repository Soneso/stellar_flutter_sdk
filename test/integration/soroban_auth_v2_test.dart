// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

// Integration test for the Protocol 27 (CAP-71) ADDRESS_V2 credential arm.
//
// The test requires a testnet running Protocol 27 with a stellar-rpc that
// honors useUpgradedAuth (v27.1.0+), and a deployed Soroban auth contract.
//
// Simulation with useUpgradedAuth set returns ADDRESS_V2 credential entries;
// the test asserts that the server returned the V2 arm before it signs the
// address-bound preimage.

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';
import '../tests_util.dart';

void main() {
  const testOn = 'testnet';
  final network = testOn == 'testnet' ? Network.TESTNET : Network.FUTURENET;
  final rpcUrl = testOn == 'testnet'
      ? 'https://soroban-testnet.stellar.org'
      : 'https://rpc-futurenet.stellar.org';
  final sorobanServer = SorobanServer(rpcUrl);
  sorobanServer.enableLogging = true;
  final sdk = testOn == 'testnet' ? StellarSDK.TESTNET : StellarSDK.FUTURENET;

  const authContractPath = 'test/wasm/soroban_auth_contract.wasm';

  // ---------------------------------------------------------------------------
  // Shared helpers
  // ---------------------------------------------------------------------------

  Future<void> fundAccount(String accountId) async {
    try {
      await sdk.accounts.account(accountId);
    } catch (_) {
      await fundTestAccountAndAwaitVisibility(
        accountId,
        rpc: sorobanServer,
        horizon: sdk,
        useFuturenet: testOn != 'testnet',
      );
    }
  }

  /// Installs and deploys the auth contract via the high-level client; returns contractId.
  Future<String> deployAuthContract(KeyPair submitterKp) async {
    final Uint8List wasmBytes = await loadContractCode(authContractPath);
    final wasmHash = await SorobanClient.install(
      installRequest: InstallRequest(
        wasmBytes: wasmBytes,
        sourceAccountKeyPair: submitterKp,
        network: network,
        rpcUrl: rpcUrl,
        server: sorobanServer,
      ),
    );
    final client = await SorobanClient.deploy(
      deployRequest: DeployRequest(
        sourceAccountKeyPair: submitterKp,
        network: network,
        rpcUrl: rpcUrl,
        wasmHash: wasmHash,
        server: sorobanServer,
      ),
    );
    return client.getContractId();
  }

  /// Hard-asserts that simulation returned at least one ADDRESS_V2 auth entry
  /// for [signerAccountId] — proving the useUpgradedAuth flag was sent on the
  /// wire and honored by the server (requires stellar-rpc v27.1.0+).
  void assertSimulationReturnedAddressV2(
    AssembledTransaction assembled,
    String signerAccountId,
  ) {
    final tx = assembled.tx;
    assert(tx != null, 'Expected an assembled transaction');
    final ops = tx!.operations;
    assert(
      ops.isNotEmpty && ops.first is InvokeHostFunctionOperation,
      'Expected an InvokeHostFunctionOperation',
    );
    final authEntries = (ops.first as InvokeHostFunctionOperation).auth;
    final hasV2 = authEntries.any(
      (e) =>
          e.credentials.arm ==
              XdrSorobanCredentialsType.SOROBAN_CREDENTIALS_ADDRESS_V2 &&
          e.credentials.addressV2Credentials?.address.accountId ==
              signerAccountId,
    );
    assert(
      hasV2,
      'Simulation must return an ADDRESS_V2 auth entry for the invoker when '
      'useUpgradedAuth is set (requires stellar-rpc v27.1.0+)',
    );
  }

  // ---------------------------------------------------------------------------
  // Tests
  // ---------------------------------------------------------------------------

  // The required signer (the invoker) differs from the transaction source, so
  // simulation with useUpgradedAuth returns an ADDRESS_V2 auth entry for the
  // invoker, which is then signed with the address-bound preimage and submitted.
  test('ADDRESS_V2 arm round-trip: build, sign, submit', () async {
    final sourceKp = KeyPair.random();
    final invokerKp = KeyPair.random();
    await fundAccount(sourceKp.accountId);
    await fundAccount(invokerKp.accountId);

    final contractId = await deployAuthContract(sourceKp);

    final clientOptions = ClientOptions(
      sourceAccountKeyPair: sourceKp,
      contractId: contractId,
      network: network,
      rpcUrl: rpcUrl,
      server: sorobanServer,
      enableServerLogging: true,
    );
    final assembled = await AssembledTransaction.build(
      options: AssembledTransactionOptions(
        clientOptions: clientOptions,
        // useUpgradedAuth requests ADDRESS_V2 credential entries; stellar-rpc
        // v27.1.0+ honors the flag in recording mode.
        methodOptions: MethodOptions(useUpgradedAuth: true),
        method: 'increment',
        arguments: [
          Address.forAccountId(invokerKp.accountId).toXdrSCVal(),
          XdrSCVal.forU32(42),
        ],
      ),
    );

    // The invoker differs from the source, so simulation must return the
    // invoker's entry with the ADDRESS_V2 arm already set — this proves the
    // flag was sent on the wire and honored by the server.
    assertSimulationReturnedAddressV2(assembled, invokerKp.accountId);

    final needsSigning = assembled.needsNonInvokerSigningBy();
    assert(
      needsSigning.isNotEmpty,
      'The invoker must be required to sign the ADDRESS_V2 auth entry',
    );
    await assembled.signAuthEntries(signerKeyPair: invokerKp);

    assembled.sign();
    final response = await assembled.send();
    assert(
      response.status == GetTransactionResponse.STATUS_SUCCESS,
      'Expected SUCCESS, got ${response.status}',
    );
  }, timeout: const Timeout(Duration(minutes: 5)));
}

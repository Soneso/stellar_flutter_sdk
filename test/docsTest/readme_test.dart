@Timeout(Duration(minutes: 5))
import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../integration/horizon_test_support.dart';
import '../tests_util.dart';

final _sdk = StellarSDK.TESTNET;

void main() {
  // README.md, "Send a payment"
  test('sends a payment', () async {
    final (senderKeyPair, receiverKeyPair) = await twoFundedKeyPairs(_sdk);
    final receiverId = receiverKeyPair.accountId;
    final senderAccount = await _sdk.accounts.account(senderKeyPair.accountId);

    final transaction = TransactionBuilder(senderAccount)
        .addOperation(
          PaymentOperationBuilder(receiverId, Asset.NATIVE, '100').build(),
        )
        .build();
    transaction.sign(senderKeyPair, Network.TESTNET);
    final response = await _sdk.submitTransaction(transaction);

    expect(response.success, isTrue);
    final receiver = await readIngested(
      () => _sdk.accounts.account(receiverId),
      ledgerOf: (account) => account.lastModifiedLedger,
      atLeast: response.ledger!,
    );
    expect(balanceOf(receiver, Asset.NATIVE)!.balance, '10100.0000000');
  });

  // README.md, "Trust an asset"
  test('trusts an asset without a limit', () async {
    final (accountKeyPair, issuerKeyPair) = await twoFundedKeyPairs(_sdk);
    final accountId = accountKeyPair.accountId;
    final account = await _sdk.accounts.account(accountId);

    final usdc = Asset.createNonNativeAsset('USDC', issuerKeyPair.accountId);
    final transaction = TransactionBuilder(account)
        .addOperation(
          ChangeTrustOperationBuilder(
            usdc,
            ChangeTrustOperationBuilder.MAX_LIMIT,
          ).build(),
        )
        .build();
    transaction.sign(accountKeyPair, Network.TESTNET);
    final response = await _sdk.submitTransaction(transaction);

    expect(response.success, isTrue);
    final trustingAccount = await readIngested(
      () => _sdk.accounts.account(accountId),
      ledgerOf: (account) => account.lastModifiedLedger,
      atLeast: response.ledger!,
    );
    final trustline = balanceOf(trustingAccount, usdc)!;
    expect(trustline.balance, '0.0000000');
    // The largest amount of the network, 2^63 - 1 stroops.
    expect(trustline.limit, '922337203685.4775807');
  });

  // README.md, "Call a smart contract"
  // documentation/sdk-usage.md, "Quick Example"
  test('deploys a contract and calls its method', () async {
    const rpcUrl = 'https://soroban-testnet.stellar.org';
    final server = SorobanServer(rpcUrl);
    final keyPair = KeyPair.random();
    await fundTestAccountAndAwaitVisibility(keyPair.accountId, rpc: server);

    final wasmHash = await SorobanClient.install(
      installRequest: InstallRequest(
        wasmBytes: await loadContractCode(
          'test/wasm/soroban_hello_world_contract.wasm',
        ),
        rpcUrl: rpcUrl,
        network: Network.TESTNET,
        sourceAccountKeyPair: keyPair,
        server: server,
      ),
    );
    final deployed = await SorobanClient.deploy(
      deployRequest: DeployRequest(
        rpcUrl: rpcUrl,
        network: Network.TESTNET,
        sourceAccountKeyPair: keyPair,
        wasmHash: wasmHash,
        server: server,
      ),
    );
    final client = await SorobanClient.forClientOptions(
      options: ClientOptions(
        sourceAccountKeyPair: keyPair,
        contractId: deployed.getContractId(),
        network: Network.TESTNET,
        rpcUrl: rpcUrl,
        server: server,
      ),
    );
    final result = await client.invokeMethod(
      name: 'hello',
      args: [XdrSCVal.forSymbol('World')],
    );

    expect(result.vec?.map((value) => value.sym), ['Hello', 'World']);
  });
}

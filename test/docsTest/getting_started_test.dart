@Timeout(Duration(minutes: 3))
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../integration/horizon_test_support.dart';
import '../tests_util.dart';

final _sdk = StellarSDK.TESTNET;

/// Matches a request that Horizon refuses with [status], in the code of the
/// error as well as in its body.
Matcher _throwsHorizonError(int status) => throwsA(
  isA<ErrorResponse>()
      .having((error) => error.code, 'code', status)
      .having(
        (error) => (jsonDecode(error.body) as Map)['status'],
        'status in the body',
        status,
      ),
);

void main() {
  // documentation/getting-started.md, "Create Account on Public Network"
  // documentation/sdk-usage.md, "Create Account"
  test('creates an account with a starting balance', () async {
    final sourceKeyPair = KeyPair.random();
    await fundTestAccountAndAwaitVisibility(
      sourceKeyPair.accountId,
      horizon: _sdk,
    );
    final newKeyPair = KeyPair.random();

    final sourceAccount = await _sdk.accounts.account(sourceKeyPair.accountId);
    final createOp = CreateAccountOperationBuilder(
      newKeyPair.accountId,
      '10',
    ).build();
    final transaction = TransactionBuilder(
      sourceAccount,
    ).addOperation(createOp).build();
    transaction.sign(sourceKeyPair, Network.TESTNET);
    final response = await _sdk.submitTransaction(transaction);

    expect(response.success, isTrue);
    final newAccount = await readIngested(
      () => _sdk.accounts.account(newKeyPair.accountId),
    );
    expect(balanceOf(newAccount, Asset.NATIVE)!.balance, '10.0000000');
  });

  // documentation/getting-started.md, "Complete Payment Example",
  // "Building Operations", "Signing and Submitting", "Query Account Data"
  test('sends payments and queries the account of the sender', () async {
    final (senderKeyPair, receiverKeyPair) = await twoFundedKeyPairs(_sdk);
    final accountId = senderKeyPair.accountId;
    final destination = receiverKeyPair.accountId;
    final senderAccount = await _sdk.accounts.account(accountId);
    final sequenceNumberBefore = senderAccount.sequenceNumber;

    final coffeeOp = PaymentOperationBuilder(
      destination,
      Asset.NATIVE,
      '100',
    ).build();
    final coffeeTransaction = TransactionBuilder(
      senderAccount,
    ).addOperation(coffeeOp).addMemo(Memo.text('Coffee payment')).build();
    coffeeTransaction.sign(senderKeyPair, Network.TESTNET);
    final coffeeResponse = await _sdk.submitTransaction(coffeeTransaction);
    expect(coffeeResponse.success, isTrue);

    final paymentOp = PaymentOperationBuilder(
      destination,
      Asset.NATIVE,
      '100.50',
    ).build();
    final trustOp = ChangeTrustOperationBuilder(
      Asset.createNonNativeAsset('USD', destination),
      ChangeTrustOperationBuilder.MAX_LIMIT,
    ).build();
    final transaction = TransactionBuilder(
      senderAccount,
    ).addOperation(trustOp).addOperation(paymentOp).build();
    transaction.sign(senderKeyPair, Network.TESTNET);
    final response = await _sdk.submitTransaction(transaction);
    expect(response.success, isTrue);

    final account = await readIngested(
      () => _sdk.accounts.account(accountId),
      ledgerOf: (account) => account.lastModifiedLedger,
      atLeast: response.ledger!,
    );
    expect(account.sequenceNumber, sequenceNumberBefore + BigInt.two);
    // 10000 XLM of Friendbot without both payments and the fee of 100 stroops
    // for each of the three operations.
    expect(
      account.balances.map((balance) => (balance.assetCode, balance.balance)),
      unorderedEquals([(null, '9799.4999700'), ('USD', '0.0000000')]),
    );
    expect(account.signers.map((signer) => (signer.key, signer.weight)), [
      (accountId, 1),
    ]);

    final coffee = await _sdk.transactions.transaction(coffeeResponse.hash!);
    expect((coffee.memo as MemoText).text, 'Coffee payment');
    for (final (hash, amount) in [
      (coffeeResponse.hash!, '100.0000000'),
      (response.hash!, '100.5000000'),
    ]) {
      final payments = await _sdk.payments.forTransaction(hash).execute();
      final payment = payments.records.single as PaymentOperationResponse;
      expect((payment.amount, payment.to), (amount, destination));
    }
  });

  // documentation/getting-started.md, "Health Check", "Latest Ledger Info"
  // documentation/sdk-usage.md, "Soroban RPC Server"
  test('asks the RPC server for its health and latest ledger', () async {
    final server = SorobanServer('https://soroban-testnet.stellar.org');

    final health = await server.getHealth();
    expect(health.status, GetHealthResponse.HEALTHY);
    expect(health.oldestLedger, greaterThan(0));
    expect(health.latestLedger, greaterThan(health.oldestLedger!));

    final ledger = await server.getLatestLedger();
    final network = await server.getNetwork();
    expect(ledger.sequence, greaterThan(health.oldestLedger!));
    expect(ledger.protocolVersion, network.protocolVersion);
  });

  // documentation/getting-started.md, "Horizon Request Errors",
  // "Transaction Failures"
  // documentation/sdk-usage.md, "Horizon HTTP Errors",
  // "Handling Submission Errors"
  test('reports refused requests and failed transactions', () async {
    await expectLater(
      _sdk.accounts.account('GINVALIDACCOUNTID'),
      _throwsHorizonError(400),
    );
    await expectLater(
      _sdk.accounts.account(KeyPair.random().accountId),
      _throwsHorizonError(404),
    );

    final (senderKeyPair, receiverKeyPair) = await twoFundedKeyPairs(_sdk);
    // Friendbot starts an account with 10000 XLM.
    final transaction =
        TransactionBuilder(await _sdk.accounts.account(senderKeyPair.accountId))
            .addOperation(
              PaymentOperationBuilder(
                receiverKeyPair.accountId,
                Asset.NATIVE,
                '10001',
              ).build(),
            )
            .build();
    transaction.sign(senderKeyPair, Network.TESTNET);
    final response = await _sdk.submitTransaction(transaction);

    expect(response.success, isFalse);
    final resultCodes = response.extras?.resultCodes;
    expect(resultCodes?.transactionResultCode, 'tx_failed');
    expect(resultCodes?.operationsResultCodes, ['op_underfunded']);
  });
}

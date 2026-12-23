@Timeout(const Duration(seconds: 400))
import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../tests_util.dart';

void main() {
  String testOn = 'testnet'; //'futurenet';
  StellarSDK sdk = testOn == 'testnet'
      ? StellarSDK.TESTNET
      : StellarSDK.FUTURENET;
  Network network = testOn == 'testnet' ? Network.TESTNET : Network.FUTURENET;

  /// Polls Horizon until it serves the transaction with [hash]. A 404 means the
  /// transaction is not ingested yet; every other error is rethrown.
  Future<TransactionResponse> awaitTransaction(String hash) async {
    const timeout = Duration(seconds: 60);
    final deadline = DateTime.now().add(timeout);
    while (true) {
      try {
        return await sdk.transactions.transaction(hash);
      } on ErrorResponse catch (e) {
        if (e.code != 404) rethrow;
      }
      if (DateTime.now().isAfter(deadline)) {
        fail(
          'Transaction $hash is not on Horizon after ${timeout.inSeconds} seconds',
        );
      }
      await Future.delayed(const Duration(seconds: 1));
    }
  }

  test('test submit async success', () async {
    KeyPair keyPair = KeyPair.random();
    String accountId = keyPair.accountId;

    await fundTestAccountAndAwaitVisibility(
      accountId,
      horizon: sdk,
      useFuturenet: testOn != 'testnet',
    );

    var account = await sdk.accounts.account(accountId);
    BigInt startSequence = account.sequenceNumber;

    var bumpSequenceOperation = BumpSequenceOperationBuilder(
      startSequence + BigInt.from(10),
    ).build();

    var transaction = TransactionBuilder(
      account,
    ).addOperation(bumpSequenceOperation).build();

    transaction.sign(keyPair, network);

    SubmitAsyncTransactionResponse response = await sdk.submitAsyncTransaction(
      transaction,
    );
    assert(SubmitAsyncTransactionResponse.txStatusPending == response.txStatus);
    assert(201 == response.httpStatusCode);

    // check if the transaction was successful
    var transactionResponse = await awaitTransaction(response.hash);
    assert(transactionResponse.successful);
  });

  test('test submit async malformed', () async {
    KeyPair keyPair = KeyPair.random();
    String accountId = keyPair.accountId;

    await fundTestAccountAndAwaitVisibility(
      accountId,
      horizon: sdk,
      useFuturenet: testOn != 'testnet',
    );

    var account = await sdk.accounts.account(accountId);
    BigInt startSequence = account.sequenceNumber;

    var bumpSequenceOperation = BumpSequenceOperationBuilder(
      startSequence + BigInt.from(10),
    ).build();

    var transaction = TransactionBuilder(
      account,
    ).addOperation(bumpSequenceOperation).build();

    transaction.sign(keyPair, network);

    var envelopeXdrBase64 = transaction.toEnvelopeXdrBase64();
    envelopeXdrBase64 = envelopeXdrBase64.substring(
      0,
      envelopeXdrBase64.length - 10,
    );

    bool thrown = false;
    try {
      await sdk.submitAsyncTransactionEnvelopeXdrBase64(envelopeXdrBase64);
    } catch (e) {
      assert(e is SubmitAsyncTransactionProblem);
      var problem = e as SubmitAsyncTransactionProblem;
      assert(400 == problem.status);
      thrown = true;
    }
    assert(thrown);
  });

  test('test submit async error', () async {
    KeyPair keyPair = KeyPair.random();
    String accountId = keyPair.accountId;

    await fundTestAccountAndAwaitVisibility(
      accountId,
      horizon: sdk,
      useFuturenet: testOn != 'testnet',
    );

    // set invalid sequence number to produce error.
    var account = Account(accountId, BigInt.from(100000000));
    BigInt startSequence = account.sequenceNumber;

    var bumpSequenceOperation = BumpSequenceOperationBuilder(
      startSequence + BigInt.from(10),
    ).build();

    var transaction = TransactionBuilder(
      account,
    ).addOperation(bumpSequenceOperation).build();

    transaction.sign(keyPair, network);

    SubmitAsyncTransactionResponse response = await sdk.submitAsyncTransaction(
      transaction,
    );
    assert(SubmitAsyncTransactionResponse.txStatusError == response.txStatus);
    assert(400 == response.httpStatusCode);
  });
}

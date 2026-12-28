import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../expectations.dart';
import '../mock_horizon.dart';
import '../recording_client.dart';

const memoRequired = {'config.memo_required': '1'};

void main() {
  final senderKeyPair = KeyPair.random();
  final senderId = senderKeyPair.accountId;
  final destinationId = KeyPair.random().accountId;

  late RecordingClient client;
  late StellarSDK sdk;

  setUp(() {
    client = RecordingClient();
    client.answerAccount(senderId);
    client.answerAccount(destinationId, data: memoRequired);
    client.acceptTransactions();
    sdk = StellarSDK(horizonUrl)..httpClient = client;
  });

  /// Loads the sender's account and builds its signed transaction.
  Future<Transaction> buildTransaction(
    List<Operation> operations, {
    Memo? memo,
  }) async {
    final senderAccount = await sdk.accounts.account(senderId);
    final builder = TransactionBuilder(senderAccount);
    operations.forEach(builder.addOperation);
    if (memo != null) {
      builder.addMemo(memo);
    }
    final transaction = builder.build();
    transaction.sign(senderKeyPair, Network.TESTNET);
    return transaction;
  }

  PaymentOperation payment(String destination, String amount) =>
      PaymentOperationBuilder(destination, Asset.NATIVE, amount).build();

  Matcher throwsMemoRequired(String accountId, int operationIndex) => throwsA(
    isA<AccountRequiresMemoException>()
        .having((e) => e.accountId, 'accountId', accountId)
        .having((e) => e.operationIndex, 'operationIndex', operationIndex),
  );

  // documentation/sep/sep-29.md, "Quick Example"
  test('refuses a payment without the memo and submits it with one', () async {
    var transaction = await buildTransaction([payment(destinationId, '100.0')]);
    await expectLater(
      sdk.submitTransaction(transaction),
      throwsMemoRequired(destinationId, 0),
    );
    expect(client.endpoints, [getAccount(senderId), getAccount(destinationId)]);

    client.requests.clear();
    transaction = await buildTransaction([
      payment(destinationId, '100.0'),
    ], memo: MemoText('user-123'));
    final response = await sdk.submitTransaction(transaction);

    expect(response.success, isTrue);
    expect(response.hash, transactionHash);
    expect(client.endpoints, [getAccount(senderId), submitTransaction]);
    final submitted = client.submittedTransactions.single;
    expect((submitted.memo as MemoText).text, 'user-123');
    expect(submitted.sequenceNumber, accountSequence + BigInt.one);
    final operation = submitted.operations.single as PaymentOperation;
    expect(operation.destination.accountId, destinationId);
    expectSignedBy(submitted, [senderKeyPair]);
  });

  // documentation/sep/sep-29.md, "Setting Memo Requirement on Your Account"
  test('sets and removes the memo requirement', () async {
    for (final value in [Uint8List.fromList(utf8.encode('1')), null]) {
      client.requests.clear();
      final transaction = await buildTransaction([
        ManageDataOperationBuilder('config.memo_required', value).build(),
      ]);
      final response = await sdk.submitTransaction(transaction);

      expect(response.success, isTrue);
      expect(client.endpoints, [getAccount(senderId), submitTransaction]);
      final submitted = client.submittedTransactions.single;
      final operation = submitted.operations.single as ManageDataOperation;
      expect(operation.name, 'config.memo_required');
      expect(operation.value, value);
      expectSignedBy(submitted, [senderKeyPair]);
    }
  });

  // documentation/sep/sep-29.md, "Checking Multiple Destinations"
  test('names the operation whose destination requires a memo', () async {
    final walletId = KeyPair.random().accountId;
    client.answerAccount(walletId);

    final transaction = await buildTransaction([
      payment(walletId, '10.0'),
      payment(destinationId, '25.0'),
    ]);
    await expectLater(
      sdk.submitTransaction(transaction),
      throwsMemoRequired(destinationId, 1),
    );

    expect(client.endpoints, [
      getAccount(senderId),
      getAccount(walletId),
      getAccount(destinationId),
    ]);
  });

  // documentation/sep/sep-29.md, "Account Merge"
  test('refuses a merge without the memo and submits it with one', () async {
    final merge = AccountMergeOperationBuilder(destinationId).build();
    var transaction = await buildTransaction([merge]);
    await expectLater(
      sdk.submitTransaction(transaction),
      throwsMemoRequired(destinationId, 0),
    );
    expect(client.endpoints, [getAccount(senderId), getAccount(destinationId)]);

    client.requests.clear();
    transaction = await buildTransaction([
      merge,
    ], memo: MemoText('closing-account'));
    final response = await sdk.submitTransaction(transaction);

    expect(response.success, isTrue);
    expect(client.endpoints, [getAccount(senderId), submitTransaction]);
    final submitted = client.submittedTransactions.single;
    expect((submitted.memo as MemoText).text, 'closing-account');
    final operation = submitted.operations.single as AccountMergeOperation;
    expect(operation.destination.accountId, destinationId);
  });

  // documentation/sep/sep-29.md, "Multiplexed Accounts (M-addresses)"
  test('submits a payment to a muxed account without a lookup', () async {
    final muxedDestination = MuxedAccount(destinationId, BigInt.from(12345));
    final transaction = await buildTransaction([
      PaymentOperationBuilder.forMuxedDestinationAccount(
        muxedDestination,
        Asset.NATIVE,
        '100.0',
      ).build(),
    ]);
    final response = await sdk.submitTransaction(transaction);

    expect(response.success, isTrue);
    expect(client.endpoints, [getAccount(senderId), submitTransaction]);
    final submitted = client.submittedTransactions.single;
    final operation = submitted.operations.single as PaymentOperation;
    expect(operation.destination.accountId, muxedDestination.accountId);
  });

  // documentation/sep/sep-29.md, "Fee Bump Transactions"
  test('checks the inner transaction of a fee bump', () async {
    final feePayerKeyPair = KeyPair.random();
    final innerTransaction = await buildTransaction([
      payment(destinationId, '100.0'),
    ]);
    final feeBump = FeeBumpTransactionBuilder(
      innerTransaction,
    ).setBaseFee(200).setFeeAccount(feePayerKeyPair.accountId).build();
    feeBump.sign(feePayerKeyPair, Network.TESTNET);

    await expectLater(
      sdk.submitFeeBumpTransaction(feeBump),
      throwsMemoRequired(destinationId, 0),
    );
    expect(client.endpoints, [getAccount(senderId), getAccount(destinationId)]);
  });

  // documentation/sep/sep-29.md, "Skipping the Check"
  test('submits without the check when asked', () async {
    final transaction = await buildTransaction([
      payment(destinationId, '100.0'),
    ]);
    final response = await sdk.submitTransaction(
      transaction,
      skipMemoRequiredCheck: true,
    );

    expect(response.success, isTrue);
    expect(client.endpoints, [getAccount(senderId), submitTransaction]);
    expect(client.submittedTransactions.single.memo, isA<MemoNone>());
  });

  // documentation/sep/sep-29.md, "Error Handling"
  test('leaves a missing destination to the network', () async {
    client.answer(getAccount(destinationId), '{"status": 404}', status: 404);
    client.answer(submitTransaction, '''
{
  "type": "https://stellar.org/horizon-errors/transaction_failed",
  "title": "Transaction Failed",
  "status": 400,
  "extras": {
    "result_codes": {
      "transaction": "tx_failed",
      "operations": ["op_no_destination"]
    }
  }
}''', status: 400);

    final transaction = await buildTransaction([
      payment(destinationId, '10.0'),
    ]);
    await sdk.checkMemoRequired(transaction);
    expect(client.endpoints, [getAccount(senderId), getAccount(destinationId)]);

    final response = await sdk.submitTransaction(transaction);
    expect(response.success, isFalse);
    expect(response.extras?.resultCodes?.operationsResultCodes, [
      'op_no_destination',
    ]);
    expect(client.endpoints.skip(2), [
      getAccount(destinationId),
      submitTransaction,
    ]);
  });
}

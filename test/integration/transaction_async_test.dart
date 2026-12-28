@Timeout(Duration(minutes: 5))
import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../tests_util.dart';
import 'horizon_test_support.dart';

void main() {
  final sdk = StellarSDK.TESTNET;

  test('transactions submitted asynchronously are applied', () async {
    final keyPair = KeyPair.random();
    final accountId = keyPair.accountId;
    await fundTestAccountAndAwaitVisibility(accountId, horizon: sdk);
    final account = await sdk.accounts.account(accountId);
    Transaction signedTransaction() =>
        TransactionBuilder(account)
            .addOperation(BumpSequenceOperationBuilder(BigInt.zero).build())
            .build()
          ..sign(keyPair, Network.TESTNET);

    Future<void> expectApplied(
      AbstractTransaction transaction,
      SubmitAsyncTransactionResponse answer,
    ) async {
      final hash = Util.bytesToHex(transaction.hash(Network.TESTNET));
      expect(answer.txStatus, SubmitAsyncTransactionResponse.txStatusPending);
      expect(answer.httpStatusCode, 201);
      expect(answer.hash, hash);
      final details = await readIngested(
        () => sdk.transactions.transaction(hash),
      );
      expect(details.hash, hash);
      expect(details.successful, isTrue);
    }

    final transaction = signedTransaction();
    await expectApplied(
      transaction,
      await sdk.submitAsyncTransaction(transaction),
    );

    final feeBump = FeeBumpTransactionBuilder(
      signedTransaction(),
    ).setBaseFee(200).setFeeAccount(accountId).build();
    feeBump.sign(keyPair, Network.TESTNET);
    await expectApplied(
      feeBump,
      await sdk.submitAsyncFeeBumpTransaction(feeBump),
    );
  });

  test('an asynchronous submission is refused with its reason', () async {
    final keyPair = KeyPair.random();
    await fundTestAccountAndAwaitVisibility(keyPair.accountId, horizon: sdk);
    // An account starts with the ledger of its creation in the upper 32 bits of
    // its sequence number.
    final transaction = TransactionBuilder(
      Account(keyPair.accountId, BigInt.one),
    ).addOperation(BumpSequenceOperationBuilder(BigInt.zero).build()).build();
    transaction.sign(keyPair, Network.TESTNET);
    final answer = await sdk.submitAsyncTransaction(transaction);
    expect(answer.txStatus, SubmitAsyncTransactionResponse.txStatusError);
    expect(answer.httpStatusCode, 400);
    final result = XdrTransactionResult.fromBase64EncodedXdrString(
      answer.errorResultXdr!,
    );
    expect(result.result.discriminant, XdrTransactionResultCode.txBAD_SEQ);

    await expectLater(
      sdk.submitAsyncTransactionEnvelopeXdrBase64('no envelope'),
      throwsA(
        isA<SubmitAsyncTransactionProblem>().having(
          (problem) => problem.status,
          'status',
          400,
        ),
      ),
    );
  });
}

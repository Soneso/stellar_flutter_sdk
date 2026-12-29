@Timeout(Duration(minutes: 4))
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../tests_util.dart';

/// How long a test waits for what a stream has to deliver.
const _streamLimit = Duration(seconds: 60);

void main() {
  final sdk = StellarSDK.TESTNET;

  test('a stream goes on over the connections that Horizon ends', () async {
    final page = await sdk.ledgers
        .order(RequestBuilderOrder.DESC)
        .limit(26)
        .execute();
    final [oldest, ...expected] = page.records.reversed.toList();
    expect(expected, hasLength(25));

    // Horizon ends a connection after the limit of records, so 25 records take
    // three connections.
    final streamed = await sdk.ledgers
        .cursor(oldest.pagingToken)
        .limit(10)
        .stream()
        .timeout(_streamLimit)
        .take(expected.length)
        .toList();

    expect(
      [for (final ledger in streamed) (ledger.sequence, ledger.hash)],
      [for (final ledger in expected) (ledger.sequence, ledger.hash)],
    );
  });

  test('a stream opened before its account exists delivers the operation that '
      'creates it', () async {
    final accountId = KeyPair.random().accountId;
    final firstError = Completer<Object>();
    final firstPayment = Completer<OperationResponse>();
    final subscription = sdk.payments
        .forAccount(accountId)
        .stream()
        .listen(
          (payment) {
            if (!firstPayment.isCompleted) firstPayment.complete(payment);
          },
          onError: (Object error) {
            if (!firstError.isCompleted) firstError.complete(error);
          },
        );
    addTearDown(subscription.cancel);

    expect(
      await firstError.future.timeout(_streamLimit),
      isA<ErrorResponse>().having((error) => error.code, 'code', 404),
    );
    expect(firstPayment.isCompleted, isFalse);

    await fundTestAccountAndAwaitVisibility(accountId, horizon: sdk);
    final payment = await firstPayment.future.timeout(_streamLimit);

    payment as CreateAccountOperationResponse;
    expect(payment.type, 'create_account');
    expect(
      (payment.account, payment.startingBalance),
      (accountId, '10000.0000000'),
    );
  });
}

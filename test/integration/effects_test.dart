@Timeout(Duration(minutes: 5))
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../tests_util.dart';
import 'horizon_test_support.dart';

void main() {
  final sdk = StellarSDK.TESTNET;

  test('the effect of a transaction is the same one in every list', () async {
    final keyPair = KeyPair.random();
    final accountId = keyPair.accountId;
    await fundTestAccountAndAwaitVisibility(accountId, horizon: sdk);
    final value = utf8.encode('is super');
    final transaction = await submit(
      sdk,
      [ManageDataOperationBuilder('soneso', value).build()],
      source: await sdk.accounts.account(accountId),
      signers: [keyPair],
    );
    await readIngested(() => sdk.transactions.transaction(transaction.hash));

    final byAccount = await sdk.effects
        .forAccount(accountId)
        .order(RequestBuilderOrder.DESC)
        .execute();
    expect(byAccount.records.map((effect) => effect.type), [
      'data_created',
      'signer_created',
      'account_created',
    ]);
    final [
      dataCreated as DataCreatedEffectResponse,
      signerCreated as SignerCreatedEffectResponse,
      _ as AccountCreatedEffectResponse,
    ] = byAccount.records;
    expect(dataCreated.name, 'soneso');
    expect(dataCreated.value, base64Encode(value));
    expect(signerCreated.publicKey, accountId);
    expect(signerCreated.weight, 1);

    final operations = await sdk.operations
        .forTransaction(transaction.hash)
        .execute();
    final operationId = operations.records.single.id;
    for (final request in [
      sdk.effects.forOperation(operationId),
      sdk.effects.forTransaction(transaction.hash),
      // The cursor stands before the first effect of the operation, so foreign
      // effects of the ledger do not matter.
      sdk.effects
          .forLedger(transaction.ledger)
          .cursor('$operationId-0')
          .limit(1),
    ]) {
      final page = await request.execute();
      expect(page.records.map((effect) => effect.id), [
        dataCreated.id,
      ], reason: '${request.buildUri()}');
    }
  });

  test('two pages of the newest effects of the network are decoded', () async {
    const limit = 200;
    final firstPage = await sdk.effects
        .order(RequestBuilderOrder.DESC)
        .limit(limit)
        .execute();
    final secondPage = (await firstPage.getNextPage(sdk.httpClient))!;
    expect(firstPage.records, hasLength(limit));
    expect(secondPage.records, hasLength(limit));

    // Effect IDs are padded with zeros, so their text order is their order in
    // the history.
    final ids = [
      for (final effect in firstPage.records + secondPage.records) effect.id,
    ];
    for (var i = 1; i < ids.length; i++) {
      expect(
        ids[i].compareTo(ids[i - 1]),
        isNegative,
        reason: '${ids[i]} follows ${ids[i - 1]}',
      );
    }
  });
}

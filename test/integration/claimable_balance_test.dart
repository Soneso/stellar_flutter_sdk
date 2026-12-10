import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../tests_util.dart';

void main() {
  String testOn = 'testnet'; //'futurenet';
  StellarSDK sdk = testOn == 'testnet'
      ? StellarSDK.TESTNET
      : StellarSDK.FUTURENET;
  Network network = testOn == 'testnet' ? Network.TESTNET : Network.FUTURENET;

  test('Horizon claimable balance metadata and sponsored data', () async {
    final issuer = KeyPair.random();
    final holder = KeyPair.random();
    for (final accountId in [issuer.accountId, holder.accountId]) {
      await fundTestAccountAndAwaitVisibility(
        accountId,
        horizon: sdk,
        useFuturenet: testOn != 'testnet',
      );
    }
    final source = await sdk.accounts.account(issuer.accountId);
    final asset = AssetTypeCreditAlphaNum4('TEST', issuer.accountId);
    final epoch = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000 + 86400;
    final predicate = Claimant.predicateAnd(
      Claimant.predicateBeforeAbsoluteTime(epoch),
      Claimant.predicateNot(Claimant.predicateBeforeAbsoluteTime(0)),
    );
    final transaction = TransactionBuilder(source)
        .addOperation(
          SetOptionsOperationBuilder()
              .setSetFlags(
                AccountFlag.AUTH_CLAWBACK_ENABLED_FLAG.value |
                    AccountFlag.AUTH_REVOCABLE_FLAG.value,
              )
              .build(),
        )
        .addOperation(
          ChangeTrustOperationBuilder(
            asset,
            '100',
          ).setSourceAccount(holder.accountId).build(),
        )
        .addOperation(
          PaymentOperationBuilder(holder.accountId, asset, '10').build(),
        )
        .addOperation(
          CreateClaimableBalanceOperationBuilder(
            [Claimant(holder.accountId, predicate)],
            asset,
            '5',
          ).setSourceAccount(holder.accountId).build(),
        )
        .addOperation(
          BeginSponsoringFutureReservesOperationBuilder(
            holder.accountId,
          ).build(),
        )
        .addOperation(
          ManageDataOperationBuilder(
            'response-test',
            Uint8List.fromList('sponsored'.codeUnits),
          ).setSourceAccount(holder.accountId).build(),
        )
        .addOperation(
          EndSponsoringFutureReservesOperationBuilder()
              .setSourceAccount(holder.accountId)
              .build(),
        )
        .addOperation(
          ManageDataOperationBuilder(
            'response-test',
            Uint8List.fromList('unsponsored'.codeUnits),
          ).build(),
        )
        .build();
    transaction.sign(issuer, network);
    transaction.sign(holder, network);
    final submitted = await sdk.submitTransaction(transaction);
    expect(submitted.success, isTrue);
    final balanceId = submitted.getClaimableBalanceIdIdFromResult(3)!;
    final balance = await sdk.claimableBalances.forBalanceId(balanceId);
    expect(balance.flags.clawbackEnabled, isTrue);
    expect(balance.sponsor, holder.accountId);
    expect(
      balance.pagingToken,
      '${balance.lastModifiedLedger}-${balance.balanceId}',
    );
    expect(balance.lastModifiedLedger, submitted.ledger);
    expect(balance.lastModifiedTime, isNotNull);
    expect(
      Uri.parse(balance.links.self.href).path,
      '/claimable_balances/${balance.balanceId}',
    );
    expect(
      balance.links.transactions.href,
      contains('/claimable_balances/${balance.balanceId}/transactions'),
    );
    expect(
      balance.links.operations.href,
      contains('/claimable_balances/${balance.balanceId}/operations'),
    );
    expect(balance.links.transactions.templated, isTrue);
    expect(balance.links.operations.templated, isTrue);
    void expectPredicate(ClaimantPredicateResponse parsed) {
      expect(parsed.and![0].beforeAbsoluteTimeEpoch, epoch.toString());
      expect(
        DateTime.parse(
              parsed.and![0].beforeAbsoluteTime!,
            ).millisecondsSinceEpoch ~/
            1000,
        epoch,
      );
      expect(parsed.and![1].not!.beforeAbsoluteTimeEpoch, '0');
    }

    expectPredicate(balance.claimants.single.predicate);
    final operations = await sdk.operations
        .forTransaction(submitted.hash!)
        .execute();
    final created = operations.records
        .whereType<CreateClaimableBalanceOperationResponse>()
        .single;
    expectPredicate(created.claimants.single.predicate);
    final effects = await sdk.effects.forTransaction(submitted.hash!).execute();
    final claimant = effects.records
        .whereType<ClaimableBalanceClaimantCreatedEffectResponse>()
        .single;
    expectPredicate(claimant.predicate);
    final sponsoredData = await sdk.accounts.accountData(
      holder.accountId,
      'response-test',
    );
    expect(sponsoredData.sponsor, issuer.accountId);
    expect(sponsoredData.decodedString, 'sponsored');
    final unsponsoredData = await sdk.accounts.accountData(
      issuer.accountId,
      'response-test',
    );
    expect(unsponsoredData.sponsor, isNull);
    expect(unsponsoredData.decodedString, 'unsponsored');
  }, timeout: Timeout(Duration(minutes: 5)));

  test('test claimable balance', () async {
    KeyPair sourceAccountKeyxPair = KeyPair.random();
    String sourceAccountId = sourceAccountKeyxPair.accountId;

    await fundTestAccountAndAwaitVisibility(
      sourceAccountId,
      horizon: sdk,
      useFuturenet: testOn != 'testnet',
    );

    AccountResponse sourceAccount = await sdk.accounts.account(sourceAccountId);

    KeyPair firstClaimantKp = KeyPair.random();
    print("fist claimant public key: " + firstClaimantKp.accountId);
    print("fist claimant seed: " + firstClaimantKp.secretSeed);

    String fistClaimantId = firstClaimantKp.accountId;
    KeyPair secondClaimantKp = KeyPair.random();
    Claimant firstClaimant = Claimant(
      fistClaimantId,
      Claimant.predicateUnconditional(),
    );
    XdrClaimPredicate predicateA = Claimant.predicateBeforeRelativeTime(100);
    XdrClaimPredicate predicateB = Claimant.predicateBeforeAbsoluteTime(
      1634000400,
    );
    XdrClaimPredicate predicateC = Claimant.predicateNot(predicateA);
    XdrClaimPredicate predicateD = Claimant.predicateAnd(
      predicateC,
      predicateB,
    );
    XdrClaimPredicate predicateE = Claimant.predicateBeforeAbsoluteTime(
      1601671345,
    );
    XdrClaimPredicate predicateF = Claimant.predicateOr(predicateD, predicateE);
    Claimant secondClaimant = Claimant(secondClaimantKp.accountId, predicateF);
    List<Claimant> claimants = [];
    claimants.add(firstClaimant);
    claimants.add(secondClaimant);
    CreateClaimableBalanceOperationBuilder opb =
        CreateClaimableBalanceOperationBuilder(
          claimants,
          Asset.NATIVE,
          "12.33",
        );

    Transaction transaction = new TransactionBuilder(sourceAccount)
        .addOperation(opb.build())
        .addMemo(Memo.text("createclaimablebalance"))
        .build();

    transaction.sign(sourceAccountKeyxPair, network);

    SubmitTransactionResponse response = await sdk.submitTransaction(
      transaction,
    );
    assert(response.success);
    TestUtils.resultDeAndEncodingTest(transaction, response);
    final createdBalanceIdHash = response.getClaimableBalanceIdIdFromResult(0);
    assert(createdBalanceIdHash != null);

    Page<EffectResponse> effectsPage = await sdk.effects
        .forAccount(sourceAccountId)
        .limit(5)
        .order(RequestBuilderOrder.DESC)
        .execute();

    var effects = effectsPage.records;
    assert(effects.isNotEmpty);

    String? bid;
    for (EffectResponse res in effects) {
      if (res is ClaimableBalanceCreatedEffectResponse) {
        ClaimableBalanceCreatedEffectResponse effect = res;
        bid = effect.balanceId;
        print('Claimable Balance ID: $bid');
        if (!bid.startsWith("B")) {
          final strKeyCid = StrKey.encodeClaimableBalanceIdHex(bid);
          print('Claimable Balance ID StrKey: $strKeyCid');
        }
        break;
      }
    }
    assert(bid != null);
    // The id from the transaction result and the id from the effect name one
    // balance, whichever spelling the effect carries.
    assert(
      XdrClaimableBalanceID.forId(createdBalanceIdHash!).paddedBalanceIdHex ==
          XdrClaimableBalanceID.forId(bid!).paddedBalanceIdHex,
    );

    var operationsPage = await sdk.operations
        .forAccount(sourceAccountId)
        .execute();
    assert(operationsPage.records.isNotEmpty);

    Page<ClaimableBalanceResponse> claimableBalances = await sdk
        .claimableBalances
        .forClaimant(firstClaimantKp.accountId)
        .execute();
    assert(claimableBalances.records.length == 1);
    ClaimableBalanceResponse cb = claimableBalances.records[0];

    await fundTestAccountAndAwaitVisibility(
      fistClaimantId,
      horizon: sdk,
      useFuturenet: testOn != 'testnet',
    );

    ClaimClaimableBalanceOperationBuilder opc =
        ClaimClaimableBalanceOperationBuilder(cb.balanceId);

    AccountResponse claimant = await sdk.accounts.account(
      firstClaimantKp.accountId,
    );
    transaction = new TransactionBuilder(claimant)
        .addOperation(opc.build())
        .addMemo(Memo.text("claimclaimablebalance"))
        .build();

    transaction.sign(firstClaimantKp, network);

    print(transaction.toEnvelopeXdrBase64());

    response = await sdk.submitTransaction(transaction);
    assert(response.success);
    TestUtils.resultDeAndEncodingTest(transaction, response);

    operationsPage = await sdk.operations
        .forAccount(firstClaimantKp.accountId)
        .execute();
    assert(operationsPage.records.isNotEmpty);
    effectsPage = await sdk.effects
        .forAccount(firstClaimantKp.accountId)
        .execute();
    assert(effectsPage.records.isNotEmpty);
  });
}

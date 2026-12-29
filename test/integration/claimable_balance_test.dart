@Timeout(Duration(minutes: 5))
import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../tests_util.dart';
import 'horizon_test_support.dart';

/// The seconds since 1970 of a time Horizon wrote, null when it wrote none.
int? _epoch(String? timestamp) => timestamp == null
    ? null
    : DateTime.parse(timestamp).millisecondsSinceEpoch ~/
          Duration.millisecondsPerSecond;

void main() {
  final sdk = StellarSDK.TESTNET;

  test('a claimable balance is read from its creation to its claim', () async {
    final claimer = KeyPair.random();
    final claimerId = claimer.accountId;
    final ((issuer, creator), _) = await (
      twoFundedKeyPairs(sdk),
      fundTestAccountAndAwaitVisibility(claimerId, horizon: sdk),
    ).wait;
    final creatorId = creator.accountId;
    final conditionalClaimantId = KeyPair.random().accountId;
    final iom = AssetTypeCreditAlphaNum4('IOM', issuer.accountId);

    final now =
        DateTime.now().millisecondsSinceEpoch ~/ Duration.millisecondsPerSecond;
    const relativeSeconds = 600;
    final firstDeadline = now + 3600;
    final secondDeadline = now + 7200;
    final condition = Claimant.predicateOr(
      Claimant.predicateAnd(
        Claimant.predicateNot(
          Claimant.predicateBeforeRelativeTime(relativeSeconds),
        ),
        Claimant.predicateBeforeAbsoluteTime(firstDeadline),
      ),
      Claimant.predicateBeforeAbsoluteTime(secondDeadline),
    );
    // A trustline takes over the clawback flag of the issuer when it is
    // created, and the balance takes it over from the trustline.
    final operations = [
      SetOptionsOperationBuilder()
          .setSetFlags(
            AccountFlag.AUTH_REVOCABLE_FLAG.value |
                AccountFlag.AUTH_CLAWBACK_ENABLED_FLAG.value,
          )
          .build(),
      for (final holderId in [creatorId, claimerId])
        ChangeTrustOperationBuilder(
          iom,
          '1000',
        ).setSourceAccount(holderId).build(),
      PaymentOperationBuilder(creatorId, iom, '10').build(),
      CreateClaimableBalanceOperationBuilder(
        [
          Claimant(claimerId, Claimant.predicateUnconditional()),
          Claimant(conditionalClaimantId, condition),
        ],
        iom,
        '2',
      ).setSourceAccount(creatorId).build(),
    ];
    final builder = TransactionBuilder(
      await sdk.accounts.account(issuer.accountId),
    );
    operations.forEach(builder.addOperation);
    final transaction = builder.build();
    for (final signer in [issuer, creator, claimer]) {
      transaction.sign(signer, Network.TESTNET);
    }
    final answer = await sdk.submitTransaction(transaction);
    expect(answer.success, isTrue);
    final creation = answer.successfulTransaction!;

    final balanceHash = answer.getClaimableBalanceIdIdFromResult(
      operations.length - 1,
    )!;
    // Horizon writes the type of the ID in front of the hash.
    final hexId = '00000000$balanceHash';
    final strKeyId = StrKey.encodeClaimableBalanceIdHex(hexId);
    final balance = await readIngested(
      () => sdk.claimableBalances.forBalanceId(hexId),
    );
    expect(balance.balanceId, hexId);
    final byStrKey = await sdk.claimableBalances.forBalanceId(strKeyId);
    expect(byStrKey.balanceId, hexId);
    expect(balance.asset, iom);
    expect(balance.amount, '2.0000000');
    expect(balance.sponsor, creatorId);
    expect(balance.flags.clawbackEnabled, isTrue);
    expect(balance.lastModifiedLedger, creation.ledger);
    expect(balance.lastModifiedTime, creation.createdAt);
    expect(balance.pagingToken, '${creation.ledger}-$hexId');
    final path = '/claimable_balances/$hexId';
    expect(Uri.parse(balance.links.self.href).path, path);
    for (final (link, resource) in [
      (balance.links.operations, 'operations'),
      (balance.links.transactions, 'transactions'),
    ]) {
      expect(link.href, contains('$path/$resource'));
      expect(link.templated, isTrue);
    }

    final byId = await sdk.operations.forClaimableBalance(hexId).execute();
    expect(byId.records.map((operation) => operation.transactionHash), [
      creation.hash,
    ]);
    final created =
        byId.records.single as CreateClaimableBalanceOperationResponse;
    final effects = await sdk.effects
        .forAccount(conditionalClaimantId)
        .execute();
    final claimantCreated =
        effects.records.single as ClaimableBalanceClaimantCreatedEffectResponse;
    expect(claimantCreated.balanceId, hexId);
    expect(claimantCreated.account, conditionalClaimantId);
    final predicates = {
      for (final claimant in balance.claimants)
        claimant.destination: claimant.predicate,
    };
    expect(
      predicates.keys,
      unorderedEquals([claimerId, conditionalClaimantId]),
    );
    expect(predicates[claimerId]!.unconditional, isTrue);
    // The network adds a relative time to the close time of the creating
    // ledger. Horizon takes the claimants of the operation and of its effect
    // from the envelope, where the time is still relative.
    for (final (predicate, relative, absolute) in [
      (
        predicates[conditionalClaimantId]!,
        null,
        _epoch(creation.createdAt)! + relativeSeconds,
      ),
      (
        created.claimants
            .singleWhere(
              (claimant) => claimant.destination == conditionalClaimantId,
            )
            .predicate,
        '$relativeSeconds',
        null,
      ),
      (claimantCreated.predicate, '$relativeSeconds', null),
    ]) {
      final [both, beforeSecondDeadline] = predicate.or!;
      final [afterRelativeTime, beforeFirstDeadline] = both.and!;
      final beforeRelativeTime = afterRelativeTime.not!;
      expect(beforeRelativeTime.beforeRelativeTime, relative);
      for (final (before, epoch) in [
        (beforeRelativeTime, absolute),
        (beforeFirstDeadline, firstDeadline),
        (beforeSecondDeadline, secondDeadline),
      ]) {
        expect(_epoch(before.beforeAbsoluteTime), epoch);
        expect(before.beforeAbsoluteTimeEpoch, epoch?.toString());
      }
    }

    for (final request in [
      sdk.claimableBalances.forSponsor(creatorId),
      sdk.claimableBalances.forClaimant(conditionalClaimantId),
      sdk.claimableBalances.forAsset(iom),
    ]) {
      final page = await request.execute();
      expect(page.records.map((record) => record.balanceId), [
        hexId,
      ], reason: '${request.buildUri()}');
    }
    final transactions = await sdk.transactions
        .forClaimableBalance(strKeyId)
        .execute();
    expect(transactions.records.map((record) => record.hash), [creation.hash]);

    final claim = await submit(
      sdk,
      [ClaimClaimableBalanceOperationBuilder(strKeyId).build()],
      source: await sdk.accounts.account(claimerId),
      signers: [claimer],
    );
    final claimerAccount = await readIngested(
      () => sdk.accounts.account(claimerId),
      ledgerOf: (account) => account.lastModifiedLedger,
      atLeast: claim.ledger,
    );
    expect(balanceOf(claimerAccount, iom)!.balance, '2.0000000');
    await expectLater(
      sdk.claimableBalances.forBalanceId(hexId),
      throwsNotFound,
    );
    final claimEffects = await sdk.effects.forTransaction(claim.hash).execute();
    final claimed = claimEffects.records
        .whereType<ClaimableBalanceClaimedEffectResponse>()
        .single;
    expect(claimed.balanceId, hexId);
    expect(claimed.account, claimerId);
  });
}

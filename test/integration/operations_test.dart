@Timeout(Duration(minutes: 5))
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../tests_util.dart';
import 'horizon_test_support.dart';

void main() {
  final sdk = StellarSDK.TESTNET;

  test('operations of an account are read as their own classes', () async {
    final (keyPair, issuer) = await twoFundedKeyPairs(sdk);
    final merged = KeyPair.random();
    final accountId = keyPair.accountId;
    final mergedId = merged.accountId;
    final iom = AssetTypeCreditAlphaNum4('IOM', issuer.accountId);
    final memo = Memo.text('operations');

    final account = await sdk.accounts.account(accountId);
    final stroopsBefore = nativeStroops(account);
    final bumpTo = account.sequenceNumber + BigInt.from(100);
    final transaction = await submit(
      sdk,
      [
        CreateAccountOperationBuilder(mergedId, '100').build(),
        SetOptionsOperationBuilder()
            .setHomeDomain('www.soneso.com')
            .setMasterKeyWeight(5)
            .setLowThreshold(1)
            .setMediumThreshold(2)
            .setHighThreshold(3)
            .build(),
        ChangeTrustOperationBuilder(iom, '1000').build(),
        ManageSellOfferOperationBuilder(Asset.NATIVE, iom, '10', '2').build(),
        CreatePassiveSellOfferOperationBuilder(
          Asset.NATIVE,
          iom,
          '20',
          '2.5',
        ).build(),
        BumpSequenceOperationBuilder(bumpTo).build(),
      ],
      source: account,
      signers: [keyPair],
      memo: memo,
    );
    expect(transaction.memo, memo);

    // The network refuses to merge an account in the ledger that created it.
    final mergedAccount = await readIngested(
      () => sdk.accounts.account(mergedId),
    );
    final muxedSource = MuxedAccount(mergedId, BigInt.from(1234567890));
    final muxedDestination = MuxedAccount(accountId, BigInt.from(9919191919));
    final mergeTransaction = await submit(
      sdk,
      [
        AccountMergeOperationBuilder.forMuxedDestinationAccount(
          muxedDestination,
        ).setMuxedSourceAccount(muxedSource).build(),
      ],
      source: mergedAccount,
      signers: [merged],
    );
    await readIngested(
      () => sdk.transactions.transaction(mergeTransaction.hash),
    );

    final operations =
        (await sdk.operations
                .forTransaction(transaction.hash)
                .order(RequestBuilderOrder.ASC)
                .execute())
            .records;
    expect(operations.map((operation) => operation.type), [
      'create_account',
      'set_options',
      'change_trust',
      'manage_sell_offer',
      'create_passive_sell_offer',
      'bump_sequence',
    ]);
    final [
      creation as CreateAccountOperationResponse,
      options as SetOptionsOperationResponse,
      trust as ChangeTrustOperationResponse,
      offer as ManageSellOfferOperationResponse,
      passiveOffer as CreatePassiveSellOfferOperationResponse,
      bump as BumpSequenceOperationResponse,
    ] = operations;
    expect(creation.funder, accountId);
    expect(creation.account, mergedId);
    expect(creation.startingBalance, '100.0000000');
    expect(options.homeDomain, 'www.soneso.com');
    expect(options.masterKeyWeight, 5);
    expect(options.lowThreshold, 1);
    expect(options.medThreshold, 2);
    expect(options.highThreshold, 3);
    expect(trust.trustor, accountId);
    expect(trust.trustee, issuer.accountId);
    expect(trust.asset, iom);
    expect(trust.limit, '1000.0000000');
    expect(offer.offerId, '0');
    expect(offer.sellingAsset, Asset.NATIVE);
    expect(offer.buyingAsset, iom);
    expect(offer.amount, '10.0000000');
    expect(offer.price, '2.0000000');
    expect(offer.priceR, Price(2, 1));
    expect(passiveOffer.sellingAsset, Asset.NATIVE);
    expect(passiveOffer.buyingAsset, iom);
    expect(passiveOffer.amount, '20.0000000');
    expect(passiveOffer.price, '2.5000000');
    expect(passiveOffer.priceR, Price(5, 2));
    expect(bump.bumpTo, '$bumpTo');

    final mergeOperations = await sdk.operations
        .forTransaction(mergeTransaction.hash)
        .execute();
    expect(mergeOperations.records.map((operation) => operation.type), [
      'account_merge',
    ]);
    final merge =
        mergeOperations.records.single as AccountMergeOperationResponse;
    expect(merge.account, mergedId);
    expect(merge.accountMuxed, muxedSource.accountId);
    expect(merge.accountMuxedId, '1234567890');
    expect(merge.into, accountId);
    expect(merge.intoMuxed, muxedDestination.accountId);
    expect(merge.intoMuxedId, '9919191919');

    final firstPage = await sdk.operations
        .forAccount(accountId)
        .order(RequestBuilderOrder.DESC)
        .limit(4)
        .execute();
    final secondPage = (await firstPage.getNextPage(sdk.httpClient))!;
    expect(firstPage.records, hasLength(4));
    expect(secondPage.records, hasLength(4));
    final ownCreation =
        secondPage.records.last as CreateAccountOperationResponse;
    expect(ownCreation.account, accountId);
    expect(
      [...firstPage.records, ...secondPage.records].map((record) => record.id),
      [
        merge.id,
        for (final operation in operations.reversed) operation.id,
        ownCreation.id,
      ],
    );

    // A page starts after its cursor, so this one starts with the merge.
    final cursor = BigInt.parse(merge.pagingToken) - BigInt.one;
    final byLedger = await sdk.operations
        .forLedger(mergeTransaction.ledger)
        .cursor('$cursor')
        .limit(1)
        .execute();
    expect(byLedger.records.map((operation) => operation.id), [merge.id]);
    final byId = await sdk.operations.operation(merge.id);
    expect(byId, isA<AccountMergeOperationResponse>());
    expect(byId.id, merge.id);
    expect(byId.transactionHash, mergeTransaction.hash);

    final accountAfter = await readIngested(
      () => sdk.accounts.account(accountId),
      ledgerOf: (account) => account.lastModifiedLedger,
      atLeast: mergeTransaction.ledger,
    );
    expect(accountAfter.homeDomain, 'www.soneso.com');
    expect(accountAfter.thresholds.lowThreshold, 1);
    expect(accountAfter.thresholds.medThreshold, 2);
    expect(accountAfter.thresholds.highThreshold, 3);
    expect(accountAfter.sequenceNumber, bumpTo);
    // The 100 XLM of the merged account came from this one and return without
    // the fee of the merge.
    expect(
      nativeStroops(accountAfter),
      stroopsBefore -
          BigInt.from(transaction.feeCharged) -
          BigInt.from(mergeTransaction.feeCharged),
    );
    await expectLater(sdk.accounts.account(mergedId), throwsNotFound);
  });

  test('entries name their sponsor until the sponsorship ends', () async {
    final sponsor = KeyPair.random();
    final sponsored = KeyPair.random();
    final cosigner = KeyPair.random();
    final sponsorId = sponsor.accountId;
    final sponsoredId = sponsored.accountId;
    final claimantId = KeyPair.random().accountId;
    await fundTestAccountAndAwaitVisibility(sponsorId, horizon: sdk);

    final account = await sdk.accounts.account(sponsorId);
    final token = AssetTypeCreditAlphaNum12('TOKEN', sponsorId);
    const dataName = 'soneso';
    final signerHash = Util.hash(utf8.encode('preimage'));
    final hashSignerId = StrKey.encodeSha256Hash(signerHash);
    final sponsorship = await submit(
      sdk,
      [
        BeginSponsoringFutureReservesOperationBuilder(sponsoredId).build(),
        CreateAccountOperationBuilder(sponsoredId, '10').build(),
        ManageDataOperationBuilder(
          dataName,
          utf8.encode('is super'),
        ).setSourceAccount(sponsoredId).build(),
        ChangeTrustOperationBuilder(
          token,
          '1000',
        ).setSourceAccount(sponsoredId).build(),
        PaymentOperationBuilder(sponsoredId, token, '100').build(),
        ManageSellOfferOperationBuilder(
          token,
          Asset.NATIVE,
          '10',
          '1',
        ).setSourceAccount(sponsoredId).build(),
        CreateClaimableBalanceOperationBuilder(
          [Claimant(claimantId, Claimant.predicateUnconditional())],
          Asset.NATIVE,
          '2',
        ).setSourceAccount(sponsoredId).build(),
        for (final signer in [
          SignerKey.sha256Hash(signerHash),
          cosigner.xdrSignerKey,
        ])
          SetOptionsOperationBuilder()
              .setSourceAccount(sponsoredId)
              .setSigner(signer, 1)
              .build(),
        EndSponsoringFutureReservesOperationBuilder()
            .setSourceAccount(sponsoredId)
            .build(),
      ],
      source: account,
      signers: [sponsor, sponsored],
    );

    // Checks who carries the reserves after [transaction]. The offer and the
    // claimable balance name the sponsor in each case; the account, its data
    // entry, its trustline and its added signers name [entrySponsor].
    Future<void> expectSponsors(
      TransactionResponse transaction, {
      required String? entrySponsor,
      required int numSponsored,
      required int numSponsoring,
    }) async {
      final sponsoredAccount = await readIngested(
        () => sdk.accounts.account(sponsoredId),
        ledgerOf: (account) => account.lastModifiedLedger,
        atLeast: transaction.ledger,
      );
      expect(sponsoredAccount.sponsor, entrySponsor);
      expect(sponsoredAccount.numSponsored, numSponsored);
      expect(sponsoredAccount.numSponsoring, 0);
      expect(balanceOf(sponsoredAccount, token)!.sponsor, entrySponsor);
      expect(
        sponsoredAccount.signers.map((signer) => (signer.key, signer.sponsor)),
        unorderedEquals([
          (sponsoredId, null),
          (hashSignerId, entrySponsor),
          (cosigner.accountId, entrySponsor),
        ]),
      );
      final data = await sdk.accounts.accountData(sponsoredId, dataName);
      expect(data.sponsor, entrySponsor);

      final sponsorAccount = await readIngested(
        () => sdk.accounts.account(sponsorId),
        ledgerOf: (account) => account.lastModifiedLedger,
        atLeast: transaction.ledger,
      );
      expect(sponsorAccount.numSponsoring, numSponsoring);
      expect(sponsorAccount.numSponsored, 0);
      final offers = await sdk.offers.forAccount(sponsoredId).execute();
      expect(offers.records.map((offer) => offer.sponsor), [sponsorId]);
      final balances = await sdk.claimableBalances
          .forClaimant(claimantId)
          .execute();
      expect(balances.records.map((balance) => balance.sponsor), [sponsorId]);
    }

    // Two entries for the account, one each for data, trustline, offer and
    // both signers. The claimable balance counts one for its claimant, only at
    // the sponsor.
    await expectSponsors(
      sponsorship,
      entrySponsor: sponsorId,
      numSponsored: 7,
      numSponsoring: 8,
    );

    final revocation = await submit(
      sdk,
      [
        RevokeSponsorshipOperationBuilder()
            .revokeAccountSponsorship(sponsoredId)
            .build(),
        RevokeSponsorshipOperationBuilder()
            .revokeDataSponsorship(sponsoredId, dataName)
            .build(),
        RevokeSponsorshipOperationBuilder()
            .revokeTrustlineSponsorship(sponsoredId, token)
            .build(),
        RevokeSponsorshipOperationBuilder()
            .revokeSha256HashSigner(sponsoredId, hashSignerId)
            .build(),
        RevokeSponsorshipOperationBuilder()
            .revokeEd25519Signer(sponsoredId, cosigner.accountId)
            .build(),
      ],
      source: account,
      signers: [sponsor],
    );
    // The offer and the claimant of the balance remain.
    await expectSponsors(
      revocation,
      entrySponsor: null,
      numSponsored: 1,
      numSponsoring: 2,
    );
  });
}

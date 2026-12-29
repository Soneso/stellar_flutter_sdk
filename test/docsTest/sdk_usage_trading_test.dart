@Timeout(Duration(minutes: 3))
import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../integration/horizon_test_support.dart';

final _sdk = StellarSDK.TESTNET;

void main() {
  // documentation/sdk-usage.md, "Create Sell Offer", "Create Buy Offer",
  // "Passive Sell Offer", "Update Offer", "Cancel Offer", "Get Single Offer",
  // "Offers by Account", "Offers by Asset", "Order Book Queries"
  test('creates, changes, finds and cancels offers', () async {
    final (traderKeyPair, issuerKeyPair) = await twoFundedKeyPairs(_sdk);
    final traderId = traderKeyPair.accountId;
    final traderAccount = await _sdk.accounts.account(traderId);
    final usdAsset = AssetTypeCreditAlphaNum4('USD', issuerKeyPair.accountId);

    // Submits the operations and returns the offers the trader has afterwards.
    Future<List<(String id, String amount, String price)>> offersAfter(
      List<Operation> operations,
    ) async {
      final transaction = await submit(
        _sdk,
        operations,
        source: traderAccount,
        signers: [traderKeyPair],
      );
      await readIngested(() => _sdk.transactions.transaction(transaction.hash));
      final offersPage = await _sdk.offers
          .forAccount(traderId)
          .limit(50)
          .execute();
      return [
        for (final offer in offersPage.records)
          (offer.id, offer.amount, offer.price),
      ];
    }

    final sellOp = ManageSellOfferOperationBuilder(
      Asset.NATIVE,
      usdAsset,
      '100',
      '0.20',
    ).build();
    final afterSell = await offersAfter([
      ChangeTrustOperationBuilder(usdAsset, '10000').build(),
      sellOp,
    ]);
    final sellOfferId = afterSell.single.$1;
    final sellOffer = (sellOfferId, '100.0000000', '0.2000000');
    expect(afterSell, [sellOffer]);

    final buyOp = ManageBuyOfferOperationBuilder(
      Asset.NATIVE,
      usdAsset,
      '50',
      '5',
    ).build();
    final afterBuy = await offersAfter([buyOp]);
    final buyOfferId = afterBuy.last.$1;
    // The network stores a buy offer as the sell offer of the other asset:
    // 50 USD at 5 XLM are 250 XLM at 0.2 USD.
    final buyOffer = (buyOfferId, '250.0000000', '0.2000000');
    expect(afterBuy, [sellOffer, buyOffer]);

    final passiveOp = CreatePassiveSellOfferOperationBuilder(
      Asset.NATIVE,
      usdAsset,
      '100',
      '0.20',
    ).build();
    final afterPassive = await offersAfter([passiveOp]);
    final passiveOffer = (afterPassive.last.$1, '100.0000000', '0.2000000');
    expect(afterPassive, [sellOffer, buyOffer, passiveOffer]);

    final updateOp = ManageSellOfferOperationBuilder(
      Asset.NATIVE,
      usdAsset,
      '150',
      '0.22',
    ).setOfferId(sellOfferId).build();
    expect(await offersAfter([updateOp]), [
      (sellOfferId, '150.0000000', '0.2200000'),
      buyOffer,
      passiveOffer,
    ]);

    final orderBook = await _sdk.orderBook
        .sellingAsset(Asset.NATIVE)
        .buyingAsset(usdAsset)
        .execute();
    expect(orderBook.bids, isEmpty);
    expect(orderBook.asks.map((ask) => (ask.amount, ask.price)), [
      ('350.0000000', '0.2000000'),
      ('150.0000000', '0.2200000'),
    ]);

    final cancelOp = ManageSellOfferOperationBuilder(
      Asset.NATIVE,
      usdAsset,
      '0',
      '0.20',
    ).setOfferId(sellOfferId).build();
    expect(await offersAfter([cancelOp]), [buyOffer, passiveOffer]);

    final offer = await _sdk.offers.offer(buyOfferId);
    expect((offer.id, offer.amount, offer.price), buyOffer);
    expect(offer.selling, Asset.NATIVE);
    expect(offer.buying, usdAsset);

    final buyingUsd = await _sdk.offers.forBuyingAsset(usdAsset).execute();
    expect(
      buyingUsd.records.map((offer) => (offer.id, offer.amount, offer.price)),
      [buyOffer, passiveOffer],
    );
    final sellingXlm = await _sdk.offers
        .forSellingAsset(Asset.NATIVE)
        .execute();
    expect(sellingXlm.records, isNotEmpty);
    expect(
      sellingXlm.records.map((offer) => offer.selling),
      everyElement(Asset.NATIVE),
    );
  });

  // documentation/sdk-usage.md, "Trades by Account", "Trades by Asset Pair",
  // "Trades by Offer", "Trade Aggregations (OHLCV)"
  test('finds a trade and its hourly candle', () async {
    final (makerKeyPair, issuerKeyPair) = await twoFundedKeyPairs(_sdk);
    final makerId = makerKeyPair.accountId;
    final issuerId = issuerKeyPair.accountId;
    final makerAccount = await _sdk.accounts.account(makerId);
    final usdAsset = Asset.createNonNativeAsset('USD', issuerId);
    final creation = await submit(
      _sdk,
      [
        ChangeTrustOperationBuilder(usdAsset, '10000').build(),
        ManageSellOfferOperationBuilder(
          Asset.NATIVE,
          usdAsset,
          '100',
          '0.20',
        ).build(),
      ],
      source: makerAccount,
      signers: [makerKeyPair],
    );
    await readIngested(() => _sdk.transactions.transaction(creation.hash));
    final offers = await _sdk.offers.forAccount(makerId).execute();
    final offerId = offers.records.single.id;
    final fill = await submit(
      _sdk,
      [
        ManageSellOfferOperationBuilder(
          usdAsset,
          Asset.NATIVE,
          '20',
          '5',
        ).setSourceAccount(issuerId).build(),
      ],
      source: makerAccount,
      signers: [makerKeyPair, issuerKeyPair],
    );
    await readIngested(() => _sdk.transactions.transaction(fill.hash));

    final byAccount = await _sdk.trades
        .forAccount(makerId)
        .limit(50)
        .order(RequestBuilderOrder.DESC)
        .execute();
    final trade = byAccount.records.single;
    // Without an asset pair in the query Horizon decides which side is the
    // base.
    expect([
      (trade.baseAmount, trade.baseAssetCode),
      (trade.counterAmount, trade.counterAssetCode),
    ], unorderedEquals([('100.0000000', null), ('20.0000000', 'USD')]));

    final byPair = await _sdk.trades
        .baseAsset(Asset.NATIVE)
        .counterAsset(usdAsset)
        .limit(50)
        .order(RequestBuilderOrder.DESC)
        .execute();
    expect(
      byPair.records.map(
        (trade) => (
          trade.id,
          trade.baseAmount,
          trade.counterAmount,
          trade.price.n / trade.price.d,
        ),
      ),
      [(trade.id, '100.0000000', '20.0000000', 0.2)],
    );

    final byOffer = await _sdk.trades.offerId(offerId).execute();
    expect(byOffer.records.map((trade) => trade.id), [trade.id]);

    const resolution = Duration.millisecondsPerHour;
    final closeTime = DateTime.parse(fill.createdAt).millisecondsSinceEpoch;
    final hourOfTrade = closeTime - closeTime % resolution;
    // Horizon takes only full steps of the resolution, so the range includes
    // the hour of the trade up to its end.
    final endTime = hourOfTrade + resolution;
    final startTime = endTime - Duration.millisecondsPerDay;
    final aggregations = await _sdk
        .tradeAggregations(
          Asset.NATIVE,
          usdAsset,
          startTime,
          endTime,
          resolution,
          0,
        )
        .execute();
    final candle = aggregations.records.single;
    expect(candle.timestamp, '$hourOfTrade');
    expect([
      candle.open,
      candle.high,
      candle.low,
      candle.close,
    ], everyElement('0.2000000'));
    expect(candle.baseVolume, '100.0000000');
    expect(candle.counterVolume, '20.0000000');
  });

  // documentation/sdk-usage.md, "Path Payment Operations", "Strict Send Paths",
  // "Strict Receive Paths"
  test('finds payment paths and pays with them', () async {
    final senderKeyPair = KeyPair.random();
    final receiverKeyPair = KeyPair.random();
    final issuerKeyPair = KeyPair.random();
    await fundAll(_sdk, [senderKeyPair, receiverKeyPair, issuerKeyPair]);
    final senderId = senderKeyPair.accountId;
    final receiverId = receiverKeyPair.accountId;
    final xlm = Asset.NATIVE;
    final usdAsset = AssetTypeCreditAlphaNum4('USD', issuerKeyPair.accountId);
    final creation = await submit(
      _sdk,
      [
        ManageSellOfferOperationBuilder(usdAsset, xlm, '120', '5').build(),
        ChangeTrustOperationBuilder(
          usdAsset,
          '10000',
        ).setSourceAccount(receiverId).build(),
      ],
      source: await _sdk.accounts.account(issuerKeyPair.accountId),
      signers: [issuerKeyPair, receiverKeyPair],
    );
    await readIngested(() => _sdk.transactions.transaction(creation.hash));

    final sendPaths = await awaitPaths(
      _sdk.strictSendPaths
          .sourceAsset(xlm)
          .sourceAmount('100')
          .destinationAssets([usdAsset])
          .execute,
    );
    final sendPath = sendPaths.single;
    expect(sendPath.destinationAmount, '20.0000000');
    final strictSendOp = PathPaymentStrictSendOperationBuilder(
      xlm,
      '100',
      receiverId,
      usdAsset,
      sendPath.destinationAmount,
    ).setPath(sendPath.path).build();

    final receivePaths = await awaitPaths(
      _sdk.strictReceivePaths
          .sourceAccount(senderId)
          .destinationAsset(usdAsset)
          .destinationAmount('100')
          .execute,
    );
    final receivePath = receivePaths.single;
    expect(receivePath.sourceAmount, '500.0000000');
    final strictReceiveOp = PathPaymentStrictReceiveOperationBuilder(
      xlm,
      receivePath.sourceAmount,
      receiverId,
      usdAsset,
      '100',
    ).setPath(receivePath.path).build();

    final payment = await submit(
      _sdk,
      [strictSendOp, strictReceiveOp],
      source: await _sdk.accounts.account(senderId),
      signers: [senderKeyPair],
    );
    await readIngested(() => _sdk.transactions.transaction(payment.hash));
    final payments = await _sdk.payments.forTransaction(payment.hash).execute();
    final [
      sent as PathPaymentStrictSendOperationResponse,
      received as PathPaymentStrictReceiveOperationResponse,
    ] = payments.records;
    expect((sent.sourceAmount, sent.amount), ('100.0000000', '20.0000000'));
    expect(
      (received.sourceAmount, received.amount),
      ('500.0000000', '100.0000000'),
    );
    final receiver = await readIngested(
      () => _sdk.accounts.account(receiverId),
      ledgerOf: (account) => balanceOf(account, usdAsset)!.lastModifiedLedger!,
      atLeast: payment.ledger,
    );
    expect(balanceOf(receiver, usdAsset)!.balance, '120.0000000');
  });
}

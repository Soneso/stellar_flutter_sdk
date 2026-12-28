@Timeout(Duration(minutes: 5))
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import 'horizon_test_support.dart';

final _sdk = StellarSDK.TESTNET;

/// How long a test waits for what a stream has to deliver.
const _streamLimit = Duration(seconds: 60);

/// A new asset, a seller who holds 10000 IOM and a buyer who trusts IOM.
typedef _Market = ({
  KeyPair issuer,
  KeyPair seller,
  KeyPair buyer,
  AccountResponse sellerAccount,
  Asset iom,
});

Future<_Market> _createMarket() async {
  final issuer = KeyPair.random();
  final seller = KeyPair.random();
  final buyer = KeyPair.random();
  await fundAll(_sdk, [issuer, seller, buyer]);

  final iom = AssetTypeCreditAlphaNum4('IOM', issuer.accountId);
  final sellerAccount = await _sdk.accounts.account(seller.accountId);
  await submit(
    _sdk,
    [
      ChangeTrustOperationBuilder(iom, '10000').build(),
      ChangeTrustOperationBuilder(
        iom,
        '10000',
      ).setSourceAccount(buyer.accountId).build(),
      PaymentOperationBuilder(
        seller.accountId,
        iom,
        '10000',
      ).setSourceAccount(issuer.accountId).build(),
    ],
    source: sellerAccount,
    signers: [seller, buyer, issuer],
  );
  return (
    issuer: issuer,
    seller: seller,
    buyer: buyer,
    sellerAccount: sellerAccount,
    iom: iom,
  );
}

/// Offers [amount] IOM at [price] XLM each.
ManageSellOfferOperationBuilder _sellOffer(
  Asset iom,
  String amount,
  String price,
) => ManageSellOfferOperationBuilder(iom, Asset.NATIVE, amount, price);

/// Asks for [amount] IOM at up to [price] XLM each.
ManageBuyOfferOperationBuilder _buyOffer(
  Asset iom,
  String amount,
  String price,
) => ManageBuyOfferOperationBuilder(Asset.NATIVE, iom, amount, price);

/// What Horizon tells about an offer, apart from its ID.
typedef _OfferFacts = ({
  String seller,
  Asset selling,
  Asset buying,
  String amount,
  Price priceR,
  String price,
  String? sponsor,
  int lastModifiedLedger,
});

_OfferFacts _offerFacts(OfferResponse offer) => (
  seller: offer.seller,
  selling: offer.selling,
  buying: offer.buying,
  amount: offer.amount,
  priceR: offer.priceR,
  price: offer.price,
  sponsor: offer.sponsor,
  lastModifiedLedger: offer.lastModifiedLedger,
);

/// The rows of one side of an order book as amount, fraction and price.
Iterable<(String, Price, String)> _levels(List<OrderBookRow> rows) =>
    rows.map((row) => (row.amount, row.priceR, row.price));

/// Matches a path that the search found.
Matcher _isPath(
  (String, Asset) source,
  (String, Asset) destination, {
  required List<Asset> through,
}) => isA<PathResponse>()
    .having((path) => (path.sourceAmount, path.sourceAsset), 'source', source)
    .having(
      (path) => (path.destinationAmount, path.destinationAsset),
      'destination',
      destination,
    )
    .having((path) => path.path, 'path', through);

void main() {
  test('offers are found, changed and deleted', () async {
    final market = await _createMarket();
    final iom = market.iom;
    final sellerId = market.seller.accountId;
    final buyerId = market.buyer.accountId;
    final issuerId = market.issuer.accountId;
    final signers = [market.seller, market.buyer];
    final creation = await submit(
      _sdk,
      [
        _sellOffer(iom, '100', '0.5').build(),
        CreatePassiveSellOfferOperationBuilder(
          iom,
          Asset.NATIVE,
          '100',
          '0.25',
        ).build(),
        BeginSponsoringFutureReservesOperationBuilder(
          sellerId,
        ).setSourceAccount(issuerId).build(),
        _sellOffer(iom, '100', '0.4').build(),
        EndSponsoringFutureReservesOperationBuilder().build(),
        _buyOffer(iom, '80', '0.125').setSourceAccount(buyerId).build(),
      ],
      source: market.sellerAccount,
      signers: [...signers, market.issuer],
    );
    await readIngested(() => _sdk.transactions.transaction(creation.hash));

    _OfferFacts sellerOffer(
      Price priceR,
      String price, {
      String amount = '100.0000000',
      String? sponsor,
      required TransactionResponse changedBy,
    }) => (
      seller: sellerId,
      selling: iom,
      buying: Asset.NATIVE,
      amount: amount,
      priceR: priceR,
      price: price,
      sponsor: sponsor,
      lastModifiedLedger: changedBy.ledger,
    );
    // The network stores a buy offer as the sell offer of the other asset:
    // 80 IOM at 1/8 are 10 XLM at 8/1.
    _OfferFacts buyerOffer(
      String amount, {
      required TransactionResponse changedBy,
    }) => (
      seller: buyerId,
      selling: Asset.NATIVE,
      buying: iom,
      amount: amount,
      priceR: Price(8, 1),
      price: '8.0000000',
      sponsor: null,
      lastModifiedLedger: changedBy.ledger,
    );
    final atHalf = sellerOffer(Price(1, 2), '0.5000000', changedBy: creation);
    final atQuarter = sellerOffer(
      Price(1, 4),
      '0.2500000',
      changedBy: creation,
    );
    final sponsored = sellerOffer(
      Price(2, 5),
      '0.4000000',
      sponsor: issuerId,
      changedBy: creation,
    );

    final firstPage = await _sdk.offers.forAccount(sellerId).limit(2).execute();
    expect(firstPage.records.map(_offerFacts), [atHalf, atQuarter]);
    final secondPage = (await firstPage.getNextPage(_sdk.httpClient))!;
    expect(secondPage.records.map(_offerFacts), [sponsored]);
    final thirdPage = (await secondPage.getNextPage(_sdk.httpClient))!;
    expect(thirdPage.records, isEmpty);

    OffersRequestBuilder iomForXlm() =>
        _sdk.offers.forSellingAsset(iom).forBuyingAsset(Asset.NATIVE);
    final byAssets = await iomForXlm().execute();
    expect(byAssets.records.map(_offerFacts), [atHalf, atQuarter, sponsored]);
    final bySponsor = await iomForXlm().forSponsor(issuerId).execute();
    expect(bySponsor.records.map(_offerFacts), [sponsored]);
    final xlmForIom = await _sdk.offers
        .forSellingAsset(Asset.NATIVE)
        .forBuyingAsset(iom)
        .execute();
    expect(xlmForIom.records.map(_offerFacts), [
      buyerOffer('10.0000000', changedBy: creation),
    ]);

    final [halfId, quarterId] = [
      for (final offer in firstPage.records) offer.id,
    ];
    final buyerOfferId = xlmForIom.records.single.id;
    final byId = await _sdk.offers.offer(quarterId);
    expect(byId.id, quarterId);
    expect(_offerFacts(byId), atQuarter);

    final orderBook = await _sdk.orderBook
        .sellingAsset(iom)
        .buyingAsset(Asset.NATIVE)
        .execute();
    expect(orderBook.base, iom);
    expect(orderBook.counter, Asset.NATIVE);
    expect(_levels(orderBook.asks), [
      ('100.0000000', Price(1, 4), '0.2500000'),
      ('100.0000000', Price(2, 5), '0.4000000'),
      ('100.0000000', Price(1, 2), '0.5000000'),
    ]);
    // The amount of a bid is in the asset the bidder pays with, here XLM.
    expect(_levels(orderBook.bids), [('10.0000000', Price(1, 8), '0.1250000')]);

    final change = await submit(
      _sdk,
      [
        _sellOffer(iom, '200', '0.3').setOfferId(halfId).build(),
        _buyOffer(
          iom,
          '160',
          '0.125',
        ).setOfferId(buyerOfferId).setSourceAccount(buyerId).build(),
      ],
      source: market.sellerAccount,
      signers: signers,
    );
    for (final (id, facts) in [
      (
        halfId,
        sellerOffer(
          Price(3, 10),
          '0.3000000',
          amount: '200.0000000',
          changedBy: change,
        ),
      ),
      (buyerOfferId, buyerOffer('20.0000000', changedBy: change)),
    ]) {
      final changed = await readIngested(
        () => _sdk.offers.offer(id),
        ledgerOf: (offer) => offer.lastModifiedLedger,
        atLeast: change.ledger,
      );
      expect(changed.id, id);
      expect(_offerFacts(changed), facts);
    }

    // An amount of 0 deletes an offer.
    final deletion = await submit(
      _sdk,
      [
        _sellOffer(iom, '0', '0.25').setOfferId(quarterId).build(),
        _buyOffer(
          iom,
          '0',
          '0.125',
        ).setOfferId(buyerOfferId).setSourceAccount(buyerId).build(),
      ],
      source: market.sellerAccount,
      signers: signers,
    );
    await readIngested(
      () => _sdk.accounts.account(sellerId),
      ledgerOf: (account) => account.lastModifiedLedger,
      atLeast: deletion.ledger,
    );
    await expectLater(_sdk.offers.offer(quarterId), throwsNotFound);
    await expectLater(_sdk.offers.offer(buyerOfferId), throwsNotFound);
  });

  test('streams deliver a new offer and the changed order book', () async {
    final market = await _createMarket();
    final sellerId = market.seller.accountId;

    // Horizon turns the cursor "now" into an ID of the transaction order.
    // Offers are counted separately and their IDs are smaller, so a stream with
    // that cursor stays silent.
    final offersFromNow = <OfferResponse>[];
    final fromNow = _sdk.offers
        .forAccount(sellerId)
        .cursor('now')
        .stream()
        .listen(offersFromNow.add);
    final orderBooks = StreamIterator(
      _sdk.orderBook
          .sellingAsset(market.iom)
          .buyingAsset(Asset.NATIVE)
          .stream(),
    );
    // Horizon sends the empty book again when the connection is opened again.
    Future<bool> moveToBookWithAsks() async {
      while (await orderBooks.moveNext()) {
        if (orderBooks.current.asks.isNotEmpty) return true;
      }
      return false;
    }

    try {
      expect(await orderBooks.moveNext().timeout(_streamLimit), isTrue);
      expect(orderBooks.current.asks, isEmpty);
      expect(orderBooks.current.bids, isEmpty);

      // Without a cursor the stream starts with the first offer of the account,
      // so it does not matter whether it opens before the offer exists.
      final (transaction, offer) = await (
        submit(
          _sdk,
          [_sellOffer(market.iom, '100', '0.25').build()],
          source: market.sellerAccount,
          signers: [market.seller],
        ),
        _sdk.offers.forAccount(sellerId).stream().timeout(_streamLimit).first,
      ).wait;
      expect(_offerFacts(offer), (
        seller: sellerId,
        selling: market.iom,
        buying: Asset.NATIVE,
        amount: '100.0000000',
        priceR: Price(1, 4),
        price: '0.2500000',
        sponsor: null,
        lastModifiedLedger: transaction.ledger,
      ));

      expect(await moveToBookWithAsks().timeout(_streamLimit), isTrue);
      expect(_levels(orderBooks.current.asks), [
        ('100.0000000', Price(1, 4), '0.2500000'),
      ]);
      expect(orderBooks.current.bids, isEmpty);
      expect(offersFromNow, isEmpty);
    } finally {
      await orderBooks.cancel();
      await fromNow.cancel();
    }
  });

  test('trades are found by pair, account and offer and aggregated', () async {
    final market = await _createMarket();
    final iom = market.iom;
    final sellerId = market.seller.accountId;
    final buyerId = market.buyer.accountId;
    final creation = await submit(
      _sdk,
      [
        for (final price in ['0.25', '0.4'])
          _sellOffer(iom, '100', price).build(),
      ],
      source: market.sellerAccount,
      signers: [market.seller],
    );
    await readIngested(() => _sdk.transactions.transaction(creation.hash));
    final offers = await _sdk.offers.forAccount(sellerId).execute();
    final [quarterId, twoFifthsId] = [
      for (final offer in offers.records) offer.id,
    ];

    final purchase = await submit(
      _sdk,
      [_buyOffer(iom, '150', '0.5').setSourceAccount(buyerId).build()],
      source: market.sellerAccount,
      signers: [market.seller, market.buyer],
    );
    await readIngested(() => _sdk.transactions.transaction(purchase.hash));

    // The first operation of a transaction has the ID after that of the
    // transaction. The trades of an operation are counted from 0 on.
    final operationId = BigInt.parse(purchase.pagingToken) + BigInt.one;
    final tradeIds = ['$operationId-0', '$operationId-1'];
    // An offer that is filled at once gets no ID from the network. Horizon
    // makes one by setting bit 62 of the operation ID.
    final buyerOfferId = '${operationId | (BigInt.one << 62)}';

    final byPair = await _sdk.trades
        .baseAsset(iom)
        .counterAsset(Asset.NATIVE)
        .order(RequestBuilderOrder.ASC)
        .execute();
    expect(
      byPair.records.map(
        (trade) => (
          trade.id,
          trade.baseOfferId,
          trade.baseAmount,
          trade.counterAmount,
          trade.price,
        ),
      ),
      [
        // The purchase takes the cheapest offer first, at the offer's price.
        (tradeIds[0], quarterId, '100.0000000', '25.0000000', Price(1, 4)),
        (tradeIds[1], twoFifthsId, '50.0000000', '20.0000000', Price(2, 5)),
      ],
    );
    for (final trade in byPair.records) {
      expect(trade.tradeType, 'orderbook');
      expect(trade.baseIsSeller, isTrue);
      expect(trade.baseAccount, sellerId);
      expect(trade.baseAsset, iom);
      expect(trade.counterAccount, buyerId);
      expect(trade.counterOfferId, buyerOfferId);
      expect(trade.counterAsset, Asset.NATIVE);
    }

    Iterable<String> ids(Page<TradeResponse> page) =>
        page.records.map((trade) => trade.id);
    final byBuyer = await _sdk.trades
        .forAccount(buyerId)
        .order(RequestBuilderOrder.ASC)
        .execute();
    expect(ids(byBuyer), tradeIds);
    expect(ids(await _sdk.offers.trades(quarterId).execute()), [tradeIds[0]]);
    expect(ids(await _sdk.trades.offerId(quarterId).execute()), [tradeIds[0]]);
    // Without an asset pair in the query Horizon decides which side is the
    // base, so only the ID is compared.
    final streamed = await _sdk.offers
        .trades(quarterId)
        .stream()
        .timeout(_streamLimit)
        .first;
    expect(streamed.id, tradeIds[0]);

    final closeTime = DateTime.parse(purchase.createdAt);
    final dayStart = DateTime.utc(
      closeTime.year,
      closeTime.month,
      closeTime.day,
    ).millisecondsSinceEpoch;
    final aggregations = await _sdk
        .tradeAggregations(
          iom,
          Asset.NATIVE,
          dayStart,
          dayStart + Duration.millisecondsPerDay,
          Duration.millisecondsPerDay,
          0,
        )
        .execute();
    final day = aggregations.records.single;
    expect(day.timestamp, '$dayStart');
    expect(day.tradeCount, '2');
    expect(day.baseVolume, '150.0000000');
    expect(day.counterVolume, '45.0000000');
    // The average is weighted by volume: 45 XLM for 150 IOM.
    expect(day.avg, '0.3000000');
    expect((day.low, day.lowR), ('0.2500000', Price(1, 4)));
    expect((day.open, day.openR), ('0.2500000', Price(1, 4)));
    expect((day.high, day.highR), ('0.4000000', Price(2, 5)));
    expect((day.close, day.closeR), ('0.4000000', Price(2, 5)));
  });

  test('path payments take the path that the search finds', () async {
    final iomIssuer = KeyPair.random();
    final eurIssuer = KeyPair.random();
    final maker = KeyPair.random();
    await fundAll(_sdk, [iomIssuer, eurIssuer, maker]);
    final iom = AssetTypeCreditAlphaNum4('IOM', iomIssuer.accountId);
    final eur = AssetTypeCreditAlphaNum4('EUR', eurIssuer.accountId);
    await submit(
      _sdk,
      [
        ChangeTrustOperationBuilder(iom, '1000').build(),
        ChangeTrustOperationBuilder(eur, '1000').build(),
        PaymentOperationBuilder(
          maker.accountId,
          eur,
          '1000',
        ).setSourceAccount(eurIssuer.accountId).build(),
        ManageSellOfferOperationBuilder(Asset.NATIVE, iom, '100', '1').build(),
        ManageSellOfferOperationBuilder(
          eur,
          Asset.NATIVE,
          '1000',
          '0.5',
        ).build(),
      ],
      source: await _sdk.accounts.account(maker.accountId),
      signers: [maker, eurIssuer],
    );

    // Funding after the offers gives the order book of the path search time to
    // take them in.
    final (sender, receiver) = await twoFundedKeyPairs(_sdk);
    final senderId = sender.accountId;
    final receiverId = receiver.accountId;
    final senderAccount = await _sdk.accounts.account(senderId);
    final preparation = await submit(
      _sdk,
      [
        ChangeTrustOperationBuilder(iom, '1000').build(),
        ChangeTrustOperationBuilder(
          eur,
          '1000',
        ).setSourceAccount(receiverId).build(),
        PaymentOperationBuilder(
          senderId,
          iom,
          '100',
        ).setSourceAccount(iomIssuer.accountId).build(),
      ],
      source: senderAccount,
      signers: [sender, receiver, iomIssuer],
    );
    await readIngested(() => _sdk.transactions.transaction(preparation.hash));

    // 10 IOM buy 10 XLM at 1, and 10 XLM buy 20 EUR at 0.5.
    final tenIom = ('10.0000000', iom);
    final tenXlm = ('10.0000000', Asset.NATIVE);
    final twentyEur = ('20.0000000', eur);
    final iomToEur = _isPath(tenIom, twentyEur, through: [Asset.NATIVE]);
    final iomToXlm = _isPath(tenIom, tenXlm, through: []);
    final xlmToEur = _isPath(tenXlm, twentyEur, through: []);

    StrictSendPathsRequestBuilder send() =>
        _sdk.strictSendPaths.sourceAsset(iom).sourceAmount('10');
    StrictReceivePathsRequestBuilder receive() =>
        _sdk.strictReceivePaths.destinationAsset(eur).destinationAmount('20');
    expect(await awaitPaths(send().destinationAssets([eur]).execute), [
      iomToEur,
    ]);
    expect(await awaitPaths(receive().sourceAssets([iom]).execute), [iomToEur]);
    // An account stands for all assets it holds or trusts, XLM among them.
    expect(
      await awaitPaths(send().destinationAccount(receiverId).execute),
      unorderedMatches([iomToEur, iomToXlm]),
    );
    expect(
      await awaitPaths(receive().sourceAccount(senderId).execute),
      unorderedMatches([iomToEur, xlmToEur]),
    );

    const senderMuxedId = '1234567890';
    const receiverMuxedId = '9919191919';
    final muxedSender = MuxedAccount(senderId, BigInt.parse(senderMuxedId));
    final muxedReceiver = MuxedAccount(
      receiverId,
      BigInt.parse(receiverMuxedId),
    );
    final payments = await submit(
      _sdk,
      [
        PathPaymentStrictSendOperationBuilder.forMuxedDestinationAccount(
          iom,
          '10',
          muxedReceiver,
          eur,
          '19',
        ).setPath([Asset.NATIVE]).setMuxedSourceAccount(muxedSender).build(),
        PathPaymentStrictReceiveOperationBuilder.forMuxedDestinationAccount(
          iom,
          '11',
          muxedReceiver,
          eur,
          '20',
        ).setPath([Asset.NATIVE]).setMuxedSourceAccount(muxedSender).build(),
      ],
      source: senderAccount,
      signers: [sender],
    );
    for (final (accountId, asset, balance) in [
      (senderId, iom, '80.0000000'),
      (receiverId, eur, '40.0000000'),
    ]) {
      final account = await readIngested(
        () => _sdk.accounts.account(accountId),
        ledgerOf: (account) => balanceOf(account, asset)!.lastModifiedLedger!,
        atLeast: payments.ledger,
      );
      expect(balanceOf(account, asset)!.balance, balance);
    }

    final operations = await _sdk.operations
        .forTransaction(payments.hash)
        .order(RequestBuilderOrder.ASC)
        .execute();
    final [
      sent as PathPaymentStrictSendOperationResponse,
      received as PathPaymentStrictReceiveOperationResponse,
    ] = operations.records;
    expect(sent.from, senderId);
    expect(sent.fromMuxed, muxedSender.accountId);
    expect(sent.fromMuxedId, senderMuxedId);
    expect(sent.to, receiverId);
    expect(sent.toMuxed, muxedReceiver.accountId);
    expect(sent.toMuxedId, receiverMuxedId);
    expect((sent.sourceAmount, sent.sourceAsset), tenIom);
    expect((sent.amount, sent.asset), twentyEur);
    expect(sent.destinationMin, '19.0000000');
    expect(sent.path, [Asset.NATIVE]);
    expect(received.from, senderId);
    expect(received.fromMuxed, muxedSender.accountId);
    expect(received.fromMuxedId, senderMuxedId);
    expect(received.to, receiverId);
    expect(received.toMuxed, muxedReceiver.accountId);
    expect(received.toMuxedId, receiverMuxedId);
    expect((received.sourceAmount, received.sourceAsset), tenIom);
    expect((received.amount, received.asset), twentyEur);
    expect(received.sourceMax, '11.0000000');
    expect(received.path, [Asset.NATIVE]);
  });
}

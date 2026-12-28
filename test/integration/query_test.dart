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

  test('test query offers and order book', () async {
    KeyPair issuerKeipair = KeyPair.random();
    KeyPair buyerKeipair = KeyPair.random();

    String issuerAccountId = issuerKeipair.accountId;
    String buyerAccountId = buyerKeipair.accountId;

    await fundTestAccountAndAwaitVisibility(
      buyerAccountId,
      horizon: sdk,
      useFuturenet: testOn != 'testnet',
    );

    AccountResponse buyerAccount = await sdk.accounts.account(buyerAccountId);
    CreateAccountOperationBuilder caob = CreateAccountOperationBuilder(
      issuerAccountId,
      "10",
    );
    Transaction transaction = TransactionBuilder(
      buyerAccount,
    ).addOperation(caob.build()).build();
    transaction.sign(buyerKeipair, network);
    SubmitTransactionResponse response = await sdk.submitTransaction(
      transaction,
    );
    assert(response.success);
    TestUtils.resultDeAndEncodingTest(transaction, response);

    String assetCode = "ASTRO";

    Asset astroDollar = AssetTypeCreditAlphaNum12(assetCode, issuerAccountId);

    ChangeTrustOperationBuilder ctob = ChangeTrustOperationBuilder(
      astroDollar,
      "10000",
    );
    transaction = TransactionBuilder(
      buyerAccount,
    ).addOperation(ctob.build()).build();
    transaction.sign(buyerKeipair, network);

    response = await sdk.submitTransaction(transaction);
    assert(response.success);
    TestUtils.resultDeAndEncodingTest(transaction, response);

    String amountBuying = "100";
    String price = "0.5";

    ManageBuyOfferOperation ms = ManageBuyOfferOperationBuilder(
      Asset.NATIVE,
      astroDollar,
      amountBuying,
      price,
    ).build();
    transaction = TransactionBuilder(buyerAccount).addOperation(ms).build();
    transaction.sign(buyerKeipair, network);
    response = await sdk.submitTransaction(transaction);
    assert(response.success);
    TestUtils.resultDeAndEncodingTest(transaction, response);

    var offers =
        (await sdk.offers.forAccount(buyerAccountId).execute()).records;
    assert(offers.length == 1);
    OfferResponse offer = offers.first;
    assert(offer.buying == astroDollar);
    assert(offer.selling == Asset.NATIVE);

    double offerAmount = double.parse(offer.amount);
    double offerPrice = double.parse(offer.price);
    double buyingAmount = double.parse(amountBuying);

    assert((offerAmount * offerPrice).round() == buyingAmount);

    assert(offer.seller == buyerKeipair.accountId);

    offers = (await sdk.offers.forBuyingAsset(astroDollar).execute()).records;
    assert(offers.length == 1);
    OfferResponse offer2 = offers.first;
    assert(offer.id == offer2.id);

    OrderBookResponse orderBook = await sdk.orderBook
        .buyingAsset(astroDollar)
        .sellingAsset(Asset.NATIVE)
        .limit(1)
        .execute();
    offerAmount = double.parse(orderBook.asks.first.amount);
    offerPrice = double.parse(orderBook.asks.first.price);

    assert((offerAmount * offerPrice).round() == buyingAmount);

    Asset? base = orderBook.base;
    Asset? counter = orderBook.counter;

    assert(base is AssetTypeNative);
    assert(counter is AssetTypeCreditAlphaNum12);

    AssetTypeCreditAlphaNum12? counter12 = counter as AssetTypeCreditAlphaNum12;
    assert(counter12.code == assetCode);
    assert(counter12.issuerId == issuerAccountId);

    orderBook = await sdk.orderBook
        .buyingAsset(Asset.NATIVE)
        .sellingAsset(astroDollar)
        .limit(1)
        .execute();
    offerAmount = double.parse(orderBook.bids.first.amount);
    offerPrice = double.parse(orderBook.bids.first.price);

    assert((offerAmount * offerPrice).round() == 25);

    base = orderBook.base;
    counter = orderBook.counter;

    assert(counter is AssetTypeNative);
    assert(base is AssetTypeCreditAlphaNum12);

    AssetTypeCreditAlphaNum12 base12 = base as AssetTypeCreditAlphaNum12;
    assert(base12.code == assetCode);
    assert(base12.issuerId == issuerAccountId);
  });

  test('query: strict send path, strict receive path, trades', () async {
    KeyPair keyPairA = KeyPair.random();
    String accountAId = keyPairA.accountId;
    await fundTestAccountAndAwaitVisibility(
      accountAId,
      horizon: sdk,
      useFuturenet: testOn != 'testnet',
    );
    AccountResponse accountA = await sdk.accounts.account(keyPairA.accountId);

    KeyPair keyPairC = KeyPair.random();
    KeyPair keyPairB = KeyPair.random();
    KeyPair keyPairD = KeyPair.random();
    KeyPair keyPairE = KeyPair.random();
    String accountCId = keyPairC.accountId;
    String accountBId = keyPairB.accountId;
    String accountDId = keyPairD.accountId;
    String accountEId = keyPairE.accountId;

    // fund account C.
    Transaction transaction = new TransactionBuilder(accountA)
        .addOperation(
          new CreateAccountOperationBuilder(accountCId, "10").build(),
        )
        .addOperation(
          new CreateAccountOperationBuilder(accountBId, "10").build(),
        )
        .addOperation(
          new CreateAccountOperationBuilder(accountDId, "10").build(),
        )
        .addOperation(
          new CreateAccountOperationBuilder(accountEId, "10").build(),
        )
        .build();
    transaction.sign(keyPairA, network);

    SubmitTransactionResponse response = await sdk.submitTransaction(
      transaction,
    );
    assert(response.success);
    TestUtils.resultDeAndEncodingTest(transaction, response);

    AccountResponse accountC = await sdk.accounts.account(accountCId);
    AccountResponse accountB = await sdk.accounts.account(accountBId);
    AccountResponse accountD = await sdk.accounts.account(accountDId);
    AccountResponse accountE = await sdk.accounts.account(accountEId);

    Asset iomAsset = AssetTypeCreditAlphaNum4("IOM", keyPairA.accountId);
    Asset ecoAsset = AssetTypeCreditAlphaNum4("ECO", keyPairA.accountId);
    Asset moonAsset = AssetTypeCreditAlphaNum4("MOON", keyPairA.accountId);
    ChangeTrustOperationBuilder ctIOMOp = ChangeTrustOperationBuilder(
      iomAsset,
      "200999",
    );
    ChangeTrustOperationBuilder ctECOOp = ChangeTrustOperationBuilder(
      ecoAsset,
      "200999",
    );
    ChangeTrustOperationBuilder ctMOONOp = ChangeTrustOperationBuilder(
      moonAsset,
      "200999",
    );

    transaction = new TransactionBuilder(
      accountC,
    ).addOperation(ctIOMOp.build()).build();
    transaction.sign(keyPairC, network);

    response = await sdk.submitTransaction(transaction);
    assert(response.success);
    TestUtils.resultDeAndEncodingTest(transaction, response);

    transaction = new TransactionBuilder(
      accountB,
    ).addOperation(ctIOMOp.build()).addOperation(ctECOOp.build()).build();
    transaction.sign(keyPairB, network);

    response = await sdk.submitTransaction(transaction);
    assert(response.success);
    TestUtils.resultDeAndEncodingTest(transaction, response);

    transaction = new TransactionBuilder(
      accountD,
    ).addOperation(ctECOOp.build()).addOperation(ctMOONOp.build()).build();
    transaction.sign(keyPairD, network);

    response = await sdk.submitTransaction(transaction);
    assert(response.success);
    TestUtils.resultDeAndEncodingTest(transaction, response);

    transaction = new TransactionBuilder(
      accountE,
    ).addOperation(ctMOONOp.build()).build();
    transaction.sign(keyPairE, network);

    response = await sdk.submitTransaction(transaction);
    assert(response.success);
    TestUtils.resultDeAndEncodingTest(transaction, response);

    transaction = new TransactionBuilder(accountA)
        .addOperation(
          PaymentOperationBuilder(accountCId, iomAsset, "100").build(),
        )
        .addOperation(
          PaymentOperationBuilder(accountBId, iomAsset, "100").build(),
        )
        .addOperation(
          PaymentOperationBuilder(accountBId, ecoAsset, "100").build(),
        )
        .addOperation(
          PaymentOperationBuilder(accountDId, moonAsset, "100").build(),
        )
        .build();
    transaction.sign(keyPairA, network);

    response = await sdk.submitTransaction(transaction);
    assert(response.success);
    TestUtils.resultDeAndEncodingTest(transaction, response);

    ManageSellOfferOperation sellOfferOp = ManageSellOfferOperationBuilder(
      ecoAsset,
      iomAsset,
      "100",
      "0.5",
    ).build();
    transaction = new TransactionBuilder(
      accountB,
    ).addOperation(sellOfferOp).build();
    transaction.sign(keyPairB, network);

    response = await sdk.submitTransaction(transaction);
    assert(response.success);
    TestUtils.resultDeAndEncodingTest(transaction, response);

    sellOfferOp = ManageSellOfferOperationBuilder(
      moonAsset,
      ecoAsset,
      "100",
      "0.5",
    ).build();
    transaction = new TransactionBuilder(
      accountD,
    ).addOperation(sellOfferOp).build();
    transaction.sign(keyPairD, network);

    response = await sdk.submitTransaction(transaction);
    assert(response.success);
    TestUtils.resultDeAndEncodingTest(transaction, response);

    bool exceptionThrown = false;
    List<Asset> destinationAssets = [moonAsset];
    try {
      await sdk.strictSendPaths
          .sourceAsset(iomAsset)
          .sourceAmount("10")
          .destinationAccount(accountEId)
          .destinationAssets(destinationAssets)
          .execute();
    } catch (exception) {
      exceptionThrown = true;
    }
    assert(exceptionThrown);

    await Future.delayed(const Duration(seconds: 3), () {});

    Page<PathResponse> strictSendPaths = await sdk.strictSendPaths
        .sourceAsset(iomAsset)
        .sourceAmount("10")
        .destinationAccount(accountEId)
        .execute();
    assert(strictSendPaths.records.length > 0);

    PathResponse pathResponse = strictSendPaths.records.first;
    assert(double.parse(pathResponse.destinationAmount) == 40);
    assert(pathResponse.destinationAssetType == "credit_alphanum4");
    assert(pathResponse.destinationAssetCode == "MOON");
    assert(pathResponse.destinationAssetIssuer == accountAId);

    assert(double.parse(pathResponse.sourceAmount) == 10);
    assert(pathResponse.sourceAssetType == "credit_alphanum4");
    assert(pathResponse.sourceAssetCode == "IOM");
    assert(pathResponse.sourceAssetIssuer == accountAId);

    assert(pathResponse.path.length > 0);
    Asset? pathAsset = pathResponse.path.first;
    assert(pathAsset == ecoAsset);

    strictSendPaths = await sdk.strictSendPaths
        .sourceAsset(iomAsset)
        .sourceAmount("10")
        .destinationAssets(destinationAssets)
        .execute();
    assert(strictSendPaths.records.length > 0);

    pathResponse = strictSendPaths.records.first;
    assert(double.parse(pathResponse.destinationAmount) == 40);
    assert(pathResponse.destinationAssetType == "credit_alphanum4");
    assert(pathResponse.destinationAssetCode == "MOON");
    assert(pathResponse.destinationAssetIssuer == accountAId);

    assert(double.parse(pathResponse.sourceAmount) == 10);
    assert(pathResponse.sourceAssetType == "credit_alphanum4");
    assert(pathResponse.sourceAssetCode == "IOM");
    assert(pathResponse.sourceAssetIssuer == accountAId);

    assert(pathResponse.path.length > 0);
    pathAsset = pathResponse.path.first;
    assert(pathAsset == ecoAsset);

    List<Asset> path = pathResponse.path;

    PathPaymentStrictSendOperation strictSend =
        PathPaymentStrictSendOperationBuilder(
          iomAsset,
          "10",
          accountEId,
          moonAsset,
          "38",
        ).setPath(path).build();
    transaction = new TransactionBuilder(
      accountC,
    ).addOperation(strictSend).build();
    transaction.sign(keyPairC, network);
    response = await sdk.submitTransaction(transaction);
    assert(response.success);
    TestUtils.resultDeAndEncodingTest(transaction, response);

    bool found = false;
    accountE = await sdk.accounts.account(accountEId);
    for (Balance balance in accountE.balances) {
      if (balance.assetType != Asset.TYPE_NATIVE &&
          balance.assetCode == "MOON") {
        assert(double.parse(balance.balance) > 39);
        found = true;
        break;
      }
    }
    assert(found);

    bool tradeExecuted = false;
    // Stream trades.
    var subscription = sdk.trades
        .forAccount(accountBId)
        .cursor("now")
        .stream()
        .listen((response) {
          tradeExecuted = true;
          assert(response.baseAccount == accountBId);
        });

    exceptionThrown = false;
    List<Asset> sourceAssets = [iomAsset];
    try {
      await sdk.strictReceivePaths
          .destinationAsset(moonAsset)
          .destinationAmount("8")
          .sourceAssets(sourceAssets)
          .sourceAccount(accountCId)
          .execute();
    } catch (exception) {
      exceptionThrown = true;
    }
    assert(exceptionThrown);

    Page<PathResponse> strictReceivePaths = await sdk.strictReceivePaths
        .destinationAsset(moonAsset)
        .destinationAmount("8")
        .sourceAssets(sourceAssets)
        .execute();
    assert(strictReceivePaths.records.length > 0);

    pathResponse = strictReceivePaths.records.first;
    assert(double.parse(pathResponse.destinationAmount) == 8);
    assert(pathResponse.destinationAssetType == "credit_alphanum4");
    assert(pathResponse.destinationAssetCode == "MOON");
    assert(pathResponse.destinationAssetIssuer == accountAId);

    assert(double.parse(pathResponse.sourceAmount) == 2);
    assert(pathResponse.sourceAssetType == "credit_alphanum4");
    assert(pathResponse.sourceAssetCode == "IOM");
    assert(pathResponse.sourceAssetIssuer == accountAId);

    assert(pathResponse.path.length > 0);
    pathAsset = pathResponse.path.first;
    assert(pathAsset == ecoAsset);

    strictReceivePaths = await sdk.strictReceivePaths
        .destinationAsset(moonAsset)
        .destinationAmount("8")
        .sourceAccount(accountCId)
        .execute();
    assert(strictReceivePaths.records.length > 0);

    pathResponse = strictReceivePaths.records.first;
    assert(double.parse(pathResponse.destinationAmount) == 8);
    assert(pathResponse.destinationAssetType == "credit_alphanum4");
    assert(pathResponse.destinationAssetCode == "MOON");
    assert(pathResponse.destinationAssetIssuer == accountAId);

    assert(double.parse(pathResponse.sourceAmount) == 2);
    assert(pathResponse.sourceAssetType == "credit_alphanum4");
    assert(pathResponse.sourceAssetCode == "IOM");
    assert(pathResponse.sourceAssetIssuer == accountAId);

    assert(pathResponse.path.length > 0);
    pathAsset = pathResponse.path.first;
    assert(pathAsset == ecoAsset);

    path = pathResponse.path;

    PathPaymentStrictReceiveOperation strictReceive =
        PathPaymentStrictReceiveOperationBuilder(
          iomAsset,
          "2",
          accountEId,
          moonAsset,
          "8",
        ).setPath(path).build();
    transaction = new TransactionBuilder(
      accountC,
    ).addOperation(strictReceive).build();
    transaction.sign(keyPairC, network);
    response = await sdk.submitTransaction(transaction);
    assert(response.success);
    TestUtils.resultDeAndEncodingTest(transaction, response);

    found = false;
    accountE = await sdk.accounts.account(accountEId);
    for (Balance balance in accountE.balances) {
      if (balance.assetType != Asset.TYPE_NATIVE &&
          balance.assetCode == "MOON") {
        assert(double.parse(balance.balance) > 47);
        found = true;
        break;
      }
    }
    assert(found);

    Page<TradeResponse> trades = await sdk.trades
        .forAccount(accountBId)
        .execute();
    assert(trades.records.length == 2);
    TradeResponse trade = trades.records.first;

    assert(trade.baseIsSeller);
    assert(trade.baseAccount == accountBId);
    assert(double.parse(trade.baseAmount) == 20);
    assert(trade.baseAssetType == "credit_alphanum4");
    assert(trade.baseAssetCode == "ECO");
    assert(trade.baseAssetIssuer == accountAId);

    assert(trade.counterAccount == accountCId);
    assert(trade.counterOfferId != null);
    assert(double.parse(trade.counterAmount) == 10);
    assert(trade.counterAssetType == "credit_alphanum4");
    assert(trade.counterAssetCode == "IOM");
    assert(trade.counterAssetIssuer == accountAId);
    assert(trade.price.numerator == 1);
    assert(trade.price.denominator == 2);

    trade = trades.records.last;

    assert(trade.baseIsSeller);
    assert(trade.baseAccount == accountBId);
    assert(double.parse(trade.baseAmount) == 4);
    assert(trade.baseAssetType == "credit_alphanum4");
    assert(trade.baseAssetCode == "ECO");
    assert(trade.baseAssetIssuer == accountAId);

    assert(trade.counterAccount == accountCId);
    assert(trade.counterOfferId != null);
    assert(double.parse(trade.counterAmount) == 2);
    assert(trade.counterAssetType == "credit_alphanum4");
    assert(trade.counterAssetCode == "IOM");
    assert(trade.counterAssetIssuer == accountAId);
    assert(trade.price.numerator == 1);
    assert(trade.price.denominator == 2);

    // wait 3 seconds for the trades event.
    await Future.delayed(const Duration(seconds: 10), () {});
    subscription.cancel();
    assert(tradeExecuted);
  });
}

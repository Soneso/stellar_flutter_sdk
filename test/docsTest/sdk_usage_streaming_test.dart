@Timeout(Duration(minutes: 6))
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../integration/horizon_test_support.dart';

final _sdk = StellarSDK.TESTNET;

/// How long a test waits for what a stream has to deliver.
const _streamLimit = Duration(seconds: 60);

/// The first event of [stream], whose subscription ends with it.
Future<T> _firstOf<T>(Stream<T> stream) => stream.timeout(_streamLimit).first;

void main() {
  // documentation/sdk-usage.md, "Stream Payments", "Stream Transactions",
  // "Stream Operations", "Stream Effects"
  test('streams what a payment does to an account', () async {
    final (senderKeyPair, receiverKeyPair) = await twoFundedKeyPairs(_sdk);
    final senderId = senderKeyPair.accountId;
    final receiverId = receiverKeyPair.accountId;
    final senderAccount = await _sdk.accounts.account(senderId);

    // Each stream starts after the last record of the account's creation, so it
    // does not matter whether it opens before the payment.
    const newestFirst = RequestBuilderOrder.DESC;
    final (
      lastPayments,
      lastTransactions,
      lastOperations,
      lastEffects,
    ) = await (
      _sdk.payments.forAccount(receiverId).order(newestFirst).execute(),
      _sdk.transactions.forAccount(receiverId).order(newestFirst).execute(),
      _sdk.operations.forAccount(receiverId).order(newestFirst).execute(),
      _sdk.effects.forAccount(receiverId).order(newestFirst).execute(),
    ).wait;
    final (submitted, payment, transaction, operation, effect) = await (
      submit(
        _sdk,
        [PaymentOperationBuilder(receiverId, Asset.NATIVE, '10').build()],
        source: senderAccount,
        signers: [senderKeyPair],
      ),
      _firstOf(
        _sdk.payments
            .forAccount(receiverId)
            .cursor(lastPayments.records.first.pagingToken)
            .stream(),
      ),
      _firstOf(
        _sdk.transactions
            .forAccount(receiverId)
            .cursor(lastTransactions.records.first.pagingToken)
            .stream(),
      ),
      _firstOf(
        _sdk.operations
            .forAccount(receiverId)
            .cursor(lastOperations.records.first.pagingToken)
            .stream(),
      ),
      _firstOf(
        _sdk.effects
            .forAccount(receiverId)
            .cursor(lastEffects.records.first.pagingToken)
            .stream(),
      ),
    ).wait;

    payment as PaymentOperationResponse;
    expect(payment.transactionHash, submitted.hash);
    expect((payment.amount, payment.from), ('10.0000000', senderId));
    expect(transaction.hash, submitted.hash);
    expect(transaction.operationCount, 1);
    expect(operation.id, payment.id);
    expect(operation.type, 'payment');
    effect as AccountCreditedEffectResponse;
    expect((effect.account, effect.amount), (receiverId, '10.0000000'));
  });

  // documentation/sdk-usage.md, "Stream Ledgers"
  test('streams each ledger after the last known one', () async {
    final newest = await _sdk.ledgers
        .order(RequestBuilderOrder.DESC)
        .limit(1)
        .execute();
    final known = newest.records.single;

    final [first, second] = await _sdk.ledgers
        .cursor(known.pagingToken)
        .stream()
        .timeout(_streamLimit)
        .take(2)
        .toList();

    expect(first.sequence, known.sequence + 1);
    expect(first.prevHash, known.hash);
    expect(second.sequence, first.sequence + 1);
    expect(second.prevHash, first.hash);
  });

  // documentation/sdk-usage.md, "Stream Trades", "Stream Order Book",
  // "Stream Offers"
  test('streams the offer, the order book and the trade of a market', () async {
    final (makerKeyPair, issuerKeyPair) = await twoFundedKeyPairs(_sdk);
    final makerId = makerKeyPair.accountId;
    final issuerId = issuerKeyPair.accountId;
    final makerAccount = await _sdk.accounts.account(makerId);
    final usdAsset = Asset.createNonNativeAsset('USD', issuerId);

    // The order book sends a state and repeats it when the connection is opened
    // again, so only changes count.
    final bookSizes = StreamIterator(
      _sdk.orderBook
          .sellingAsset(Asset.NATIVE)
          .buyingAsset(usdAsset)
          .stream()
          .map((book) => (bids: book.bids.length, asks: book.asks.length))
          .distinct(),
    );
    addTearDown(bookSizes.cancel);
    expect(await bookSizes.moveNext().timeout(_streamLimit), isTrue);
    expect(bookSizes.current, (bids: 0, asks: 0));

    // Horizon turns the cursor "now" into an ID of the transaction order.
    // Offers are counted separately, so with that cursor their stream stays
    // silent.
    final (_, offer) = await (
      submit(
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
      ),
      _firstOf(_sdk.offers.forAccount(makerId).stream()),
    ).wait;
    expect((offer.amount, offer.price), ('100.0000000', '0.2000000'));
    expect(await bookSizes.moveNext().timeout(_streamLimit), isTrue);
    expect(bookSizes.current, (bids: 0, asks: 1));

    final (fill, trade) = await (
      submit(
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
      ),
      _firstOf(_sdk.trades.forAccount(makerId).stream()),
    ).wait;
    // The ID of a trade is the ID of its operation, here the first one of the
    // transaction, with its position in the operation from 0 on.
    expect(trade.id, '${BigInt.parse(fill.pagingToken) + BigInt.one}-0');
    // Horizon decides which side of the trade is the base.
    expect([
      trade.baseAmount,
      trade.counterAmount,
    ], unorderedEquals(['100.0000000', '20.0000000']));
  });
}

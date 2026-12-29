@Timeout(Duration(minutes: 1))
import 'package:decimal/decimal.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import 'anchor_test_support.dart';

/// The anchor names no limits for the amount.
const _sellAmount = '5';

void main() {
  test('gets prices and a firm quote', () async {
    final service = await SEP38QuoteService.fromDomain(anchorDomain);

    final info = await service.info();
    final assets = [for (final asset in info.assets) asset.asset];
    final sellAsset = assets.first;
    final prices = await service.prices(
      sellAsset: sellAsset,
      sellAmount: _sellAmount,
    );
    final buyAsset = prices.buyAssets.first;
    expect(assets, contains(buyAsset.asset));
    expect(buyAsset.decimals, isNonNegative);
    expect(Decimal.parse(buyAsset.price), greaterThan(Decimal.zero));

    const context = 'sep6';
    final price = await service.price(
      context: context,
      sellAsset: sellAsset,
      buyAsset: buyAsset.asset,
      sellAmount: _sellAmount,
    );
    _expectPriceFormulas(price, sellAsset, buyAsset.decimals);

    final token = (await logInAtAnchor()).token;
    final expireAfter = DateTime.now().add(const Duration(minutes: 1));
    final quote = await service.postQuote(
      SEP38PostQuoteRequest(
        context: context,
        sellAsset: sellAsset,
        buyAsset: buyAsset.asset,
        sellAmount: _sellAmount,
        expireAfter: expireAfter,
      ),
      token,
    );
    expect(quote.sellAsset, sellAsset);
    expect(quote.buyAsset, buyAsset.asset);
    expect(quote.expiresAt.isBefore(expireAfter), isFalse);
    _expectPriceFormulas(
      SEP38PriceResponse(
        quote.totalPrice,
        quote.price,
        quote.sellAmount,
        quote.buyAmount,
        quote.fee,
      ),
      sellAsset,
      buyAsset.decimals,
    );

    final sameQuote = await service.getQuote(quote.id, token);
    expect(_valuesOf(sameQuote), _valuesOf(quote));
  });
}

/// Checks the price formulas of SEP-38 for a fee in the sell asset.
///
/// They hold up to the decimals of the buy asset, so each product of a price and
/// the buy amount can be off by the price of one unit of its last decimal.
void _expectPriceFormulas(
  SEP38PriceResponse exchange,
  String sellAsset,
  int buyDecimals,
) {
  final totalPrice = Decimal.parse(exchange.totalPrice);
  final price = Decimal.parse(exchange.price);
  final sold = Decimal.parse(exchange.sellAmount);
  final bought = Decimal.parse(exchange.buyAmount);
  final fee = Decimal.parse(exchange.fee.total);
  final buyUnit = Decimal.one.shift(-buyDecimals);

  expect(sold, Decimal.parse(_sellAmount));
  expect(exchange.fee.asset, sellAsset);
  expect(
    (totalPrice * bought - sold).abs(),
    lessThanOrEqualTo(totalPrice * buyUnit),
  );
  expect(
    (price * bought - (sold - fee)).abs(),
    lessThanOrEqualTo(price * buyUnit),
  );
}

List<Object?> _valuesOf(SEP38QuoteResponse quote) => [
  quote.id,
  quote.expiresAt,
  quote.totalPrice,
  quote.price,
  quote.sellAsset,
  quote.sellAmount,
  quote.buyAsset,
  quote.buyAmount,
  quote.fee.total,
  quote.fee.asset,
  for (final detail in quote.fee.details ?? const <SEP38FeeDetails>[]) ...[
    detail.name,
    detail.amount,
    detail.description,
  ],
];

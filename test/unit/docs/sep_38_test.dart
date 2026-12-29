import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../expectations.dart';
import '../recording_client.dart';

const quoteServer = 'https://anchor.example.com/sep38';
const usdc =
    'stellar:USDC:GA5ZSEJYB37JRC5AVCIA5MOP4RHTM335X2KGX3IHOJAPP5RE34K4KZVN';
const jwtToken = 'sep10-token';
const quoteId = 'de762cda-a193-4961-861e-57b31fed6eb3';

const infoJson =
    '''
{
  "assets": [
    {"asset": "$usdc"},
    {
      "asset": "iso4217:BRL",
      "country_codes": ["BR"],
      "sell_delivery_methods": [
        {"name": "ACH", "description": "Send BRL to the anchor's bank account."},
        {"name": "PIX", "description": "Send BRL by PIX."}
      ],
      "buy_delivery_methods": [
        {"name": "cash", "description": "Pick up cash BRL."}
      ]
    }
  ]
}''';

const pricesJson =
    '''
{
  "buy_assets": [
    {"asset": "$usdc", "price": "1.02", "decimals": 7},
    {"asset": "iso4217:BRL", "price": "0.18", "decimals": 2}
  ]
}''';

const feeJson = '''
{
  "total": "20.00",
  "asset": "iso4217:USD",
  "details": [
    {"name": "Service fee", "amount": "15.00"},
    {"name": "ACH fee", "amount": "5.00", "description": "Bank transfer."}
  ]
}''';

const priceJson =
    '''
{
  "total_price": "1.25",
  "price": "1.00",
  "sell_amount": "100",
  "buy_amount": "80",
  "fee": $feeJson
}''';

const quoteJson =
    '''
{
  "id": "$quoteId",
  "expires_at": "2024-02-01T10:40:14Z",
  "total_price": "1.25",
  "price": "1.00",
  "sell_asset": "iso4217:USD",
  "sell_amount": "100",
  "buy_asset": "$usdc",
  "buy_amount": "80",
  "fee": $feeJson
}''';

/// Compares [quote] with [quoteJson].
void expectQuote(SEP38QuoteResponse quote) {
  expect(quote.id, quoteId);
  expect(quote.expiresAt, DateTime.utc(2024, 2, 1, 10, 40, 14));
  expect(quote.totalPrice, '1.25');
  expect(quote.price, '1.00');
  expect(quote.sellAsset, 'iso4217:USD');
  expect(quote.sellAmount, '100');
  expect(quote.buyAsset, usdc);
  expect(quote.buyAmount, '80');
  expect(quote.fee.total, '20.00');
  expect(quote.fee.asset, 'iso4217:USD');
}

void main() {
  late RecordingClient client;
  late SEP38QuoteService quoteService;

  setUp(() {
    client = RecordingClient();
    quoteService = SEP38QuoteService(quoteServer, httpClient: client);
  });

  // documentation/sep/sep-38.md, "Quick example"
  test('finds the quote server by domain and gets assets and prices', () async {
    client.answer(
      'GET https://anchor.example.com/.well-known/stellar.toml',
      'ANCHOR_QUOTE_SERVER="$quoteServer"',
    );
    client.answer('GET $quoteServer/info', infoJson);
    client.answer('GET $quoteServer/prices', pricesJson);

    final quoteService = await SEP38QuoteService.fromDomain(
      'anchor.example.com',
      httpClient: client,
    );
    final info = await quoteService.info();
    final prices = await quoteService.prices(
      sellAsset: 'iso4217:USD',
      sellAmount: '100',
    );

    expect(info.assets.map((asset) => asset.asset), [usdc, 'iso4217:BRL']);
    expect(prices.buyAssets.map((asset) => asset.asset), [usdc, 'iso4217:BRL']);
    expect(prices.buyAssets.map((asset) => asset.price), ['1.02', '0.18']);

    expect(client.endpoints, [
      'GET https://anchor.example.com/.well-known/stellar.toml',
      'GET $quoteServer/info',
      'GET $quoteServer/prices',
    ]);
    expect(client.requests[1].headers['Authorization'], isNull);
    expect(client.requests[2].headers['Authorization'], isNull);
    expect(client.requests[2].url.queryParameters, {
      'sell_asset': 'iso4217:USD',
      'sell_amount': '100',
    });
  });

  // documentation/sep/sep-38.md, "Creating the service"
  test('sends the custom headers of the service', () async {
    client.answer('GET $quoteServer/info', infoJson);

    final quoteService = SEP38QuoteService(
      quoteServer,
      httpClient: client,
      httpRequestHeaders: {'X-App-Version': '1.0'},
    );
    await quoteService.info();

    expect(client.endpoints, ['GET $quoteServer/info']);
    expect(client.requests.single.headers['X-App-Version'], '1.0');
  });

  // documentation/sep/sep-38.md, "Getting available assets (GET /info)"
  test('gets countries and delivery methods of the assets', () async {
    client.answer('GET $quoteServer/info', infoJson);

    final info = await quoteService.info(jwtToken: jwtToken);

    final [stellarAsset, fiatAsset] = info.assets;
    expect(stellarAsset.countryCodes, isNull);
    expect(stellarAsset.sellDeliveryMethods, isNull);
    expect(stellarAsset.buyDeliveryMethods, isNull);
    expect(fiatAsset.countryCodes, ['BR']);
    expect(
      fiatAsset.sellDeliveryMethods!.map((m) => '${m.name}: ${m.description}'),
      ["ACH: Send BRL to the anchor's bank account.", 'PIX: Send BRL by PIX.'],
    );
    expect(
      fiatAsset.buyDeliveryMethods!.map((m) => '${m.name}: ${m.description}'),
      ['cash: Pick up cash BRL.'],
    );

    expectAuthorizedRequests(client, jwtToken, ['GET $quoteServer/info']);
  });

  // documentation/sep/sep-38.md, "Getting indicative prices (GET /prices)"
  test('gets prices with and without a delivery method', () async {
    client.answer('GET $quoteServer/prices', pricesJson);

    final prices = await quoteService.prices(
      sellAsset: 'iso4217:USD',
      sellAmount: '100',
      jwtToken: jwtToken,
    );
    await quoteService.prices(
      sellAsset: 'iso4217:BRL',
      sellAmount: '500',
      sellDeliveryMethod: 'PIX',
      countryCode: 'BR',
      jwtToken: jwtToken,
    );

    expect(prices.buyAssets.map((asset) => asset.decimals), [7, 2]);

    expectAuthorizedRequests(client, jwtToken, [
      'GET $quoteServer/prices',
      'GET $quoteServer/prices',
    ]);
    expect(client.requests.map((request) => request.url.queryParameters), [
      {'sell_asset': 'iso4217:USD', 'sell_amount': '100'},
      {
        'sell_asset': 'iso4217:BRL',
        'sell_amount': '500',
        'sell_delivery_method': 'PIX',
        'country_code': 'BR',
      },
    ]);
  });

  // documentation/sep/sep-38.md, "Getting a price for a specific pair (GET /price)"
  test('gets the price of a pair with its fee details', () async {
    client.answer('GET $quoteServer/price', priceJson);

    final price = await quoteService.price(
      context: 'sep6',
      sellAsset: 'iso4217:USD',
      buyAsset: usdc,
      sellAmount: '100',
      jwtToken: jwtToken,
    );

    expect(price.totalPrice, '1.25');
    expect(price.price, '1.00');
    expect(price.sellAmount, '100');
    expect(price.buyAmount, '80');
    expect(price.fee.total, '20.00');
    expect(price.fee.asset, 'iso4217:USD');
    final [serviceFee, achFee] = price.fee.details!;
    expect(serviceFee.name, 'Service fee');
    expect(serviceFee.amount, '15.00');
    expect(serviceFee.description, isNull);
    expect(achFee.name, 'ACH fee');
    expect(achFee.amount, '5.00');
    expect(achFee.description, 'Bank transfer.');

    expectAuthorizedRequests(client, jwtToken, ['GET $quoteServer/price']);
    expect(client.requests.single.url.queryParameters, {
      'context': 'sep6',
      'sell_asset': 'iso4217:USD',
      'buy_asset': usdc,
      'sell_amount': '100',
    });
  });

  // documentation/sep/sep-38.md, "Getting a price for a specific pair (GET /price)"
  test('asks for a price by buy amount and with a delivery method', () async {
    client.answer('GET $quoteServer/price', priceJson);

    await quoteService.price(
      context: 'sep6',
      sellAsset: 'iso4217:USD',
      buyAsset: usdc,
      buyAmount: '50',
      jwtToken: jwtToken,
    );
    await quoteService.price(
      context: 'sep31',
      sellAsset: 'iso4217:BRL',
      buyAsset: usdc,
      sellAmount: '500',
      sellDeliveryMethod: 'PIX',
      countryCode: 'BR',
      jwtToken: jwtToken,
    );

    expectAuthorizedRequests(client, jwtToken, [
      'GET $quoteServer/price',
      'GET $quoteServer/price',
    ]);
    expect(client.requests.map((request) => request.url.queryParameters), [
      {
        'context': 'sep6',
        'sell_asset': 'iso4217:USD',
        'buy_asset': usdc,
        'buy_amount': '50',
      },
      {
        'context': 'sep31',
        'sell_asset': 'iso4217:BRL',
        'buy_asset': usdc,
        'sell_amount': '500',
        'sell_delivery_method': 'PIX',
        'country_code': 'BR',
      },
    ]);
  });

  // documentation/sep/sep-38.md, "Requesting a firm quote (POST /quote)"
  test('requests a firm quote', () async {
    client.answer('POST $quoteServer/quote', quoteJson, status: 201);

    final request = SEP38PostQuoteRequest(
      context: 'sep6',
      sellAsset: 'iso4217:USD',
      buyAsset: usdc,
      sellAmount: '100',
    );
    final quote = await quoteService.postQuote(request, jwtToken);

    expectQuote(quote);

    expectAuthorizedRequests(client, jwtToken, ['POST $quoteServer/quote']);
    expect(json.decode(client.requests.single.body), {
      'context': 'sep6',
      'sell_asset': 'iso4217:USD',
      'buy_asset': usdc,
      'sell_amount': '100',
    });
  });

  // documentation/sep/sep-38.md, "Requesting a firm quote (POST /quote)"
  test('requests a quote with expiration and with delivery method', () async {
    client.answer('POST $quoteServer/quote', quoteJson, status: 201);

    final expiringRequest = SEP38PostQuoteRequest(
      context: 'sep6',
      sellAsset: 'iso4217:USD',
      buyAsset: usdc,
      sellAmount: '100',
      expireAfter: DateTime.utc(2024, 2, 1, 10),
    );
    await quoteService.postQuote(expiringRequest, jwtToken);

    final bankTransferRequest = SEP38PostQuoteRequest(
      context: 'sep6',
      sellAsset: 'iso4217:BRL',
      buyAsset: usdc,
      sellAmount: '1000',
      sellDeliveryMethod: 'ACH',
      countryCode: 'BR',
    );
    await quoteService.postQuote(bankTransferRequest, jwtToken);

    expectAuthorizedRequests(client, jwtToken, [
      'POST $quoteServer/quote',
      'POST $quoteServer/quote',
    ]);
    expect(client.requests.map((request) => json.decode(request.body)), [
      {
        'context': 'sep6',
        'sell_asset': 'iso4217:USD',
        'buy_asset': usdc,
        'sell_amount': '100',
        'expire_after': '2024-02-01T10:00:00.000Z',
      },
      {
        'context': 'sep6',
        'sell_asset': 'iso4217:BRL',
        'buy_asset': usdc,
        'sell_amount': '1000',
        'sell_delivery_method': 'ACH',
        'country_code': 'BR',
      },
    ]);
  });

  // documentation/sep/sep-38.md, "Retrieving a previous quote (GET /quote/:id)"
  test('retrieves a quote by its ID', () async {
    client.answer('GET $quoteServer/quote/$quoteId', quoteJson);

    final quote = await quoteService.getQuote(quoteId, jwtToken);

    expectQuote(quote);

    expectAuthorizedRequests(client, jwtToken, [
      'GET $quoteServer/quote/$quoteId',
    ]);
  });

  // documentation/sep/sep-38.md, "Error handling"
  test('throws the typed exception of each error answer', () async {
    final request = SEP38PostQuoteRequest(
      context: 'sep6',
      sellAsset: 'iso4217:USD',
      buyAsset: usdc,
      sellAmount: '100',
    );

    const postQuote = 'POST $quoteServer/quote';
    client.answer(postQuote, '{"error": "unsupported pair"}', status: 400);
    await expectLater(
      quoteService.postQuote(request, jwtToken),
      throwsA(
        isA<SEP38BadRequest>().having(
          (e) => e.error,
          'error',
          'unsupported pair',
        ),
      ),
    );

    client.answer(postQuote, '{"error": "token expired"}', status: 403);
    await expectLater(
      quoteService.postQuote(request, jwtToken),
      throwsA(
        isA<SEP38PermissionDenied>().having(
          (e) => e.error,
          'error',
          'token expired',
        ),
      ),
    );

    client.answer(postQuote, 'Internal Server Error', status: 500);
    await expectLater(
      quoteService.postQuote(request, jwtToken),
      throwsA(
        isA<SEP38UnknownResponse>()
            .having((e) => e.code, 'code', 500)
            .having((e) => e.body, 'body', 'Internal Server Error'),
      ),
    );

    client.answer(
      'GET $quoteServer/quote/$quoteId',
      '{"error": "unknown quote"}',
      status: 404,
    );
    await expectLater(
      quoteService.getQuote(quoteId, jwtToken),
      throwsA(
        isA<SEP38NotFound>().having((e) => e.error, 'error', 'unknown quote'),
      ),
    );

    expect(client.endpoints, [
      postQuote,
      postQuote,
      postQuote,
      'GET $quoteServer/quote/$quoteId',
    ]);
  });

  // documentation/sep/sep-38.md, "Exception reference"
  test('refuses both amounts and no amount without a request', () async {
    final refusal = throwsA(
      isA<ArgumentError>().having(
        (e) => e.message,
        'message',
        'The caller must provide either [sellAmount] or [buyAmount], '
            'but not both.',
      ),
    );

    for (final amount in ['100', null]) {
      await expectLater(
        quoteService.price(
          context: 'sep6',
          sellAsset: 'iso4217:USD',
          buyAsset: usdc,
          sellAmount: amount,
          buyAmount: amount,
        ),
        refusal,
      );
      final request = SEP38PostQuoteRequest(
        context: 'sep6',
        sellAsset: 'iso4217:USD',
        buyAsset: usdc,
        sellAmount: amount,
        buyAmount: amount,
      );
      await expectLater(quoteService.postQuote(request, jwtToken), refusal);
    }

    expect(client.requests, isEmpty);
  });
}

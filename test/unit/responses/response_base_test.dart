// Copyright 2025 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

class TestResponse extends Response {}

class TestPageResponse extends Response {
  TestPageResponse();
}

void main() {
  group('Response Base Class Deep Testing', () {
    test('Response setHeaders populates rate limit fields from headers', () {
      final response = TestResponse();
      final headers = {
        'X-Ratelimit-Limit': '3600',
        'X-Ratelimit-Remaining': '3599',
        'X-Ratelimit-Reset': '1234567890',
      };

      response.setHeaders(headers);

      expect(response.rateLimitLimit, equals(3600));
      expect(response.rateLimitRemaining, equals(3599));
      expect(response.rateLimitReset, equals(1234567890));
    });

    test('Response setHeaders handles missing rate limit headers', () {
      final response = TestResponse();
      final headers = <String, String>{};

      response.setHeaders(headers);

      expect(response.rateLimitLimit, isNull);
      expect(response.rateLimitRemaining, isNull);
      expect(response.rateLimitReset, isNull);
    });

    test('Response setHeaders handles partial rate limit headers', () {
      final response = TestResponse();
      final headers = {'X-Ratelimit-Limit': '1000'};

      response.setHeaders(headers);

      expect(response.rateLimitLimit, equals(1000));
      expect(response.rateLimitRemaining, isNull);
      expect(response.rateLimitReset, isNull);
    });

    test('Response setHeaders handles invalid rate limit values', () {
      final response = TestResponse();
      final headers = {
        'X-Ratelimit-Limit': 'invalid',
        'X-Ratelimit-Remaining': 'not-a-number',
        'X-Ratelimit-Reset': 'abc',
      };

      response.setHeaders(headers);

      expect(response.rateLimitLimit, isNull);
      expect(response.rateLimitRemaining, isNull);
      expect(response.rateLimitReset, isNull);
    });

    test('Response setHeaders with zero values', () {
      final response = TestResponse();
      final headers = {
        'X-Ratelimit-Limit': '0',
        'X-Ratelimit-Remaining': '0',
        'X-Ratelimit-Reset': '0',
      };

      response.setHeaders(headers);

      expect(response.rateLimitLimit, equals(0));
      expect(response.rateLimitRemaining, equals(0));
      expect(response.rateLimitReset, equals(0));
    });
  });

  group('Link Class Deep Testing', () {
    test('Link fromJson creates link with href and templated', () {
      final json = {
        'href': 'https://horizon.stellar.org/accounts/test',
        'templated': true,
      };

      final link = Link.fromJson(json);

      expect(link.href, equals('https://horizon.stellar.org/accounts/test'));
      expect(link.templated, equals(true));
    });

    test('Link fromJson creates link with non-templated', () {
      final json = {
        'href': 'https://horizon.stellar.org/transactions',
        'templated': false,
      };

      final link = Link.fromJson(json);

      expect(link.href, equals('https://horizon.stellar.org/transactions'));
      expect(link.templated, equals(false));
    });

    test('Link fromJson with null templated', () {
      final json = {
        'href': 'https://horizon.stellar.org/operations',
        'templated': null,
      };

      final link = Link.fromJson(json);

      expect(link.href, equals('https://horizon.stellar.org/operations'));
      expect(link.templated, isNull);
    });

    test('Link toJson converts link to map', () {
      final link = Link('https://horizon.stellar.org/effects', true);

      final json = link.toJson();

      expect(json['href'], equals('https://horizon.stellar.org/effects'));
      expect(json['templated'], equals(true));
    });

    test('Link toJson with null templated', () {
      final link = Link('https://horizon.stellar.org/ledgers', null);

      final json = link.toJson();

      expect(json['href'], equals('https://horizon.stellar.org/ledgers'));
      expect(json['templated'], isNull);
    });
  });

  group('PageLinks Class Deep Testing', () {
    test('PageLinks fromJson with all links present', () {
      final json = {
        'next': {
          'href': 'https://horizon.stellar.org/transactions?cursor=next',
          'templated': false,
        },
        'prev': {
          'href': 'https://horizon.stellar.org/transactions?cursor=prev',
          'templated': false,
        },
        'self': {
          'href': 'https://horizon.stellar.org/transactions',
          'templated': false,
        },
      };

      final pageLinks = PageLinks.fromJson(json);

      expect(
        pageLinks.next.href,
        equals('https://horizon.stellar.org/transactions?cursor=next'),
      );
      expect(
        pageLinks.prev.href,
        equals('https://horizon.stellar.org/transactions?cursor=prev'),
      );
      expect(
        pageLinks.self.href,
        equals('https://horizon.stellar.org/transactions'),
      );
    });

    test('PageLinks fromJson rejects missing next link', () {
      final json = {
        'prev': {
          'href': 'https://horizon.stellar.org/payments?cursor=prev',
          'templated': false,
        },
        'self': {
          'href': 'https://horizon.stellar.org/payments',
          'templated': false,
        },
      };

      expect(() => PageLinks.fromJson(json), throwsA(isA<TypeError>()));
    });

    test('PageLinks fromJson rejects missing prev link', () {
      final json = {
        'next': {
          'href': 'https://horizon.stellar.org/offers?cursor=next',
          'templated': false,
        },
        'self': {
          'href': 'https://horizon.stellar.org/offers',
          'templated': false,
        },
      };

      expect(() => PageLinks.fromJson(json), throwsA(isA<TypeError>()));
    });

    test('PageLinks fromJson with templated links', () {
      final json = {
        'next': {
          'href': 'https://horizon.stellar.org/accounts?cursor={cursor}',
          'templated': true,
        },
        'prev': {
          'href': 'https://horizon.stellar.org/accounts?cursor={cursor}',
          'templated': true,
        },
        'self': {
          'href': 'https://horizon.stellar.org/accounts',
          'templated': false,
        },
      };

      final pageLinks = PageLinks.fromJson(json);

      expect(pageLinks.next.templated, equals(true));
      expect(pageLinks.prev.templated, equals(true));
      expect(pageLinks.self.templated, equals(false));
    });
  });

  group('TypeToken Class Testing', () {
    test('TypeToken captures runtime type for String', () {
      final token = TypeToken<String>();

      expect(token.type, equals(String));
      expect(token.hashCode, isNotNull);
    });

    test('TypeToken captures runtime type for int', () {
      final token = TypeToken<int>();

      expect(token.type, equals(int));
      expect(token.hashCode, isNotNull);
    });

    test('TypeToken captures runtime type for AccountResponse', () {
      final token = TypeToken<AccountResponse>();

      expect(token.type, equals(AccountResponse));
      expect(token.hashCode, isNotNull);
    });

    test('TypeToken captures runtime type for Page<TransactionResponse>', () {
      final token = TypeToken<Page<TransactionResponse>>();

      expect(token.type.toString(), contains('Page'));
      expect(token.type.toString(), contains('TransactionResponse'));
      expect(token.hashCode, isNotNull);
    });
  });

  group('UnknownResponse Exception Testing', () {
    test('UnknownResponse creates exception with code and body', () {
      final exception = UnknownResponse(404, 'Not Found');

      expect(exception.code, equals(404));
      expect(exception.body, equals('Not Found'));
    });

    test('UnknownResponse toString includes code and body', () {
      final exception = UnknownResponse(500, 'Internal Server Error');

      final message = exception.toString();

      expect(message, contains('500'));
      expect(message, contains('Internal Server Error'));
    });

    test('UnknownResponse with empty body', () {
      final exception = UnknownResponse(400, '');

      expect(exception.code, equals(400));
      expect(exception.body, equals(''));
    });

    test('UnknownResponse with different status codes', () {
      final codes = [200, 201, 400, 401, 403, 404, 429, 500, 503];

      for (var code in codes) {
        final exception = UnknownResponse(code, 'Test body');

        expect(exception.code, equals(code));
        expect(exception.body, equals('Test body'));
      }
    });
  });

  group('Conversion Helper Functions Testing', () {
    test('convertInt with int value returns int', () {
      final result = convertInt(42);

      expect(result, equals(42));
    });

    test('convertInt with null returns null', () {
      final result = convertInt(null);

      expect(result, isNull);
    });

    test('convertInt with string value parses to int', () {
      final result = convertInt('123');

      expect(result, equals(123));
    });

    test('convertInt with negative string value parses to int', () {
      final result = convertInt('-456');

      expect(result, equals(-456));
    });

    test('convertInt with invalid string throws exception', () {
      expect(() => convertInt('not-a-number'), throwsException);
    });

    test('convertInt with double throws exception', () {
      expect(() => convertInt(3.14), throwsException);
    });

    test('convertDouble with double value returns double', () {
      final result = convertDouble(3.14);

      expect(result, equals(3.14));
    });

    test('convertDouble with null returns null', () {
      final result = convertDouble(null);

      expect(result, isNull);
    });

    test('convertDouble with int value converts to double', () {
      final result = convertDouble(42);

      expect(result, equals(42.0));
      expect(result is double, isTrue);
    });

    test('convertDouble with string value parses to double', () {
      final result = convertDouble('123.456');

      expect(result, equals(123.456));
    });

    test('convertDouble with negative string value parses to double', () {
      final result = convertDouble('-789.012');

      expect(result, equals(-789.012));
    });

    test('convertDouble with invalid string throws exception', () {
      expect(() => convertDouble('not-a-number'), throwsException);
    });

    test('convertDouble with scientific notation string', () {
      final result = convertDouble('1.5e10');

      expect(result, equals(1.5e10));
    });

    test('serializeNull always returns null', () {
      expect(serializeNull('string'), isNull);
      expect(serializeNull(123), isNull);
      expect(serializeNull(3.14), isNull);
      expect(serializeNull(true), isNull);
      expect(serializeNull(null), isNull);
      expect(serializeNull([1, 2, 3]), isNull);
      expect(serializeNull({'key': 'value'}), isNull);
    });
  });

  group('Page Class Deep Testing', () {
    test('Page fromJson with empty records', () {
      final json = {
        '_embedded': {'records': []},
        '_links': {
          'self': {
            'href': 'https://horizon.stellar.org/transactions',
            'templated': false,
          },
          'next': {'href': '/transactions?cursor=next'},
          'prev': {'href': '/transactions?cursor=prev'},
        },
      };

      final page = Page<TransactionResponse>.fromJson(json);

      expect(page.records, isEmpty);
      expect(page.links, isNotNull);
      expect(
        page.links!.self.href,
        equals('https://horizon.stellar.org/transactions'),
      );
    });

    test('Page fromJson with null links', () {
      final json = {
        '_embedded': {'records': []},
        '_links': null,
      };

      final page = Page<AccountResponse>.fromJson(json);

      expect(page.records, isEmpty);
      expect(page.links, isNull);
    });

    test('Page fromJson with rate limit fields', () {
      final json = {
        '_embedded': {'records': []},
        '_links': {
          'next': {'href': '/page/next'},
          'prev': {'href': '/page/prev'},
          'self': {
            'href': 'https://horizon.stellar.org/ledgers',
            'templated': false,
          },
        },
        'rateLimitLimit': 3600,
        'rateLimitRemaining': 3599,
        'rateLimitReset': 1234567890,
      };

      final page = Page<LedgerResponse>.fromJson(json);

      expect(page.rateLimitLimit, equals(3600));
      expect(page.rateLimitRemaining, equals(3599));
      expect(page.rateLimitReset, equals(1234567890));
    });

    test('Page fromJson with null rate limit fields', () {
      final json = {
        '_embedded': {'records': []},
        '_links': {
          'next': {'href': '/page/next'},
          'prev': {'href': '/page/prev'},
          'self': {
            'href': 'https://horizon.stellar.org/offers',
            'templated': false,
          },
        },
        'rateLimitLimit': null,
        'rateLimitRemaining': null,
        'rateLimitReset': null,
      };

      final page = Page<OfferResponse>.fromJson(json);

      expect(page.rateLimitLimit, isNull);
      expect(page.rateLimitRemaining, isNull);
      expect(page.rateLimitReset, isNull);
    });
  });

  group('ResponseConverter Deep Testing', () {
    test('ResponseConverter fromJson for AccountResponse', () {
      final json = {
        'account_id':
            'GAAZI4TCR3TY5OJHCTJC2A4QSY6CJWJH5IAJTGKIN2ER7LBNVKOCCWN7',
        'sequence': '100',
        'paging_token': '100',
        'subentry_count': 0,
        'last_modified_ledger': 10,
        'thresholds': {
          'low_threshold': 0,
          'med_threshold': 0,
          'high_threshold': 0,
        },
        'flags': {
          'auth_required': false,
          'auth_revocable': false,
          'auth_immutable': false,
          'auth_clawback_enabled': false,
        },
        'balances': [],
        'signers': [],
        'data': <String, dynamic>{},
        'num_sponsoring': 0,
        'num_sponsored': 0,
        '_links': {
          'self': {'href': '/accounts/test'},
          'transactions': {'href': '/accounts/test/transactions'},
          'operations': {'href': '/accounts/test/operations'},
          'payments': {'href': '/accounts/test/payments'},
          'effects': {'href': '/accounts/test/effects'},
          'offers': {'href': '/accounts/test/offers'},
          'trades': {'href': '/accounts/test/trades'},
          'data': {'href': '/accounts/test/data/{key}', 'templated': true},
        },
      };

      final response = ResponseConverter.fromJson<AccountResponse>(json);

      expect(response, isA<AccountResponse>());
      expect(
        response.accountId,
        equals('GAAZI4TCR3TY5OJHCTJC2A4QSY6CJWJH5IAJTGKIN2ER7LBNVKOCCWN7'),
      );
    });

    for (final fields in [
      <String, dynamic>{},
      {'sponsor': null},
      {'sponsor': 'sponsor-account'},
    ]) {
      test('AccountDataResponse sponsor $fields', () {
        final json = {'value': 'dGVzdA==', ...fields};
        final response = ResponseConverter.fromJson<AccountDataResponse>(json);
        expect(response.value, 'dGVzdA==');
        expect(response.decodedString, 'test');
        expect(response.decodedStringOrNull, 'test');
        expect(response.decodedValue, [116, 101, 115, 116]);
        expect(response.sponsor, fields['sponsor']);
        expect(response.toJson(), {
          'value': 'dGVzdA==',
          if (fields['sponsor'] != null) 'sponsor': fields['sponsor'],
        });
      });
    }

    test('ResponseConverter fromJson for ChallengeResponse', () {
      final json = {
        'transaction': 'AAAAAQAAAA==',
        'network_passphrase': 'Test SDF Network ; September 2015',
      };

      final response = ResponseConverter.fromJson<ChallengeResponse>(json);

      expect(response, isA<ChallengeResponse>());
      expect(response.transaction, equals('AAAAAQAAAA=='));
      expect(
        response.networkPassphrase,
        equals('Test SDF Network ; September 2015'),
      );
    });
  });

  group('Page Navigation Deep Testing', () {
    test('Page getNextPage requests next href once and parses the page', () async {
      const nextHref = 'https://horizon.stellar.org/offers?cursor=next';
      const prevHref = 'https://horizon.stellar.org/offers?cursor=prev';
      final page = Page<OfferResponse>(
        [],
        PageLinks(
          Link(nextHref, false),
          Link(prevHref, false),
          Link('https://horizon.stellar.org/offers', false),
        ),
        TypeToken<Page<OfferResponse>>(),
      );
      final requests = <Uri>[];
      final client = MockClient((request) async {
        requests.add(request.url);
        return http.Response(
          jsonEncode({
            '_embedded': {
              'records': [
                {
                  'id': '123',
                  'paging_token': '123',
                  'seller':
                      'GAAZI4TCR3TY5OJHCTJC2A4QSY6CJWJH5IAJTGKIN2ER7LBNVKOCCWN7',
                  'selling': {
                    'asset_type': 'credit_alphanum4',
                    'asset_code': 'USD',
                    'asset_issuer':
                        'GBBD47IF6LWK7P7MDEVSCWR7DPUWV3NY3DTQEVFL4NAT4AQH3ZLLFLA5',
                  },
                  'buying': {'asset_type': 'native'},
                  'amount': '10.0000000',
                  'price': '2.0000000',
                  'price_r': {'n': 2, 'd': 1},
                  'last_modified_ledger': 456,
                  'last_modified_time': '2023-08-15T10:30:45Z',
                  '_links': {
                    'self': {'href': '/offers/123'},
                    'offer_maker': {'href': '/accounts/seller'},
                  },
                },
              ],
            },
            '_links': {
              'self': {'href': nextHref},
              'next': {'href': 'https://horizon.stellar.org/offers?cursor=123'},
              'prev': {'href': prevHref},
            },
          }),
          200,
        );
      });
      addTearDown(client.close);

      final nextPage = await page.getNextPage(client);

      expect(requests, [Uri.parse(nextHref)]);
      expect(nextPage, isA<Page<OfferResponse>>());
      expect(nextPage!.records.single.id, '123');
      expect(nextPage.records.single.amount, '10.0000000');
      expect(nextPage.links!.self.href, nextHref);
      expect(
        nextPage.links!.next.href,
        'https://horizon.stellar.org/offers?cursor=123',
      );
    });

    test('Page getNextPage returns null without links', () async {
      final page = Page<PathResponse>(
        [],
        null,
        TypeToken<Page<PathResponse>>(),
      );
      final client = MockClient(
        (_) async => throw StateError('Unexpected request'),
      );
      final nextPage = await page.getNextPage(client);
      expect(nextPage, isNull);
      client.close();
    });

    test('Page with empty records', () {
      final page = Page<TransactionResponse>(
        [],
        PageLinks(
          Link('https://horizon.stellar.org/transactions?cursor=next', false),
          Link('https://horizon.stellar.org/transactions?cursor=prev', false),
          Link('https://horizon.stellar.org/transactions', false),
        ),
        TypeToken<Page<TransactionResponse>>(),
      );

      expect(page.records, isEmpty);
      expect(
        page.links!.next.href,
        'https://horizon.stellar.org/transactions?cursor=next',
      );
      expect(
        page.links!.prev.href,
        'https://horizon.stellar.org/transactions?cursor=prev',
      );
    });

    test('Page construction with records and all links', () {
      // Create a simple page without using full AccountResponse JSON
      final page = Page<String>(
        ['record1', 'record2', 'record3'],
        PageLinks(
          Link('https://horizon.stellar.org/accounts?cursor=next', false),
          Link('https://horizon.stellar.org/accounts?cursor=prev', false),
          Link('https://horizon.stellar.org/accounts', false),
        ),
        TypeToken<Page<String>>(),
      );

      expect(page.records.length, equals(3));
      expect(
        page.links!.next.href,
        'https://horizon.stellar.org/accounts?cursor=next',
      );
      expect(
        page.links!.prev.href,
        'https://horizon.stellar.org/accounts?cursor=prev',
      );
      expect(page.links!.self.href, 'https://horizon.stellar.org/accounts');
    });

    test('Page construction with many records', () {
      final records = List.generate(20, (i) => 'record$i');
      final page = Page<String>(records, null, TypeToken<Page<String>>());

      expect(page.records.length, equals(20));
      expect(page.links, isNull);
    });

    test('Page setType updates type token', () {
      final page = Page<OperationResponse>(
        [],
        null,
        TypeToken<Page<OperationResponse>>(),
      );

      final newType = TypeToken<Page<OperationResponse>>();
      page.setType(newType);

      expect(page.type, equals(newType));
    });

    test('Page fromJson with embedded records', () {
      final json = {
        '_embedded': {'records': []},
        '_links': {
          'self': {
            'href': 'https://horizon.stellar.org/effects',
            'templated': false,
          },
          'next': {
            'href': 'https://horizon.stellar.org/effects?cursor=next',
            'templated': false,
          },
          'prev': {
            'href': 'https://horizon.stellar.org/effects?cursor=prev',
            'templated': false,
          },
        },
      };

      final page = Page<EffectResponse>.fromJson(json);

      expect(page.records, isEmpty);
      expect(
        page.links?.self.href,
        equals('https://horizon.stellar.org/effects'),
      );
      expect(page.links?.next.href, contains('cursor=next'));
      expect(page.links?.prev.href, contains('cursor=prev'));
    });

    test('Page fromJson with null links', () {
      final json = {
        '_embedded': {'records': []},
      };

      final page = Page<LedgerResponse>.fromJson(json);

      expect(page.records, isEmpty);
      expect(page.links, isNull);
    });

    test('Page fromJson with rate limit fields', () {
      final json = {
        '_embedded': {'records': []},
        '_links': {
          'next': {'href': '/page/next'},
          'prev': {'href': '/page/prev'},
          'self': {
            'href': 'https://horizon.stellar.org/ledgers',
            'templated': false,
          },
        },
        'rateLimitLimit': '3600',
        'rateLimitRemaining': '3599',
        'rateLimitReset': '1234567890',
      };

      final page = Page<LedgerResponse>.fromJson(json);

      expect(page.rateLimitLimit, equals(3600));
      expect(page.rateLimitRemaining, equals(3599));
      expect(page.rateLimitReset, equals(1234567890));
    });
  });

  group('Link and PageLinks Deep Testing', () {
    test('Link toJson serialization', () {
      final link = Link('https://horizon.stellar.org/test', true);
      final json = link.toJson();

      expect(json['href'], equals('https://horizon.stellar.org/test'));
      expect(json['templated'], equals(true));
    });

    test('Link with non-templated URL', () {
      final link = Link('https://horizon.stellar.org/accounts', false);

      expect(link.href, equals('https://horizon.stellar.org/accounts'));
      expect(link.templated, equals(false));
    });

    test('Link with null templated value', () {
      final link = Link('https://horizon.stellar.org/test', null);

      expect(link.href, equals('https://horizon.stellar.org/test'));
      expect(link.templated, isNull);
    });

    test('PageLinks fromJson with all links present', () {
      final json = {
        'self': {
          'href': 'https://horizon.stellar.org/accounts',
          'templated': false,
        },
        'next': {
          'href': 'https://horizon.stellar.org/accounts?cursor=next',
          'templated': false,
        },
        'prev': {
          'href': 'https://horizon.stellar.org/accounts?cursor=prev',
          'templated': false,
        },
      };

      final pageLinks = PageLinks.fromJson(json);

      expect(
        pageLinks.self.href,
        equals('https://horizon.stellar.org/accounts'),
      );
      expect(pageLinks.next.href, contains('cursor=next'));
      expect(pageLinks.prev.href, contains('cursor=prev'));
    });

    test('PageLinks fromJson rejects missing navigation links', () {
      final json = {
        'self': {
          'href': 'https://horizon.stellar.org/transactions',
          'templated': false,
        },
      };

      expect(() => PageLinks.fromJson(json), throwsA(isA<TypeError>()));
    });

    test('PageLinks fromJson with templated links', () {
      final json = {
        'prev': {'href': '/accounts?cursor=prev'},
        'self': {
          'href': 'https://horizon.stellar.org/accounts{?cursor}',
          'templated': true,
        },
        'next': {
          'href': 'https://horizon.stellar.org/accounts?cursor=next',
          'templated': false,
        },
      };

      final pageLinks = PageLinks.fromJson(json);

      expect(pageLinks.self.templated, equals(true));
      expect(pageLinks.self.href, contains('{?cursor}'));
      expect(pageLinks.next.templated, equals(false));
    });
  });

  group('TypeToken Deep Testing', () {
    test('TypeToken captures generic type', () {
      final token = TypeToken<Page<AccountResponse>>();

      expect(token.type.toString(), contains('Page'));
      expect(token.type.toString(), contains('AccountResponse'));
    });

    test('TypeToken hashCode is based on type', () {
      final token1 = TypeToken<Page<AccountResponse>>();
      final token2 = TypeToken<Page<AccountResponse>>();

      expect(token1.hashCode, equals(token2.hashCode));
    });

    test('TypeToken for different types have different hashCodes', () {
      final token1 = TypeToken<Page<AccountResponse>>();
      final token2 = TypeToken<Page<TransactionResponse>>();

      expect(token1.hashCode, isNot(equals(token2.hashCode)));
    });

    test('TypeToken type property is accessible', () {
      final token = TypeToken<LedgerResponse>();

      expect(token.type, equals(LedgerResponse));
    });
  });

  group('ResponseConverter Deep Testing', () {
    test('ResponseConverter switch statement handles different types', () {
      // Test that ResponseConverter has cases for various response types
      // We cannot easily test actual conversion without full valid JSON,
      // but we can verify the type system works
      expect(ResponseConverter.fromJson, isA<Function>());
    });

    test('ResponseConverter parses every supported page type', () {
      void expectPage<R>() {
        final page = ResponseConverter.fromJson<Page<R>>({
          '_embedded': {'records': <dynamic>[]},
        });
        expect(page, isA<Page<R>>());
        expect((page as Page<R>).records, isEmpty);
      }

      expectPage<AccountResponse>();
      expectPage<AssetResponse>();
      expectPage<EffectResponse>();
      expectPage<LedgerResponse>();
      expectPage<OfferResponse>();
      expectPage<OrderBookResponse>();
      expectPage<OperationResponse>();
      expectPage<FeeStatsResponse>();
      expectPage<PathResponse>();
      expectPage<RootResponse>();
      expectPage<SubmitTransactionResponse>();
      expectPage<TradeAggregationResponse>();
      expectPage<TradeResponse>();
      expectPage<TransactionResponse>();
      expectPage<ClaimableBalanceResponse>();
      expectPage<LiquidityPoolResponse>();
    });

    test('TypeToken toString includes type information', () {
      final token = TypeToken<Page<AccountResponse>>();
      final typeString = token.type.toString();

      expect(typeString, contains('Page'));
      // Type string representation varies by Dart version
    });
  });

  group('UnknownResponse Deep Testing', () {
    test('UnknownResponse with status code and body', () {
      final exception = UnknownResponse(500, 'Internal Server Error');

      expect(exception.code, equals(500));
      expect(exception.body, equals('Internal Server Error'));
    });

    test('UnknownResponse toString contains code and body', () {
      final exception = UnknownResponse(404, 'Not Found');
      final str = exception.toString();

      expect(str, contains('404'));
      expect(str, contains('Not Found'));
      expect(str, contains('Unknown response'));
    });

    test('UnknownResponse with empty body', () {
      final exception = UnknownResponse(502, '');

      expect(exception.code, equals(502));
      expect(exception.body, isEmpty);
    });

    test('UnknownResponse with JSON body', () {
      final jsonBody = '{"error": "Something went wrong"}';
      final exception = UnknownResponse(400, jsonBody);

      expect(exception.code, equals(400));
      expect(exception.body, contains('error'));
      expect(exception.body, contains('Something went wrong'));
    });
  });

  group('Conversion Helper Functions Deep Testing', () {
    test('convertInt with int value', () {
      final result = convertInt(42);
      expect(result, equals(42));
    });

    test('convertInt with string value', () {
      final result = convertInt('123');
      expect(result, equals(123));
    });

    test('convertInt with null value', () {
      final result = convertInt(null);
      expect(result, isNull);
    });

    test('convertInt with invalid string throws exception', () {
      expect(() => convertInt('abc'), throwsException);
    });

    test('convertInt with double throws exception', () {
      expect(() => convertInt(3.14), throwsException);
    });

    test('convertDouble with double value', () {
      final result = convertDouble(3.14);
      expect(result, equals(3.14));
    });

    test('convertDouble with int value', () {
      final result = convertDouble(42);
      expect(result, equals(42.0));
    });

    test('convertDouble with string value', () {
      final result = convertDouble('3.14159');
      expect(result, equals(3.14159));
    });

    test('convertDouble with null value', () {
      final result = convertDouble(null);
      expect(result, isNull);
    });

    test('convertDouble with invalid string throws exception', () {
      expect(() => convertDouble('not a number'), throwsException);
    });

    test('convertDouble with integer string', () {
      final result = convertDouble('100');
      expect(result, equals(100.0));
    });

    test('convertDouble with negative value', () {
      final result = convertDouble(-2.5);
      expect(result, equals(-2.5));
    });

    test('convertInt with negative value', () {
      final result = convertInt(-10);
      expect(result, equals(-10));
    });

    test('convertInt with zero', () {
      final result = convertInt(0);
      expect(result, equals(0));
    });

    test('convertDouble with zero', () {
      final result = convertDouble(0.0);
      expect(result, equals(0.0));
    });

    test('serializeNull always returns null', () {
      expect(serializeNull(null), isNull);
      expect(serializeNull('string'), isNull);
      expect(serializeNull(42), isNull);
      expect(serializeNull(3.14), isNull);
      expect(serializeNull([]), isNull);
      expect(serializeNull({}), isNull);
    });
  });

  group('Response Rate Limiting Edge Cases', () {
    test('Response setHeaders with negative rate limit values', () {
      final response = TestPageResponse();
      final headers = {
        'X-Ratelimit-Limit': '-1',
        'X-Ratelimit-Remaining': '-5',
        'X-Ratelimit-Reset': '-1000',
      };

      response.setHeaders(headers);

      expect(response.rateLimitLimit, equals(-1));
      expect(response.rateLimitRemaining, equals(-5));
      expect(response.rateLimitReset, equals(-1000));
    });

    test('Response setHeaders with very large values', () {
      final response = TestPageResponse();
      final headers = {
        'X-Ratelimit-Limit': '9223372036854775807',
        'X-Ratelimit-Remaining': '9223372036854775806',
        'X-Ratelimit-Reset': '9223372036854775805',
      };

      response.setHeaders(headers);

      expect(response.rateLimitLimit, isNotNull);
      expect(response.rateLimitRemaining, isNotNull);
      expect(response.rateLimitReset, isNotNull);
    });

    test('Response setHeaders with mixed case header names', () {
      final response = TestPageResponse();
      final headers = {
        'x-ratelimit-limit': '100',
        'X-RATELIMIT-REMAINING': '99',
        'X-RateLimit-Reset': '42',
      };

      response.setHeaders(headers);

      expect(response.rateLimitLimit, equals(100));
      expect(response.rateLimitRemaining, equals(99));
      expect(response.rateLimitReset, equals(42));
    });

    test(
      'Response setHeaders with extra whitespace is handled by tryParse',
      () {
        final response = TestPageResponse();
        final headers = {
          'X-Ratelimit-Limit': ' 100 ',
          'X-Ratelimit-Remaining': '99',
        };

        response.setHeaders(headers);

        // int.tryParse handles leading/trailing whitespace
        expect(response.rateLimitLimit, equals(100));
        expect(response.rateLimitRemaining, equals(99));
      },
    );
  });
}

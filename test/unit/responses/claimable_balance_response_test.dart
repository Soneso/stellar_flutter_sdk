import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

void _expectRequiredField(
  Map<String, dynamic> json,
  String key,
  Object? Function(Map<String, dynamic>) fromJson,
) {
  for (final includeNull in [false, true]) {
    final invalid = Map<String, dynamic>.from(json);
    if (includeNull) {
      invalid[key] = null;
    } else {
      invalid.remove(key);
    }
    expect(
      () => fromJson(invalid),
      throwsA(isA<TypeError>()),
      reason: '$key must reject ${includeNull ? "null" : "a missing value"}',
    );
  }
}

void main() {
  group('ClaimableBalanceResponse', () {
    test('parses JSON with all fields correctly', () {
      final json = {
        'id':
            '00000000929b20b72e5890ab51c24f1cc46fa01c4f318d8d33367d24dd614cfdf5491072',
        'asset':
            'USDC:GBBD47IF6LWK7P7MDEVSCWR7DPUWV3NY3DTQEVFL4NAT4AQH3ZLLFLA5',
        'amount': '10.0000000',
        'sponsor': 'GBBD47IF6LWK7P7MDEVSCWR7DPUWV3NY3DTQEVFL4NAT4AQH3ZLLFLA5',
        'paging_token': '1234567-balance',
        'last_modified_ledger': 1234567,
        'last_modified_time': '2023-08-15T10:30:45Z',
        'claimants': [
          {
            'destination':
                'GAAZI4TCR3TY5OJHCTJC2A4QSY6CJWJH5IAJTGKIN2ER7LBNVKOCCWN7',
            'predicate': {'unconditional': true},
          },
        ],
        '_links': {
          'transactions': {
            'href': '/balance/transactions{?cursor}',
            'templated': true,
          },
          'operations': {
            'href': '/balance/operations{?cursor}',
            'templated': true,
          },
          'self': {
            'href':
                'https://horizon.stellar.org/claimable_balances/00000000929b20b72e5890ab51c24f1cc46fa01c4f318d8d33367d24dd614cfdf5491072',
          },
        },
        'flags': {'clawback_enabled': true},
      };

      final response = ClaimableBalanceResponse.fromJson(json);

      expect(
        response.balanceId,
        equals(
          '00000000929b20b72e5890ab51c24f1cc46fa01c4f318d8d33367d24dd614cfdf5491072',
        ),
      );
      expect(response.amount, equals('10.0000000'));
      expect(
        response.sponsor,
        equals('GBBD47IF6LWK7P7MDEVSCWR7DPUWV3NY3DTQEVFL4NAT4AQH3ZLLFLA5'),
      );
      expect(response.lastModifiedLedger, equals(1234567));
      expect(response.lastModifiedTime, equals('2023-08-15T10:30:45Z'));
      expect(response.pagingToken, '1234567-balance');
      expect(response.links.self.href, isNotEmpty);
      expect(
        response.links.transactions.href,
        '/balance/transactions{?cursor}',
      );
      expect(response.links.transactions.templated, isTrue);
      expect(response.links.operations.href, '/balance/operations{?cursor}');
      expect(response.links.operations.templated, isTrue);
      expect(response.flags.clawbackEnabled, isTrue);
      expect(response.asset, isA<AssetTypeCreditAlphaNum4>());
      expect(response.claimants.single.predicate.unconditional, isTrue);
      expect(
        response.claimants.single.predicate.beforeAbsoluteTimeEpoch,
        isNull,
      );
      _expectRequiredField(
        json,
        'paging_token',
        ClaimableBalanceResponse.fromJson,
      );
    });

    test('parses asset field correctly', () {
      final json = {
        'paging_token': '123-balance',
        'id': 'test-id',
        'asset':
            'USDC:GBBD47IF6LWK7P7MDEVSCWR7DPUWV3NY3DTQEVFL4NAT4AQH3ZLLFLA5',
        'amount': '100.0',
        'sponsor': 'GSPONSOR',
        'last_modified_ledger': 123,
        'last_modified_time': '2023-08-15T10:30:45Z',
        'claimants': [],
        '_links': {
          'transactions': {'href': '/balance/transactions'},
          'operations': {'href': '/balance/operations'},
          'self': {'href': 'https://example.com'},
        },
        'flags': {'clawback_enabled': false},
      };

      final response = ClaimableBalanceResponse.fromJson(json);

      expect(response.asset, isA<AssetTypeCreditAlphaNum4>());
      expect((response.asset as AssetTypeCreditAlphaNum4).code, equals('USDC'));
      expect(
        (response.asset as AssetTypeCreditAlphaNum4).issuerId,
        equals('GBBD47IF6LWK7P7MDEVSCWR7DPUWV3NY3DTQEVFL4NAT4AQH3ZLLFLA5'),
      );
    });

    test('parses native asset correctly', () {
      final json = {
        'paging_token': '123-balance',
        'id': 'test-id',
        'asset': 'native',
        'amount': '50.0',
        'sponsor': 'GSPONSOR',
        'last_modified_ledger': 123,
        'last_modified_time': '2023-08-15T10:30:45Z',
        'claimants': [],
        '_links': {
          'transactions': {'href': '/balance/transactions'},
          'operations': {'href': '/balance/operations'},
          'self': {'href': 'https://example.com'},
        },
        'flags': {'clawback_enabled': false},
      };

      final response = ClaimableBalanceResponse.fromJson(json);

      expect(response.asset, isA<AssetTypeNative>());
    });

    test('rejects missing sponsor', () {
      final json = {
        'paging_token': '123-balance',
        'id': 'test-id',
        'asset': 'native',
        'amount': '25.0',
        'last_modified_ledger': 456,
        'last_modified_time': '2023-08-15T10:30:45Z',
        'claimants': [],
        '_links': {
          'transactions': {'href': '/balance/transactions'},
          'operations': {'href': '/balance/operations'},
          'self': {'href': 'https://example.com'},
        },
        'flags': {'clawback_enabled': false},
      };

      expect(
        () => ClaimableBalanceResponse.fromJson(json),
        throwsA(isA<TypeError>()),
      );
    });

    test('rejects null sponsor', () {
      final json = <String, dynamic>{
        'id': 'balance',
        'asset': 'native',
        'amount': '1.0000000',
        'sponsor': null,
        'paging_token': '123-balance',
        'last_modified_ledger': 123,
        'claimants': [],
        'flags': {'clawback_enabled': false},
        '_links': {
          'self': {'href': '/balance'},
          'transactions': {'href': '/balance/transactions'},
          'operations': {'href': '/balance/operations'},
        },
      };
      expect(
        () => ClaimableBalanceResponse.fromJson(json),
        throwsA(isA<TypeError>()),
      );
    });

    test('parses multiple claimants correctly', () {
      final json = {
        'paging_token': '123-balance',
        'id': 'test-id',
        'asset': 'native',
        'amount': '10.0',
        'sponsor': 'GSPONSOR',
        'last_modified_ledger': 123,
        'last_modified_time': '2023-08-15T10:30:45Z',
        'claimants': [
          {
            'destination':
                'GAAZI4TCR3TY5OJHCTJC2A4QSY6CJWJH5IAJTGKIN2ER7LBNVKOCCWN7',
            'predicate': {'unconditional': true},
          },
          {
            'destination':
                'GBBD47IF6LWK7P7MDEVSCWR7DPUWV3NY3DTQEVFL4NAT4AQH3ZLLFLA5',
            'predicate': {'abs_before': '2024-12-31T23:59:59Z'},
          },
        ],
        '_links': {
          'transactions': {'href': '/balance/transactions'},
          'operations': {'href': '/balance/operations'},
          'self': {'href': 'https://example.com'},
        },
        'flags': {'clawback_enabled': false},
      };

      final response = ClaimableBalanceResponse.fromJson(json);

      expect(response.claimants.length, equals(2));
      expect(
        response.claimants[0].destination,
        equals('GAAZI4TCR3TY5OJHCTJC2A4QSY6CJWJH5IAJTGKIN2ER7LBNVKOCCWN7'),
      );
      expect(
        response.claimants[1].destination,
        equals('GBBD47IF6LWK7P7MDEVSCWR7DPUWV3NY3DTQEVFL4NAT4AQH3ZLLFLA5'),
      );
    });

    test('parses links correctly', () {
      final json = {
        'paging_token': '123-balance',
        'id': 'test-id',
        'asset': 'native',
        'amount': '10.0',
        'sponsor': 'GSPONSOR',
        'last_modified_ledger': 123,
        'last_modified_time': '2023-08-15T10:30:45Z',
        'claimants': [],
        '_links': {
          'transactions': {'href': '/balance/transactions'},
          'operations': {'href': '/balance/operations'},
          'self': {
            'href': 'https://horizon.stellar.org/claimable_balances/test-id',
          },
        },
        'flags': {'clawback_enabled': false},
      };

      final response = ClaimableBalanceResponse.fromJson(json);

      expect(
        response.links.self.href,
        equals('https://horizon.stellar.org/claimable_balances/test-id'),
      );
    });

    test('parses flags correctly', () {
      final json = {
        'paging_token': '123-balance',
        'id': 'test-id',
        'asset': 'native',
        'amount': '10.0',
        'sponsor': 'GSPONSOR',
        'last_modified_ledger': 123,
        'last_modified_time': '2023-08-15T10:30:45Z',
        'claimants': [],
        '_links': {
          'transactions': {'href': '/balance/transactions'},
          'operations': {'href': '/balance/operations'},
          'self': {'href': 'https://example.com'},
        },
        'flags': {'clawback_enabled': true},
      };

      final response = ClaimableBalanceResponse.fromJson(json);

      expect(response.flags.clawbackEnabled, isTrue);
    });

    test('ClaimableBalanceFlags parses correctly', () {
      final json = {'clawback_enabled': false};

      final flags = ClaimableBalanceFlags.fromJson(json);

      expect(flags.clawbackEnabled, isFalse);
    });
  });

  group('ClaimantResponse', () {
    test('parses JSON correctly', () {
      final json = {
        'destination':
            'GAAZI4TCR3TY5OJHCTJC2A4QSY6CJWJH5IAJTGKIN2ER7LBNVKOCCWN7',
        'predicate': {'unconditional': true},
      };

      final claimant = ClaimantResponse.fromJson(json);

      expect(
        claimant.destination,
        equals('GAAZI4TCR3TY5OJHCTJC2A4QSY6CJWJH5IAJTGKIN2ER7LBNVKOCCWN7'),
      );
      expect(claimant.predicate, isA<ClaimantPredicateResponse>());
    });
  });

  group('ClaimantPredicateResponse', () {
    group('Horizon absolute predicate epochs', () {
      final absolute = {
        'abs_before': '2023-11-14T22:13:20Z',
        'abs_before_epoch': '1700000000',
      };
      final nested = {
        'and': [
          absolute,
          {
            'or': [
              {'not': absolute},
              {'rel_before': '60'},
            ],
          },
        ],
      };
      void expectAbsolute(ClaimantPredicateResponse predicate) {
        expect(predicate.beforeAbsoluteTime, '2023-11-14T22:13:20Z');
        expect(predicate.beforeAbsoluteTimeEpoch, '1700000000');
        expect(predicate.beforeRelativeTime, isNull);
        expect(predicate.unconditional, isNull);
        expect(predicate.and, isNull);
        expect(predicate.or, isNull);
        expect(predicate.not, isNull);
      }

      void expectNested(ClaimantPredicateResponse predicate) {
        expectAbsolute(predicate.and![0]);
        expectAbsolute(predicate.and![1].or![0].not!);
        expect(predicate.and![1].or![1].beforeRelativeTime, '60');
        expect(predicate.and![1].or![1].beforeAbsoluteTimeEpoch, isNull);
      }

      for (final resource in ['balance', 'operation', 'effect']) {
        for (final isNested in [false, true]) {
          test(
            '$resource preserves ${isNested ? 'nested' : 'direct'} epoch',
            () {
              final predicate = isNested ? nested : absolute;
              final claimant = {
                'destination': 'claimant',
                'predicate': predicate,
              };
              final ClaimantPredicateResponse parsed;
              if (resource == 'balance') {
                final balance = ClaimableBalanceResponse.fromJson({
                  'id': 'balance',
                  'asset': 'native',
                  'amount': '1.0000000',
                  'sponsor': 'sponsor',
                  'last_modified_ledger': 123,
                  'last_modified_time': null,
                  'paging_token': '123-balance',
                  'claimants': [claimant],
                  'flags': {'clawback_enabled': false},
                  '_links': {
                    'self': {'href': '/balance'},
                    'operations': {'href': '/operations'},
                    'transactions': {'href': '/transactions'},
                  },
                });
                parsed = balance.claimants.single.predicate;
              } else if (resource == 'operation') {
                final operation =
                    OperationResponse.fromJson({
                          'id': '1',
                          'paging_token': '1',
                          'source_account': 'source',
                          'type_i': 14,
                          'type': 'create_claimable_balance',
                          'transaction_successful': true,
                          'created_at': '2023-11-14T22:13:20Z',
                          'transaction_hash': 'hash',
                          'asset': 'native',
                          'amount': '1.0000000',
                          'claimants': [claimant],
                          '_links': {
                            for (final name in [
                              'self',
                              'effects',
                              'precedes',
                              'succeeds',
                              'transaction',
                            ])
                              name: {'href': '/$name'},
                          },
                        })
                        as CreateClaimableBalanceOperationResponse;
                parsed = operation.claimants.single.predicate;
              } else {
                final effect =
                    EffectResponse.fromJson({
                          'id': '1',
                          'paging_token': '1',
                          'account': 'claimant',
                          'type_i': 51,
                          'type': 'claimable_balance_claimant_created',
                          'created_at': '2023-11-14T22:13:20Z',
                          'balance_id': 'balance',
                          'asset': 'native',
                          'amount': '1.0000000',
                          'predicate': predicate,
                          '_links': {
                            for (final name in [
                              'operation',
                              'precedes',
                              'succeeds',
                            ])
                              name: {'href': '/$name'},
                          },
                        })
                        as ClaimableBalanceClaimantCreatedEffectResponse;
                parsed = effect.predicate;
              }
              if (isNested) {
                expectNested(parsed);
              } else {
                expectAbsolute(parsed);
              }
            },
          );
        }
      }
      test('relative and unconditional predicates omit the epoch', () {
        for (final json in [
          {'rel_before': '60'},
          {'unconditional': true},
          {'abs_before_epoch': null},
        ]) {
          expect(
            ClaimantPredicateResponse.fromJson(json).beforeAbsoluteTimeEpoch,
            isNull,
          );
        }
      });
    });

    test('parses unconditional predicate', () {
      final json = {'unconditional': true};

      final predicate = ClaimantPredicateResponse.fromJson(json);

      expect(predicate.unconditional, isTrue);
      expect(predicate.and, isNull);
      expect(predicate.or, isNull);
      expect(predicate.not, isNull);
      expect(predicate.beforeAbsoluteTime, isNull);
      expect(predicate.beforeRelativeTime, isNull);
    });

    test('parses beforeAbsoluteTime predicate', () {
      final json = {'abs_before': '2024-12-31T23:59:59Z'};

      final predicate = ClaimantPredicateResponse.fromJson(json);

      expect(predicate.beforeAbsoluteTime, equals('2024-12-31T23:59:59Z'));
      expect(predicate.unconditional, isNull);
    });

    test('parses beforeRelativeTime predicate', () {
      final json = {'rel_before': '86400'};

      final predicate = ClaimantPredicateResponse.fromJson(json);

      expect(predicate.beforeRelativeTime, equals('86400'));
      expect(predicate.unconditional, isNull);
    });

    test('parses AND predicate with nested conditions', () {
      final json = {
        'and': [
          {'abs_before': '2024-12-31T23:59:59Z'},
          {'rel_before': '86400'},
        ],
      };

      final predicate = ClaimantPredicateResponse.fromJson(json);

      expect(predicate.and, isNotNull);
      expect(predicate.and!.length, equals(2));
      expect(
        predicate.and![0].beforeAbsoluteTime,
        equals('2024-12-31T23:59:59Z'),
      );
      expect(predicate.and![1].beforeRelativeTime, equals('86400'));
    });

    test('parses OR predicate with nested conditions', () {
      final json = {
        'or': [
          {'unconditional': true},
          {'abs_before': '2024-12-31T23:59:59Z'},
        ],
      };

      final predicate = ClaimantPredicateResponse.fromJson(json);

      expect(predicate.or, isNotNull);
      expect(predicate.or!.length, equals(2));
      expect(predicate.or![0].unconditional, isTrue);
      expect(
        predicate.or![1].beforeAbsoluteTime,
        equals('2024-12-31T23:59:59Z'),
      );
    });

    test('parses NOT predicate', () {
      final json = {
        'not': {'abs_before': '2024-01-01T00:00:00Z'},
      };

      final predicate = ClaimantPredicateResponse.fromJson(json);

      expect(predicate.not, isNotNull);
      expect(predicate.not!.beforeAbsoluteTime, equals('2024-01-01T00:00:00Z'));
    });

    test('parses complex nested predicate', () {
      final json = {
        'and': [
          {
            'or': [
              {'unconditional': true},
              {'abs_before': '2024-12-31T23:59:59Z'},
            ],
          },
          {
            'not': {'rel_before': '3600'},
          },
        ],
      };

      final predicate = ClaimantPredicateResponse.fromJson(json);

      expect(predicate.and, isNotNull);
      expect(predicate.and!.length, equals(2));
      expect(predicate.and![0].or, isNotNull);
      expect(predicate.and![0].or!.length, equals(2));
      expect(predicate.and![1].not, isNotNull);
    });
  });

  group('ClaimableBalanceResponseLinks', () {
    for (final name in ['self', 'transactions', 'operations']) {
      test('rejects missing and null $name', () {
        final json = <String, dynamic>{
          'self': {'href': '/balance'},
          'transactions': {'href': '/balance/transactions'},
          'operations': {'href': '/balance/operations'},
        };
        _expectRequiredField(
          json,
          name,
          ClaimableBalanceResponseLinks.fromJson,
        );
      });
    }

    test('parses links with self', () {
      final json = {
        'transactions': {'href': '/balance/transactions'},
        'operations': {'href': '/balance/operations'},
        'self': {
          'href': 'https://horizon.stellar.org/claimable_balances/test-id',
        },
      };

      final links = ClaimableBalanceResponseLinks.fromJson(json);

      expect(
        links.self.href,
        equals('https://horizon.stellar.org/claimable_balances/test-id'),
      );
    });
  });
}

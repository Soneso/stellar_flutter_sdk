import 'dart:convert';

import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import 'recording_client.dart';

const horizonUrl = 'https://horizon.example.com';
const submitTransaction = 'POST $horizonUrl/transactions';
const transactionHash = 'abc123def456';

/// The sequence number of every account that Horizon serves.
final accountSequence = BigInt.from(100);

/// The answer to an accepted transaction, whose result is one successful
/// payment.
const acceptedJson =
    '''
{
  "hash": "$transactionHash",
  "ledger": 8,
  "result_xdr": "AAAAAAAAAGQAAAAAAAAAAQAAAAAAAAABAAAAAAAAAAA="
}''';

String getAccount(String accountId) => 'GET $horizonUrl/accounts/$accountId';

/// Horizon's part of a [RecordingClient]: accounts and submitted transactions.
extension MockHorizon on RecordingClient {
  /// Serves the account [accountId] with the data entries [data] and the two
  /// authorization flags.
  void answerAccount(
    String accountId, {
    Map<String, String> data = const {},
    bool authRequired = false,
    bool authRevocable = false,
  }) {
    const links = [
      'self',
      'transactions',
      'operations',
      'payments',
      'effects',
      'offers',
      'trades',
      'data',
    ];
    answer(
      getAccount(accountId),
      json.encode({
        'account_id': accountId,
        'sequence': '$accountSequence',
        'paging_token': accountId,
        'subentry_count': data.length,
        'last_modified_ledger': 7,
        'thresholds': {
          'low_threshold': 0,
          'med_threshold': 0,
          'high_threshold': 0,
        },
        'flags': {
          'auth_required': authRequired,
          'auth_revocable': authRevocable,
          'auth_immutable': false,
          'auth_clawback_enabled': false,
        },
        'balances': [],
        'signers': [
          {'key': accountId, 'type': 'ed25519_public_key', 'weight': 1},
        ],
        'data': {
          for (final MapEntry(:key, :value) in data.entries)
            key: base64.encode(utf8.encode(value)),
        },
        'num_sponsoring': 0,
        'num_sponsored': 0,
        '_links': {
          for (final link in links)
            link: {'href': '$horizonUrl/accounts/$accountId/$link'},
        },
      }),
    );
  }

  /// Accepts every submitted transaction.
  void acceptTransactions() => answer(submitTransaction, acceptedJson);

  /// The submitted transactions in the order of arrival.
  List<Transaction> get submittedTransactions => [
    for (final (index, request) in requests.indexed)
      if (endpoints[index] == submitTransaction)
        AbstractTransaction.fromEnvelopeXdrString(request.bodyFields['tx']!)
            as Transaction,
  ];
}

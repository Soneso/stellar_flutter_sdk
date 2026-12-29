import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../expectations.dart';
import '../recording_client.dart';

const tomlEndpoint = 'GET https://example.com/.well-known/stellar.toml';
const transferServer = 'https://anchor.example.com/sep6';
const infoEndpoint = 'GET $transferServer/info';
const depositEndpoint = 'GET $transferServer/deposit';
const withdrawEndpoint = 'GET $transferServer/withdraw';
const transactionEndpoint = 'GET $transferServer/transaction';
const jwtToken = 'sep10-token';
const accountId = 'GBWMCCC3NHSKLAOJDBKKYW7SSH2PFTTNVFKWSGLWGDLEBKLOVP5JLBBP';
const anchorAccountId =
    'GCIBUCGPOHWMMMFPFTDWBSVHQRT4DIBJ7AD6BZJYDITBK2LCVBYW7HUQ';
const callbackUrl = 'https://wallet.example.com/callback';

const depositJson = '''
{
  "id": "9421871e-0623-4356-b7b5-5996da122f3e",
  "how": "Make a payment to Bank: 121122676 Account: 13719713158835300",
  "instructions": {
    "organization.bank_number": {
      "value": "121122676",
      "description": "US bank routing number"
    }
  },
  "fee_fixed": 0.5,
  "fee_percent": 1.5,
  "min_amount": 10,
  "max_amount": 10000,
  "eta": 3600,
  "extra_info": {"message": "Please include your name in the memo."}
}''';

const withdrawJson =
    '''
{
  "account_id": "$anchorAccountId",
  "memo_type": "id",
  "memo": "123",
  "id": "9421871e-0623-4356-b7b5-5996da122f3e",
  "fee_fixed": 1,
  "fee_percent": 0.5,
  "min_amount": 5,
  "max_amount": 50000,
  "eta": 7200
}''';

void main() {
  late RecordingClient client;
  late TransferServerService transferService;

  setUp(() {
    client = RecordingClient();
    transferService = TransferServerService(transferServer, httpClient: client);
  });

  /// The query of the only request, which carries the token to [endpoint].
  Map<String, String> authorizedQuery(String endpoint) {
    expectAuthorizedRequests(client, jwtToken, [endpoint]);
    return client.requests.single.url.queryParameters;
  }

  // documentation/sep/sep-06.md, "Quick example", "From domain (recommended)"
  // and "Complete deposit flow"
  test('deposits and polls until the transaction is completed', () async {
    client.answer(tomlEndpoint, 'TRANSFER_SERVER="$transferServer"');
    client.answer(infoEndpoint, '{"deposit": {"USD": {"enabled": true}}}');
    client.answer(depositEndpoint, depositJson);
    void answerWithStatus(String status) =>
        client.answer(transactionEndpoint, '''
{
  "transaction": {
    "id": "9421871e-0623-4356-b7b5-5996da122f3e",
    "kind": "deposit",
    "status": "$status",
    "amount_out": "98.00"
  }
}''');

    final transferService = await TransferServerService.fromDomain(
      'example.com',
      httpClient: client,
    );
    final info = await transferService.info();
    expect(info.depositAssets!['USD']!.enabled, true);

    final depositResponse = await transferService.deposit(
      DepositRequest(
        assetCode: 'USD',
        account: accountId,
        type: 'bank_account',
        amount: '100.00',
        claimableBalanceSupported: 'true',
        jwt: jwtToken,
      ),
    );

    final txRequest = AnchorTransactionRequest();
    txRequest.id = depositResponse.id;
    txRequest.jwt = jwtToken;
    answerWithStatus('pending_user_transfer_start');
    var tx = (await transferService.transaction(txRequest)).transaction;
    expect(tx.status, 'pending_user_transfer_start');
    answerWithStatus('completed');
    tx = (await transferService.transaction(txRequest)).transaction;
    expect(tx.status, 'completed');
    expect(tx.amountOut, '98.00');

    expect(client.endpoints, [
      tomlEndpoint,
      infoEndpoint,
      depositEndpoint,
      transactionEndpoint,
      transactionEndpoint,
    ]);
    final [_, _, depositRequest, ...polls] = client.requests;
    expect(depositRequest.url.queryParameters, {
      'asset_code': 'USD',
      'account': accountId,
      'type': 'bank_account',
      'amount': '100.00',
      'claimable_balance_supported': 'true',
    });
    for (final poll in polls) {
      expect(poll.url.queryParameters, {
        'id': '9421871e-0623-4356-b7b5-5996da122f3e',
      });
    }
    for (final request in [depositRequest, ...polls]) {
      expect(request.headers['Authorization'], 'Bearer $jwtToken');
    }
  });

  // documentation/sep/sep-06.md, "Direct URL" and "Querying anchor info"
  test('reads what the anchor supports', () async {
    client.answer(infoEndpoint, '''
{
  "deposit": {
    "USD": {
      "enabled": true,
      "authentication_required": true,
      "min_amount": 0.1,
      "max_amount": 1000,
      "fee_fixed": 5,
      "fee_percent": 1.5
    },
    "ETH": {"enabled": false}
  },
  "withdraw": {"USD": {"enabled": true}},
  "deposit-exchange": {"USDC": {"enabled": true}},
  "withdraw-exchange": {"USDC": {"enabled": false}},
  "features": {"account_creation": true, "claimable_balances": false},
  "fee": {"enabled": true},
  "transactions": {"enabled": true},
  "transaction": {"enabled": false}
}''');

    final info = await transferService.info();

    expect(info.depositAssets!.keys, ['USD', 'ETH']);
    final asset = info.depositAssets!['USD']!;
    expect(asset.enabled, true);
    expect(asset.authenticationRequired, true);
    expect(asset.minAmount, 0.1);
    expect(asset.maxAmount, 1000);
    expect(asset.feeFixed, 5);
    expect(asset.feePercent, 1.5);
    expect(info.depositAssets!['ETH']!.enabled, false);
    expect(info.withdrawAssets!['USD']!.enabled, true);
    expect(info.depositExchangeAssets!['USDC']!.enabled, true);
    expect(info.withdrawExchangeAssets!['USDC']!.enabled, false);
    expect(info.featureFlags!.accountCreation, true);
    expect(info.featureFlags!.claimableBalances, false);
    expect(info.feeInfo!.enabled, true);
    expect(info.transactionsInfo!.enabled, true);
    expect(info.transactionInfo!.enabled, false);
    expect(client.endpoints, [infoEndpoint]);
    expect(client.requests.single.url.query, isEmpty);
  });

  // documentation/sep/sep-06.md, "Basic deposit request"
  test('requests deposit instructions', () async {
    client.answer(depositEndpoint, depositJson);

    final response = await transferService.deposit(
      DepositRequest(
        assetCode: 'USD',
        account: accountId,
        jwt: jwtToken,
        type: 'bank_account',
        amount: '100.00',
      ),
    );

    expect(
      response.how,
      'Make a payment to Bank: 121122676 Account: 13719713158835300',
    );
    final instruction = response.instructions!['organization.bank_number']!;
    expect(instruction.value, '121122676');
    expect(instruction.description, 'US bank routing number');
    expect(response.id, '9421871e-0623-4356-b7b5-5996da122f3e');
    expect(response.feeFixed, 0.5);
    expect(response.feePercent, 1.5);
    expect(response.minAmount, 10);
    expect(response.maxAmount, 10000);
    expect(response.eta, 3600);
    expect(
      response.extraInfo!.message,
      'Please include your name in the memo.',
    );

    expect(authorizedQuery(depositEndpoint), {
      'asset_code': 'USD',
      'account': accountId,
      'type': 'bank_account',
      'amount': '100.00',
    });
  });

  // documentation/sep/sep-06.md, "Deposit with all options"
  test('sends every option of a deposit', () async {
    client.answer(depositEndpoint, depositJson);

    await transferService.deposit(
      DepositRequest(
        assetCode: 'USD',
        account: accountId,
        memoType: 'id',
        memo: '12345',
        emailAddress: 'user@example.com',
        type: 'SEPA',
        lang: 'en',
        onChangeCallback: callbackUrl,
        amount: '500.00',
        countryCode: 'USA',
        claimableBalanceSupported: 'true',
        customerId: 'cust-123',
        locationId: 'loc-456',
        extraFields: {'custom_field': 'value'},
        jwt: jwtToken,
      ),
    );

    expect(authorizedQuery(depositEndpoint), {
      'asset_code': 'USD',
      'account': accountId,
      'memo_type': 'id',
      'memo': '12345',
      'email_address': 'user@example.com',
      'type': 'SEPA',
      'lang': 'en',
      'on_change_callback': callbackUrl,
      'amount': '500.00',
      'country_code': 'USA',
      'claimable_balance_supported': 'true',
      'customer_id': 'cust-123',
      'location_id': 'loc-456',
      'custom_field': 'value',
    });
  });

  // documentation/sep/sep-06.md, "Basic withdrawal request"
  test('requests withdrawal instructions', () async {
    client.answer(withdrawEndpoint, withdrawJson);

    final response = await transferService.withdraw(
      WithdrawRequest(
        assetCode: 'USDC',
        type: 'bank_account',
        jwt: jwtToken,
        account: accountId,
        amount: '500.00',
      ),
    );

    expect(response.accountId, anchorAccountId);
    expect(response.memoType, 'id');
    expect(response.memo, '123');
    expect(response.id, '9421871e-0623-4356-b7b5-5996da122f3e');
    expect(response.feeFixed, 1);
    expect(response.feePercent, 0.5);
    expect(response.minAmount, 5);
    expect(response.maxAmount, 50000);
    expect(response.eta, 7200);

    expect(authorizedQuery(withdrawEndpoint), {
      'asset_code': 'USDC',
      'type': 'bank_account',
      'account': accountId,
      'amount': '500.00',
    });
  });

  // documentation/sep/sep-06.md, "Withdrawal with all options"
  test('sends every option of a withdrawal', () async {
    client.answer(withdrawEndpoint, withdrawJson);

    await transferService.withdraw(
      WithdrawRequest(
        assetCode: 'USDC',
        type: 'bank_account',
        account: accountId,
        lang: 'en',
        onChangeCallback: callbackUrl,
        amount: '1000.00',
        countryCode: 'DEU',
        refundMemo: 'refund-123',
        refundMemoType: 'text',
        customerId: 'cust-123',
        locationId: 'loc-456',
        extraFields: {'bank_name': 'Example Bank'},
        jwt: jwtToken,
      ),
    );

    expect(authorizedQuery(withdrawEndpoint), {
      'asset_code': 'USDC',
      'type': 'bank_account',
      'account': accountId,
      'lang': 'en',
      'on_change_callback': callbackUrl,
      'amount': '1000.00',
      'country_code': 'DEU',
      'refund_memo': 'refund-123',
      'refund_memo_type': 'text',
      'customer_id': 'cust-123',
      'location_id': 'loc-456',
      'bank_name': 'Example Bank',
    });
  });

  // documentation/sep/sep-06.md, "Deposit exchange"
  test('deposits one asset and receives another', () async {
    const endpoint = 'GET $transferServer/deposit-exchange';
    client.answer(endpoint, depositJson);

    final response = await transferService.depositExchange(
      DepositExchangeRequest(
        destinationAsset: 'USDC',
        sourceAsset: 'iso4217:BRL',
        amount: '480.00',
        account: accountId,
        quoteId: '282837',
        type: 'bank_account',
        jwt: jwtToken,
      ),
    );

    expect(response.id, '9421871e-0623-4356-b7b5-5996da122f3e');
    final instruction = response.instructions!['organization.bank_number']!;
    expect(instruction.value, '121122676');
    expect(authorizedQuery(endpoint), {
      'destination_asset': 'USDC',
      'source_asset': 'iso4217:BRL',
      'amount': '480.00',
      'account': accountId,
      'quote_id': '282837',
      'type': 'bank_account',
    });
  });

  // documentation/sep/sep-06.md, "Withdraw exchange"
  test('withdraws one asset and receives another', () async {
    const endpoint = 'GET $transferServer/withdraw-exchange';
    client.answer(endpoint, withdrawJson);

    final response = await transferService.withdrawExchange(
      WithdrawExchangeRequest(
        sourceAsset: 'USDC',
        destinationAsset: 'iso4217:NGN',
        amount: '100.00',
        type: 'bank_account',
        quoteId: '282838',
        account: accountId,
        jwt: jwtToken,
      ),
    );

    expect(response.id, '9421871e-0623-4356-b7b5-5996da122f3e');
    expect(response.accountId, anchorAccountId);
    expect(response.memo, '123');
    expect(authorizedQuery(endpoint), {
      'source_asset': 'USDC',
      'destination_asset': 'iso4217:NGN',
      'amount': '100.00',
      'type': 'bank_account',
      'quote_id': '282838',
      'account': accountId,
    });
  });

  // documentation/sep/sep-06.md, "Checking fees"
  test('asks for the fee of a deposit', () async {
    const endpoint = 'GET $transferServer/fee';
    client.answer(infoEndpoint, '{"fee": {"enabled": true}}');
    client.answer(endpoint, '{"fee": 0.013}');

    final info = await transferService.info();
    expect(info.feeInfo!.enabled, true);
    expect(client.endpoints, [infoEndpoint]);
    client.requests.clear();
    final feeResponse = await transferService.fee(
      FeeRequest(
        operation: 'deposit',
        assetCode: 'USD',
        amount: 100.00,
        type: 'bank_account',
        jwt: jwtToken,
      ),
    );

    expect(feeResponse.fee, 0.013);
    expect(authorizedQuery(endpoint), {
      'operation': 'deposit',
      'asset_code': 'USD',
      'amount': '100',
      'type': 'bank_account',
    });
  });

  // documentation/sep/sep-06.md, "Transaction history"
  test('lists the transactions of an account', () async {
    const endpoint = 'GET $transferServer/transactions';
    client.answer(endpoint, '''
{
  "transactions": [
    {
      "id": "82fhs729f63dh0v4",
      "kind": "deposit",
      "status": "pending_external",
      "started_at": "2026-03-20T17:05:32Z",
      "amount_fee": "0.1"
    },
    {
      "id": "52fys79f63dh3v2",
      "kind": "deposit-exchange",
      "status": "refunded",
      "started_at": "2026-03-11T17:05:32Z",
      "amount_in": "510",
      "amount_in_asset": "iso4217:BRL",
      "amount_out": "100",
      "amount_out_asset": "stellar:USDC:$anchorAccountId",
      "fee_details": {"total": "5", "asset": "iso4217:BRL"},
      "refunds": {"amount_refunded": "10", "amount_fee": "5", "payments": []}
    }
  ]
}''');

    final response = await transferService.transactions(
      AnchorTransactionsRequest(
        assetCode: 'USD',
        account: accountId,
        jwt: jwtToken,
        noOlderThan: DateTime.utc(2026, 3),
        limit: 10,
        kind: 'deposit',
        pagingId: '82fhs729f63dh0v3',
        lang: 'en',
      ),
    );

    final [deposit, exchange] = response.transactions;
    expect(deposit.id, '82fhs729f63dh0v4');
    expect(deposit.kind, 'deposit');
    expect(deposit.status, 'pending_external');
    expect(deposit.startedAt, '2026-03-20T17:05:32Z');
    expect(deposit.amountIn, isNull);
    expect(deposit.amountOut, isNull);
    expect(deposit.feeDetails, isNull);
    expect(deposit.amountFee, '0.1');
    expect(exchange.amountIn, '510');
    expect(exchange.amountInAsset, 'iso4217:BRL');
    expect(exchange.amountOut, '100');
    expect(exchange.amountOutAsset, 'stellar:USDC:$anchorAccountId');
    expect(exchange.feeDetails!.total, '5');
    expect(exchange.refunds!.amountRefunded, '10');

    expect(authorizedQuery(endpoint), {
      'asset_code': 'USD',
      'account': accountId,
      'no_older_than': '2026-03-01T00:00:00.000Z',
      'limit': '10',
      'kind': 'deposit',
      'paging_id': '82fhs729f63dh0v3',
      'lang': 'en',
    });
  });

  // documentation/sep/sep-06.md, "Single transaction status"
  test('reads a transaction by each of its IDs', () async {
    client.answer(transactionEndpoint, '''
{
  "transaction": {
    "id": "82fhs729f63dh0v4",
    "kind": "withdrawal",
    "status": "pending_user_transfer_start",
    "user_action_required_by": "2026-03-21T17:05:32Z",
    "withdraw_anchor_account": "$anchorAccountId",
    "withdraw_memo": "186384",
    "withdraw_memo_type": "id",
    "instructions": {
      "organization.bank_number": {
        "value": "121122676",
        "description": "US bank routing number"
      }
    },
    "claimable_balance_id": "00000000929b20b72e5890ab51c24f1cc46fa01c"
  }
}''');
    const stellarTransactionId =
        '17a670bc424ff5ce3b386dbfaae9990b66a2a37b4fbe51547e8794962a3f9e6a';

    final request = AnchorTransactionRequest();
    request.id = '82fhs729f63dh0v4';
    request.jwt = jwtToken;
    final tx = (await transferService.transaction(request)).transaction;

    expect(tx.status, 'pending_user_transfer_start');
    expect(tx.kind, 'withdrawal');
    expect(tx.userActionRequiredBy, '2026-03-21T17:05:32Z');
    expect(tx.withdrawAnchorAccount, anchorAccountId);
    expect(tx.withdrawMemo, '186384');
    expect(tx.withdrawMemoType, 'id');
    final instruction = tx.instructions!['organization.bank_number']!;
    expect(instruction.value, '121122676');
    expect(tx.claimableBalanceId, '00000000929b20b72e5890ab51c24f1cc46fa01c');
    expect(authorizedQuery(transactionEndpoint), {'id': '82fhs729f63dh0v4'});

    client.requests.clear();
    final request2 = AnchorTransactionRequest();
    request2.stellarTransactionId = stellarTransactionId;
    request2.jwt = jwtToken;
    await transferService.transaction(request2);
    expect(authorizedQuery(transactionEndpoint), {
      'stellar_transaction_id': stellarTransactionId,
    });

    client.requests.clear();
    final request3 = AnchorTransactionRequest();
    request3.externalTransactionId = '1238234';
    request3.jwt = jwtToken;
    await transferService.transaction(request3);
    expect(authorizedQuery(transactionEndpoint), {
      'external_transaction_id': '1238234',
    });
  });

  // documentation/sep/sep-06.md, "Updating pending transactions"
  test('updates a transaction that needs more information', () async {
    const patchEndpoint = 'PATCH $transferServer/transactions/82fhs729f63dh0v4';
    client.answer(transactionEndpoint, '''
{
  "transaction": {
    "id": "82fhs729f63dh0v4",
    "kind": "withdrawal",
    "status": "pending_transaction_info_update",
    "required_info_message": "Please provide the correct bank account.",
    "required_info_updates": {
      "transaction": {
        "dest": {"description": "your bank account number"},
        "dest_extra": {"description": "your routing number"}
      }
    }
  }
}''');
    client.answer(patchEndpoint, '');

    final txRequest = AnchorTransactionRequest();
    txRequest.id = '82fhs729f63dh0v4';
    txRequest.jwt = jwtToken;
    final tx = (await transferService.transaction(txRequest)).transaction;

    expect(tx.status, 'pending_transaction_info_update');
    expect(tx.requiredInfoMessage, 'Please provide the correct bank account.');
    expect(
      tx.requiredInfoUpdates!.map(
        (field, info) => MapEntry(field, info.description),
      ),
      {'dest': 'your bank account number', 'dest_extra': 'your routing number'},
    );
    expect(authorizedQuery(transactionEndpoint), {'id': '82fhs729f63dh0v4'});

    client.requests.clear();
    final patchResponse = await transferService.patchTransaction(
      PatchTransactionRequest(
        '82fhs729f63dh0v4',
        fields: {'dest': '12345678901234', 'dest_extra': '021000021'},
        jwt: jwtToken,
      ),
    );

    expect(patchResponse.statusCode, 200);
    expect(authorizedQuery(patchEndpoint), isEmpty);
  });

  // documentation/sep/sep-06.md, "Error handling"
  test('throws when the anchor asks for a login or customer data', () async {
    Future<DepositResponse> deposit(String answer) {
      client.answer(depositEndpoint, answer, status: 403);
      return transferService.deposit(
        DepositRequest(assetCode: 'USD', account: accountId, jwt: jwtToken),
      );
    }

    await expectLater(
      deposit('{"type": "authentication_required"}'),
      throwsA(isA<AuthenticationRequiredException>()),
    );
    await expectLater(
      deposit('''
{
  "type": "non_interactive_customer_info_needed",
  "fields": ["family_name", "tax_id"]
}'''),
      throwsA(
        isA<CustomerInformationNeededException>().having(
          (e) => e.response.fields,
          'fields',
          ['family_name', 'tax_id'],
        ),
      ),
    );
    await expectLater(
      deposit('''
{
  "type": "customer_info_status",
  "status": "denied",
  "more_info_url": "https://anchor.example.com/kycstatus"
}'''),
      throwsA(
        isA<CustomerInformationStatusException>()
            .having((e) => e.response.status, 'status', 'denied')
            .having(
              (e) => e.response.moreInfoUrl,
              'moreInfoUrl',
              'https://anchor.example.com/kycstatus',
            ),
      ),
    );
    await expectLater(
      deposit('''
{"type": "customer_info_status", "status": "pending", "eta": 3600}'''),
      throwsA(
        isA<CustomerInformationStatusException>()
            .having((e) => e.response.status, 'status', 'pending')
            .having((e) => e.response.eta, 'eta', 3600),
      ),
    );
    expect(client.endpoints, List.filled(4, depositEndpoint));
  });
}

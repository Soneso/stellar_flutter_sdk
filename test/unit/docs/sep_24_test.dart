import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../expectations.dart';
import '../mock_horizon.dart';
import '../recording_client.dart';

const transferServer = 'https://api.anchor.com/sep24';
const anchorToml = 'GET https://anchor.example.com/.well-known/stellar.toml';
const getInfo = 'GET $transferServer/info';
const getFee = 'GET $transferServer/fee';
const getTransaction = 'GET $transferServer/transaction';
const getTransactions = 'GET $transferServer/transactions';
const postDeposit = 'POST $transferServer/transactions/deposit/interactive';
const postWithdrawal = 'POST $transferServer/transactions/withdraw/interactive';
const jwtToken = 'sep10-token';
const interactiveUrl = 'https://api.anchor.com/kycflow?id=82fhs729f63dh0v4';
const transactionId = '82fhs729f63dh0v4';
const accountId = 'GBWMCCC3NHSKLAOJDBKKYW7SSH2PFTTNVFKWSGLWGDLEBKLOVP5JLBBP';

void main() {
  late RecordingClient client;
  late TransferServerSEP24Service service;

  setUp(() {
    client = RecordingClient();
    for (final endpoint in [postDeposit, postWithdrawal]) {
      client.answer(endpoint, '''
{
  "type": "interactive_customer_info_needed",
  "url": "$interactiveUrl",
  "id": "$transactionId"
}''');
    }
    service = TransferServerSEP24Service(transferServer, httpClient: client);
  });

  /// Starts a deposit and returns the fields the anchor received.
  Future<Map<String, Object>> sendDeposit(SEP24DepositRequest request) async {
    await service.deposit(request..jwt = jwtToken);
    expectAuthorizedRequests(client, jwtToken, [postDeposit]);
    return client.requests.single.multipartFields;
  }

  /// Starts a withdrawal and returns the fields the anchor received.
  Future<Map<String, Object>> sendWithdrawal(
    SEP24WithdrawRequest request,
  ) async {
    await service.withdraw(request..jwt = jwtToken);
    expectAuthorizedRequests(client, jwtToken, [postWithdrawal]);
    return client.requests.single.multipartFields;
  }

  void answerWithTransaction(Map<String, Object?> transaction) =>
      client.answer(getTransaction, json.encode({'transaction': transaction}));

  // documentation/sep/sep-24.md, "Quick example"
  test('finds the server by domain and starts a deposit', () async {
    client.answer(anchorToml, 'TRANSFER_SERVER_SEP0024="$transferServer"');

    final service = await TransferServerSEP24Service.fromDomain(
      'anchor.example.com',
      httpClient: client,
      httpRequestHeaders: {'User-Agent': 'MyWallet/1.0'},
    );
    final request = SEP24DepositRequest()
      ..jwt = jwtToken
      ..assetCode = 'USD';
    final response = await service.deposit(request);

    expect(response.type, 'interactive_customer_info_needed');
    expect(response.url, interactiveUrl);
    expect(response.id, transactionId);

    expect(client.endpoints, [anchorToml, postDeposit]);
    expect(
      client.requests.map((request) => request.headers['User-Agent']),
      everyElement('MyWallet/1.0'),
    );
    final sent = client.requests.last;
    expect(sent.headers['Authorization'], 'Bearer $jwtToken');
    expect(sent.multipartFields, {'asset_code': 'USD'});
  });

  // documentation/sep/sep-24.md, "Getting anchor information"
  test('gets the assets, fees and features of the anchor', () async {
    client.answer(getInfo, '''
{
  "deposit": {
    "USD": {
      "enabled": true,
      "min_amount": 0.1,
      "max_amount": 1000,
      "fee_fixed": 5,
      "fee_percent": 1,
      "fee_minimum": 2
    },
    "native": {"enabled": true}
  },
  "withdraw": {"USD": {"enabled": false}},
  "fee": {"enabled": true, "authentication_required": true},
  "features": {"account_creation": true, "claimable_balances": false}
}''');

    final info = await service.info();
    await service.info('de');

    expect(info.depositAssets!.keys, ['USD', 'native']);
    final usd = info.depositAssets!['USD']!;
    expect(usd.enabled, isTrue);
    expect(usd.minAmount, 0.1);
    expect(usd.maxAmount, 1000);
    expect(usd.feeFixed, 5);
    expect(usd.feePercent, 1);
    expect(usd.feeMinimum, 2);
    expect(info.withdrawAssets!.keys, ['USD']);
    expect(info.withdrawAssets!['USD']!.enabled, isFalse);
    expect(info.featureFlags!.accountCreation, isTrue);
    expect(info.featureFlags!.claimableBalances, isFalse);
    expect(info.feeEndpointInfo!.enabled, isTrue);
    expect(info.feeEndpointInfo!.authenticationRequired, isTrue);

    expect(client.endpoints, [getInfo, getInfo]);
    expect(client.requests.map((request) => request.url.queryParameters), [
      isEmpty,
      {'lang': 'de'},
    ]);
  });

  // documentation/sep/sep-24.md, "Deposit with amount and account options"
  test('sends the amount and the account options of a deposit', () async {
    final request = SEP24DepositRequest()
      ..assetCode = 'USD'
      ..amount = '100.0'
      ..account = accountId
      ..memo = '12345'
      ..memoType = 'id'
      ..lang = 'en-US';

    expect(await sendDeposit(request), {
      'asset_code': 'USD',
      'amount': '100.0',
      'account': accountId,
      'memo': '12345',
      'memo_type': 'id',
      'lang': 'en-US',
    });
  });

  // documentation/sep/sep-24.md, "Deposit with asset issuer"
  test('sends the issuer of the deposited asset', () async {
    const issuer = 'GDUKMGUGDZQK6YHYA5Z6AY2G4XDSZPSZ3SW5UN3ARVMO6QSRDWP5YLEX';
    final request = SEP24DepositRequest()
      ..assetCode = 'USD'
      ..assetIssuer = issuer;

    expect(await sendDeposit(request), {
      'asset_code': 'USD',
      'asset_issuer': issuer,
    });
  });

  // documentation/sep/sep-24.md, "Deposit with SEP-38 quote"
  test('sends the quote of a deposit', () async {
    final request = SEP24DepositRequest()
      ..assetCode = 'USDC'
      ..quoteId = 'quote-abc-123'
      ..sourceAsset = 'iso4217:EUR'
      ..amount = '100.0';

    expect(await sendDeposit(request), {
      'asset_code': 'USDC',
      'quote_id': 'quote-abc-123',
      'source_asset': 'iso4217:EUR',
      'amount': '100.0',
    });
  });

  // documentation/sep/sep-24.md, "Pre-filling KYC data"
  test('sends the KYC data of a person', () async {
    final personFields = NaturalPersonKYCFields()
      ..firstName = 'Jane'
      ..lastName = 'Doe'
      ..emailAddress = 'jane@example.com'
      ..mobileNumber = '+1234567890';
    final request = SEP24DepositRequest()
      ..assetCode = 'USD'
      ..kycFields = (StandardKYCFields()
        ..naturalPersonKYCFields = personFields);

    expect(await sendDeposit(request), {
      'asset_code': 'USD',
      'first_name': 'Jane',
      'last_name': 'Doe',
      'email_address': 'jane@example.com',
      'mobile_number': '+1234567890',
    });
  });

  // documentation/sep/sep-24.md, "Pre-filling organization KYC data"
  test('sends the KYC data of an organization', () async {
    final orgFields = OrganizationKYCFields()
      ..name = 'Acme Corporation'
      ..registeredAddress = '123 Business St, Suite 100'
      ..email = 'contact@acme.com';
    final request = SEP24DepositRequest()
      ..assetCode = 'USD'
      ..kycFields = (StandardKYCFields()..organizationKYCFields = orgFields);

    expect(await sendDeposit(request), {
      'asset_code': 'USD',
      'organization.name': 'Acme Corporation',
      'organization.registered_address': '123 Business St, Suite 100',
      'organization.email': 'contact@acme.com',
    });
  });

  // documentation/sep/sep-24.md, "Custom fields and files"
  test('sends custom fields and files', () async {
    final proofOfIncome = Uint8List.fromList([0x25, 0x50, 0x44, 0x46, 0xff]);
    final request = SEP24DepositRequest()
      ..assetCode = 'USD'
      ..customFields = {
        'employer_name': 'Tech Corp',
        'occupation': 'Software Engineer',
      }
      ..customFiles = {'proof_of_income': proofOfIncome};

    expect(await sendDeposit(request), {
      'asset_code': 'USD',
      'employer_name': 'Tech Corp',
      'occupation': 'Software Engineer',
      'proof_of_income': proofOfIncome,
    });
  });

  // documentation/sep/sep-24.md, "Deposit with claimable balance support"
  test('announces the support of claimable balances', () async {
    final request = SEP24DepositRequest()
      ..assetCode = 'USD'
      ..claimableBalanceSupported = 'true';

    expect(await sendDeposit(request), {
      'asset_code': 'USD',
      'claimable_balance_supported': 'true',
    });
  });

  // documentation/sep/sep-24.md, "Deposit native XLM"
  test('sends the native asset without an issuer', () async {
    final request = SEP24DepositRequest()..assetCode = 'native';

    expect(await sendDeposit(request), {'asset_code': 'native'});
  });

  // documentation/sep/sep-24.md, "Basic withdrawal"
  test('starts a withdrawal', () async {
    final request = SEP24WithdrawRequest()
      ..jwt = jwtToken
      ..assetCode = 'USD';
    final response = await service.withdraw(request);

    expect(response.url, interactiveUrl);
    expect(response.id, transactionId);
    expectAuthorizedRequests(client, jwtToken, [postWithdrawal]);
    expect(client.requests.single.multipartFields, {'asset_code': 'USD'});
  });

  // documentation/sep/sep-24.md, "Withdrawal with options"
  test('sends the amount, account and language of a withdrawal', () async {
    final request = SEP24WithdrawRequest()
      ..assetCode = 'USD'
      ..amount = '500.0'
      ..account = accountId
      ..lang = 'de';

    expect(await sendWithdrawal(request), {
      'asset_code': 'USD',
      'amount': '500.0',
      'account': accountId,
      'lang': 'de',
    });
  });

  // documentation/sep/sep-24.md, "Withdrawal with refund memo"
  test('sends the memo for a refund', () async {
    final request = SEP24WithdrawRequest()
      ..assetCode = 'USD'
      ..amount = '500.0'
      ..refundMemo = 'refund-123'
      ..refundMemoType = 'text';

    expect(await sendWithdrawal(request), {
      'asset_code': 'USD',
      'amount': '500.0',
      'refund_memo': 'refund-123',
      'refund_memo_type': 'text',
    });
  });

  // documentation/sep/sep-24.md, "Withdrawal with SEP-38 quote (asset exchange)"
  test('sends the quote of a withdrawal', () async {
    final request = SEP24WithdrawRequest()
      ..assetCode = 'USDC'
      ..quoteId = 'quote-xyz-789'
      ..destinationAsset = 'iso4217:EUR'
      ..amount = '500.0';

    expect(await sendWithdrawal(request), {
      'asset_code': 'USDC',
      'quote_id': 'quote-xyz-789',
      'destination_asset': 'iso4217:EUR',
      'amount': '500.0',
    });
  });

  // documentation/sep/sep-24.md, "Withdrawal with KYC data"
  test('sends the KYC and bank data of a withdrawal', () async {
    final bankFields = FinancialAccountKYCFields()
      ..bankAccountNumber = '123456789'
      ..bankNumber = '987654321';
    final personFields = NaturalPersonKYCFields()
      ..firstName = 'John'
      ..lastName = 'Smith'
      ..emailAddress = 'john@example.com'
      ..financialAccountKYCFields = bankFields;
    final request = SEP24WithdrawRequest()
      ..assetCode = 'USD'
      ..kycFields = (StandardKYCFields()
        ..naturalPersonKYCFields = personFields);

    expect(await sendWithdrawal(request), {
      'asset_code': 'USD',
      'first_name': 'John',
      'last_name': 'Smith',
      'email_address': 'john@example.com',
      'bank_account_number': '123456789',
      'bank_number': '987654321',
    });
  });

  // documentation/sep/sep-24.md, "Completing a withdrawal payment"
  test('pays the anchor to complete a withdrawal', () async {
    final sourceKeyPair = KeyPair.random();
    final anchorAccountId = KeyPair.random().accountId;
    final issuerId = KeyPair.random().accountId;
    client.answerAccount(sourceKeyPair.accountId);
    client.acceptTransactions();
    answerWithTransaction({
      'id': transactionId,
      'kind': 'withdrawal',
      'status': 'pending_user_transfer_start',
      'started_at': '2024-03-20T17:00:02Z',
      'amount_in': '510.25',
      'withdraw_anchor_account': anchorAccountId,
      'withdraw_memo': 'withdrawal-186384',
      'withdraw_memo_type': 'text',
    });

    final txRequest = SEP24TransactionRequest()
      ..jwt = jwtToken
      ..id = transactionId;
    final tx = (await service.transaction(txRequest)).transaction;
    expectAuthorizedRequests(client, jwtToken, [getTransaction]);
    expect(client.requests.single.url.queryParameters, {'id': transactionId});
    expect(tx.kind, 'withdrawal');
    expect(tx.status, 'pending_user_transfer_start');
    expect(tx.withdrawMemoType, 'text');

    final sdk = StellarSDK(horizonUrl)..httpClient = client;
    final sourceAccount = await sdk.accounts.account(sourceKeyPair.accountId);
    final asset = Asset.createNonNativeAsset('USD', issuerId);
    final transaction = TransactionBuilder(sourceAccount)
        .addOperation(
          PaymentOperationBuilder(
            tx.withdrawAnchorAccount!,
            asset,
            tx.amountIn!,
          ).build(),
        )
        .addMemo(Memo.text(tx.withdrawMemo!))
        .build();
    transaction.sign(sourceKeyPair, Network.TESTNET);
    await sdk.submitTransaction(transaction);

    expect(client.endpoints, [
      getTransaction,
      getAccount(sourceKeyPair.accountId),
      submitTransaction,
    ]);
    final submitted = client.submittedTransactions.single;
    expect((submitted.memo as MemoText).text, 'withdrawal-186384');
    final payment = submitted.operations.single as PaymentOperation;
    expect(payment.destination.accountId, anchorAccountId);
    expect(payment.asset, asset);
    expect(payment.amount, '510.25');
    expectSignedBy(submitted, [sourceKeyPair]);
  });

  // documentation/sep/sep-24.md, "Get a single transaction by ID"
  test('gets a transaction by its ID and reads its fields', () async {
    const claimableBalanceId =
        '00000000929b20b72e5890ab51c24f1cc46fa01c4f318d8d33367d24dd614cfdf5491072';
    answerWithTransaction({
      'id': transactionId,
      'kind': 'deposit',
      'status': 'pending_user',
      'kyc_verified': true,
      'more_info_url': 'https://youranchor.com/tx/242523523',
      'amount_in': '18.34',
      'amount_out': '18.24',
      'amount_fee': '0.1',
      'started_at': '2024-03-20T17:05:32Z',
      'user_action_required_by': '2024-03-21T17:05:32Z',
      'message': 'Confirm the transfer.',
      'claimable_balance_id': claimableBalanceId,
    });

    final request = SEP24TransactionRequest()
      ..jwt = jwtToken
      ..id = transactionId;
    final tx = (await service.transaction(request)).transaction;

    expect(tx.id, transactionId);
    expect(tx.kind, 'deposit');
    expect(tx.status, 'pending_user');
    expect(tx.kycVerified, isTrue);
    expect(tx.moreInfoUrl, 'https://youranchor.com/tx/242523523');
    expect(tx.amountIn, '18.34');
    expect(tx.amountOut, '18.24');
    expect(tx.amountFee, '0.1');
    expect(tx.startedAt, '2024-03-20T17:05:32Z');
    expect(tx.userActionRequiredBy, '2024-03-21T17:05:32Z');
    expect(tx.message, 'Confirm the transfer.');
    expect(tx.claimableBalanceId, claimableBalanceId);

    expectAuthorizedRequests(client, jwtToken, [getTransaction]);
    expect(client.requests.single.url.queryParameters, {'id': transactionId});
  });

  // documentation/sep/sep-24.md, "Get transaction by Stellar transaction ID"
  test('gets a transaction by its Stellar and its external ID', () async {
    const stellarTransactionId =
        '17a670bc424ff5ce3b386dbfaae9990b66a2a37b4fbe51547e8794962a3f9e6a';
    answerWithTransaction({
      'id': transactionId,
      'kind': 'deposit',
      'status': 'completed',
      'started_at': '2024-03-20T17:05:32Z',
      'stellar_transaction_id': stellarTransactionId,
      'external_transaction_id': 'BANK-REF-123456',
    });

    final byStellarId = await service.transaction(
      SEP24TransactionRequest()
        ..jwt = jwtToken
        ..stellarTransactionId = stellarTransactionId,
    );
    final byExternalId = await service.transaction(
      SEP24TransactionRequest()
        ..jwt = jwtToken
        ..externalTransactionId = 'BANK-REF-123456',
    );

    expect(byStellarId.transaction.stellarTransactionId, stellarTransactionId);
    expect(byExternalId.transaction.externalTransactionId, 'BANK-REF-123456');
    expectAuthorizedRequests(client, jwtToken, [
      getTransaction,
      getTransaction,
    ]);
    expect(client.requests.map((request) => request.url.queryParameters), [
      {'stellar_transaction_id': stellarTransactionId},
      {'external_transaction_id': 'BANK-REF-123456'},
    ]);
  });

  // documentation/sep/sep-24.md, "Get transaction history"
  test('gets the filtered history and its next page', () async {
    client.answer(getTransactions, '''
{
  "transactions": [
    {
      "id": "tx-1",
      "kind": "deposit",
      "status": "pending_external",
      "amount_in": "18.34",
      "started_at": "2024-03-20T17:05:32Z"
    },
    {
      "id": "tx-2",
      "kind": "deposit",
      "status": "completed",
      "started_at": "2024-03-19T17:05:32Z"
    }
  ]
}''');

    final request = SEP24TransactionsRequest()
      ..jwt = jwtToken
      ..assetCode = 'USD'
      ..limit = 10
      ..kind = 'deposit'
      ..noOlderThan = DateTime.utc(2024, 1, 1)
      ..lang = 'en';
    final transactions = (await service.transactions(request)).transactions;
    request.pagingId = transactions.last.id;
    await service.transactions(request);

    expect(transactions.map((tx) => (tx.id, tx.kind, tx.status, tx.amountIn)), [
      ('tx-1', 'deposit', 'pending_external', '18.34'),
      ('tx-2', 'deposit', 'completed', null),
    ]);
    expectAuthorizedRequests(client, jwtToken, [
      getTransactions,
      getTransactions,
    ]);
    const query = {
      'asset_code': 'USD',
      'limit': '10',
      'kind': 'deposit',
      'no_older_than': '2024-01-01T00:00:00.000Z',
      'lang': 'en',
    };
    expect(client.requests.map((request) => request.url.queryParameters), [
      query,
      {...query, 'paging_id': 'tx-2'},
    ]);
  });

  // documentation/sep/sep-24.md, "Handling refunds"
  test('reads the refund of a transaction', () async {
    answerWithTransaction({
      'id': transactionId,
      'kind': 'withdrawal',
      'status': 'refunded',
      'started_at': '2024-03-20T17:00:02Z',
      'refunds': {
        'amount_refunded': '10',
        'amount_fee': '5',
        'payments': [
          {'id': 'b9d0b229', 'id_type': 'stellar', 'amount': '6', 'fee': '1'},
          {'id': '1937103', 'id_type': 'external', 'amount': '4', 'fee': '4'},
        ],
      },
    });

    final request = SEP24TransactionRequest()
      ..jwt = jwtToken
      ..id = transactionId;
    final tx = (await service.transaction(request)).transaction;

    expect(tx.status, 'refunded');
    final refund = tx.refunds!;
    expect(refund.amountRefunded, '10');
    expect(refund.amountFee, '5');
    expect(refund.payments.map((p) => (p.id, p.idType, p.amount, p.fee)), [
      ('b9d0b229', 'stellar', '6', '1'),
      ('1937103', 'external', '4', '4'),
    ]);
    expectAuthorizedRequests(client, jwtToken, [getTransaction]);
    expect(client.requests.single.url.queryParameters, {'id': transactionId});
  });

  // documentation/sep/sep-24.md, "Error handling"
  test('throws the typed exception of each error answer', () async {
    Future<void> deposit() => service.deposit(
      SEP24DepositRequest()
        ..jwt = jwtToken
        ..assetCode = 'USD',
    );
    Future<void> queryTransaction() => service.transaction(
      SEP24TransactionRequest()
        ..jwt = jwtToken
        ..id = 'invalid-or-unknown-id',
    );

    for (final (endpoint, call) in [
      (postDeposit, deposit),
      (getTransaction, queryTransaction),
    ]) {
      client.answer(
        endpoint,
        '{"type": "authentication_required"}',
        status: 403,
      );
      await expectLater(
        call(),
        throwsA(isA<SEP24AuthenticationRequiredException>()),
      );
      client.answer(endpoint, '{"error": "Unsupported asset"}', status: 400);
      await expectLater(
        call(),
        throwsA(
          isA<RequestErrorException>().having(
            (e) => e.error,
            'error',
            'Unsupported asset',
          ),
        ),
      );
    }

    client.answer(getTransaction, '{"error": "not found"}', status: 404);
    await expectLater(
      queryTransaction(),
      throwsA(isA<SEP24TransactionNotFoundException>()),
    );

    expectAuthorizedRequests(client, jwtToken, [
      ...List.filled(2, postDeposit),
      ...List.filled(3, getTransaction),
    ]);
    expect(
      client.requests.take(2).map((request) => request.multipartFields),
      everyElement({'asset_code': 'USD'}),
    );
    expect(
      client.requests.skip(2).map((request) => request.url.queryParameters),
      everyElement({'id': 'invalid-or-unknown-id'}),
    );
  });

  // documentation/sep/sep-24.md, "Fee information (deprecated)"
  test('gets the fee of a deposit', () async {
    client.answer(getFee, '{"fee": 0.013}');

    final feeRequest = SEP24FeeRequest()
      ..operation = 'deposit'
      ..assetCode = 'USD'
      ..amount = 1000.0
      ..jwt = jwtToken
      ..type = 'bank_account';
    final feeResponse = await service.fee(feeRequest);

    expect(feeResponse.fee, 0.013);
    expectAuthorizedRequests(client, jwtToken, [getFee]);
    expect(client.requests.single.url.queryParameters, {
      'operation': 'deposit',
      'asset_code': 'USD',
      'amount': '1000',
      'type': 'bank_account',
    });
  });

  // documentation/sep/sep-24.md, "Polling strategy"
  test('asks for the transaction until its status is terminal', () async {
    const statuses = ['pending_anchor', 'pending_stellar', 'completed'];
    client.answerWith(getTransaction, (_) async {
      final status = statuses[client.requests.length - 1];
      return http.Response(
        json.encode({
          'transaction': {
            'id': transactionId,
            'kind': 'deposit',
            'status': status,
            if (status == 'pending_anchor') 'status_eta': 3600,
            'started_at': '2024-03-20T17:05:32Z',
          },
        }),
        200,
      );
    });

    final request = SEP24TransactionRequest()
      ..jwt = jwtToken
      ..id = transactionId;
    final polled = <SEP24Transaction>[];
    do {
      polled.add((await service.transaction(request)).transaction);
    } while (polled.last.status != 'completed');

    expect(polled.map((tx) => (tx.status, tx.statusEta)), [
      ('pending_anchor', 3600),
      ('pending_stellar', null),
      ('completed', null),
    ]);
    expectAuthorizedRequests(client, jwtToken, List.filled(3, getTransaction));
    expect(
      client.requests.map((request) => request.url.queryParameters),
      everyElement({'id': transactionId}),
    );
  });
}

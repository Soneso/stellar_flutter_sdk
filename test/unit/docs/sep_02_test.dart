import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../expectations.dart';
import '../mock_horizon.dart';
import '../recording_client.dart';

const tomlEndpoint = 'GET https://example.com/.well-known/stellar.toml';
const federationServer = 'https://federation.example.com/federation/';
const federationEndpoint = 'GET $federationServer';
const accountId = 'GBVPKXWMAB3FIUJB6T7LF66DABKKA2ZHRHDOQZ25GBAEFZVHTBPJNOJI';
const txId = 'c1b368c00e9852351361e07cc58c54277e7a6366580044ab152b8db9cd8ec52a';

void main() {
  late RecordingClient client;

  setUp(() {
    client = RecordingClient();
    client.answer(tomlEndpoint, 'FEDERATION_SERVER="$federationServer"');
  });

  // documentation/sep/sep-02.md, "Quick example", "Resolving Stellar addresses"
  // and "Testing with MockClient"
  test('resolves a Stellar address', () async {
    client.answer(federationEndpoint, '''
{
  "stellar_address": "bob*example.com",
  "account_id": "$accountId",
  "memo_type": "text",
  "memo": "hello memo text"
}''');

    final response = await Federation.resolveStellarAddress(
      'bob*example.com',
      httpClient: client,
    );

    expect(response.accountId, accountId);
    expect(response.memo, 'hello memo text');
    expect(response.memoType, 'text');
    expect(response.stellarAddress, 'bob*example.com');

    expect(client.endpoints, [tomlEndpoint, federationEndpoint]);
    expect(client.requests.last.url.queryParameters, {
      'q': 'bob*example.com',
      'type': 'name',
    });
  });

  // documentation/sep/sep-02.md, "Reverse lookup (account ID to address)" and
  // "Finding the federation server"
  test('finds the address of an account', () async {
    client.answer(
      federationEndpoint,
      '{"stellar_address": "bob*example.com", "account_id": "$accountId"}',
    );

    final stellarToml = await StellarToml.fromDomain(
      'example.com',
      httpClient: client,
    );
    final response = await Federation.resolveStellarAccountId(
      accountId,
      stellarToml.generalInformation.federationServer!,
      httpClient: client,
    );

    expect(response.stellarAddress, 'bob*example.com');
    expect(response.memo, isNull);

    expect(client.endpoints, [tomlEndpoint, federationEndpoint]);
    expect(client.requests.last.url.queryParameters, {
      'q': accountId,
      'type': 'id',
    });
  });

  // documentation/sep/sep-02.md, "Transaction lookup"
  test('finds the sender of a transaction', () async {
    client.answer(
      federationEndpoint,
      '{"stellar_address": "bob*example.com", "account_id": "$accountId"}',
    );

    final response = await Federation.resolveStellarTransactionId(
      txId,
      federationServer,
      httpClient: client,
    );

    expect(response.stellarAddress, 'bob*example.com');

    expect(client.endpoints, [federationEndpoint]);
    expect(client.requests.single.url.queryParameters, {
      'q': txId,
      'type': 'txid',
    });
  });

  // documentation/sep/sep-02.md, "Forward federation"
  test('finds the account for a payment to a bank account', () async {
    client.answer(
      federationEndpoint,
      '{"account_id": "$accountId", "memo_type": "id", "memo": "54321"}',
    );

    final response = await Federation.resolveForward(
      {'forward_type': 'bank_account', 'swift': 'BOPBPHMM', 'acct': '2382376'},
      federationServer,
      httpClient: client,
    );

    expect(response.accountId, accountId);
    expect(response.memoType, 'id');
    expect(response.memo, '54321');

    expect(client.endpoints, [federationEndpoint]);
    expect(client.requests.single.url.queryParameters, {
      'type': 'forward',
      'forward_type': 'bank_account',
      'swift': 'BOPBPHMM',
      'acct': '2382376',
    });
  });

  // documentation/sep/sep-02.md, "Building a payment with federation" and
  // "FederationResponse properties"
  test('pays a Stellar address with the memo it asks for', () async {
    final sdk = StellarSDK(horizonUrl)..httpClient = client;
    final senderKeyPair = KeyPair.random();
    final senderAccountId = senderKeyPair.accountId;
    final hash = base64Encode(List.generate(32, (index) => index));
    client.answerAccount(senderAccountId);
    client.acceptTransactions();

    for (final (memoType, memo) in [
      ('text', 'hello'),
      ('id', '12345'),
      ('hash', hash),
    ]) {
      client.requests.clear();
      client.answer(federationEndpoint, '''
{
  "stellar_address": "alice*example.com",
  "account_id": "$accountId",
  "memo_type": "$memoType",
  "memo": "$memo"
}''');

      final response = await Federation.resolveStellarAddress(
        'alice*example.com',
        httpClient: client,
      );
      final senderAccount = await sdk.accounts.account(senderAccountId);
      final paymentOp = PaymentOperationBuilder(
        response.accountId!,
        Asset.NATIVE,
        '10',
      ).build();
      final txBuilder = TransactionBuilder(senderAccount);
      txBuilder.addOperation(paymentOp);
      final paymentMemo = switch (response.memoType) {
        'text' => Memo.text(response.memo!),
        'id' => Memo.id(BigInt.parse(response.memo!)),
        _ => MemoHash(base64Decode(response.memo!)),
      };
      txBuilder.addMemo(paymentMemo);
      final transaction = txBuilder.build();
      transaction.sign(senderKeyPair, Network.TESTNET);
      final result = await sdk.submitTransaction(transaction);

      expect(result.success, true);
      expect(result.hash, transactionHash);
      expect(client.endpoints, [
        tomlEndpoint,
        federationEndpoint,
        getAccount(senderAccountId),
        submitTransaction,
      ]);
      final [_, federationRequest, accountRequest, submission] =
          client.requests;
      expect(federationRequest.url.queryParameters, {
        'q': 'alice*example.com',
        'type': 'name',
      });
      expect(accountRequest.url.query, isEmpty);
      expect(
        submission.headers['content-type'],
        'application/x-www-form-urlencoded',
      );
      expect(submission.bodyFields.keys, ['tx']);
      final submitted = client.submittedTransactions.single;
      final payment = submitted.operations.single as PaymentOperation;
      expect(payment.destination.accountId, accountId);
      expect(payment.asset, Asset.NATIVE);
      expect(payment.amount, '10');
      switch (submitted.memo) {
        case MemoText(:final text):
          expect((memoType, text), ('text', 'hello'));
        case final MemoId memo:
          expect((memoType, memo.getId()), ('id', BigInt.from(12345)));
        case MemoHash(:final bytes):
          expect((memoType, base64Encode(bytes!)), ('hash', hash));
        default:
          fail('Unexpected memo ${submitted.memo}');
      }
      expectSignedBy(submitted, [senderKeyPair]);
    }
  });

  // documentation/sep/sep-02.md, "Error handling"
  test('throws for an address that cannot be resolved', () async {
    await expectLater(
      Federation.resolveStellarAddress(
        'invalid-no-asterisk',
        httpClient: client,
      ),
      throwsWithText('invalid federation address: invalid-no-asterisk'),
    );
    expect(client.requests, isEmpty);

    client.answer(federationEndpoint, 'Not Found', status: 404);
    await expectLater(
      Federation.resolveStellarAddress(
        'nonexistent*example.com',
        httpClient: client,
      ),
      throwsA(isA<ErrorResponse>().having((e) => e.code, 'code', 404)),
    );
    expect(client.endpoints, [tomlEndpoint, federationEndpoint]);

    client.requests.clear();
    client.answer(tomlEndpoint, 'VERSION="2.0.0"');
    await expectLater(
      Federation.resolveStellarAddress('user*example.com', httpClient: client),
      throwsWithText('no federation server found for domain example.com'),
    );
    expect(client.endpoints, [tomlEndpoint]);
  });
}

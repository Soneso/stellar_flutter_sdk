import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../mock_horizon.dart';
import '../recording_client.dart';

const tomlEndpoint = 'GET https://example.com/.well-known/stellar.toml';
const approvalServer = 'https://approval.example.com/tx_approve';
const approvalEndpoint = 'POST $approvalServer';
const actionUrl = 'https://approval.example.com/action';
const actionEndpoint = 'POST $actionUrl';
const issuer = 'GBWMCCC3NHSKLAOJDBKKYW7SSH2PFTTNVFKWSGLWGDLEBKLOVP5JLBBP';
const recipientId = 'GCIBUCGPOHWMMMFPFTDWBSVHQRT4DIBJ7AD6BZJYDITBK2LCVBYW7HUQ';
const txXdr = 'signed-transaction';
const jsonType = 'application/json';
const approvedJson = '{"status": "success", "tx": "approved-transaction"}';

const tomlContent =
    '''
NETWORK_PASSPHRASE="Test SDF Network ; September 2015"
HORIZON_URL="$horizonUrl"

[[CURRENCIES]]
code="GOAT"
issuer="$issuer"
regulated=true
approval_server="$approvalServer"
approval_criteria="Transactions need a passed KYC check"

[[CURRENCIES]]
code="NOP"
issuer="$issuer"
''';

void main() {
  late RecordingClient client;
  late RegulatedAssetsService service;

  final isApproved = isA<PostTransactionSuccess>().having(
    (r) => r.tx,
    'tx',
    'approved-transaction',
  );

  setUp(() {
    client = RecordingClient();
    service = RegulatedAssetsService(
      StellarToml(tomlContent),
      httpClient: client,
    );
    service.sdk.httpClient = client;
  });

  // documentation/sep/sep-08.md, "Quick example", "From domain", "With custom
  // HTTP client", "Service properties" and "Discovering regulated assets"
  test('finds the regulated assets of a domain', () async {
    client.answer(tomlEndpoint, tomlContent);
    client.answer(approvalEndpoint, approvedJson);

    final service = await RegulatedAssetsService.fromDomain(
      'example.com',
      httpClient: client,
      httpRequestHeaders: {'User-Agent': 'MyWallet/1.0'},
    );

    final asset = service.regulatedAssets.single;
    expect(asset.code, 'GOAT');
    expect(asset.issuerId, issuer);
    expect(asset.type, Asset.TYPE_CREDIT_ALPHANUM4);
    expect(asset.approvalServer, approvalServer);
    expect(asset.approvalCriteria, 'Transactions need a passed KYC check');
    expect(service.tomlData.currencies!.length, 2);
    expect(service.network, Network.TESTNET);

    expect(
      await service.postTransaction(txXdr, asset.approvalServer),
      isApproved,
    );

    expect(client.endpoints, [tomlEndpoint, approvalEndpoint]);
    expect(client.requests.last.headers['content-type'], jsonType);
    expect(json.decode(client.requests.last.body), {'tx': txXdr});
    for (final request in client.requests) {
      expect(request.headers['User-Agent'], 'MyWallet/1.0');
    }
  });

  // documentation/sep/sep-08.md, "Checking authorization requirements"
  test('reads from the issuer whether approval is needed', () async {
    final asset = service.regulatedAssets.first;

    client.answerAccount(issuer, authRequired: true, authRevocable: true);
    expect(await service.authorizationRequired(asset), true);

    client.answerAccount(issuer, authRequired: false, authRevocable: false);
    expect(await service.authorizationRequired(asset), false);

    expect(client.endpoints, [getAccount(issuer), getAccount(issuer)]);
    expect(client.requests.first.url.query, isEmpty);
  });

  // documentation/sep/sep-08.md, "From StellarToml data", "Building a
  // transaction for approval" and "Complete workflow example"
  test('has a payment approved and submits it', () async {
    final senderKeyPair = KeyPair.random();
    client.answerAccount(senderKeyPair.accountId);
    client.answerAccount(issuer, authRequired: true, authRevocable: true);
    client.answerAccount(recipientId);
    client.acceptTransactions();
    final sdk = service.sdk;
    final regulatedAsset = service.regulatedAssets.first;

    expect(await service.authorizationRequired(regulatedAsset), true);
    final senderAccount = await sdk.accounts.account(senderKeyPair.accountId);
    final transaction = TransactionBuilder(senderAccount)
        .addOperation(
          PaymentOperationBuilder(recipientId, regulatedAsset, '100').build(),
        )
        .build();
    transaction.sign(senderKeyPair, service.network);
    final txXdr = transaction.toEnvelopeXdrBase64();
    // The approval server adds its signature.
    transaction.sign(KeyPair.random(), service.network);
    final approvedXdr = transaction.toEnvelopeXdrBase64();
    client.answer(
      approvalEndpoint,
      json.encode({
        'status': 'success',
        'tx': approvedXdr,
        'message': 'Approved',
      }),
    );
    final response = await service.postTransaction(
      txXdr,
      regulatedAsset.approvalServer,
    );

    final approved = response as PostTransactionSuccess;
    expect(approved.tx, approvedXdr);
    expect(approved.message, 'Approved');

    final result = await sdk.submitTransactionEnvelopeXdrBase64(approved.tx);

    expect(result.success, true);
    expect(result.hash, transactionHash);
    expect(client.endpoints, [
      getAccount(issuer),
      getAccount(senderKeyPair.accountId),
      approvalEndpoint,
      // Without a memo the SDK asks whether the recipient requires one.
      getAccount(recipientId),
      submitTransaction,
    ]);
    expect(json.decode(client.requests[2].body), {'tx': txXdr});
    final submission = client.requests.last;
    expect(
      submission.headers['content-type'],
      'application/x-www-form-urlencoded',
    );
    expect(submission.bodyFields, {'tx': approvedXdr});
  });

  // documentation/sep/sep-08.md, "Handling approval responses"
  test('tells the answers of the approval server apart', () async {
    Future<PostTransactionResponse> post(String answer, {int status = 200}) {
      client.answer(approvalEndpoint, answer, status: status);
      return service.postTransaction(txXdr, approvalServer);
    }

    final revised = await post('''
{
  "status": "revised",
  "tx": "revised-transaction",
  "message": "Added a compliance fee"
}''');
    expect(
      revised,
      isA<PostTransactionRevised>()
          .having((r) => r.tx, 'tx', 'revised-transaction')
          .having((r) => r.message, 'message', 'Added a compliance fee'),
    );

    final pending = await post('''
{"status": "pending", "timeout": 5000, "message": "Under review"}''');
    expect(
      pending,
      isA<PostTransactionPending>()
          .having((r) => r.timeout, 'timeout', 5000)
          .having((r) => r.message, 'message', 'Under review'),
    );

    final rejected = await post(
      '{"status": "rejected", "error": "The daily limit is exceeded"}',
      status: 400,
    );
    expect(
      rejected,
      isA<PostTransactionRejected>().having(
        (r) => r.error,
        'error',
        'The daily limit is exceeded',
      ),
    );

    expect(client.endpoints, List.filled(3, approvalEndpoint));
  });

  // documentation/sep/sep-08.md, "Handling action required"
  test('sends the requested fields and posts the transaction again', () async {
    client.answer(approvalEndpoint, '''
{
  "status": "action_required",
  "message": "We need your contact data",
  "action_url": "$actionUrl",
  "action_method": "POST",
  "action_fields": ["email_address", "mobile_number"]
}''');
    const fields = {
      'email_address': 'user@example.com',
      'mobile_number': '+1234567890',
    };

    final response =
        await service.postTransaction(txXdr, approvalServer)
            as PostTransactionActionRequired;
    expect(response.message, 'We need your contact data');
    expect(response.actionUrl, actionUrl);
    expect(response.actionMethod, 'POST');
    expect(response.actionFields, ['email_address', 'mobile_number']);

    client.answer(actionEndpoint, '''
{
  "result": "follow_next_url",
  "next_url": "https://approval.example.com/upload",
  "message": "Please upload a document"
}''');
    final next = await service.postAction(response.actionUrl, fields);
    expect(
      next,
      isA<PostActionNextUrl>()
          .having(
            (r) => r.nextUrl,
            'nextUrl',
            'https://approval.example.com/upload',
          )
          .having((r) => r.message, 'message', 'Please upload a document'),
    );

    client.answer(actionEndpoint, '{"result": "no_further_action_required"}');
    final done = await service.postAction(response.actionUrl, fields);
    expect(done, isA<PostActionDone>());

    client.answer(approvalEndpoint, approvedJson);
    final retry = await service.postTransaction(txXdr, approvalServer);
    expect(retry, isApproved);

    expect(client.endpoints, [
      approvalEndpoint,
      actionEndpoint,
      actionEndpoint,
      approvalEndpoint,
    ]);
    for (final request in client.requests) {
      expect(request.headers['content-type'], jsonType);
    }
    final bodies = client.requests.map((r) => json.decode(r.body)).toList();
    expect(bodies, [
      {'tx': txXdr},
      fields,
      fields,
      {'tx': txXdr},
    ]);
  });

  // documentation/sep/sep-08.md, "Handling action required"
  test('names the URL to open when the action method is GET', () async {
    client.answer(approvalEndpoint, '''
{
  "status": "action_required",
  "message": "Please accept the terms",
  "action_url": "$actionUrl"
}''');

    final response =
        await service.postTransaction(txXdr, approvalServer)
            as PostTransactionActionRequired;

    expect(response.actionMethod, 'GET');
    expect(response.actionFields, isNull);
    expect(response.actionUrl, actionUrl);
    expect(client.endpoints, [approvalEndpoint]);
  });

  // documentation/sep/sep-08.md, "Error handling"
  test('throws a type of its own for each failure', () async {
    expect(
      () => RegulatedAssetsService(StellarToml('VERSION="2.0.0"')),
      throwsA(isA<IncompleteInitData>()),
    );

    client.answer(approvalEndpoint, 'Server error', status: 500);
    await expectLater(
      service.postTransaction(txXdr, approvalServer),
      throwsA(
        isA<UnknownPostTransactionResponse>()
            .having((e) => e.code, 'code', 500)
            .having((e) => e.body, 'body', 'Server error'),
      ),
    );
    client.answer(approvalEndpoint, '{"status": "unknown"}');
    await expectLater(
      service.postTransaction(txXdr, approvalServer),
      throwsA(isA<UnknownPostTransactionResponseStatus>()),
    );

    client.answer(actionEndpoint, 'Server error', status: 500);
    await expectLater(
      service.postAction(actionUrl, {}),
      throwsA(
        isA<UnknownPostActionResponse>()
            .having((e) => e.code, 'code', 500)
            .having((e) => e.body, 'body', 'Server error'),
      ),
    );
    client.answer(actionEndpoint, '{"result": "unknown"}');
    await expectLater(
      service.postAction(actionUrl, {}),
      throwsA(isA<UnknownPostActionResponseResult>()),
    );

    client.answer(getAccount(issuer), '{"status": 404}', status: 404);
    await expectLater(
      service.authorizationRequired(service.regulatedAssets.first),
      throwsA(
        isA<IssuerAccountNotFound>().having(
          (e) => e.toString(),
          'text',
          contains(issuer),
        ),
      ),
    );

    expect(client.endpoints, [
      approvalEndpoint,
      approvalEndpoint,
      actionEndpoint,
      actionEndpoint,
      getAccount(issuer),
    ]);
  });
}

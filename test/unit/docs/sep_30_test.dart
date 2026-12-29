import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../expectations.dart';
import '../mock_horizon.dart';
import '../recording_client.dart';

const recoveryServer = 'https://recovery.example.com';
const jwtToken = 'sep10-token';

void main() {
  final accountKeyPair = KeyPair.random();
  final accountId = accountKeyPair.accountId;
  final signerKeyPair = KeyPair.random();
  final signerKey = signerKeyPair.accountId;

  final postAccount = 'POST $recoveryServer/accounts/$accountId';
  final putAccount = 'PUT $recoveryServer/accounts/$accountId';
  final getAccountDetails = 'GET $recoveryServer/accounts/$accountId';
  final deleteAccount = 'DELETE $recoveryServer/accounts/$accountId';
  const getAccounts = 'GET $recoveryServer/accounts';

  late RecordingClient client;
  late SEP30RecoveryService service;
  late StellarSDK sdk;

  setUp(() {
    client = RecordingClient();
    client.answerAccount(accountId);
    client.acceptTransactions();
    service = SEP30RecoveryService(recoveryServer, httpClient: client);
    sdk = StellarSDK(horizonUrl)..httpClient = client;
  });

  /// The answer of a recovery server about the account.
  String accountJson({
    List<Map<String, Object>> identities = const [
      {'role': 'owner'},
    ],
    List<String>? signers,
  }) => json.encode({
    'address': accountId,
    'identities': identities,
    'signers': [
      for (final signer in signers ?? [signerKey]) {'key': signer},
    ],
  });

  SEP30Request ownerRequest() => SEP30Request([
    SEP30RequestIdentity('owner', [
      SEP30AuthMethod('email', 'user@example.com'),
    ]),
  ]);

  /// Checks that [request] sends the [ownerRequest].
  void expectOwnerRequest(http.Request request) =>
      expect(json.decode(request.body), {
        'identities': [
          {
            'role': 'owner',
            'auth_methods': [
              {'type': 'email', 'value': 'user@example.com'},
            ],
          },
        ],
      });

  SetOptionsOperation setSigner(String signer, int weight) =>
      SetOptionsOperationBuilder()
          .setSigner(KeyPair.fromAccountId(signer).xdrSignerKey, weight)
          .build();

  SetOptionsOperation setThresholds() => SetOptionsOperationBuilder()
      .setHighThreshold(2)
      .setMediumThreshold(2)
      .setLowThreshold(2)
      .build();

  /// Submits [operations] signed with the key of the account.
  Future<void> submit(List<Operation> operations) async {
    final account = await sdk.accounts.account(accountId);
    final builder = TransactionBuilder(account);
    operations.forEach(builder.addOperation);
    final transaction = builder.build();
    transaction.sign(accountKeyPair, Network.TESTNET);
    await sdk.submitTransaction(transaction);
  }

  /// Returns the operations of the only submitted transaction, after checking
  /// its source account and that exactly [signer] signed it.
  List<SetOptionsOperation> submittedOperations(KeyPair signer) {
    final submitted = client.submittedTransactions.single;
    expect(submitted.sourceAccount.accountId, accountId);
    expectSignedBy(submitted, [signer]);
    return submitted.operations.cast<SetOptionsOperation>();
  }

  void expectSigner(SetOptionsOperation operation, String signer, int weight) {
    final publicKey = operation.signer!.ed25519!.uint256;
    expect(StrKey.encodeStellarAccountId(publicKey), signer);
    expect(operation.signerWeight, weight);
  }

  void expectThresholds(SetOptionsOperation operation) {
    expect(operation.lowThreshold, 2);
    expect(operation.mediumThreshold, 2);
    expect(operation.highThreshold, 2);
  }

  // documentation/sep/sep-30.md, "Registering an Account"
  test('registers an account with its authentication methods', () async {
    final olderSignerKey = KeyPair.random().accountId;
    client.answer(
      postAccount,
      accountJson(
        identities: [
          {'role': 'owner'},
          {},
        ],
        signers: [signerKey, olderSignerKey],
      ),
    );

    final service = SEP30RecoveryService(
      recoveryServer,
      httpRequestHeaders: {'X-Custom-Header': 'value'},
    );
    service.httpClient = client;
    final identity = SEP30RequestIdentity('owner', [
      SEP30AuthMethod('stellar_address', signerKey),
      SEP30AuthMethod('email', 'user@example.com'),
      SEP30AuthMethod('phone_number', '+14155551234'),
    ]);
    final response = await service.registerAccount(
      accountId,
      SEP30Request([identity]),
      jwtToken,
    );

    expect(response.address, accountId);
    expect(response.signers.map((signer) => signer.key), [
      signerKey,
      olderSignerKey,
    ]);
    expect(response.identities.map((identity) => identity.role), [
      'owner',
      null,
    ]);

    expectAuthorizedRequests(client, jwtToken, [postAccount]);
    final sent = client.requests.single;
    expect(sent.headers['X-Custom-Header'], 'value');
    expect(json.decode(sent.body), {
      'identities': [
        {
          'role': 'owner',
          'auth_methods': [
            {'type': 'stellar_address', 'value': signerKey},
            {'type': 'email', 'value': 'user@example.com'},
            {'type': 'phone_number', 'value': '+14155551234'},
          ],
        },
      ],
    });
  });

  // documentation/sep/sep-30.md, "Adding the Recovery Signer to Your Account"
  test('adds the recovery signer to the account', () async {
    client.answer(postAccount, accountJson());
    final response = await service.registerAccount(
      accountId,
      ownerRequest(),
      jwtToken,
    );
    expectAuthorizedRequests(client, jwtToken, [postAccount]);
    expectOwnerRequest(client.requests.single);

    await submit([setSigner(response.signers[0].key, 1), setThresholds()]);

    expect(client.endpoints, [
      postAccount,
      getAccount(accountId),
      submitTransaction,
    ]);
    final operations = submittedOperations(accountKeyPair);
    expect(operations, hasLength(2));
    expectSigner(operations[0], signerKey, 1);
    expectThresholds(operations[1]);
  });

  // documentation/sep/sep-30.md, "Multi-Server Recovery"
  test('adds one signer of each of two recovery servers', () async {
    const secondServer = 'https://recovery2.example.com';
    final secondPostAccount = 'POST $secondServer/accounts/$accountId';
    final secondSignerKey = KeyPair.random().accountId;
    client.answer(postAccount, accountJson());
    client.answer(secondPostAccount, accountJson(signers: [secondSignerKey]));

    final request = ownerRequest();
    final secondService = SEP30RecoveryService(
      secondServer,
      httpClient: client,
    );
    final response1 = await service.registerAccount(
      accountId,
      request,
      jwtToken,
    );
    final response2 = await secondService.registerAccount(
      accountId,
      request,
      'second-token',
    );
    await submit([
      setSigner(response1.signers[0].key, 1),
      setSigner(response2.signers[0].key, 1),
      setThresholds(),
    ]);

    expect(client.endpoints, [
      postAccount,
      secondPostAccount,
      getAccount(accountId),
      submitTransaction,
    ]);
    final [first, second, ...] = client.requests;
    expect(first.headers['Authorization'], 'Bearer $jwtToken');
    expect(second.headers['Authorization'], 'Bearer second-token');
    expectOwnerRequest(first);
    expectOwnerRequest(second);
    final operations = submittedOperations(accountKeyPair);
    expect(operations, hasLength(3));
    expectSigner(operations[0], signerKey, 1);
    expectSigner(operations[1], secondSignerKey, 1);
    expectThresholds(operations[2]);
  });

  // documentation/sep/sep-30.md, "Recovering an Account"
  test('recovers the account with the signature of the server', () async {
    const recoveryJwt = 'email-token';
    final postSign = 'POST $recoveryServer/accounts/$accountId/sign/$signerKey';
    client.answer(getAccountDetails, accountJson());
    client.answerWith(postSign, (request) async {
      final body = json.decode(request.body) as Map<String, dynamic>;
      final hash = AbstractTransaction.fromEnvelopeXdrString(
        body['transaction'],
      ).hash(Network.TESTNET);
      return http.Response(
        json.encode({
          'signature': base64.encode(signerKeyPair.sign(hash)),
          'network_passphrase': Network.TESTNET.networkPassphrase,
        }),
        200,
      );
    });

    final accountDetails = await service.accountDetails(accountId, recoveryJwt);
    final signingAddress = accountDetails.signers[0].key;
    final newKeyPair = KeyPair.random();
    final account = await sdk.accounts.account(accountId);
    final transaction = TransactionBuilder(
      account,
    ).addOperation(setSigner(newKeyPair.accountId, 10)).build();
    final signatureResponse = await service.signTransaction(
      accountId,
      signingAddress,
      transaction.toEnvelopeXdrBase64(),
      recoveryJwt,
    );
    expect(
      signatureResponse.networkPassphrase,
      Network.TESTNET.networkPassphrase,
    );
    final hint = KeyPair.fromAccountId(signingAddress).signatureHint;
    transaction.signatures.add(
      XdrDecoratedSignature(
        hint,
        XdrSignature(base64Decode(signatureResponse.signature)),
      ),
    );
    await sdk.submitTransaction(transaction);

    expect(client.endpoints, [
      getAccountDetails,
      getAccount(accountId),
      postSign,
      submitTransaction,
    ]);
    for (final index in [0, 2]) {
      final headers = client.requests[index].headers;
      expect(headers['Authorization'], 'Bearer $recoveryJwt');
    }
    expectSigner(
      submittedOperations(signerKeyPair).single,
      newKeyPair.accountId,
      10,
    );
  });

  // documentation/sep/sep-30.md, "Updating Identity Information"
  test('replaces the identities of an account', () async {
    client.answer(putAccount, accountJson());

    final identity = SEP30RequestIdentity('owner', [
      SEP30AuthMethod('email', 'newemail@example.com'),
      SEP30AuthMethod('phone_number', '+14155559999'),
      SEP30AuthMethod('stellar_address', signerKey),
    ]);
    final response = await service.updateIdentitiesForAccount(
      accountId,
      SEP30Request([identity]),
      jwtToken,
    );

    expect(response.identities.single.role, 'owner');
    expectAuthorizedRequests(client, jwtToken, [putAccount]);
    expect(json.decode(client.requests.single.body), {
      'identities': [
        {
          'role': 'owner',
          'auth_methods': [
            {'type': 'email', 'value': 'newemail@example.com'},
            {'type': 'phone_number', 'value': '+14155559999'},
            {'type': 'stellar_address', 'value': signerKey},
          ],
        },
      ],
    });
  });

  // documentation/sep/sep-30.md, "Shared Account Access"
  test('registers two parties that share an account', () async {
    client.answer(postAccount, accountJson());

    final ownerIdentity = SEP30RequestIdentity('sender', [
      SEP30AuthMethod('email', 'owner@example.com'),
      SEP30AuthMethod('phone_number', '+14155551111'),
    ]);
    final receiverIdentity = SEP30RequestIdentity('receiver', [
      SEP30AuthMethod('email', 'partner@example.com'),
      SEP30AuthMethod('phone_number', '+14155552222'),
    ]);
    await service.registerAccount(
      accountId,
      SEP30Request([ownerIdentity, receiverIdentity]),
      jwtToken,
    );

    expectAuthorizedRequests(client, jwtToken, [postAccount]);
    expect(json.decode(client.requests.single.body), {
      'identities': [
        {
          'role': 'sender',
          'auth_methods': [
            {'type': 'email', 'value': 'owner@example.com'},
            {'type': 'phone_number', 'value': '+14155551111'},
          ],
        },
        {
          'role': 'receiver',
          'auth_methods': [
            {'type': 'email', 'value': 'partner@example.com'},
            {'type': 'phone_number', 'value': '+14155552222'},
          ],
        },
      ],
    });
  });

  // documentation/sep/sep-30.md, "Getting Account Details"
  test('gets the identities and the signers of an account', () async {
    final olderSignerKey = KeyPair.random().accountId;
    client.answer(
      getAccountDetails,
      accountJson(
        identities: [
          {'role': 'sender', 'authenticated': true},
          {'role': 'receiver'},
        ],
        signers: [signerKey, olderSignerKey],
      ),
    );

    final response = await service.accountDetails(accountId, jwtToken);

    expect(response.address, accountId);
    expect(response.identities.map((i) => (i.role, i.authenticated)), [
      ('sender', true),
      ('receiver', null),
    ]);
    expect(response.signers.map((signer) => signer.key), [
      signerKey,
      olderSignerKey,
    ]);
    expectAuthorizedRequests(client, jwtToken, [getAccountDetails]);
  });

  // documentation/sep/sep-30.md, "Listing Registered Accounts"
  test('lists the accounts page by page', () async {
    client.answerWith(getAccounts, (request) async {
      final isFirstPage = request.url.queryParameters.isEmpty;
      return http.Response(
        isFirstPage ? '{"accounts": [${accountJson()}]}' : '{"accounts": []}',
        200,
      );
    });

    final response = await service.accounts(jwtToken);
    final lastAddress = response.accounts.last.address;
    final nextPage = await service.accounts(jwtToken, after: lastAddress);

    expect(response.accounts.single.address, accountId);
    expect(response.accounts.single.identities.single.role, 'owner');
    expect(nextPage.accounts, isEmpty);
    expectAuthorizedRequests(client, jwtToken, [getAccounts, getAccounts]);
    expect(client.requests.last.url.queryParameters, {'after': accountId});
  });

  // documentation/sep/sep-30.md, "Deleting Registration"
  test('deletes the registration and removes the signer', () async {
    client.answer(getAccountDetails, accountJson());
    client.answer(deleteAccount, accountJson());

    final details = await service.accountDetails(accountId, jwtToken);
    final response = await service.deleteAccount(accountId, jwtToken);
    expect(response.address, accountId);
    expectAuthorizedRequests(client, jwtToken, [
      getAccountDetails,
      deleteAccount,
    ]);

    await submit([setSigner(details.signers[0].key, 0)]);
    expect(client.endpoints.skip(2), [
      getAccount(accountId),
      submitTransaction,
    ]);
    expectSigner(submittedOperations(accountKeyPair).single, signerKey, 0);
  });

  // documentation/sep/sep-30.md, "Error Handling"
  test('throws the typed exception of each error answer', () async {
    Matcher throwsError<T extends SEP30ResponseException>() =>
        throwsA(isA<T>().having((e) => e.error, 'error', 'reason'));

    for (final (status, matcher) in [
      (400, throwsError<SEP30BadRequestResponseException>()),
      (401, throwsError<SEP30UnauthorizedResponseException>()),
      (404, throwsError<SEP30NotFoundResponseException>()),
      (409, throwsError<SEP30ConflictResponseException>()),
      (
        500,
        throwsA(
          isA<SEP30UnknownResponseException>()
              .having((e) => e.code, 'code', 500)
              .having((e) => e.body, 'body', '{"error": "reason"}'),
        ),
      ),
    ]) {
      client.answer(postAccount, '{"error": "reason"}', status: status);
      await expectLater(
        service.registerAccount(accountId, ownerRequest(), jwtToken),
        matcher,
        reason: '$status',
      );
    }
    expectAuthorizedRequests(client, jwtToken, List.filled(5, postAccount));
    client.requests.forEach(expectOwnerRequest);
  });
}

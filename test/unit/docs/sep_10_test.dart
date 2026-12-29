import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../expectations.dart';
import '../recording_client.dart';

const homeDomain = 'anchor.example.com';
const authServer = 'https://auth.example.com/auth';
const clientDomain = 'mywallet.com';
const anchorToml = 'GET https://$homeDomain/.well-known/stellar.toml';
const walletToml = 'GET https://$clientDomain/.well-known/stellar.toml';
const getChallenge = 'GET $authServer';
const postChallenge = 'POST $authServer';
const jwt = 'sep10-token';

void main() {
  final serverKeyPair = KeyPair.random();
  final userKeyPair = KeyPair.random();
  final clientDomainKeyPair = KeyPair.random();

  late RecordingClient client;
  late WebAuth webAuth;

  setUp(() {
    client = RecordingClient();
    client.answer(postChallenge, '{"token": "$jwt"}');
    webAuth = WebAuth(
      authServer,
      Network.TESTNET,
      serverKeyPair.accountId,
      homeDomain,
      httpClient: client,
    );
  });

  ManageDataOperation manageData(String name, String value, String source) =>
      ManageDataOperationBuilder(
        name,
        Uint8List.fromList(value.codeUnits),
      ).setMuxedSourceAccount(MuxedAccount.fromAccountId(source)!).build();

  /// A challenge for [account], by default the user's, as an anchor builds it.
  /// Each other argument replaces one part of the valid challenge.
  String buildChallenge({
    String? account,
    int sequenceNumber = 0,
    int nonceLength = 48,
    String challengeHomeDomain = homeDomain,
    String webAuthDomain = 'auth.example.com',
    String? webAuthDomainSource,
    Operation? furtherOperation,
    Memo? memo,
    int validForSeconds = 300,
    KeyPair? signer,
  }) {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    // build() increments the sequence number of the account.
    final source = Account(
      serverKeyPair.accountId,
      BigInt.from(sequenceNumber - 1),
    );
    final builder = TransactionBuilder(source)
        .addOperation(
          manageData(
            '$challengeHomeDomain auth',
            base64.encode(List.filled(nonceLength, 7)),
            account ?? userKeyPair.accountId,
          ),
        )
        .addOperation(
          manageData(
            'web_auth_domain',
            webAuthDomain,
            webAuthDomainSource ?? serverKeyPair.accountId,
          ),
        )
        .addMemo(memo ?? Memo.none())
        .addPreconditions(
          TransactionPreconditions()
            ..timeBounds = TimeBounds(now - 3600, now + validForSeconds),
        );
    if (furtherOperation != null) {
      builder.addOperation(furtherOperation);
    }
    final transaction = builder.build();
    transaction.sign(signer ?? serverKeyPair, Network.TESTNET);
    return transaction.toEnvelopeXdrBase64();
  }

  String buildClientDomainChallenge() => buildChallenge(
    furtherOperation: manageData(
      'client_domain',
      clientDomain,
      clientDomainKeyPair.accountId,
    ),
  );

  void answerWithChallenge(String challenge) =>
      client.answer(getChallenge, json.encode({'transaction': challenge}));

  /// Checks the query of the challenge request, except `home_domain`: SEP-10
  /// makes it optional, so a request with it and one without it are both valid.
  void expectChallengeRequest(Map<String, String> query) {
    final index = client.endpoints.indexOf(getChallenge);
    final sent = {...client.requests[index].url.queryParameters};
    expect(sent..remove('home_domain'), query);
  }

  /// Checks that the last request submits [challenge] with exactly the
  /// signatures of [signers], in this order.
  void expectSubmitted(String challenge, List<KeyPair> signers) {
    expect(client.endpoints.last, postChallenge);
    final body = json.decode(client.requests.last.body) as Map<String, dynamic>;
    expect(body.keys, ['transaction']);
    final submitted = AbstractTransaction.fromEnvelopeXdrString(
      body['transaction'],
    );
    final sent = AbstractTransaction.fromEnvelopeXdrString(challenge);
    expect(submitted.hash(Network.TESTNET), sent.hash(Network.TESTNET));
    expectSignedBy(submitted, signers);
  }

  // documentation/sep/sep-10.md, "Quick Example"
  test('authenticates with the anchor of a domain', () async {
    final challenge = buildChallenge();
    client.answer(anchorToml, '''
WEB_AUTH_ENDPOINT="$authServer"
SIGNING_KEY="${serverKeyPair.accountId}"
''');
    answerWithChallenge(challenge);

    final webAuth = await WebAuth.fromDomain(
      homeDomain,
      Network.TESTNET,
      httpClient: client,
    );
    final jwtToken = await webAuth.jwtToken(userKeyPair.accountId, [
      userKeyPair,
    ]);

    expect(jwtToken, jwt);
    expect(client.endpoints, [anchorToml, getChallenge, postChallenge]);
    expectChallengeRequest({'account': userKeyPair.accountId});
    expectSubmitted(challenge, [serverKeyPair, userKeyPair]);
  });

  // documentation/sep/sep-10.md, "Multi-signature accounts"
  test('signs the challenge with every signer of the account', () async {
    final challenge = buildChallenge();
    answerWithChallenge(challenge);

    final signer2 = KeyPair.random();
    final jwtToken = await webAuth.jwtToken(userKeyPair.accountId, [
      userKeyPair,
      signer2,
    ]);

    expect(jwtToken, jwt);
    expect(client.endpoints, [getChallenge, postChallenge]);
    expectChallengeRequest({'account': userKeyPair.accountId});
    expectSubmitted(challenge, [serverKeyPair, userKeyPair, signer2]);
  });

  // documentation/sep/sep-10.md, "Muxed accounts"
  test('authenticates a muxed account', () async {
    final muxedAccount = MuxedAccount(
      userKeyPair.accountId,
      BigInt.from(1234567890),
    );
    expect(muxedAccount.accountId, startsWith('M'));
    final challenge = buildChallenge(account: muxedAccount.accountId);
    answerWithChallenge(challenge);

    final jwtToken = await webAuth.jwtToken(muxedAccount.accountId, [
      userKeyPair,
    ]);

    expect(jwtToken, jwt);
    expect(client.endpoints, [getChallenge, postChallenge]);
    expectChallengeRequest({'account': muxedAccount.accountId});
    expectSubmitted(challenge, [serverKeyPair, userKeyPair]);
  });

  // documentation/sep/sep-10.md, "Memo-based user separation"
  test('authenticates a user identified by a memo', () async {
    final challenge = buildChallenge(memo: Memo.id(BigInt.from(1234567890)));
    answerWithChallenge(challenge);

    final jwtToken = await webAuth.jwtToken(userKeyPair.accountId, [
      userKeyPair,
    ], memo: 1234567890);

    expect(jwtToken, jwt);
    expect(client.endpoints, [getChallenge, postChallenge]);
    expectChallengeRequest({
      'account': userKeyPair.accountId,
      'memo': '1234567890',
    });
    expectSubmitted(challenge, [serverKeyPair, userKeyPair]);
  });

  // documentation/sep/sep-10.md, "Memo-based user separation"
  test('refuses a memo for a muxed account without a request', () async {
    final muxedAccount = MuxedAccount(userKeyPair.accountId, BigInt.one);

    await expectLater(
      webAuth.jwtToken(muxedAccount.accountId, [userKeyPair], memo: 1),
      throwsA(isA<NoMemoForMuxedAccountsException>()),
    );

    expect(client.requests, isEmpty);
  });

  // documentation/sep/sep-10.md, "Local signing"
  test('signs for the client domain with its key pair', () async {
    final challenge = buildClientDomainChallenge();
    answerWithChallenge(challenge);

    final jwtToken = await webAuth.jwtToken(
      userKeyPair.accountId,
      [userKeyPair],
      clientDomain: clientDomain,
      clientDomainAccountKeyPair: clientDomainKeyPair,
    );

    expect(jwtToken, jwt);
    expect(client.endpoints, [getChallenge, postChallenge]);
    expectChallengeRequest({
      'account': userKeyPair.accountId,
      'client_domain': clientDomain,
    });
    expectSubmitted(challenge, [
      serverKeyPair,
      clientDomainKeyPair,
      userKeyPair,
    ]);
  });

  // documentation/sep/sep-10.md, "Remote signing callback"
  test('signs for the client domain through a callback', () async {
    final challenge = buildClientDomainChallenge();
    answerWithChallenge(challenge);
    client.answer(walletToml, 'SIGNING_KEY="${clientDomainKeyPair.accountId}"');

    final delegated = <String>[];
    Future<String> signingDelegate(String transactionXdr) async {
      delegated.add(transactionXdr);
      return webAuth.signTransaction(transactionXdr, [clientDomainKeyPair]);
    }

    final jwtToken = await webAuth.jwtToken(
      userKeyPair.accountId,
      [userKeyPair],
      clientDomain: clientDomain,
      clientDomainSigningDelegate: signingDelegate,
    );

    expect(jwtToken, jwt);
    expect(delegated, [challenge]);
    expect(client.endpoints, [getChallenge, walletToml, postChallenge]);
    expectChallengeRequest({
      'account': userKeyPair.accountId,
      'client_domain': clientDomain,
    });
    expectSubmitted(challenge, [
      serverKeyPair,
      clientDomainKeyPair,
      userKeyPair,
    ]);
  });

  // documentation/sep/sep-10.md, "Error handling"
  test('names the domain whose stellar.toml lacks a value', () async {
    client.answer(anchorToml, 'SIGNING_KEY="${serverKeyPair.accountId}"');
    await expectLater(
      WebAuth.fromDomain(homeDomain, Network.TESTNET, httpClient: client),
      throwsA(
        isA<NoWebAuthEndpointFoundException>().having(
          (e) => e.domain,
          'domain',
          homeDomain,
        ),
      ),
    );

    client.answer(anchorToml, 'WEB_AUTH_ENDPOINT="$authServer"');
    await expectLater(
      WebAuth.fromDomain(homeDomain, Network.TESTNET, httpClient: client),
      throwsA(
        isA<NoWebAuthServerSigningKeyFoundException>().having(
          (e) => e.domain,
          'domain',
          homeDomain,
        ),
      ),
    );

    expect(client.endpoints, [anchorToml, anchorToml]);
  });

  // documentation/sep/sep-10.md, "Error handling"
  test('submits no challenge that fails a check', () async {
    final muxedAccountId = MuxedAccount(
      userKeyPair.accountId,
      BigInt.one,
    ).accountId;
    final payment = PaymentOperationBuilder(
      userKeyPair.accountId,
      Asset.NATIVE,
      '100',
    ).setSourceAccount(serverKeyPair.accountId).build();

    Future<void> expectRefusal<T>(
      String challenge, {
      String? account,
      int? memo,
    }) async {
      answerWithChallenge(challenge);
      await expectLater(
        webAuth.jwtToken(account ?? userKeyPair.accountId, [
          userKeyPair,
        ], memo: memo),
        throwsA(isA<T>().having((e) => e.runtimeType, 'type', T)),
      );
    }

    await expectRefusal<ChallengeValidationErrorInvalidSeqNr>(
      buildChallenge(sequenceNumber: 1),
    );
    await expectRefusal<ChallengeValidationErrorInvalidSignature>(
      buildChallenge(signer: KeyPair.random()),
    );
    await expectRefusal<ChallengeValidationErrorInvalidTimeBounds>(
      buildChallenge(validForSeconds: -1800),
    );
    await expectRefusal<ChallengeValidationErrorInvalidHomeDomain>(
      buildChallenge(challengeHomeDomain: 'other.example.com'),
    );
    await expectRefusal<ChallengeValidationErrorInvalidWebAuthDomain>(
      buildChallenge(webAuthDomain: 'other.example.com'),
    );
    await expectRefusal<ChallengeValidationErrorInvalidSourceAccount>(
      buildChallenge(webAuthDomainSource: userKeyPair.accountId),
    );
    await expectRefusal<ChallengeValidationErrorInvalidOperationType>(
      buildChallenge(furtherOperation: payment),
    );
    await expectRefusal<ChallengeValidationErrorInvalidMemoType>(
      buildChallenge(memo: Memo.text('1')),
    );
    await expectRefusal<ChallengeValidationErrorInvalidMemoValue>(
      buildChallenge(memo: Memo.id(BigInt.two)),
      memo: 1,
    );
    await expectRefusal<ChallengeValidationErrorMemoAndMuxedAccount>(
      buildChallenge(account: muxedAccountId, memo: Memo.id(BigInt.one)),
      account: muxedAccountId,
    );
    await expectRefusal<ChallengeValidationError>(
      buildChallenge(nonceLength: 32),
    );

    expect(client.endpoints, List.filled(11, getChallenge));
  });

  // documentation/sep/sep-10.md, "Error handling"
  test('throws the typed exception of each error answer', () async {
    final accountId = userKeyPair.accountId;
    client.answer(getChallenge, 'unknown account', status: 400);
    await expectLater(
      webAuth.jwtToken(accountId, [userKeyPair]),
      throwsA(
        isA<ChallengeRequestErrorResponse>()
            .having((e) => e.code, 'code', 400)
            .having((e) => e.body, 'body', 'unknown account'),
      ),
    );

    answerWithChallenge(buildChallenge());
    client.answer(postChallenge, '{"error": "missing signer"}', status: 400);
    await expectLater(
      webAuth.jwtToken(accountId, [userKeyPair]),
      throwsA(
        isA<SubmitCompletedChallengeErrorResponseException>().having(
          (e) => e.error,
          'error',
          'missing signer',
        ),
      ),
    );

    client.answer(postChallenge, 'Gateway Timeout', status: 504);
    await expectLater(
      webAuth.jwtToken(accountId, [userKeyPair]),
      throwsA(isA<SubmitCompletedChallengeTimeoutResponseException>()),
    );

    client.answer(postChallenge, 'Internal Server Error', status: 500);
    await expectLater(
      webAuth.jwtToken(accountId, [userKeyPair]),
      throwsA(
        isA<SubmitCompletedChallengeUnknownResponseException>()
            .having((e) => e.code, 'code', 500)
            .having((e) => e.body, 'body', 'Internal Server Error'),
      ),
    );

    expect(client.endpoints, [
      getChallenge,
      for (var i = 0; i < 3; i++) ...[getChallenge, postChallenge],
    ]);
  });
}

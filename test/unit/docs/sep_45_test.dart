import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../smartaccount/oz/mock_dio_adapter.dart';
import '../recording_client.dart';
import 'soroban_support.dart';

const homeDomain = 'anchor.example.com';
const tomlUrl = 'https://$homeDomain/.well-known/stellar.toml';
const authServer = 'https://$homeDomain/auth/sep45';
const webAuthContractId =
    'CA7A3N2BB35XMTFPAYWVZEF4TEYXW7DAEWDXJNQGUPR5SWSM2UVZCJM2';
const contractId = 'CDZJIDQW5WTPAZ64PGIJGVEIDNK72LL3LKUZWG3G6GWXYQKI2JNIVFNV';
const clientDomain = 'wallet.example.com';
const token = 'sep45-token';
const serverExpiration = 1000000;
const latestLedger = 1400000;

final serverKeyPair = KeyPair.fromSecretSeed(
  'SAWDHXQG6ROJSU4QGCW7NSTYFHPTPIVC2NC7QKVTO7PZCSO2WEBGM54W',
);
final signer = KeyPair.fromSecretSeed(
  'SAAACAQDAQCQMBYIBEFAWDANBYHRAEISCMKBKFQXDAMRUGY4DUPB6NKI',
);
final clientDomainKeyPair = KeyPair.fromSecretSeed(
  'SDJRWLCGLROL365KUWQG7OAAYHBNCNV7TJ7LG2GW5663XVZED6YU7HXB',
);

/// A call of [function] on [contract] with the arguments of `web_auth_verify`.
SorobanAuthorizedInvocation webAuthVerify({
  String contract = webAuthContractId,
  String function = 'web_auth_verify',
  List<SorobanAuthorizedInvocation>? subInvocations,
  bool withClientDomain = false,
}) {
  final arguments = {
    'account': contractId,
    if (withClientDomain) 'client_domain': clientDomain,
    if (withClientDomain)
      'client_domain_account': clientDomainKeyPair.accountId,
    'home_domain': homeDomain,
    'nonce': '42',
    'web_auth_domain': homeDomain,
    'web_auth_domain_account': serverKeyPair.accountId,
  };
  return SorobanAuthorizedInvocation(
    SorobanAuthorizedFunction.forContractFunction(
      Address.forContractId(contract),
      function,
      [
        XdrSCVal.forMap([
          for (final MapEntry(:key, :value) in arguments.entries)
            XdrSCMapEntry(XdrSCVal.forSymbol(key), XdrSCVal.forString(value)),
        ]),
      ],
    ),
    subInvocations: subInvocations,
  );
}

SorobanAuthorizationEntry unsignedEntry(
  Address address,
  SorobanAuthorizedInvocation invocation,
) => SorobanAuthorizationEntry(
  SorobanCredentials.forAddress(
    address,
    BigInt.from(12345),
    serverExpiration,
    XdrSCVal.forVoid(),
  ),
  invocation,
);

SorobanAuthorizationEntry serverEntry(
  SorobanAuthorizedInvocation invocation, {
  KeyPair? signedBy,
  Network? network,
}) =>
    unsignedEntry(Address.forAccountId(serverKeyPair.accountId), invocation)
      ..sign(signedBy ?? serverKeyPair, network ?? Network.TESTNET);

SorobanAuthorizationEntry clientEntry(SorobanAuthorizedInvocation invocation) =>
    unsignedEntry(Address.forContractId(contractId), invocation);

List<SorobanAuthorizationEntry> bothEntries(
  SorobanAuthorizedInvocation invocation,
) => [serverEntry(invocation), clientEntry(invocation)];

/// The answer to a challenge request with [entries].
String challengeJson(
  List<SorobanAuthorizationEntry> entries, {
  Network? network,
}) {
  final xdr = XdrDataOutputStream()..writeInt(entries.length);
  for (final entry in entries) {
    XdrSorobanAuthorizationEntry.encode(xdr, entry.toXdr());
  }
  return json.encode({
    'authorization_entries': base64Encode(xdr.bytes),
    'network_passphrase': (network ?? Network.TESTNET).networkPassphrase,
  });
}

/// The entries of a submitted challenge, sent as form or as JSON.
List<SorobanAuthorizationEntry> submittedEntries(http.Request request) {
  final isJson = request.headers['content-type']!.startsWith(
    'application/json',
  );
  final fields = isJson
      ? json.decode(request.body) as Map<String, dynamic>
      : request.bodyFields;
  expect(fields.keys, ['authorization_entries']);
  final xdr = XdrDataInputStream(base64Decode(fields['authorization_entries']));
  return [
    for (var left = xdr.readArrayLength(); left > 0; left--)
      SorobanAuthorizationEntry.fromXdr(
        XdrSorobanAuthorizationEntry.decode(xdr),
      ),
  ];
}

void main() {
  late RecordingClient client;
  late MockDioAdapter rpc;
  late SorobanServer sorobanServer;
  late WebAuthForContracts webAuth;

  /// Answers the challenge request, and the submission with [token] when the
  /// contract's entry carries the signatures of [signers] and the entry of the
  /// client domain its own. With signers, those entries expire at
  /// [expirationLedger].
  void answerAuthentication({
    List<KeyPair>? signers,
    int expirationLedger = latestLedger + 10,
    bool withClientDomain = false,
    Network? network,
  }) {
    final expectedSigners = signers ?? [signer];
    final invocation = webAuthVerify(withClientDomain: withClientDomain);
    client.answer(
      'GET $authServer',
      challengeJson([
        serverEntry(invocation, network: network),
        clientEntry(invocation),
        if (withClientDomain)
          unsignedEntry(
            Address.forAccountId(clientDomainKeyPair.accountId),
            invocation,
          ),
      ], network: network),
    );
    client.answerWith('POST $authServer', (request) async {
      final entries = submittedEntries(request);
      expect(
        [
          for (final entry in entries)
            signersOf(
              entry.credentials.innerAddressCredentials!.signature,
              signaturePayload(entry, network ?? Network.TESTNET),
            ),
        ],
        [
          [serverKeyPair.accountId],
          [for (final keyPair in expectedSigners) keyPair.accountId],
          if (withClientDomain) [clientDomainKeyPair.accountId],
        ],
      );
      if (expectedSigners.isNotEmpty) {
        expect(
          [
            for (final entry in entries)
              entry
                  .credentials
                  .innerAddressCredentials!
                  .signatureExpirationLedger,
          ],
          [
            serverExpiration,
            expirationLedger,
            if (withClientDomain) expirationLedger,
          ],
        );
      }
      return http.Response(json.encode({'token': token}), 200);
    });
  }

  setUp(() {
    client = RecordingClient();
    client.answer('GET $tomlUrl', '''
WEB_AUTH_FOR_CONTRACTS_ENDPOINT="$authServer"
WEB_AUTH_CONTRACT_ID="$webAuthContractId"
SIGNING_KEY="${serverKeyPair.accountId}"''');
    rpc = latestLedgerAnswer(latestLedger);
    sorobanServer = sorobanServerWith(rpc);
    webAuth = WebAuthForContracts(
      authServer,
      webAuthContractId,
      serverKeyPair.accountId,
      homeDomain,
      Network.TESTNET,
      httpClient: client,
      sorobanServer: sorobanServer,
    );
  });

  // documentation/sep/sep-45.md, "Quick example", "From stellar.toml",
  // "Basic authentication", "Automatic expiration (default)"
  test(
    'authenticates a contract account by the domain of the anchor',
    () async {
      answerAuthentication();

      final webAuth = await WebAuthForContracts.fromDomain(
        homeDomain,
        Network.TESTNET,
        httpClient: client,
        sorobanServer: sorobanServer,
      );
      final jwtToken = await webAuth.jwtToken(contractId, [signer]);

      expect(jwtToken, token);
      expect(client.endpoints, [
        'GET $tomlUrl',
        'GET $authServer',
        'POST $authServer',
      ]);
      expect(client.requests[1].url.queryParameters, {
        'account': contractId,
        'home_domain': homeDomain,
      });
      expect(json.decode(rpc.capturedBody!)['method'], 'getLatestLedger');
    },
  );

  // documentation/sep/sep-45.md, "Custom Soroban RPC URL"
  test('takes the URL of the RPC server', () {
    WebAuthForContracts create({String? sorobanRpcUrl}) => WebAuthForContracts(
      authServer,
      webAuthContractId,
      serverKeyPair.accountId,
      homeDomain,
      Network.TESTNET,
      sorobanRpcUrl: sorobanRpcUrl,
    );

    expect(create().sorobanRpcUrl, 'https://soroban-testnet.stellar.org');
    expect(
      create(
        sorobanRpcUrl: 'https://your-custom-rpc.example.com',
      ).sorobanRpcUrl,
      'https://your-custom-rpc.example.com',
    );
  });

  // documentation/sep/sep-45.md, "Manual configuration", "Custom expiration"
  test('signs with a custom expiration without asking the RPC', () async {
    answerAuthentication(expirationLedger: 1500000);

    final jwtToken = await webAuth.jwtToken(contractId, [
      signer,
    ], signatureExpirationLedger: 1500000);

    expect(jwtToken, token);
    expect(client.endpoints, ['GET $authServer', 'POST $authServer']);
    expect(rpc.capturedUrl, isNull);
  });

  // documentation/sep/sep-45.md, "Contracts without signature requirements"
  test('submits the entry unsigned when there are no signers', () async {
    answerAuthentication(signers: []);

    expect(await webAuth.jwtToken(contractId, []), token);
    expect(client.endpoints, ['GET $authServer', 'POST $authServer']);
    expect(rpc.capturedUrl, isNull);
  });

  // documentation/sep/sep-45.md, "Local signing"
  test('proves the client domain with its key pair', () async {
    answerAuthentication(withClientDomain: true);

    final jwtToken = await webAuth.jwtToken(
      contractId,
      [signer],
      homeDomain: homeDomain,
      clientDomain: clientDomain,
      clientDomainAccountKeyPair: clientDomainKeyPair,
    );

    expect(jwtToken, token);
    expect(client.endpoints, ['GET $authServer', 'POST $authServer']);
    expect(client.requests.first.url.queryParameters, {
      'account': contractId,
      'home_domain': homeDomain,
      'client_domain': clientDomain,
    });
  });

  // documentation/sep/sep-45.md, "Remote signing via callback"
  test('proves the client domain with a remote signing server', () async {
    const signingServer = 'https://your-signing-server.com/sign-sep-45';
    answerAuthentication(withClientDomain: true);
    client.answer(
      'GET https://$clientDomain/.well-known/stellar.toml',
      'SIGNING_KEY="${clientDomainKeyPair.accountId}"',
    );
    client.answerWith('POST $signingServer', (request) async {
      final entry = SorobanAuthorizationEntry.fromBase64EncodedXdr(
        json.decode(request.body)['authorization_entry'] as String,
      )..sign(clientDomainKeyPair, Network.TESTNET);
      return http.Response(
        json.encode({'authorization_entry': entry.toBase64EncodedXdrString()}),
        200,
      );
    });

    Future<SorobanAuthorizationEntry> signingCallback(
      SorobanAuthorizationEntry entry,
    ) async {
      final response = await client.post(
        Uri.parse(signingServer),
        body: json.encode({
          'authorization_entry': entry.toBase64EncodedXdrString(),
        }),
      );
      final data = json.decode(response.body) as Map<String, dynamic>;
      return SorobanAuthorizationEntry.fromBase64EncodedXdr(
        data['authorization_entry'] as String,
      );
    }

    final jwtToken = await webAuth.jwtToken(
      contractId,
      [signer],
      clientDomain: clientDomain,
      clientDomainSigningCallback: signingCallback,
    );

    expect(jwtToken, token);
    expect(client.endpoints, [
      'GET $authServer',
      'GET https://$clientDomain/.well-known/stellar.toml',
      'POST $signingServer',
      'POST $authServer',
    ]);
  });

  // documentation/sep/sep-45.md, "Step-by-step authentication"
  test('authenticates step by step', () async {
    answerAuthentication();

    final challengeResponse = await webAuth.getChallenge(
      contractId,
      homeDomain: homeDomain,
    );
    final authEntries = webAuth.decodeAuthorizationEntries(
      challengeResponse.authorizationEntries,
    );
    webAuth.validateChallenge(authEntries, contractId, homeDomain: homeDomain);
    final latestLedger = await sorobanServer.getLatestLedger();
    final expirationLedger = latestLedger.sequence! + 10;
    final signedEntries = await webAuth.signAuthorizationEntries(
      authEntries,
      contractId,
      [signer],
      expirationLedger,
      null,
      null,
      null,
    );

    expect(await webAuth.sendSignedChallenge(signedEntries), token);
    expect(client.endpoints, ['GET $authServer', 'POST $authServer']);
  });

  // documentation/sep/sep-45.md, "Request format configuration"
  test('submits the challenge as form by default and as JSON', () async {
    answerAuthentication();

    await webAuth.jwtToken(contractId, [signer]);
    webAuth.useFormUrlEncoded = false;
    await webAuth.jwtToken(contractId, [signer]);

    expect(
      [
        for (final request in client.requests)
          if (request.method == 'POST')
            request.headers['content-type']!.split(';').first,
      ],
      ['application/x-www-form-urlencoded', 'application/json'],
    );
  });

  // documentation/sep/sep-45.md, "Network support"
  test('authenticates on the public network', () async {
    answerAuthentication(network: Network.PUBLIC);

    final webAuth = await WebAuthForContracts.fromDomain(
      homeDomain,
      Network.PUBLIC,
      httpClient: client,
      sorobanServer: sorobanServer,
    );

    expect(await webAuth.jwtToken(contractId, [signer]), token);
    expect(client.endpoints, [
      'GET $tomlUrl',
      'GET $authServer',
      'POST $authServer',
    ]);
  });

  // documentation/sep/sep-45.md, "Error handling"
  group('refuses a challenge', () {
    Matcher refusal<T extends ContractChallengeValidationException>(
      String message,
    ) => throwsA(isA<T>().having((e) => e.message, 'message', message));

    Future<void> expectRefusal(
      List<SorobanAuthorizationEntry> entries,
      Matcher refusal, {
      Network? network,
    }) async {
      client.answer(
        'GET $authServer',
        challengeJson(entries, network: network),
      );
      await expectLater(webAuth.jwtToken(contractId, [signer]), refusal);
      expect(client.endpoints, ['GET $authServer']);
    }

    test('that calls another contract', () async {
      await expectRefusal(
        bothEntries(
          webAuthVerify(
            contract:
                'CA3D5KRYM6CB7OWQ6TWYRR3Z4T7GNZLKERYNZGGA5SOAOPIFY6YQGAXE',
          ),
        ),
        refusal<ContractChallengeValidationErrorInvalidContractAddress>(
          'Contract address does not match WEB_AUTH_CONTRACT_ID',
        ),
      );
    });

    test('with sub-invocations', () async {
      await expectRefusal(
        bothEntries(webAuthVerify(subInvocations: [webAuthVerify()])),
        refusal<ContractChallengeValidationErrorSubInvocationsFound>(
          'Authorization entry contains sub-invocations',
        ),
      );
    });

    test('without a signature of the server', () async {
      await expectRefusal(
        [
          unsignedEntry(
            Address.forAccountId(serverKeyPair.accountId),
            webAuthVerify(),
          ),
          clientEntry(webAuthVerify()),
        ],
        refusal<ContractChallengeValidationErrorInvalidServerSignature>(
          'Server authorization entry has invalid signature',
        ),
      );
    });

    test('that another key than the one of the server signed', () async {
      await expectRefusal(
        [
          serverEntry(webAuthVerify(), signedBy: signer),
          clientEntry(webAuthVerify()),
        ],
        refusal<ContractChallengeValidationErrorInvalidServerSignature>(
          'Server authorization entry has invalid signature',
        ),
      );
    });

    test('for another network', () async {
      await expectRefusal(
        bothEntries(webAuthVerify()),
        refusal<ContractChallengeValidationErrorInvalidNetworkPassphrase>(
          "Network passphrase mismatch. Expected: 'Test SDF Network ; September 2015', "
          "Got: 'Public Global Stellar Network ; September 2015'",
        ),
        network: Network.PUBLIC,
      );
    });

    test('that calls another function', () async {
      await expectRefusal(
        bothEntries(webAuthVerify(function: 'transfer')),
        refusal<ContractChallengeValidationErrorInvalidFunctionName>(
          'Function name is not "web_auth_verify": transfer',
        ),
      );
    });

    test('without the entry of the server', () async {
      await expectRefusal(
        [clientEntry(webAuthVerify())],
        refusal<ContractChallengeValidationErrorMissingServerEntry>(
          'No authorization entry found for server account',
        ),
      );
    });

    test('without the entry of the client', () async {
      await expectRefusal(
        [serverEntry(webAuthVerify())],
        refusal<ContractChallengeValidationErrorMissingClientEntry>(
          'No authorization entry found for client account',
        ),
      );
    });
  });

  // documentation/sep/sep-45.md, "Error handling"
  test('throws the typed exception of each error answer', () async {
    client.answer('GET $authServer', '{"error": "bad request"}', status: 400);
    await expectLater(
      webAuth.jwtToken(contractId, [signer]),
      throwsA(
        isA<ContractChallengeRequestErrorResponse>().having(
          (e) => e.statusCode,
          'statusCode',
          400,
        ),
      ),
    );

    client.answer(
      'GET $authServer',
      challengeJson(bothEntries(webAuthVerify())),
    );
    final submissions = {
      (
        400,
        '{"error": "Signer is not registered"}',
      ): isA<SubmitContractChallengeErrorResponseException>().having(
        (e) => e.error,
        'error',
        'Signer is not registered',
      ),
      (504, ''): isA<SubmitContractChallengeTimeoutResponseException>(),
      (
        500,
        'Internal error',
      ): isA<SubmitContractChallengeUnknownResponseException>()
          .having((e) => e.code, 'code', 500)
          .having((e) => e.body, 'body', 'Internal error'),
    };
    for (final MapEntry(key: (status, body), value: exception)
        in submissions.entries) {
      client.answer('POST $authServer', body, status: status);
      await expectLater(
        webAuth.jwtToken(contractId, [signer]),
        throwsA(exception),
      );
    }
    expect(client.endpoints, [
      'GET $authServer',
      for (final _ in submissions.keys) ...[
        'GET $authServer',
        'POST $authServer',
      ],
    ]);
  });
}

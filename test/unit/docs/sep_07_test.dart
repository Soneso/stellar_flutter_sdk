import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../expectations.dart';
import '../mock_horizon.dart';
import '../recording_client.dart';

const accountId = 'GDGUF4SCNINRDCRUIVOMDYGIMXOWVP3ZLMTL2OGQIWMFDDSECZSFQMQV';
const secretSeed = 'SBA2XQ5SRUW5H3FUQARMC6QYEPUYNSVCMM4PGESGVB2UIFHLM73TPXXF';
const otherAccountId =
    'GCCHBLJOZUFBVAUZP55N7ZU6ZB5VGEDHSXT23QC6UIVDQNGI6QDQTOOR';
const usdcIssuer = 'GA5ZSEJYB37JRC5AVCIA5MOP4RHTM335X2KGX3IHOJAPP5RE34K4KZVN';
const tomlEndpoint = 'GET https://example.com/.well-known/stellar.toml';
const callbackEndpoint = 'POST https://example.com/callback';

void main() {
  late RecordingClient client;
  late URIScheme uriScheme;
  late KeyPair signerKeyPair;
  late String xdrBase64;

  setUp(() {
    client = RecordingClient();
    uriScheme = URIScheme()..httpClient = client;
    signerKeyPair = KeyPair.fromSecretSeed(secretSeed);
    xdrBase64 = TransactionBuilder(Account(accountId, BigInt.zero))
        .addOperation(
          SetOptionsOperationBuilder().setHomeDomain('www.example.com').build(),
        )
        .addMemo(Memo.text('settings'))
        .build()
        .toEnvelopeXdrBase64();
  });

  /// The transaction in [envelopeXdr], which carries one valid signature of
  /// the signer for the testnet.
  Transaction signedTransaction(String envelopeXdr) {
    final transaction =
        AbstractTransaction.fromEnvelopeXdrString(envelopeXdr) as Transaction;
    expectSignedBy(transaction, [signerKeyPair]);
    return transaction;
  }

  // documentation/sep/sep-07.md, "Quick example", "Payment request (pay
  // operation)", "Payment with asset and memo", "Donation request (no amount)"
  // and "QR codes"
  test('creates payment requests', () {
    expect(
      uriScheme.generatePayOperationURI(
        accountId,
        amount: '100',
        assetCode: 'USDC',
        assetIssuer: usdcIssuer,
      ),
      'web+stellar:pay?destination=$accountId&amount=100&asset_code=USDC'
      '&asset_issuer=$usdcIssuer',
    );
    expect(
      uriScheme.generatePayOperationURI(accountId, amount: '50.5'),
      'web+stellar:pay?destination=$accountId&amount=50.5',
    );
    expect(
      uriScheme.generatePayOperationURI(
        accountId,
        amount: '100',
        assetCode: 'USDC',
        assetIssuer: usdcIssuer,
        memo: 'order-12345',
        memoType: 'MEMO_TEXT',
      ),
      'web+stellar:pay?destination=$accountId&amount=100&asset_code=USDC'
      '&asset_issuer=$usdcIssuer&memo=order-12345&memo_type=MEMO_TEXT',
    );
    expect(
      uriScheme.generatePayOperationURI(
        accountId,
        message: 'Support our open source project!',
      ),
      'web+stellar:pay?destination=$accountId'
      '&msg=Support%20our%20open%20source%20project!',
    );
  });

  // documentation/sep/sep-07.md, "Payment with hash or return memo"
  test('creates a payment request with a hash memo', () {
    final hashBytes = sha256.convert(utf8.encode('my-unique-identifier')).bytes;

    final uri = uriScheme.generatePayOperationURI(
      accountId,
      amount: '100',
      memo: base64Encode(hashBytes),
      memoType: 'MEMO_HASH',
    );

    expect(
      uri,
      'web+stellar:pay?destination=$accountId&amount=100'
      '&memo=UGekIjhl4nzNWFOeDoz%2BUXzRoymt5Glqfad56iCflVU%3D'
      '&memo_type=MEMO_HASH',
    );
    expect(uriScheme.isValidSep7Url(uri).result, true);
  });

  // documentation/sep/sep-07.md, "Transaction signing (tx operation)"
  test('creates a request to sign a transaction', () async {
    final sdk = StellarSDK(horizonUrl)..httpClient = client;
    client.answerAccount(accountId);

    final sourceAccount = await sdk.accounts.account(accountId);
    final setOp = SetOptionsOperationBuilder();
    setOp.setSourceAccount(accountId);
    setOp.setHomeDomain('www.example.com');
    final transaction = TransactionBuilder(
      sourceAccount,
    ).addOperation(setOp.build()).build();
    final uri = uriScheme.generateSignTransactionURI(
      transaction.toEnvelopeXdrBase64(),
    );

    final parsed = uriScheme.tryParseSep7Url(uri)!;
    expect(parsed.operationType, 'tx');
    expect(parsed.queryParameters.keys, ['xdr']);
    final requested =
        AbstractTransaction.fromEnvelopeXdrString(
              parsed.queryParameters['xdr']!,
            )
            as Transaction;
    expect(requested.sourceAccount.accountId, accountId);
    expect(requested.sequenceNumber, accountSequence + BigInt.one);
    expect(requested.signatures, isEmpty);
    final operation = requested.operations.single as SetOptionsOperation;
    expect(operation.homeDomain, 'www.example.com');
    expect(client.endpoints, [getAccount(accountId)]);
    expect(client.requests.single.url.query, isEmpty);
  });

  // documentation/sep/sep-07.md, "Transaction URI with all options" and
  // "Multisig coordination"
  test('creates a request with callback, message and origin', () {
    final uri = uriScheme.generateSignTransactionURI(
      xdrBase64,
      callback: 'url:https://example.com/callback',
      publicKey: accountId,
      message: 'Please sign to update your account settings',
      networkPassphrase: Network.TESTNET.networkPassphrase,
      originDomain: 'example.com',
    );

    expect(
      uri,
      'web+stellar:tx?xdr=${Uri.encodeComponent(xdrBase64)}'
      '&callback=url%3Ahttps%3A%2F%2Fexample.com%2Fcallback'
      '&pubkey=$accountId'
      '&msg=Please%20sign%20to%20update%20your%20account%20settings'
      '&network_passphrase=Test%20SDF%20Network%20%3B%20September%202015'
      '&origin_domain=example.com',
    );
  });

  // documentation/sep/sep-07.md, "Field replacement with Txrep (replace
  // parameter)" and "Parsing replace parameters"
  test('names the fields for the user to fill in', () {
    final replaceString = uriScheme.uriSchemeReplacementsToString([
      UriSchemeReplacement('X', 'sourceAccount', 'Account to pay fees from'),
      UriSchemeReplacement(
        'Y',
        'operations[0].destination',
        'Account to receive tokens',
      ),
    ]);
    expect(
      replaceString,
      'sourceAccount:X,operations[0].destination:Y;'
      'X:Account to pay fees from,Y:Account to receive tokens',
    );

    final uri = uriScheme.generateSignTransactionURI(
      xdrBase64,
      replace: replaceString,
    );

    final parsed = uriScheme.tryParseSep7Url(uri)!;
    final replacements = uriScheme.uriSchemeReplacementsFromString(
      parsed.queryParameters[URIScheme.replaceParameterName]!,
    );
    expect(replacements.map((r) => (r.path, r.id, r.hint)), [
      ('sourceAccount', 'X', 'Account to pay fees from'),
      ('operations[0].destination', 'Y', 'Account to receive tokens'),
    ]);
  });

  // documentation/sep/sep-07.md, "Transaction chaining (chain parameter)"
  test('embeds the request that triggered this one', () {
    final originalUri = uriScheme.addSignature(
      uriScheme.generateSignTransactionURI(
        xdrBase64,
        originDomain: 'original.com',
      ),
      signerKeyPair,
    );

    final uri = uriScheme.generateSignTransactionURI(
      xdrBase64,
      chain: originalUri,
      callback: 'url:https://multisig-coordinator.com/collect',
      originDomain: 'multisig-coordinator.com',
    );

    expect(uriScheme.tryParseSep7Url(uri)!.queryParameters, {
      'xdr': xdrBase64,
      'callback': 'url:https://multisig-coordinator.com/collect',
      'chain': originalUri,
      'origin_domain': 'multisig-coordinator.com',
    });
  });

  // documentation/sep/sep-07.md, "Signing URIs for origin verification" and
  // "Signature verification with known public key"
  test('signs a URI', () {
    final uri = uriScheme.generateSignTransactionURI(
      xdrBase64,
      originDomain: 'example.com',
    );

    final signedUri = uriScheme.addSignature(uri, signerKeyPair);

    final signature = Uri.parse(signedUri).queryParameters['signature']!;
    expect(signedUri, '$uri&signature=${Uri.encodeComponent(signature)}');
    // SEP-7 prefixes the signed text with 35 bytes 0 and one byte 4.
    final payload = Uint8List.fromList([
      ...List.filled(35, 0),
      4,
      ...utf8.encode('stellar.sep.7 - URI Scheme$uri'),
    ]);
    expect(signerKeyPair.verify(payload, base64Decode(signature)), true);

    expect(uriScheme.verifySignature(signedUri, accountId), true);
    expect(uriScheme.verifySignature(signedUri, otherAccountId), false);
  });

  // documentation/sep/sep-07.md, "Structure validation (no network request)"
  // and "Error handling"
  test('validates the structure of a URI', () {
    final valid = uriScheme.isValidSep7Url(
      'web+stellar:pay?destination=$accountId&amount=100',
    );
    expect(valid.result, true);
    expect(valid.reason, isNull);

    final invalid = uriScheme.isValidSep7Url('web+stellar:tx?xdr=invalid-data');
    expect(invalid.result, false);
    expect(
      invalid.reason,
      "The provided 'xdr' parameter is not a valid transaction envelope",
    );
    expect(client.requests, isEmpty);
  });

  // documentation/sep/sep-07.md, "Full validation including signature (network
  // request)" and "Testing with mock HTTP"
  test('accepts a URI signed with the key of its origin domain', () async {
    client.answer(tomlEndpoint, 'URI_REQUEST_SIGNING_KEY="$accountId"');
    final uri = uriScheme.addSignature(
      uriScheme.generateSignTransactionURI(
        xdrBase64,
        originDomain: 'example.com',
      ),
      signerKeyPair,
    );

    final result = await uriScheme.isValidSep7SignedUrl(uri);

    expect(result.result, true);
    final parsed = uriScheme.tryParseSep7Url(uri)!;
    expect(
      parsed.queryParameters[URIScheme.originDomainParameterName],
      'example.com',
    );
    expect(client.endpoints, [tomlEndpoint]);
  });

  // documentation/sep/sep-07.md, "Full validation including signature (network
  // request)" and "Error handling"
  test('names the reason why a signed URI is not valid', () async {
    final unsigned = uriScheme.generateSignTransactionURI(
      xdrBase64,
      originDomain: 'example.com',
    );
    final signed = uriScheme.addSignature(unsigned, signerKeyPair);
    Future<String?> reasonFor(String uri) async {
      final validation = await uriScheme.isValidSep7SignedUrl(uri);
      expect(validation.result, false);
      return validation.reason;
    }

    expect(
      await reasonFor(uriScheme.generateSignTransactionURI(xdrBase64)),
      "Missing parameter 'origin_domain'",
    );
    expect(await reasonFor(unsigned), "Missing parameter 'signature'");
    expect(
      await reasonFor(
        uriScheme.generateSignTransactionURI(xdrBase64, originDomain: '911'),
      ),
      "The 'origin_domain' parameter is not a fully qualified domain name",
    );
    expect(client.requests, isEmpty);

    client.answer(tomlEndpoint, 'Not Found', status: 404);
    expect(
      await reasonFor(signed),
      "Toml not found or invalid for 'example.com'",
    );
    client.answer(tomlEndpoint, 'VERSION="2.0.0"');
    expect(
      await reasonFor(signed),
      "No signing key found in toml from 'example.com'",
    );
    client.answer(tomlEndpoint, 'URI_REQUEST_SIGNING_KEY="$otherAccountId"');
    expect(await reasonFor(signed), contains(otherAccountId));
    expect(client.endpoints, List.filled(3, tomlEndpoint));
  });

  // documentation/sep/sep-07.md, "Signing and submitting transactions"
  test('posts the signed transaction to the callback', () async {
    client.answer(callbackEndpoint, 'accepted');
    final uri = uriScheme.generateSignTransactionURI(
      xdrBase64,
      callback: 'url:https://example.com/callback',
    );

    final response = await uriScheme.signAndSubmitTransaction(
      uri,
      signerKeyPair,
      network: Network.TESTNET,
    );

    expect(response.submitTransactionResponse, isNull);
    expect(response.response!.statusCode, 200);
    expect(response.response!.body, 'accepted');

    expect(client.endpoints, [callbackEndpoint]);
    final request = client.requests.single;
    expect(
      request.headers['content-type'],
      'application/x-www-form-urlencoded',
    );
    final fields = request.bodyFields;
    expect(fields.keys, ['xdr']);
    expect(
      signedTransaction(fields['xdr']!).sourceAccount.accountId,
      accountId,
    );
  });

  group('submits to the testnet', () {
    const submitEndpoint =
        'POST https://horizon-testnet.stellar.org/transactions';

    setUp(() {
      final original = StellarSDK.TESTNET.httpClient;
      StellarSDK.TESTNET.httpClient = client;
      addTearDown(() => StellarSDK.TESTNET.httpClient = original);
    });

    Future<SubmitTransactionResponse> submit() async {
      final response = await uriScheme.signAndSubmitTransaction(
        uriScheme.generateSignTransactionURI(xdrBase64),
        signerKeyPair,
        network: Network.TESTNET,
      );
      expect(response.response, isNull);
      return response.submitTransactionResponse!;
    }

    // documentation/sep/sep-07.md, "Signing and submitting transactions"
    test('without a callback', () async {
      client.answer(submitEndpoint, acceptedJson);

      final txResponse = await submit();

      expect(txResponse.success, true);
      expect(txResponse.hash, transactionHash);

      expect(client.endpoints, [submitEndpoint]);
      final request = client.requests.single;
      expect(
        request.headers['content-type'],
        'application/x-www-form-urlencoded',
      );
      final fields = request.bodyFields;
      expect(fields.keys, ['tx']);
      expect(
        signedTransaction(fields['tx']!).sourceAccount.accountId,
        accountId,
      );
    });

    // documentation/sep/sep-07.md, "Error handling"
    test('and reads the result codes of a failed transaction', () async {
      // The result_xdr says the same as the result_codes: a fee of 100 stroops,
      // txFAILED and one operation with opBAD_AUTH.
      client.answer(submitEndpoint, '''
{
  "title": "Transaction Failed",
  "status": 400,
  "extras": {
    "envelope_xdr": "$xdrBase64",
    "result_xdr": "AAAAAAAAAGT/////AAAAAf////8AAAAA",
    "result_codes": {
      "transaction": "tx_failed",
      "operations": ["op_bad_auth"]
    }
  }
}''', status: 400);

      final txResponse = await submit();

      expect(txResponse.success, false);
      final resultCodes = txResponse.extras!.resultCodes!;
      expect(resultCodes.transactionResultCode, 'tx_failed');
      expect(resultCodes.operationsResultCodes, ['op_bad_auth']);
      expect(client.endpoints, [submitEndpoint]);
    });

    // documentation/sep/sep-07.md, "Error handling"
    test('but nothing of a URI it cannot submit', () async {
      for (final uri in [
        'web+stellar:tx?xdr=invalid-data',
        uriScheme.generateSignTransactionURI(
          xdrBase64,
          callback: 'tel:5551234',
        ),
      ]) {
        await expectLater(
          uriScheme.signAndSubmitTransaction(
            uri,
            signerKeyPair,
            network: Network.TESTNET,
          ),
          throwsArgumentError,
        );
      }
      expect(client.requests, isEmpty);
    });
  });

  // documentation/sep/sep-07.md, "Parsing URI parameters"
  test('reads the parameters of a URI', () {
    final parsed = uriScheme.tryParseSep7Url(
      'web+stellar:pay?destination=$accountId&amount=100&memo=order-123'
      '&msg=Payment%20for%20order',
    )!;

    expect(parsed.operationType, 'pay');
    final parameters = parsed.queryParameters;
    expect(parameters[URIScheme.destinationParameterName], accountId);
    expect(parameters[URIScheme.amountParameterName], '100');
    expect(parameters[URIScheme.memoParameterName], 'order-123');
    expect(parameters[URIScheme.messageParameterName], 'Payment for order');
    expect(parameters[URIScheme.callbackParameterName], isNull);
  });
}

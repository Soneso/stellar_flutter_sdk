import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import 'recording_client.dart';

/// Checks that [transaction] carries exactly the testnet signatures of
/// [signers] with their hints, in this order.
void expectSignedBy(AbstractTransaction transaction, List<KeyPair> signers) {
  final hash = transaction.hash(Network.TESTNET);
  expect(transaction.signatures, hasLength(signers.length));
  for (final (index, signer) in signers.indexed) {
    final XdrDecoratedSignature(:hint, :signature) =
        transaction.signatures[index];
    final reason = 'signer $index';
    // The hint is the last four bytes of the public key.
    expect(hint.signatureHint, signer.publicKey.sublist(28), reason: reason);
    expect(signer.verify(hash, signature.signature), isTrue, reason: reason);
  }
}

/// Checks that [client] answered exactly the requests to [endpoints], each with
/// [jwtToken].
void expectAuthorizedRequests(
  RecordingClient client,
  String jwtToken,
  List<String> endpoints,
) {
  expect(client.endpoints, endpoints);
  expect(
    client.requests.map((request) => request.headers['Authorization']),
    everyElement('Bearer $jwtToken'),
  );
}

/// Matches a call that throws an exception with exactly [text].
Matcher throwsWithText(String text) => throwsA(
  isA<Exception>().having((e) => e.toString(), 'text', 'Exception: $text'),
);

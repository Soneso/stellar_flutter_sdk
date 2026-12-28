import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

/// The domain of the test anchor of the SDF.
const anchorDomain = 'testanchor.stellar.org';

/// Decodes the claims of a JSON Web Token without a check of its signature.
///
/// A test passes the claims to `expect` and never the token, because a failed
/// check prints its arguments.
Map<String, dynamic> anchorTokenClaims(String token) {
  final parts = token.split('.');
  if (parts.length != 3) {
    fail('The token has ${parts.length} parts, a JSON Web Token has 3');
  }
  try {
    final payload = base64Url.decode(base64Url.normalize(parts[1]));
    return jsonDecode(utf8.decode(payload)) as Map<String, dynamic>;
  } on FormatException {
    // The exception holds the text of the token.
    fail('The payload of the token is not JSON in Base64URL');
  }
}

/// Logs a new account in at the test anchor with SEP-10. The account does not
/// exist on the network.
Future<({String accountId, String token})> logInAtAnchor() async {
  final user = KeyPair.random();
  final webAuth = await WebAuth.fromDomain(anchorDomain, Network.TESTNET);
  final token = await webAuth.jwtToken(user.accountId, [user]);
  return (accountId: user.accountId, token: token);
}

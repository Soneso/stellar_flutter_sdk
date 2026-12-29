@Timeout(Duration(minutes: 1))
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import 'anchor_test_support.dart';

const _clientDomain = 'testsigner.stellargate.com';

void main() {
  test('logs an account in, without and with a memo', () async {
    final webAuth = await WebAuth.fromDomain(anchorDomain, Network.TESTNET);
    final user = KeyPair.random();

    final accountToken = await webAuth.jwtToken(user.accountId, [user]);
    expect(anchorTokenClaims(accountToken)['sub'], user.accountId);

    const memo = 1234567890;
    final memoToken = await webAuth.jwtToken(user.accountId, [
      user,
    ], memo: memo);
    expect(anchorTokenClaims(memoToken)['sub'], '${user.accountId}:$memo');
  });

  test('logs an account in with a client domain', () async {
    final webAuth = await WebAuth.fromDomain(anchorDomain, Network.TESTNET);
    final user = KeyPair.random();

    final token = await webAuth.jwtToken(
      user.accountId,
      [user],
      clientDomain: _clientDomain,
      clientDomainSigningDelegate: _signedByClientDomain,
    );

    expect(anchorTokenClaims(token)['client_domain'], _clientDomain);
  });
}

/// Lets the signing service of the client domain sign the challenge
/// transaction.
///
/// Source of the service: https://github.com/Soneso/go-server-signer
Future<String> _signedByClientDomain(String transaction) async {
  const bearerToken =
      '7b23fe8428e7fb9b3335ed36c39fb5649d3cd7361af8bf88c2554d62e8ca3017';
  final response = await http.post(
    Uri.parse('https://$_clientDomain/sign-sep-10'),
    headers: {
      'Content-Type': 'application/json',
      'Authorization': 'Bearer $bearerToken',
    },
    body: jsonEncode({
      'transaction': transaction,
      'network_passphrase': Network.TESTNET.networkPassphrase,
    }),
  );
  if (response.statusCode != 200) {
    fail('The signing service answered with status ${response.statusCode}');
  }
  final answer = jsonDecode(response.body) as Map<String, dynamic>;
  return answer['transaction'] as String;
}

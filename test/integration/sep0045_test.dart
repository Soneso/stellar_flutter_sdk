// Copyright 2025 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

@Timeout(Duration(minutes: 5))
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import 'anchor_test_support.dart';
import 'soroban_test_support.dart';

// These tests log a contract account in at the test anchor of the SDF.

final _server = SorobanServer(testnetRpcUrl);

const _clientDomain = 'testsigner.stellargate.com';

/// A contract account whose `__check_auth` accepts the signature of [signer].
typedef _ContractAccount = ({String contractId, KeyPair signer});

final _contractAccount = _deployContractAccount();

Future<_ContractAccount> _deployContractAccount() async {
  final admin = await fundedKeyPair(_server);
  final signer = KeyPair.random();
  final client = await deployContract(
    _server,
    'sep_45_account',
    source: admin,
    constructorArgs: [
      XdrSCVal.forAccountAddress(admin.accountId),
      XdrSCVal.forBytes(signer.publicKey),
    ],
  );
  return (contractId: client.getContractId(), signer: signer);
}

/// Lets the signing service of the client domain sign its entry.
///
/// Source of the service: https://github.com/Soneso/go-server-signer
Future<SorobanAuthorizationEntry> _signedByClientDomain(
  SorobanAuthorizationEntry entry,
) async {
  const bearerToken =
      '7b23fe8428e7fb9b3335ed36c39fb5649d3cd7361af8bf88c2554d62e8ca3017';
  final response = await http.post(
    Uri.https(_clientDomain, '/sign-sep-45'),
    headers: {
      'Content-Type': 'application/json',
      'Authorization': 'Bearer $bearerToken',
    },
    body: jsonEncode({
      'authorization_entry': entry.toBase64EncodedXdrString(),
      'network_passphrase': Network.TESTNET.networkPassphrase,
    }),
  );
  if (response.statusCode != 200) {
    fail('The signing service answered with status ${response.statusCode}');
  }
  final answer = jsonDecode(response.body) as Map<String, dynamic>;
  return SorobanAuthorizationEntry.fromBase64EncodedXdr(
    answer['authorization_entry'] as String,
  );
}

/// Checks the claims that do not depend on a client domain.
void _expectClaims(Map<String, dynamic> claims, _ContractAccount account) {
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  expect(claims['sub'], account.contractId);
  // SEP-45 calls the claim a URI. The Anchor Platform writes the bare home
  // domain.
  expect(claims['iss'], anchorDomain);
  expect(claims['iat'], closeTo(now, 300));
  expect(claims['exp'], greaterThan(now));
}

void main() {
  test('a contract account logs in', () async {
    final account = await _contractAccount;
    final webAuth = await WebAuthForContracts.fromDomain(
      anchorDomain,
      Network.TESTNET,
    );
    final token = await webAuth.jwtToken(account.contractId, [account.signer]);

    final claims = anchorTokenClaims(token);
    _expectClaims(claims, account);
    expect(claims, isNot(contains('client_domain')));
  });

  // Without the signed entry of the client domain the anchor gives no token.
  test('a contract account logs in with a client domain', () async {
    final account = await _contractAccount;
    final webAuth = await WebAuthForContracts.fromDomain(
      anchorDomain,
      Network.TESTNET,
    );
    final token = await webAuth.jwtToken(
      account.contractId,
      [account.signer],
      clientDomain: _clientDomain,
      clientDomainSigningCallback: _signedByClientDomain,
    );

    final claims = anchorTokenClaims(token);
    _expectClaims(claims, account);
    expect(claims['client_domain'], _clientDomain);
  });
}

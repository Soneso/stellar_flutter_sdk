// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

/// The default testnet indexer (Mercury): its health and the wire format of
/// the stats and the lookup routes.
///
/// The lookups use new random identifiers, which no indexed wallet has, so the
/// answers are known: empty lists, and a 404 for the contract.
@Timeout(Duration(minutes: 1))
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../../soroban_test_support.dart';
import 'oz_testnet_support.dart';

void main() {
  final indexer = testnetIndexer();
  tearDownAll(indexer.close);

  test('the default indexer is healthy', () async {
    expect(await indexer.isHealthy(), isTrue);
  });

  test('the stats count events and contracts', () async {
    final stats = (await indexer.getStats()).stats;
    expect(stats.totalEvents, isPositive);
    expect(stats.uniqueContracts, isPositive);
  });

  test('the lookup of an unknown credential ID is empty', () async {
    final credentialId = randomBytes32();
    final answer = await indexer.lookupByCredentialId(
      base64Url.encode(credentialId),
    );
    expect(answer.credentialId, Util.bytesToHex(credentialId));
    expect(answer.count, 0);
    expect(answer.contracts, isEmpty);
    expect(answer.schema, 2);
    expect(answer.indexedThroughLedger, isPositive);
  });

  test('the lookup of an unknown address is empty', () async {
    final address = KeyPair.random().accountId;
    final answer = await indexer.lookupByAddress(address);
    expect(answer.signerAddress, address);
    expect(answer.count, 0);
    expect(answer.contracts, isEmpty);
  });

  test('an unknown contract is not found', () async {
    await expectLater(
      indexer.getContract(StrKey.encodeContractId(randomBytes32())),
      throwsA(
        isA<SmartAccountIndexerRequestFailed>().having(
          (e) => e.message,
          'message',
          contains('404'),
        ),
      ),
    );
  });
}

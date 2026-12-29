import 'dart:typed_data';

import 'package:dio/dio.dart' as dio;
import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../smartaccount/oz/mock_dio_adapter.dart';

/// The answer of an RPC server to `getLatestLedger`.
MockDioAdapter latestLedgerAnswer(int sequence) => MockDioAdapter.json(
  '{"jsonrpc":"2.0","id":1,"result":'
  '{"id":"aa","protocolVersion":27,"sequence":$sequence}}',
);

/// A server whose requests [rpc] answers.
SorobanServer sorobanServerWith(MockDioAdapter rpc) => SorobanServer(
  'https://rpc.example.com',
  httpClient: dio.Dio()..httpClientAdapter = rpc,
);

/// The hash that the signers of [entry] sign.
Uint8List signaturePayload(SorobanAuthorizationEntry entry, Network network) {
  final preimage = XdrDataOutputStream();
  XdrHashIDPreimage.encode(preimage, entry.buildPreimage(network));
  return Util.hash(Uint8List.fromList(preimage.bytes));
}

/// The accounts in [signatures], a signature value in the account format. A
/// signature that is not valid for [payload] fails the test.
List<String> signersOf(XdrSCVal signatures, Uint8List payload) => [
  for (final signature in signatures.vec ?? <XdrSCVal>[])
    _verifiedSigner(signature.toNative() as Map, payload),
];

String _verifiedSigner(Map signature, Uint8List payload) {
  final keyPair = KeyPair.fromPublicKey(signature['public_key'] as Uint8List);
  expect(keyPair.verify(payload, signature['signature'] as Uint8List), isTrue);
  return keyPair.accountId;
}

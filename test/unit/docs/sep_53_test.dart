import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

// The key and the signatures are the test vectors of SEP-53.
const seed = 'SAKICEVQLYWGSOJS4WW7HZJWAHZVEEBS527LHK5V4MLJALYKICQCJXMW';
const accountId = 'GBXFXNDLV4LSWA4VB7YIL5GBD7BVNR22SGBTDKMO2SBZZHDXSKZYCP7L';
const signedTexts = {
  'Hello, World!': (
    base64:
        'fO5dbYhXUhBMhe6kId/cuVq/AfEnHRHEvsP8vXh03M1uLpi5e46yO2Q8rEBzu3feXQewcQE5GArp88u6ePK6BA==',
    hex:
        '7cee5d6d885752104c85eea421dfdcb95abf01f1271d11c4bec3fcbd7874dccd'
        '6e2e98b97b8eb23b643cac4073bb77de5d07b0710139180ae9f3cbba78f2ba04',
  ),
  'こんにちは、世界！': (
    base64:
        'CDU265Xs8y3OWbB/56H9jPgUss5G9A0qFuTqH2zs2YDgTm+++dIfmAEceFqB7bhfN3am59lCtDXrCtwH2k1GBA==',
    hex:
        '083536eb95ecf32dce59b07fe7a1fd8cf814b2ce46f40d2a16e4ea1f6cecd980'
        'e04e6fbef9d21f98011c785a81edb85f3776a6e7d942b435eb0adc07da4d4604',
  ),
};

void main() {
  final keyPair = KeyPair.fromSecretSeed(seed);
  final publicKey = KeyPair.fromAccountId(accountId);

  // documentation/sep/sep-53.md, "Quick example", "Signing messages",
  // "Verifying messages", "Verifying hex-encoded signatures",
  // "Authentication flow example", "ASCII message", "Japanese (UTF-8) message",
  // "Cross-SDK compatibility"
  test('signs a text and verifies it with the public key', () {
    for (final MapEntry(key: message, value: expected) in signedTexts.entries) {
      final signature = keyPair.signMessageString(message);

      expect(base64.encode(signature), expected.base64);
      expect(Util.bytesToHex(signature), expected.hex);
      expect(
        publicKey.verifyMessageString(message, base64.decode(expected.base64)),
        isTrue,
      );
      expect(
        publicKey.verifyMessageString(message, Util.hexToBytes(expected.hex)),
        isTrue,
      );
    }
  });

  // documentation/sep/sep-53.md, "Signing binary data", "Binary data message"
  test('signs binary data', () {
    final signature = keyPair.signMessage(
      base64.decode('2zZDP1sa1BVBfLP7TeeMk3sUbaxAkUhBhDiNdrksaFo='),
    );

    expect(
      base64.encode(signature),
      'VA1+7hefNwv2NKScH6n+Sljj15kLAge+M2wE7fzFOf+L0MMbssA1mwfJZRyyrhBORQRle10X1Dxpx+UOI4EbDQ==',
    );
    expect(
      Util.bytesToHex(signature),
      '540d7eee179f370bf634a49c1fa9fe4a58e3d7990b0207be336c04edfcc539ff'
      '8bd0c31bb2c0359b07c9651cb2ae104e4504657b5d17d43c69c7e50e23811b0d',
    );
  });

  // documentation/sep/sep-53.md, "Signing without a private key",
  // "Checking before signing"
  test('signs only with a private key', () {
    expect(keyPair.canSign(), isTrue);
    expect(publicKey.canSign(), isFalse);
    expect(
      () => publicKey.signMessageString('test'),
      throwsA(
        isA<Exception>().having(
          (e) => '$e',
          'text',
          contains('KeyPair does not contain secret key'),
        ),
      ),
    );
  });

  // documentation/sep/sep-53.md, "Common verification failures"
  test('returns false for a signature that does not match', () {
    final signature = base64.decode(signedTexts['Hello, World!']!.base64);

    expect(publicKey.verifyMessageString('Hello', signature), isFalse);
    expect(publicKey.verifyMessageString('Hello', Uint8List(64)), isFalse);
  });
}

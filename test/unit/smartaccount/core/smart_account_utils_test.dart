// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

// secp256r1 generator point coordinates (from FIPS 186-4 / SEC 2).
final BigInt _gx = BigInt.parse(
  '6b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c296',
  radix: 16,
);
final BigInt _gy = BigInt.parse(
  '4fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5',
  radix: 16,
);
final BigInt _curveOrder = BigInt.parse(
  'ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551',
  radix: 16,
);
final BigInt _halfOrder = _curveOrder >> 1;

Uint8List _bigIntToFixedBytes(BigInt value, int len) {
  if (value < BigInt.zero) {
    throw ArgumentError('negative');
  }
  var hex = value.toRadixString(16);
  if (hex.length.isOdd) hex = '0$hex';
  final raw = Uint8List(hex.length ~/ 2);
  for (var i = 0; i < raw.length; i++) {
    raw[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
  }
  if (raw.length == len) return raw;
  if (raw.length < len) {
    final padded = Uint8List(len);
    padded.setRange(len - raw.length, len, raw);
    return padded;
  }
  throw ArgumentError('value too large for length $len');
}

Uint8List _generatorPubkey() {
  final out = Uint8List(65);
  out[0] = 0x04;
  out.setRange(1, 33, _bigIntToFixedBytes(_gx, 32));
  out.setRange(33, 65, _bigIntToFixedBytes(_gy, 32));
  return out;
}

Uint8List _encodeDerSignature(BigInt r, BigInt s) {
  Uint8List componentBytes(BigInt v) {
    var hex = v.toRadixString(16);
    if (hex.length.isOdd) hex = '0$hex';
    final raw = Uint8List(hex.length ~/ 2);
    for (var i = 0; i < raw.length; i++) {
      raw[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
    }
    // DER encoding: positive integers must not have a leading 0x80+ byte;
    // prepend 0x00 if so.
    if (raw.isNotEmpty && (raw[0] & 0x80) != 0) {
      final out = Uint8List(raw.length + 1);
      out[0] = 0;
      out.setRange(1, out.length, raw);
      return out;
    }
    return raw;
  }

  final rb = componentBytes(r);
  final sb = componentBytes(s);
  final body = <int>[0x02, rb.length, ...rb, 0x02, sb.length, ...sb];
  if (body.length > 255) throw ArgumentError('body too long');
  return Uint8List.fromList([0x30, body.length, ...body]);
}

/// COSE key of an ES256 credential in the canonical authenticator layout.
List<int> _coseKey(List<int> x, List<int> y) => [
  0xA5, 0x01, 0x02, 0x03, 0x26, 0x20, 0x01, 0x21, 0x58, 0x20, ...x, //
  0x22, 0x58, 0x20, ...y,
];

/// Authenticator data with the AT flag, a 4-byte credential ID and [coseKey].
Uint8List _authData(List<int> coseKey) => Uint8List.fromList([
  ...List<int>.filled(32, 0xAA), // rpIdHash
  0x40, // flags: AT
  0, 0, 0, 0, // sign count
  ...List<int>.filled(16, 0xBB), // aaguid
  0, 4, 1, 2, 3, 4, // credential ID length and ID
  ...coseKey,
]);

/// CBOR attestation object `{"fmt": "none", "attStmt": {}, "authData": ...}`.
Uint8List _attestationObject(Uint8List authData) => Uint8List.fromList([
  0xA3,
  0x63, ...'fmt'.codeUnits, 0x64, ...'none'.codeUnits, //
  0x67, ...'attStmt'.codeUnits, 0xA0, //
  0x68, ...'authData'.codeUnits, 0x58, authData.length, ...authData,
]);

/// DER header of a P-256 SubjectPublicKeyInfo; the 65-byte point follows.
final Uint8List _p256SpkiHeader = Util.hexToBytes(
  '3059301306072a8648ce3d020106082a8648ce3d030107034200',
);

void main() {
  group('parseDerSignature', () {
    test('parseDerSignature_validMinimalSignature', () {
      final sig = _encodeDerSignature(BigInt.one, BigInt.from(2));
      final out = SmartAccountUtils.parseDerSignature(sig);
      expect(out[0], BigInt.one);
      expect(out[1], BigInt.from(2));
    });

    test('parseDerSignature_stripsLeadingZeroPadding', () {
      // The encoder injects 0x00 padding when the high bit is set; the
      // parser must strip it back.
      final r = BigInt.parse(
        '80112233445566778899aabbccddeeff00112233445566778899aabbccddeeff',
        radix: 16,
      );
      final s = BigInt.from(123);
      final sig = _encodeDerSignature(r, s);
      final out = SmartAccountUtils.parseDerSignature(sig);
      expect(out[0], r);
      expect(out[1], s);
    });

    test('parseDerSignature_tooShort', () {
      expect(
        () => SmartAccountUtils.parseDerSignature(Uint8List(4)),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('parseDerSignature_wrongLeadingByte', () {
      final out = Uint8List.fromList([0x31, 6, 0x02, 1, 1, 0x02, 1, 1]);
      expect(
        () => SmartAccountUtils.parseDerSignature(out),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('parseDerSignature_lengthMismatch', () {
      final out = Uint8List.fromList([0x30, 99, 0x02, 1, 1, 0x02, 1, 1]);
      expect(
        () => SmartAccountUtils.parseDerSignature(out),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('parseDerSignature_missingRMarker', () {
      final out = Uint8List.fromList([0x30, 6, 0x03, 1, 1, 0x02, 1, 1]);
      expect(
        () => SmartAccountUtils.parseDerSignature(out),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('parseDerSignature_zeroLengthR', () {
      final out = Uint8List.fromList([0x30, 6, 0x02, 0, 0x02, 1, 1, 0]);
      expect(
        () => SmartAccountUtils.parseDerSignature(out),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('parseDerSignature_truncatedRComponent', () {
      // R length claims 5 bytes but only 1 is present.
      final out = Uint8List.fromList([0x30, 4, 0x02, 5, 0x01, 0x02]);
      expect(
        () => SmartAccountUtils.parseDerSignature(out),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('parseDerSignature_missingSMarker', () {
      // R length 1 followed by something other than 0x02 marker.
      final out = Uint8List.fromList([0x30, 6, 0x02, 1, 1, 0x03, 1, 1]);
      expect(
        () => SmartAccountUtils.parseDerSignature(out),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('parseDerSignature_zeroLengthS', () {
      final out = Uint8List.fromList([0x30, 6, 0x02, 1, 1, 0x02, 0, 0]);
      expect(
        () => SmartAccountUtils.parseDerSignature(out),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('parseDerSignature_truncatedSComponent', () {
      final out = Uint8List.fromList([0x30, 6, 0x02, 1, 1, 0x02, 5, 1]);
      expect(
        () => SmartAccountUtils.parseDerSignature(out),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('parseDerSignature_trailingBytesAfterS', () {
      final out = Uint8List.fromList([
        0x30,
        8,
        0x02,
        1,
        1,
        0x02,
        1,
        1,
        0x99,
        0x99,
      ]);
      expect(
        () => SmartAccountUtils.parseDerSignature(out),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('parseDerSignature_trailingBytesInsideEnvelope', () {
      // header length 6 covers the body; appending bytes makes the size
      // mismatch (declared 6 but actual 8).
      final out = Uint8List.fromList([
        0x30,
        6,
        0x02,
        1,
        1,
        0x02,
        1,
        1,
        0x99,
        0x99,
      ]);
      expect(
        () => SmartAccountUtils.parseDerSignature(out),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('parseDerSignature_rIsZero', () {
      final out = Uint8List.fromList([0x30, 6, 0x02, 1, 0, 0x02, 1, 1]);
      expect(
        () => SmartAccountUtils.parseDerSignature(out),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('parseDerSignature_sIsZero', () {
      final out = Uint8List.fromList([0x30, 6, 0x02, 1, 1, 0x02, 1, 0]);
      expect(
        () => SmartAccountUtils.parseDerSignature(out),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('parseDerSignature_rExceedsCurveOrder', () {
      final tooBig = _curveOrder + BigInt.one;
      expect(
        () => SmartAccountUtils.parseDerSignature(
          _encodeDerSignature(tooBig, BigInt.one),
        ),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('parseDerSignature_sExceedsCurveOrder', () {
      final tooBig = _curveOrder + BigInt.one;
      expect(
        () => SmartAccountUtils.parseDerSignature(
          _encodeDerSignature(BigInt.one, tooBig),
        ),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('parseDerSignature_rJustBelowCurveOrder', () {
      final justBelow = _curveOrder - BigInt.one;
      final out = SmartAccountUtils.parseDerSignature(
        _encodeDerSignature(justBelow, BigInt.one),
      );
      expect(out[0], justBelow);
    });

    test('parseDerSignature_curveOrderBoundaries', () {
      final nMinusOne = _curveOrder - BigInt.one;
      expect(
        SmartAccountUtils.parseDerSignature(
          _encodeDerSignature(BigInt.one, nMinusOne),
        ),
        [BigInt.one, nMinusOne],
      );
      for (final (r, s) in [
        (_curveOrder, BigInt.one),
        (BigInt.one, _curveOrder),
      ]) {
        expect(
          () => SmartAccountUtils.parseDerSignature(_encodeDerSignature(r, s)),
          throwsA(
            isA<SmartAccountInvalidInput>().having(
              (e) => e.message,
              'message',
              contains('outside [1, n)'),
            ),
          ),
        );
      }
    });

    test('parseDerSignature_superfluousLeadingZeroRejected', () {
      // 0x00 0x7f: the zero byte is not needed, since 0x7f has no high bit.
      final rPadded = Uint8List.fromList([
        0x30, 7, 0x02, 2, 0x00, 0x7f, 0x02, 1, 0x01, //
      ]);
      final sPadded = Uint8List.fromList([
        0x30, 7, 0x02, 1, 0x01, 0x02, 2, 0x00, 0x7f, //
      ]);
      for (final der in [rPadded, sPadded]) {
        expect(
          () => SmartAccountUtils.parseDerSignature(der),
          throwsA(
            isA<SmartAccountInvalidInput>().having(
              (e) => e.message,
              'message',
              contains('non-minimal leading zero byte'),
            ),
          ),
        );
      }
      // 0x00 0x80: the zero byte is required and the value is 0x80.
      expect(
        SmartAccountUtils.parseDerSignature(
          Uint8List.fromList([0x30, 7, 0x02, 2, 0x00, 0x80, 0x02, 1, 0x01]),
        ),
        [BigInt.from(0x80), BigInt.one],
      );
    });

    test('parseDerSignature_negativeIntegerRejected', () {
      expect(
        () => SmartAccountUtils.parseDerSignature(
          Uint8List.fromList([0x30, 6, 0x02, 1, 0x80, 0x02, 1, 0x01]),
        ),
        throwsA(
          isA<SmartAccountInvalidInput>().having(
            (e) => e.message,
            'message',
            contains('r component is negative'),
          ),
        ),
      );
    });

    test('parseDerSignature_rComponentExceeds32BytesAfterStripping', () {
      // r holds 33 bytes that start with a non-zero byte: a value above the
      // curve order.
      // DER: 0x30 <len> 0x02 0x21 <33 non-zero bytes> 0x02 0x01 0x01
      final rBytes = Uint8List(33);
      for (var i = 0; i < 33; i++) {
        rBytes[i] = i + 1;
      }
      final sBytes = Uint8List.fromList([0x01]);
      final inner = <int>[
        0x02,
        rBytes.length,
        ...rBytes,
        0x02,
        sBytes.length,
        ...sBytes,
      ];
      final raw = Uint8List.fromList([0x30, inner.length, ...inner]);
      expect(
        () => SmartAccountUtils.parseDerSignature(raw),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('parseDerSignature_sComponentExceeds32BytesAfterStripping', () {
      // Craft a DER signature where s contains 33 non-zero bytes.
      final rBytes = Uint8List.fromList([0x01]);
      final sBytes = Uint8List(33);
      for (var i = 0; i < 33; i++) {
        sBytes[i] = i + 1;
      }
      final inner = <int>[
        0x02,
        rBytes.length,
        ...rBytes,
        0x02,
        sBytes.length,
        ...sBytes,
      ];
      final raw = Uint8List.fromList([0x30, inner.length, ...inner]);
      expect(
        () => SmartAccountUtils.parseDerSignature(raw),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });
  });

  group('normalizeSignature', () {
    test('test_normalize_low_s_already_compact', () {
      final s = _halfOrder - BigInt.one;
      final r = BigInt.from(7);
      final sig = SmartAccountUtils.normalizeSignature(
        _encodeDerSignature(r, s),
      );
      expect(sig.length, 64);
      // S should be unchanged.
      expect(sig.sublist(32), _bigIntToFixedBytes(s, 32));
    });

    test('test_normalize_high_s_flipped', () {
      final s = _halfOrder + BigInt.one;
      final r = BigInt.from(7);
      final sig = SmartAccountUtils.normalizeSignature(
        _encodeDerSignature(r, s),
      );
      expect(sig.length, 64);
      final expected = _curveOrder - s;
      expect(sig.sublist(32), _bigIntToFixedBytes(expected, 32));
    });

    test('test_normalize_low_s_boundary_value', () {
      final s = _halfOrder; // boundary -- not >, not flipped
      final r = BigInt.from(7);
      final sig = SmartAccountUtils.normalizeSignature(
        _encodeDerSignature(r, s),
      );
      expect(sig.sublist(32), _bigIntToFixedBytes(s, 32));
    });

    test('test_normalize_der_truncated_rejected', () {
      expect(
        () => SmartAccountUtils.normalizeSignature(Uint8List(4)),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('test_normalize_der_padded_with_leading_zero_handled', () {
      // R has the high bit set, so the encoder prepends 0x00; the parser
      // must strip the leading zero and accept R as a valid 32-byte
      // value.
      final r = BigInt.parse(
        '80aabbccddeeff00112233445566778899aabbccddeeff0011223344556677',
        radix: 16,
      );
      final s = BigInt.from(99);
      final sig = SmartAccountUtils.normalizeSignature(
        _encodeDerSignature(r, s),
      );
      expect(sig.length, 64);
    });

    test('test_normalize_signature_length_zero_rejected', () {
      expect(
        () => SmartAccountUtils.normalizeSignature(Uint8List(0)),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('test_normalize_off_curve_signature_rejected', () {
      // 0 is rejected because rIsZero.
      expect(
        () => SmartAccountUtils.normalizeSignature(
          _encodeDerSignature(BigInt.zero, BigInt.one),
        ),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('test_normalize_returns_64_byte_compact_r_concat_s', () {
      final r = BigInt.from(0x12);
      final s = BigInt.from(0x34);
      final sig = SmartAccountUtils.normalizeSignature(
        _encodeDerSignature(r, s),
      );
      expect(sig.length, 64);
      // Top 31 bytes of R should be zero, last byte = 0x12.
      for (var i = 0; i < 31; i++) {
        expect(sig[i], 0);
      }
      expect(sig[31], 0x12);
      expect(sig[63], 0x34);
    });

    test('test_normalize_fuzz_1000_seeded_rng_no_panic', () {
      final rng = Random(0xCAFEBABE);
      var validCount = 0;
      var invalidCount = 0;
      for (var i = 0; i < 1000; i++) {
        final length = rng.nextInt(80) + 1;
        final input = Uint8List(length);
        for (var j = 0; j < length; j++) {
          input[j] = rng.nextInt(256);
        }
        try {
          final out = SmartAccountUtils.normalizeSignature(input);
          expect(out.length, 64);
          validCount++;
        } on SmartAccountInvalidInput {
          invalidCount++;
        } catch (e) {
          fail('Unexpected error type: $e');
        }
      }
      expect(validCount + invalidCount, 1000);
    });

    test('testNormalizeSignature_alreadyLowS', () {
      final r = BigInt.from(0x42);
      final s = BigInt.from(0x100);
      final sig = SmartAccountUtils.normalizeSignature(
        _encodeDerSignature(r, s),
      );
      expect(sig.sublist(32), _bigIntToFixedBytes(s, 32));
    });

    test('testNormalizeSignature_highSToLowS', () {
      final r = BigInt.from(7);
      final s = _halfOrder + BigInt.one;
      final sig = SmartAccountUtils.normalizeSignature(
        _encodeDerSignature(r, s),
      );
      // Flipped to n - s.
      expect(sig.sublist(32), _bigIntToFixedBytes(_curveOrder - s, 32));
    });

    test('testNormalizeSignature_exactHalfOrder', () {
      final sig = SmartAccountUtils.normalizeSignature(
        _encodeDerSignature(BigInt.one, _halfOrder),
      );
      expect(sig.sublist(32), _bigIntToFixedBytes(_halfOrder, 32));
    });

    test('testNormalizeSignature_halfOrderPlusOne', () {
      final s = _halfOrder + BigInt.one;
      final sig = SmartAccountUtils.normalizeSignature(
        _encodeDerSignature(BigInt.one, s),
      );
      expect(sig.sublist(32), _bigIntToFixedBytes(_curveOrder - s, 32));
    });

    test('testNormalizeSignature_invalidHeader', () {
      final out = Uint8List.fromList([0x31, 6, 0x02, 1, 1, 0x02, 1, 1]);
      expect(
        () => SmartAccountUtils.normalizeSignature(out),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('testNormalizeSignature_missingRMarker', () {
      final out = Uint8List.fromList([0x30, 6, 0x99, 1, 1, 0x02, 1, 1]);
      expect(
        () => SmartAccountUtils.normalizeSignature(out),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('testNormalizeSignature_missingSMarker', () {
      final out = Uint8List.fromList([0x30, 6, 0x02, 1, 1, 0x99, 1, 1]);
      expect(
        () => SmartAccountUtils.normalizeSignature(out),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('testNormalizeSignature_truncated', () {
      final out = Uint8List.fromList([0x30, 4, 0x02, 5, 1]);
      expect(
        () => SmartAccountUtils.normalizeSignature(out),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });
  });

  group('extractPublicKeyFromRegistration', () {
    test('test_extract_strategy1_direct_cose_key', () {
      final pk = _generatorPubkey();
      final out = SmartAccountUtils.extractPublicKeyFromRegistration(
        publicKey: pk,
      );
      expect(out, pk);
    });

    test('test_extract_returns_65_byte_uncompressed_with_0x04_prefix', () {
      final pk = _generatorPubkey();
      final out = SmartAccountUtils.extractPublicKeyFromRegistration(
        publicKey: pk,
      );
      expect(out.length, 65);
      expect(out[0], 0x04);
    });

    test('test_extract_compressed_key_rejected', () {
      final pk = Uint8List(33);
      pk[0] = 0x02;
      expect(
        () => SmartAccountUtils.extractPublicKeyFromRegistration(publicKey: pk),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
      pk[0] = 0x03;
      expect(
        () => SmartAccountUtils.extractPublicKeyFromRegistration(publicKey: pk),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('test_extract_off_curve_point_rejected', () {
      final pk = Uint8List(65);
      pk[0] = 0x04;
      // Set X = 1 and Y = 1 -- not on curve.
      pk[32] = 1;
      pk[64] = 1;
      expect(
        () => SmartAccountUtils.extractPublicKeyFromRegistration(publicKey: pk),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('test_extract_strategy_fallback_order_strategy1_first', () {
      final pk = _generatorPubkey();
      final attest = Uint8List.fromList([
        0xFF, 0xFF, 0xFF, // junk
      ]);
      final out = SmartAccountUtils.extractPublicKeyFromRegistration(
        publicKey: pk,
        attestationObject: attest,
      );
      expect(out, pk);
    });

    test('test_extract_cose_key_missing_rejected', () {
      // Provide attestation object that lacks the COSE prefix.
      final attest = Uint8List.fromList(List<int>.generate(200, (i) => i));
      expect(
        () => SmartAccountUtils.extractPublicKeyFromRegistration(
          attestationObject: attest,
        ),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('test_extract_attestation_object_parse_failure_rejected', () {
      final attest = Uint8List(50);
      expect(
        () => SmartAccountUtils.extractPublicKeyFromRegistration(
          attestationObject: attest,
        ),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
      // A map whose one key is the text string of the byte FF, not UTF-8.
      expect(
        () => SmartAccountUtils.extractPublicKeyFromRegistration(
          attestationObject: Uint8List.fromList([0xA1, 0x61, 0xFF, 0x40]),
        ),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('extractPublicKey_attestationObjectCoseKey', () {
      final pkx = _bigIntToFixedBytes(_gx, 32);
      final pky = _bigIntToFixedBytes(_gy, 32);
      final out = SmartAccountUtils.extractPublicKeyFromRegistration(
        attestationObject: _attestationObject(_authData(_coseKey(pkx, pky))),
      );
      expect(out, _generatorPubkey());
    });

    test('extractPublicKey_attestationBytesWithoutCborStructureRejected', () {
      // A COSE key pattern inside bytes that are no CBOR attestation map.
      final pkx = _bigIntToFixedBytes(_gx, 32);
      final pky = _bigIntToFixedBytes(_gy, 32);
      final attest = Uint8List.fromList([0x99, 0x88, ..._coseKey(pkx, pky)]);
      expect(
        () => SmartAccountUtils.extractPublicKeyFromRegistration(
          attestationObject: attest,
        ),
        throwsA(
          isA<SmartAccountInvalidInput>().having(
            (e) => e.message,
            'message',
            contains('holds no authenticator data'),
          ),
        ),
      );
    });

    test('extractPublicKey_p256SpkiAccepted', () {
      final spki = Uint8List.fromList([
        ..._p256SpkiHeader,
        ..._generatorPubkey(),
      ]);
      expect(spki.length, 91);
      expect(
        SmartAccountUtils.extractPublicKeyFromRegistration(publicKey: spki),
        _generatorPubkey(),
      );
    });

    test('extractPublicKey_spkiOfAnotherCurveRejected', () {
      // secp256k1 (OID 1.3.132.0.10) SPKI with a 65-byte point.
      final spki = Uint8List.fromList([
        ...Util.hexToBytes('3056301006072a8648ce3d020106052b8104000a034200'),
        ..._generatorPubkey(),
      ]);
      expect(
        () =>
            SmartAccountUtils.extractPublicKeyFromRegistration(publicKey: spki),
        throwsA(
          isA<SmartAccountInvalidInput>().having(
            (e) => e.message,
            'message',
            contains('nor a P-256 SubjectPublicKeyInfo'),
          ),
        ),
      );
    });

    test('extractPublicKey_keyLengthAndPrefixBoundaries', () {
      final pk = _generatorPubkey();
      // 66 bytes: one byte before a valid point is not cut off.
      final longKey = Uint8List.fromList([0x00, ...pk]);
      // 65 bytes with the compressed prefix 0x02.
      final wrongPrefix = Uint8List.fromList(pk)..[0] = 0x02;
      for (final (key, reason) in [
        (longKey, 'A key of 66 bytes'),
        (wrongPrefix, 'Expected the uncompressed point prefix 0x04, got 0x02'),
      ]) {
        expect(
          () => SmartAccountUtils.extractPublicKeyFromRegistration(
            publicKey: key,
          ),
          throwsA(
            isA<SmartAccountInvalidInput>().having(
              (e) => e.message,
              'message',
              contains(reason),
            ),
          ),
        );
      }
    });

    test('extractPublicKey_givenPublicKeyDecidesOverAttestation', () {
      final offCurve = Uint8List(65)..[0] = 0x04;
      offCurve[32] = 1;
      offCurve[64] = 1;
      final pkx = _bigIntToFixedBytes(_gx, 32);
      final pky = _bigIntToFixedBytes(_gy, 32);
      expect(
        () => SmartAccountUtils.extractPublicKeyFromRegistration(
          publicKey: offCurve,
          attestationObject: _attestationObject(_authData(_coseKey(pkx, pky))),
        ),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('test_extract_strategy2_from_authenticator_data', () {
      final pkx = _bigIntToFixedBytes(_gx, 32);
      final pky = _bigIntToFixedBytes(_gy, 32);
      final credentialId = Uint8List.fromList([1, 2, 3, 4]);
      final builder = <int>[
        ...List<int>.filled(32, 0xAA), // rpIdHash
        0x40, // flags with AT bit (0x40)
        0, 0, 0, 0, // sign count
        ...List<int>.filled(16, 0xBB), // aaguid
        0, credentialId.length, // credentialIdLen big-endian
        ...credentialId,
        0xA5, 0x01, 0x02, 0x03, 0x26, 0x20, 0x01, 0x21, 0x58, 0x20,
        ...pkx,
        0x22, 0x58, 0x20,
        ...pky,
      ];
      final out = SmartAccountUtils.extractPublicKeyFromRegistration(
        authenticatorData: Uint8List.fromList(builder),
      );
      expect(out.length, 65);
      expect(out[0], 0x04);
    });

    test('extractPublicKey_noParametersThrows', () {
      expect(
        () => SmartAccountUtils.extractPublicKeyFromRegistration(),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('extractPublicKey_emptyPublicKeyFallsThrough', () {
      // Empty publicKey -> falls through; with no other source -> throws.
      expect(
        () => SmartAccountUtils.extractPublicKeyFromRegistration(
          publicKey: Uint8List(0),
        ),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('extractPublicKey_directKeyOffCurveThrows', () {
      final pk = Uint8List(65);
      pk[0] = 0x04;
      // Coordinates contain non-zero garbage that is not on curve.
      pk[20] = 0xFF;
      pk[60] = 0xFF;
      expect(
        () => SmartAccountUtils.extractPublicKeyFromRegistration(publicKey: pk),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('extractPublicKey_directKeyZeroCoordinatesThrows', () {
      final pk = Uint8List(65);
      pk[0] = 0x04;
      // X = 0, Y = 0 -> point at infinity, must be rejected.
      expect(
        () => SmartAccountUtils.extractPublicKeyFromRegistration(publicKey: pk),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('extractPublicKey_directKeyCoordinatesExceedFieldPrime', () {
      final pk = Uint8List(65);
      pk[0] = 0x04;
      // Set coordinates to all-0xFF (greater than the field prime).
      for (var i = 1; i < 65; i++) {
        pk[i] = 0xFF;
      }
      expect(
        () => SmartAccountUtils.extractPublicKeyFromRegistration(publicKey: pk),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('extractPublicKey_nonKeyDataFallsThroughToError', () {
      final pk = Uint8List(20);
      pk[0] = 0x99; // not 0x04, 0x02, or 0x03 -> falls through
      expect(
        () => SmartAccountUtils.extractPublicKeyFromRegistration(publicKey: pk),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });
  });

  group('extractPublicKeyFromAuthenticatorData', () {
    test('testExtractPublicKeyFromAuthenticatorData_tooShort', () {
      expect(
        () => SmartAccountUtils.extractPublicKeyFromAuthenticatorData(
          Uint8List(10),
        ),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('testExtractPublicKeyFromAuthenticatorData_noATFlag', () {
      final data = Uint8List(200);
      // flags byte at index 32 is 0 -> AT not set.
      expect(
        () => SmartAccountUtils.extractPublicKeyFromAuthenticatorData(data),
        throwsA(
          isA<SmartAccountInvalidInput>().having(
            (e) => e.message,
            'message',
            contains('no attested credential data'),
          ),
        ),
      );
    });

    test('testExtractPublicKeyFromAuthenticatorData_truncatedCOSEKey', () {
      final builder = <int>[
        ...List<int>.filled(32, 0xAA),
        0x40,
        0, 0, 0, 0,
        ...List<int>.filled(16, 0xBB),
        0, 0, // credentialIdLen = 0
        // No COSE key follows.
      ];
      expect(
        () => SmartAccountUtils.extractPublicKeyFromAuthenticatorData(
          Uint8List.fromList(builder),
        ),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('testExtractPublicKeyFromAuthenticatorData_wrongCosePrefixThrows', () {
      final pkx = _bigIntToFixedBytes(_gx, 32);
      final pky = _bigIntToFixedBytes(_gy, 32);
      final builder = <int>[
        ...List<int>.filled(32, 0xAA),
        0x40,
        0, 0, 0, 0,
        ...List<int>.filled(16, 0xBB),
        0, 0,
        // Wrong COSE prefix - first byte 0xFF.
        0xFF, 0x01, 0x02, 0x03, 0x26, 0x20, 0x01, 0x21, 0x58, 0x20,
        ...pkx,
        0x22, 0x58, 0x20,
        ...pky,
      ];
      expect(
        () => SmartAccountUtils.extractPublicKeyFromAuthenticatorData(
          Uint8List.fromList(builder),
        ),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('testExtractPublicKeyFromAuthenticatorData_truncatedAfterXThrows', () {
      final pkx = _bigIntToFixedBytes(_gx, 32);
      final builder = <int>[
        ...List<int>.filled(32, 0xAA),
        0x40,
        0, 0, 0, 0,
        ...List<int>.filled(16, 0xBB),
        0, 0,
        0xA5, 0x01, 0x02, 0x03, 0x26, 0x20, 0x01, 0x21, 0x58, 0x20,
        ...pkx,
        // Truncated -- no Y data.
      ];
      expect(
        () => SmartAccountUtils.extractPublicKeyFromAuthenticatorData(
          Uint8List.fromList(builder),
        ),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('testExtractPublicKeyFromAuthenticatorData_wrongYMarkerThrows', () {
      final pkx = _bigIntToFixedBytes(_gx, 32);
      final pky = _bigIntToFixedBytes(_gy, 32);
      final builder = <int>[
        ...List<int>.filled(32, 0xAA),
        0x40,
        0, 0, 0, 0,
        ...List<int>.filled(16, 0xBB),
        0, 0,
        0xA5, 0x01, 0x02, 0x03, 0x26, 0x20, 0x01, 0x21, 0x58, 0x20,
        ...pkx,
        0x99, 0x99, 0x99, // wrong Y marker
        ...pky,
      ];
      expect(
        () => SmartAccountUtils.extractPublicKeyFromAuthenticatorData(
          Uint8List.fromList(builder),
        ),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('extractPublicKeyFromAuthData_offCurveCoordinatesThrow', () {
      final builder = <int>[
        ...List<int>.filled(32, 0xAA),
        0x40,
        0, 0, 0, 0,
        ...List<int>.filled(16, 0xBB),
        0, 0,
        0xA5, 0x01, 0x02, 0x03, 0x26, 0x20, 0x01, 0x21, 0x58, 0x20,
        ...List<int>.filled(32, 0x42), // off-curve X
        0x22, 0x58, 0x20,
        ...List<int>.filled(32, 0x42), // off-curve Y
      ];
      expect(
        () => SmartAccountUtils.extractPublicKeyFromAuthenticatorData(
          Uint8List.fromList(builder),
        ),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('testExtractPublicKeyFromAuthenticatorData_longCredentialId', () {
      final pkx = _bigIntToFixedBytes(_gx, 32);
      final pky = _bigIntToFixedBytes(_gy, 32);
      final credId = List<int>.filled(255, 0xCC);
      final builder = <int>[
        ...List<int>.filled(32, 0xAA),
        0x40,
        0,
        0,
        0,
        0,
        ...List<int>.filled(16, 0xBB),
        0,
        credId.length,
        ...credId,
        0xA5,
        0x01,
        0x02,
        0x03,
        0x26,
        0x20,
        0x01,
        0x21,
        0x58,
        0x20,
        ...pkx,
        0x22,
        0x58,
        0x20,
        ...pky,
      ];
      final out = SmartAccountUtils.extractPublicKeyFromAuthenticatorData(
        Uint8List.fromList(builder),
      );
      expect(out, _generatorPubkey());
    });

    test('testExtractPublicKeyFromAuthenticatorData_bigEndianCredIdLength', () {
      final pkx = _bigIntToFixedBytes(_gx, 32);
      final pky = _bigIntToFixedBytes(_gy, 32);
      final credId = List<int>.filled(258, 0xCD);
      // 258 = 0x0102 -> high byte 0x01, low byte 0x02.
      final builder = <int>[
        ...List<int>.filled(32, 0xAA),
        0x40,
        0,
        0,
        0,
        0,
        ...List<int>.filled(16, 0xBB),
        0x01,
        0x02,
        ...credId,
        0xA5,
        0x01,
        0x02,
        0x03,
        0x26,
        0x20,
        0x01,
        0x21,
        0x58,
        0x20,
        ...pkx,
        0x22,
        0x58,
        0x20,
        ...pky,
      ];
      final out = SmartAccountUtils.extractPublicKeyFromAuthenticatorData(
        Uint8List.fromList(builder),
      );
      expect(out, _generatorPubkey());
    });
  });

  group('on-curve validation', () {
    test('testOnCurveValidation_generatorPointAccepted', () {
      final pk = _generatorPubkey();
      expect(
        SmartAccountUtils.extractPublicKeyFromRegistration(publicKey: pk),
        pk,
      );
    });

    test('testOnCurveValidation_offCurvePointRejected_authData', () {
      final builder = <int>[
        ...List<int>.filled(32, 0xAA),
        0x40,
        0,
        0,
        0,
        0,
        ...List<int>.filled(16, 0xBB),
        0,
        0,
        0xA5,
        0x01,
        0x02,
        0x03,
        0x26,
        0x20,
        0x01,
        0x21,
        0x58,
        0x20,
        ...List<int>.filled(32, 0x42),
        0x22,
        0x58,
        0x20,
        ...List<int>.filled(32, 0x42),
      ];
      expect(
        () => SmartAccountUtils.extractPublicKeyFromAuthenticatorData(
          Uint8List.fromList(builder),
        ),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('testOnCurveValidation_offCurvePointRejected_attestationObject', () {
      final offCurve = List<int>.filled(32, 0x42);
      expect(
        () => SmartAccountUtils.extractPublicKeyFromRegistration(
          attestationObject: _attestationObject(
            _authData(_coseKey(offCurve, offCurve)),
          ),
        ),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('requireUncompressedPublicKey_checksLengthPrefixAndCurve', () {
      SmartAccountUtils.requireUncompressedPublicKey(_generatorPubkey());
      final offCurve = Uint8List(65)..[0] = 0x04;
      offCurve[32] = 1;
      offCurve[64] = 1;
      for (final (key, reason) in [
        (Uint8List(64), 'Expected 65 bytes, got 64'),
        (
          Uint8List.fromList([0x00, ..._generatorPubkey()]),
          'Expected 65 bytes, got 66',
        ),
        (
          Uint8List.fromList(_generatorPubkey())..[0] = 0x03,
          'Expected the uncompressed point prefix 0x04, got 0x03',
        ),
        (offCurve, 'not on the P-256 curve'),
      ]) {
        expect(
          () => SmartAccountUtils.requireUncompressedPublicKey(key),
          throwsA(
            isA<SmartAccountInvalidInput>().having(
              (e) => e.message,
              'message',
              contains(reason),
            ),
          ),
        );
      }
    });

    test('testOnCurveValidation_zeroXRejected', () {
      final pk = Uint8List(65);
      pk[0] = 0x04;
      pk.setRange(33, 65, _bigIntToFixedBytes(_gy, 32));
      expect(
        () => SmartAccountUtils.extractPublicKeyFromRegistration(publicKey: pk),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('testOnCurveValidation_zeroYRejected', () {
      final pk = Uint8List(65);
      pk[0] = 0x04;
      pk.setRange(1, 33, _bigIntToFixedBytes(_gx, 32));
      expect(
        () => SmartAccountUtils.extractPublicKeyFromRegistration(publicKey: pk),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('testOnCurveValidation_xExceedsFieldPrimeRejected', () {
      final pk = Uint8List(65);
      pk[0] = 0x04;
      // X = all 0xFF -- exceeds field prime.
      for (var i = 1; i < 33; i++) {
        pk[i] = 0xFF;
      }
      pk.setRange(33, 65, _bigIntToFixedBytes(_gy, 32));
      expect(
        () => SmartAccountUtils.extractPublicKeyFromRegistration(publicKey: pk),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });

    test('testOnCurveValidation_yExceedsFieldPrimeRejected', () {
      final pk = Uint8List(65);
      pk[0] = 0x04;
      pk.setRange(1, 33, _bigIntToFixedBytes(_gx, 32));
      for (var i = 33; i < 65; i++) {
        pk[i] = 0xFF;
      }
      expect(
        () => SmartAccountUtils.extractPublicKeyFromRegistration(publicKey: pk),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    });
  });

  group('getContractSalt', () {
    test('getContractSalt_deterministicForSameInput', () {
      final cred = Uint8List.fromList([1, 2, 3, 4]);
      final s1 = SmartAccountUtils.getContractSalt(cred);
      final s2 = SmartAccountUtils.getContractSalt(cred);
      expect(s1, s2);
      expect(s1.length, 32);
    });

    test('getContractSalt_differentInputsDifferentSalts', () {
      final s1 = SmartAccountUtils.getContractSalt(Uint8List.fromList([1]));
      final s2 = SmartAccountUtils.getContractSalt(Uint8List.fromList([2]));
      expect(s1, isNot(s2));
    });

    test('getContractSalt_emptyInput', () {
      final s1 = SmartAccountUtils.getContractSalt(Uint8List(0));
      expect(s1.length, 32);
    });
  });

  group('deriveContractAddress', () {
    test('deriveContractAddress_returnsValidCAddress', () {
      final addr = SmartAccountUtils.deriveContractAddress(
        credentialId: Uint8List.fromList([1]),
        deployerPublicKey:
            'GDUKMGUGDZQK6YHYA5Z6AY2G4XDSZPSZ3SW5UN3ARVMO6QSRDWP5YLEX',
        networkPassphrase: 'Test SDF Network ; September 2015',
      );
      expect(StrKey.isValidContractId(addr), isTrue);
    });

    test('deriveContractAddress_deterministic', () {
      const deployer =
          'GDUKMGUGDZQK6YHYA5Z6AY2G4XDSZPSZ3SW5UN3ARVMO6QSRDWP5YLEX';
      final a1 = SmartAccountUtils.deriveContractAddress(
        credentialId: Uint8List.fromList([1]),
        deployerPublicKey: deployer,
        networkPassphrase: 'Test SDF Network ; September 2015',
      );
      final a2 = SmartAccountUtils.deriveContractAddress(
        credentialId: Uint8List.fromList([1]),
        deployerPublicKey: deployer,
        networkPassphrase: 'Test SDF Network ; September 2015',
      );
      expect(a1, a2);
    });

    test('deriveContractAddress_differentCredentialIdsDifferentAddresses', () {
      const deployer =
          'GDUKMGUGDZQK6YHYA5Z6AY2G4XDSZPSZ3SW5UN3ARVMO6QSRDWP5YLEX';
      final a1 = SmartAccountUtils.deriveContractAddress(
        credentialId: Uint8List.fromList([1]),
        deployerPublicKey: deployer,
        networkPassphrase: 'Test SDF Network ; September 2015',
      );
      final a2 = SmartAccountUtils.deriveContractAddress(
        credentialId: Uint8List.fromList([2]),
        deployerPublicKey: deployer,
        networkPassphrase: 'Test SDF Network ; September 2015',
      );
      expect(a1, isNot(a2));
    });

    test('deriveContractAddress_differentNetworksDifferentAddresses', () {
      const deployer =
          'GDUKMGUGDZQK6YHYA5Z6AY2G4XDSZPSZ3SW5UN3ARVMO6QSRDWP5YLEX';
      final a1 = SmartAccountUtils.deriveContractAddress(
        credentialId: Uint8List.fromList([1]),
        deployerPublicKey: deployer,
        networkPassphrase: 'Test SDF Network ; September 2015',
      );
      final a2 = SmartAccountUtils.deriveContractAddress(
        credentialId: Uint8List.fromList([1]),
        deployerPublicKey: deployer,
        networkPassphrase: 'Public Global Stellar Network ; September 2015',
      );
      expect(a1, isNot(a2));
    });

    test('deriveContractAddress_invalidDeployerKeyThrows', () {
      final input = KeyPair.random().secretSeed;

      Object? failure;
      try {
        SmartAccountUtils.deriveContractAddress(
          credentialId: Uint8List.fromList([1]),
          deployerPublicKey: input,
          networkPassphrase: Network.TESTNET.networkPassphrase,
        );
      } catch (e) {
        failure = e;
      }
      expect(failure.runtimeType == SmartAccountInvalidAddress, isTrue);
      final error = failure as SmartAccountInvalidAddress;
      expect(error.message.contains(input), isFalse);
      expect(error.message.contains('a secret seed (S...)'), isTrue);
    });
  });
}

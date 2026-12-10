// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:meta/meta.dart';

import '../../soroban/contract_address_guard.dart';
import '../../key_pair.dart';
import '../../xdr/xdr.dart';
import 'smart_account_constants.dart';
import 'smart_account_errors.dart';
import 'web_authn_cbor_parser.dart';

/// Cryptographic helpers for smart-account operations.
///
/// Provides utilities for WebAuthn signature processing, public-key
/// extraction, and contract-address derivation. All members operate on
/// raw byte material and do not depend on any platform-specific WebAuthn
/// API.
///
/// For general-purpose helpers (hex, stroops, constant-time comparison) see
/// [Util]; this class focuses on cryptographic and WebAuthn-specific
/// operations.
///
/// All entry points are pure static functions over their arguments; safe to
/// call concurrently from any isolate.
abstract class SmartAccountUtils {
  SmartAccountUtils._();

  // Signature normalisation

  /// Parses a DER-encoded secp256r1 signature and returns its `(r, s)`
  /// components as [BigInt] values.
  ///
  /// DER format:
  /// `0x30 [total_len] 0x02 [r_len] [r_bytes] 0x02 [s_len] [s_bytes]`, with
  /// short-form lengths that span the input exactly. Each integer is
  /// non-negative and minimally encoded: a leading `0x00` byte only in front
  /// of a byte with the high bit set. `r` and `s` lie in `[1, n)`, where `n`
  /// is the curve order.
  ///
  /// Throws [SmartAccountInvalidInput] when the DER structure is malformed or the
  /// `r`/`s` values violate these constraints.
  @internal
  static List<BigInt> parseDerSignature(Uint8List derSignature) {
    if (derSignature.length < 8 || derSignature[0] != 0x30) {
      throw SmartAccountValidationException.invalidInput(
        'derSignature',
        'Invalid DER signature format',
      );
    }

    final totalLength = derSignature[1];
    if (2 + totalLength != derSignature.length) {
      throw SmartAccountValidationException.invalidInput(
        'derSignature',
        'Invalid DER signature format: declared length does not match '
            'actual size',
      );
    }

    final r = _readDerInteger(derSignature, 2, 'r');
    final s = _readDerInteger(derSignature, r.end, 's');
    if (s.end != derSignature.length) {
      throw SmartAccountValidationException.invalidInput(
        'derSignature',
        'Invalid DER signature format: trailing bytes after s component',
      );
    }
    return <BigInt>[r.value, s.value];
  }

  /// Reads the DER INTEGER named [component] at [offset] of [der] and returns
  /// its value and the offset after it.
  static ({BigInt value, int end}) _readDerInteger(
    Uint8List der,
    int offset,
    String component,
  ) {
    if (offset + 1 >= der.length || der[offset] != 0x02) {
      throw SmartAccountValidationException.invalidInput(
        'derSignature',
        'Invalid DER signature format: missing $component component marker',
      );
    }
    final length = der[offset + 1];
    final start = offset + 2;
    // 33 bytes: 32 value bytes behind the zero byte that keeps the sign
    // positive.
    if (length == 0 || length > 33 || start + length > der.length) {
      throw SmartAccountValidationException.invalidInput(
        'derSignature',
        'Invalid DER signature format: $component length $length is out of '
            'range or truncated',
      );
    }
    final bytes = Uint8List.sublistView(der, start, start + length);
    if (bytes[0] & 0x80 != 0) {
      throw SmartAccountValidationException.invalidInput(
        'derSignature',
        'Invalid DER signature: $component component is negative',
      );
    }
    if (bytes.length > 1 && bytes[0] == 0x00 && bytes[1] & 0x80 == 0) {
      throw SmartAccountValidationException.invalidInput(
        'derSignature',
        'Invalid DER signature: $component component has a non-minimal '
            'leading zero byte',
      );
    }
    final value = _bytesToUnsignedBigInteger(bytes);
    if (value == BigInt.zero || value >= _curveOrder) {
      throw SmartAccountValidationException.invalidInput(
        'derSignature',
        'Invalid DER signature: $component component is outside [1, n) of '
            'the curve order',
      );
    }
    return (value: value, end: start + length);
  }

  /// Normalises a DER-encoded secp256r1 signature to compact format with
  /// low-S normalisation.
  ///
  /// Steps:
  ///
  /// 1. Parse the DER format via [parseDerSignature].
  /// 2. Normalise `s` to its low-S form (`s = n - s`) when `s > n/2`.
  /// 3. Pad both `r` and `s` to exactly 32 bytes.
  /// 4. Return concatenated `r || s` (64 bytes total).
  ///
  /// Low-S normalisation ensures that signatures with `s` values greater
  /// than half the curve order are converted to their complement, which
  /// the Stellar/Soroban verifier requires.
  ///
  /// Throws [SmartAccountInvalidInput] when the DER format is invalid.
  static Uint8List normalizeSignature(Uint8List derSignature) {
    final parts = parseDerSignature(derSignature);
    final rBigInt = parts[0];
    var sBigInt = parts[1];

    if (sBigInt > _halfCurveOrder) {
      sBigInt = _curveOrder - sBigInt;
    }

    final rPadded = _bigIntegerToUnsignedBytes(rBigInt, 32);
    final sPadded = _bigIntegerToUnsignedBytes(sBigInt, 32);

    final result = Uint8List(64);
    result.setRange(0, 32, rPadded);
    result.setRange(32, 64, sPadded);
    return result;
  }

  // Public key extraction

  /// Extracts the secp256r1 public key from a WebAuthn registration
  /// response and validates it.
  ///
  /// When [publicKey] is non-empty it decides alone: it is either a 65-byte
  /// uncompressed point (`0x04 || X || Y`) or a DER SubjectPublicKeyInfo of
  /// a P-256 key, which `getPublicKey()` of the WebAuthn API returns.
  /// Otherwise the COSE key of the attested credential data is parsed, from
  /// [authenticatorData] or from the `authData` entry of
  /// [attestationObject]. Every key is checked to lie on the P-256 curve.
  ///
  /// Throws [SmartAccountInvalidInput] when the key has another format or
  /// curve, a compressed point included, when it is not on the curve, or
  /// when no source is provided.
  static Uint8List extractPublicKeyFromRegistration({
    Uint8List? publicKey,
    Uint8List? authenticatorData,
    Uint8List? attestationObject,
  }) {
    if (publicKey != null && publicKey.isNotEmpty) {
      return _parseRegistrationPublicKey(publicKey);
    }
    if (authenticatorData != null) {
      return extractPublicKeyFromAuthenticatorData(authenticatorData);
    }
    if (attestationObject != null) {
      final authData =
          WebAuthnCborParser.extractAuthenticatorDataFromAttestation(
            attestationObject,
          );
      if (authData == null) {
        throw SmartAccountValidationException.invalidInput(
          'attestationObject',
          'The attestation object holds no authenticator data',
        );
      }
      return extractPublicKeyFromAuthenticatorData(authData);
    }
    throw SmartAccountValidationException.invalidInput(
      'registration',
      'Could not extract public key from attestation response: no '
          'publicKey, authenticatorData, or attestationObject provided',
    );
  }

  static Uint8List _parseRegistrationPublicKey(Uint8List publicKey) {
    if (publicKey.length == SmartAccountConstants.secp256r1PublicKeySize) {
      requireUncompressedPublicKey(publicKey);
      return Uint8List.fromList(publicKey);
    }
    final spkiKey = WebAuthnCborParser.extractPublicKeyFromSpki(publicKey);
    if (spkiKey != null) {
      requireUncompressedPublicKey(spkiKey);
      return spkiKey;
    }
    if (publicKey[0] == 0x02 || publicKey[0] == 0x03) {
      final prefixHex = publicKey[0].toRadixString(16).padLeft(2, '0');
      throw SmartAccountValidationException.invalidInput(
        'publicKey',
        'Compressed secp256r1 key format (prefix 0x$prefixHex) is not '
            'supported; the platform must provide an uncompressed key '
            '(0x04 prefix)',
      );
    }
    throw SmartAccountValidationException.invalidInput(
      'publicKey',
      'A key of ${publicKey.length} bytes is neither a '
          '${SmartAccountConstants.secp256r1PublicKeySize}-byte uncompressed '
          'secp256r1 point nor a P-256 SubjectPublicKeyInfo',
    );
  }

  /// Checks that [publicKey] is an uncompressed secp256r1 point
  /// (`0x04 || X || Y`, 65 bytes) on the P-256 curve.
  ///
  /// Throws [SmartAccountInvalidInput] naming [field] otherwise.
  @internal
  static void requireUncompressedPublicKey(
    Uint8List publicKey, {
    String field = 'publicKey',
  }) {
    if (publicKey.length != SmartAccountConstants.secp256r1PublicKeySize) {
      throw SmartAccountValidationException.invalidInput(
        field,
        'Expected ${SmartAccountConstants.secp256r1PublicKeySize} bytes, '
        'got ${publicKey.length}',
      );
    }
    if (publicKey[0] != SmartAccountConstants.uncompressedPubkeyPrefix) {
      final prefixHex = publicKey[0].toRadixString(16).padLeft(2, '0');
      throw SmartAccountValidationException.invalidInput(
        field,
        'Expected the uncompressed point prefix 0x04, got 0x$prefixHex',
      );
    }
    _validatePointOnCurve(
      Uint8List.sublistView(publicKey, 1, 33),
      Uint8List.sublistView(publicKey, 33, 65),
      field,
    );
  }

  /// Extracts the secp256r1 public key from the attested credential data of
  /// WebAuthn authenticator data.
  ///
  /// The authenticator data layout is:
  ///
  /// ```text
  /// [0..31]   rpIdHash          (32 bytes)
  /// [32]      flags             (1 byte)
  /// [33..36]  signCount         (4 bytes, big-endian)
  /// [37..52]  aaguid            (16 bytes) -- if AT flag set
  /// [53..54]  credentialIdLen   (2 bytes, big-endian) -- if AT flag set
  /// [55..55+N-1] credentialId   (N bytes) -- if AT flag set
  /// [55+N..]  COSE public key   (CBOR map) -- if AT flag set
  /// ```
  ///
  /// The COSE key is read as a CBOR map; its `-2` and `-3` entries hold the
  /// 32-byte `X` and `Y` coordinates.
  ///
  /// Throws [SmartAccountInvalidInput] when the `AT` flag is not set, when
  /// the data is too short, when the COSE key holds no 32-byte coordinates,
  /// or when the point is not on the secp256r1 curve.
  @internal
  static Uint8List extractPublicKeyFromAuthenticatorData(
    Uint8List authenticatorData,
  ) {
    const headerSize = WebAuthnCborParser.attestedCredDataHeaderSize;
    // 0x40 is the AT flag: attested credential data follows the header.
    if (authenticatorData.length < headerSize ||
        authenticatorData[WebAuthnCborParser.flagsOffset] & 0x40 == 0) {
      throw SmartAccountValidationException.invalidInput(
        'authenticatorData',
        'The authenticator data holds no attested credential data',
      );
    }
    final credentialIdLength =
        (authenticatorData[headerSize - 2] << 8) |
        authenticatorData[headerSize - 1];
    final coseKeyStart = headerSize + credentialIdLength;
    final key = coseKeyStart < authenticatorData.length
        ? WebAuthnCborParser.extractPublicKeyFromCoseKey(
            Uint8List.sublistView(authenticatorData, coseKeyStart),
          )
        : null;
    if (key == null) {
      throw SmartAccountValidationException.invalidInput(
        'authenticatorData',
        'COSE key structure is invalid: could not extract secp256r1 '
            'coordinates from authenticator data',
      );
    }
    requireUncompressedPublicKey(key, field: 'authenticatorData');
    return key;
  }

  // Contract salt and address derivation

  /// Computes the contract salt from a WebAuthn credential ID.
  ///
  /// The salt is used during contract-address derivation so that each
  /// credential ID maps to a unique smart-account contract address. The
  /// salt is the SHA-256 hash of the credential ID.
  static Uint8List getContractSalt(Uint8List credentialId) {
    return Uint8List.fromList(crypto.sha256.convert(credentialId).bytes);
  }

  /// Derives the smart-account contract address from a credential ID and
  /// deployer.
  ///
  /// Computes the deterministic contract address that will be created
  /// when deploying a smart-account contract with the given credential ID
  /// from the specified deployer account on the specified network. The
  /// algorithm is:
  ///
  /// ```text
  /// salt = SHA-256(credentialId)
  /// deployerAddress = SCAddress::Account(deployerPublicKey)
  /// networkId = SHA-256(networkPassphrase as UTF-8)
  /// preimage = HashIDPreimage::ContractID {
  ///   networkId,
  ///   contractIDPreimage: ContractIDPreimage::FromAddress {
  ///     address: deployerAddress,
  ///     salt: Uint256(salt),
  ///   }
  /// }
  /// contractIdBytes = SHA-256(XDR_encode(preimage))
  /// contractId = StrKey.encodeContractId(contractIdBytes)
  /// ```
  ///
  /// Throws [SmartAccountInvalidAddress] when [deployerPublicKey] is invalid,
  /// [SmartAccountInvalidInput] when contract-ID encoding fails, and
  /// [SmartAccountTransactionSigningFailed] when XDR encoding fails.
  static String deriveContractAddress({
    required Uint8List credentialId,
    required String deployerPublicKey,
    required String networkPassphrase,
  }) {
    final contractSalt = getContractSalt(credentialId);

    XdrSCAddress deployerAddress;
    try {
      // KeyPair.fromAccountId validates the strkey form for us; reuse
      // it so smart-account derivation matches the rest of the SDK.
      KeyPair.fromAccountId(deployerPublicKey);
      deployerAddress = XdrSCAddress.forAccountId(deployerPublicKey);
    } catch (e) {
      throw SmartAccountValidationException.invalidAddress(
        keyForMessage(deployerPublicKey),
        cause: e,
      );
    }

    final contractIdPreimage = XdrContractIDPreimage(
      XdrContractIDPreimageType.CONTRACT_ID_PREIMAGE_FROM_ADDRESS,
    );
    contractIdPreimage.fromAddress = XdrContractIDPreimageFromAddress(
      deployerAddress,
      XdrUint256(contractSalt),
    );
    return contractIdFromPreimage(contractIdPreimage, networkPassphrase);
  }

  /// Returns the address (C...) of the contract that [contractIdPreimage]
  /// creates on the network of [networkPassphrase].
  @internal
  static String contractIdFromPreimage(
    XdrContractIDPreimage contractIdPreimage,
    String networkPassphrase,
  ) {
    final networkIdBytes = Uint8List.fromList(
      crypto.sha256.convert(utf8.encode(networkPassphrase)).bytes,
    );

    final hashIdPreimageContractId = XdrHashIDPreimageContractID(
      XdrHash(networkIdBytes),
      contractIdPreimage,
    );

    final preimage = XdrHashIDPreimage(
      XdrEnvelopeType.ENVELOPE_TYPE_CONTRACT_ID,
    );
    preimage.contractID = hashIdPreimageContractId;

    Uint8List encodedPreimage;
    try {
      final stream = XdrDataOutputStream();
      XdrHashIDPreimage.encode(stream, preimage);
      encodedPreimage = Uint8List.fromList(stream.bytes);
    } catch (e) {
      throw SmartAccountTransactionException.signingFailed(
        'Failed to XDR encode contract ID preimage',
        cause: e,
      );
    }

    final contractIdBytes = Uint8List.fromList(
      crypto.sha256.convert(encodedPreimage).bytes,
    );

    try {
      return StrKey.encodeContractId(contractIdBytes);
    } catch (e) {
      throw SmartAccountValidationException.invalidInput(
        'contractId',
        'Failed to encode contract ID: $e',
        cause: e,
      );
    }
  }

  // Hash helpers

  /// Mixes the bytes of [data] into [seed] using a 31× polynomial accumulator
  /// and returns the resulting hash code value.
  ///
  /// Suitable for Dart `hashCode` implementations over `List<int>` / `Uint8List`
  /// fields; not for cryptographic purposes.
  ///
  /// Usage in a `hashCode` getter that accumulates multiple fields:
  /// ```dart
  /// @override
  /// int get hashCode => SmartAccountUtils.hashBytes(field1.hashCode, field2Bytes);
  /// ```
  @internal
  static int hashBytes(int seed, List<int> data) {
    var h = seed;
    for (final b in data) {
      h = 0x1fffffff & (31 * h + b);
    }
    return h;
  }

  /// Returns the first 8 characters of [address] for human-friendly log lines,
  /// or the full string when shorter.
  ///
  /// Used for contract address truncation in error messages where printing the
  /// full 56-character strkey would be noisy. The 8-character prefix is long
  /// enough to distinguish addresses in a typical log trace.
  @internal
  static String truncateForLog(String address) {
    const int prefixLength = 8;
    return address.length > prefixLength
        ? address.substring(0, prefixLength)
        : address;
  }

  // Private helpers and curve constants

  /// secp256r1 curve order `n`.
  static final BigInt _curveOrder = BigInt.parse(
    'ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551',
    radix: 16,
  );

  /// Half of the secp256r1 curve order `n / 2`, used for low-S
  /// normalisation.
  static final BigInt _halfCurveOrder = _curveOrder >> 1;

  /// secp256r1 field prime `p` (FIPS 186-4 / SEC 2).
  static final BigInt _curveP = BigInt.parse(
    'ffffffff00000001000000000000000000000000ffffffffffffffffffffffff',
    radix: 16,
  );

  /// secp256r1 curve coefficient `a = p - 3`.
  static final BigInt _curveA = BigInt.parse(
    'ffffffff00000001000000000000000000000000fffffffffffffffffffffffc',
    radix: 16,
  );

  /// secp256r1 curve coefficient `b`.
  static final BigInt _curveB = BigInt.parse(
    '5ac635d8aa3a93e7b3ebbd55769886bc651d06b0cc53b0f63bce3c3e27d2604b',
    radix: 16,
  );

  /// Validates that the point `(x, y)` lies on the secp256r1 curve.
  ///
  /// Verifies the short Weierstrass equation
  /// `y^2 ≡ x^3 + a·x + b (mod p)` and rejects coordinates with a zero
  /// component or coordinates outside the field prime. Throws
  /// [SmartAccountInvalidInput] naming [field].
  static void _validatePointOnCurve(Uint8List x, Uint8List y, String field) {
    final xBig = _bytesToUnsignedBigInteger(x);
    final yBig = _bytesToUnsignedBigInteger(y);

    if (xBig == BigInt.zero || yBig == BigInt.zero) {
      throw SmartAccountValidationException.invalidInput(
        field,
        'The secp256r1 coordinates contain a zero component; the point is '
        'not a valid curve point',
      );
    }

    if (xBig >= _curveP || yBig >= _curveP) {
      throw SmartAccountValidationException.invalidInput(
        field,
        'The secp256r1 coordinates exceed the field prime',
      );
    }

    final lhs = (yBig * yBig) % _curveP;
    final x3 = (xBig * xBig * xBig) % _curveP;
    final ax = (_curveA * xBig) % _curveP;
    final rhs = (x3 + ax + _curveB) % _curveP;

    if (lhs != rhs) {
      throw SmartAccountValidationException.invalidInput(
        field,
        'The secp256r1 public key coordinates are not on the P-256 curve',
      );
    }
  }

  /// Converts an unsigned big-endian byte array to a [BigInt].
  static BigInt _bytesToUnsignedBigInteger(Uint8List bytes) {
    var result = BigInt.zero;
    for (final b in bytes) {
      result = (result << 8) | BigInt.from(b & 0xFF);
    }
    return result;
  }

  /// Converts a non-negative [BigInt] to an unsigned big-endian byte array
  /// of length [byteCount], left-padded with zeros.
  ///
  /// Throws [ArgumentError] when [value] is negative or requires more than
  /// [byteCount] bytes.
  static Uint8List _bigIntegerToUnsignedBytes(BigInt value, int byteCount) {
    if (value < BigInt.zero) {
      throw ArgumentError.value(
        value,
        'value',
        'Cannot convert negative BigInt to unsigned bytes',
      );
    }

    var hex = value.toRadixString(16);
    if (hex.length.isOdd) hex = '0$hex';
    final bytes = Uint8List(hex.length ~/ 2);
    for (var i = 0; i < bytes.length; i++) {
      final c0 = _hexNibble(hex.codeUnitAt(i * 2));
      final c1 = _hexNibble(hex.codeUnitAt(i * 2 + 1));
      bytes[i] = (c0 << 4) | c1;
    }

    if (bytes.length == byteCount) return bytes;
    if (bytes.length < byteCount) {
      final padded = Uint8List(byteCount);
      padded.setRange(byteCount - bytes.length, byteCount, bytes);
      return padded;
    }
    throw ArgumentError.value(
      value,
      'value',
      'BigInteger value requires ${bytes.length} bytes, exceeds target '
          'size of $byteCount',
    );
  }

  /// Decodes a single ASCII hex digit; the input is always lowercase
  /// because [_bigIntegerToUnsignedBytes] uses [BigInt.toRadixString].
  static int _hexNibble(int codeUnit) {
    if (codeUnit >= 0x30 && codeUnit <= 0x39) return codeUnit - 0x30;
    if (codeUnit >= 0x61 && codeUnit <= 0x66) return codeUnit - 0x61 + 10;
    if (codeUnit >= 0x41 && codeUnit <= 0x46) return codeUnit - 0x41 + 10;
    return -1;
  }
}

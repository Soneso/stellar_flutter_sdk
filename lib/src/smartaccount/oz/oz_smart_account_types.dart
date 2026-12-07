// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:typed_data';

import '../../soroban/contract_address_guard.dart';
import '../../key_pair.dart';
import '../../soroban/soroban_auth.dart';
import '../../util.dart';
import '../../xdr/xdr.dart';
import '../core/smart_account_constants.dart';
import '../core/smart_account_errors.dart';
import '../core/smart_account_utils.dart';

/// Represents a signer that can authorise OpenZeppelin Smart Account
/// transactions.
///
/// OpenZeppelin Smart Account signers define who can authorise transactions
/// on a smart account. Two concrete forms exist:
///
/// - [OZDelegatedSigner]: a Soroban address using the built-in
///   `require_auth` verification mechanism.
/// - [OZExternalSigner]: a verifier contract plus public-key bytes that
///   delegate signature validation to a Soroban contract — used to support
///   non-native schemes such as WebAuthn (secp256r1) and Ed25519.
///
/// Example:
///
/// ```dart
/// // Create a delegated signer
/// final delegated = OZDelegatedSigner('GA7QYNF7SOWQ...');
///
/// // Create a WebAuthn signer
/// final webauthn = OZExternalSigner.webAuthn(
///   verifierAddress: 'CBCD...',
///   publicKey: publicKeyData,
///   credentialId: credentialIdData,
/// );
///
/// // Convert to on-chain representation
/// final scVal = delegated.toScVal();
/// ```
sealed class OZSmartAccountSigner {
  const OZSmartAccountSigner();

  /// Converts this signer to its `ScVal` representation for contract calls.
  ///
  /// Throws [SmartAccountValidationException] when the underlying address or key data
  /// cannot be encoded.
  XdrSCVal toScVal();

  /// Unique identifier for deduplication.
  ///
  /// The format depends on the concrete signer type:
  ///
  /// - delegated signers: `"delegated:<address>"`
  /// - external signers: `"external:<verifierAddress>:<keyDataHex>"`
  String get uniqueKey;
}

/// A delegated signer using a Soroban address with built-in `require_auth`
/// verification.
///
/// Delegated signers use the native Soroban authorization mechanism. The
/// OpenZeppelin Smart Account contract calls `require_auth_for_args()` on the
/// address to verify authorisation.
///
/// The type holds a Stellar account (G-address) or a contract (C-address),
/// so signers already on a wallet are read as stored. The kit adds only
/// G-addresses: `OZSignerManager.addDelegated`,
/// `OZContextRuleManager.addContextRule` and the signing pipelines refuse a
/// contract, the wallet itself and the shared default deployer, because a
/// contract delegate can let anyone authorize the account without a key
/// (GHSA-jpg9-m7w4-c7wc) and the default deployer's secret derives from a
/// public string.
///
/// Example:
///
/// ```dart
/// final account = OZDelegatedSigner('GA7QYNF7SOWQ...');
/// ```
final class OZDelegatedSigner extends OZSmartAccountSigner {
  /// Constructs a delegated signer for the given Stellar [address].
  ///
  /// The [address] must be either a valid Stellar account ID (G-address) or a
  /// valid contract ID (C-address). Throws an [SmartAccountInvalidAddress] exception
  /// otherwise.
  OZDelegatedSigner(this.address) {
    if (!StrKey.isValidStellarAccountId(address) &&
        !StrKey.isValidContractId(address)) {
      throw SmartAccountValidationException.invalidAddress(
        'Address must be a valid Stellar address (G... or C...), got: '
        '${keyForMessage(address)}',
      );
    }
  }

  /// The Stellar address of the signer
  /// (G-address for accounts, C-address for contracts).
  final String address;

  /// Converts the delegated signer to its on-chain representation.
  ///
  /// Returns `ScVal::Vec([Symbol("Delegated"), Address(address)])`. Throws
  /// an [SmartAccountInvalidInput] validation exception if the address cannot be
  /// converted to an `XdrSCAddress`.
  @override
  XdrSCVal toScVal() {
    try {
      final scAddress = StrKey.isValidContractId(address)
          ? Address.forContractId(address).toXdr()
          : Address.forAccountId(address).toXdr();
      return XdrSCVal.forVec([
        XdrSCVal.forSymbol('Delegated'),
        XdrSCVal.forAddress(scAddress),
      ]);
    } catch (e) {
      throw SmartAccountValidationException.invalidInput(
        'address',
        'Failed to convert OZDelegatedSigner to ScVal: $e',
        cause: e,
      );
    }
  }

  /// Unique identifier for deduplication.
  ///
  /// Format: `"delegated:<address>"`.
  @override
  String get uniqueKey => 'delegated:$address';

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is OZDelegatedSigner && other.address == address;
  }

  @override
  int get hashCode => address.hashCode;
}

/// An external signer using a verifier contract for custom signature
/// validation.
///
/// External signers delegate signature verification to a Soroban contract.
/// The verifier contract receives the public-key data and the signature, and
/// returns whether the signature is valid. This enables support for
/// non-native signature schemes such as WebAuthn (secp256r1) and Ed25519.
///
/// The verifier contract address must be a C-address, and `keyData` contains
/// the public-key bytes plus any additional authentication data such as
/// WebAuthn credential IDs.
///
/// Example:
///
/// ```dart
/// // WebAuthn signer
/// final webAuthn = OZExternalSigner.webAuthn(
///   verifierAddress: 'CBCD1234...',
///   publicKey: secp256r1PublicKey,
///   credentialId: webAuthnCredentialId,
/// );
///
/// // Ed25519 signer
/// final ed = OZExternalSigner.ed25519(
///   verifierAddress: 'CDEF5678...',
///   publicKey: ed25519PublicKey,
/// );
/// ```
final class OZExternalSigner extends OZSmartAccountSigner {
  /// Constructs an external signer for the given [verifierAddress] and
  /// [keyData].
  ///
  /// The [verifierAddress] must be a valid contract ID (C-address) and
  /// [keyData] must be non-empty. Throws an [SmartAccountInvalidAddress] exception when
  /// the verifier address is invalid, or an [SmartAccountInvalidInput] exception when the
  /// key data is empty.
  OZExternalSigner(this.verifierAddress, Uint8List keyData)
    : keyData = Uint8List.fromList(keyData) {
    if (!StrKey.isValidContractId(verifierAddress)) {
      throw SmartAccountValidationException.invalidAddress(
        'Verifier address must be a valid contract address (C...), got: '
        '${keyForMessage(verifierAddress)}',
      );
    }
    if (keyData.isEmpty) {
      throw SmartAccountValidationException.invalidInput(
        'keyData',
        'Key data cannot be empty',
      );
    }
  }

  /// The contract address of the signature verifier (C-address).
  final String verifierAddress;

  /// The public-key bytes plus any additional authentication data
  /// (e.g. WebAuthn credential ID for WebAuthn signers).
  final Uint8List keyData;

  /// Creates a WebAuthn external signer with secp256r1 signature verification.
  ///
  /// WebAuthn signers use an uncompressed secp256r1 public key (65 bytes
  /// starting with `0x04`) combined with a WebAuthn credential ID for
  /// authentication. The resulting `keyData` is `publicKey || credentialId`.
  ///
  /// Throws an [SmartAccountInvalidInput] exception if [publicKey] is not exactly
  /// [SmartAccountConstants.secp256r1PublicKeySize] bytes, does not start
  /// with [SmartAccountConstants.uncompressedPubkeyPrefix], or if
  /// [credentialId] is empty.
  static OZExternalSigner webAuthn({
    required String verifierAddress,
    required Uint8List publicKey,
    required Uint8List credentialId,
  }) {
    if (publicKey.length != SmartAccountConstants.secp256r1PublicKeySize) {
      throw SmartAccountValidationException.invalidInput(
        'publicKey',
        'WebAuthn public key must be '
            '${SmartAccountConstants.secp256r1PublicKeySize} bytes '
            '(uncompressed secp256r1), got: ${publicKey.length}',
      );
    }
    if (publicKey[0] != SmartAccountConstants.uncompressedPubkeyPrefix) {
      final firstByteHex = Util.bytesToHex(
        Uint8List.fromList([publicKey[0]]),
      ).toLowerCase();
      throw SmartAccountValidationException.invalidInput(
        'publicKey',
        'WebAuthn public key must start with 0x04 (uncompressed format), '
            'got: 0x$firstByteHex',
      );
    }
    if (credentialId.isEmpty) {
      throw SmartAccountValidationException.invalidInput(
        'credentialId',
        'WebAuthn credential ID cannot be empty',
      );
    }
    final keyData = Uint8List(publicKey.length + credentialId.length)
      ..setRange(0, publicKey.length, publicKey)
      ..setRange(
        publicKey.length,
        publicKey.length + credentialId.length,
        credentialId,
      );
    return OZExternalSigner(verifierAddress, keyData);
  }

  /// Creates an Ed25519 external signer.
  ///
  /// Ed25519 signers use a 32-byte Ed25519 public key for signature
  /// verification.
  ///
  /// Throws an [SmartAccountInvalidInput] exception if [publicKey] is not exactly
  /// [SmartAccountConstants.ed25519PublicKeySize] bytes.
  static OZExternalSigner ed25519({
    required String verifierAddress,
    required Uint8List publicKey,
  }) {
    if (publicKey.length != SmartAccountConstants.ed25519PublicKeySize) {
      throw SmartAccountValidationException.invalidInput(
        'publicKey',
        'Ed25519 public key must be '
            '${SmartAccountConstants.ed25519PublicKeySize} bytes, '
            'got: ${publicKey.length}',
      );
    }
    return OZExternalSigner(verifierAddress, publicKey);
  }

  /// Converts the external signer to its on-chain representation.
  ///
  /// Returns
  /// `ScVal::Vec([Symbol("External"), Address(verifier), Bytes(keyData)])`.
  /// Throws an [SmartAccountInvalidInput] validation exception if the verifier address
  /// cannot be encoded.
  @override
  XdrSCVal toScVal() {
    try {
      final scAddress = Address.forContractId(verifierAddress).toXdr();
      return XdrSCVal.forVec([
        XdrSCVal.forSymbol('External'),
        XdrSCVal.forAddress(scAddress),
        XdrSCVal.forBytes(keyData),
      ]);
    } catch (e) {
      throw SmartAccountValidationException.invalidInput(
        'verifierAddress',
        'Failed to convert OZExternalSigner to ScVal: $e',
        cause: e,
      );
    }
  }

  /// Unique identifier for deduplication.
  ///
  /// Format: `"external:<verifierAddress>:<keyDataHex>"` where `<keyDataHex>`
  /// is the lowercase hex encoding of [keyData].
  @override
  String get uniqueKey =>
      'external:$verifierAddress:${Util.bytesToHex(keyData).toLowerCase()}';

  /// Byte-content equality across [verifierAddress] and [keyData].
  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! OZExternalSigner) return false;
    final addressMatch = verifierAddress == other.verifierAddress;
    final keyMatch = Util.constantTimeEquals(keyData, other.keyData);
    return (addressMatch ? 1 : 0) & (keyMatch ? 1 : 0) == 1;
  }

  /// Content-based hash code that combines [verifierAddress] with a content
  /// hash of [keyData], so logically equal signers hash equally.
  @override
  int get hashCode {
    final keyHash = SmartAccountUtils.hashBytes(1, keyData);
    return 0x1fffffff & (31 * verifierAddress.hashCode + keyHash);
  }
}

/// Determines how a transaction is submitted to the network.
///
/// By default the SDK uses the relayer when one is configured, otherwise it
/// submits directly via Soroban RPC. Wallet funding (`fundWallet` and
/// `autoFund`) goes through the RPC by default. Pass a [OZSubmissionMethod]
/// value as the `forceMethod` parameter on transaction methods to override
/// these defaults.
///
/// Example:
///
/// ```dart
/// // Force direct RPC submission even when a relayer is configured.
/// final result = await txOps.transfer(
///   tokenContract: 'CBCD...',
///   recipient: 'GA7Q...',
///   amount: '10',
///   forceMethod: OZSubmissionMethod.rpc,
/// );
/// ```
enum OZSubmissionMethod {
  /// Submit via the relayer proxy for fee-sponsored transactions. Fails when
  /// no relayer is configured.
  relayer,

  /// Submit directly via Soroban RPC. Always available regardless of relayer
  /// configuration.
  rpc,
}

/// Connected-wallet state. Carries the smart-account contract address and,
/// for a passkey connection, the Base64URL credential ID resolved during
/// connection. A headless connection established via
/// [OZWalletOperations.connectToContract] holds no passkey credential:
/// [credentialId] is `null` and [isHeadless] is `true`.
class OZConnectedState {
  /// Constructs a connected state record.
  const OZConnectedState({
    required this.credentialId,
    required this.contractId,
  });

  /// Base64URL-encoded WebAuthn credential ID, or `null` for a headless
  /// connection that holds no passkey credential.
  final String? credentialId;

  /// Smart-account contract address (C-address).
  final String contractId;

  /// Whether this is a headless connection that holds no passkey credential.
  /// `true` exactly when [credentialId] is `null`.
  bool get isHeadless => credentialId == null;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! OZConnectedState) return false;
    return credentialId == other.credentialId && contractId == other.contractId;
  }

  @override
  int get hashCode => Object.hash(credentialId, contractId);
}

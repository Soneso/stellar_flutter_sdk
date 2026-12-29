import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../expectations.dart';

const accountId = 'GA7QYNF7SOWQ3GLR2BGMZEHXAVIRZA4KVWLTJJFC7MGXUA74P7UJVSGZ';
const muxedAccountId =
    'MA7QYNF7SOWQ3GLR2BGMZEHXAVIRZA4KVWLTJJFC7MGXUA74P7UJUAAAAAAAAAAAACJUQ';
const contractId = 'CA7QYNF7SOWQ3GLR2BGMZEHXAVIRZA4KVWLTJJFC7MGXUA74P7UJUWDA';
const muxedContractId =
    'WA7QYNF7SOWQ3GLR2BGMZEHXAVIRZA4KVWLTJJFC7MGXUA74P7UJUAAAAAAAAAAAAAWWC';

/// The 32 bytes inside each of these addresses.
const rawHex =
    '3f0c34bf93ad0d9971d04ccc90f705511c838aad9734a4a2fb0d7a03fc7fe89a';
final rawBytes = Util.hexToBytes(rawHex);

void main() {
  // documentation/sep/sep-23.md, "Account IDs and secret seeds"
  test('converts an account ID and a secret seed', () {
    expect(StrKey.isValidStellarAccountId(accountId), isTrue);
    expect(StrKey.decodeStellarAccountId(accountId), rawBytes);
    expect(StrKey.encodeStellarAccountId(rawBytes), accountId);

    const secretSeed =
        'SBAYNYLQFXVLVAHW4BXDQYNJLMDQMZ5NQDDOHVJD3PTBAUIJRNRK5LGX';
    const seedAccountId =
        'GB4L7JUU5DENUXYH3ANTLVYQL66KQLDDJTN5SF7MWEDGWSGUA375V44V';
    expect(StrKey.isValidStellarSecretSeed(secretSeed), isTrue);
    final rawPrivateKey = StrKey.decodeStellarSecretSeed(secretSeed);
    expect(KeyPair.fromSecretSeedList(rawPrivateKey).accountId, seedAccountId);
    expect(StrKey.encodeStellarSecretSeed(rawPrivateKey), secretSeed);
    expect(KeyPair.fromSecretSeed(secretSeed).accountId, seedAccountId);
  });

  // documentation/sep/sep-23.md, "Creating muxed accounts"
  test('creates a muxed account and extracts its components', () {
    final muxedAccount = MuxedAccount(accountId, BigInt.from(1234567890));
    expect(
      muxedAccount.accountId,
      'MA7QYNF7SOWQ3GLR2BGMZEHXAVIRZA4KVWLTJJFC7MGXUA74P7UJUAAAAAAETFQC2K6JE',
    );

    final parsedMuxed = MuxedAccount.fromAccountId(muxedAccountId)!;
    expect(parsedMuxed.ed25519AccountId, accountId);
    expect(parsedMuxed.id, BigInt.zero);
    expect(parsedMuxed.accountId, muxedAccountId);
  });

  // documentation/sep/sep-23.md, "Using muxed accounts in transactions"
  test('pays to a muxed account', () {
    final senderKeyPair = KeyPair.random();
    final muxedDestination = MuxedAccount(accountId, BigInt.from(200));
    final paymentOp = PaymentOperationBuilder(
      muxedDestination.accountId,
      Asset.NATIVE,
      '10.0',
    ).build();
    final transaction = TransactionBuilder(
      Account(senderKeyPair.accountId, BigInt.one),
    ).addOperation(paymentOp).build();
    transaction.sign(senderKeyPair, Network.TESTNET);

    final decoded =
        AbstractTransaction.fromEnvelopeXdrString(
              transaction.toEnvelopeXdrBase64(),
            )
            as Transaction;
    final payment = decoded.operations.single as PaymentOperation;
    expect(
      payment.destination.accountId,
      'MA7QYNF7SOWQ3GLR2BGMZEHXAVIRZA4KVWLTJJFC7MGXUA74P7UJUAAAAAAAAAAAZDLRA',
    );
  });

  // documentation/sep/sep-23.md, "Low-level muxed account encoding"
  test('converts the bytes of a muxed account', () {
    expect(StrKey.isValidStellarMuxedAccountId(muxedAccountId), isTrue);
    final rawData = StrKey.decodeStellarMuxedAccountId(muxedAccountId);
    expect(rawData, [...rawBytes, ...List.filled(8, 0)]);
    expect(StrKey.encodeStellarMuxedAccountId(rawData), muxedAccountId);
  });

  // documentation/sep/sep-23.md, "Pre-auth TX and SHA-256 hashes"
  test('converts the hashes of transaction and hash signers', () {
    final preAuthTx = StrKey.encodePreAuthTx(rawBytes);
    expect(
      preAuthTx,
      'TA7QYNF7SOWQ3GLR2BGMZEHXAVIRZA4KVWLTJJFC7MGXUA74P7UJUPUI',
    );
    expect(StrKey.isValidPreAuthTx(preAuthTx), isTrue);
    expect(StrKey.decodePreAuthTx(preAuthTx), rawBytes);

    final hashSigner = StrKey.encodeSha256Hash(rawBytes);
    expect(
      hashSigner,
      'XA7QYNF7SOWQ3GLR2BGMZEHXAVIRZA4KVWLTJJFC7MGXUA74P7UJVLRR',
    );
    expect(StrKey.isValidSha256Hash(hashSigner), isTrue);
    expect(StrKey.decodeSha256Hash(hashSigner), rawBytes);
  });

  // documentation/sep/sep-23.md, "Contract IDs (C...)"
  test('converts a contract ID', () {
    expect(StrKey.encodeContractId(rawBytes), contractId);
    expect(StrKey.isValidContractId(contractId), isTrue);
    expect(StrKey.decodeContractId(contractId), rawBytes);
    expect(StrKey.decodeContractIdHex(contractId), rawHex);
    expect(StrKey.encodeContractIdHex(rawHex), contractId);
  });

  // documentation/sep/sep-23.md, "Signed payloads (P...)"
  test('converts a signed payload and refuses an empty one', () {
    final payload = Uint8List.fromList([1, 2, 3, 4]);
    final signer = SignedPayloadSigner.fromAccountId(accountId, payload);
    final signedPayload = StrKey.encodeSignedPayload(signer);
    expect(
      signedPayload,
      'PA7QYNF7SOWQ3GLR2BGMZEHXAVIRZA4KVWLTJJFC7MGXUA74P7UJUAAAAACACAQDARMGI',
    );

    final decoded = StrKey.decodeSignedPayload(signedPayload);
    expect(
      KeyPair.fromXdrPublicKey(decoded.signerAccountID.accountID).accountId,
      accountId,
    );
    expect(decoded.payload, payload);

    expect(
      () => SignedPayloadSigner.fromAccountId(accountId, Uint8List(0)),
      throwsWithText('invalid payload length, must be at least 1'),
    );
  });

  // documentation/sep/sep-23.md, "Liquidity pool and claimable balance IDs"
  test('converts the IDs of a pool and a claimable balance', () {
    const poolHex =
        'dd7b1ab831c273310ddbec6f97870aa83c2fbd78ce22aded37ecbf4f3380fac7';
    final poolId = StrKey.encodeLiquidityPoolIdHex(poolHex);
    expect(poolId, 'LDOXWGVYGHBHGMIN3PWG7F4HBKUDYL55PDHCFLPNG7WL6TZTQD5MP4GN');
    expect(StrKey.isValidLiquidityPoolId(poolId), isTrue);
    expect(StrKey.decodeLiquidityPoolId(poolId), Util.hexToBytes(poolHex));

    const balanceId =
        'BAAD6DBUX6J22DMZOHIEZTEQ64CVCHEDRKWZONFEUL5Q26QD7R76RGR4TU';
    for (final balanceHex in [rawHex, '00$rawHex', '00000000$rawHex']) {
      expect(StrKey.encodeClaimableBalanceIdHex(balanceHex), balanceId);
    }
    expect(StrKey.isValidClaimableBalanceId(balanceId), isTrue);
    expect(StrKey.decodeClaimableBalanceId(balanceId), [0, ...rawBytes]);

    final tagged = Uint8List(33);
    tagged[0] = 1;
    expect(
      () => StrKey.encodeClaimableBalanceId(tagged),
      throwsWithText(
        'claimable balance id carries the discriminant 1, '
        'which names no claimable balance id type',
      ),
    );
  });

  // documentation/sep/sep-23.md, "Muxed contracts (W...)"
  test('creates a muxed contract and extracts its components', () {
    final address = Address.forMuxedContract(
      contractId: contractId,
      id: BigInt.zero,
    );
    expect(address.muxedContractId, muxedContractId);

    final muxed = MuxedContract.fromMuxedContractId(muxedContractId);
    expect(muxed.contractId, contractId);
    expect(muxed.id, BigInt.zero);

    expect(StrKey.isValidMuxedContractId(muxedContractId), isTrue);
    expect(StrKey.decodeMuxedContractId(muxedContractId), [
      ...rawBytes,
      ...List.filled(8, 0),
    ]);
  });

  // documentation/sep/sep-23.md, "Error handling"
  test('refuses a malformed address and one of another type', () {
    expect(
      () => StrKey.decodeStellarAccountId('GINVALIDADDRESS'),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          'Encoded string must be 56 characters, got 15',
        ),
      ),
    );
    expect(StrKey.isValidStellarAccountId(muxedContractId), isFalse);
    expect(StrKey.isValidStellarMuxedAccountId(muxedContractId), isFalse);
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

const words =
    'illness spike retreat truth genius clock brain pass fit cave bargain toe';
const hexSeed =
    'e4a5a632e70943ae7f07659df1332160937fad82587216a4c64315a0fb39497e'
    'e4a01f76ddab4cba68147977f3a147b6ad584c41808e8238a07f6cc4b582f186';

/// The accounts of [words] by index.
const accountIds = [
  'GDRXE2BQUC3AZNPVFSCEZ76NJ3WWL25FYFK6RGZGIEKWE4SOOHSUJUJ6',
  'GBAW5XGWORWVFE2XTJYDTLDHXTY2Q2MO73HYCGB3XMFMQ562Q2W2GJQX',
  'GAY5PRAHJ2HIYBYCLZXTHID6SPVELOOYH2LBPH3LD4RUMXUW3DOYTLXW',
  'GAOD5NRAEORFE34G5D4EOSKIJB6V4Z2FGPBCJNQI6MNICVITE6CSYIAE',
  'GBCUXLFLSL2JE3NWLHAWXQZN6SQC6577YMAU3M3BEMWKYPFWXBSRCWV4',
];

void main() {
  // documentation/sep/sep-05.md, "Quick example", "12-word mnemonic", "18-word
  // mnemonic", "24-word mnemonic" and "Mnemonics in other languages"
  // documentation/getting-started.md, "Mnemonic Phrases (SEP-5)"
  // documentation/sdk-usage.md, "HD Wallets (SEP-5)"
  test('generates a valid mnemonic for each length and language', () async {
    for (final (mnemonic, wordCount, language) in [
      (await Wallet.generate12WordsMnemonic(), 12, LANGUAGE_ENGLISH),
      (await Wallet.generate18WordsMnemonic(), 18, LANGUAGE_ENGLISH),
      (await Wallet.generate24WordsMnemonic(), 24, LANGUAGE_ENGLISH),
      (
        await Wallet.generate12WordsMnemonic(language: LANGUAGE_FRENCH),
        12,
        LANGUAGE_FRENCH,
      ),
      (
        await Wallet.generate24WordsMnemonic(language: LANGUAGE_KOREAN),
        24,
        LANGUAGE_KOREAN,
      ),
      (
        await Wallet.generate12WordsMnemonic(language: LANGUAGE_SPANISH),
        12,
        LANGUAGE_SPANISH,
      ),
    ]) {
      expect(mnemonic.split(' ').length, wordCount, reason: language);
      expect(
        await Wallet.validate(mnemonic, language: language),
        true,
        reason: language,
      );
    }
  });

  // documentation/sep/sep-05.md, "Basic derivation". The account IDs and the
  // secret seed are those of the page.
  test('derives accounts from a mnemonic', () async {
    final wallet = await Wallet.from(
      'shell green recycle learn purchase able oxygen right echo claim hill '
      'again hidden evidence nice decade panic enemy cake version say furnace '
      'garment glue',
    );

    final keyPair0 = await wallet.getKeyPair(index: 0);
    expect(
      keyPair0.accountId,
      'GCVSEBHB6CTMEHUHIUY4DDFMWQ7PJTHFZGOK2JUD5EG2ARNVS6S22E3K',
    );
    expect(
      keyPair0.secretSeed,
      'SATLGMF3SP2V47SJLBFVKZZJQARDOBDQ7DNSSPUV7NLQNPN3QB7M74XH',
    );
    final keyPair1 = await wallet.getKeyPair(index: 1);
    expect(
      keyPair1.accountId,
      'GBPHPX7SZKYEDV5CVOA5JOJE2RHJJDCJMRWMV4KBOIE5VSDJ6VAESR2W',
    );
  });

  // documentation/sep/sep-05.md, "Derivation with passphrase"
  // documentation/sdk-usage.md, "HD Wallets (SEP-5)"
  test('derives accounts from a mnemonic with a passphrase', () async {
    final wallet = await Wallet.from(
      'cable spray genius state float twenty onion head street palace net '
      'private method loan turn phrase state blanket interest dry amazing '
      'dress blast tube',
      passphrase: 'p4ssphr4se',
    );

    expect(
      (await wallet.getKeyPair(index: 0)).accountId,
      'GDAHPZ2NSYIIHZXM56Y36SBVTV5QKFIZGYMMBHOU53ETUSWTP62B63EQ',
    );
    expect(
      (await wallet.getKeyPair(index: 1)).accountId,
      'GDY47CJARRHHL66JH3RJURDYXAMIQ5DMXZLP3TDAUJ6IN2GUOFX4OJOC',
    );
  });

  // documentation/sep/sep-05.md, "Multiple account derivation" and "Restoring
  // from words"
  // documentation/getting-started.md, "Mnemonic Phrases (SEP-5)"
  // documentation/sdk-usage.md, "HD Wallets (SEP-5)"
  test('restores the accounts of a mnemonic', () async {
    final wallet = await Wallet.from(words);

    for (final (index, accountId) in accountIds.indexed) {
      expect((await wallet.getKeyPair(index: index)).accountId, accountId);
    }
  });

  // documentation/sep/sep-05.md, "From a hex seed directly" and "From a
  // Uint8List seed"
  test('derives accounts from a BIP-39 seed', () async {
    for (final wallet in [
      await Wallet.fromBip39HexSeed(hexSeed),
      await Wallet.fromBip39Seed(Util.hexToBytes(hexSeed)),
    ]) {
      expect((await wallet.getKeyPair(index: 0)).accountId, accountIds[0]);
      expect((await wallet.getKeyPair(index: 1)).accountId, accountIds[1]);
    }
  });

  // documentation/sep/sep-05.md, "Mnemonic validation"
  test('recognizes an invalid mnemonic', () async {
    expect(await Wallet.validate(words), true);
    expect(await Wallet.validate(List.filled(12, 'witch').join(' ')), false);

    await expectLater(
      Wallet.from('bad mnemonic words here'),
      throwsA(
        isA<ArgumentError>().having(
          (e) => e.message,
          'message',
          'Invalid mnemonic',
        ),
      ),
    );
  });
}

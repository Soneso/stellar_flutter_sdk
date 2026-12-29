import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

void main() {
  group('Wallet mnemonic generation', () {
    group('generation', () {
      test('generates 12-word mnemonic', () async {
        final mnemonic = await Wallet.generate12WordsMnemonic();

        final words = mnemonic.split(' ');
        expect(words.length, equals(12));
        expect(mnemonic, isNotEmpty);
      });

      test('generates 18-word mnemonic', () async {
        final mnemonic = await Wallet.generate18WordsMnemonic();

        final words = mnemonic.split(' ');
        expect(words.length, equals(18));
        expect(mnemonic, isNotEmpty);
      });

      test('generates 24-word mnemonic', () async {
        final mnemonic = await Wallet.generate24WordsMnemonic();

        final words = mnemonic.split(' ');
        expect(words.length, equals(24));
        expect(mnemonic, isNotEmpty);
      });

      test('generates unique mnemonics', () async {
        final mnemonic1 = await Wallet.generate12WordsMnemonic();
        final mnemonic2 = await Wallet.generate12WordsMnemonic();

        expect(mnemonic1, isNot(equals(mnemonic2)));
      });

      test('generates 12-word mnemonic in Chinese Simplified', () async {
        final mnemonic = await Wallet.generate12WordsMnemonic(
          language: LANGUAGE_CHINESE_SIMPLIFIED,
        );

        final words = mnemonic.split(' ');
        expect(words.length, equals(12));
      });

      test('generates 12-word mnemonic in French', () async {
        final mnemonic = await Wallet.generate12WordsMnemonic(
          language: LANGUAGE_FRENCH,
        );

        final words = mnemonic.split(' ');
        expect(words.length, equals(12));
      });

      test('generates 12-word mnemonic in Spanish', () async {
        final mnemonic = await Wallet.generate12WordsMnemonic(
          language: LANGUAGE_SPANISH,
        );

        final words = mnemonic.split(' ');
        expect(words.length, equals(12));
      });

      test('generates 12-word mnemonic in Italian', () async {
        final mnemonic = await Wallet.generate12WordsMnemonic(
          language: LANGUAGE_ITALIAN,
        );

        final words = mnemonic.split(' ');
        expect(words.length, equals(12));
      });

      test('generates 12-word mnemonic in Japanese', () async {
        final mnemonic = await Wallet.generate12WordsMnemonic(
          language: LANGUAGE_JAPANESE,
        );

        final words = mnemonic.split(' ');
        expect(words.length, equals(12));
      });

      test('generates 12-word mnemonic in Korean', () async {
        final mnemonic = await Wallet.generate12WordsMnemonic(
          language: LANGUAGE_KOREAN,
        );

        final words = mnemonic.split(' ');
        expect(words.length, equals(12));
      });

      test('generates 12-word mnemonic in Chinese Traditional', () async {
        final mnemonic = await Wallet.generate12WordsMnemonic(
          language: LANGUAGE_CHINESE_TRADITIONAL,
        );

        expect(mnemonic.split(' ').length, equals(12));
        expect(
          await Wallet.validate(
            mnemonic,
            language: LANGUAGE_CHINESE_TRADITIONAL,
          ),
          isTrue,
        );
      });

      test('generates 12-word mnemonic in Malay', () async {
        final mnemonic = await Wallet.generate12WordsMnemonic(
          language: LANGUAGE_MALAY,
        );

        expect(mnemonic.split(' ').length, equals(12));
        expect(
          await Wallet.validate(mnemonic, language: LANGUAGE_MALAY),
          isTrue,
        );
      });
    });

    group('wallet creation', () {
      test('creates wallet from 12-word mnemonic', () async {
        final mnemonic =
            'illness spike retreat truth genius clock brain pass fit cave bargain toe';
        final wallet = await Wallet.from(mnemonic);

        expect(wallet, isNotNull);
      });

      test('creates wallet from 24-word mnemonic', () async {
        final mnemonic =
            'abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon art';
        final wallet = await Wallet.from(mnemonic);

        expect(wallet, isNotNull);
      });

      test('throws on invalid mnemonic', () async {
        final mnemonic = 'invalid mnemonic phrase';

        expect(() async => await Wallet.from(mnemonic), throwsA(anything));
      });

      test('throws on empty mnemonic', () async {
        final mnemonic = '';

        expect(() async => await Wallet.from(mnemonic), throwsA(anything));
      });
    });

    group('KeyPair derivation', () {
      test('derives KeyPair from known mnemonic', () async {
        final mnemonic =
            'illness spike retreat truth genius clock brain pass fit cave bargain toe';
        final wallet = await Wallet.from(mnemonic);
        final keyPair0 = await wallet.getKeyPair(index: 0);

        expect(
          keyPair0.accountId,
          equals('GDRXE2BQUC3AZNPVFSCEZ76NJ3WWL25FYFK6RGZGIEKWE4SOOHSUJUJ6'),
        );
      });

      test('derives different KeyPairs for different indices', () async {
        final mnemonic =
            'illness spike retreat truth genius clock brain pass fit cave bargain toe';
        final wallet = await Wallet.from(mnemonic);
        final keyPair0 = await wallet.getKeyPair(index: 0);
        final keyPair1 = await wallet.getKeyPair(index: 1);

        expect(keyPair0.accountId, isNot(equals(keyPair1.accountId)));
        expect(keyPair0.secretSeed, isNot(equals(keyPair1.secretSeed)));
      });

      test('derives consistent KeyPair from same mnemonic and index', () async {
        final mnemonic =
            'illness spike retreat truth genius clock brain pass fit cave bargain toe';
        final wallet1 = await Wallet.from(mnemonic);
        final wallet2 = await Wallet.from(mnemonic);

        final keyPair1 = await wallet1.getKeyPair(index: 0);
        final keyPair2 = await wallet2.getKeyPair(index: 0);

        expect(keyPair1.accountId, equals(keyPair2.accountId));
        expect(keyPair1.secretSeed, equals(keyPair2.secretSeed));
      });

      test('derives multiple unique accounts from same mnemonic', () async {
        final mnemonic =
            'illness spike retreat truth genius clock brain pass fit cave bargain toe';
        final wallet = await Wallet.from(mnemonic);

        final accounts = <String>[];
        for (int i = 0; i < 5; i++) {
          final keyPair = await wallet.getKeyPair(index: i);
          accounts.add(keyPair.accountId);
        }

        final uniqueAccounts = accounts.toSet();
        expect(uniqueAccounts.length, equals(5));
      });

      test('derives KeyPair with correct signing capability', () async {
        final mnemonic =
            'illness spike retreat truth genius clock brain pass fit cave bargain toe';
        final wallet = await Wallet.from(mnemonic);
        final keyPair = await wallet.getKeyPair(index: 0);

        expect(keyPair.canSign(), isTrue);
        expect(keyPair.secretSeed, isNotEmpty);
        expect(keyPair.accountId, isNotEmpty);
      });
    });

    group('account ID retrieval', () {
      test('gets account ID without full KeyPair', () async {
        final mnemonic =
            'illness spike retreat truth genius clock brain pass fit cave bargain toe';
        final wallet = await Wallet.from(mnemonic);
        final accountId = await wallet.getAccountId(index: 0);

        expect(
          accountId,
          equals('GDRXE2BQUC3AZNPVFSCEZ76NJ3WWL25FYFK6RGZGIEKWE4SOOHSUJUJ6'),
        );
      });

      test('account ID matches KeyPair account ID', () async {
        final mnemonic =
            'illness spike retreat truth genius clock brain pass fit cave bargain toe';
        final wallet = await Wallet.from(mnemonic);
        final accountId = await wallet.getAccountId(index: 0);
        final keyPair = await wallet.getKeyPair(index: 0);

        expect(accountId, equals(keyPair.accountId));
      });

      test('gets multiple different account IDs', () async {
        final mnemonic =
            'illness spike retreat truth genius clock brain pass fit cave bargain toe';
        final wallet = await Wallet.from(mnemonic);

        final accountIds = <String>[];
        for (int i = 0; i < 5; i++) {
          final accountId = await wallet.getAccountId(index: i);
          accountIds.add(accountId);
        }

        final uniqueAccountIds = accountIds.toSet();
        expect(uniqueAccountIds.length, equals(5));
      });
    });

    group('derives the keys of', () {
      final vectors = [
        (
          name: 'SEP-5 test 1, 12 words',
          mnemonic:
              'illness spike retreat truth genius clock brain pass fit cave '
              'bargain toe',
          passphrase: '',
          bip39Seed:
              'e4a5a632e70943ae7f07659df1332160937fad82587216a4c64315a0fb39497e'
              'e4a01f76ddab4cba68147977f3a147b6ad584c41808e8238a07f6cc4b582f186',
          keys: [
            (
              'GDRXE2BQUC3AZNPVFSCEZ76NJ3WWL25FYFK6RGZGIEKWE4SOOHSUJUJ6',
              'SBGWSG6BTNCKCOB3DIFBGCVMUPQFYPA2G4O34RMTB343OYPXU5DJDVMN',
            ),
            (
              'GBAW5XGWORWVFE2XTJYDTLDHXTY2Q2MO73HYCGB3XMFMQ562Q2W2GJQX',
              'SCEPFFWGAG5P2VX5DHIYK3XEMZYLTYWIPWYEKXFHSK25RVMIUNJ7CTIS',
            ),
            (
              'GAY5PRAHJ2HIYBYCLZXTHID6SPVELOOYH2LBPH3LD4RUMXUW3DOYTLXW',
              'SDAILLEZCSA67DUEP3XUPZJ7NYG7KGVRM46XA7K5QWWUIGADUZCZWTJP',
            ),
            (
              'GAOD5NRAEORFE34G5D4EOSKIJB6V4Z2FGPBCJNQI6MNICVITE6CSYIAE',
              'SBMWLNV75BPI2VB4G27RWOMABVRTSSF7352CCYGVELZDSHCXWCYFKXIX',
            ),
            (
              'GBCUXLFLSL2JE3NWLHAWXQZN6SQC6577YMAU3M3BEMWKYPFWXBSRCWV4',
              'SCPCY3CEHMOP2TADSV2ERNNZBNHBGP4V32VGOORIEV6QJLXD5NMCJUXI',
            ),
            (
              'GBRQY5JFN5UBG5PGOSUOL4M6D7VRMAYU6WW2ZWXBMCKB7GPT3YCBU2XZ',
              'SCK27SFHI3WUDOEMJREV7ZJQG34SCBR6YWCE6OLEXUS2VVYTSNGCRS6X',
            ),
            (
              'GBY27SJVFEWR3DUACNBSMJB6T4ZPR4C7ZXSTHT6GMZUDL23LAM5S2PQX',
              'SDJ4WDPOQAJYR3YIAJOJP3E6E4BMRB7VZ4QAEGCP7EYVDW6NQD3LRJMZ',
            ),
            (
              'GAY7T23Z34DWLSTEAUKVBPHHBUE4E3EMZBAQSLV6ZHS764U3TKUSNJOF',
              'SA3HXJUCE2N27TBIZ5JRBLEBF3TLPQEBINP47E6BTMIWW2RJ5UKR2B3L',
            ),
            (
              'GDJTCF62UUYSAFAVIXHPRBR4AUZV6NYJR75INVDXLLRZLZQ62S44443R',
              'SCD5OSHUUC75MSJG44BAT3HFZL2HZMMQ5M4GPDL7KA6HJHV3FLMUJAME',
            ),
            (
              'GBTVYYDIYWGUQUTKX6ZMLGSZGMTESJYJKJWAATGZGITA25ZB6T5REF44',
              'SCJGVMJ66WAUHQHNLMWDFGY2E72QKSI3XGSBYV6BANDFUFE7VY4XNXXR',
            ),
          ],
        ),
        (
          name: 'SEP-5 test 2, 15 words',
          mnemonic:
              'resource asthma orphan phone ice canvas fire useful arch jewel '
              'impose vague theory cushion top',
          passphrase: '',
          bip39Seed:
              '7b36d4e725b48695c3ffd2b4b317d5552cb157c1a26c46d36a05317f0d3053eb'
              '8b3b6496ba39ebd9312d10e3f9937b47a6790541e7c577da027a564862e92811',
          keys: [
            (
              'GAVXVW5MCK7Q66RIBWZZKZEDQTRXWCZUP4DIIFXCCENGW2P6W4OA34RH',
              'SAKS7I2PNDBE5SJSUSU2XLJ7K5XJ3V3K4UDFAHMSBQYPOKE247VHAGDB',
            ),
            (
              'GDFCYVCICATX5YPJUDS22KM2GW5QU2KKSPPPT2IC5AQIU6TP3BZSLR5K',
              'SAZ2H5GLAVWCUWNPQMB6I3OHRI63T2ACUUAWSH7NAGYYPXGIOPLPW3Q4',
            ),
          ],
        ),
        // SEP-5 has no phrase of 18 words. These values were computed from
        // BIP-39 and SLIP-10 with hashlib and hmac of Python.
        (
          name: '18 words',
          mnemonic:
              'cheap math piece okay jar quote chest repair own toilet denial '
              'loyal world remind potato cushion bargain paddle',
          passphrase: '',
          bip39Seed:
              '7344529efcfa0c4e0eb75d2d2e95f38bca844e3f8caa8071800e5bb926842483'
              '1eecc622c6a487536bdd5fbeebbcc97114f9734191a4b4dc863972838ddb79c1',
          keys: [
            (
              'GC7YQKL2P2JFZTTFTYW6XKCBJ7QTH4S3Q5AEVWWA6RIZ7MMER5NNINPL',
              'SAEF6667Z4TGIU6X7FK7JZVWQW7Z7JODCFI4RXL6BXP4MXWXJGQQWLDF',
            ),
            (
              'GBDFJLRIUXS3P43LHUOIL5GQ2LRF2GAUS3NRTOKBKM4HPOFQOJMK6BWA',
              'SDMSUPDUDSOV2CGCEKMQSZBSUIKE3GYABFM35TTMQC36HCFZ2HABN3LY',
            ),
          ],
        ),
        (
          name: 'SEP-5 test 3, 24 words',
          mnemonic:
              'bench hurt jump file august wise shallow faculty impulse spring '
              'exact slush thunder author capable act festival slice deposit '
              'sauce coconut afford frown better',
          passphrase: '',
          bip39Seed:
              '937ae91f6ab6f12461d9936dfc1375ea5312d097f3f1eb6fed6a82fbe38c8582'
              '4da8704389831482db0433e5f6c6c9700ff1946aa75ad8cc2654d6e40f567866',
          keys: [
            (
              'GC3MMSXBWHL6CPOAVERSJITX7BH76YU252WGLUOM5CJX3E7UCYZBTPJQ',
              'SAEWIVK3VLNEJ3WEJRZXQGDAS5NVG2BYSYDFRSH4GKVTS5RXNVED5AX7',
            ),
            (
              'GB3MTYFXPBZBUINVG72XR7AQ6P2I32CYSXWNRKJ2PV5H5C7EAM5YYISO',
              'SBKSABCPDWXDFSZISAVJ5XKVIEWV4M5O3KBRRLSPY3COQI7ZP423FYB4',
            ),
          ],
        ),
        (
          name: 'SEP-5 test 4, 24 words and a passphrase',
          mnemonic:
              'cable spray genius state float twenty onion head street palace '
              'net private method loan turn phrase state blanket interest dry '
              'amazing dress blast tube',
          passphrase: 'p4ssphr4se',
          bip39Seed:
              'd425d39998fb42ce4cf31425f0eaec2f0a68f47655ea030d6d26e70200d8ff8b'
              'd4326b4bdf562ea8640a1501ae93ccd0fd7992116da5dfa24900e570a742a489',
          keys: [
            (
              'GDAHPZ2NSYIIHZXM56Y36SBVTV5QKFIZGYMMBHOU53ETUSWTP62B63EQ',
              'SAFWTGXVS7ELMNCXELFWCFZOPMHUZ5LXNBGUVRCY3FHLFPXK4QPXYP2X',
            ),
            (
              'GDY47CJARRHHL66JH3RJURDYXAMIQ5DMXZLP3TDAUJ6IN2GUOFX4OJOC',
              'SBQPDFUGLMWJYEYXFRM5TQX3AX2BR47WKI4FDS7EJQUSEUUVY72MZPJF',
            ),
          ],
        ),
        (
          name: 'SEP-5 test 5, 12 words of zero entropy',
          mnemonic:
              'abandon abandon abandon abandon abandon abandon abandon abandon '
              'abandon abandon abandon about',
          passphrase: '',
          bip39Seed:
              '5eb00bbddcf069084889a8ab9155568165f5c453ccb85e70811aaed6f6da5fc1'
              '9a5ac40b389cd370d086206dec8aa6c43daea6690f20ad3d8d48b2d2ce9e38e4',
          keys: [
            (
              'GB3JDWCQJCWMJ3IILWIGDTQJJC5567PGVEVXSCVPEQOTDN64VJBDQBYX',
              'SBUV3MRWKNS6AYKZ6E6MOUVF2OYMON3MIUASWL3JLY5E3ISDJFELYBRZ',
            ),
            (
              'GDVSYYTUAJ3ACHTPQNSTQBDQ4LDHQCMNY4FCEQH5TJUMSSLWQSTG42MV',
              'SCHDCVCWGAKGIMTORV6K5DYYV3BY4WG3RA4M6MCBGJLHUCWU2MC6DL66',
            ),
          ],
        ),
      ];
      for (final vector in vectors) {
        test(vector.name, () async {
          final wallet = await Wallet.from(
            vector.mnemonic,
            passphrase: vector.passphrase,
          );
          final seedWallet = await Wallet.fromBip39HexSeed(vector.bip39Seed);

          for (final (index, (accountId, secretSeed)) in vector.keys.indexed) {
            for (final source in [wallet, seedWallet]) {
              final keyPair = await source.getKeyPair(index: index);
              expect(keyPair.accountId, accountId);
              expect(keyPair.secretSeed, secretSeed);
            }
          }
        });
      }
    });

    group('wallet integration', () {
      test('roundtrip: generate, derive, verify', () async {
        final mnemonic = await Wallet.generate24WordsMnemonic();
        final wallet = await Wallet.from(mnemonic);
        final keyPair = await wallet.getKeyPair(index: 0);

        expect(mnemonic.split(' ').length, equals(24));
        expect(keyPair.accountId, isNotEmpty);
        expect(keyPair.canSign(), isTrue);
      });

      test('derives multiple accounts from generated mnemonic', () async {
        final mnemonic = await Wallet.generate12WordsMnemonic();
        final wallet = await Wallet.from(mnemonic);

        final keyPairs = <KeyPair>[];
        for (int i = 0; i < 3; i++) {
          keyPairs.add(await wallet.getKeyPair(index: i));
        }

        expect(keyPairs[0].accountId, isNot(equals(keyPairs[1].accountId)));
        expect(keyPairs[1].accountId, isNot(equals(keyPairs[2].accountId)));
        expect(keyPairs[0].accountId, isNot(equals(keyPairs[2].accountId)));
      });

      test('consistent derivation across wallet instances', () async {
        final mnemonic = await Wallet.generate12WordsMnemonic();

        final wallet1 = await Wallet.from(mnemonic);
        final wallet2 = await Wallet.from(mnemonic);

        final keyPair1_0 = await wallet1.getKeyPair(index: 0);
        final keyPair2_0 = await wallet2.getKeyPair(index: 0);
        final keyPair1_1 = await wallet1.getKeyPair(index: 1);
        final keyPair2_1 = await wallet2.getKeyPair(index: 1);

        expect(keyPair1_0.accountId, equals(keyPair2_0.accountId));
        expect(keyPair1_1.accountId, equals(keyPair2_1.accountId));
      });
    });

    group('SEP-0005 compliance', () {
      test('generates valid BIP-39 mnemonic', () async {
        final mnemonic = await Wallet.generate12WordsMnemonic();

        expect(mnemonic, isNotEmpty);
        expect(mnemonic.split(' ').length, equals(12));
        expect(mnemonic, matches(RegExp(r'^[a-z\s]+$')));
      });

      test('derives keys following m/44\'/148\'/x\' path', () async {
        final mnemonic =
            'illness spike retreat truth genius clock brain pass fit cave bargain toe';
        final wallet = await Wallet.from(mnemonic);

        final keyPair0 = await wallet.getKeyPair(index: 0);
        expect(
          keyPair0.accountId,
          equals('GDRXE2BQUC3AZNPVFSCEZ76NJ3WWL25FYFK6RGZGIEKWE4SOOHSUJUJ6'),
        );
      });

      test('supports multiple account indices', () async {
        final mnemonic = await Wallet.generate12WordsMnemonic();
        final wallet = await Wallet.from(mnemonic);

        final accounts = <String>[];
        for (int i = 0; i < 10; i++) {
          final keyPair = await wallet.getKeyPair(index: i);
          accounts.add(keyPair.accountId);
        }

        expect(accounts.toSet().length, equals(10));
      });

      test('produces valid Stellar public keys', () async {
        final mnemonic = await Wallet.generate12WordsMnemonic();
        final wallet = await Wallet.from(mnemonic);
        final keyPair = await wallet.getKeyPair(index: 0);

        expect(keyPair.accountId.startsWith('G'), isTrue);
        expect(keyPair.accountId.length, equals(56));
      });

      test('produces valid Stellar secret seeds', () async {
        final mnemonic = await Wallet.generate12WordsMnemonic();
        final wallet = await Wallet.from(mnemonic);
        final keyPair = await wallet.getKeyPair(index: 0);

        expect(keyPair.secretSeed.startsWith('S'), isTrue);
        expect(keyPair.secretSeed.length, equals(56));
      });
    });

    group('mnemonic constants', () {
      test('verifies 12-word entropy constant', () {
        expect(MnemonicConstants.MNEMONIC_ENTROPY_BITS_12_WORDS, equals(128));
      });

      test('verifies 18-word entropy constant', () {
        expect(MnemonicConstants.MNEMONIC_ENTROPY_BITS_18_WORDS, equals(192));
      });

      test('verifies 24-word entropy constant', () {
        expect(MnemonicConstants.MNEMONIC_ENTROPY_BITS_24_WORDS, equals(256));
      });

      test('verifies PBKDF2 iteration count', () {
        expect(MnemonicConstants.PBKDF2_ITERATION_COUNT, equals(2048));
      });

      test('verifies PBKDF2 key length', () {
        expect(MnemonicConstants.PBKDF2_KEY_LENGTH_BYTES, equals(64));
      });

      test('verifies BIP32 hardened offset', () {
        expect(MnemonicConstants.BIP32_HARDENED_OFFSET, equals(2147483648));
      });
    });
  });
}

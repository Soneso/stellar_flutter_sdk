import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

const accountId = 'GCZHXL5HXQX5ABDM26LHYRCQZ5OJFHLOPLZX47WEBP3V2PF5AVFK2A5D';
const destination = 'GAB2CB576PHBBPQ5ODORRZ2LYCMWPZGWGCN2KDK7DXOIMZASKUY3QZ6Q';
const issuer = 'GA5ZSEJYB37JRC5AVCIA5MOP4RHTM335X2KGX3IHOJAPP5RE34K4KZVN';

void main() {
  // documentation/getting-started.md, "Networks", "Connecting to Networks"
  // documentation/sdk-usage.md, "Connecting to Networks"
  test('knows the passphrase and the Horizon server of each network', () {
    expect(
      Network.TESTNET.networkPassphrase,
      'Test SDF Network ; September 2015',
    );
    expect(
      Network.PUBLIC.networkPassphrase,
      'Public Global Stellar Network ; September 2015',
    );
    expect(
      Network.FUTURENET.networkPassphrase,
      'Test SDF Future Network ; October 2022',
    );
    expect(
      StellarSDK.TESTNET.accounts.buildUri().origin,
      'https://horizon-testnet.stellar.org',
    );
    expect(
      StellarSDK.PUBLIC.accounts.buildUri().origin,
      'https://horizon.stellar.org',
    );
    expect(
      StellarSDK.FUTURENET.accounts.buildUri().origin,
      'https://horizon-futurenet.stellar.org',
    );
    expect(
      StellarSDK('https://horizon.your-company.com').accounts.buildUri().origin,
      'https://horizon.your-company.com',
    );
  });

  // documentation/getting-started.md, "Assets"
  test('creates the native and an issued asset', () {
    final usdc = Asset.createNonNativeAsset('USDC', issuer);

    expect(Asset.NATIVE.type, Asset.TYPE_NATIVE);
    expect(usdc.type, Asset.TYPE_CREDIT_ALPHANUM4);
    expect(Asset.canonicalForm(usdc), 'USDC:$issuer');
  });

  // documentation/getting-started.md, "Generate a Random KeyPair"
  // documentation/quick-start.md, "Your First KeyPair"
  // documentation/sdk-usage.md, "Creating Keypairs"
  test('generates a key pair that its secret seed restores', () {
    final keyPair = KeyPair.random();

    expect(
      KeyPair.fromSecretSeed(keyPair.secretSeed).accountId,
      keyPair.accountId,
    );
    expect(KeyPair.random().accountId, isNot(keyPair.accountId));
  });

  // documentation/getting-started.md, "Import from Secret Seed",
  // "Import from Account ID"
  test('imports a key pair that can sign and one that cannot', () {
    final fromSeed = KeyPair.fromSecretSeed(
      'SDJHRQF4GCMIIKAAAQ6IHY42X73FQFLHUULAPSKKD4DFDM7UXWWCRHBE',
    );
    final fromAccountId = KeyPair.fromAccountId(accountId);

    expect(fromSeed.accountId, accountId);
    expect(fromSeed.canSign(), isTrue);
    expect(fromAccountId.accountId, accountId);
    expect(fromAccountId.canSign(), isFalse);
  });

  // documentation/getting-started.md, "Builder Pattern", "Building Operations"
  test('builds a transaction from operations, memo and fee', () {
    final usd = Asset.createNonNativeAsset('USD', issuer);
    final trustOp = ChangeTrustOperationBuilder(
      usd,
      ChangeTrustOperationBuilder.MAX_LIMIT,
    ).build();
    final paymentOp = PaymentOperationBuilder(
      destination,
      Asset.NATIVE,
      '100.50',
    ).build();

    final transaction = TransactionBuilder(Account(accountId, BigInt.from(41)))
        .addOperation(trustOp)
        .addOperation(paymentOp)
        .addMemo(Memo.text('Payment reference'))
        .setMaxOperationFee(200)
        .build();

    final asset = {
      'credit_alphanum4': {'asset_code': 'USD', 'issuer': issuer},
    };
    expect(transaction.toEnvelopeXdr().v1!.tx.toXdrJsonValue(), {
      'source_account': accountId,
      'fee': 400,
      'seq_num': '42',
      'cond': 'none',
      'memo': {'text': 'Payment reference'},
      'operations': [
        {
          'source_account': null,
          'body': {
            'change_trust': {'line': asset, 'limit': '9223372036854775807'},
          },
        },
        {
          'source_account': null,
          'body': {
            'payment': {
              'destination': destination,
              'asset': 'native',
              'amount': '1005000000',
            },
          },
        },
      ],
      'ext': 'v0',
    });
  });
}

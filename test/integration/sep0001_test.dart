@Timeout(const Duration(seconds: 60))
import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

void main() {
  test('loads the stellar.toml of a domain and its linked currency', () async {
    final stellarToml = await StellarToml.fromDomain('soneso.com');

    expect(
      stellarToml.generalInformation.federationServer,
      'https://stellarid.io/federation/',
    );
    const currencyUrl = 'https://soneso.com/.well-known/TESTC.toml';
    expect(stellarToml.currencies!.map((c) => c.toml), contains(currencyUrl));

    final currency = await StellarToml.currencyFromUrl(currencyUrl);

    expect(currency.code, 'TESTC');
    expect(
      currency.issuer,
      'GCPWPTAX6QVJQIQARN2WESISHVLN65D4HAGQECHLCAV22UST3W2Q6QTA',
    );
  });
}

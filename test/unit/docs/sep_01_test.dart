import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../expectations.dart';
import '../recording_client.dart';

const domain = 'anchor.example.com';
const tomlEndpoint = 'GET https://$domain/.well-known/stellar.toml';
const signingKey = 'GBWMCCC3NHSKLAOJDBKKYW7SSH2PFTTNVFKWSGLWGDLEBKLOVP5JLBBP';
const issuer = 'GCZJM35NKGVK47BB4SPBDV25477PZYIYPVVG453LPYFNXLS3FGHDXOCM';
const tokenContract =
    'CC4DZNN2TPLUOAIRBI3CY7TGRFFCCW6GNVVRRQ3QIIBY6TM6M2RVMBMC';

void main() {
  late RecordingClient client;

  setUp(() => client = RecordingClient());

  /// Loads [toml] from the domain of the anchor.
  Future<StellarToml> load(String toml) {
    client.answer(tomlEndpoint, toml);
    return StellarToml.fromDomain(domain, httpClient: client);
  }

  // documentation/sep/sep-01.md, "Quick example", "From a domain" and
  // "Custom HTTP client"
  test('loads the file of a domain with custom headers', () async {
    client.answer(tomlEndpoint, '''
TRANSFER_SERVER_SEP0024="https://anchor.example.com/sep24"
WEB_AUTH_ENDPOINT="https://anchor.example.com/auth"

[DOCUMENTATION]
ORG_NAME="Example Anchor"
ORG_SUPPORT_EMAIL="support@example.com"
''');

    final stellarToml = await StellarToml.fromDomain(
      domain,
      httpClient: client,
      httpRequestHeaders: {'User-Agent': 'MyWallet/1.0'},
    );

    final info = stellarToml.generalInformation;
    expect(info.transferServerSep24, 'https://anchor.example.com/sep24');
    expect(info.webAuthEndpoint, 'https://anchor.example.com/auth');
    expect(stellarToml.documentation!.orgName, 'Example Anchor');
    expect(stellarToml.documentation!.orgSupportEmail, 'support@example.com');

    expect(client.endpoints, [tomlEndpoint]);
    expect(client.requests.single.headers['User-Agent'], 'MyWallet/1.0');
  });

  // documentation/sep/sep-01.md, "From a string"
  test('parses a string', () {
    const tomlContent = '''
VERSION="2.0.0"
NETWORK_PASSPHRASE="Test SDF Network ; September 2015"
FEDERATION_SERVER="https://example.com/federation"
TRANSFER_SERVER_SEP0024="https://example.com/sep24"
WEB_AUTH_ENDPOINT="https://example.com/auth"
SIGNING_KEY="GCKX7PGTILCAM6NKST6PWNCBSMLHZJKFWXFHQLE4SUVKBQY3HOOYUNK"

[DOCUMENTATION]
ORG_NAME="Example Anchor"
ORG_URL="https://example.com"
''';

    final stellarToml = StellarToml(tomlContent);

    expect(stellarToml.generalInformation.version, '2.0.0');
    expect(stellarToml.documentation!.orgUrl, 'https://example.com');
  });

  // documentation/sep/sep-01.md, "General information"
  test('reads the general information', () async {
    final stellarToml = await load('''
VERSION="2.0.0"
NETWORK_PASSPHRASE="Test SDF Network ; September 2015"
FEDERATION_SERVER="https://example.com/federation"
AUTH_SERVER="https://example.com/compliance"
TRANSFER_SERVER="https://example.com/sep6"
TRANSFER_SERVER_SEP0024="https://example.com/sep24"
KYC_SERVER="https://example.com/kyc"
WEB_AUTH_ENDPOINT="https://example.com/auth"
DIRECT_PAYMENT_SERVER="https://example.com/sep31"
ANCHOR_QUOTE_SERVER="https://example.com/sep38"
WEB_AUTH_FOR_CONTRACTS_ENDPOINT="https://example.com/sep45"
WEB_AUTH_CONTRACT_ID="$tokenContract"
SIGNING_KEY="$signingKey"
URI_REQUEST_SIGNING_KEY="$issuer"
HORIZON_URL="https://horizon.example.com"
ACCOUNTS=["$signingKey", "$issuer"]
''');

    final info = stellarToml.generalInformation;
    expect(info.version, '2.0.0');
    expect(info.federationServer, 'https://example.com/federation');
    expect(info.transferServer, 'https://example.com/sep6');
    expect(info.transferServerSep24, 'https://example.com/sep24');
    expect(info.kYCServer, 'https://example.com/kyc');
    expect(info.webAuthEndpoint, 'https://example.com/auth');
    expect(info.directPaymentServer, 'https://example.com/sep31');
    expect(info.anchorQuoteServer, 'https://example.com/sep38');
    expect(info.webAuthForContractsEndpoint, 'https://example.com/sep45');
    expect(info.webAuthContractId, tokenContract);
    expect(info.signingKey, signingKey);
    expect(info.uriRequestSigningKey, issuer);
    expect(info.authServer, 'https://example.com/compliance');
    expect(info.networkPassphrase, Network.TESTNET.networkPassphrase);
    expect(info.horizonUrl, 'https://horizon.example.com');
    expect(info.accounts, [signingKey, issuer]);
  });

  // documentation/sep/sep-01.md, "Organization documentation"
  test('reads the organization documentation', () async {
    final stellarToml = await load('''
[DOCUMENTATION]
ORG_NAME="Example Anchor"
ORG_DBA="Example DBA"
ORG_URL="https://example.com"
ORG_LOGO="https://example.com/logo.png"
ORG_DESCRIPTION="An example anchor"
ORG_PHYSICAL_ADDRESS="123 Example Street"
ORG_PHYSICAL_ADDRESS_ATTESTATION="https://example.com/address.pdf"
ORG_PHONE_NUMBER="+14155552671"
ORG_PHONE_NUMBER_ATTESTATION="https://example.com/phone.pdf"
ORG_KEYBASE="example_keybase"
ORG_TWITTER="example_twitter"
ORG_GITHUB="example_github"
ORG_OFFICIAL_EMAIL="official@example.com"
ORG_SUPPORT_EMAIL="support@example.com"
ORG_LICENSING_AUTHORITY="Example Authority"
ORG_LICENSE_TYPE="Money Transmitter"
ORG_LICENSE_NUMBER="MT-12345"
''');

    final docs = stellarToml.documentation!;
    expect(docs.orgName, 'Example Anchor');
    expect(docs.orgDBA, 'Example DBA');
    expect(docs.orgUrl, 'https://example.com');
    expect(docs.orgLogo, 'https://example.com/logo.png');
    expect(docs.orgDescription, 'An example anchor');
    expect(docs.orgPhysicalAddress, '123 Example Street');
    expect(
      docs.orgPhysicalAddressAttestation,
      'https://example.com/address.pdf',
    );
    expect(docs.orgPhoneNumber, '+14155552671');
    expect(docs.orgPhoneNumberAttestation, 'https://example.com/phone.pdf');
    expect(docs.orgOfficialEmail, 'official@example.com');
    expect(docs.orgSupportEmail, 'support@example.com');
    expect(docs.orgKeybase, 'example_keybase');
    expect(docs.orgTwitter, 'example_twitter');
    expect(docs.orgGithub, 'example_github');
    expect(docs.orgLicensingAuthority, 'Example Authority');
    expect(docs.orgLicenseType, 'Money Transmitter');
    expect(docs.orgLicenseNumber, 'MT-12345');
  });

  // documentation/sep/sep-01.md, "Principals (points of contact)"
  test('reads the points of contact', () async {
    final stellarToml = await load('''
[[PRINCIPALS]]
name="Jane Doe"
email="jane@example.com"
keybase="jane_keybase"
telegram="jane_telegram"
twitter="jane_twitter"
github="jane_github"
id_photo_hash="be688838ca8686e5c90689bf2ab585cef1137c999b48c70b92f67a5c34dc1569"
verification_photo_hash="016ba8c4cfde65af99cb5fa8b8a37e2eb73f481b3ae34991666df2e04feb6c03"
''');

    final principal = stellarToml.pointsOfContact!.single;
    expect(principal.name, 'Jane Doe');
    expect(principal.email, 'jane@example.com');
    expect(principal.keybase, 'jane_keybase');
    expect(principal.telegram, 'jane_telegram');
    expect(principal.twitter, 'jane_twitter');
    expect(principal.github, 'jane_github');
    expect(
      principal.idPhotoHash,
      'be688838ca8686e5c90689bf2ab585cef1137c999b48c70b92f67a5c34dc1569',
    );
    expect(
      principal.verificationPhotoHash,
      '016ba8c4cfde65af99cb5fa8b8a37e2eb73f481b3ae34991666df2e04feb6c03',
    );
  });

  // documentation/sep/sep-01.md, "Currencies (assets)"
  test('reads the currencies', () async {
    final stellarToml = await load('''
[[CURRENCIES]]
code="USD"
issuer="$issuer"
status="live"
display_decimals=2
name="US Dollar"
desc="A US dollar token"
conditions="Redeemable 1:1 for USD"
image="https://example.com/usd.png"
fixed_number=10000
is_asset_anchored=true
anchor_asset_type="fiat"
anchor_asset="USD"
attestation_of_reserve="https://example.com/audit.pdf"
redemption_instructions="Redeem via SEP-24"
regulated=true
approval_server="https://example.com/approve"
approval_criteria="KYC required"

[[CURRENCIES]]
code_template="BTC????????"
contract="$tokenContract"
max_number=21000000
is_unlimited=false
collateral_addresses=["2C1mCx3ukix1KfegAY5zgQJV7sanAciZpv"]
collateral_address_messages=["Reserve of BTC"]
collateral_address_signatures=["304502206e21798a42fae0e854281abd38bacd1a"]
''');

    final [classic, contract] = stellarToml.currencies!;
    expect(classic.code, 'USD');
    expect(classic.issuer, issuer);
    expect(classic.contract, isNull);
    expect(classic.status, 'live');
    expect(classic.displayDecimals, 2);
    expect(classic.name, 'US Dollar');
    expect(classic.desc, 'A US dollar token');
    expect(classic.conditions, 'Redeemable 1:1 for USD');
    expect(classic.image, 'https://example.com/usd.png');
    expect(classic.fixedNumber, 10000);
    expect(classic.isAssetAnchored, true);
    expect(classic.anchorAssetType, 'fiat');
    expect(classic.anchorAsset, 'USD');
    expect(classic.attestationOfReserve, 'https://example.com/audit.pdf');
    expect(classic.redemptionInstructions, 'Redeem via SEP-24');
    expect(classic.collateralAddresses, isNull);
    expect(classic.regulated, true);
    expect(classic.approvalServer, 'https://example.com/approve');
    expect(classic.approvalCriteria, 'KYC required');

    expect(contract.code, isNull);
    expect(contract.codeTemplate, 'BTC????????');
    expect(contract.issuer, isNull);
    expect(contract.contract, tokenContract);
    expect(contract.maxNumber, 21000000);
    expect(contract.isUnlimited, false);
    expect(contract.collateralAddresses, [
      '2C1mCx3ukix1KfegAY5zgQJV7sanAciZpv',
    ]);
    expect(contract.collateralAddressMessages, ['Reserve of BTC']);
    expect(contract.collateralAddressSignatures, [
      '304502206e21798a42fae0e854281abd38bacd1a',
    ]);
  });

  // documentation/sep/sep-01.md, "Linked currencies"
  test('loads a linked currency', () async {
    client.answer('GET https://$domain/.well-known/USD.toml', '''
code="USD"
issuer="$issuer"
name="US Dollar"
''');
    final stellarToml = await load('''
[[CURRENCIES]]
code="EUR"

[[CURRENCIES]]
toml="https://$domain/.well-known/USD.toml"
''');

    final [inline, link] = stellarToml.currencies!;
    expect(inline.toml, isNull);
    expect(inline.code, 'EUR');
    expect(link.code, isNull);

    final linkedCurrency = await StellarToml.currencyFromUrl(
      link.toml!,
      httpClient: client,
    );

    expect(linkedCurrency.code, 'USD');
    expect(linkedCurrency.issuer, issuer);
    expect(linkedCurrency.name, 'US Dollar');
    expect(client.endpoints, [
      tomlEndpoint,
      'GET https://$domain/.well-known/USD.toml',
    ]);
  });

  // documentation/sep/sep-01.md, "Validators"
  test('reads the validators', () async {
    final stellarToml = await load('''
[[VALIDATORS]]
ALIAS="sdf-1"
DISPLAY_NAME="SDF 1"
PUBLIC_KEY="$signingKey"
HOST="core-live-a.example.com:11625"
HISTORY="https://history.example.com/core_live_001"
''');

    final validator = stellarToml.validators!.single;
    expect(validator.alias, 'sdf-1');
    expect(validator.displayName, 'SDF 1');
    expect(validator.publicKey, signingKey);
    expect(validator.host, 'core-live-a.example.com:11625');
    expect(validator.history, 'https://history.example.com/core_live_001');
  });

  // documentation/sep/sep-01.md, "Error handling"
  test('throws for a missing file and for invalid TOML', () async {
    client.answer(tomlEndpoint, 'Not Found', status: 404);
    await expectLater(
      StellarToml.fromDomain(domain, httpClient: client),
      throwsWithText('Stellar toml not found, response status code 404'),
    );

    expect(
      () => StellarToml('this is not valid TOML [[['),
      throwsFormatException,
    );
  });

  // documentation/sep/sep-01.md, "Error handling"
  test('leaves what the file does not contain null', () async {
    final stellarToml = await load('VERSION="2.0.0"');

    final info = stellarToml.generalInformation;
    expect(info.webAuthEndpoint, isNull);
    expect(info.transferServerSep24, isNull);
    expect(info.kYCServer, isNull);
    expect(stellarToml.documentation, isNull);
  });
}

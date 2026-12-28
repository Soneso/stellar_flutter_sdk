@Timeout(const Duration(seconds: 600))
import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

void main() {
  StellarSDK sdk = StellarSDK.TESTNET;

  // Funded in setUpAll
  late KeyPair account1;

  setUpAll(() async {
    account1 = KeyPair.random();
    await FriendBot.fundTestAccount(account1.accountId);
  });

  test('sdk-usage: Loading an Account', () async {
    AccountResponse account = await sdk.accounts.account(account1.accountId);
    expect(account.sequenceNumber, isNotNull);

    // Check balances
    bool foundNative = false;
    for (Balance balance in account.balances) {
      if (balance.assetType == Asset.TYPE_NATIVE) {
        foundNative = true;
        expect(double.parse(balance.balance), greaterThan(0));
      }
    }
    expect(foundNative, true);

    // Check if account exists (try/catch pattern)
    bool exists = true;
    try {
      await sdk.accounts.account(account1.accountId);
    } on ErrorResponse catch (e) {
      if (e.code == 404) exists = false;
    }
    expect(exists, true);

    // Non-existent account
    bool fakeExists = true;
    try {
      await sdk.accounts.account(KeyPair.random().accountId);
    } on ErrorResponse catch (e) {
      if (e.code == 404) fakeExists = false;
    }
    expect(fakeExists, false);
  });

  test('sdk-usage: Funding Testnet Accounts', () async {
    KeyPair keyPair = KeyPair.random();
    bool funded = await FriendBot.fundTestAccount(keyPair.accountId);
    expect(funded, true);
  });
}

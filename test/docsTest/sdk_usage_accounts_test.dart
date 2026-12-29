@Timeout(Duration(minutes: 2))
import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../integration/horizon_test_support.dart';

final _sdk = StellarSDK.TESTNET;

Future<bool> _accountExists(String accountId) async {
  try {
    await _sdk.accounts.account(accountId);
    return true;
  } on ErrorResponse catch (e) {
    if (e.code == 404) return false;
    rethrow;
  }
}

void main() {
  // documentation/sdk-usage.md, "Check if Account Exists",
  // "Funding Testnet Accounts", "Loading an Account"
  // documentation/getting-started.md, "Fund on Testnet", "Query Account Data"
  test('an account exists and is loaded once it is funded', () async {
    final accountId = KeyPair.random().accountId;
    expect(await _accountExists(accountId), isFalse);

    expect(await FriendBot.fundTestAccount(accountId), isTrue);

    final account = await readIngested(() => _sdk.accounts.account(accountId));
    expect(await _accountExists(accountId), isTrue);
    // A new account starts with the ledger of its creation in the upper 32 bits
    // of its sequence number.
    expect(
      account.sequenceNumber,
      BigInt.from(account.lastModifiedLedger) << 32,
    );
    expect(
      account.balances.map((balance) => (balance.assetType, balance.balance)),
      [(Asset.TYPE_NATIVE, '10000.0000000')],
    );
  });
}

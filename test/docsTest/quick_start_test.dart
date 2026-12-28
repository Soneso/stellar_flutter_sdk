@Timeout(Duration(minutes: 3))
import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../integration/horizon_test_support.dart';

final _sdk = StellarSDK.TESTNET;

void main() {
  // documentation/quick-start.md, "Creating Accounts"
  test('creates and funds an account', () async {
    final keyPair = KeyPair.random();

    final funded = await FriendBot.fundTestAccount(keyPair.accountId);

    expect(funded, isTrue);
    final account = await readIngested(
      () => _sdk.accounts.account(keyPair.accountId),
    );
    expect(balanceOf(account, Asset.NATIVE)!.balance, '10000.0000000');
  });

  // documentation/quick-start.md, "Your First Transaction", "Complete Example"
  test('sends payments and shows the new balances', () async {
    final alice = KeyPair.random();
    final bob = KeyPair.random();
    final destination = KeyPair.random();
    await fundAll(_sdk, [alice, bob, destination]);
    final senderAccount = await _sdk.accounts.account(alice.accountId);

    for (final (receiver, amount, newBalance) in [
      (destination, '10', '10010.0000000'),
      (bob, '100', '10100.0000000'),
    ]) {
      final paymentOp = PaymentOperationBuilder(
        receiver.accountId,
        Asset.NATIVE,
        amount,
      ).build();
      final transaction = TransactionBuilder(
        senderAccount,
      ).addOperation(paymentOp).build();
      transaction.sign(alice, Network.TESTNET);
      final response = await _sdk.submitTransaction(transaction);

      expect(response.success, isTrue);
      final receiverAccount = await readIngested(
        () => _sdk.accounts.account(receiver.accountId),
        ledgerOf: (account) => account.lastModifiedLedger,
        atLeast: response.ledger!,
      );
      expect(
        receiverAccount.balances.map(
          (balance) => (balance.assetType, balance.balance),
        ),
        [(Asset.TYPE_NATIVE, newBalance)],
      );
      final newest = await _sdk.transactions
          .forAccount(receiver.accountId)
          .order(RequestBuilderOrder.DESC)
          .limit(1)
          .execute();
      expect(newest.records.single.hash, response.hash);
    }
  });
}

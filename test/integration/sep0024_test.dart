@Timeout(Duration(minutes: 1))
import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import 'anchor_test_support.dart';

void main() {
  test('starts a hosted deposit and a hosted withdrawal', () async {
    final token = (await logInAtAnchor()).token;
    final service = await TransferServerSEP24Service.fromDomain(anchorDomain);

    final info = await service.info();
    final depositAssets = info.depositAssets!;
    final withdrawAssets = info.withdrawAssets!;
    final assetCode = depositAssets.keys.firstWhere(
      (code) =>
          depositAssets[code]!.enabled && withdrawAssets[code]?.enabled == true,
    );

    // The lower limit of an asset can be 0, so the amounts are the upper
    // limits.
    final deposit = await service.deposit(
      SEP24DepositRequest()
        ..jwt = token
        ..assetCode = assetCode
        ..amount = depositAssets[assetCode]!.maxAmount!.toString(),
    );
    final withdrawal = await service.withdraw(
      SEP24WithdrawRequest()
        ..jwt = token
        ..assetCode = assetCode
        ..amount = withdrawAssets[assetCode]!.maxAmount!.toString(),
    );

    expect(deposit.id, isNot(withdrawal.id));
    for (final (interaction, kind) in [
      (deposit, 'deposit'),
      (withdrawal, 'withdrawal'),
    ]) {
      _expectCustomerInfoNeeded(interaction);
      final response = await service.transaction(
        SEP24TransactionRequest()
          ..jwt = token
          ..id = interaction.id,
      );
      expect(response.transaction.id, interaction.id);
      expect(response.transaction.kind, kind);
      expect(response.transaction.status, 'incomplete');
    }

    final history = await service.transactions(
      SEP24TransactionsRequest()
        ..jwt = token
        ..assetCode = assetCode,
    );
    expect(
      history.transactions.map((transaction) => transaction.id),
      unorderedEquals([deposit.id, withdrawal.id]),
    );
  });
}

/// Checks the type and the URL of an answer. The URL can hold a token, so each
/// check compares to a Boolean, which keeps the URL out of a failure message.
void _expectCustomerInfoNeeded(SEP24InteractiveResponse interaction) {
  expect(interaction.type, 'interactive_customer_info_needed');
  // Uri.parse throws an exception that holds the URL.
  final url = Uri.tryParse(interaction.url);
  expect(
    url?.scheme == 'https',
    isTrue,
    reason: 'The scheme of the interactive URL is https',
  );
  expect(
    url?.host.isNotEmpty,
    isTrue,
    reason: 'The interactive URL has a host',
  );
  expect(
    url?.queryParameters['transaction_id'] == interaction.id,
    isTrue,
    reason: 'The interactive URL names the transaction',
  );
}

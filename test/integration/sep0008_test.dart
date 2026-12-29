@Timeout(const Duration(seconds: 300))
import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../tests_util.dart';
import 'horizon_test_support.dart';

void main() {
  test('reads from the issuer whether an asset needs authorization', () async {
    final sdk = StellarSDK.TESTNET;
    final regulatedIssuer = KeyPair.random();
    final openIssuer = KeyPair.random();
    for (final issuer in [regulatedIssuer, openIssuer]) {
      await fundTestAccountAndAwaitVisibility(issuer.accountId, horizon: sdk);
    }
    final setFlags = SetOptionsOperationBuilder()
        .setSetFlags(
          AccountFlag.AUTH_REQUIRED_FLAG.value |
              AccountFlag.AUTH_REVOCABLE_FLAG.value,
        )
        .build();
    final transaction = TransactionBuilder(
      await sdk.accounts.account(regulatedIssuer.accountId),
    ).addOperation(setFlags).build();
    transaction.sign(regulatedIssuer, Network.TESTNET);
    final response = await sdk.submitTransaction(transaction);
    expect(response.success, true);
    await readIngested(() => sdk.transactions.transaction(response.hash!));

    final service = RegulatedAssetsService(
      StellarToml('''
NETWORK_PASSPHRASE="${Network.TESTNET.networkPassphrase}"

[[CURRENCIES]]
code="GOAT"
issuer="${regulatedIssuer.accountId}"
regulated=true
approval_server="https://goat.io/tx_approve"

[[CURRENCIES]]
code="JACK"
issuer="${openIssuer.accountId}"
regulated=true
approval_server="https://jack.io/tx_approve"
'''),
    );
    final [goat, jack] = service.regulatedAssets;

    expect(await service.authorizationRequired(goat), true);
    expect(await service.authorizationRequired(jack), false);
  });
}

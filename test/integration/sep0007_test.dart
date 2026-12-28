@Timeout(const Duration(seconds: 300))
import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../tests_util.dart';
import 'horizon_test_support.dart';

void main() {
  test('signs the transaction of a URI and submits it', () async {
    final sdk = StellarSDK.TESTNET;
    final signerKeyPair = KeyPair.random();
    final accountId = signerKeyPair.accountId;
    await fundTestAccountAndAwaitVisibility(accountId, horizon: sdk);
    final transaction =
        TransactionBuilder(await sdk.accounts.account(accountId))
            .addOperation(
              SetOptionsOperationBuilder()
                  .setHomeDomain('www.soneso.com')
                  .build(),
            )
            .build();
    final uriScheme = URIScheme();
    final uri = uriScheme.generateSignTransactionURI(
      transaction.toEnvelopeXdrBase64(),
    );

    final response = await uriScheme.signAndSubmitTransaction(
      uri,
      signerKeyPair,
      network: Network.TESTNET,
    );

    final txResponse = response.submitTransactionResponse!;
    expect(txResponse.success, true);
    await readIngested(() => sdk.transactions.transaction(txResponse.hash!));
    final account = await sdk.accounts.account(accountId);
    expect(account.homeDomain, 'www.soneso.com');
  });
}

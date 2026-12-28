@Timeout(Duration(minutes: 5))
import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import 'horizon_test_support.dart';

void main() {
  test('an asset is found by code and issuer with its statistics', () async {
    final sdk = StellarSDK.TESTNET;
    final (holder, issuer) = await twoFundedKeyPairs(sdk);
    final iom = AssetTypeCreditAlphaNum4('IOM', issuer.accountId);
    final transaction = await submit(
      sdk,
      [
        ChangeTrustOperationBuilder(
          iom,
          ChangeTrustOperationBuilder.MAX_LIMIT,
        ).build(),
        PaymentOperationBuilder(
          holder.accountId,
          iom,
          '20000',
        ).setSourceAccount(issuer.accountId).build(),
      ],
      source: await sdk.accounts.account(holder.accountId),
      signers: [holder, issuer],
    );
    await readIngested(
      () => sdk.accounts.account(holder.accountId),
      ledgerOf: (account) => account.lastModifiedLedger,
      atLeast: transaction.ledger,
    );

    final page = await sdk.assets
        .assetCode('IOM')
        .assetIssuer(issuer.accountId)
        .execute();
    expect(page.records, hasLength(1));
    final asset = page.records.single;
    expect(asset.assetType, 'credit_alphanum4');
    expect(asset.assetCode, 'IOM');
    expect(asset.assetIssuer, issuer.accountId);
    expect(asset.flags.authRequired, isFalse);
    expect(asset.flags.authRevocable, isFalse);
    expect(asset.flags.authImmutable, isFalse);
    expect(asset.flags.clawbackEnabled, isFalse);
    expect(asset.accounts.authorized, 1);
    expect(asset.accounts.authorizedToMaintainLiabilities, 0);
    expect(asset.accounts.unauthorized, 0);
    expect(asset.balances.authorized, '20000.0000000');
    expect(asset.balances.authorizedToMaintainLiabilities, '0.0000000');
    expect(asset.balances.unauthorized, '0.0000000');
    expect(asset.numClaimableBalances, 0);
    expect(asset.claimableBalancesAmount, '0.0000000');
    expect(asset.numLiquidityPools, 0);
    expect(asset.liquidityPoolsAmount, '0.0000000');
    expect(asset.numContracts, 0);
    expect(asset.contractsAmount, '0.0000000');

    final nextPage = (await page.getNextPage(sdk.httpClient))!;
    expect(nextPage.records, isEmpty);
  });
}

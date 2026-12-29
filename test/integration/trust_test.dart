@Timeout(Duration(minutes: 5))
import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import 'horizon_test_support.dart';

void main() {
  final sdk = StellarSDK.TESTNET;

  test('the issuer authorizes a trustline and takes it back', () async {
    final (issuer, holder) = await twoFundedKeyPairs(sdk);
    final issuerId = issuer.accountId;
    final holderId = holder.accountId;
    final asset = AssetTypeCreditAlphaNum12('REGULATED', issuerId);
    final source = await sdk.accounts.account(issuerId);
    final payment = PaymentOperationBuilder(holderId, asset, '100').build();
    final authorized = XdrTrustLineFlags.AUTHORIZED_FLAG.value;
    final maintainLiabilities =
        XdrTrustLineFlags.AUTHORIZED_TO_MAINTAIN_LIABILITIES_FLAG.value;

    Future<void> expectPaymentRefused() async {
      final codes = await submitRefused(
        sdk,
        [payment],
        source: source,
        signers: [issuer],
      );
      expect(codes.transactionResultCode, 'tx_failed');
      expect(codes.operationsResultCodes, ['op_not_authorized']);
    }

    // Checks the trustline after [transaction] and the amounts the holder
    // offers.
    Future<void> expectTrustline(
      TransactionResponse transaction, {
      required String balance,
      required bool isAuthorized,
      required bool isAuthorizedToMaintainLiabilities,
      required List<String> offers,
    }) async {
      final account = await readIngested(
        () => sdk.accounts.account(holderId),
        ledgerOf: (account) =>
            balanceOf(account, asset)?.lastModifiedLedger ?? 0,
        atLeast: transaction.ledger,
      );
      final trustline = balanceOf(account, asset)!;
      expect(trustline.balance, balance);
      expect(trustline.isAuthorized, isAuthorized);
      expect(
        trustline.isAuthorizedToMaintainLiabilities,
        isAuthorizedToMaintainLiabilities,
      );
      final page = await sdk.offers.forAccount(holderId).execute();
      expect(page.records.map((offer) => offer.amount), offers);
    }

    final trust = await submit(
      sdk,
      [
        SetOptionsOperationBuilder()
            .setSetFlags(
              AccountFlag.AUTH_REQUIRED_FLAG.value |
                  AccountFlag.AUTH_REVOCABLE_FLAG.value,
            )
            .build(),
        ChangeTrustOperationBuilder(
          asset,
          '1000',
        ).setSourceAccount(holderId).build(),
      ],
      source: source,
      signers: [issuer, holder],
    );
    final issuerAccount = await readIngested(
      () => sdk.accounts.account(issuerId),
      ledgerOf: (account) => account.lastModifiedLedger,
      atLeast: trust.ledger,
    );
    expect(issuerAccount.flags.authRequired, isTrue);
    expect(issuerAccount.flags.authRevocable, isTrue);
    await expectPaymentRefused();
    await expectTrustline(
      trust,
      balance: '0.0000000',
      isAuthorized: false,
      isAuthorizedToMaintainLiabilities: false,
      offers: [],
    );

    final authorization = await submit(
      sdk,
      [
        SetTrustLineFlagsOperationBuilder(
          holderId,
          asset,
          0,
          authorized,
        ).build(),
        payment,
        ManageSellOfferOperationBuilder(
          asset,
          Asset.NATIVE,
          '40',
          '1',
        ).setSourceAccount(holderId).build(),
      ],
      source: source,
      signers: [issuer, holder],
    );
    // Horizon reports full authorization as both.
    await expectTrustline(
      authorization,
      balance: '100.0000000',
      isAuthorized: true,
      isAuthorizedToMaintainLiabilities: true,
      offers: ['40.0000000'],
    );

    final restriction = await submit(
      sdk,
      [
        AllowTrustOperationBuilder(
          holderId,
          'REGULATED',
          maintainLiabilities,
        ).build(),
      ],
      source: source,
      signers: [issuer],
    );
    await expectPaymentRefused();
    await expectTrustline(
      restriction,
      balance: '100.0000000',
      isAuthorized: false,
      isAuthorizedToMaintainLiabilities: true,
      offers: ['40.0000000'],
    );

    final revocation = await submit(
      sdk,
      [
        SetTrustLineFlagsOperationBuilder(
          holderId,
          asset,
          maintainLiabilities,
          0,
        ).build(),
      ],
      source: source,
      signers: [issuer],
    );
    await expectTrustline(
      revocation,
      balance: '100.0000000',
      isAuthorized: false,
      isAuthorizedToMaintainLiabilities: false,
      offers: [],
    );
  });

  test('the limit of an empty trustline is changed down to its end', () async {
    final (issuer, holder) = await twoFundedKeyPairs(sdk);
    final asset = AssetTypeCreditAlphaNum4('IOM', issuer.accountId);
    final source = await sdk.accounts.account(holder.accountId);

    for (final (limit, limitAfter) in [
      ('1000', '1000.0000000'),
      ('500', '500.0000000'),
      ('0', null),
    ]) {
      final transaction = await submit(
        sdk,
        [ChangeTrustOperationBuilder(asset, limit).build()],
        source: source,
        signers: [holder],
      );
      final account = await readIngested(
        () => sdk.accounts.account(holder.accountId),
        ledgerOf: (account) => account.lastModifiedLedger,
        atLeast: transaction.ledger,
      );
      expect(balanceOf(account, asset)?.limit, limitAfter);
    }
  });
}

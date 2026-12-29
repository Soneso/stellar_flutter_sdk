@Timeout(Duration(minutes: 5))
import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import 'horizon_test_support.dart';

final _sdk = StellarSDK.TESTNET;

/// An issuer that can claw back [iom] and a holder of 122.5 IOM.
typedef _Issuance = ({
  KeyPair issuer,
  KeyPair holder,
  AccountResponse issuerAccount,
  Asset iom,
  TransactionResponse transaction,
});

/// Issues IOM in one transaction. The issuer sets its flags before the
/// trustline exists, because a trustline takes over the clawback flag of the
/// issuer when it is created. The network accepts the clawback flag only
/// together with the revocable flag.
Future<_Issuance> _issueWithClawback() async {
  final (issuer, holder) = await twoFundedKeyPairs(_sdk);
  final iom = AssetTypeCreditAlphaNum4('IOM', issuer.accountId);
  final issuerAccount = await _sdk.accounts.account(issuer.accountId);
  final transaction = await submit(
    _sdk,
    [
      SetOptionsOperationBuilder()
          .setSetFlags(
            AccountFlag.AUTH_REVOCABLE_FLAG.value |
                AccountFlag.AUTH_CLAWBACK_ENABLED_FLAG.value,
          )
          .build(),
      ChangeTrustOperationBuilder(
        iom,
        '1000',
      ).setSourceAccount(holder.accountId).build(),
      PaymentOperationBuilder(holder.accountId, iom, '122.5').build(),
    ],
    source: issuerAccount,
    signers: [issuer, holder],
  );
  return (
    issuer: issuer,
    holder: holder,
    issuerAccount: issuerAccount,
    iom: iom,
    transaction: transaction,
  );
}

void main() {
  test('the issuer claws back until it clears the trustline flag', () async {
    final issuance = await _issueWithClawback();
    final issuer = issuance.issuer;
    final issuerAccount = issuance.issuerAccount;
    final iom = issuance.iom;
    final holderId = issuance.holder.accountId;

    Future<Balance> trustlineAfter(TransactionResponse transaction) async {
      final account = await readIngested(
        () => _sdk.accounts.account(holderId),
        ledgerOf: (account) => balanceOf(account, iom)?.lastModifiedLedger ?? 0,
        atLeast: transaction.ledger,
      );
      return balanceOf(account, iom)!;
    }

    const holderMuxedId = '9919191919';
    final muxedHolder = MuxedAccount(holderId, BigInt.parse(holderMuxedId));
    final clawback = ClawbackOperationBuilder.forMuxedFromAccount(
      iom,
      muxedHolder,
      '2.5',
    ).build();
    final clawbackTransaction = await submit(
      _sdk,
      [clawback],
      source: issuerAccount,
      signers: [issuer],
    );
    final clawedBack = await trustlineAfter(clawbackTransaction);
    expect(clawedBack.balance, '120.0000000');
    expect(clawedBack.isClawbackEnabled, isTrue);

    final issuanceOperations = await _sdk.operations
        .forTransaction(issuance.transaction.hash)
        .execute();
    final options = issuanceOperations.records
        .whereType<SetOptionsOperationResponse>()
        .single;
    expect(
      options.setFlags,
      unorderedEquals(['auth_revocable', 'auth_clawback_enabled']),
    );
    final clawbackOperations = await _sdk.operations
        .forTransaction(clawbackTransaction.hash)
        .execute();
    final operation =
        clawbackOperations.records.single as ClawbackOperationResponse;
    expect(operation.assetType, 'credit_alphanum4');
    expect(operation.assetCode, 'IOM');
    expect(operation.assetIssuer, issuer.accountId);
    expect(operation.amount, '2.5000000');
    expect(operation.from, holderId);
    expect(operation.fromMuxed, muxedHolder.accountId);
    expect(operation.fromMuxedId, holderMuxedId);

    final clearing = await submit(
      _sdk,
      [
        SetTrustLineFlagsOperationBuilder(
          holderId,
          iom,
          XdrTrustLineFlags.TRUSTLINE_CLAWBACK_ENABLED_FLAG.value,
          0,
        ).build(),
      ],
      source: issuerAccount,
      signers: [issuer],
    );
    // Horizon leaves the flag out when it is false.
    expect((await trustlineAfter(clearing)).isClawbackEnabled, isNull);
    final effects = await _sdk.effects.forTransaction(clearing.hash).execute();
    final flagsUpdated = effects.records
        .whereType<TrustLineFlagsUpdatedEffectResponse>()
        .single;
    expect(flagsUpdated.trustor, holderId);
    expect(flagsUpdated.clawbackEnabledFlag, isFalse);

    final codes = await submitRefused(
      _sdk,
      [clawback],
      source: issuerAccount,
      signers: [issuer],
    );
    expect(codes.transactionResultCode, 'tx_failed');
    expect(codes.operationsResultCodes, ['op_not_clawback_enabled']);
  });

  test('the issuer claws back a claimable balance', () async {
    final issuance = await _issueWithClawback();
    final holder = issuance.holder;
    final claimantId = KeyPair.random().accountId;
    final creation = await submit(
      _sdk,
      [
        CreateClaimableBalanceOperationBuilder(
          [Claimant(claimantId, Claimant.predicateUnconditional())],
          issuance.iom,
          '1',
        ).build(),
      ],
      source: await _sdk.accounts.account(holder.accountId),
      signers: [holder],
    );
    await readIngested(() => _sdk.transactions.transaction(creation.hash));
    final balances = await _sdk.claimableBalances
        .forClaimant(claimantId)
        .execute();
    final balance = balances.records.single;
    expect(balance.asset, issuance.iom);
    expect(balance.amount, '1.0000000');
    expect(balance.flags.clawbackEnabled, isTrue);

    final clawback = await submit(
      _sdk,
      [ClawbackClaimableBalanceOperationBuilder(balance.balanceId).build()],
      source: issuance.issuerAccount,
      signers: [issuance.issuer],
    );
    await readIngested(() => _sdk.transactions.transaction(clawback.hash));
    await expectLater(
      _sdk.claimableBalances.forBalanceId(balance.balanceId),
      throwsNotFound,
    );
    final effects = await _sdk.effects.forTransaction(clawback.hash).execute();
    final clawedBack = effects.records
        .whereType<ClaimableBalanceClawedBackEffectResponse>()
        .single;
    expect(clawedBack.balanceId, balance.balanceId);
  });
}

@Timeout(Duration(minutes: 3))
import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../integration/horizon_test_support.dart';
import '../tests_util.dart';

final _sdk = StellarSDK.TESTNET;

/// A new account with 10000 XLM that Horizon serves.
Future<KeyPair> _fundedKeyPair() async {
  final keyPair = KeyPair.random();
  await fundTestAccountAndAwaitVisibility(keyPair.accountId, horizon: _sdk);
  return keyPair;
}

void main() {
  // documentation/sdk-usage.md, "Simple Payments", "Payment Operations",
  // "Synchronous Submission"
  test('sends a payment', () async {
    final (senderKeyPair, destinationKeyPair) = await twoFundedKeyPairs(_sdk);
    final destination = destinationKeyPair.accountId;

    final sender = await _sdk.accounts.account(senderKeyPair.accountId);
    final paymentOp = PaymentOperationBuilder(
      destination,
      Asset.NATIVE,
      '100.50',
    ).build();
    final transaction = TransactionBuilder(
      sender,
    ).addOperation(paymentOp).build();
    transaction.sign(senderKeyPair, Network.TESTNET);
    final response = await _sdk.submitTransaction(transaction);

    expect(response.success, isTrue);
    final hash = response.hash!;
    final details = await readIngested(
      () => _sdk.transactions.transaction(hash),
    );
    expect(details.ledger, response.ledger);
    final payments = await _sdk.payments.forTransaction(hash).execute();
    final payment = payments.records.single as PaymentOperationResponse;
    expect(payment.from, senderKeyPair.accountId);
    expect(payment.to, destination);
    expect(payment.assetType, Asset.TYPE_NATIVE);
    expect(payment.amount, '100.5000000');
  });

  // documentation/sdk-usage.md, "Multi-Operation Transactions",
  // "Payment Operations"
  test('creates an account, trusts an asset and pays it at once', () async {
    // The funder pays USD, so the test makes it the issuer.
    final funderKeyPair = await _fundedKeyPair();
    final newAccountKeyPair = KeyPair.random();
    final newAccountId = newAccountKeyPair.accountId;

    final funder = await _sdk.accounts.account(funderKeyPair.accountId);
    final usdAsset = AssetTypeCreditAlphaNum4('USD', funderKeyPair.accountId);
    final createAccountOp = CreateAccountOperationBuilder(
      newAccountId,
      '5',
    ).build();
    final trustlineOp = ChangeTrustOperationBuilder(
      usdAsset,
      '10000',
    ).setSourceAccount(newAccountId).build();
    final paymentOp = PaymentOperationBuilder(
      newAccountId,
      usdAsset,
      '100',
    ).build();
    final transaction = TransactionBuilder(funder)
        .addOperation(createAccountOp)
        .addOperation(trustlineOp)
        .addOperation(paymentOp)
        .build();
    transaction.sign(funderKeyPair, Network.TESTNET);
    transaction.sign(newAccountKeyPair, Network.TESTNET);
    final response = await _sdk.submitTransaction(transaction);

    expect(response.success, isTrue);
    final newAccount = await readIngested(
      () => _sdk.accounts.account(newAccountId),
    );
    expect(balanceOf(newAccount, Asset.NATIVE)!.balance, '5.0000000');
    final trustline = balanceOf(newAccount, usdAsset)!;
    expect(trustline.balance, '100.0000000');
    expect(trustline.limit, '10000.0000000');
  });

  // documentation/sdk-usage.md, "Memos, Time Bounds, and Fees",
  // "Fee Charged Statistics", "Max Fee Statistics"
  // documentation/getting-started.md, "Best Practices"
  test('sets memo, time bounds and a fee above the base fee', () async {
    final keyPair = await _fundedKeyPair();
    final account = await _sdk.accounts.account(keyPair.accountId);
    final operation = BumpSequenceOperationBuilder(BigInt.zero).build();

    final feeStats = await _sdk.feeStats.execute();
    final baseFee = int.parse(feeStats.lastLedgerBaseFee);
    expect(baseFee, greaterThanOrEqualTo(AbstractTransaction.MIN_BASE_FEE));
    for (final (min, mode, p90) in [
      (
        feeStats.feeCharged.min,
        feeStats.feeCharged.mode,
        feeStats.feeCharged.p90,
      ),
      (feeStats.maxFee.min, feeStats.maxFee.mode, feeStats.maxFee.p90),
    ]) {
      expect(int.parse(min), greaterThanOrEqualTo(baseFee));
      expect(int.parse(mode), greaterThanOrEqualTo(int.parse(min)));
      expect(int.parse(p90), greaterThanOrEqualTo(int.parse(min)));
    }

    // Without a start: the network compares it with the close time of its last
    // ledger, so the current time is too early for most submissions.
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final timeBounds = TimeBounds(0, now + 300);
    final transaction = TransactionBuilder(account)
        .addOperation(operation)
        .addMemo(Memo.text('Payment for invoice #1234'))
        .addTimeBounds(timeBounds)
        .setMaxOperationFee(200)
        .build();
    transaction.sign(keyPair, Network.TESTNET);
    final response = await _sdk.submitTransaction(transaction);

    expect(response.success, isTrue);
    final details = await readIngested(
      () => _sdk.transactions.transaction(response.hash!),
    );
    expect((details.memo as MemoText).text, 'Payment for invoice #1234');
    final shownBounds = details.preconditions!.timeBounds!;
    expect(shownBounds.minTime, '0');
    expect(shownBounds.maxTime, '${now + 300}');
    expect(details.maxFee, 200);
  });

  // documentation/sdk-usage.md, "Fee Bump Transactions"
  test('lets another account pay the fee', () async {
    final userKeyPair = KeyPair.random();
    final feePayerKeyPair = KeyPair.random();
    final first = KeyPair.random();
    final second = KeyPair.random();
    await fundAll(_sdk, [userKeyPair, feePayerKeyPair, first, second]);

    final userAccount = await _sdk.accounts.account(userKeyPair.accountId);
    final innerTransaction = TransactionBuilder(userAccount)
        .addOperation(
          PaymentOperationBuilder(first.accountId, Asset.NATIVE, '10').build(),
        )
        .addOperation(
          PaymentOperationBuilder(second.accountId, Asset.NATIVE, '20').build(),
        )
        .build();
    innerTransaction.sign(userKeyPair, Network.TESTNET);
    final feeBumpTx = FeeBumpTransactionBuilder(
      innerTransaction,
    ).setBaseFee(300).setFeeAccount(feePayerKeyPair.accountId).build();
    feeBumpTx.sign(feePayerKeyPair, Network.TESTNET);
    final response = await _sdk.submitFeeBumpTransaction(feeBumpTx);

    expect(response.success, isTrue);
    final details = await readIngested(
      () => _sdk.transactions.transaction(response.hash!),
    );
    expect(details.feeAccount, feePayerKeyPair.accountId);
    expect(
      details.innerTransaction!.hash,
      Util.bytesToHex(innerTransaction.hash(Network.TESTNET)),
    );
    // 300 stroops for each of the two operations and for the fee bump itself.
    expect(details.maxFee, 900);
    final user = await readIngested(
      () => _sdk.accounts.account(userKeyPair.accountId),
      ledgerOf: (account) => account.lastModifiedLedger,
      atLeast: response.ledger!,
    );
    expect(balanceOf(user, Asset.NATIVE)!.balance, '9970.0000000');
  });

  // documentation/sdk-usage.md, "Bump Sequence"
  test('raises the sequence number of an account', () async {
    final keyPair = await _fundedKeyPair();

    final account = await _sdk.accounts.account(keyPair.accountId);
    final currentSequence = account.sequenceNumber;
    final bumpOp = BumpSequenceOperationBuilder(
      currentSequence + BigInt.from(100),
    ).build();

    final bump = await submit(
      _sdk,
      [bumpOp],
      source: account,
      signers: [keyPair],
    );
    final bumped = await readIngested(
      () => _sdk.accounts.account(keyPair.accountId),
      ledgerOf: (account) => account.lastModifiedLedger,
      atLeast: bump.ledger,
    );
    expect(bumped.sequenceNumber, currentSequence + BigInt.from(100));
  });

  // documentation/sdk-usage.md, "Sponsor Account Creation"
  test('sponsors a new account without XLM', () async {
    final sponsorKeyPair = await _fundedKeyPair();
    final newAccountKeyPair = KeyPair.random();
    final newAccountId = newAccountKeyPair.accountId;

    final sponsorAccount = await _sdk.accounts.account(
      sponsorKeyPair.accountId,
    );
    final transaction = TransactionBuilder(sponsorAccount)
        .addOperation(
          BeginSponsoringFutureReservesOperationBuilder(newAccountId).build(),
        )
        .addOperation(CreateAccountOperationBuilder(newAccountId, '0').build())
        .addOperation(
          EndSponsoringFutureReservesOperationBuilder()
              .setSourceAccount(newAccountId)
              .build(),
        )
        .build();
    transaction.sign(sponsorKeyPair, Network.TESTNET);
    transaction.sign(newAccountKeyPair, Network.TESTNET);
    final response = await _sdk.submitTransaction(transaction);

    expect(response.success, isTrue);
    final newAccount = await readIngested(
      () => _sdk.accounts.account(newAccountId),
    );
    expect(newAccount.sponsor, sponsorKeyPair.accountId);
    expect(balanceOf(newAccount, Asset.NATIVE)!.balance, '0.0000000');
  });
}

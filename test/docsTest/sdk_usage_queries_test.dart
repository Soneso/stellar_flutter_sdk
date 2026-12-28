@Timeout(Duration(minutes: 3))
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../integration/horizon_test_support.dart';

final _sdk = StellarSDK.TESTNET;

/// What the queries of this file ask for: an account that issues an asset, the
/// holder of the asset and the transactions between the two.
typedef _History = ({
  String accountId,
  String signerId,
  String holderId,
  String assetCode,

  /// The sequence number of the account before its first transaction.
  BigInt startSequence,

  /// The successful transactions of the account, oldest first. The first one
  /// sets up the account and pays 1000 of the asset to the holder. The next
  /// ones pay 10 XLM to the holder, 20 XLM back and 30 XLM to the holder.
  List<TransactionResponse> successful,

  /// A payment to an account that does not exist, sent as the third one.
  String failedHash,
});

/// Made by the test that needs it first.
final Future<_History> _sharedHistory = _makeHistory();

Future<_History> _makeHistory() async {
  final (account, holder) = await twoFundedKeyPairs(_sdk);
  final accountId = account.accountId;
  final holderId = holder.accountId;
  final signerId = KeyPair.random().accountId;
  // A random code of twelve characters, so no other issuer has it.
  final assetCode = signerId.substring(1, 13);
  final asset = Asset.createNonNativeAsset(assetCode, accountId);
  final source = await _sdk.accounts.account(accountId);
  final startSequence = source.sequenceNumber;

  final setup = await submit(
    _sdk,
    [
      ManageDataOperationBuilder('config', utf8.encode('production')).build(),
      SetOptionsOperationBuilder()
          .setSigner(KeyPair.fromAccountId(signerId).xdrSignerKey, 1)
          .build(),
      ChangeTrustOperationBuilder(
        asset,
        '10000',
      ).setSourceAccount(holderId).build(),
      PaymentOperationBuilder(holderId, asset, '1000').build(),
    ],
    source: source,
    signers: [account, holder],
  );
  final firstPayment = await submit(
    _sdk,
    [PaymentOperationBuilder(holderId, Asset.NATIVE, '10').build()],
    source: source,
    signers: [account],
  );

  final failing = TransactionBuilder(source)
      .addOperation(
        PaymentOperationBuilder(
          KeyPair.random().accountId,
          Asset.NATIVE,
          '1',
        ).build(),
      )
      .build();
  failing.sign(account, Network.TESTNET);
  final failedHash = Util.bytesToHex(failing.hash(Network.TESTNET));
  final failure = await _sdk.submitTransaction(failing);
  expect(failure.extras?.resultCodes?.operationsResultCodes, [
    'op_no_destination',
  ]);

  final refund = await submit(
    _sdk,
    [
      PaymentOperationBuilder(
        accountId,
        Asset.NATIVE,
        '20',
      ).setSourceAccount(holderId).build(),
    ],
    source: source,
    signers: [account, holder],
  );
  final lastPayment = await submit(
    _sdk,
    [PaymentOperationBuilder(holderId, Asset.NATIVE, '30').build()],
    source: source,
    signers: [account],
  );
  await readIngested(() => _sdk.transactions.transaction(lastPayment.hash));
  return (
    accountId: accountId,
    signerId: signerId,
    holderId: holderId,
    assetCode: assetCode,
    startSequence: startSequence,
    successful: [setup, firstPayment, refund, lastPayment],
    failedHash: failedHash,
  );
}

void main() {
  // documentation/sdk-usage.md, "Get Single Account", "Query by Signer",
  // "Query by Asset", "Get Account Data Entry"
  test('finds accounts and reads a data entry', () async {
    final history = await _sharedHistory;
    final accountId = history.accountId;

    final account = await _sdk.accounts.account(accountId);
    // The failed transaction uses up a sequence number too.
    expect(account.sequenceNumber, history.startSequence + BigInt.from(5));
    // The data entry and the second signer.
    expect(account.subentryCount, 2);

    final bySigner = await _sdk.accounts
        .forSigner(history.signerId)
        .limit(50)
        .order(RequestBuilderOrder.DESC)
        .execute();
    expect(bySigner.records.map((account) => account.accountId), [accountId]);

    final asset = Asset.createNonNativeAsset(history.assetCode, accountId);
    final byAsset = await _sdk.accounts.forAsset(asset).execute();
    expect(byAsset.records.map((account) => account.accountId), [
      history.holderId,
    ]);

    final data = await _sdk.accounts.accountData(accountId, 'config');
    expect(data.value, base64Encode(utf8.encode('production')));
  });

  // documentation/sdk-usage.md, "Get Single Transaction",
  // "Transactions for Account", "Include Failed Transactions",
  // "Get Single Operation", "Operations for Account",
  // "Operations in Transaction", "Handling Operation Types", "Effect Queries",
  // "Ledger & Payment Queries"
  test('reads the history of an account', () async {
    final history = await _sharedHistory;
    final accountId = history.accountId;
    final holderId = history.holderId;
    final [setup, firstPayment, refund, lastPayment] = history.successful;
    // The first operation of a transaction has the ID after that of the
    // transaction.
    final lastPaymentId =
        '${BigInt.parse(lastPayment.pagingToken) + BigInt.one}';

    final tx = await _sdk.transactions.transaction(setup.hash);
    expect(tx.ledger, setup.ledger);
    expect(tx.operationCount, 4);
    // 100 stroops for each operation.
    expect(tx.feeCharged, 400);

    // Friendbot is the source of the transaction that created the account.
    Iterable<TransactionResponse> sentBy(Page<TransactionResponse> page) =>
        page.records.where((tx) => tx.sourceAccount == accountId);
    final txPage = await _sdk.transactions
        .forAccount(accountId)
        .limit(20)
        .order(RequestBuilderOrder.DESC)
        .execute();
    expect(
      sentBy(txPage).map((tx) => tx.hash),
      history.successful.reversed.map((tx) => tx.hash),
    );
    final withFailed = await _sdk.transactions
        .forAccount(accountId)
        .includeFailed(true)
        .execute();
    expect(sentBy(withFailed).map((tx) => (tx.hash, tx.successful)), [
      (setup.hash, true),
      (firstPayment.hash, true),
      (history.failedHash, false),
      (refund.hash, true),
      (lastPayment.hash, true),
    ]);

    final operation = await _sdk.operations.operation(lastPaymentId);
    expect(operation.transactionHash, lastPayment.hash);
    final accountOperations = await _sdk.operations
        .forAccount(accountId)
        .limit(50)
        .order(RequestBuilderOrder.DESC)
        .execute();
    expect(accountOperations.records.first.id, lastPaymentId);
    expect(accountOperations.records.map((op) => op.type), [
      'payment',
      'payment',
      'payment',
      'payment',
      'set_options',
      'manage_data',
      'create_account',
    ]);
    final setupOperations = await _sdk.operations
        .forTransaction(setup.hash)
        .execute();
    expect(setupOperations.records.map((op) => op.type), [
      'manage_data',
      'set_options',
      'change_trust',
      'payment',
    ]);

    final handled = <String>[];
    final opsPage = await _sdk.operations.forAccount(holderId).execute();
    for (final op in opsPage.records) {
      if (op is PaymentOperationResponse) {
        handled.add('Payment: ${op.amount} to ${op.to}');
      } else if (op is CreateAccountOperationResponse) {
        handled.add('Account created: ${op.account}');
      } else if (op is ChangeTrustOperationResponse) {
        handled.add('Trustline changed for: ${op.assetCode}');
      }
    }
    expect(handled, [
      'Account created: $holderId',
      'Trustline changed for: ${history.assetCode}',
      'Payment: 1000.0000000 to $holderId',
      'Payment: 10.0000000 to $holderId',
      'Payment: 20.0000000 to $accountId',
      'Payment: 30.0000000 to $holderId',
    ]);

    final accountEffects = await _sdk.effects
        .forAccount(accountId)
        .limit(50)
        .execute();
    expect(accountEffects.records.map((effect) => effect.type), [
      'account_created',
      // The key of the account itself.
      'signer_created',
      'data_created',
      'signer_created',
      'account_debited',
      'account_debited',
      'account_credited',
      'account_debited',
    ]);
    final operationEffects = await _sdk.effects
        .forOperation(lastPaymentId)
        .execute();
    expect(operationEffects.records.map((effect) => effect.type), [
      'account_credited',
      'account_debited',
    ]);

    final ledger = await _sdk.ledgers.ledger(lastPayment.ledger);
    expect(ledger.sequence, lastPayment.ledger);
    expect(ledger.closedAt, lastPayment.createdAt);
    final ledgersPage = await _sdk.ledgers
        .limit(10)
        .order(RequestBuilderOrder.DESC)
        .execute();
    final newestSequence = ledgersPage.records.first.sequence;
    expect(newestSequence, greaterThanOrEqualTo(lastPayment.ledger));
    expect(ledgersPage.records.map((ledger) => ledger.sequence), [
      for (var age = 0; age < 10; age++) newestSequence - age,
    ]);

    final paymentsPage = await _sdk.payments.forAccount(accountId).execute();
    expect(
      paymentsPage.records.map(
        (op) => op is PaymentOperationResponse ? op.amount : op.type,
      ),
      [
        'create_account',
        '1000.0000000',
        '10.0000000',
        '20.0000000',
        '30.0000000',
      ],
    );
  });

  // documentation/sdk-usage.md, "Find by Code", "Find by Issuer"
  test('finds an asset with its holders and supply', () async {
    final history = await _sharedHistory;
    final byCode = await _sdk.assets
        .assetCode(history.assetCode)
        .limit(20)
        .execute();
    final byIssuer = await _sdk.assets.assetIssuer(history.accountId).execute();

    for (final page in [byCode, byIssuer]) {
      final asset = page.records.single;
      expect(asset.assetCode, history.assetCode);
      expect(asset.assetIssuer, history.accountId);
      expect(asset.accounts.authorized, 1);
      expect(asset.balances.authorized, '1000.0000000');
    }
  });

  // documentation/sdk-usage.md, "Pagination"
  test('gets the next page with the cursor of the last record', () async {
    final history = await _sharedHistory;
    final [oldest, older, newer, newest] = [
      for (final tx in history.successful) tx.hash,
    ];

    final page = await _sdk.transactions
        .forAccount(history.accountId)
        .limit(2)
        .order(RequestBuilderOrder.DESC)
        .execute();
    expect(page.records.map((tx) => tx.hash), [newest, newer]);

    final nextPage = await _sdk.transactions
        .forAccount(history.accountId)
        .limit(2)
        .order(RequestBuilderOrder.DESC)
        .cursor(page.records.last.pagingToken)
        .execute();
    expect(nextPage.records.map((tx) => tx.hash), [older, oldest]);
  });
}

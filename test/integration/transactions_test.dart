@Timeout(Duration(minutes: 5))
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../tests_util.dart';
import 'horizon_test_support.dart';

/// The signature of [signer] for [transaction] as Horizon writes it.
String _signature(KeyPair signer, AbstractTransaction transaction) =>
    base64Encode(signer.sign(transaction.hash(Network.TESTNET)));

/// The whole seconds of [time] since 1970, the unit of the network.
int _epochSeconds(DateTime time) =>
    time.millisecondsSinceEpoch ~/ Duration.millisecondsPerSecond;

void main() {
  final sdk = StellarSDK.TESTNET;

  test('a transaction of two signers is sent as an envelope', () async {
    final (first, second) = await twoFundedKeyPairs(sdk);
    final firstId = first.accountId;
    final secondId = second.accountId;
    final account = await sdk.accounts.account(firstId);
    final sequenceNumber = account.sequenceNumber + BigInt.one;
    final memo = Memo.text('two signers');
    final transaction = TransactionBuilder(account)
        .addOperation(
          PaymentOperationBuilder(secondId, Asset.NATIVE, '1.5').build(),
        )
        .addOperation(
          PaymentOperationBuilder(
            firstId,
            Asset.NATIVE,
            '3.5',
          ).setSourceAccount(secondId).build(),
        )
        .addMemo(memo)
        .setMaxOperationFee(300)
        .build();
    transaction.sign(first, Network.TESTNET);
    transaction.sign(second, Network.TESTNET);
    final envelope = transaction.toEnvelopeXdrBase64();
    final hash = Util.bytesToHex(transaction.hash(Network.TESTNET));

    final answer = await sdk.submitTransactionEnvelopeXdrBase64(envelope);
    expect(answer.success, isTrue);
    expect(answer.hash, hash);
    final details = await readIngested(
      () => sdk.transactions.transaction(hash),
    );
    expect(details.hash, hash);
    expect(details.successful, isTrue);
    expect(details.sourceAccount, firstId);
    expect(BigInt.from(details.sourceAccountSequence), sequenceNumber);
    expect(details.operationCount, 2);
    expect(details.feeAccount, firstId);
    // The fees of a transaction are the ones per operation times their number,
    // and the network takes at least 100 stroops for each.
    expect(details.maxFee, 600);
    expect(details.feeCharged, answer.successfulTransaction!.feeCharged);
    expect(details.feeCharged, inInclusiveRange(200, 600));
    expect(details.signatures, [
      _signature(first, transaction),
      _signature(second, transaction),
    ]);
    expect(details.memo, memo);
    expect(details.envelopeXdr, envelope);

    // A page starts after its cursor, so this one starts with the own record.
    final cursor = BigInt.parse(details.pagingToken) - BigInt.one;
    final byLedger = await sdk.transactions
        .forLedger(details.ledger)
        .cursor('$cursor')
        .limit(1)
        .execute();
    expect(byLedger.records.map((record) => record.hash), [hash]);

    final firstPage = await sdk.transactions
        .forAccount(firstId)
        .order(RequestBuilderOrder.DESC)
        .limit(1)
        .execute();
    expect(firstPage.records.map((record) => record.hash), [hash]);
    final secondPage = (await firstPage.getNextPage(sdk.httpClient))!;
    final oldestOperations = await sdk.operations
        .forAccount(firstId)
        .order(RequestBuilderOrder.ASC)
        .limit(1)
        .execute();
    final creation =
        oldestOperations.records.single as CreateAccountOperationResponse;
    expect(creation.account, firstId);
    expect(secondPage.records.map((record) => record.hash), [
      creation.transactionHash,
    ]);
  });

  test('a transaction meets every precondition and returns it', () async {
    final keyPair = KeyPair.random();
    await fundTestAccountAndAwaitVisibility(keyPair.accountId, horizon: sdk);
    final account = await sdk.accounts.account(keyPair.accountId);
    final operation = BumpSequenceOperationBuilder(BigInt.zero).build();
    final previous = await submit(
      sdk,
      [operation],
      source: account,
      signers: [keyPair],
    );
    final previousSequenceNumber = account.sequenceNumber;

    // The network compares age and ledger gap with the last change of the
    // sequence number and counts the age in whole seconds, so the wait goes by
    // the close time. A ledger that closed later is a later ledger too.
    await readIngested(
      () => sdk.ledgers.order(RequestBuilderOrder.DESC).limit(1).execute(),
      ledgerOf: (page) =>
          _epochSeconds(DateTime.parse(page.records.single.closedAt)),
      atLeast: _epochSeconds(DateTime.parse(previous.createdAt)) + 1,
    );

    final now = _epochSeconds(DateTime.now());
    final minTime = now - 3600;
    final maxTime = now + 3600;
    final maxLedger = previous.ledger + 100000;
    final preimage = utf8.encode('preimage');
    final signerHash = Util.hash(preimage);
    final transaction = TransactionBuilder(account)
        .addOperation(operation)
        .addPreconditions(
          TransactionPreconditions()
            ..timeBounds = TimeBounds(minTime, maxTime)
            ..ledgerBounds = LedgerBounds(previous.ledger, maxLedger)
            ..minSeqNumber = previousSequenceNumber
            ..minSeqAge = 1
            ..minSeqLedgerGap = 1
            ..extraSigners = [SignerKey.sha256Hash(signerHash)],
        )
        .build();
    transaction.sign(keyPair, Network.TESTNET);
    transaction.signHash(preimage);
    final hash = Util.bytesToHex(transaction.hash(Network.TESTNET));
    final answer = await sdk.submitTransaction(transaction);
    expect(answer.success, isTrue);
    expect(answer.hash, hash);

    final details = await readIngested(
      () => sdk.transactions.transaction(hash),
    );
    final preconditions = details.preconditions!;
    expect(preconditions.timeBounds!.minTime, '$minTime');
    expect(preconditions.timeBounds!.maxTime, '$maxTime');
    expect(preconditions.ledgerBounds!.minLedger, previous.ledger);
    expect(preconditions.ledgerBounds!.maxLedger, maxLedger);
    expect(preconditions.minAccountSequence, '$previousSequenceNumber');
    expect(preconditions.minAccountSequenceAge, '1');
    expect(preconditions.minAccountSequenceLedgerGap, 1);
    expect(preconditions.extraSigners, [StrKey.encodeSha256Hash(signerHash)]);
  });

  test('the payer of a fee bump pays the fee of another account', () async {
    final payer = KeyPair.random();
    final payerId = payer.accountId;
    final ((sender, receiver), _) = await (
      twoFundedKeyPairs(sdk),
      fundTestAccountAndAwaitVisibility(payerId, horizon: sdk),
    ).wait;
    final senderId = sender.accountId;
    final senderAccount = await sdk.accounts.account(senderId);
    final payerAccount = await sdk.accounts.account(payerId);

    final inner = TransactionBuilder(senderAccount)
        .addOperation(
          PaymentOperationBuilder(
            receiver.accountId,
            Asset.NATIVE,
            '1.5',
          ).build(),
        )
        .setMaxOperationFee(100)
        .build();
    inner.sign(sender, Network.TESTNET);
    const payerMuxedId = '9919191919';
    final muxedPayer = MuxedAccount(payerId, BigInt.parse(payerMuxedId));
    // The network counts a fee bump as one more operation, so 200 per operation
    // are 400 at most.
    final feeBump = FeeBumpTransactionBuilder(
      inner,
    ).setBaseFee(200).setMuxedFeeAccount(muxedPayer).build();
    feeBump.sign(payer, Network.TESTNET);
    final outerHash = Util.bytesToHex(feeBump.hash(Network.TESTNET));
    final answer = await sdk.submitFeeBumpTransaction(feeBump);
    expect(answer.success, isTrue);
    expect(answer.hash, outerHash);
    final feeCharged = answer.successfulTransaction!.feeCharged;

    final innerHash = Util.bytesToHex(inner.hash(Network.TESTNET));
    final outerSignature = _signature(payer, feeBump);
    final innerSignature = _signature(sender, inner);
    for (final (hash, signature) in [
      (outerHash, outerSignature),
      (innerHash, innerSignature),
    ]) {
      final details = await readIngested(
        () => sdk.transactions.transaction(hash),
      );
      expect(details.id, hash);
      expect(details.hash, hash);
      expect(details.signatures, [signature]);
      expect(details.sourceAccount, senderId);
      expect(details.feeAccount, payerId);
      expect(details.feeAccountMuxed, muxedPayer.accountId);
      expect(details.feeAccountMuxedId, payerMuxedId);
      expect(details.maxFee, 400);
      expect(details.feeCharged, feeCharged);
      expect(details.feeBumpTransaction!.hash, outerHash);
      expect(details.feeBumpTransaction!.signatures, [outerSignature]);
      expect(details.innerTransaction!.hash, innerHash);
      expect(details.innerTransaction!.maxFee, 100);
      expect(details.innerTransaction!.signatures, [innerSignature]);
    }

    for (final (before, spent) in [
      (senderAccount, Util.decimalStringToStroops('1.5')),
      (payerAccount, BigInt.from(feeCharged)),
    ]) {
      final after = await readIngested(
        () => sdk.accounts.account(before.accountId),
        ledgerOf: (account) => account.lastModifiedLedger,
        atLeast: answer.ledger!,
      );
      expect(nativeStroops(after), nativeStroops(before) - spent);
    }
  });
}

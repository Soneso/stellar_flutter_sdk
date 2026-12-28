@Timeout(Duration(minutes: 5))
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import 'horizon_test_support.dart';

void main() {
  final sdk = StellarSDK.TESTNET;

  test('payments keep the muxed accounts they were sent with', () async {
    final (sender, receiver) = await twoFundedKeyPairs(sdk);
    final senderId = sender.accountId;
    final receiverId = receiver.accountId;
    final iom = AssetTypeCreditAlphaNum4('IOM', senderId);
    final receiverAccount = await sdk.accounts.account(receiverId);
    final trust = await submit(
      sdk,
      [
        ChangeTrustOperationBuilder(
          iom,
          ChangeTrustOperationBuilder.MAX_LIMIT,
        ).build(),
      ],
      source: receiverAccount,
      signers: [receiver],
    );

    const sourceMuxedId = '1278881';
    // The largest ID.
    const operationSourceMuxedId = '18446744073709551615';
    const destinationMuxedId = '9919191919';
    final source = MuxedAccount(senderId, BigInt.parse(sourceMuxedId));
    final operationSource = MuxedAccount(
      senderId,
      BigInt.parse(operationSourceMuxedId),
    );
    final destination = MuxedAccount(
      receiverId,
      BigInt.parse(destinationMuxedId),
    );
    final senderAccount = await sdk.accounts.account(senderId);
    final transaction = await submit(
      sdk,
      [
        PaymentOperationBuilder.forMuxedDestinationAccount(
          destination,
          Asset.NATIVE,
          '1.5',
        ).build(),
        PaymentOperationBuilder.forMuxedDestinationAccount(
          destination,
          iom,
          '2.5',
        ).setMuxedSourceAccount(operationSource).build(),
      ],
      source: Account(
        senderId,
        senderAccount.sequenceNumber,
        muxedAccountMed25519Id: source.id,
      ),
      signers: [sender],
    );
    final receiverAfter = await readIngested(
      () => sdk.accounts.account(receiverId),
      ledgerOf: (account) => account.lastModifiedLedger,
      atLeast: transaction.ledger,
    );

    final byHash = await sdk.transactions.transaction(transaction.hash);
    final newest = await sdk.transactions
        .forAccount(senderId)
        .order(RequestBuilderOrder.DESC)
        .limit(1)
        .execute();
    for (final record in [transaction, byHash, newest.records.single]) {
      expect(record.hash, transaction.hash);
      expect(record.sourceAccount, senderId);
      expect(record.sourceAccountMuxed, source.accountId);
      expect(record.sourceAccountMuxedId, sourceMuxedId);
    }

    final byTransaction = await sdk.payments
        .forTransaction(transaction.hash)
        .order(RequestBuilderOrder.ASC)
        .execute();
    expect(byTransaction.records.map((payment) => payment.type), [
      'payment',
      'payment',
    ]);
    final [
      nativePayment as PaymentOperationResponse,
      iomPayment as PaymentOperationResponse,
    ] = byTransaction.records;
    expect(nativePayment.asset, Asset.NATIVE);
    expect(nativePayment.amount, '1.5000000');
    expect(nativePayment.fromMuxed, source.accountId);
    expect(nativePayment.fromMuxedId, sourceMuxedId);
    expect(iomPayment.asset, iom);
    expect(iomPayment.amount, '2.5000000');
    expect(iomPayment.fromMuxed, operationSource.accountId);
    expect(iomPayment.fromMuxedId, operationSourceMuxedId);
    for (final payment in [nativePayment, iomPayment]) {
      expect(payment.from, senderId);
      expect(payment.to, receiverId);
      expect(payment.toMuxed, destination.accountId);
      expect(payment.toMuxedId, destinationMuxedId);
    }

    final byAccount = await sdk.payments
        .forAccount(receiverId)
        .order(RequestBuilderOrder.ASC)
        .execute();
    final creation = byAccount.records.first as CreateAccountOperationResponse;
    expect(creation.account, receiverId);
    expect(byAccount.records.skip(1).map((payment) => payment.id), [
      nativePayment.id,
      iomPayment.id,
    ]);
    // A page starts after its cursor, so this one starts with the own payment.
    final cursor = BigInt.parse(nativePayment.pagingToken) - BigInt.one;
    final byLedger = await sdk.payments
        .forLedger(transaction.ledger)
        .cursor('$cursor')
        .limit(1)
        .execute();
    expect(byLedger.records.map((payment) => payment.id), [nativePayment.id]);

    expect(
      nativeStroops(receiverAfter),
      nativeStroops(receiverAccount) -
          BigInt.from(trust.feeCharged) +
          Util.decimalStringToStroops('1.5'),
    );
    expect(balanceOf(receiverAfter, iom)!.balance, '2.5000000');
  });

  test('a payment without the memo its receiver requires is refused', () async {
    final (sender, receiver) = await twoFundedKeyPairs(sdk);
    final receiverId = receiver.accountId;
    const memoRequired = 'config.memo_required';
    await submit(
      sdk,
      [ManageDataOperationBuilder(memoRequired, utf8.encode('1')).build()],
      source: await sdk.accounts.account(receiverId),
      signers: [receiver],
    );
    await readIngested(
      () => sdk.accounts.accountData(receiverId, memoRequired),
    );

    final account = await sdk.accounts.account(sender.accountId);
    final toSender = PaymentOperationBuilder(
      sender.accountId,
      Asset.NATIVE,
      '1.5',
    ).build();
    final toReceiver = PaymentOperationBuilder(
      receiverId,
      Asset.NATIVE,
      '1.5',
    ).build();
    // The SDK refuses before it submits, so the sequence number stays free. The
    // copy keeps it unchanged in the account object of the accepted payments.
    final refused = TransactionBuilder(
      Account(sender.accountId, account.sequenceNumber),
    ).addOperation(toSender).addOperation(toReceiver).build();
    refused.sign(sender, Network.TESTNET);
    final throwsMemoRequired = throwsA(
      isA<AccountRequiresMemoException>()
          .having((error) => error.accountId, 'accountId', receiverId)
          .having((error) => error.operationIndex, 'operationIndex', 1),
    );
    await expectLater(sdk.submitTransaction(refused), throwsMemoRequired);
    await expectLater(sdk.checkMemoRequired(refused), throwsMemoRequired);

    await submit(
      sdk,
      [toReceiver],
      source: account,
      signers: [sender],
      memo: Memo.text('sep-29'),
    );

    // The network does not enforce the memo.
    final unchecked = TransactionBuilder(
      account,
    ).addOperation(toReceiver).build();
    unchecked.sign(sender, Network.TESTNET);
    final answer = await sdk.submitTransaction(
      unchecked,
      skipMemoRequiredCheck: true,
    );
    expect(answer.success, isTrue);
  });

  test('a text memo keeps bytes that are not UTF-8', () async {
    final (sender, receiver) = await twoFundedKeyPairs(sdk);
    final memoBytes = Uint8List.fromList([0xff, 0xfe, 0x20, 0x61, 0x62, 0x63]);
    final transaction =
        TransactionBuilder(await sdk.accounts.account(sender.accountId))
            .addOperation(
              PaymentOperationBuilder(
                receiver.accountId,
                Asset.NATIVE,
                '1.5',
              ).build(),
            )
            .addMemo(MemoText.fromBytes(memoBytes))
            .build();
    transaction.sign(sender, Network.TESTNET);
    final envelope = transaction.toEnvelopeXdrBase64();
    final hash = Util.bytesToHex(transaction.hash(Network.TESTNET));

    final answer = await sdk.submitTransaction(transaction);
    expect(answer.success, isTrue);
    expect(answer.hash, hash);

    final record = await readIngested(() => sdk.transactions.transaction(hash));
    expect(record.hash, hash);
    expect(record.envelopeXdr, envelope);
    expect(record.memoBytes, base64Encode(memoBytes));
    expect((record.memo as MemoText).bytes, memoBytes);

    final imported = AbstractTransaction.fromEnvelopeXdrString(
      record.envelopeXdr,
    );
    expect(imported.toEnvelopeXdrBase64(), envelope);
    expect(Util.bytesToHex(imported.hash(Network.TESTNET)), hash);
  });
}

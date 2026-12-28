import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../expectations.dart';

void main() {
  // documentation/sep/sep-11.md, "Quick Example"
  test('converts an envelope to Txrep and back', () {
    const xdrBase64 =
        'AAAAAgAAAAArFkuQQ4QuQY6SkLc5xxSdwpFOvl7VqKVvrfkPSqB+0AAAAGQApSmNAAAAAQAAAAEAAAAAW4nJgAAAAABdav0AAAAAAQAAABZFbmpveSB0aGlzIHRyYW5zYWN0aW9uAAAAAAABAAAAAAAAAAEAAAAAQF827djPIu+/gHK5hbakwBVRw03TjBN6yNQNQCzR97QAAAABVVNEAAAAAAAyUlQyIZKfbs+tUWuvK7N0nGSCII0/Go1/CpHXNW3tCwAAAAAX15OgAAAAAAAAAAFKoH7QAAAAQN77Tx+tHCeTJ7Va8YT9zd9z9Peoy0Dn5TSnHXOgUSS6Np23ptMbR8r9EYWSJGqFdebCSauU7Ddo3ttikiIc5Qw=';
    const expectedTxRep = '''
type: ENVELOPE_TYPE_TX
tx.sourceAccount: GAVRMS4QIOCC4QMOSKILOOOHCSO4FEKOXZPNLKFFN6W7SD2KUB7NBPLN
tx.fee: 100
tx.seqNum: 46489056724385793
tx.cond.type: PRECOND_TIME
tx.cond.timeBounds.minTime: 1535756672
tx.cond.timeBounds.maxTime: 1567292672
tx.memo.type: MEMO_TEXT
tx.memo.text: "Enjoy this transaction"
tx.operations.len: 1
tx.operations[0].sourceAccount._present: false
tx.operations[0].body.type: PAYMENT
tx.operations[0].body.paymentOp.destination: GBAF6NXN3DHSF357QBZLTBNWUTABKUODJXJYYE32ZDKA2QBM2H33IK6O
tx.operations[0].body.paymentOp.asset: USD:GAZFEVBSEGJJ63WPVVIWXLZLWN2JYZECECGT6GUNP4FJDVZVNXWQWMYI
tx.operations[0].body.paymentOp.amount: 400004000
tx.ext.v: 0
signatures.len: 1
signatures[0].hint: 4aa07ed0
signatures[0].signature: defb4f1fad1c279327b55af184fdcddf73f4f7a8cb40e7e534a71d73a05124ba369db7a6d31b47cafd118592246a8575e6c249ab94ec3768dedb6292221ce50c''';

    final txRep = TxRep.fromTransactionEnvelopeXdrBase64(xdrBase64);

    expect(txRep, expectedTxRep);
    expect(TxRep.transactionEnvelopeXdrBase64FromTxRep(txRep), xdrBase64);
  });

  // documentation/sep/sep-11.md, "Standard transaction"
  test('converts a transaction that the SDK built', () {
    final sourceKeyPair = KeyPair.random();
    final sourceAccount = Account(sourceKeyPair.accountId, BigInt.from(41));
    final payment = PaymentOperationBuilder(
      'GDGUF4SCNINRDCRUIVOMDYGIMXOWVP3ZLMTL2OGQIWMFDDSECZSFQMQV',
      Asset.NATIVE,
      '100',
    ).build();
    final transaction = TransactionBuilder(
      sourceAccount,
    ).addOperation(payment).addMemo(MemoText('Test payment')).build();
    transaction.sign(sourceKeyPair, Network.TESTNET);

    final txRep = TxRep.fromTransactionEnvelopeXdrBase64(
      transaction.toEnvelopeXdrBase64(),
    );

    expect(
      txRep,
      startsWith('''
type: ENVELOPE_TYPE_TX
tx.sourceAccount: ${sourceKeyPair.accountId}
tx.fee: 100
tx.seqNum: 42
tx.cond.type: PRECOND_NONE
tx.memo.type: MEMO_TEXT
tx.memo.text: "Test payment"
tx.operations.len: 1
tx.operations[0].sourceAccount._present: false
tx.operations[0].body.type: PAYMENT
tx.operations[0].body.paymentOp.destination: GDGUF4SCNINRDCRUIVOMDYGIMXOWVP3ZLMTL2OGQIWMFDDSECZSFQMQV
tx.operations[0].body.paymentOp.asset: XLM
tx.operations[0].body.paymentOp.amount: 1000000000
tx.ext.v: 0
signatures.len: 1
'''),
    );
    final readBack = AbstractTransaction.fromEnvelopeXdrString(
      TxRep.transactionEnvelopeXdrBase64FromTxRep(txRep),
    );
    expectSignedBy(readBack, [sourceKeyPair]);
  });

  // documentation/sep/sep-11.md, "Fee bump transaction"
  test('converts a fee bump transaction', () {
    const feeBumpXdr =
        'AAAABQAAAABkfT0dQuoYYNgStwXg4RJV62+W1uApFc4NpBdc2iHu6AAAAAAAAAGQAAAAAgAAAAAx5Qe+wF5jJp3kYrOZ2zBOQOcTHjtRBuR/GrBTLYydyQAAAGQAAVlhAAAAAQAAAAEAAAAAAAAAAAAAAAAAAAAAAAAAAQAAAAVoZWxsbwAAAAAAAAEAAAAAAAAAAAAAAABkfT0dQuoYYNgStwXg4RJV62+W1uApFc4NpBdc2iHu6AAAAAAL68IAAAAAAAAAAAEtjJ3JAAAAQFzU5qFDIaZRUzUxf0BrRO2abx0PuMn3WKM7o8NXZvmB7K0zvS+HBlmDo2P/M3IZpF5Riax21neE0N9/WiHRuAoAAAAAAAAAAdoh7ugAAABARiKZWxfy8ZOPRj6yZRTKXAp1Aw6SoEn5OvnFbOmVztZtSRUaVOaCnBpdDWFBNJ6xBwsm7lMxvomMaOyNM3T/Bg==';

    final txRep = TxRep.fromTransactionEnvelopeXdrBase64(feeBumpXdr);

    expect(txRep.split('\n').take(6), [
      'type: ENVELOPE_TYPE_TX_FEE_BUMP',
      'feeBump.tx.feeSource: GBSH2PI5ILVBQYGYCK3QLYHBCJK6W34W23QCSFOOBWSBOXG2EHXOQIV3',
      'feeBump.tx.fee: 400',
      'feeBump.tx.innerTx.type: ENVELOPE_TYPE_TX',
      'feeBump.tx.innerTx.tx.sourceAccount: GAY6KB56YBPGGJU54RRLHGO3GBHEBZYTDY5VCBXEP4NLAUZNRSO4SSMH',
      'feeBump.tx.innerTx.tx.fee: 100',
    ]);
  });

  // documentation/sep/sep-11.md, "Error handling"
  test('refuses invalid input', () {
    expect(
      () => TxRep.fromTransactionEnvelopeXdrBase64('not-valid-base64!'),
      throwsFormatException,
    );
    expect(
      () => TxRep.transactionEnvelopeXdrBase64FromTxRep(
        'this is not valid txrep',
      ),
      throwsWithText('unsupported or missing TxRep type: null'),
    );

    const incompleteTxrep = '''type: ENVELOPE_TYPE_TX
tx.sourceAccount: GAVRMS4QIOCC4QMOSKILOOOHCSO4FEKOXZPNLKFFN6W7SD2KUB7NBPLN''';
    expect(
      () => TxRep.transactionEnvelopeXdrBase64FromTxRep(incompleteTxrep),
      throwsWithText('missing tx.fee'),
    );

    const badAccountTxrep = '''type: ENVELOPE_TYPE_TX
tx.sourceAccount: NOT_A_VALID_ACCOUNT
tx.fee: 100
tx.seqNum: 1
tx.cond.type: PRECOND_NONE
tx.memo.type: MEMO_NONE
tx.operations.len: 0
tx.ext.v: 0
signatures.len: 0''';
    expect(
      () => TxRep.transactionEnvelopeXdrBase64FromTxRep(badAccountTxrep),
      throwsWithText('invalid muxed account: NOT_A_VALID_ACCOUNT'),
    );
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../tests_util.dart';

/// Two new accounts, funded at the same time, that Horizon serves.
Future<(KeyPair, KeyPair)> twoFundedKeyPairs(StellarSDK sdk) async {
  final first = KeyPair.random();
  final second = KeyPair.random();
  await fundAll(sdk, [first, second]);
  return (first, second);
}

/// Funds the accounts of [keyPairs] at the same time and waits until Horizon
/// serves them.
Future<void> fundAll(StellarSDK sdk, List<KeyPair> keyPairs) => Future.wait([
  for (final keyPair in keyPairs)
    fundTestAccountAndAwaitVisibility(keyPair.accountId, horizon: sdk),
]);

/// Submits a testnet transaction signed by every one of [signers] and returns
/// Horizon's answer. A refused transaction fails the test with the reason.
///
/// Building the transaction raises the sequence number of [source], so a test
/// passes the same account object to consecutive calls. A reload can reach a
/// Horizon replica that has not taken in the last transaction, and its sequence
/// number gives `tx_bad_seq`.
///
/// The hash has to be the one the SDK computes, and the XDR values of the
/// answer have to survive decoding and encoding. The result meta is not among
/// them, because Horizon of testnet does not send it.
Future<TransactionResponse> submit(
  StellarSDK sdk,
  List<Operation> operations, {
  required TransactionBuilderAccount source,
  required List<KeyPair> signers,
  Memo? memo,
}) async {
  final transaction = _signedTransaction(operations, source, signers, memo);
  final answer = await sdk.submitTransaction(transaction);
  final response = answer.successfulTransaction;
  if (response == null) {
    fail(_refusal(answer));
  }

  expect(answer.success, isTrue);
  expect(response.hash, Util.bytesToHex(transaction.hash(Network.TESTNET)));
  expect(
    XdrTransactionEnvelope.fromEnvelopeXdrString(
      response.envelopeXdr,
    ).toEnvelopeXdrBase64(),
    response.envelopeXdr,
  );
  expect(
    XdrTransactionResult.fromBase64EncodedXdrString(
      response.resultXdr,
    ).toBase64EncodedXdrString(),
    response.resultXdr,
  );
  expect(
    XdrLedgerEntryChanges.fromBase64EncodedXdrString(
      response.feeMetaXdr,
    ).toBase64EncodedXdrString(),
    response.feeMetaXdr,
  );
  return response;
}

/// Submits a testnet transaction the network has to refuse, in the same way as
/// [submit], and returns its result codes.
Future<ExtrasResultCodes> submitRefused(
  StellarSDK sdk,
  List<Operation> operations, {
  required TransactionBuilderAccount source,
  required List<KeyPair> signers,
}) async {
  final answer = await sdk.submitTransaction(
    _signedTransaction(operations, source, signers, null),
  );
  if (answer.success) {
    fail('The network accepted transaction ${answer.hash}');
  }
  return answer.extras?.resultCodes ?? fail(_refusal(answer));
}

/// The title of a refusal with its result codes. Horizon sends no codes for a
/// malformed transaction, so its detail stands in their place.
String _refusal(SubmitTransactionResponse answer) {
  final codes = answer.extras?.resultCodes;
  final reason = codes == null
      ? answer.detail
      : [
          codes.transactionResultCode,
          ...?codes.operationsResultCodes,
        ].join(', ');
  return '${answer.title}: $reason';
}

Transaction _signedTransaction(
  List<Operation> operations,
  TransactionBuilderAccount source,
  List<KeyPair> signers,
  Memo? memo,
) {
  final builder = TransactionBuilder(source);
  operations.forEach(builder.addOperation);
  if (memo != null) {
    builder.addMemo(memo);
  }
  final transaction = builder.build();
  for (final signer in signers) {
    transaction.sign(signer, Network.TESTNET);
  }
  return transaction;
}

/// Reads what the test has just written until three answers in a row, one
/// second apart, hold it, and returns the last one.
///
/// The Horizon replicas of testnet take in a ledger at different times. After a
/// single good answer the next request, such as a list, can still reach one
/// that lags.
///
/// A 404 starts the count again: the replica does not have what the write
/// created. For something that existed before, [ledgerOf] gives the ledger of
/// the last change in the answer and [atLeast] is the ledger of the write; an
/// older state starts the count again too. That ledger has to be independent of
/// the values the test checks, because a wrong value has to fail at once. Every
/// other error is thrown at once. After 60 seconds the test fails with the last
/// answer.
Future<T> readIngested<T>(
  Future<T> Function() read, {
  int Function(T value)? ledgerOf,
  int atLeast = 0,
}) async {
  const requiredAnswers = 3;
  const limit = Duration(seconds: 60);
  const pause = Duration(seconds: 1);
  final watch = Stopwatch()..start();
  var goodAnswers = 0;
  while (true) {
    String lastAnswer;
    try {
      final value = await read();
      final ledger = ledgerOf?.call(value);
      if (ledger != null && ledger < atLeast) {
        goodAnswers = 0;
        lastAnswer = 'state of ledger $ledger, expected $atLeast or later';
      } else {
        goodAnswers++;
        if (goodAnswers == requiredAnswers) {
          return value;
        }
        lastAnswer = 'good answer $goodAnswers of $requiredAnswers in a row';
      }
    } on ErrorResponse catch (error) {
      if (error.code != 404) rethrow;
      goodAnswers = 0;
      lastAnswer = error.toString();
    }
    if (watch.elapsed + pause > limit) {
      fail(
        'Horizon did not serve the written state within ${limit.inSeconds} '
        'seconds, last answer: $lastAnswer',
      );
    }
    await Future.delayed(pause);
  }
}

/// Repeats a path search until it finds a path, for at most 15 seconds, and
/// returns what it found.
///
/// Horizon searches an order book that it keeps in memory and updates on its
/// own, so a search can miss offers that the offers endpoint already serves.
Future<List<PathResponse>> awaitPaths(
  Future<Page<PathResponse>> Function() search,
) async {
  const limit = Duration(seconds: 15);
  const pause = Duration(seconds: 1);
  final watch = Stopwatch()..start();
  while (true) {
    final paths = (await search()).records;
    if (paths.isNotEmpty) {
      return paths;
    }
    if (watch.elapsed + pause > limit) {
      fail('Horizon found no payment path within ${limit.inSeconds} seconds');
    }
    await Future.delayed(pause);
  }
}

/// The entry of [asset] in the balances of [account], null when there is none.
Balance? balanceOf(AccountResponse account, Asset asset) =>
    account.balances.where((balance) => balance.asset == asset).singleOrNull;

/// The XLM balance of [account] in stroops, for calculations with amounts and
/// fees.
BigInt nativeStroops(AccountResponse account) =>
    Util.decimalStringToStroops(balanceOf(account, Asset.NATIVE)!.balance);

/// Matches a read that Horizon answers with 404.
final throwsNotFound = throwsA(
  isA<ErrorResponse>().having((error) => error.code, 'code', 404),
);

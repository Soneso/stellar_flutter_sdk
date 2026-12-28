import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../tests_util.dart';

const testnetRpcUrl = 'https://soroban-testnet.stellar.org';

final _random = Random.secure();

/// 32 random bytes, the size of a salt and of a hash.
Uint8List randomBytes32() =>
    Uint8List.fromList(List.generate(32, (_) => _random.nextInt(256)));

/// Returns [response] unless it holds an error, which fails the test with the
/// code and the message of the RPC.
T answered<T extends SorobanRpcResponse>(T response) {
  final error = response.error;
  if (error != null) {
    fail('The RPC answered with error ${error.code}: ${error.message}');
  }
  return response;
}

// Contracts

/// The code of the test contract in the file [name].wasm.
Future<Uint8List> contractWasm(String name) =>
    loadContractCode('test/wasm/$name.wasm');

/// The code of a test contract with a random custom section at its end. The
/// network stores code by its hash, so it does not have this code yet.
Future<Uint8List> newContractWasm(String name) async {
  const customSectionId = 0;
  final sectionName = utf8.encode('test_run');
  final payload = randomBytes32();
  // WebAssembly writes sizes as unsigned LEB128, which is a single byte below
  // 128.
  final sectionSize = 1 + sectionName.length + payload.length;
  return Uint8List.fromList([
    ...await contractWasm(name),
    customSectionId,
    sectionSize,
    sectionName.length,
    ...sectionName,
    ...payload,
  ]);
}

/// The options of a client on testnet whose transactions [source] signs and
/// pays.
ClientOptions testnetClientOptions(
  SorobanServer server, {
  required String contractId,
  required KeyPair source,
}) => ClientOptions(
  sourceAccountKeyPair: source,
  contractId: contractId,
  network: Network.TESTNET,
  rpcUrl: testnetRpcUrl,
  server: server,
);

/// Installs the code of a test contract with [source] and returns its hash.
/// The next transaction of [source] can follow at once.
Future<String> installContract(
  SorobanServer server,
  String name, {
  required KeyPair source,
}) async {
  final before = await latestAccountState(server, source);
  // Without force the call sends nothing when the network has the code, and it
  // does not tell.
  final wasmHash = await SorobanClient.install(
    installRequest: InstallRequest(
      wasmBytes: await contractWasm(name),
      sourceAccountKeyPair: source,
      network: Network.TESTNET,
      rpcUrl: testnetRpcUrl,
      server: server,
    ),
    force: true,
  );
  await awaitTransaction(server, source, after: before);
  return wasmHash;
}

/// Deploys an instance of installed code with [source]. The next transaction
/// of [source] can follow at once.
Future<SorobanClient> deployInstalled(
  SorobanServer server,
  String wasmHash, {
  required KeyPair source,
  List<XdrSCVal>? constructorArgs,
}) async {
  final before = await latestAccountState(server, source);
  final client = await SorobanClient.deploy(
    deployRequest: DeployRequest(
      sourceAccountKeyPair: source,
      network: Network.TESTNET,
      rpcUrl: testnetRpcUrl,
      wasmHash: wasmHash,
      constructorArgs: constructorArgs,
      server: server,
    ),
  );
  await awaitTransaction(server, source, after: before);
  return client;
}

/// Installs a test contract and deploys an instance of it, both with [source].
/// The next transaction of [source] can follow at once.
Future<SorobanClient> deployContract(
  SorobanServer server,
  String name, {
  required KeyPair source,
  List<XdrSCVal>? constructorArgs,
}) async {
  final wasmHash = await installContract(server, name, source: source);
  return deployInstalled(
    server,
    wasmHash,
    source: source,
    constructorArgs: constructorArgs,
  );
}

typedef SharedContract = ({String contractId, KeyPair deployer});

/// Deploys a test contract that the tests of a file share, with a new account.
/// In a top-level `final` this happens once, for the test that asks first.
Future<SharedContract> deploySharedContract(
  SorobanServer server,
  String name,
) async {
  final deployer = await fundedKeyPair(server);
  final client = await deployContract(server, name, source: deployer);
  return (contractId: client.getContractId(), deployer: deployer);
}

/// Deploys a token contract with 8 decimals. [name] is also its symbol, and
/// [admin] may mint it.
Future<SorobanClient> deployToken(
  SorobanServer server,
  String name, {
  required KeyPair admin,
}) => deployContract(
  server,
  'soroban_token_contract',
  source: admin,
  constructorArgs: [
    XdrSCVal.forAccountAddress(admin.accountId),
    XdrSCVal.forU32(8),
    XdrSCVal.forString(name),
    XdrSCVal.forString(name),
  ],
);

// Accounts

/// A new account that [server] serves, and [horizon] when a test passes it.
Future<KeyPair> fundedKeyPair(
  SorobanServer server, {
  StellarSDK? horizon,
}) async {
  final keyPair = KeyPair.random();
  await fundTestAccountAndAwaitVisibility(
    keyPair.accountId,
    rpc: server,
    horizon: horizon,
  );
  return keyPair;
}

/// What the RPC holds of the account entry of a transaction source. The
/// sequence number grows by one with each transaction of the account, also
/// with a failed one.
typedef AccountState = ({BigInt sequenceNumber, int lastModifiedLedger});

/// The account entry of [keyPair] in the latest ledger.
Future<AccountState> latestAccountState(
  SorobanServer server,
  KeyPair keyPair,
) async =>
    accountState(server, keyPair, asOf: await latestLedgerSequence(server));

/// The account entry of [keyPair] in the ledger [asOf] or a later one.
Future<AccountState> accountState(
  SorobanServer server,
  KeyPair keyPair, {
  required int asOf,
}) async {
  final key = XdrLedgerKey.forAccountId(keyPair.accountId);
  final response = await ledgerEntries(server, [key], asOf: asOf);
  final entry = response.entries!.single;
  return (
    sequenceNumber: entry.ledgerEntryDataXdr.account!.seqNum.sequenceNumber,
    lastModifiedLedger: entry.lastModifiedLedgerSeq,
  );
}

/// Waits for the transaction that an SDK call sent for [source] without
/// returning its ledger, and returns the account entry after it. [after] is
/// the account entry before the SDK call.
///
/// The account entry shows every transaction of its account. The entries of a
/// contract do not show a call that writes nothing.
Future<AccountState> awaitTransaction(
  SorobanServer server,
  KeyPair source, {
  required AccountState after,
}) async {
  final state = await _poll(() async {
    final state = await accountState(
      server,
      source,
      asOf: after.lastModifiedLedger + 1,
    );
    return state.lastModifiedLedger > after.lastModifiedLedger ? state : null;
  }, missing: 'a new transaction of ${source.accountId}');
  await awaitLedger(server, state.lastModifiedLedger);
  return state;
}

// Reading after writing

Future<int> latestLedgerSequence(SorobanServer server) async =>
    answered(await server.getLatestLedger()).sequence!;

/// Waits until three answers in a row, one second apart, know [ledger].
///
/// Several RPC instances answer on testnet and take in ledgers at different
/// times. After a single good answer the next request, such as a simulation,
/// can still reach one that lags.
Future<void> awaitLedger(SorobanServer server, int ledger) async {
  const requiredAnswers = 3;
  var goodAnswers = 0;
  await _poll(() async {
    final latest = await latestLedgerSequence(server);
    goodAnswers = latest >= ledger ? goodAnswers + 1 : 0;
    return goodAnswers == requiredAnswers ? latest : null;
  }, missing: 'ledger $ledger in $requiredAnswers answers in a row');
}

/// Reads ledger entries and repeats the request only while the answer is older
/// than the ledger [asOf].
Future<GetLedgerEntriesResponse> ledgerEntries(
  SorobanServer server,
  List<XdrLedgerKey> keys, {
  required int asOf,
}) {
  final encodedKeys = [for (final key in keys) key.toBase64EncodedXdrString()];
  return _poll(() async {
    final response = answered(await server.getLedgerEntries(encodedKeys));
    return response.latestLedger! >= asOf ? response : null;
  }, missing: 'ledger entries of ledger $asOf');
}

/// Calls [read] once a second until it returns a value. After 60 seconds the
/// test fails and names what is [missing].
Future<T> _poll<T extends Object>(
  Future<T?> Function() read, {
  required String missing,
}) async {
  const limit = Duration(seconds: 60);
  const pause = Duration(seconds: 1);
  final watch = Stopwatch()..start();
  while (true) {
    final value = await read();
    if (value != null) {
      return value;
    }
    if (watch.elapsed + pause > limit) {
      fail('The RPC did not serve $missing in ${limit.inSeconds} seconds');
    }
    await Future.delayed(pause);
  }
}

/// Checks that a transaction is successful, waits until the RPC serves its
/// ledger and returns the ledger. The contract client returns the response of
/// a failed transaction as well.
Future<int> awaitSuccess(
  SorobanServer server,
  GetTransactionResponse response,
) async {
  if (response.status != GetTransactionResponse.STATUS_SUCCESS) {
    fail(
      'The transaction ended with status ${response.status}, '
      'result ${response.resultXdr}',
    );
  }
  final ledger = response.ledger!;
  await awaitLedger(server, ledger);
  return ledger;
}

// Transactions by hand

/// An unsigned transaction with the sequence number the RPC reports.
Future<Transaction> buildTransaction(
  SorobanServer server,
  Operation operation, {
  required KeyPair source,
}) async {
  final account = (await server.getAccount(source.accountId))!;
  return TransactionBuilder(account).addOperation(operation).build();
}

/// Simulates a transaction with one Soroban operation and checks what every
/// successful simulation holds. A simulation that reports an error fails the
/// test with it.
Future<SimulateTransactionResponse> simulate(
  SorobanServer server,
  SimulateTransactionRequest request,
) async {
  final simulation = answered(await server.simulateTransaction(request));
  final error = simulation.resultError;
  if (error != null) {
    fail('The simulation reports: $error');
  }
  if (request.transaction.operations.single is InvokeHostFunctionOperation) {
    expect(simulation.results, hasLength(1));
  }
  expect(simulation.transactionData, isNotNull);
  expect(simulation.minResourceFee, isPositive);
  return simulation;
}

/// Takes over the transaction data, the authorization and the resource fee of
/// a simulation. [signedAuth] stands in for the entries of the simulation.
void applySimulation(
  Transaction transaction,
  SimulateTransactionResponse simulation, {
  List<SorobanAuthorizationEntry>? signedAuth,
}) {
  transaction.sorobanTransactionData = simulation.transactionData;
  transaction.setSorobanAuth(signedAuth ?? simulation.sorobanAuth);
  transaction.addResourceFee(simulation.minResourceFee!);
}

/// Signs a prepared transaction with its source account, sends it, waits until
/// the RPC serves its ledger and returns the successful transaction.
Future<GetTransactionResponse> signAndSend(
  SorobanServer server,
  Transaction transaction, {
  required KeyPair source,
}) async {
  transaction.sign(source, Network.TESTNET);
  final envelope = transaction.toEnvelopeXdrBase64();
  expect(
    AbstractTransaction.fromEnvelopeXdrString(envelope).toEnvelopeXdrBase64(),
    envelope,
  );

  final hash = Util.bytesToHex(transaction.hash(Network.TESTNET));
  final sent = answered(await server.sendTransaction(transaction));
  if (sent.status != SendTransactionResponse.STATUS_PENDING) {
    fail(
      'The RPC answered with status ${sent.status}, '
      'result ${sent.errorResultXdr}',
    );
  }
  expect(sent.hash, hash);

  final response = answered(
    await server.pollTransaction(hash, maxAttempts: 60),
  );
  await awaitSuccess(server, response);
  expect(response.txHash, hash);
  expect(response.envelopeXdr, envelope);
  return response;
}

/// Calls [function] in a transaction of [source] with the authorization and
/// the resources of its simulation, and returns the successful transaction.
Future<GetTransactionResponse> simulateAndSend(
  SorobanServer server,
  HostFunction function, {
  required KeyPair source,
}) async {
  final transaction = await buildTransaction(
    server,
    InvokeHostFuncOpBuilder(function).build(),
    source: source,
  );
  applySimulation(
    transaction,
    await simulate(server, SimulateTransactionRequest(transaction)),
  );
  return signAndSend(server, transaction, source: source);
}

/// Matches a call whose simulation reports the contract error [code].
Matcher throwsContractError(int code) => throwsA(
  isA<SorobanSimulationException>().having(
    (error) => error.reportedContractError?.code,
    'code',
    code,
  ),
);

// Authorization

/// Checks that [signature] is a list with the signature of [signer] over
/// [entry] as its only element.
void expectSignature(
  XdrSCVal signature, {
  required KeyPair signer,
  required SorobanAuthorizationEntry entry,
}) {
  final preimage = entry.buildPreimage(Network.TESTNET);
  final payload = Util.hash(base64Decode(preimage.toBase64EncodedXdrString()));
  // The same key and payload always give the same Ed25519 signature.
  final accountSignature = AccountEd25519Signature(
    signer.xdrPublicKey,
    signer.sign(payload),
  );
  expect(
    signature.toBase64EncodedXdrString(),
    XdrSCVal.forVec([accountSignature.toXdrSCVal()]).toBase64EncodedXdrString(),
  );
}

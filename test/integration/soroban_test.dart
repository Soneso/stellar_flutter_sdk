@Timeout(Duration(minutes: 5))
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import 'horizon_test_support.dart';
import 'soroban_test_support.dart';

// These tests build the transactions with Soroban operations themselves. The
// contract client only deploys the events contract.

final _server = SorobanServer(testnetRpcUrl);
final _sdk = StellarSDK.TESTNET;

// Transactions

Future<Transaction> _buildCall(
  HostFunction function, {
  required KeyPair source,
}) => buildTransaction(
  _server,
  InvokeHostFuncOpBuilder(function).build(),
  source: source,
);

typedef _Upload = ({String wasmId, XdrLedgerKey codeKey, int ledger});

/// Uploads code the network does not have. The network limits how far a
/// lifetime can grow, so code that other runs share could already be at the
/// limit.
Future<_Upload> _uploadNewCode(KeyPair source) async {
  final wasm = await newContractWasm('soroban_hello_world_contract');
  final uploaded = await simulateAndSend(
    _server,
    UploadContractWasmHostFunction(wasm),
    source: source,
  );
  final wasmId = uploaded.getWasmId()!;
  return (
    wasmId: wasmId,
    codeKey: XdrLedgerKey.forContractCode(Util.hexToBytes(wasmId)),
    ledger: uploaded.ledger!,
  );
}

/// What a contract function without arguments returns in a simulation.
Future<XdrSCVal> _simulatedValue(
  String functionName, {
  required String contractId,
  required KeyPair source,
}) async {
  final transaction = await _buildCall(
    InvokeContractHostFunction(contractId, functionName),
    source: source,
  );
  final simulation = await simulate(
    _server,
    SimulateTransactionRequest(transaction),
  );
  return simulation.results!.single.resultValue!;
}

/// Transaction data that names only the footprint. The simulation fills in
/// resources and fee.
XdrSorobanTransactionData _transactionData({
  List<XdrLedgerKey> readOnly = const [],
  List<XdrLedgerKey> readWrite = const [],
}) => XdrSorobanTransactionData(
  XdrSorobanTransactionDataExt(0),
  XdrSorobanResources(
    XdrLedgerFootprint(readOnly, readWrite),
    XdrUint32(0),
    XdrUint32(0),
    XdrUint32(0),
  ),
  XdrInt64(BigInt.zero),
);

// Reads

/// The network hashes the XDR bytes of a value with SHA-256.
Uint8List _xdrHash(String base64Xdr) => Util.hash(base64Decode(base64Xdr));

XdrLedgerKey _instanceKey(String contractId) => XdrLedgerKey.forContractData(
  XdrSCAddress.forContractId(contractId),
  XdrSCVal.forLedgerKeyContractInstance(),
  XdrContractDataDurability.PERSISTENT,
);

/// The last ledgers of the given entries, and the ledger of the answer.
Future<({List<int> liveUntil, int latestLedger})> _lifetimes(
  List<XdrLedgerKey> keys, {
  required int asOf,
}) async {
  final response = await ledgerEntries(_server, keys, asOf: asOf);
  expect(response.entries, hasLength(keys.length));
  return (
    liveUntil: [
      for (final entry in response.entries!) entry.liveUntilLedgerSeq!,
    ],
    latestLedger: response.latestLedger!,
  );
}

/// Checks the code entry and the instance entry of a contract that was not
/// called yet.
Future<void> _expectLedgerEntries({
  required String contractId,
  required Uint8List wasm,
  required Footprint footprint,
  required int uploadLedger,
  required int creationLedger,
}) async {
  final codeKey = footprint.getContractCodeXdrLedgerKey()!;
  final instanceKey = footprint.getContractDataXdrLedgerKey()!;
  final response = await ledgerEntries(_server, [
    codeKey,
    instanceKey,
  ], asOf: creationLedger);
  final [code, instance] = response.entries!;

  expect(code.key, footprint.getContractCodeLedgerKey());
  expect(code.lastModifiedLedgerSeq, uploadLedger);
  expect(code.ledgerEntryDataXdr.contractCode!.code, wasm);

  expect(instance.key, footprint.getContractDataLedgerKey());
  expect(instance.key, _instanceKey(contractId).toBase64EncodedXdrString());
  expect(instance.lastModifiedLedgerSeq, creationLedger);
  // The extension of a ledger entry that is not sponsored is the union arm 0
  // without a value.
  expect(instance.ext, 'AAAAAA==');
  final executable =
      instance.ledgerEntryDataXdr.contractData!.val.instance!.executable;
  expect(executable.type, XdrContractExecutableType.CONTRACT_EXECUTABLE_WASM);
  expect(executable.wasmHash!.hash, Util.hash(wasm));

  final contractData = (await _server.getContractData(
    contractId,
    XdrSCVal.forLedgerKeyContractInstance(),
    XdrContractDataDurability.PERSISTENT,
  ))!;
  expect(contractData.key, instance.key);
  expect(contractData.xdr, instance.xdr);
  expect(contractData.lastModifiedLedgerSeq, instance.lastModifiedLedgerSeq);
  expect(contractData.liveUntilLedgerSeq, instance.liveUntilLedgerSeq);
  expect(contractData.ext, instance.ext);
}

/// Finds a transaction in the pages of `getTransactions` that start at its
/// ledger. A page holds at most 200 transactions, and a ledger can hold more.
Future<TransactionInfo> _transactionInfo(
  GetTransactionResponse response,
) async {
  const pageSize = 200;
  final ledger = response.ledger!;
  var request = GetTransactionsRequest(
    startLedger: ledger,
    paginationOptions: PaginationOptions(limit: pageSize),
  );
  while (true) {
    final page = answered(await _server.getTransactions(request));
    final transactions = page.transactions!;
    for (final transaction in transactions) {
      if (transaction.txHash == response.txHash) {
        return transaction;
      }
    }
    // A page that is not full or whose last transaction is in a later ledger
    // holds the end of this ledger.
    if (transactions.length < pageSize || transactions.last.ledger != ledger) {
      fail('getTransactions does not list the transaction in ledger $ledger');
    }
    request = GetTransactionsRequest(
      paginationOptions: PaginationOptions(
        cursor: page.cursor,
        limit: pageSize,
      ),
    );
  }
}

/// The transaction meta without its diagnostic events. They hold the execution
/// time that each node measures itself, so they differ between RPC instances.
String _metaWithoutDiagnostics(String metaXdr) {
  final meta = XdrTransactionMeta.fromBase64EncodedXdrString(metaXdr);
  meta.v4!.diagnosticEvents = [];
  return meta.toBase64EncodedXdrString();
}

/// The only operation of a transaction as Horizon shows it, after a check of
/// the envelope that Horizon holds.
Future<T> _horizonOperation<T extends OperationResponse>(
  GetTransactionResponse response,
) async {
  final hash = response.txHash!;
  final transaction = await readIngested(
    () => _sdk.transactions.transaction(hash),
  );
  expect(transaction.operationCount, 1);
  expect(transaction.envelopeXdr, response.envelopeXdr);
  final operations = await _sdk.operations.forTransaction(hash).execute();
  return operations.records.single as T;
}

void _expectCounterEvent(
  GetEventsResponse page, {
  required GetTransactionResponse invocation,
  required String contractId,
  required List<String> topics,
  required int counter,
}) {
  final event = page.events!.single;
  expect(event.txHash, invocation.txHash);
  expect(event.ledger, invocation.ledger);
  expect(event.type, 'contract');
  expect(event.contractId, contractId);
  expect(event.topic, topics);
  expect(event.value, XdrSCVal.forU32(counter).toBase64EncodedXdrString());
}

void main() {
  test('the RPC describes itself and its network', () async {
    final health = answered(await _server.getHealth());
    expect(health.status, GetHealthResponse.HEALTHY);
    expect(health.ledgerRetentionWindow, isPositive);
    expect(health.latestLedger, greaterThan(health.oldestLedger!));
    expect(
      int.parse(health.latestLedgerCloseTime!),
      greaterThan(int.parse(health.oldestLedgerCloseTime!)),
    );

    final network = answered(await _server.getNetwork());
    expect(network.passphrase, 'Test SDF Network ; September 2015');
    expect(network.friendbotUrl, 'https://friendbot.stellar.org/');
    expect(network.protocolVersion, greaterThanOrEqualTo(30));
    final versionInfo = answered(await _server.getVersionInfo());
    expect(versionInfo.protocolVersion, network.protocolVersion);
    expect(versionInfo.version, isNotEmpty);
    expect(versionInfo.commitHash, isNotEmpty);
    expect(versionInfo.buildTimeStamp, isNotEmpty);
    expect(versionInfo.captiveCoreVersion, isNotEmpty);

    final feeStats = answered(await _server.getFeeStats());
    expect(feeStats.latestLedger, isPositive);
    for (final fees in [
      feeStats.sorobanInclusionFee!,
      feeStats.inclusionFee!,
    ]) {
      // Percentiles ascend, and the most frequent fee is within their range.
      final ascending = [
        fees.min,
        fees.p10,
        fees.p20,
        fees.p30,
        fees.p40,
        fees.p50,
        fees.p60,
        fees.p70,
        fees.p80,
        fees.p90,
        fees.p99,
        fees.max,
      ].map(int.parse).toList();
      expect(ascending, [...ascending]..sort());
      expect(
        int.parse(fees.mode),
        inInclusiveRange(ascending.first, ascending.last),
      );
      expect(int.parse(fees.transactionCount), isNonNegative);
      expect(fees.ledgerCount, isPositive);
    }

    final latestLedger = answered(await _server.getLatestLedger());
    expect(latestLedger.protocolVersion, network.protocolVersion);
    final headerXdr = latestLedger.headerXdr!;
    expect(latestLedger.id, Util.bytesToHex(_xdrHash(headerXdr)));
    final header = XdrLedgerHeader.fromBase64EncodedXdrString(headerXdr);
    expect(header.toBase64EncodedXdrString(), headerXdr);
    expect(header.ledgerSeq.uint32, latestLedger.sequence);
    expect(header.ledgerVersion.uint32, latestLedger.protocolVersion);
    expect(
      header.scpValue.closeTime.uint64,
      BigInt.from(latestLedger.closeTime!),
    );
    final metadata = XdrLedgerCloseMeta.fromBase64EncodedXdrString(
      latestLedger.metadataXdr!,
    );
    expect(metadata.toBase64EncodedXdrString(), latestLedger.metadataXdr);
  });

  test('transactions are read page by page', () async {
    // Ten ledgers of testnet hold far more than the four transactions of the
    // pages.
    final startLedger = await latestLedgerSequence(_server) - 10;
    Future<GetTransactionsResponse> read({
      int? startLedger,
      String? cursor,
      required int limit,
    }) async => answered(
      await _server.getTransactions(
        GetTransactionsRequest(
          startLedger: startLedger,
          paginationOptions: PaginationOptions(cursor: cursor, limit: limit),
        ),
      ),
    );
    final firstPage = await read(startLedger: startLedger, limit: 2);
    final secondPage = await read(cursor: firstPage.cursor!, limit: 2);
    final together = await read(startLedger: startLedger, limit: 4);

    expect(firstPage.transactions, hasLength(2));
    expect(together.transactions, hasLength(4));
    expect(together.latestLedger, greaterThan(together.oldestLedger!));
    expect(
      together.latestLedgerCloseTimestamp,
      greaterThan(together.oldestLedgerCloseTimestamp!),
    );
    Iterable<(String, int, int)> places(List<TransactionInfo> transactions) =>
        transactions.map(
          (transaction) => (
            transaction.txHash!,
            transaction.ledger,
            transaction.applicationOrder,
          ),
        );
    expect(
      places([...firstPage.transactions!, ...secondPage.transactions!]),
      places(together.transactions!),
    );

    final unknown = answered(
      await _server.getTransaction(Util.bytesToHex(randomBytes32())),
    );
    expect(unknown.status, GetTransactionResponse.STATUS_NOT_FOUND);
  });

  test('ledgers are read page by page', () async {
    final startLedger = await latestLedgerSequence(_server) - 10;
    // The two pages hold four ledgers, the page without a limit at least one
    // more.
    await awaitLedger(_server, startLedger + 4);
    final firstPage = answered(
      await _server.getLedgers(
        GetLedgersRequest(
          startLedger: startLedger,
          paginationOptions: PaginationOptions(limit: 2),
        ),
      ),
    );
    final secondPage = answered(
      await _server.getLedgers(
        GetLedgersRequest(
          paginationOptions: PaginationOptions(
            cursor: firstPage.cursor,
            limit: 2,
          ),
        ),
      ),
    );
    final paged = [...firstPage.ledgers!, ...secondPage.ledgers!];
    expect(firstPage.ledgers, hasLength(2));
    expect(
      paged.map((ledger) => ledger.sequence),
      List.generate(4, (index) => startLedger + index),
    );

    Uint8List? previousHash;
    for (final ledger in paged) {
      final entry = XdrLedgerHeaderHistoryEntry.fromBase64EncodedXdrString(
        ledger.headerXdr!,
      );
      expect(entry.toBase64EncodedXdrString(), ledger.headerXdr);
      final header = entry.header;
      expect(header.ledgerSeq.uint32, ledger.sequence);
      expect(
        header.scpValue.closeTime.uint64,
        BigInt.parse(ledger.ledgerCloseTime),
      );
      // The hash of a ledger is the SHA-256 of its header, and the header
      // holds the hash of the ledger before.
      final hash = Util.hexToBytes(ledger.hash);
      expect(hash, _xdrHash(header.toBase64EncodedXdrString()));
      expect(entry.hash.hash, hash);
      if (previousHash != null) {
        expect(header.previousLedgerHash.hash, previousHash);
      }
      previousHash = hash;

      final metadata = XdrLedgerCloseMeta.fromBase64EncodedXdrString(
        ledger.metadataXdr!,
      );
      expect(metadata.toBase64EncodedXdrString(), ledger.metadataXdr);
      expect(
        metadata.v2!.ledgerHeader.toBase64EncodedXdrString(),
        ledger.headerXdr,
      );
    }

    // Without a limit the page goes on to the latest ledger of the server.
    final withoutLimit = answered(
      await _server.getLedgers(GetLedgersRequest(startLedger: startLedger)),
    );
    final ledgers = withoutLimit.ledgers!;
    expect(ledgers.length, greaterThan(paged.length));
    expect(
      ledgers.map((ledger) => ledger.sequence),
      List.generate(ledgers.length, (index) => startLedger + index),
    );
    expect(ledgers.last.sequence, withoutLimit.latestLedger);
    expect(
      ledgers.take(4).map((ledger) => ledger.hash),
      paged.map((ledger) => ledger.hash),
    );
    expect(withoutLimit.latestLedger, greaterThan(withoutLimit.oldestLedger!));
    expect(
      withoutLimit.latestLedgerCloseTime,
      greaterThan(withoutLimit.oldestLedgerCloseTime!),
    );

    final outOfRange = await _server.getLedgers(
      GetLedgersRequest(startLedger: startLedger + 1000000),
    );
    // -32600 is the JSON-RPC code of an invalid request.
    expect(outOfRange.error!.code, '-32600');
    expect(outOfRange.ledgers, isNull);
  });

  test('a contract is uploaded, created, read and called', () async {
    final source = await fundedKeyPair(_server, horizon: _sdk);
    final wasm = await newContractWasm('soroban_hello_world_contract');
    final uploaded = await simulateAndSend(
      _server,
      UploadContractWasmHostFunction(wasm),
      source: source,
    );
    final wasmId = uploaded.getWasmId()!;
    expect(wasmId, Util.bytesToHex(Util.hash(wasm)));

    final deployer = Address.forAccountId(source.accountId);
    final salt = randomBytes32();
    final creation = await _buildCall(
      CreateContractHostFunction(deployer, wasmId, salt: XdrUint256(salt)),
      source: source,
    );
    final creationSimulation = await simulate(
      _server,
      SimulateTransactionRequest(creation),
    );
    expect(creationSimulation.sorobanAuth!.map((e) => e.credentials.arm), [
      XdrSorobanCredentialsType.SOROBAN_CREDENTIALS_SOURCE_ACCOUNT,
    ]);
    applySimulation(creation, creationSimulation);
    final created = await signAndSend(_server, creation, source: source);
    final contractId = StrKey.encodeContractIdHex(
      created.getCreatedContractId()!,
    );
    expect(
      contractId,
      Address.deriveContractId(
        deployer: deployer,
        salt: salt,
        network: Network.TESTNET,
      ),
    );

    final codeByWasmId = await _server.loadContractCodeForWasmId(wasmId);
    expect(codeByWasmId!.code, wasm);
    final codeByContractId = await _server.loadContractCodeForContractId(
      contractId,
    );
    expect(codeByContractId!.code, wasm);
    for (final info in [
      await _server.loadContractInfoForWasmId(wasmId),
      await _server.loadContractInfoForContractId(contractId),
    ]) {
      expect(info!.specEntries, hasLength(1));
      expect(info.funcs.map((function) => function.name), ['hello']);
      expect(info.metaEntries, {
        'rsver': '1.74.1',
        'rssdkver': '20.0.0#822ce6cc3e461ccc925275b472d77b6ca35b2cd9',
      });
    }
    await _expectLedgerEntries(
      contractId: contractId,
      wasm: wasm,
      footprint: creationSimulation.footprint!,
      uploadLedger: uploaded.ledger!,
      creationLedger: created.ledger!,
    );

    final friend = XdrSCVal.forSymbol('friend');
    final invoked = await simulateAndSend(
      _server,
      InvokeContractHostFunction(contractId, 'hello', arguments: [friend]),
      source: source,
    );
    expect(invoked.getResultValue()!.vec!.map((value) => value.sym), [
      'Hello',
      'friend',
    ]);

    final listed = await _transactionInfo(invoked);
    expect(
      (
        listed.status,
        listed.ledger,
        listed.applicationOrder,
        listed.envelopeXdr,
        listed.resultXdr,
        _metaWithoutDiagnostics(listed.resultMetaXdr),
      ),
      (
        invoked.status,
        invoked.ledger,
        invoked.applicationOrder,
        invoked.envelopeXdr,
        invoked.resultXdr,
        _metaWithoutDiagnostics(invoked.resultMetaXdr!),
      ),
    );
    expect(listed.getResultValue()!.vec!.map((value) => value.sym), [
      'Hello',
      'friend',
    ]);
    final diagnosticEvents = listed.diagnosticEventsXdr!;
    expect(diagnosticEvents, isNotEmpty);
    expect(
      diagnosticEvents.map(
        (event) => XdrDiagnosticEvent.fromBase64EncodedXdrString(
          event,
        ).toBase64EncodedXdrString(),
      ),
      diagnosticEvents,
    );
    for (final response in [uploaded, created, invoked]) {
      expect(
        response.xdrTransactionMeta!.toBase64EncodedXdrString(),
        response.resultMetaXdr,
      );
    }

    final uploadRecord =
        await _horizonOperation<InvokeHostFunctionOperationResponse>(uploaded);
    expect(
      uploadRecord.function,
      'HostFunctionTypeHostFunctionTypeUploadContractWasm',
    );
    final creationRecord =
        await _horizonOperation<InvokeHostFunctionOperationResponse>(created);
    expect(
      creationRecord.function,
      'HostFunctionTypeHostFunctionTypeCreateContract',
    );
    final invocationRecord =
        await _horizonOperation<InvokeHostFunctionOperationResponse>(invoked);
    expect(
      invocationRecord.function,
      'HostFunctionTypeHostFunctionTypeInvokeContract',
    );
    expect(
      invocationRecord.parameters!.map(
        (parameter) => (parameter.type, parameter.value),
      ),
      [
        (
          'Address',
          XdrSCVal.forContractAddress(contractId).toBase64EncodedXdrString(),
        ),
        ('Sym', XdrSCVal.forSymbol('hello').toBase64EncodedXdrString()),
        ('Sym', friend.toBase64EncodedXdrString()),
      ],
    );
  });

  test('a constructor receives its arguments', () async {
    final source = await fundedKeyPair(_server);
    final uploaded = await simulateAndSend(
      _server,
      UploadContractWasmHostFunction(
        await contractWasm('soroban_token_contract'),
      ),
      source: source,
    );
    final admin = Address.forAccountId(source.accountId);
    final created = await simulateAndSend(
      _server,
      CreateContractWithConstructorHostFunction(admin, uploaded.getWasmId()!, [
        admin.toXdrSCVal(),
        XdrSCVal.forU32(8),
        XdrSCVal.forString('Test Token'),
        XdrSCVal.forString('TTK'),
      ]),
      source: source,
    );
    final contractId = created.getCreatedContractId()!;

    Future<XdrSCVal> read(String functionName) =>
        _simulatedValue(functionName, contractId: contractId, source: source);
    expect((await read('decimals')).u32!.uint32, 8);
    expect((await read('name')).str, 'Test Token');
    expect((await read('symbol')).str, 'TTK');
  });

  test('the lifetime of code and instance is extended', () async {
    final source = await fundedKeyPair(_server, horizon: _sdk);
    final upload = await _uploadNewCode(source);
    final created = await simulateAndSend(
      _server,
      CreateContractHostFunction(
        Address.forAccountId(source.accountId),
        upload.wasmId,
      ),
      source: source,
    );
    final keys = [
      upload.codeKey,
      _instanceKey(created.getCreatedContractId()!),
    ];
    final before = await _lifetimes(keys, asOf: created.ledger!);

    // The network leaves an entry as it is that already lives longer than the
    // target.
    final longestLifetime =
        before.liveUntil.reduce((a, b) => a > b ? a : b) - before.latestLedger;
    final extendTo = longestLifetime + 10000;
    final transaction = await buildTransaction(
      _server,
      ExtendFootprintTTLOperationBuilder(extendTo).build(),
      source: source,
    );
    transaction.sorobanTransactionData = _transactionData(readOnly: keys);
    applySimulation(
      transaction,
      await simulate(_server, SimulateTransactionRequest(transaction)),
    );
    final extended = await signAndSend(_server, transaction, source: source);

    // The new lifetime counts from the ledger that holds the transaction.
    final ledger = extended.ledger!;
    final after = await _lifetimes(keys, asOf: ledger);
    expect(after.liveUntil, [ledger + extendTo, ledger + extendTo]);
    final record = await _horizonOperation<ExtendFootprintTTLOperationResponse>(
      extended,
    );
    expect(record.extendTo, extendTo);
  });

  // The shortest lifetime of a persistent entry is several days, so a test run
  // has no archived entry to restore.
  test('restoring an entry that is live leaves its lifetime', () async {
    final source = await fundedKeyPair(_server, horizon: _sdk);
    final upload = await _uploadNewCode(source);
    final before = await _lifetimes([upload.codeKey], asOf: upload.ledger);
    expect(before.liveUntil.single, greaterThan(before.latestLedger));

    final transaction = await buildTransaction(
      _server,
      RestoreFootprintOperationBuilder().build(),
      source: source,
    );
    transaction.sorobanTransactionData = _transactionData(
      readWrite: [upload.codeKey],
    );
    final simulation = await simulate(
      _server,
      SimulateTransactionRequest(transaction),
    );
    // The simulation keeps only archived entries in the footprint.
    final footprint = simulation.footprint!.xdrFootprint;
    expect(footprint.readOnly, isEmpty);
    expect(footprint.readWrite, isEmpty);
    applySimulation(transaction, simulation);
    final restored = await signAndSend(_server, transaction, source: source);

    final after = await _lifetimes([upload.codeKey], asOf: restored.ledger!);
    expect(after.liveUntil, before.liveUntil);
    final record = await _horizonOperation<RestoreFootprintOperationResponse>(
      restored,
    );
    expect(record.type, 'restore_footprint');
  });

  test('events are filtered by topic and read page by page', () async {
    final source = await fundedKeyPair(_server);
    final client = await deployContract(
      _server,
      'soroban_events_contract',
      source: source,
    );
    final contractId = client.getContractId();
    final increment = InvokeContractHostFunction(contractId, 'increment');
    final topics = [
      XdrSCVal.forSymbol('COUNTER').toBase64EncodedXdrString(),
      XdrSCVal.forSymbol('increment').toBase64EncodedXdrString(),
    ];

    final transaction = await _buildCall(increment, source: source);
    final simulation = await simulate(
      _server,
      SimulateTransactionRequest(transaction),
    );
    final simulatedEvent = simulation.diagnosticEvents!
        .map((diagnostic) => diagnostic.event)
        .where((event) => event.type == XdrContractEventType.CONTRACT)
        .single;
    final body = simulatedEvent.body.v0!;
    expect(
      body.topics.map((topic) => topic.toBase64EncodedXdrString()),
      topics,
    );
    expect(body.data.u32!.uint32, 1);

    applySimulation(transaction, simulation);
    final first = await signAndSend(_server, transaction, source: source);
    final second = await simulateAndSend(_server, increment, source: source);

    final startLedger = first.ledger!;
    // The network refuses a request that has both a cursor and a ledger.
    Future<GetEventsResponse> read({
      int? endLedger,
      String? cursor,
      int? limit,
      String? secondTopic,
    }) async => answered(
      await _server.getEvents(
        GetEventsRequest(
          startLedger: cursor == null ? startLedger : null,
          endLedger: endLedger,
          filters: [
            EventFilter(
              type: 'contract',
              contractIds: [contractId],
              topics: [
                TopicFilter(['*', secondTopic ?? topics.last]),
              ],
            ),
          ],
          paginationOptions: PaginationOptions(cursor: cursor, limit: limit),
        ),
      ),
    );

    // The end ledger is exclusive.
    final afterSecond = second.ledger! + 1;
    _expectCounterEvent(
      await read(endLedger: second.ledger!),
      invocation: first,
      contractId: contractId,
      topics: topics,
      counter: 1,
    );
    final firstPage = await read(endLedger: afterSecond, limit: 1);
    _expectCounterEvent(
      firstPage,
      invocation: first,
      contractId: contractId,
      topics: topics,
      counter: 1,
    );
    expect(firstPage.oldestLedger, lessThanOrEqualTo(startLedger));
    expect(firstPage.latestLedger, greaterThanOrEqualTo(second.ledger!));
    expect(
      int.parse(firstPage.latestLedgerCloseTime!),
      greaterThan(int.parse(firstPage.oldestLedgerCloseTime!)),
    );

    final secondPage = await read(cursor: firstPage.cursor, limit: 1);
    _expectCounterEvent(
      secondPage,
      invocation: second,
      contractId: contractId,
      topics: topics,
      counter: 2,
    );

    final withoutHit = await read(
      endLedger: afterSecond,
      secondTopic: XdrSCVal.forSymbol('decrement').toBase64EncodedXdrString(),
    );
    expect(withoutHit.events, isEmpty);
  });
}

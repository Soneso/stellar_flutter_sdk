@Timeout(Duration(minutes: 5))
import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../integration/soroban_test_support.dart';
import '../tests_util.dart';

final _server = SorobanServer(testnetRpcUrl);

/// The hello contract has no state, so the tests that call it share one
/// instance.
final _helloContract = deploySharedContract(
  _server,
  'soroban_hello_world_contract',
);

/// The auth contract keeps one counter per user, so tests with their own users
/// share one instance.
final _authContract = deploySharedContract(_server, 'soroban_auth_contract');

/// Friendbot starts an account with 10000 XLM. The contract of an asset counts
/// in units of 7 decimals.
final _startBalance = BigInt.from(100000000000);

SACClient _openXlmClient(KeyPair source) => SACClient.forAsset(
  asset: Asset.NATIVE,
  sourceAccountKeyPair: source,
  network: Network.TESTNET,
  rpcUrl: testnetRpcUrl,
  server: _server,
);

/// The steps that the low-level examples of the page share. The next
/// transaction of [keyPair] can follow at once.
Future<GetTransactionResponse> _simulateSignAndSend(
  HostFunction function, {
  required KeyPair keyPair,
}) async {
  final operation = InvokeHostFuncOpBuilder(function).build();
  final account = await _server.getAccount(keyPair.accountId);
  final tx = TransactionBuilder(account!).addOperation(operation).build();

  final sim = await _server.simulateTransaction(SimulateTransactionRequest(tx));
  expect(sim.resultError, isNull);
  tx.sorobanTransactionData = sim.transactionData;
  tx.setSorobanAuth(sim.sorobanAuth);
  tx.addResourceFee(sim.minResourceFee!);
  tx.sign(keyPair, Network.TESTNET);

  final sendResponse = await _server.sendTransaction(tx);
  expect(sendResponse.status, SendTransactionResponse.STATUS_PENDING);
  final txResponse = await _server.pollTransaction(
    sendResponse.hash!,
    maxAttempts: 60,
  );
  await awaitSuccess(_server, txResponse);
  return txResponse;
}

/// Mints [amount] of a token to [holder]. [admin] is the source account of
/// [token], and its next transaction can follow at once.
Future<void> _mint(
  SorobanClient token, {
  required KeyPair admin,
  required KeyPair holder,
  required int amount,
}) async {
  final before = await latestAccountState(_server, admin);
  await token.invokeMethod(
    name: 'mint',
    args: [
      XdrSCVal.forAccountAddress(holder.accountId),
      XdrSCVal.forI128Parts(BigInt.zero, BigInt.from(amount)),
    ],
  );
  await awaitTransaction(_server, admin, after: before);
}

Future<BigInt> _tokenBalance(SorobanClient token, KeyPair holder) async {
  final result = await token.invokeMethod(
    name: 'balance',
    args: [XdrSCVal.forAccountAddress(holder.accountId)],
  );
  final hi = result.i128!.hi.int64;
  final lo = result.i128!.lo.uint64;
  return (hi << 64) + lo;
}

void main() {
  // documentation/soroban.md, "Quick Start", "Installation", "Deployment",
  // "Deriving a Contract Id Before Deploying"
  test('installs code, deploys contracts and calls them', () async {
    final keyPair = await fundedKeyPair(_server);
    final start = await latestAccountState(_server, keyPair);

    // The network does not have this code yet, so the installation sends a
    // transaction.
    final wasm = await newContractWasm('soroban_hello_world_contract');
    final wasmHash = await SorobanClient.install(
      installRequest: InstallRequest(
        wasmBytes: wasm,
        rpcUrl: testnetRpcUrl,
        network: Network.TESTNET,
        sourceAccountKeyPair: keyPair,
        server: _server,
      ),
    );
    expect(wasmHash, Util.bytesToHex(Util.hash(wasm)));
    final installed = await awaitTransaction(_server, keyPair, after: start);

    final client = await SorobanClient.deploy(
      deployRequest: DeployRequest(
        rpcUrl: testnetRpcUrl,
        network: Network.TESTNET,
        sourceAccountKeyPair: keyPair,
        wasmHash: wasmHash,
        server: _server,
      ),
    );
    await awaitTransaction(_server, keyPair, after: installed);
    final result = await client.invokeMethod(
      name: 'hello',
      args: [XdrSCVal.forSymbol('World')],
    );
    expect(result.vec!.map((value) => value.sym), ['Hello', 'World']);

    final tokenWasmHash = await installContract(
      _server,
      'soroban_token_contract',
      source: keyPair,
    );
    final tokenInstalled = await latestAccountState(_server, keyPair);
    final salt = randomBytes32();
    final futureContractId = Address.deriveContractId(
      deployer: Address.forAccountId(keyPair.accountId),
      salt: salt,
      network: Network.TESTNET,
    );
    final token = await SorobanClient.deploy(
      deployRequest: DeployRequest(
        rpcUrl: testnetRpcUrl,
        network: Network.TESTNET,
        sourceAccountKeyPair: keyPair,
        wasmHash: tokenWasmHash,
        constructorArgs: [
          XdrSCVal.forAccountAddress(keyPair.accountId),
          XdrSCVal.forU32(8),
          XdrSCVal.forString('MyToken'),
          XdrSCVal.forString('MT'),
        ],
        salt: XdrUint256(salt),
        server: _server,
      ),
    );
    await awaitTransaction(_server, keyPair, after: tokenInstalled);
    expect(token.getContractId(), futureContractId);
    expect((await token.invokeMethod(name: 'decimals')).u32!.uint32, 8);
    expect((await token.invokeMethod(name: 'name')).str, 'MyToken');
    expect((await token.invokeMethod(name: 'symbol')).str, 'MT');
  });

  // documentation/soroban.md, "Connecting to RPC", "Health Check",
  // "Network Information", "Latest Ledger", "Account Data"
  test('asks the RPC server for network and account', () async {
    final health = await _server.getHealth();
    expect(health.status, GetHealthResponse.HEALTHY);

    final network = await _server.getNetwork();
    expect(network.passphrase, 'Test SDF Network ; September 2015');
    final ledger = await _server.getLatestLedger();
    expect(ledger.sequence, greaterThan(health.oldestLedger!));
    expect(ledger.protocolVersion, network.protocolVersion);

    final keyPair = await fundedKeyPair(_server);
    final created = await latestAccountState(_server, keyPair);
    final account = await _server.getAccount(keyPair.accountId);
    expect(account!.accountId, keyPair.accountId);
    // An account starts with the ledger of its creation in the upper 32 bits.
    expect(
      account.sequenceNumber,
      BigInt.from(created.lastModifiedLedger) << 32,
    );
  });

  // documentation/soroban.md, "Contract Data", "Contract Info",
  // "Get Ledger Entries", "Load Contract Code", "Parse from Network"
  test('reads data, specification and code of a contract', () async {
    final contractId = (await _helloContract).contractId;
    final wasm = await contractWasm('soroban_hello_world_contract');
    final wasmId = Util.bytesToHex(Util.hash(wasm));

    final instance = await _server.getContractData(
      contractId,
      XdrSCVal.forLedgerKeyContractInstance(),
      XdrContractDataDurability.PERSISTENT,
    );
    final value = instance!.ledgerEntryDataXdr.contractData!.val;
    expect(value.instance!.executable.wasmHash!.hash, Util.hash(wasm));

    final ledgerKey = XdrLedgerKey.forContractData(
      XdrSCAddress.forContractId(contractId),
      XdrSCVal.forLedgerKeyContractInstance(),
      XdrContractDataDurability.PERSISTENT,
    ).toBase64EncodedXdrString();
    final response = await _server.getLedgerEntries([ledgerKey]);
    final entry = response.entries!.single;
    expect(entry.key, ledgerKey);
    expect(entry.xdr, instance.xdr);
    expect(entry.lastModifiedLedgerSeq, instance.lastModifiedLedgerSeq);

    for (final info in [
      await _server.loadContractInfoForContractId(contractId),
      await _server.loadContractInfoForWasmId(wasmId),
    ]) {
      final spec = ContractSpec(info!.specEntries);
      expect(spec.funcs().map((function) => function.name), ['hello']);
    }
    for (final code in [
      await _server.loadContractCodeForContractId(contractId),
      await _server.loadContractCodeForWasmId(wasmId),
    ]) {
      expect(code!.code, wasm);
    }
  });

  // documentation/soroban.md, "Creating a Client", "Invoking Methods",
  // "Read-Only vs Write Calls", "Using ContractSpec", "Reading Return Values",
  // "Auto-Restore Expired State"
  test('calls a method with values and with the specification', () async {
    final hello = await _helloContract;
    final client = await SorobanClient.forClientOptions(
      options: ClientOptions(
        sourceAccountKeyPair: hello.deployer,
        contractId: hello.contractId,
        network: Network.TESTNET,
        rpcUrl: testnetRpcUrl,
        server: _server,
      ),
    );
    expect(client.getMethodNames(), ['hello']);
    final spec = client.getContractSpec();
    expect(spec.getFunc('hello')!.inputs.map((input) => input.name), ['to']);

    final args = spec.funcArgsToXdrSCValues('hello', {'to': 'Maria'});
    final tx = await client.buildInvokeMethodTx(name: 'hello', args: args);
    expect(tx.isReadCall(), isTrue);
    for (final result in [
      await client.invokeMethod(
        name: 'hello',
        args: [XdrSCVal.forSymbol('Maria')],
      ),
      await client.invokeMethod(
        name: 'hello',
        args: args,
        methodOptions: MethodOptions(
          fee: 10000,
          timeoutInSeconds: 30,
          restore: true,
        ),
      ),
      tx.getSimulationData().returnedValue,
    ]) {
      expect(result.vec!.map((item) => item.sym), ['Hello', 'Maria']);
    }
  });

  // documentation/soroban.md, "Read-Only Client", "Reading a Balance",
  // "Deploy Stellar Asset Contract (SAC)"
  test('reads balances through asset contracts', () async {
    final [holderKeyPair, issuerKeyPair] = await Future.wait([
      fundedKeyPair(_server),
      fundedKeyPair(_server),
    ]);
    final holder = Address.forAccountId(holderKeyPair.accountId);

    final xlm = SACClient.readOnlyForAsset(
      asset: Asset.NATIVE,
      network: Network.TESTNET,
      rpcUrl: testnetRpcUrl,
      server: _server,
    );
    expect(await xlm.decimals(), 7);
    expect(await xlm.name(), 'native');
    expect(await xlm.symbol(), 'native');

    final client = SACClient.readOnlyForContractId(
      contractId: 'CDLZFC3SYJYDZT7K67VZ75HPJVIEUVNIXF47ZG2FB2RMQQVU2HHGCYSC',
      network: Network.TESTNET,
      rpcUrl: testnetRpcUrl,
      server: _server,
    );
    for (final reader in [xlm, client]) {
      expect(await reader.balance(holder), _startBalance);
    }
    final emptyHolderId = StrKey.encodeContractId(KeyPair.random().publicKey);
    expect(
      await client.balance(Address.forContractId(emptyHolderId)),
      BigInt.zero,
    );
    const missingAccount = 6;
    await expectLater(
      client.balance(Address.forAccountId(KeyPair.random().accountId)),
      throwsContractError(missingAccount),
    );

    final asset = Asset.createNonNativeAsset('DOCS', issuerKeyPair.accountId);
    final deployed = await _simulateSignAndSend(
      DeploySACWithAssetHostFunction(asset),
      keyPair: issuerKeyPair,
    );
    final assetClient = SACClient.readOnlyForAsset(
      asset: asset,
      network: Network.TESTNET,
      rpcUrl: testnetRpcUrl,
      server: _server,
    );
    expect(
      StrKey.encodeContractIdHex(deployed.getCreatedContractId()!),
      assetClient.contractId,
    );
    const missingTrustline = 13;
    await expectLater(
      assetClient.balance(holder),
      throwsContractError(missingTrustline),
    );
  });

  // documentation/soroban.md, "Sending a Transfer"
  test('transfers an asset to an account and to a muxed account', () async {
    final [senderKeyPair, receiverKeyPair] = await Future.wait([
      fundedKeyPair(_server),
      fundedKeyPair(_server),
    ]);
    final receiver = Address.forAccountId(receiverKeyPair.accountId);
    final client = _openXlmClient(senderKeyPair);

    final amount = SACClient.toBaseUnits('12.5');
    expect(amount, BigInt.from(125000000));
    final response = await client.transferAndSend(to: receiver, amount: amount);
    await awaitSuccess(_server, response);
    expect(await client.balance(receiver), _startBalance + amount);

    final muxedReceiver = MuxedAccount(
      receiverKeyPair.accountId,
      BigInt.from(4242),
    ).accountId;
    final tx = await client.transfer(
      from: Address.forAccountId(senderKeyPair.accountId),
      to: Address.forMuxedAccountId(muxedReceiver),
      amount: SACClient.toBaseUnits('2.5'),
    );
    final muxedResponse = await tx.signAndSend();
    await awaitSuccess(_server, muxedResponse);
    final data = eventDataMap(transferEvent(muxedResponse));
    expect(data['amount']!.toBigInt(), BigInt.from(25000000));
    expect(data['to_muxed_id']!.u64!.uint64, BigInt.from(4242));
    expect(
      await client.balance(receiver),
      _startBalance + BigInt.from(150000000),
    );
  });

  // documentation/soroban.md, "Transfers Authorized by Another Account"
  test('transfers an asset of another account', () async {
    final [sourceKeyPair, ownerKeyPair, receiverKeyPair] = await Future.wait([
      fundedKeyPair(_server),
      fundedKeyPair(_server),
      fundedKeyPair(_server),
    ]);
    final owner = Address.forAccountId(ownerKeyPair.accountId);
    final receiver = Address.forAccountId(receiverKeyPair.accountId);
    final client = _openXlmClient(sourceKeyPair);

    final tx = await client.transfer(
      from: owner,
      to: receiver,
      amount: SACClient.toBaseUnits('10.5'),
    );
    expect(tx.needsNonInvokerSigningBy(), [ownerKeyPair.accountId]);
    await tx.signAuthEntries(signerKeyPair: ownerKeyPair);
    final response = await tx.signAndSend();
    await awaitSuccess(_server, response);

    // The source account pays the fee, so the owner loses only the amount.
    final amount = BigInt.from(105000000);
    expect(await client.balance(owner), _startBalance - amount);
    expect(await client.balance(receiver), _startBalance + amount);
  });

  // documentation/soroban.md, "Building Without Submitting",
  // "Accessing Simulation Results", "Read-Only vs Write Calls",
  // "Modifying Before Submission", "Transaction Failures"
  test('changes a transaction before its simulation', () async {
    final keyPair = await fundedKeyPair(_server);
    final client = await SorobanClient.forClientOptions(
      options: testnetClientOptions(
        _server,
        contractId: (await _authContract).contractId,
        source: keyPair,
      ),
    );

    final tx = await client.buildInvokeMethodTx(
      name: 'increment',
      args: [XdrSCVal.forAccountAddress(keyPair.accountId), XdrSCVal.forU32(3)],
      methodOptions: MethodOptions(simulate: false),
    );
    expect(tx.simulationResponse, isNull);
    const fee = 200000;
    tx.raw!.setMaxOperationFee(fee);

    await tx.simulate();
    expect(tx.getSimulationData().returnedValue.u32!.uint32, 3);
    expect(tx.isReadCall(), isFalse);
    final minResourceFee = tx.simulationResponse!.minResourceFee!;
    expect(minResourceFee, isPositive);

    final response = await tx.signAndSend();
    expect(response.status, GetTransactionResponse.STATUS_SUCCESS);
    expect(response.getResultValue()!.u32!.uint32, 3);
    expect(
      response.xdrTransactionEnvelope!.v1!.tx.fee.uint32,
      fee + minResourceFee,
    );
  });

  // documentation/soroban.md, "Invoking Methods", "Check Who Needs to Sign",
  // "Local Signing", "Remote Signing", "Using ContractSpec",
  // "Reading Return Values"
  test('swaps tokens with a local and a remote signature', () async {
    final [source, alice, bob] = await Future.wait([
      fundedKeyPair(_server),
      fundedKeyPair(_server),
      fundedKeyPair(_server),
    ]);
    final client = await deployContract(
      _server,
      'soroban_atomic_swap_contract',
      source: source,
    );
    final tokenA = await deployToken(_server, 'TokenA', admin: source);
    final tokenB = await deployToken(_server, 'TokenB', admin: source);
    await _mint(tokenA, admin: source, holder: alice, amount: 1000);
    await _mint(tokenB, admin: source, holder: bob, amount: 5000);

    final args = client.getContractSpec().funcArgsToXdrSCValues('swap', {
      'a': alice.accountId,
      'b': bob.accountId,
      'token_a': tokenA.getContractId(),
      'token_b': tokenB.getContractId(),
      'amount_a': 1000,
      'min_b_for_a': 4500,
      'amount_b': 5000,
      'min_a_for_b': 950,
    });
    final tx = await client.buildInvokeMethodTx(name: 'swap', args: args);
    expect(
      tx.needsNonInvokerSigningBy(),
      unorderedEquals([alice.accountId, bob.accountId]),
    );
    await tx.signAuthEntries(signerKeyPair: alice);
    expect(tx.needsNonInvokerSigningBy(), [bob.accountId]);

    String signRemotely(String base64Entry) {
      final entry = SorobanAuthorizationEntry.fromBase64EncodedXdr(base64Entry);
      entry.sign(bob, Network.TESTNET);
      return entry.toBase64EncodedXdrString();
    }

    await tx.signAuthEntries(
      signerKeyPair: KeyPair.fromAccountId(bob.accountId),
      authorizeEntryDelegate: (entry, network) async =>
          SorobanAuthorizationEntry.fromBase64EncodedXdr(
            signRemotely(entry.toBase64EncodedXdrString()),
          ),
    );
    expect(tx.needsNonInvokerSigningBy(), isEmpty);
    final response = await tx.signAndSend();
    await awaitSuccess(_server, response);

    // The contract transfers the minimum amounts: 950 of token A and 4500 of
    // token B.
    for (final (token, holder, balance) in [
      (tokenA, alice, 50),
      (tokenB, alice, 4500),
      (tokenA, bob, 950),
      (tokenB, bob, 500),
    ]) {
      expect(await _tokenBalance(token, holder), BigInt.from(balance));
    }
  });

  // documentation/soroban.md, "V2 Entries from Simulation",
  // "Delegated Authorization"
  test('authorizes a call with an account and its delegate', () async {
    final contractId = (await _authContract).contractId;
    final [sourceKeyPair, topLevelKeyPair, delegateKeyPair] = await Future.wait(
      [fundedKeyPair(_server), fundedKeyPair(_server), fundedKeyPair(_server)],
    );
    final args = [
      XdrSCVal.forAccountAddress(topLevelKeyPair.accountId),
      XdrSCVal.forU32(1),
    ];

    final client = await SorobanClient.forClientOptions(
      options: testnetClientOptions(
        _server,
        contractId: contractId,
        source: sourceKeyPair,
      ),
    );
    final tx = await client.buildInvokeMethodTx(name: 'increment', args: args);
    final sourceEntry = tx.simulationResponse!.sorobanAuth!.single;
    expect(
      sourceEntry.credentials.arm,
      XdrSorobanCredentialsType.SOROBAN_CREDENTIALS_ADDRESS_V2,
    );

    final transaction = await buildTransaction(
      _server,
      InvokeHostFuncOpBuilder(
        InvokeContractHostFunction(contractId, 'increment', arguments: args),
      ).build(),
      source: sourceKeyPair,
    );
    final legacy = await _server.simulateTransaction(
      SimulateTransactionRequest(transaction, useUpgradedAuth: false),
    );
    expect(
      legacy.sorobanAuth!.single.credentials.arm,
      XdrSorobanCredentialsType.SOROBAN_CREDENTIALS_ADDRESS,
    );

    final latestLedger = await _server.getLatestLedger();
    final delegated = SorobanAuthorizationEntry.withDelegates(sourceEntry, [
      SorobanDelegateDescriptor(delegateKeyPair.accountId),
    ], latestLedger.sequence! + 100);
    delegated.sign(topLevelKeyPair, Network.TESTNET);
    delegated.sign(
      delegateKeyPair,
      Network.TESTNET,
      forAddress: delegateKeyPair.accountId,
    );
    // An account needs no delegate, so the network accepts the entry whatever
    // the delegate signed.
    expectSignature(
      delegated
          .credentials
          .addressWithDelegatesCredentials!
          .delegates
          .single
          .signature,
      signer: delegateKeyPair,
      entry: delegated,
    );

    transaction.setSorobanAuth([delegated]);
    final enforced = await _server.simulateTransaction(
      SimulateTransactionRequest(transaction, authMode: 'enforce'),
    );
    expect(enforced.resultError, isNull);
    transaction.sorobanTransactionData = enforced.transactionData;
    transaction.addResourceFee(enforced.minResourceFee!);
    final response = await signAndSend(
      _server,
      transaction,
      source: sourceKeyPair,
    );
    final operation = response.xdrTransactionEnvelope!.v1!.tx.operations.single;
    expect(
      operation.body.invokeHostFunctionOp!.auth.single.credentials.discriminant,
      XdrSorobanCredentialsType.SOROBAN_CREDENTIALS_ADDRESS_WITH_DELEGATES,
    );
    expect(response.getResultValue()!.u32!.uint32, 1);
  });

  // documentation/soroban.md, "Basic Event Query",
  // "Filtering by Contract and Topic"
  test('finds the event of a contract', () async {
    final keyPair = await fundedKeyPair(_server);
    final client = await deployContract(
      _server,
      'soroban_events_contract',
      source: keyPair,
    );
    final contractId = client.getContractId();
    final tx = await client.buildInvokeMethodTx(name: 'increment');
    final callLedger = await awaitSuccess(_server, await tx.signAndSend());

    final unfiltered = await _server.getEvents(
      GetEventsRequest(startLedger: callLedger),
    );
    // Events come in the order of the ledgers, and the call left one in the
    // first ledger.
    expect(unfiltered.events!.first.ledger, callLedger);

    Future<List<EventInfo>> events({required String secondTopic}) async {
      final filter = EventFilter(
        type: 'contract',
        contractIds: [contractId],
        topics: [
          TopicFilter([
            '*',
            XdrSCVal.forSymbol(secondTopic).toBase64EncodedXdrString(),
          ]),
        ],
      );
      final response = await _server.getEvents(
        GetEventsRequest(startLedger: callLedger, filters: [filter]),
      );
      return response.events!;
    }

    final event = (await events(secondTopic: 'increment')).single;
    expect(event.ledger, callLedger);
    expect(event.contractId, contractId);
    expect(event.type, 'contract');
    expect(
      event.topic.map(
        (topic) => XdrSCVal.fromBase64EncodedXdrString(topic).sym,
      ),
      ['COUNTER', 'increment'],
    );
    expect(event.valueXdr.u32!.uint32, 1);
    expect(await events(secondTopic: 'transfer'), isEmpty);
  });

  // documentation/soroban.md, "Method Not Found", "Simulation Errors"
  test('reports an unknown method and a failed simulation', () async {
    final keyPair = await fundedKeyPair(_server);
    final client = await SorobanClient.forClientOptions(
      options: testnetClientOptions(
        _server,
        contractId: Asset.NATIVE.contractId(Network.TESTNET),
        source: keyPair,
      ),
    );
    await expectLater(
      client.buildInvokeMethodTx(name: 'nonexistent', args: []),
      throwsA(
        isA<Exception>().having(
          (error) => error.toString(),
          'text',
          "Exception: Method 'nonexistent' does not exist",
        ),
      ),
    );

    final missingAccountId = KeyPair.random().accountId;
    final tx = await client.buildInvokeMethodTx(
      name: 'balance',
      args: [XdrSCVal.forAccountAddress(missingAccountId)],
    );
    const missingAccount = 6;
    expect(
      tx.simulationResponse!.resultError,
      contains('Error(Contract, #$missingAccount)'),
    );
    expect(tx.getSimulationData, throwsContractError(missingAccount));
  });

  // documentation/soroban.md, "Upload WASM",
  // "Create Contract with Constructor (Protocol 22+)",
  // "Invoke Contract (Low-Level)"
  test('uploads, creates and calls contracts with operations', () async {
    final helloContractId = (await _helloContract).contractId;
    final keyPair = await fundedKeyPair(_server);

    final wasm = await newContractWasm('soroban_token_contract');
    final uploaded = await _simulateSignAndSend(
      UploadContractWasmHostFunction(wasm),
      keyPair: keyPair,
    );
    final wasmHash = uploaded.getWasmId()!;
    expect(wasmHash, Util.bytesToHex(Util.hash(wasm)));

    final created = await _simulateSignAndSend(
      CreateContractWithConstructorHostFunction(
        Address.forAccountId(keyPair.accountId),
        wasmHash,
        [
          XdrSCVal.forAccountAddress(keyPair.accountId),
          XdrSCVal.forU32(8),
          XdrSCVal.forString('MyToken'),
          XdrSCVal.forString('MT'),
        ],
      ),
      keyPair: keyPair,
    );
    final token = await SorobanClient.forClientOptions(
      options: testnetClientOptions(
        _server,
        contractId: StrKey.encodeContractIdHex(created.getCreatedContractId()!),
        source: keyPair,
      ),
    );
    expect((await token.invokeMethod(name: 'name')).str, 'MyToken');

    final invoked = await _simulateSignAndSend(
      InvokeContractHostFunction(
        helloContractId,
        'hello',
        arguments: [XdrSCVal.forSymbol('World')],
      ),
      keyPair: keyPair,
    );
    expect(invoked.getResultValue()!.vec!.map((value) => value.sym), [
      'Hello',
      'World',
    ]);
  });
}

@Timeout(const Duration(seconds: 600))
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';
import '../tests_util.dart';

void main() {
  final String rpcUrl = 'https://soroban-testnet.stellar.org:443';
  final Network network = Network.TESTNET;
  final String helloContractPath =
      'test/wasm/soroban_hello_world_contract.wasm';
  final String authContractPath = 'test/wasm/soroban_auth_contract.wasm';
  final String eventsContractPath = 'test/wasm/soroban_events_contract.wasm';
  final String tokenContractPath = 'test/wasm/soroban_token_contract.wasm';
  final String swapContractPath = 'test/wasm/soroban_atomic_swap_contract.wasm';

  group('SorobanServer', () {
    late SorobanServer server;
    late KeyPair keyPair;

    setUpAll(() async {
      server = SorobanServer(rpcUrl);
      keyPair = KeyPair.random();
      await FriendBot.fundTestAccount(keyPair.accountId);
    });

    test('soroban: Health Check', () async {
      // Snippet from soroban.md "Health Check"
      GetHealthResponse health = await server.getHealth();
      expect(health.status, GetHealthResponse.HEALTHY);
    });

    test('soroban: Network Information', () async {
      // Snippet from soroban.md "Network Information"
      GetNetworkResponse networkResp = await server.getNetwork();
      expect(networkResp.passphrase, isNotNull);
      expect(networkResp.protocolVersion, isNotNull);
    });

    test('soroban: Latest Ledger', () async {
      // Snippet from soroban.md "Latest Ledger"
      GetLatestLedgerResponse ledger = await server.getLatestLedger();
      expect(ledger.sequence, isNotNull);
      expect(ledger.sequence!, greaterThan(0));
    });

    test('soroban: Account Data', () async {
      // Snippet from soroban.md "Account Data"
      Account? account = await server.getAccount(keyPair.accountId);
      expect(account, isNotNull);
      expect(account!.sequenceNumber, isNotNull);
    });
  });

  group('Quick Start and SorobanClient', () {
    late KeyPair keyPair;
    late String helloWasmHash;
    late SorobanClient helloClient;

    setUpAll(() async {
      keyPair = KeyPair.random();
      await FriendBot.fundTestAccount(keyPair.accountId);

      // Install hello contract
      final contractCode = await loadContractCode(helloContractPath);
      helloWasmHash = await SorobanClient.install(
        installRequest: InstallRequest(
          wasmBytes: contractCode,
          rpcUrl: rpcUrl,
          network: network,
          sourceAccountKeyPair: keyPair,
        ),
      );

      // Deploy hello contract
      helloClient = await SorobanClient.deploy(
        deployRequest: DeployRequest(
          rpcUrl: rpcUrl,
          network: network,
          sourceAccountKeyPair: keyPair,
          wasmHash: helloWasmHash,
        ),
      );
    });

    test('soroban: Quick Start - invoke hello', () async {
      // Snippet from soroban.md "Quick Start"
      XdrSCVal result = await helloClient.invokeMethod(
        name: 'hello',
        args: [XdrSCVal.forSymbol('World')],
      );
      expect(result.vec, isNotNull);
      expect(result.vec!.length, 2);
      expect(result.vec![0].sym, 'Hello');
      expect(result.vec![1].sym, 'World');
    });

    test('soroban: Creating a Client', () async {
      // Snippet from soroban.md "Creating a Client"
      SorobanClient client = await SorobanClient.forClientOptions(
        options: ClientOptions(
          sourceAccountKeyPair: keyPair,
          contractId: helloClient.getContractId(),
          network: network,
          rpcUrl: rpcUrl,
        ),
      );

      List<String> methodNames = client.getMethodNames();
      expect(methodNames, contains('hello'));

      ContractSpec spec = client.getContractSpec();
      expect(spec.funcs(), isNotEmpty);
    });

    test('soroban: Invoking Methods', () async {
      // Snippet from soroban.md "Invoking Methods" (read-only call)
      XdrSCVal result = await helloClient.invokeMethod(
        name: 'hello',
        args: [XdrSCVal.forSymbol('Dart')],
      );
      expect(result.vec![0].sym, 'Hello');
      expect(result.vec![1].sym, 'Dart');
    });
  });

  group('AssembledTransaction', () {
    late KeyPair keyPair;
    late SorobanClient authClient;

    setUpAll(() async {
      keyPair = KeyPair.random();
      await FriendBot.fundTestAccount(keyPair.accountId);

      // Install and deploy auth contract
      final contractCode = await loadContractCode(authContractPath);
      String wasmHash = await SorobanClient.install(
        installRequest: InstallRequest(
          wasmBytes: contractCode,
          rpcUrl: rpcUrl,
          network: network,
          sourceAccountKeyPair: keyPair,
        ),
      );

      authClient = await SorobanClient.deploy(
        deployRequest: DeployRequest(
          rpcUrl: rpcUrl,
          network: network,
          sourceAccountKeyPair: keyPair,
          wasmHash: wasmHash,
        ),
      );
    });

    test('soroban: Building Without Submitting', () async {
      // Snippet from soroban.md "Building Without Submitting"
      AssembledTransaction tx = await authClient.buildInvokeMethodTx(
        name: 'increment',
        args: [
          Address.forAccountId(keyPair.accountId).toXdrSCVal(),
          XdrSCVal.forU32(5),
        ],
      );
      expect(tx.simulationResponse, isNotNull);
    });

    test('soroban: Accessing Simulation Results', () async {
      // Snippet from soroban.md "Accessing Simulation Results"
      AssembledTransaction tx = await authClient.buildInvokeMethodTx(
        name: 'increment',
        args: [
          Address.forAccountId(keyPair.accountId).toXdrSCVal(),
          XdrSCVal.forU32(3),
        ],
      );

      SimulateHostFunctionResult simData = tx.getSimulationData();
      expect(simData.returnedValue, isNotNull);
      int? minResourceFee = tx.simulationResponse?.minResourceFee;
      expect(minResourceFee, isNotNull);
    });

    test('soroban: Read-Only vs Write Calls', () async {
      // Snippet from soroban.md "Read-Only vs Write Calls"
      AssembledTransaction tx = await authClient.buildInvokeMethodTx(
        name: 'increment',
        args: [
          Address.forAccountId(keyPair.accountId).toXdrSCVal(),
          XdrSCVal.forU32(2),
        ],
      );

      // Auth contract increment is a write call
      expect(tx.isReadCall(), isFalse);

      // Write: must sign and submit
      GetTransactionResponse response = await tx.signAndSend();
      XdrSCVal? result = response.getResultValue();
      expect(result, isNotNull);
      expect(result!.u32?.uint32, isNotNull);
    });
  });

  group('Authorization', () {
    late KeyPair sourceKeyPair;
    late SorobanClient swapClient;
    late SorobanClient tokenAClient;
    late SorobanClient tokenBClient;
    late String tokenAContractId;
    late String tokenBContractId;
    late KeyPair adminKeyPair;
    late KeyPair aliceKeyPair;
    late KeyPair bobKeyPair;

    setUpAll(() async {
      sourceKeyPair = KeyPair.random();
      adminKeyPair = KeyPair.random();
      aliceKeyPair = KeyPair.random();
      bobKeyPair = KeyPair.random();

      await FriendBot.fundTestAccount(sourceKeyPair.accountId);
      await FriendBot.fundTestAccount(adminKeyPair.accountId);
      await FriendBot.fundTestAccount(aliceKeyPair.accountId);
      await FriendBot.fundTestAccount(bobKeyPair.accountId);

      // Install contracts
      final swapCode = await loadContractCode(swapContractPath);
      String swapWasmHash = await SorobanClient.install(
        installRequest: InstallRequest(
          wasmBytes: swapCode,
          rpcUrl: rpcUrl,
          network: network,
          sourceAccountKeyPair: sourceKeyPair,
        ),
      );

      final tokenCode = await loadContractCode(tokenContractPath);
      String tokenWasmHash = await SorobanClient.install(
        installRequest: InstallRequest(
          wasmBytes: tokenCode,
          rpcUrl: rpcUrl,
          network: network,
          sourceAccountKeyPair: sourceKeyPair,
        ),
      );

      // Deploy swap contract
      swapClient = await SorobanClient.deploy(
        deployRequest: DeployRequest(
          rpcUrl: rpcUrl,
          network: network,
          sourceAccountKeyPair: sourceKeyPair,
          wasmHash: swapWasmHash,
        ),
      );

      // Deploy token A
      XdrSCVal adminAddress = Address.forAccountId(
        adminKeyPair.accountId,
      ).toXdrSCVal();
      tokenAClient = await SorobanClient.deploy(
        deployRequest: DeployRequest(
          rpcUrl: rpcUrl,
          network: network,
          sourceAccountKeyPair: sourceKeyPair,
          wasmHash: tokenWasmHash,
          constructorArgs: [
            adminAddress,
            XdrSCVal.forU32(0),
            XdrSCVal.forString('TokenA'),
            XdrSCVal.forString('TokenA'),
          ],
        ),
      );
      tokenAContractId = tokenAClient.getContractId();

      // Deploy token B
      tokenBClient = await SorobanClient.deploy(
        deployRequest: DeployRequest(
          rpcUrl: rpcUrl,
          network: network,
          sourceAccountKeyPair: sourceKeyPair,
          wasmHash: tokenWasmHash,
          constructorArgs: [
            adminAddress,
            XdrSCVal.forU32(0),
            XdrSCVal.forString('TokenB'),
            XdrSCVal.forString('TokenB'),
          ],
        ),
      );
      tokenBContractId = tokenBClient.getContractId();

      // Mint tokens to Alice and Bob using admin keypair
      // Need a client with admin as source
      SorobanClient tokenAAdmin = await SorobanClient.forClientOptions(
        options: ClientOptions(
          sourceAccountKeyPair: adminKeyPair,
          contractId: tokenAContractId,
          network: network,
          rpcUrl: rpcUrl,
        ),
      );
      SorobanClient tokenBAdmin = await SorobanClient.forClientOptions(
        options: ClientOptions(
          sourceAccountKeyPair: adminKeyPair,
          contractId: tokenBContractId,
          network: network,
          rpcUrl: rpcUrl,
        ),
      );

      // Mint to Alice (token A) and Bob (token B)
      // Admin is the source account, so invoker auth is automatic (no signAuthEntries needed)
      await tokenAAdmin.invokeMethod(
        name: 'mint',
        args: [
          Address.forAccountId(aliceKeyPair.accountId).toXdrSCVal(),
          XdrSCVal.forI128Parts(BigInt.zero, BigInt.from(10000)),
        ],
      );

      await tokenBAdmin.invokeMethod(
        name: 'mint',
        args: [
          Address.forAccountId(bobKeyPair.accountId).toXdrSCVal(),
          XdrSCVal.forI128Parts(BigInt.zero, BigInt.from(10000)),
        ],
      );
    });

    test('soroban: Check Who Needs to Sign and Local Signing', () async {
      // Snippet from soroban.md "Check Who Needs to Sign" and "Local Signing"
      AssembledTransaction tx = await swapClient.buildInvokeMethodTx(
        name: 'swap',
        args: [
          Address.forAccountId(aliceKeyPair.accountId).toXdrSCVal(),
          Address.forAccountId(bobKeyPair.accountId).toXdrSCVal(),
          Address.forContractId(tokenAContractId).toXdrSCVal(),
          Address.forContractId(tokenBContractId).toXdrSCVal(),
          XdrSCVal.forI128Parts(BigInt.zero, BigInt.from(1000)),
          XdrSCVal.forI128Parts(BigInt.zero, BigInt.from(4500)),
          XdrSCVal.forI128Parts(BigInt.zero, BigInt.from(5000)),
          XdrSCVal.forI128Parts(BigInt.zero, BigInt.from(950)),
        ],
      );

      List<String> neededSigners = tx.needsNonInvokerSigningBy();
      expect(neededSigners.length, 2);
      expect(neededSigners, contains(aliceKeyPair.accountId));
      expect(neededSigners, contains(bobKeyPair.accountId));

      // Local signing
      await tx.signAuthEntries(signerKeyPair: aliceKeyPair);
      await tx.signAuthEntries(signerKeyPair: bobKeyPair);

      GetTransactionResponse response = await tx.signAndSend();
      XdrSCVal? result = response.getResultValue();
      expect(result, isNotNull);
      expect(result!.discriminant, XdrSCValType.SCV_VOID);
    });
  });

  group('Stellar Asset Contracts (SAC)', () {
    final String xlmContractId =
        'CDLZFC3SYJYDZT7K67VZ75HPJVIEUVNIXF47ZG2FB2RMQQVU2HHGCYSC';

    test('soroban: Read-Only Client', () async {
      // Snippet from soroban.md "Read-Only Client"
      KeyPair holderKeyPair = KeyPair.random();
      await FriendBot.fundTestAccount(holderKeyPair.accountId);

      SACClient xlm = SACClient.readOnlyForAsset(
        asset: Asset.NATIVE,
        network: network,
        rpcUrl: rpcUrl,
      );

      int decimals = await xlm.decimals();
      String name = await xlm.name();
      String symbol = await xlm.symbol();
      BigInt balance = await xlm.balance(
        Address.forAccountId(holderKeyPair.accountId),
      );

      expect(decimals, 7);
      expect(name, 'native');
      expect(symbol, 'native');
      expect(balance, greaterThan(BigInt.zero));
    });

    test('soroban: Reading a Balance', () async {
      // Snippet from soroban.md "Reading a Balance"
      KeyPair holderKeyPair = KeyPair.random();
      await FriendBot.fundTestAccount(holderKeyPair.accountId);

      SACClient client = SACClient.readOnlyForContractId(
        contractId: xlmContractId,
        network: network,
        rpcUrl: rpcUrl,
      );

      BigInt accountBalance = await client.balance(
        Address.forAccountId(holderKeyPair.accountId),
      );
      expect(accountBalance, greaterThan(BigInt.zero));

      String emptyHolderId = StrKey.encodeContractId(
        KeyPair.random().publicKey,
      );
      BigInt contractBalance = await client.balance(
        Address.forContractId(emptyHolderId),
      );
      expect(contractBalance, BigInt.zero);

      KeyPair unfundedKeyPair = KeyPair.random();
      int? missingAccountCode;
      try {
        await client.balance(Address.forAccountId(unfundedKeyPair.accountId));
      } on SorobanSimulationException catch (e) {
        missingAccountCode = e.reportedContractError?.code;
      }
      expect(missingAccountCode, 6);

      String muxedHolder = MuxedAccount(
        holderKeyPair.accountId,
        BigInt.from(7),
      ).accountId;
      ArgumentError? muxedError;
      try {
        await client.balance(Address.forMuxedAccountId(muxedHolder));
      } on ArgumentError catch (e) {
        muxedError = e;
      }
      expect(muxedError, isNotNull);
      expect(
        muxedError!.message,
        'The balance holder must be an account (G...) or contract (C...) address, got a muxed account (M...) address: $muxedHolder; query its base account ${holderKeyPair.accountId}',
      );
    });

    test('soroban: Sending a Transfer', () async {
      // Snippet from soroban.md "Sending a Transfer"
      KeyPair senderKeyPair = KeyPair.random();
      KeyPair receiverKeyPair = KeyPair.random();
      await FriendBot.fundTestAccount(senderKeyPair.accountId);
      await FriendBot.fundTestAccount(receiverKeyPair.accountId);

      SACClient client = SACClient.forAsset(
        asset: Asset.NATIVE,
        sourceAccountKeyPair: senderKeyPair,
        network: network,
        rpcUrl: rpcUrl,
      );

      Address receiver = Address.forAccountId(receiverKeyPair.accountId);

      BigInt amount = SACClient.toBaseUnits('12.5');
      expect(amount, BigInt.from(125000000));
      BigInt receiverBefore = await client.balance(receiver);
      GetTransactionResponse response = await client.transferAndSend(
        to: Address.forAccountId(receiverKeyPair.accountId),
        amount: amount,
      );
      expect(response.status, GetTransactionResponse.STATUS_SUCCESS);
      expect(
        await client.balance(receiver) - receiverBefore,
        BigInt.from(125000000),
      );

      String muxedReceiver = MuxedAccount(
        receiverKeyPair.accountId,
        BigInt.from(4242),
      ).accountId;
      BigInt receiverBeforeMuxed = await client.balance(receiver);
      AssembledTransaction tx = await client.transfer(
        from: Address.forAccountId(senderKeyPair.accountId),
        to: Address.forMuxedAccountId(muxedReceiver),
        amount: SACClient.toBaseUnits('2.5'),
      );
      GetTransactionResponse muxedResponse = await tx.signAndSend();
      expect(muxedResponse.status, GetTransactionResponse.STATUS_SUCCESS);
      expect(
        await client.balance(receiver) - receiverBeforeMuxed,
        BigInt.from(25000000),
      );

      final data = eventDataMap(transferEvent(muxedResponse));
      expect(data['amount']!.toBigInt(), BigInt.from(25000000));
      expect(data['to_muxed_id']!.u64!.uint64, BigInt.from(4242));
    });

    test('soroban: Transfers Authorized by Another Account', () async {
      // Snippet from soroban.md "Transfers Authorized by Another Account"
      KeyPair sourceKeyPair = KeyPair.random();
      KeyPair ownerKeyPair = KeyPair.random();
      KeyPair receiverKeyPair = KeyPair.random();
      await FriendBot.fundTestAccount(sourceKeyPair.accountId);
      await FriendBot.fundTestAccount(ownerKeyPair.accountId);
      await FriendBot.fundTestAccount(receiverKeyPair.accountId);

      SACClient client = SACClient.forAsset(
        asset: Asset.NATIVE,
        sourceAccountKeyPair: sourceKeyPair,
        network: network,
        rpcUrl: rpcUrl,
      );

      AssembledTransaction tx = await client.transfer(
        from: Address.forAccountId(ownerKeyPair.accountId),
        to: Address.forAccountId(receiverKeyPair.accountId),
        amount: SACClient.toBaseUnits('10.5'),
      );

      List<String> needed = tx.needsNonInvokerSigningBy();
      expect(needed, [ownerKeyPair.accountId]);

      await tx.signAuthEntries(signerKeyPair: ownerKeyPair);
      GetTransactionResponse response = await tx.signAndSend();
      expect(response.status, GetTransactionResponse.STATUS_SUCCESS);
    });
  });

  group('Events', () {
    late SorobanServer server;
    late KeyPair keyPair;
    late String eventsContractId;
    late int eventLedger;

    setUpAll(() async {
      server = SorobanServer(rpcUrl);
      keyPair = KeyPair.random();
      await FriendBot.fundTestAccount(keyPair.accountId);

      // Install and deploy events contract
      final contractCode = await loadContractCode(eventsContractPath);
      String wasmHash = await SorobanClient.install(
        installRequest: InstallRequest(
          wasmBytes: contractCode,
          rpcUrl: rpcUrl,
          network: network,
          sourceAccountKeyPair: keyPair,
        ),
      );

      SorobanClient client = await SorobanClient.deploy(
        deployRequest: DeployRequest(
          rpcUrl: rpcUrl,
          network: network,
          sourceAccountKeyPair: keyPair,
          wasmHash: wasmHash,
        ),
      );
      eventsContractId = client.getContractId();

      // Invoke to emit an event
      XdrSCVal result = await client.invokeMethod(name: 'increment', args: []);
      expect(result.u32?.uint32, 1);

      // Get current ledger for event query
      GetLatestLedgerResponse latestLedger = await server.getLatestLedger();
      // Search from a few ledgers back
      eventLedger = latestLedger.sequence! - 100;
      if (eventLedger < 0) eventLedger = 1;
    });

    test('soroban: Basic Event Query', () async {
      // Snippet from soroban.md "Basic Event Query"
      GetEventsResponse response = await server.getEvents(
        GetEventsRequest(startLedger: eventLedger),
      );

      // Events may or may not contain our contract event depending on timing
      // Just verify the call works
      expect(response.isErrorResponse, false);
    });

    test('soroban: Filtering by Contract and Topic', () async {
      // Snippet from soroban.md "Filtering by Contract and Topic"
      EventFilter filter = EventFilter(
        type: 'contract',
        contractIds: [eventsContractId],
        topics: [
          TopicFilter([
            XdrSCVal.forSymbol('COUNTER').toBase64EncodedXdrString(),
            XdrSCVal.forSymbol('increment').toBase64EncodedXdrString(),
          ]),
        ],
      );

      GetEventsResponse response = await server.getEvents(
        GetEventsRequest(startLedger: eventLedger, filters: [filter]),
      );

      expect(response.isErrorResponse, false);
    });
  });

  group('ContractSpec', () {
    late KeyPair keyPair;
    late SorobanClient helloClient;

    setUpAll(() async {
      keyPair = KeyPair.random();
      await FriendBot.fundTestAccount(keyPair.accountId);

      final contractCode = await loadContractCode(helloContractPath);
      String wasmHash = await SorobanClient.install(
        installRequest: InstallRequest(
          wasmBytes: contractCode,
          rpcUrl: rpcUrl,
          network: network,
          sourceAccountKeyPair: keyPair,
        ),
      );

      helloClient = await SorobanClient.deploy(
        deployRequest: DeployRequest(
          rpcUrl: rpcUrl,
          network: network,
          sourceAccountKeyPair: keyPair,
          wasmHash: wasmHash,
        ),
      );
    });

    test('soroban: Using ContractSpec', () async {
      // Snippet from soroban.md "Using ContractSpec"
      ContractSpec spec = helloClient.getContractSpec();

      List<XdrSCSpecFunctionV0> functions = spec.funcs();
      expect(functions, isNotEmpty);

      XdrSCSpecFunctionV0? helloFunc = spec.getFunc('hello');
      expect(helloFunc, isNotNull);
      expect(helloFunc!.name, 'hello');

      // Use funcArgsToXdrSCValues
      List<XdrSCVal> args = spec.funcArgsToXdrSCValues('hello', {'to': 'Spec'});
      XdrSCVal result = await helloClient.invokeMethod(
        name: 'hello',
        args: args,
      );
      expect(result.vec![0].sym, 'Hello');
      expect(result.vec![1].sym, 'Spec');
    });
  });

  group('Contract Parser', () {
    test('soroban: Parse from Network', () async {
      // Snippet from soroban.md "Parse from Network"
      SorobanServer server = SorobanServer(rpcUrl);

      // Install the contract first to get a wasmId
      KeyPair kp = KeyPair.random();
      await FriendBot.fundTestAccount(kp.accountId);

      Uint8List contractCode = await loadContractCode(helloContractPath);
      String wasmId = await SorobanClient.install(
        installRequest: InstallRequest(
          wasmBytes: contractCode,
          rpcUrl: rpcUrl,
          network: network,
          sourceAccountKeyPair: kp,
        ),
      );

      SorobanContractInfo? contractInfo = await server
          .loadContractInfoForWasmId(wasmId);
      expect(contractInfo, isNotNull);

      ContractSpec spec = ContractSpec(contractInfo!.specEntries);
      List<XdrSCSpecFunctionV0> functions = spec.funcs();
      expect(functions, isNotEmpty);

      bool foundHello = false;
      for (XdrSCSpecFunctionV0 func in functions) {
        if (func.name == 'hello') {
          foundHello = true;
        }
      }
      expect(foundHello, true);
    });
  });

  group('Low-Level Operations', () {
    late KeyPair keyPair;
    late SorobanServer server;

    setUpAll(() async {
      keyPair = KeyPair.random();
      server = SorobanServer(rpcUrl);
      await FriendBot.fundTestAccount(keyPair.accountId);
    });

    test('soroban: Upload WASM (Low-Level)', () async {
      // Snippet from soroban.md "Upload WASM"
      Uint8List wasmBytes = await loadContractCode(helloContractPath);

      InvokeHostFunctionOperation uploadOp = InvokeHostFuncOpBuilder(
        UploadContractWasmHostFunction(wasmBytes),
      ).build();

      Account? account = await server.getAccount(keyPair.accountId);
      expect(account, isNotNull);
      Transaction tx = TransactionBuilder(
        account!,
      ).addOperation(uploadOp).build();

      SimulateTransactionResponse sim = await server.simulateTransaction(
        SimulateTransactionRequest(tx),
      );
      expect(sim.resultError, isNull);

      tx.sorobanTransactionData = sim.transactionData;
      tx.addResourceFee(sim.minResourceFee!);
      tx.sign(keyPair, network);

      SendTransactionResponse sendResponse = await server.sendTransaction(tx);
      expect(sendResponse.hash, isNotNull);

      // Poll for result
      GetTransactionResponse txResponse;
      do {
        await Future.delayed(Duration(seconds: 3));
        txResponse = await server.getTransaction(sendResponse.hash!);
      } while (txResponse.status == GetTransactionResponse.STATUS_NOT_FOUND);

      expect(txResponse.status, GetTransactionResponse.STATUS_SUCCESS);
      String? wasmHash = txResponse.getWasmId();
      expect(wasmHash, isNotNull);
    });
  });
}

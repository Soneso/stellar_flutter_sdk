@Timeout(Duration(minutes: 5))
import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import 'soroban_test_support.dart';

final _server = SorobanServer(testnetRpcUrl);

/// The hello contract has no state, so the tests that only call it share one
/// instance.
final _helloContract = deploySharedContract(
  _server,
  'soroban_hello_world_contract',
);

/// A client that reads the specification from the deployed contract.
Future<SorobanClient> _openClient(
  String contractId, {
  required KeyPair source,
}) => SorobanClient.forClientOptions(
  options: testnetClientOptions(
    _server,
    contractId: contractId,
    source: source,
  ),
);

/// The number of transactions of [source] since [start], as of the ledger
/// [asOf] or else the latest ledger.
Future<int> _transactionCount(
  KeyPair source, {
  required AccountState start,
  int? asOf,
}) async {
  final state = asOf == null
      ? await latestAccountState(_server, source)
      : await accountState(_server, source, asOf: asOf);
  return _countBetween(start, state);
}

int _countBetween(AccountState start, AccountState end) =>
    (end.sequenceNumber - start.sequenceNumber).toInt();

/// The authorization entries that the operation of a simulated transaction
/// holds.
List<SorobanAuthorizationEntry> _authorizationEntries(
  AssembledTransaction transaction,
) => (transaction.tx!.operations.single as InvokeHostFunctionOperation).auth;

/// Arguments that add [value] to the counter of [user] in the auth contract.
List<XdrSCVal> _incrementArgs(
  SorobanClient client, {
  required KeyPair user,
  required int value,
}) => client.funcArgsToXdrSCValues('increment', {
  'user': user.accountId,
  'value': value,
});

/// Mints [amount] of a token to [holder] and waits until the RPC serves the
/// ledger. The source account of [token] has to be the admin of the token.
Future<void> _mint(SorobanClient token, KeyPair holder, BigInt amount) async {
  final transaction = await token.buildInvokeMethodTx(
    name: 'mint',
    args: token.funcArgsToXdrSCValues('mint', {
      'to': holder.accountId,
      'amount': amount,
    }),
  );
  await awaitSuccess(_server, await transaction.signAndSend());
}

/// The balance of [holder] in the smallest unit of the token.
Future<BigInt> _balance(SorobanClient token, KeyPair holder) async {
  final balance = await token.invokeMethod(
    name: 'balance',
    args: token.funcArgsToXdrSCValues('balance', {'id': holder.accountId}),
  );
  return balance.toBigInt()!;
}

Iterable<String> _base64(List<XdrSCVal> values) =>
    values.map((value) => value.toBase64EncodedXdrString());

Matcher _isGreeting(String name) => isA<XdrSCVal>().having(
  (value) => value.vec?.map((element) => element.sym),
  'symbols',
  ['Hello', name],
);

Matcher _throwsMessage(String text) => throwsA(
  isA<Exception>().having(
    (error) => error.toString(),
    'message',
    contains(text),
  ),
);

void main() {
  test('code is installed once and deployed with a salt', () async {
    final source = await fundedKeyPair(_server);
    final start = await latestAccountState(_server, source);
    final wasm = await newContractWasm('soroban_hello_world_contract');
    final wasmHash = Util.bytesToHex(Util.hash(wasm));
    final installRequest = InstallRequest(
      wasmBytes: wasm,
      sourceAccountKeyPair: source,
      network: Network.TESTNET,
      rpcUrl: testnetRpcUrl,
      server: _server,
    );

    expect(
      await SorobanClient.install(installRequest: installRequest),
      wasmHash,
    );
    final installed = await awaitTransaction(_server, source, after: start);
    expect(_countBetween(start, installed), 1);

    expect(
      await SorobanClient.install(installRequest: installRequest),
      wasmHash,
    );
    expect(await _transactionCount(source, start: start), 1);

    expect(
      await SorobanClient.install(installRequest: installRequest, force: true),
      wasmHash,
    );
    final forced = await awaitTransaction(_server, source, after: installed);
    expect(_countBetween(start, forced), 2);

    final salt = randomBytes32();
    final client = await SorobanClient.deploy(
      deployRequest: DeployRequest(
        sourceAccountKeyPair: source,
        network: Network.TESTNET,
        rpcUrl: testnetRpcUrl,
        wasmHash: wasmHash,
        salt: XdrUint256(salt),
        server: _server,
      ),
    );
    expect(
      client.getContractId(),
      Address.deriveContractId(
        deployer: Address.forAccountId(source.accountId),
        salt: salt,
        network: Network.TESTNET,
      ),
    );
    final deployed = await awaitTransaction(_server, source, after: forced);
    expect(_countBetween(start, deployed), 3);
  });

  test('a method is called with arguments of the specification', () async {
    final hello = await _helloContract;
    final client = await _openClient(hello.contractId, source: hello.deployer);
    expect(client.getMethodNames(), ['hello']);

    final spec = client.getContractSpec();
    expect(spec.funcs().map((function) => function.name), ['hello']);
    final function = spec.getFunc('hello')!;
    expect(function.name, 'hello');
    expect(function.inputs.map((input) => input.name), ['to']);

    final john = [XdrSCVal.forSymbol('John')];
    expect(
      await client.invokeMethod(name: 'hello', args: john),
      _isGreeting('John'),
    );
    final maria = spec.funcArgsToXdrSCValues('hello', {'to': 'Maria'});
    expect(_base64(maria), _base64([XdrSCVal.forSymbol('Maria')]));
    expect(
      await client.invokeMethod(name: 'hello', args: maria),
      _isGreeting('Maria'),
    );
  });

  test('another user authorizes a call', () async {
    final [source, user] = await Future.wait([
      fundedKeyPair(_server),
      fundedKeyPair(_server),
    ]);
    final deployed = await deployContract(
      _server,
      'soroban_auth_contract',
      source: source,
    );
    final contractId = deployed.getContractId();
    final client = await _openClient(contractId, source: source);
    expect(client.getContractId(), contractId);
    expect(client.getMethodNames(), ['increment']);
    final start = await latestAccountState(_server, source);

    // The signature of the source account on the transaction covers its own
    // authorization.
    final ownTransaction = await client.buildInvokeMethodTx(
      name: 'increment',
      args: _incrementArgs(client, user: source, value: 3),
    );
    expect(ownTransaction.needsNonInvokerSigningBy(), isEmpty);
    final ownCall = await ownTransaction.signAndSend();
    final ownCallLedger = await awaitSuccess(_server, ownCall);
    expect(ownCall.getResultValue()!.u32!.uint32, 3);
    expect(
      await _transactionCount(source, start: start, asOf: ownCallLedger),
      1,
    );

    // Another account has to sign its authorization entry.
    final userArgs = _incrementArgs(client, user: user, value: 4);
    await expectLater(
      client.invokeMethod(name: 'increment', args: userArgs),
      _throwsMessage('needsNonInvokerSigningBy'),
    );
    expect(await _transactionCount(source, start: start), 1);

    final transaction = await client.buildInvokeMethodTx(
      name: 'increment',
      args: userArgs,
    );
    expect(transaction.needsNonInvokerSigningBy(), [user.accountId]);
    await transaction.signAuthEntries(signerKeyPair: user);
    expect(transaction.needsNonInvokerSigningBy(), isEmpty);
    final entry = _authorizationEntries(transaction).single;
    expect(
      entry.credentials.arm,
      XdrSorobanCredentialsType.SOROBAN_CREDENTIALS_ADDRESS_V2,
    );
    final credentials = entry.credentials.innerAddressCredentials!;
    expect(credentials.address.accountId, user.accountId);
    expectSignature(credentials.signature, signer: user, entry: entry);

    final userCall = await transaction.signAndSend();
    final userCallLedger = await awaitSuccess(_server, userCall);
    expect(userCall.getResultValue()!.u32!.uint32, 4);
    // By default a signature expires 100 ledgers after the latest one. That
    // one lay between the two calls.
    expect(
      credentials.signatureExpirationLedger,
      inInclusiveRange(ownCallLedger + 100, userCallLedger + 99),
    );
    final afterUserCall = await accountState(
      _server,
      source,
      asOf: userCallLedger,
    );
    expect(_countBetween(start, afterUserCall), 2);

    // The contract keeps one counter per user and adds each value to it.
    final sum = await client.invokeMethod(
      name: 'increment',
      args: _incrementArgs(client, user: source, value: 5),
    );
    expect(sum.u32!.uint32, 8);
    final end = await awaitTransaction(_server, source, after: afterUserCall);
    expect(_countBetween(start, end), 3);
  });

  test('two users swap tokens in a transaction of a third account', () async {
    final [source, alice, bob] = await Future.wait([
      fundedKeyPair(_server),
      fundedKeyPair(_server),
      fundedKeyPair(_server),
    ]);
    final swap = await deployContract(
      _server,
      'soroban_atomic_swap_contract',
      source: source,
    );
    final deployedA = await deployToken(_server, 'TokenA', admin: source);
    final deployedB = await deployToken(_server, 'TokenB', admin: source);
    final tokenAId = deployedA.getContractId();
    final tokenBId = deployedB.getContractId();
    final tokenA = await _openClient(tokenAId, source: source);
    final tokenB = await _openClient(tokenBId, source: source);
    expect(
      tokenA.getContractSpec().funcs().map((function) => function.name),
      unorderedEquals([
        '__constructor',
        'allowance',
        'approve',
        'balance',
        'burn',
        'burn_from',
        'decimals',
        'mint',
        'name',
        'set_admin',
        'symbol',
        'transfer',
        'transfer_from',
      ]),
    );

    final mintedAmount = BigInt.from(10000000000000);
    await _mint(tokenA, alice, mintedAmount);
    await _mint(tokenB, bob, mintedAmount);
    expect(await _balance(tokenA, alice), mintedAmount);
    expect(await _balance(tokenB, bob), mintedAmount);

    final args = swap.funcArgsToXdrSCValues('swap', {
      'a': alice.accountId,
      'b': bob.accountId,
      'token_a': tokenAId,
      'token_b': tokenBId,
      'amount_a': 1000,
      'min_b_for_a': 4500,
      'amount_b': 5000,
      'min_a_for_b': 950,
    });
    expect(
      _base64(args),
      _base64([
        XdrSCVal.forAccountAddress(alice.accountId),
        XdrSCVal.forAccountAddress(bob.accountId),
        XdrSCVal.forContractAddress(tokenAId),
        XdrSCVal.forContractAddress(tokenBId),
        for (final amount in [1000, 4500, 5000, 950])
          XdrSCVal.forI128BigInt(BigInt.from(amount)),
      ]),
    );

    final transaction = await swap.buildInvokeMethodTx(
      name: 'swap',
      args: args,
    );
    expect(transaction.getSimulationData().auth, hasLength(2));
    expect(
      transaction.needsNonInvokerSigningBy(),
      unorderedEquals([alice.accountId, bob.accountId]),
    );

    final expirationLedger = await latestLedgerSequence(_server) + 50;
    await transaction.signAuthEntries(
      signerKeyPair: alice,
      validUntilLedgerSeq: expirationLedger,
    );
    // Bob signs elsewhere: the entry travels to the signer and back as base64
    // XDR.
    await transaction.signAuthEntries(
      signerKeyPair: KeyPair.fromAccountId(bob.accountId),
      validUntilLedgerSeq: expirationLedger,
      authorizeEntryDelegate: (entry, network) async {
        final received = SorobanAuthorizationEntry.fromBase64EncodedXdr(
          entry.toBase64EncodedXdrString(),
        );
        received.sign(bob, network);
        return SorobanAuthorizationEntry.fromBase64EncodedXdr(
          received.toBase64EncodedXdrString(),
        );
      },
    );
    for (final signer in [alice, bob]) {
      final entry = _authorizationEntries(transaction).singleWhere(
        (entry) =>
            entry.credentials.innerAddressCredentials!.address.accountId ==
            signer.accountId,
      );
      final credentials = entry.credentials.innerAddressCredentials!;
      expect(credentials.signatureExpirationLedger, expirationLedger);
      expectSignature(credentials.signature, signer: signer, entry: entry);
    }

    transaction.sign();
    final envelope = transaction.signed!.toEnvelopeXdrBase64();
    expect(
      AbstractTransaction.fromEnvelopeXdrString(envelope).toEnvelopeXdrBase64(),
      envelope,
    );
    final response = await transaction.send();
    await awaitSuccess(_server, response);
    expect(response.getResultValue()!.discriminant, XdrSCValType.SCV_VOID);

    // The contract transfers the minimum amounts: 950 of token A and 4500 of
    // token B.
    expect(await _balance(tokenA, alice), BigInt.from(9999999999050));
    expect(await _balance(tokenB, alice), BigInt.from(4500));
    expect(await _balance(tokenA, bob), BigInt.from(950));
    expect(await _balance(tokenB, bob), BigInt.from(9999999995500));
  });

  test('a transaction is built first and simulated later', () async {
    final source = await fundedKeyPair(_server);
    final client = await deployContract(
      _server,
      'soroban_auth_contract',
      source: source,
    );
    const fee = 2500;
    const value = 6;

    final transaction = await client.buildInvokeMethodTx(
      name: 'increment',
      args: _incrementArgs(client, user: source, value: value),
      methodOptions: MethodOptions(fee: fee, simulate: false),
    );
    expect(transaction.raw, isNotNull);
    expect(transaction.tx, isNull);
    expect(transaction.simulationResponse, isNull);

    await transaction.simulate();
    transaction.sign();
    final response = await transaction.send();
    await awaitSuccess(_server, response);
    expect(response.getResultValue()!.u32!.uint32, value);
    final resourceFee = transaction.simulationResponse!.minResourceFee!;
    expect(
      response.xdrTransactionEnvelope!.v1!.tx.fee.uint32,
      fee + resourceFee,
    );
  });

  test('a read call is sent only by force', () async {
    final hello = await _helloContract;
    final source = await fundedKeyPair(_server);
    final client = await _openClient(hello.contractId, source: source);
    final start = await latestAccountState(_server, source);
    final args = [XdrSCVal.forSymbol('Maria')];

    final transaction = await client.buildInvokeMethodTx(
      name: 'hello',
      args: args,
    );
    expect(transaction.isReadCall(), isTrue);
    expect(transaction.sign, _throwsMessage('This is a read call'));
    expect(
      await client.invokeMethod(name: 'hello', args: args),
      _isGreeting('Maria'),
    );
    expect(await _transactionCount(source, start: start), 0);

    expect(
      await client.invokeMethod(name: 'hello', args: args, force: true),
      _isGreeting('Maria'),
    );
    final end = await awaitTransaction(_server, source, after: start);
    expect(_countBetween(start, end), 1);
  });

  test('the error of a contract is reported with its code', () async {
    final source = await fundedKeyPair(_server);
    final client = await deployContract(
      _server,
      'soroban_bindings_spec_test_contract',
      source: source,
    );
    final start = await latestAccountState(_server, source);
    const numberMustBeOdd = 1;

    await expectLater(
      client.invokeMethod(name: 'u32_fail_on_even', args: [XdrSCVal.forU32(2)]),
      throwsContractError(numberMustBeOdd),
    );
    final result = await client.invokeMethod(
      name: 'u32_fail_on_even',
      args: [XdrSCVal.forU32(3)],
    );
    expect(result.u32!.uint32, 3);

    // A transaction that a call sent would be in one of the next two ledgers.
    final secondLedger = await latestLedgerSequence(_server) + 2;
    expect(
      await _transactionCount(source, start: start, asOf: secondLedger),
      0,
    );
  });
}

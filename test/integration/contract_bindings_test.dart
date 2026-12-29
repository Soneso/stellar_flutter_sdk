@Timeout(Duration(minutes: 5))
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../contract_bindings/atomic_swap_contract_client.dart';
import '../contract_bindings/auth_contract_client.dart';
import '../contract_bindings/bindings_spec_test_contract_client.dart';
import '../contract_bindings/option_shapes_contract_client.dart';
import '../contract_bindings/token_contract_client.dart';
import 'horizon_test_support.dart';
import 'soroban_test_support.dart';

final _server = SorobanServer(testnetRpcUrl);

/// Its functions return their arguments and have no state, so the tests that
/// call it share one instance.
final _specContract = deploySharedContract(
  _server,
  'soroban_bindings_spec_test_contract',
);

Future<TokenContract> _openToken(
  SorobanClient token, {
  required KeyPair source,
}) => TokenContract.forContractId(
  sourceAccountKeyPair: source,
  contractId: token.getContractId(),
  network: Network.TESTNET,
  rpcUrl: testnetRpcUrl,
);

/// The bytes of the only argument of the contract call in [transaction].
Uint8List _stringArgument(Transaction transaction) {
  final operation = transaction.operations.single;
  final function = (operation as InvokeHostFunctionOperation).function;
  return (function as InvokeContractHostFunction).arguments!.single.strBytes!;
}

void main() {
  test('the auth contract adds to the counter of a user', () async {
    final [source, user] = await Future.wait([
      fundedKeyPair(_server),
      fundedKeyPair(_server),
    ]);
    final deployed = await deployContract(
      _server,
      'soroban_auth_contract',
      source: source,
    );
    final contract = await AuthContract.forContractId(
      sourceAccountKeyPair: source,
      contractId: deployed.getContractId(),
      network: Network.TESTNET,
      rpcUrl: testnetRpcUrl,
    );
    expect(contract.getContractId(), deployed.getContractId());

    final start = await latestAccountState(_server, source);
    final sourceAddress = Address.forAccountId(source.accountId);
    expect(await contract.increment(user: sourceAddress, value: 10), 10);
    final afterFirst = await awaitTransaction(_server, source, after: start);
    // The contract adds each value to the counter of the user.
    expect(await contract.increment(user: sourceAddress, value: 5), 15);
    await awaitTransaction(_server, source, after: afterFirst);

    // Another account has to sign its authorization entry.
    final transaction = await contract.buildIncrementTx(
      user: Address.forAccountId(user.accountId),
      value: 7,
    );
    expect(transaction.needsNonInvokerSigningBy(), [user.accountId]);
    await transaction.signAuthEntries(signerKeyPair: user);
    final response = await transaction.signAndSend();
    await awaitSuccess(_server, response);
    expect(response.getResultValue()!.u32!.uint32, 7);
  });

  test('two users swap tokens in a transaction of a third account', () async {
    final [source, alice, bob] = await Future.wait([
      fundedKeyPair(_server),
      fundedKeyPair(_server),
      fundedKeyPair(_server),
    ]);
    final aliceAddress = Address.forAccountId(alice.accountId);
    final bobAddress = Address.forAccountId(bob.accountId);

    final deployedSwap = await deployContract(
      _server,
      'soroban_atomic_swap_contract',
      source: source,
    );
    final deployedA = await deployToken(_server, 'TokenA', admin: source);
    final deployedB = await deployToken(_server, 'TokenB', admin: source);
    final swapContract = await AtomicSwapContract.forContractId(
      sourceAccountKeyPair: source,
      contractId: deployedSwap.getContractId(),
      network: Network.TESTNET,
      rpcUrl: testnetRpcUrl,
    );
    final tokenA = await _openToken(deployedA, source: source);
    final tokenB = await _openToken(deployedB, source: source);

    final mintedAmount = BigInt.from(10000000000000);
    for (final (token, holder) in [
      (tokenA, aliceAddress),
      (tokenB, bobAddress),
    ]) {
      final mint = await token.buildMintTx(to: holder, amount: mintedAmount);
      await awaitSuccess(_server, await mint.signAndSend());
      expect(await token.balance(id: holder), mintedAmount);
    }

    final allowance = BigInt.from(250);
    final approval = await tokenA.buildApproveTx(
      from: aliceAddress,
      spender: bobAddress,
      amount: allowance,
      expirationLedger: await latestLedgerSequence(_server) + 100,
    );
    await approval.signAuthEntries(signerKeyPair: alice);
    await awaitSuccess(_server, await approval.signAndSend());
    expect(
      await tokenA.allowance(from: aliceAddress, spender: bobAddress),
      allowance,
    );

    final swap = await swapContract.buildSwapTx(
      a: aliceAddress,
      b: bobAddress,
      tokenA: Address.forContractId(deployedA.getContractId()),
      tokenB: Address.forContractId(deployedB.getContractId()),
      amountA: BigInt.from(1000),
      minBForA: BigInt.from(4500),
      amountB: BigInt.from(5000),
      minAForB: BigInt.from(950),
    );
    expect(
      swap.needsNonInvokerSigningBy(),
      unorderedEquals([alice.accountId, bob.accountId]),
    );
    await swap.signAuthEntries(signerKeyPair: alice);
    await swap.signAuthEntries(signerKeyPair: bob);
    final response = await swap.signAndSend();
    await awaitSuccess(_server, response);
    expect(response.getResultValue()!.discriminant, XdrSCValType.SCV_VOID);

    // The contract transfers the minimum amounts: 950 of token A and 4500 of
    // token B.
    expect(await tokenA.balance(id: aliceAddress), BigInt.from(9999999999050));
    expect(await tokenB.balance(id: aliceAddress), BigInt.from(4500));
    expect(await tokenA.balance(id: bobAddress), BigInt.from(950));
    expect(await tokenB.balance(id: bobAddress), BigInt.from(9999999995500));
  });

  test('every type of the specification returns as it was sent', () async {
    final specContract = await _specContract;
    final accountId = specContract.deployer.accountId;
    final contract = await BindingsSpecTestContract.forContractId(
      sourceAccountKeyPair: specContract.deployer,
      contractId: specContract.contractId,
      network: Network.TESTNET,
      rpcUrl: testnetRpcUrl,
    );

    final u64Max = (BigInt.one << 64) - BigInt.one;
    expect(await contract.u64(u64: u64Max), u64Max);
    final i64Min = -(BigInt.one << 63);
    expect(await contract.i64(i64: i64Min), i64Min);
    const i32Min = -2147483648;
    expect(await contract.i32(i32: i32Min), i32Min);
    final timepoint = BigInt.from(1700000000);
    expect(await contract.timepoint(timepoint: timepoint), timepoint);
    final duration = BigInt.from(987654321);
    expect(await contract.duration(duration: duration), duration);
    final u128Max = (BigInt.one << 128) - BigInt.one;
    expect(await contract.u128(u128: u128Max), u128Max);
    final i128Min = -(BigInt.one << 127);
    expect(await contract.i128(i128: i128Min), i128Min);
    final u256Max = (BigInt.one << 256) - BigInt.one;
    expect(await contract.u256(u256: u256Max), u256Max);
    final i256Min = -(BigInt.one << 255);
    expect(await contract.i256(i256: i256Min), i256Min);

    final bytes = Uint8List.fromList([0x00, 0x01, 0x02, 0xFE, 0xFF]);
    expect(await contract.bytes(bytes: bytes), bytes);
    const string = 'Grüße, Soroban';
    expect(await contract.string(string: string), string);
    const u32Max = 4294967295;
    expect(await contract.vec(vec: [3, u32Max, 1]), [3, u32Max, 1]);
    // The network refuses a map whose keys do not ascend, so the generated
    // code sorts them.
    final map = {7: false, 1: true, 2: true};
    expect(await contract.map(map: map), map);
    expect(await contract.tuple(tuple: ('hello', 42)), ('hello', 42));
    expect(await contract.option(option: 123), 123);
    expect(await contract.option(option: null), isNull);
    const queen = BindingsSpecTestContractRoyalCard.Queen;
    expect(await contract.card(card: queen), queen);

    final address = Address.forAccountId(accountId);
    expect((await contract.address(address: address)).accountId, accountId);
    final muxedAccountId = MuxedAccount(
      accountId,
      BigInt.from(123456789),
    ).accountId;
    final muxedAddress = await contract.muxedAddress(
      address: Address.forMuxedAccountId(muxedAccountId),
    );
    expect(muxedAddress.muxedAccountId, muxedAccountId);

    const strukt = BindingsSpecTestContractSimpleStruct(
      a: 42,
      b: true,
      c: 'world',
    );
    expect(await contract.strukt(strukt: strukt), strukt);
    expect(await contract.struktHel(strukt: strukt), ['Hello', 'world']);

    final second = BindingsSpecTestContractSimpleEnum.second();
    expect(await contract.simple(simple: second), second);
    final i128Max = (BigInt.one << 127) - BigInt.one;
    for (final union in [
      BindingsSpecTestContractComplexEnum.void_(),
      BindingsSpecTestContractComplexEnum.struct(strukt),
      BindingsSpecTestContractComplexEnum.tuple(
        BindingsSpecTestContractTupleStruct((strukt, second)),
      ),
      BindingsSpecTestContractComplexEnum.enum_(second),
      BindingsSpecTestContractComplexEnum.asset((address, i128Max)),
    ]) {
      expect(await contract.complex(complex: union), union);
    }

    // The function `void` and the parameter `finally` have names that are
    // reserved words in Dart.
    await contract.void_();
    expect(await contract.from(finally_: 'keyword'), 'keyword');

    expect(await contract.u32FailOnEven(u32: 7), 7);
    const numberMustBeOdd = 1;
    await expectLater(
      contract.u32FailOnEven(u32: 8),
      throwsContractError(numberMustBeOdd),
    );
  });

  // The bytes 0xFF and 0xFE never occur in UTF-8. The generated `string` takes
  // a Dart `String`, which cannot hold them.
  test('a string that is not UTF-8 keeps its bytes', () async {
    final specContract = await _specContract;
    final client = await SorobanClient.forClientOptions(
      options: testnetClientOptions(
        _server,
        contractId: specContract.contractId,
        source: specContract.deployer,
      ),
    );
    final bytes = Uint8List.fromList([0xFF, 0xFE, 0x20, 0x61, 0x62, 0x63]);
    final args = [XdrSCVal.forStringBytes(bytes)];

    final simulated = await client.invokeMethod(name: 'string', args: args);
    expect(simulated.strBytes, bytes);

    final transaction = await client.buildInvokeMethodTx(
      name: 'string',
      args: args,
    );
    final response = await transaction.signAndSend(force: true);
    await awaitSuccess(_server, response);
    expect(response.getResultValue()!.strBytes, bytes);

    final hash = response.txHash!;
    final horizonRecord = await readIngested(
      () => StellarSDK.TESTNET.transactions.transaction(hash),
    );
    for (final envelope in [response.envelopeXdr!, horizonRecord.envelopeXdr]) {
      final decoded =
          AbstractTransaction.fromEnvelopeXdrString(envelope) as Transaction;
      expect(_stringArgument(decoded), bytes);
      expect(Util.bytesToHex(decoded.hash(Network.TESTNET)), hash);
    }
  });

  test('an option is empty or set inside other types', () async {
    final source = await fundedKeyPair(_server);
    final deployed = await deployContract(
      _server,
      'soroban_bindings_option_shapes_contract',
      source: source,
    );
    final contract = await OptionShapesContract.forContractId(
      sourceAccountKeyPair: source,
      contractId: deployed.getContractId(),
      network: Network.TESTNET,
      rpcUrl: testnetRpcUrl,
    );

    for (final tuple in [(77, 5), (null, 5)]) {
      expect(await contract.optTuple(tuple: tuple), tuple);
    }
    for (final strukt in [
      OptionShapesContractMaybeStruct(flag: 1, maybe: 99),
      OptionShapesContractMaybeStruct(flag: 2, maybe: null),
    ]) {
      expect(await contract.optStrukt(strukt: strukt), strukt);
    }
    final map = {9: null, 3: 30, 6: null, 1: 10};
    expect(await contract.optMap(map: map), map);
    for (final union in [
      OptionShapesContractOptUnion.nothing(),
      OptionShapesContractOptUnion.maybe(21),
      OptionShapesContractOptUnion.maybe(null),
    ]) {
      expect(await contract.optUnion(union: union), union);
    }
    // The name of the function is `default`, a reserved word in Dart.
    expect(await contract.default_(value: 314), 314);
  });
}

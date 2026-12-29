@Timeout(Duration(minutes: 5))
import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../tests_util.dart';
import 'horizon_test_support.dart';
import 'soroban_test_support.dart';

final _server = SorobanServer(testnetRpcUrl);

typedef _IssuedAsset = ({
  Asset asset,
  String contractId,
  KeyPair issuer,
  KeyPair holderA,
  KeyPair holderB,
});

/// Issues a new asset TEST, opens the trustlines of two holders, pays 1000
/// TEST to the first one and deploys the contract of the asset at the ID that
/// the asset gives. The network has to store the deployment, which takes
/// [constructorArgs] as they are, as a host function of the type [deployedAs].
Future<_IssuedAsset> _issueAsset({
  List<XdrSCVal>? constructorArgs,
  required XdrHostFunctionType deployedAs,
}) async {
  final sdk = StellarSDK.TESTNET;
  final [issuer, holderA, holderB] = await Future.wait([
    fundedKeyPair(_server, horizon: sdk),
    fundedKeyPair(_server, horizon: sdk),
    fundedKeyPair(_server, horizon: sdk),
  ]);
  final asset = AssetTypeCreditAlphaNum4('TEST', issuer.accountId);
  final issued = await submit(
    sdk,
    [
      for (final holder in [holderA, holderB])
        ChangeTrustOperationBuilder(
          asset,
          ChangeTrustOperationBuilder.MAX_LIMIT,
        ).setSourceAccount(holder.accountId).build(),
      PaymentOperationBuilder(holderA.accountId, asset, '1000').build(),
    ],
    source: await sdk.accounts.account(issuer.accountId),
    signers: [issuer, holderA, holderB],
  );
  await awaitLedger(_server, issued.ledger);

  final deployed = await simulateAndSend(
    _server,
    DeploySACWithAssetHostFunction(asset, constructorArgs: constructorArgs),
    source: issuer,
  );
  final contractId = asset.contractId(Network.TESTNET);
  expect(
    StrKey.encodeContractIdHex(deployed.getCreatedContractId()!),
    contractId,
  );
  final operation = deployed.xdrTransactionEnvelope!.v1!.tx.operations.single;
  expect(operation.body.invokeHostFunctionOp!.function.type, deployedAs);
  return (
    asset: asset,
    contractId: contractId,
    issuer: issuer,
    holderA: holderA,
    holderB: holderB,
  );
}

SACClient _openClient(Asset asset, {required KeyPair source}) =>
    SACClient.forAsset(
      asset: asset,
      sourceAccountKeyPair: source,
      network: Network.TESTNET,
      rpcUrl: testnetRpcUrl,
      server: _server,
    );

SACClient _openReader(Asset asset) => SACClient.readOnlyForAsset(
  asset: asset,
  network: Network.TESTNET,
  rpcUrl: testnetRpcUrl,
  server: _server,
);

void main() {
  test('an asset is read and transferred through its contract', () async {
    final (
      :asset,
      :contractId,
      :issuer,
      :holderA,
      :holderB,
    ) = await _issueAsset(
      deployedAs: XdrHostFunctionType.HOST_FUNCTION_TYPE_CREATE_CONTRACT,
    );
    final a = Address.forAccountId(holderA.accountId);
    final b = Address.forAccountId(holderB.accountId);

    // The contract has no wasm that holds a specification.
    final detected = await SorobanClient.forClientOptions(
      options: testnetClientOptions(
        _server,
        contractId: contractId,
        source: holderA,
      ),
    );
    expect(
      detected.getMethodNames(),
      unorderedEquals([
        'admin',
        'allowance',
        'approve',
        'authorized',
        'balance',
        'burn',
        'burn_from',
        'clawback',
        'decimals',
        'mint',
        'name',
        'set_admin',
        'set_authorized',
        'symbol',
        'transfer',
        'transfer_from',
        'trust',
      ]),
    );

    final reader = _openReader(asset);
    expect(reader.contractId, contractId);
    expect(await reader.decimals(), 7);
    expect(await reader.name(), 'TEST:${issuer.accountId}');
    expect(await reader.symbol(), 'TEST');

    Future<void> expectBalances({required int ofA, required int ofB}) async {
      expect(await reader.balance(a), BigInt.from(ofA));
      expect(await reader.balance(b), BigInt.from(ofB));
    }

    // The issuer paid 1000 TEST, and an amount has 7 decimals.
    await expectBalances(ofA: 10000000000, ofB: 0);
    for (final client in [
      SACClient.readOnlyForContractId(
        contractId: contractId,
        network: Network.TESTNET,
        rpcUrl: testnetRpcUrl,
        server: _server,
      ),
      SACClient.forContractId(
        contractId: contractId,
        sourceAccountKeyPair: holderA,
        network: Network.TESTNET,
        rpcUrl: testnetRpcUrl,
        server: _server,
      ),
    ]) {
      expect(await client.balance(a), BigInt.from(10000000000));
    }

    final clientOfA = _openClient(asset, source: holderA);
    await awaitSuccess(
      _server,
      await clientOfA.transferAndSend(
        to: b,
        amount: SACClient.toBaseUnits('100'),
      ),
    );
    await expectBalances(ofA: 9000000000, ofB: 1000000000);

    // A transfer to a muxed account credits the account, and the event carries
    // the ID.
    final muxedAmount = BigInt.from(250000000);
    final muxedId = BigInt.from(4242);
    final muxedTransfer = await clientOfA.transfer(
      from: a,
      to: Address.forMuxedAccountId(
        MuxedAccount(holderB.accountId, muxedId).accountId,
      ),
      amount: muxedAmount,
    );
    final muxedResponse = await muxedTransfer.signAndSend();
    await awaitSuccess(_server, muxedResponse);
    final event = transferEvent(muxedResponse);
    expect(
      event.body.v0!.topics.map((topic) => topic.toBase64EncodedXdrString()),
      [
        XdrSCVal.forSymbol('transfer'),
        a.toXdrSCVal(),
        b.toXdrSCVal(),
        XdrSCVal.forString('TEST:${issuer.accountId}'),
      ].map((topic) => topic.toBase64EncodedXdrString()),
    );
    final data = eventDataMap(event);
    expect(data['amount']!.toBigInt(), muxedAmount);
    expect(data['to_muxed_id']!.u64!.uint64, muxedId);
    await expectBalances(ofA: 8750000000, ofB: 1250000000);

    // The issuer is the source account, so A authorizes the transfer with an
    // entry.
    final authorizedTransfer = await _openClient(
      asset,
      source: issuer,
    ).transfer(from: a, to: b, amount: SACClient.toBaseUnits('10.5'));
    expect(authorizedTransfer.needsNonInvokerSigningBy(), [holderA.accountId]);
    await authorizedTransfer.signAuthEntries(signerKeyPair: holderA);
    await awaitSuccess(_server, await authorizedTransfer.signAndSend());
    await expectBalances(ofA: 8645000000, ofB: 1355000000);

    // The contract of every asset reports a balance that is too low with this
    // code.
    const balanceError = 10;
    await expectLater(
      clientOfA.transferAndSend(to: b, amount: BigInt.from(8645000001)),
      throwsContractError(balanceError),
    );

    final nativeReader = _openReader(Asset.NATIVE);
    expect(
      nativeReader.contractId,
      'CDLZFC3SYJYDZT7K67VZ75HPJVIEUVNIXF47ZG2FB2RMQQVU2HHGCYSC',
    );
    // Friendbot starts an account with 10,000 XLM, and B is the source of no
    // transaction, so it paid no fee.
    expect(await nativeReader.balance(b), BigInt.from(100000000000));
    expect(await nativeReader.decimals(), 7);
    expect(await nativeReader.name(), 'native');
    expect(await nativeReader.symbol(), 'native');
  });

  test('a transfer to a muxed contract credits the contract', () async {
    final issued = await _issueAsset(
      constructorArgs: [],
      deployedAs: XdrHostFunctionType.HOST_FUNCTION_TYPE_CREATE_CONTRACT_V2,
    );
    final client = _openClient(issued.asset, source: issued.holderA);
    final amount = BigInt.from(50000000);
    final id = BigInt.from(7);
    final a = Address.forAccountId(issued.holderA.accountId);
    final transfer = await client.transfer(
      from: a,
      to: Address.forMuxedContract(contractId: issued.contractId, id: id),
      amount: amount,
    );
    final response = await transfer.signAndSend();
    await awaitSuccess(_server, response);

    final data = eventDataMap(transferEvent(response));
    expect(data['amount']!.toBigInt(), amount);
    expect(data['to_muxed_id']!.u64!.uint64, id);
    // A held 1000 TEST, and the contract without the ID is credited.
    expect(await client.balance(a), BigInt.from(9950000000));
    expect(
      await client.balance(Address.forContractId(issued.contractId)),
      amount,
    );
  });
}

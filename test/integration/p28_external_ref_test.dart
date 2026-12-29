@Timeout(Duration(minutes: 5))
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import 'soroban_test_support.dart';

final _server = SorobanServer(testnetRpcUrl);

void main() {
  // An external reference (CAP-85) names a contract and a tag under which it
  // stores the hash of the code. The source of the owner contract, which
  // stores these entries, is in tools/p28-owner-fixture.
  test('a contract runs the code of an external reference', () async {
    final source = await fundedKeyPair(_server);
    final ownerClient = await deployContract(
      _server,
      'p28_owner_fixture',
      source: source,
    );
    expect(ownerClient.getMethodNames(), contains('set_executable'));
    final owner = Address.forContractId(ownerClient.getContractId());

    final targetWasmHash = await installContract(
      _server,
      'soroban_hello_world_contract',
      source: source,
    );
    final targetHashBytes = Util.hexToBytes(targetWasmHash);
    const tag = 'sdk-e2e-v1';
    final tagging = await ownerClient.buildInvokeMethodTx(
      name: 'set_executable',
      args: [XdrSCVal.forString(tag), XdrSCVal.forBytes(targetHashBytes)],
    );
    final taggedLedger = await awaitSuccess(
      _server,
      await tagging.signAndSend(),
    );

    XdrContractExecutableExternalRef reference(String tag) =>
        XdrContractExecutableExternalRef(
          owner.toXdr(),
          Uint8List.fromList(utf8.encode(tag)),
        );
    expect(
      await _server.getExternalRefWasmHash(reference(tag)),
      targetHashBytes,
    );

    // The lookup returns null also when the RPC refuses the ledger key, so the
    // test reads the key itself too.
    const unusedTag = 'no entry exists under this tag';
    final unusedKey = XdrLedgerKey.forContractData(
      owner.toXdr(),
      XdrSCVal.forExecutableTag(unusedTag),
      XdrContractDataDurability.PERSISTENT,
    );
    final unused = await ledgerEntries(_server, [
      unusedKey,
    ], asOf: taggedLedger);
    expect(unused.entries, isEmpty);
    expect(await _server.getExternalRefWasmHash(reference(unusedTag)), isNull);

    final salt = randomBytes32();
    final beforeDeployment = await latestAccountState(_server, source);
    final client = await SorobanClient.deployFromExternalRef(
      deployRequest: DeployFromExternalRefRequest.forTagString(
        sourceAccountKeyPair: source,
        network: Network.TESTNET,
        rpcUrl: testnetRpcUrl,
        executableOwner: owner,
        tag: tag,
        salt: XdrUint256(salt),
        server: _server,
      ),
    );
    await awaitTransaction(_server, source, after: beforeDeployment);
    final contractId = client.getContractId();
    expect(
      contractId,
      Address.deriveContractId(
        deployer: Address.forAccountId(source.accountId),
        salt: salt,
        network: Network.TESTNET,
      ),
    );
    expect(client.getMethodNames(), ['hello']);

    final instance = (await _server.getContractData(
      contractId,
      XdrSCVal.forLedgerKeyContractInstance(),
      XdrContractDataDurability.PERSISTENT,
    ))!;
    final executable =
        instance.ledgerEntryDataXdr.contractData!.val.instance!.executable;
    expect(
      executable.type,
      XdrContractExecutableType.CONTRACT_EXECUTABLE_EXTERNAL_REF,
    );
    final storedReference = executable.externalRef!;
    expect(
      storedReference.executableOwner.toStrKey(),
      ownerClient.getContractId(),
    );
    expect(storedReference.tag, utf8.encode(tag));

    final code = (await _server.loadContractCodeForContractId(contractId))!;
    expect(code.hash.hash, targetHashBytes);
    expect(code.code, await contractWasm('soroban_hello_world_contract'));
    final info = (await _server.loadContractInfoForContractId(contractId))!;
    expect(info.funcs.map((function) => function.name), ['hello']);

    final greeting = await client.invokeMethod(
      name: 'hello',
      args: [XdrSCVal.forSymbol('friend')],
    );
    expect(greeting.vec!.map((value) => value.sym), ['Hello', 'friend']);
  });
}

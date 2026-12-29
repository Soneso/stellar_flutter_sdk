// Tests for SorobanClient.deployFromExternalRef() and Address.deriveContractId().
//
// The deploy flow resolves the CAP-85 external reference before the
// transaction is built and loads the contract spec from the resolved wasm
// code entry. All RPC calls are served by a mocked Dio adapter; no network
// access. The submitted transaction envelope is decoded to verify the
// external-ref create host function it carries.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart' as dio;
import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import 'simulation_contract_error_fixtures.dart';

class MockDioAdapter implements dio.HttpClientAdapter {
  final Function(dio.RequestOptions) onRequest;

  MockDioAdapter(this.onRequest);

  @override
  Future<dio.ResponseBody> fetch(
    dio.RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    return onRequest(options);
  }

  @override
  void close({bool force = false}) {}
}

dio.ResponseBody jsonRpcResponse(dynamic id, Map<String, dynamic> result) {
  return dio.ResponseBody.fromString(
    jsonEncode({'jsonrpc': '2.0', 'id': id, 'result': result}),
    200,
    headers: {
      'content-type': [dio.Headers.jsonContentType],
    },
  );
}

dio.ResponseBody ledgerEntryResponse(
  Map<String, dynamic> requestBody,
  XdrLedgerEntryData entryData,
) {
  return jsonRpcResponse(requestBody['id'], {
    'entries': [
      {
        'key': (requestBody['params']['keys'] as List)[0],
        'xdr': entryData.toBase64EncodedXdrString(),
        'lastModifiedLedgerSeq': 99999,
      },
    ],
    'latestLedger': 100000,
  });
}

dio.ResponseBody emptyLedgerEntriesResponse(Map<String, dynamic> requestBody) {
  return jsonRpcResponse(requestBody['id'], {
    'entries': [],
    'latestLedger': 100000,
  });
}

XdrLedgerEntryData accountEntry(KeyPair keyPair) {
  final account = XdrAccountEntry(
    XdrAccountID(keyPair.xdrPublicKey),
    XdrInt64(BigInt.zero),
    XdrSequenceNumber(BigInt.from(1000)),
    XdrUint32(0),
    null,
    XdrUint32(0),
    XdrString32(''),
    XdrThresholds(Uint8List.fromList([1, 0, 0, 0])),
    [],
    XdrAccountEntryExt(0),
  );
  final entryData = XdrLedgerEntryData(XdrLedgerEntryType.ACCOUNT);
  entryData.account = account;
  return entryData;
}

XdrLedgerEntryData contractCodeEntry(Uint8List wasmHashBytes, Uint8List code) {
  final entryData = XdrLedgerEntryData(XdrLedgerEntryType.CONTRACT_CODE);
  entryData.contractCode = XdrContractCodeEntry(
    XdrContractCodeEntryExt(0),
    XdrHash(wasmHashBytes),
    code,
  );
  return entryData;
}

/// CONTRACT_DATA entry holding the wasm hash under the owner's executable
/// tag key, as served for a CAP-85 external reference resolution. The tag is
/// raw bytes; an executable tag is an XDR string, which carries arbitrary
/// bytes.
XdrLedgerEntryData executableTagEntry(
  String ownerContractIdHex,
  Uint8List tag,
  Uint8List wasmHashBytes,
) {
  final entryData = XdrLedgerEntryData(XdrLedgerEntryType.CONTRACT_DATA);
  entryData.contractData = XdrContractDataEntry(
    XdrExtensionPoint(0),
    Address.forContractId(ownerContractIdHex).toXdr(),
    XdrSCVal.forExecutableTagBytes(tag),
    XdrContractDataDurability.PERSISTENT,
    XdrSCVal.forBytes(wasmHashBytes),
  );
  return entryData;
}

/// Transaction data with a non-empty read-write footprint, so that the
/// deploy transaction is not considered a read call.
XdrSorobanTransactionData transactionDataWithWrites(KeyPair keyPair) {
  final key = XdrLedgerKey(XdrLedgerEntryType.ACCOUNT);
  key.account = XdrLedgerKeyAccount(XdrAccountID(keyPair.xdrPublicKey));
  final resources = XdrSorobanResources(
    XdrLedgerFootprint([], [key]),
    XdrUint32(0),
    XdrUint32(0),
    XdrUint32(0),
  );
  return XdrSorobanTransactionData(
    XdrSorobanTransactionDataExt(0),
    resources,
    XdrInt64(BigInt.zero),
  );
}

/// CONTRACT_DATA entry holding the contract instance of the deployed
/// contract, as read by the forClientOptions fallback after deployment.
XdrLedgerEntryData contractInstanceEntry(
  Uint8List contractIdBytes,
  Uint8List wasmHashBytes,
) {
  final executable = XdrContractExecutable(
    XdrContractExecutableType.CONTRACT_EXECUTABLE_WASM,
  );
  executable.wasmHash = XdrHash(wasmHashBytes);
  final instance = XdrSCContractInstance(executable, null);
  final contractAddress = XdrSCAddress(
    XdrSCAddressType.SC_ADDRESS_TYPE_CONTRACT,
  );
  contractAddress.contractId = XdrHash(contractIdBytes);
  final entryData = XdrLedgerEntryData(XdrLedgerEntryType.CONTRACT_DATA);
  entryData.contractData = XdrContractDataEntry(
    XdrExtensionPoint(0),
    contractAddress,
    XdrSCVal.forLedgerKeyContractInstance(),
    XdrContractDataDurability.PERSISTENT,
    XdrSCVal.forContractInstance(instance),
  );
  return entryData;
}

/// A SUCCESS getTransaction result whose meta carries [returnValue].
Map<String, dynamic> deployResultWithReturnValue(XdrSCVal returnValue) {
  final sorobanMeta = XdrSorobanTransactionMeta(
    XdrSorobanTransactionMetaExt(0),
    [],
    returnValue,
    [],
  );
  final meta = XdrTransactionMeta(3);
  meta.v3 = XdrTransactionMetaV3(
    XdrExtensionPoint(0),
    XdrLedgerEntryChanges([]),
    [],
    XdrLedgerEntryChanges([]),
    sorobanMeta,
  );
  return {
    'status': 'SUCCESS',
    'ledger': 99999,
    'createdAt': '1234567890',
    'applicationOrder': 1,
    'feeBump': false,
    'resultMetaXdr': meta.toBase64EncodedXdrString(),
  };
}

/// A SUCCESS getTransaction result whose meta returns the created contract
/// address, as required by [GetTransactionResponse.getCreatedContractId].
Map<String, dynamic> deploySuccessResult(Uint8List createdContractIdBytes) {
  final createdAddress = XdrSCAddress(
    XdrSCAddressType.SC_ADDRESS_TYPE_CONTRACT,
  );
  createdAddress.contractId = XdrHash(createdContractIdBytes);
  return deployResultWithReturnValue(XdrSCVal.forAddress(createdAddress));
}

/// Expects an [Exception] whose string form is exactly `Exception: [message]`.
Matcher throwsExceptionWithMessage(String message) => throwsA(
  isA<Exception>().having(
    (e) => e.toString(),
    'toString',
    'Exception: $message',
  ),
);

/// The deploy error for a contract [owner] without a wasm hash entry under
/// the [renderedTag].
String unresolvedMessage(String owner, String renderedTag) =>
    'external reference does not resolve: owner $owner holds no 32-byte '
    'wasm hash entry under tag $renderedTag';

/// The deploy error for an [owner] that is not a contract.
String nonContractOwnerMessage(String owner) =>
    'external reference owner $owner is not a contract: the executable owner '
    'of an external reference must be a contract';

void main() {
  const rpcUrl = 'https://soroban-testnet.stellar.org';
  const txHash =
      'a7d8f6c5e9b1a3d2f4c8e7b9a5c3d1f2e8b6c4d7a9e1f3b5c2d8e6a4b7c9d1e2';
  const ownerContractIdHex =
      'cdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcd';
  const executableTag = 'token-v1';

  final wasmHashBytes = Uint8List.fromList(List.generate(32, (i) => i + 1));
  final createdContractIdBytes = Uint8List(32);
  final createdContractId = StrKey.encodeContractId(createdContractIdBytes);
  final helloWasm = File(
    'test/wasm/soroban_hello_world_contract.wasm',
  ).readAsBytesSync();
  final fixedSalt = XdrUint256(Uint8List.fromList(List.filled(32, 0x11)));

  /// Serves the full external-ref deploy flow: the executable tag entry for
  /// the resolution, the wasm code entry for the spec preload, the source
  /// account, simulate, send and getTransaction. When [tagEntryExists] is
  /// false, the resolution request is answered with no entries. Every code
  /// entry request is answered with [code], the hello world module by
  /// default; with [firstCodeEntryMissing], the first one is answered with no
  /// entries. Requests are appended to [requestLog] as 'tag', 'code',
  /// 'instance', 'account', 'simulate', 'send' or 'getTx'; requested ledger
  /// keys and the submitted envelope are recorded into [capturedKeys] and
  /// [capturedEnvelopes]. The transaction succeeds with the contract id,
  /// unless [transactionResult] is given.
  SorobanServer externalRefDeployFlowMockServer(
    KeyPair keyPair,
    List<String> requestLog,
    List<XdrLedgerKey> capturedKeys,
    List<String> capturedEnvelopes, {
    bool tagEntryExists = true,
    Uint8List? code,
    bool firstCodeEntryMissing = false,
    Map<String, dynamic>? transactionResult,
    Map<String, dynamic>? simulationFailure,
  }) {
    final txData = transactionDataWithWrites(keyPair);
    final mockDio = dio.Dio();
    mockDio.httpClientAdapter = MockDioAdapter((options) {
      final requestBody = jsonDecode(options.data);
      switch (requestBody['method']) {
        case 'getLedgerEntries':
          final keyBase64 =
              (requestBody['params']['keys'] as List)[0] as String;
          final key = XdrLedgerKey.fromBase64EncodedXdrString(keyBase64);
          capturedKeys.add(key);
          if (key.discriminant == XdrLedgerEntryType.CONTRACT_DATA &&
              key.contractData?.key.discriminant ==
                  XdrSCValType.SCV_EXECUTABLE_TAG) {
            requestLog.add('tag');
            if (!tagEntryExists) {
              return emptyLedgerEntriesResponse(requestBody);
            }
            // The served entry holds the requested tag bytes, as a ledger
            // holding that entry would; the resolution is matched byte for
            // byte through the requested key.
            return ledgerEntryResponse(
              requestBody,
              executableTagEntry(
                ownerContractIdHex,
                key.contractData!.key.executableTag!,
                wasmHashBytes,
              ),
            );
          }
          if (key.discriminant == XdrLedgerEntryType.CONTRACT_CODE) {
            final firstCodeRead = !requestLog.contains('code');
            requestLog.add('code');
            if (firstCodeRead && firstCodeEntryMissing) {
              return emptyLedgerEntriesResponse(requestBody);
            }
            return ledgerEntryResponse(
              requestBody,
              contractCodeEntry(wasmHashBytes, code ?? helloWasm),
            );
          }
          if (key.discriminant == XdrLedgerEntryType.CONTRACT_DATA &&
              key.contractData?.key.discriminant ==
                  XdrSCValType.SCV_LEDGER_KEY_CONTRACT_INSTANCE) {
            requestLog.add('instance');
            return ledgerEntryResponse(
              requestBody,
              contractInstanceEntry(createdContractIdBytes, wasmHashBytes),
            );
          }
          requestLog.add('account');
          return ledgerEntryResponse(requestBody, accountEntry(keyPair));
        case 'simulateTransaction':
          if (simulationFailure != null)
            return jsonRpcResponse(requestBody['id'], simulationFailure);
          requestLog.add('simulate');
          return jsonRpcResponse(requestBody['id'], {
            'minResourceFee': '100000',
            'transactionData': txData.toBase64EncodedXdrString(),
            'results': [
              {
                'auth': [],
                'xdr': XdrSCVal.forU32(42).toBase64EncodedXdrString(),
              },
            ],
            'latestLedger': 100000,
          });
        case 'sendTransaction':
          requestLog.add('send');
          capturedEnvelopes.add(requestBody['params']['transaction'] as String);
          return jsonRpcResponse(requestBody['id'], {
            'status': 'PENDING',
            'hash': txHash,
            'latestLedger': 100000,
            'latestLedgerCloseTime': '1234567890',
          });
        case 'getTransaction':
          requestLog.add('getTx');
          return jsonRpcResponse(
            requestBody['id'],
            transactionResult ?? deploySuccessResult(createdContractIdBytes),
          );
        default:
          fail('Unexpected RPC method: ${requestBody['method']}');
      }
    });
    return SorobanServer(rpcUrl, httpClient: mockDio);
  }

  /// The host function of the invoke host function operation in the
  /// submitted envelope.
  HostFunction submittedHostFunction(List<String> capturedEnvelopes) {
    expect(capturedEnvelopes, hasLength(1));
    final tx = AbstractTransaction.fromEnvelopeXdrString(capturedEnvelopes[0]);
    expect(tx, isA<Transaction>());
    final op = (tx as Transaction).operations[0];
    expect(op, isA<InvokeHostFunctionOperation>());
    return (op as InvokeHostFunctionOperation).function;
  }

  test('external reference deploy retains simulation failure', () async {
    final c = syntheticErrorCases().first;
    final key = KeyPair.random();
    final log = <String>[];
    final envelopes = <String>[];
    final server = externalRefDeployFlowMockServer(
      key,
      log,
      [],
      envelopes,
      simulationFailure: {'error': c.header, 'events': c.events},
    );
    final request = DeployFromExternalRefRequest.forTagString(
      sourceAccountKeyPair: key,
      network: Network.TESTNET,
      rpcUrl: rpcUrl,
      executableOwner: Address.forContractId(ownerContractIdHex),
      tag: executableTag,
      server: server,
    );
    expectSorobanFailure(
      await caught(
        () => SorobanClient.deployFromExternalRef(deployRequest: request),
      ),
      c,
    );
    expect(log, isNot(contains('send')));
    expect(envelopes, isEmpty);
  });

  group('SorobanClient.deployFromExternalRef', () {
    test(
      'resolves, deploys with constructor args and pins the envelope',
      () async {
        final keyPair = KeyPair.random();
        final requestLog = <String>[];
        final capturedKeys = <XdrLedgerKey>[];
        final capturedEnvelopes = <String>[];
        final server = externalRefDeployFlowMockServer(
          keyPair,
          requestLog,
          capturedKeys,
          capturedEnvelopes,
        );

        final client = await SorobanClient.deployFromExternalRef(
          deployRequest: DeployFromExternalRefRequest.forTagString(
            sourceAccountKeyPair: keyPair,
            network: Network.TESTNET,
            rpcUrl: rpcUrl,
            executableOwner: Address.forContractId(ownerContractIdHex),
            tag: executableTag,
            constructorArgs: [XdrSCVal.forU32(7)],
            salt: fixedSalt,
            server: server,
          ),
        );

        expect(client.getContractId(), createdContractId);
        expect(client.getMethodNames(), contains('hello'));
        // The reference resolves and the spec loads before submission; the
        // contract instance is never read.
        expect(requestLog.indexOf('tag'), lessThan(requestLog.indexOf('code')));
        expect(
          requestLog.indexOf('code'),
          lessThan(requestLog.indexOf('send')),
        );

        // The resolution asked for the owner's tag entry and the preload for
        // the code entry under the resolved hash.
        final tagKey = capturedKeys[0];
        expect(
          Util.bytesToHex(tagKey.contractData!.contract.contractId!.hash),
          ownerContractIdHex,
        );
        expect(tagKey.contractData!.key.executableTagString, executableTag);
        final codeKey = capturedKeys[1];
        expect(codeKey.contractCode!.hash.hash, wasmHashBytes);

        final hostFunction = submittedHostFunction(capturedEnvelopes);
        expect(
          hostFunction,
          isA<CreateContractFromExternalRefWithConstructorHostFunction>(),
        );
        final typed =
            hostFunction
                as CreateContractFromExternalRefWithConstructorHostFunction;
        expect(typed.executableOwner.contractId, ownerContractIdHex);
        expect(typed.tagString, executableTag);
        expect(typed.salt.uint256, fixedSalt.uint256);
        expect(typed.constructorArgs, hasLength(1));
        expect(typed.constructorArgs[0].u32!.uint32, 7);
      },
    );

    test('uses the V2 host function with an empty vector when no constructor '
        'args are given', () async {
      final keyPair = KeyPair.random();
      final requestLog = <String>[];
      final capturedKeys = <XdrLedgerKey>[];
      final capturedEnvelopes = <String>[];
      final server = externalRefDeployFlowMockServer(
        keyPair,
        requestLog,
        capturedKeys,
        capturedEnvelopes,
      );

      final client = await SorobanClient.deployFromExternalRef(
        deployRequest: DeployFromExternalRefRequest.forTagString(
          sourceAccountKeyPair: keyPair,
          network: Network.TESTNET,
          rpcUrl: rpcUrl,
          executableOwner: Address.forContractId(ownerContractIdHex),
          tag: executableTag,
          server: server,
        ),
      );

      expect(client.getContractId(), createdContractId);

      final hostFunction = submittedHostFunction(capturedEnvelopes);
      expect(
        hostFunction,
        isA<CreateContractFromExternalRefWithConstructorHostFunction>(),
      );
      final typed =
          hostFunction
              as CreateContractFromExternalRefWithConstructorHostFunction;
      expect(typed.executableOwner.contractId, ownerContractIdHex);
      expect(typed.tagString, executableTag);
      expect(typed.salt.uint256, hasLength(32));
      expect(typed.constructorArgs, isEmpty);
    });

    test('uses the V2 host function with an empty vector for explicit empty '
        'constructor args', () async {
      final keyPair = KeyPair.random();
      final requestLog = <String>[];
      final capturedKeys = <XdrLedgerKey>[];
      final capturedEnvelopes = <String>[];
      final server = externalRefDeployFlowMockServer(
        keyPair,
        requestLog,
        capturedKeys,
        capturedEnvelopes,
      );

      final client = await SorobanClient.deployFromExternalRef(
        deployRequest: DeployFromExternalRefRequest.forTagString(
          sourceAccountKeyPair: keyPair,
          network: Network.TESTNET,
          rpcUrl: rpcUrl,
          executableOwner: Address.forContractId(ownerContractIdHex),
          tag: executableTag,
          constructorArgs: [],
          salt: fixedSalt,
          server: server,
        ),
      );

      expect(client.getContractId(), createdContractId);

      final hostFunction = submittedHostFunction(capturedEnvelopes);
      expect(
        hostFunction,
        isA<CreateContractFromExternalRefWithConstructorHostFunction>(),
      );
      final typed =
          hostFunction
              as CreateContractFromExternalRefWithConstructorHostFunction;
      expect(typed.executableOwner.contractId, ownerContractIdHex);
      expect(typed.tagString, executableTag);
      expect(typed.salt.uint256, fixedSalt.uint256);
      expect(typed.constructorArgs, isEmpty);
    });

    test('a binary tag deploys through the high-level request', () async {
      // The tag bytes are not valid UTF-8. An executable tag is an XDR
      // string, which carries arbitrary bytes; the deploy must carry them
      // byte for byte from the resolution key into the submitted envelope.
      final binaryTag = Uint8List.fromList([0xC0, 0x00, 0xFF, 0xFE]);
      final keyPair = KeyPair.random();
      final requestLog = <String>[];
      final capturedKeys = <XdrLedgerKey>[];
      final capturedEnvelopes = <String>[];
      final server = externalRefDeployFlowMockServer(
        keyPair,
        requestLog,
        capturedKeys,
        capturedEnvelopes,
      );

      final client = await SorobanClient.deployFromExternalRef(
        deployRequest: DeployFromExternalRefRequest(
          sourceAccountKeyPair: keyPair,
          network: Network.TESTNET,
          rpcUrl: rpcUrl,
          executableOwner: Address.forContractId(ownerContractIdHex),
          tag: binaryTag,
          salt: fixedSalt,
          server: server,
        ),
      );

      expect(client.getContractId(), createdContractId);

      // The resolution asked for the owner's entry under the binary tag.
      final tagKey = capturedKeys[0];
      expect(
        Util.bytesToHex(tagKey.contractData!.contract.contractId!.hash),
        ownerContractIdHex,
      );
      expect(tagKey.contractData!.key.executableTag, binaryTag);

      // The submitted envelope carries the same bytes as the resolution key.
      final hostFunction = submittedHostFunction(capturedEnvelopes);
      expect(
        hostFunction,
        isA<CreateContractFromExternalRefWithConstructorHostFunction>(),
      );
      final typed =
          hostFunction
              as CreateContractFromExternalRefWithConstructorHostFunction;
      expect(typed.executableOwner.contractId, ownerContractIdHex);
      expect(typed.tag, binaryTag);
    });

    test('forTagString encodes the tag exactly once', () async {
      // A non-ASCII tag makes double encoding visible: its UTF-8 bytes
      // would not survive a second encode.
      const textTag = 'token-µ-v1';
      final textTagBytes = Uint8List.fromList(utf8.encode(textTag));
      final keyPair = KeyPair.random();
      final requestLog = <String>[];
      final capturedKeys = <XdrLedgerKey>[];
      final capturedEnvelopes = <String>[];
      final server = externalRefDeployFlowMockServer(
        keyPair,
        requestLog,
        capturedKeys,
        capturedEnvelopes,
      );

      final request = DeployFromExternalRefRequest.forTagString(
        sourceAccountKeyPair: keyPair,
        network: Network.TESTNET,
        rpcUrl: rpcUrl,
        executableOwner: Address.forContractId(ownerContractIdHex),
        tag: textTag,
        salt: fixedSalt,
        server: server,
      );
      expect(request.tag, textTagBytes);
      expect(request.tagString, textTag);

      final client = await SorobanClient.deployFromExternalRef(
        deployRequest: request,
      );

      expect(client.getContractId(), createdContractId);
      expect(capturedKeys[0].contractData!.key.executableTag, textTagBytes);
      final hostFunction = submittedHostFunction(capturedEnvelopes);
      expect(
        hostFunction,
        isA<CreateContractFromExternalRefWithConstructorHostFunction>(),
      );
      final typed =
          hostFunction
              as CreateContractFromExternalRefWithConstructorHostFunction;
      expect(typed.tag, textTagBytes);
      expect(typed.tagString, textTag);
    });

    test('tagString throws for a binary tag', () {
      final request = DeployFromExternalRefRequest(
        sourceAccountKeyPair: KeyPair.random(),
        network: Network.TESTNET,
        rpcUrl: rpcUrl,
        executableOwner: Address.forContractId(ownerContractIdHex),
        tag: Uint8List.fromList([0xC0, 0x00, 0xFF, 0xFE]),
      );
      expect(() => request.tagString, throwsFormatException);
    });

    test(
      'throws naming owner and tag when the reference does not resolve',
      () async {
        final keyPair = KeyPair.random();
        final requestLog = <String>[];
        final server = externalRefDeployFlowMockServer(
          keyPair,
          requestLog,
          <XdrLedgerKey>[],
          <String>[],
          tagEntryExists: false,
        );

        // A contract owner is spelled as its "C..." strkey. The tag renders
        // through TxRepHelper.escapeBytes; an ASCII tag appears quoted.
        await expectLater(
          SorobanClient.deployFromExternalRef(
            deployRequest: DeployFromExternalRefRequest.forTagString(
              sourceAccountKeyPair: keyPair,
              network: Network.TESTNET,
              rpcUrl: rpcUrl,
              executableOwner: Address.forContractId(ownerContractIdHex),
              tag: executableTag,
              server: server,
            ),
          ),
          throwsExceptionWithMessage(
            unresolvedMessage(
              StrKey.encodeContractIdHex(ownerContractIdHex),
              '"$executableTag"',
            ),
          ),
        );
        // The failure happened before anything was submitted.
        expect(requestLog, ['tag']);
      },
    );

    test(
      'renders a binary tag escaped when the reference does not resolve',
      () async {
        final keyPair = KeyPair.random();
        final requestLog = <String>[];
        final server = externalRefDeployFlowMockServer(
          keyPair,
          requestLog,
          <XdrLedgerKey>[],
          <String>[],
          tagEntryExists: false,
        );

        // TxRepHelper.escapeBytes writes non-printable bytes as \xNN escapes
        // inside double quotes.
        await expectLater(
          SorobanClient.deployFromExternalRef(
            deployRequest: DeployFromExternalRefRequest(
              sourceAccountKeyPair: keyPair,
              network: Network.TESTNET,
              rpcUrl: rpcUrl,
              executableOwner: Address.forContractId(ownerContractIdHex),
              tag: Uint8List.fromList([0xC0, 0x00, 0xFF, 0xFE]),
              server: server,
            ),
          ),
          throwsExceptionWithMessage(
            unresolvedMessage(
              StrKey.encodeContractIdHex(ownerContractIdHex),
              r'"\xc0\x00\xff\xfe"',
            ),
          ),
        );
        expect(requestLog, ['tag']);
      },
    );

    test('throws naming an account owner without any request', () async {
      // Only a contract can hold the tag entry, so the deploy refuses an
      // account owner, naming it, and nothing reaches the server.
      final keyPair = KeyPair.random();
      final ownerKeyPair = KeyPair.random();
      final requestLog = <String>[];
      final server = externalRefDeployFlowMockServer(
        keyPair,
        requestLog,
        <XdrLedgerKey>[],
        <String>[],
      );

      await expectLater(
        SorobanClient.deployFromExternalRef(
          deployRequest: DeployFromExternalRefRequest.forTagString(
            sourceAccountKeyPair: keyPair,
            network: Network.TESTNET,
            rpcUrl: rpcUrl,
            executableOwner: Address.forAccountId(ownerKeyPair.accountId),
            tag: executableTag,
            server: server,
          ),
        ),
        throwsExceptionWithMessage(
          nonContractOwnerMessage(ownerKeyPair.accountId),
        ),
      );
      expect(requestLog, isEmpty);
    });

    test('spells muxed account, claimable balance, liquidity pool and muxed '
        'contract owners', () async {
      // The deploy refuses every non-contract owner before issuing any
      // request; the error names the owner as given.
      const muxedOwner =
          'MA7QYNF7SOWQ3GLR2BGMZEHXAVIRZA4KVWLTJJFC7MGXUA74P7UJVAAAAAAAAAAAAAJLK';
      const claimableBalanceOwner =
          '000000003f0918bf77f7e30fe942e4bc2ce903ffa2d80e7f3e1f82ba58877f0eb73df0b7';
      const liquidityPoolOwner =
          '3f0918bf77f7e30fe942e4bc2ce903ffa2d80e7f3e1f82ba58877f0eb73df0b7';
      const muxedContractOwner =
          'WA3D5KRYM6CB7OWQ6TWYRR3Z4T7GNZLKERYNZGGA5SOAOPIFY6YQGAAAAAAAAAPCIA6IG';
      final owners = [
        (Address.forMuxedAccountId(muxedOwner), muxedOwner),
        (
          Address.forClaimableBalanceId(claimableBalanceOwner),
          claimableBalanceOwner,
        ),
        (Address.forLiquidityPoolId(liquidityPoolOwner), liquidityPoolOwner),
        (Address.forMuxedContractId(muxedContractOwner), muxedContractOwner),
      ];
      final keyPair = KeyPair.random();
      final requestLog = <String>[];
      final server = externalRefDeployFlowMockServer(
        keyPair,
        requestLog,
        <XdrLedgerKey>[],
        <String>[],
      );

      for (final (owner, spelling) in owners) {
        await expectLater(
          SorobanClient.deployFromExternalRef(
            deployRequest: DeployFromExternalRefRequest.forTagString(
              sourceAccountKeyPair: keyPair,
              network: Network.TESTNET,
              rpcUrl: rpcUrl,
              executableOwner: owner,
              tag: executableTag,
              server: server,
            ),
          ),
          throwsExceptionWithMessage(nonContractOwnerMessage(spelling)),
          reason: spelling,
        );
      }
      expect(requestLog, isEmpty);
    });

    test('falls back to loading by contract id when the code entry is '
        'missing', () async {
      final keyPair = KeyPair.random();
      final requestLog = <String>[];
      final server = externalRefDeployFlowMockServer(
        keyPair,
        requestLog,
        <XdrLedgerKey>[],
        <String>[],
        firstCodeEntryMissing: true,
      );
      final client = await SorobanClient.deployFromExternalRef(
        deployRequest: DeployFromExternalRefRequest.forTagString(
          sourceAccountKeyPair: keyPair,
          network: Network.TESTNET,
          rpcUrl: rpcUrl,
          executableOwner: Address.forContractId(ownerContractIdHex),
          tag: executableTag,
          server: server,
        ),
      );
      expect(client.getContractId(), createdContractId);
      expect(client.getMethodNames(), contains('hello'));
      expect(
        requestLog.indexOf('instance'),
        greaterThan(requestLog.indexOf('getTx')),
      );
      expect(requestLog.where((r) => r == 'code'), hasLength(2));
    });

    test('throws the parser error before submitting when the resolved code '
        'cannot be parsed', () async {
      final keyPair = KeyPair.random();
      final requestLog = <String>[];
      final server = externalRefDeployFlowMockServer(
        keyPair,
        requestLog,
        <XdrLedgerKey>[],
        <String>[],
        // The hello world module with spec entry kind 6.
        code: Uint8List.fromList(helloWasm)..[345] = 6,
      );

      await expectLater(
        SorobanClient.deployFromExternalRef(
          deployRequest: DeployFromExternalRefRequest.forTagString(
            sourceAccountKeyPair: keyPair,
            network: Network.TESTNET,
            rpcUrl: rpcUrl,
            executableOwner: Address.forContractId(ownerContractIdHex),
            tag: executableTag,
            server: server,
          ),
        ),
        throwsA(
          isA<SorobanContractParserFailed>().having(
            (e) => e.toString(),
            'message',
            'invalid byte code: the contractspecv0 entry at byte offset 342 '
                'does not decode: Exception: Unknown enum value: 6',
          ),
        ),
      );
      // Only the tag and the code entry were read: nothing was simulated or
      // sent.
      expect(requestLog, ['tag', 'code']);
    });

    test(
      'throws when the transaction meta carries no created contract id',
      () async {
        final keyPair = KeyPair.random();
        final requestLog = <String>[];
        final server = externalRefDeployFlowMockServer(
          keyPair,
          requestLog,
          <XdrLedgerKey>[],
          <String>[],
          transactionResult: deployResultWithReturnValue(XdrSCVal.forVoid()),
        );

        await expectLater(
          SorobanClient.deployFromExternalRef(
            deployRequest: DeployFromExternalRefRequest.forTagString(
              sourceAccountKeyPair: keyPair,
              network: Network.TESTNET,
              rpcUrl: rpcUrl,
              executableOwner: Address.forContractId(ownerContractIdHex),
              tag: executableTag,
              server: server,
            ),
          ),
          throwsA(
            isA<Exception>().having(
              (e) => e.toString(),
              'message',
              contains('Could not get contract id for deployed contract'),
            ),
          ),
        );
      },
    );

    test('names hash and result of a failed transaction', () async {
      const resultXdr = 'AAAAAAAAAGT////7AAAAAA==';
      final keyPair = KeyPair.random();
      final envelopes = <String>[];
      final server = externalRefDeployFlowMockServer(
        keyPair,
        [],
        [],
        envelopes,
        transactionResult: {'status': 'FAILED', 'resultXdr': resultXdr},
      );

      final error = await caught(
        () => SorobanClient.deployFromExternalRef(
          deployRequest: DeployFromExternalRefRequest.forTagString(
            sourceAccountKeyPair: keyPair,
            network: Network.TESTNET,
            rpcUrl: rpcUrl,
            executableOwner: Address.forContractId(ownerContractIdHex),
            tag: executableTag,
            server: server,
          ),
        ),
      );

      final sent = AbstractTransaction.fromEnvelopeXdrString(envelopes.single);
      final hash = Util.bytesToHex(sent.hash(Network.TESTNET));
      expect(error, isA<Exception>());
      expect(
        error.toString(),
        'Exception: Transaction $hash failed with result: $resultXdr',
      );
    });

    test(
      'constructs its own server from the rpc url when none is injected',
      () async {
        // No server is injected, so deployFromExternalRef builds one from the
        // rpc url and resolves against it; the unreachable port surfaces as the
        // transport error of that attempt.
        final keyPair = KeyPair.random();

        await expectLater(
          SorobanClient.deployFromExternalRef(
            deployRequest: DeployFromExternalRefRequest.forTagString(
              sourceAccountKeyPair: keyPair,
              network: Network.TESTNET,
              rpcUrl: 'http://localhost:1',
              executableOwner: Address.forContractId(ownerContractIdHex),
              tag: executableTag,
            ),
          ),
          throwsA(isA<dio.DioException>()),
        );
      },
    );
  });

  group('Address.deriveContractId', () {
    // Shared vectors pinned across the Soneso SDKs; independently computed
    // (js-stellar-base and a hand-encoded preimage), never from this
    // implementation.
    final salt = Uint8List.fromList(List.filled(32, 0x11));

    test('matches the shared cross-SDK vector for an account deployer', () {
      final deployer = Address.forAccountId(
        'GABAEAQCAIBAEAQCAIBAEAQCAIBAEAQCAIBAEAQCAIBAEAQCAIBAEJXA',
      );

      expect(
        Address.deriveContractId(
          deployer: deployer,
          salt: salt,
          network: Network.TESTNET,
        ),
        'CADHEGA2PTPG6IJXYA62AY6JUQLQWOHRYX7A6FAZ4GL747OLBDQU7QXR',
      );
      expect(
        Address.deriveContractId(
          deployer: deployer,
          salt: salt,
          network: Network.PUBLIC,
        ),
        'CC22JLXJCLGHDQDBHJXTOEAFRM7GIS3D7CBQXR7M22HMWYNPUUPH6GKV',
      );
    });

    test('matches the pinned vector for a contract deployer', () {
      final deployer = Address.forContractId(
        '3f0918bf77f7e30fe942e4bc2ce903ffa2d80e7f3e1f82ba58877f0eb73df0b7',
      );

      expect(
        Address.deriveContractId(
          deployer: deployer,
          salt: salt,
          network: Network.TESTNET,
        ),
        'CBU52TQFSCXOGX5OOE6QQKBRD3XNXAS2MRLI2XFKLGEODECDADE32QYU',
      );
      expect(
        Address.deriveContractId(
          deployer: deployer,
          salt: salt,
          network: Network.PUBLIC,
        ),
        'CAXJ2CGFFIGYDFF55V64NWWUASL7IMAZTVVECYOKOVQWF4KQGXP2HH3U',
      );
    });

    test('rejects a salt that is not exactly 32 bytes', () {
      final deployer = Address.forAccountId(
        'GABAEAQCAIBAEAQCAIBAEAQCAIBAEAQCAIBAEAQCAIBAEAQCAIBAEJXA',
      );

      // 31 for the off-by-one, 64 for the likeliest real mistake: a hex
      // string's byte length where raw bytes are expected.
      for (final length in [31, 64]) {
        expect(
          () => Address.deriveContractId(
            deployer: deployer,
            salt: Uint8List.fromList(List.filled(length, 0x11)),
            network: Network.TESTNET,
          ),
          throwsA(
            isA<ArgumentError>().having(
              (e) => e.message,
              'message',
              contains('must be exactly 32 bytes, got $length'),
            ),
          ),
        );
      }
    });
  });
}

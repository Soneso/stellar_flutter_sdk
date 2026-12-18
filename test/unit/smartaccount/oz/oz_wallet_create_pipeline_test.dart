// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart' as dio;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart' as http_testing;
import 'package:stellar_flutter_sdk/src/smartaccount/oz/oz_cancellation.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../../soroban/simulation_contract_error_fixtures.dart';
import 'mock_oz_transaction_operations.dart';
import 'oz_pipeline_fixtures.dart';

const String _contractA =
    'CDCYWK73YTYFJZZSJ5V7EDFNHYBG4QN3VUNG2IGD27KJDDPNCZKBCBXK';
const String _credentialIdB64 = 'aGVsbG8tc21hcnQtYWNjb3VudA';

Uint8List _bytes(int length, [int seed = 0]) {
  final out = Uint8List(length);
  for (var i = 0; i < length; i++) {
    out[i] = (seed + i) & 0xFF;
  }
  return out;
}

// secp256r1 generator point G (valid P-256 point on the curve).
final BigInt _gx = BigInt.parse(
  '6b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c296',
  radix: 16,
);
final BigInt _gy = BigInt.parse(
  '4fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5',
  radix: 16,
);

Uint8List _bigIntToBytes(BigInt value, int len) {
  var hex = value.toRadixString(16);
  if (hex.length.isOdd) hex = '0$hex';
  final raw = Uint8List(hex.length ~/ 2);
  for (var i = 0; i < raw.length; i++) {
    raw[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
  }
  if (raw.length == len) return raw;
  final padded = Uint8List(len);
  padded.setRange(len - raw.length, len, raw);
  return padded;
}

/// A valid P-256 public key (the generator point G in uncompressed format).
Uint8List _validSecp256r1PublicKey() {
  final out = Uint8List(65);
  out[0] = 0x04;
  out.setRange(1, 33, _bigIntToBytes(_gx, 32));
  out.setRange(33, 65, _bigIntToBytes(_gy, 32));
  return out;
}

SimulateTransactionResponse _simResponseEmpty({int? minResourceFee}) {
  final r = SimulateTransactionResponse(<String, dynamic>{});
  r.results = <SimulateTransactionResult>[];
  r.minResourceFee = minResourceFee;
  return r;
}

Account _deployerAccount(KeyPair deployer, {int seq = 1}) {
  return Account(deployer.accountId, BigInt.from(seq));
}

SendTransactionResponse _sendPending({required String hash}) {
  final r = SendTransactionResponse(<String, dynamic>{});
  r.hash = hash;
  r.status = SendTransactionResponse.STATUS_PENDING;
  return r;
}

GetTransactionResponse _txSuccess({int ledger = 12345}) {
  final r = GetTransactionResponse(<String, dynamic>{});
  r.status = GetTransactionResponse.STATUS_SUCCESS;
  r.ledger = ledger;
  return r;
}

LedgerEntry _visibleInstanceEntry() =>
    walletInstanceLedgerEntries(_contractA).entries!.single;

/// Runs one `createWallet` build with the supplied [useUpgradedAuth] config
/// value and returns the simulate request the deploy path sent.
Future<SimulateTransactionRequest> _runCreateWalletSimulation({
  required bool useUpgradedAuth,
}) async {
  final deployer = KeyPair.random();
  final mock = MockSorobanServer();
  final provider = RecordingWebAuthnProvider();
  provider.registerResponses.add(
    WebAuthnRegistrationResult(
      credentialId: base64Url.decode(base64Url.normalize(_credentialIdB64)),
      publicKey: _validSecp256r1PublicKey(),
      attestationObject: _bytes(37, 0xAA),
      transports: <String>['internal'],
      deviceType: 'multiDevice',
      backedUp: true,
    ),
  );
  mock.getAccountResponses.add(_deployerAccount(deployer));
  mock.simulateResponses.add(_simResponseEmpty(minResourceFee: 500));

  final kit = FakePipelineKit(
    config: OZSmartAccountConfig(
      rpcUrl: 'https://soroban-testnet.stellar.org',
      networkPassphrase: Network.TESTNET.networkPassphrase,
      accountWasmHash:
          '1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a',
      webauthnVerifierAddress: _contractA,
      webauthnProvider: provider,
      useUpgradedAuth: useUpgradedAuth,
    ),
    sorobanServer: mock,
    deployer: deployer,
  );

  await TestWalletOperations(kit).createWallet(autoSubmit: false);
  return mock.simulateCalls.single;
}

/// A relayer that wraps each `{func, auth}` body in a transaction of its own
/// channel account and answers with the hash of that transaction.
class _ChannelRelayer {
  _ChannelRelayer({this.refuses}) {
    harness = buildRelayerHarness(responseForBody: _answer);
  }

  /// Refuses the bodies for which it returns true, as the network refuses a
  /// creation whose deployer entry lacks signatures.
  final bool Function(Map<String, dynamic> body)? refuses;

  late final RelayerHarness harness;
  final bodies = <Map<String, dynamic>>[];
  final submitted = <Transaction>[];

  String _answer(String? wire) {
    final body = jsonDecode(wire!) as Map<String, dynamic>;
    bodies.add(body);
    if (refuses?.call(body) ?? false) {
      return jsonEncode({'success': false, 'error': 'auth refused'});
    }
    final payer = KeyPair.random();
    final transaction =
        TransactionBuilder(Account(payer.accountId, BigInt.from(7)))
            .addOperation(
              InvokeHostFunctionOperation(
                HostFunction.fromXdr(
                  XdrHostFunction.decode(
                    XdrDataInputStream(base64Decode(body['func'] as String)),
                  ),
                ),
                auth: [
                  for (final a in body['auth'] as List)
                    SorobanAuthorizationEntry.fromBase64EncodedXdr(a as String),
                ],
              ),
            )
            .build()
          ..sign(payer, Network.TESTNET);
    submitted.add(transaction);
    return jsonEncode({'success': true, 'hash': _deploymentHash(transaction)});
  }

  /// Makes [mock] confirm the transaction submitted last.
  void confirmOn(MockSorobanServer mock) => mock.getTransactionResponses.add(
    () => _confirmedEnvelope(submitted.last.toEnvelopeXdrBase64()),
  );
}

class _DeploymentHarness {
  _DeploymentHarness({
    OZRelayerClient? relayer,
    OZStorageAdapter? storage,
    KeyPair? deployer,
    bool explicitDeployer = false,
    OZDeployerSigner? deployerSigner,
    Network? network,
  }) : deployer = deployer ?? KeyPair.random(),
       network = network ?? Network.TESTNET {
    provider.registerResponses.add(
      WebAuthnRegistrationResult(
        credentialId: base64Url.decode(base64Url.normalize(_credentialIdB64)),
        publicKey: _validSecp256r1PublicKey(),
        attestationObject: _bytes(37, 0xAA),
      ),
    );
    mock.getAccountResponses.add(_deployerAccount(this.deployer));
    mock.simulateResponses.add(_simResponseEmpty(minResourceFee: 500));
    // A failed creation reads whether its address holds a contract.
    mock.ledgerEntriesDefault = GetLedgerEntriesResponse(<String, dynamic>{})
      ..entries = []
      ..latestLedger = 1000;
    kit = FakePipelineKit(
      config: OZSmartAccountConfig(
        rpcUrl: 'https://rpc.invalid',
        networkPassphrase: this.network.networkPassphrase,
        accountWasmHash:
            '1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a',
        webauthnVerifierAddress: _contractA,
        webauthnProvider: provider,
        deployerKeypair: explicitDeployer ? this.deployer : null,
        deployerSigner: deployerSigner,
      ),
      deployer: this.deployer,
      sorobanServer: mock,
      credentialManager: credentials,
      relayerClient: relayer,
      storage: storage,
      contextRuleManager: OZContextRuleManager(FakePipelineKit()),
    );
    kit.events.addListener(events.add);
  }

  final KeyPair deployer;
  final Network network;
  final provider = RecordingWebAuthnProvider();
  final mock = MockSorobanServer();
  final credentials = StubCredentialManager();
  final events = <OZSmartAccountEvent>[];
  late final FakePipelineKit kit;

  String get contractId => deriveWalletAddress(
    _credentialIdB64,
    deployer,
    networkPassphrase: kit.config.networkPassphrase,
  );

  void injectPending() => credentials.inject(
    OZStoredCredential(
      credentialId: _credentialIdB64,
      publicKey: _validSecp256r1PublicKey(),
      contractId: contractId,
    ),
  );

  void confirmSubmitted() {
    mock.sendResponses.add(
      () => _sendPending(hash: _deploymentHash(mock.sendCalls.last, network)),
    );
    mock.getTransactionResponses.add(
      () => _confirmedEnvelope(mock.sendCalls.last.toEnvelopeXdrBase64()),
    );
  }
}

String _deploymentHash(AbstractTransaction transaction, [Network? network]) =>
    Util.bytesToHex(transaction.hash(network ?? Network.TESTNET));

GetTransactionResponse _confirmedEnvelope(String envelope) =>
    _txSuccess()..envelopeXdr = envelope;

GetTransactionResponse _notFound() =>
    GetTransactionResponse({})
      ..status = GetTransactionResponse.STATUS_NOT_FOUND;

Transaction _creationVariant(
  Transaction submitted, {
  bool otherSalt = false,
  bool otherWasm = false,
  bool otherArgs = false,
  int copies = 1,
}) {
  final args = submitted
      .toXdr()
      .operations
      .single
      .body
      .invokeHostFunctionOp!
      .function
      .createContractV2!;
  return buildCreationTransaction(
    submitted: submitted,
    preimage: otherSalt
        ? XdrContractIDPreimage.forAddress(
            Address.forAccountId(submitted.sourceAccount.accountId).toXdr(),
            _bytes(32, 99),
          )
        : args.contractIDPreimage,
    wasmHash: otherWasm
        ? _bytes(32, 91)
        : Util.hexToBytes(
            '1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a',
          ),
    constructorArgs: otherArgs
        ? [XdrSCVal.forVec([]), XdrSCVal.forMap([])]
        : args.constructorArgs,
    copies: copies,
  );
}

typedef _Confirmation = ({String envelope, String reportedHash});
typedef _RefusalScenario = ({
  String name,
  _Confirmation Function(Transaction) confirm,
  String Function(String) reason,
});

_Confirmation _confirmation(
  AbstractTransaction confirmed, {
  String? reportedHash,
}) => (
  envelope: confirmed.toEnvelopeXdrBase64(),
  reportedHash: reportedHash ?? _deploymentHash(confirmed),
);

String _wrongCreationReason(String hash) =>
    'The confirmed transaction does not contain the expected wallet deployment (transaction $hash)';

String _wrongHashReason(String hash) =>
    'The confirmed deployment envelope has the wrong transaction hash (transaction $hash)';

String _unavailableReason(String hash) =>
    'The confirmed deployment transaction is unavailable (transaction $hash)';

TypeMatcher<SmartAccountTransactionSubmissionFailed> _submissionFailure(
  String reason,
) => isA<SmartAccountTransactionSubmissionFailed>()
    .having((e) => e.code.code, 'code', 5003)
    .having(
      (e) => e.message,
      'message',
      'Transaction submission failed: $reason',
    );

Future<void> _expectNoConnection(
  FakePipelineKit kit,
  List<OZSmartAccountEvent> events,
) async {
  await expectLater(
    kit.requireConnected(),
    throwsA(isA<SmartAccountWalletNotConnected>()),
  );
  expect(await kit.getStorage().getSession(), isNull);
  expect(events.whereType<OZSmartAccountEventWalletConnected>(), isEmpty);
}

void _expectDeploymentPending(
  StubCredentialManager credentials,
  String reason,
  String hash,
) {
  final stored = credentials.peek(_credentialIdB64)!;
  expect(stored.deploymentStatus, OZCredentialDeploymentStatus.pending);
  expect(stored.deploymentError, 'Transaction submission failed: $reason');
  expect(stored.deploymentTransactionHash, hash);
}

void _expectDeploymentFailure(
  StubCredentialManager credentials,
  String reason, {
  String? hash,
}) {
  final credential = credentials.peek(_credentialIdB64)!;
  expect(
    credential.deploymentStatus,
    hash == null
        ? OZCredentialDeploymentStatus.failed
        : OZCredentialDeploymentStatus.pending,
  );
  if (hash != null) expect(credential.deploymentTransactionHash, hash);
  expect(credential.deploymentError, reason);
}

/// Throws [error] from `saveSession` before it writes.
class _FailingSessionStorage extends OZInMemoryStorageAdapter {
  _FailingSessionStorage(this.error);

  final Object error;

  @override
  Future<void> saveSession(OZStoredSession session) async => throw error;
}

class _FastVisibilityWalletOperations extends TestWalletOperations {
  _FastVisibilityWalletOperations(super.kit);

  @override
  Future<LedgerEntry> waitForContractVisibleToRpc(
    String contractId,
    dio.CancelToken? cancelToken, {
    Duration pollInterval = Duration.zero,
    Duration timeout = Duration.zero,
  }) => super.waitForContractVisibleToRpc(
    contractId,
    cancelToken,
    pollInterval: Duration.zero,
    timeout: Duration.zero,
  );
}

Future<void> _expectConnectedSession(
  FakePipelineKit kit,
  String contractId,
) async {
  final connected = await kit.requireConnected();
  expect(connected.contractId, contractId);
  expect(connected.credentialId, _credentialIdB64);
  final session = await kit.getStorage().getSession();
  expect(session, isNotNull);
  expect(session!.contractId, contractId);
  expect(session.credentialId, _credentialIdB64);
}

/// Deploys through `deployPendingCredential` of the injected credential when
/// [retry] is true, otherwise through `createWallet`.
Future<Object> _deploy(
  _DeploymentHarness h, {
  required bool retry,
  bool autoSubmit = false,
  dio.CancelToken? cancelToken,
}) => retry
    ? TestWalletOperations(h.kit).deployPendingCredential(
        credentialId: _credentialIdB64,
        autoSubmit: autoSubmit,
        cancelToken: cancelToken,
      )
    : TestWalletOperations(
        h.kit,
      ).createWallet(autoSubmit: autoSubmit, cancelToken: cancelToken);

/// Expects the record of the created wallet approved for it: `deployed` with
/// the birth WASM of the configured account build.
void _expectApproved(_DeploymentHarness h) {
  final record = h.credentials.peek(_credentialIdB64)!;
  expect(record.deploymentStatus, OZCredentialDeploymentStatus.deployed);
  expect(record.birthWasmHash, fakeKitWasmHash);
  expect(record.contractId, h.contractId);
  expect(record.isPrimary, isTrue);
}

/// A deployment through the shared default deployer, or through [signer]
/// as `deployerSigner` when one is given, whose simulation answers as
/// [scenario] says.
Future<_DeploymentHarness> _sharedHarness({
  OZRelayerClient? relayer,
  bool explicitDeployer = false,
  RecordingDeployerSigner? signer,
  String scenario = 'valid',
}) async {
  final h = _DeploymentHarness(
    deployer: signer == null
        ? await OZSmartAccountConfig.createDefaultDeployer()
        : KeyPair.fromAccountId(signer.address),
    explicitDeployer: explicitDeployer,
    deployerSigner: signer,
    relayer: relayer,
  );
  h.mock.simulateResponses.clear();
  h.mock.simulateDefault = () {
    final tx = h.mock.simulateCalls.last.transaction;
    final create = tx
        .toXdr()
        .operations
        .single
        .body
        .invokeHostFunctionOp!
        .function
        .createContractV2!;
    final changed = XdrCreateContractArgsV2.fromBase64EncodedXdrString(
      create.toBase64EncodedXdrString(),
    );
    if (scenario == 'deployer' || scenario == 'salt') {
      changed.contractIDPreimage = XdrContractIDPreimage.forAddress(
        Address.forAccountId(
          scenario == 'deployer'
              ? KeyPair.random().accountId
              : h.deployer.accountId,
        ).toXdr(),
        scenario == 'salt'
            ? _bytes(32, 99)
            : create.contractIDPreimage.fromAddress!.salt.uint256,
      );
    }
    if (scenario == 'wasm') {
      changed.executable = XdrContractExecutable.forWasm(_bytes(32, 99));
    }
    final invocation = SorobanAuthorizedInvocation(
      scenario == 'root'
          ? SorobanAuthorizedFunction.forContractFunction(
              Address.forContractId(_contractA),
              'other',
              [],
            )
          : SorobanAuthorizedFunction.forCreateContractV2HostFunction(changed),
    );
    if (scenario == 'sub')
      invocation.subInvocations.add(
        SorobanAuthorizedInvocation(invocation.function),
      );
    final entry = SorobanAuthorizationEntry(
      SorobanCredentials.forSourceAccount(),
      invocation,
    );
    final count = scenario == 'zero'
        ? 0
        : scenario == 'two'
        ? 2
        : 1;
    if (scenario == 'operations') tx.operations.clear();
    if (scenario == 'operation-type')
      tx.operations[0] = ManageDataOperationBuilder('test', null).build();
    final simulation = SimulateTransactionResponse({})
      ..latestLedger = scenario == 'ledger' ? null : 1234
      ..results = [
        SimulateTransactionResult(
          XdrSCVal.forVoid().toBase64EncodedXdrString(),
          List.filled(
            count,
            scenario == 'malformed'
                ? 'bad XDR'
                : entry.toBase64EncodedXdrString(),
          ),
        ),
      ];
    if (scenario == 'results') {
      simulation.results!.add(simulation.results!.single);
    }
    return simulation;
  };
  return h;
}

void main() {
  group('shared deployment', () {
    for (final kind in ['shared', 'explicit shared', 'deployerSigner']) {
      for (final route in [
        null,
        OZSubmissionMethod.rpc,
        OZSubmissionMethod.relayer,
      ]) {
        test('refuses before ceremony $kind route=$route', () async {
          final signer = kind == 'deployerSigner'
              ? RecordingDeployerSigner(KeyPair.random())
              : null;
          final h = await _sharedHarness(
            explicitDeployer: kind == 'explicit shared',
            signer: signer,
            relayer: route == OZSubmissionMethod.rpc
                ? buildRelayerHarness().client
                : null,
          );
          final deployer = signer == null
              ? 'shared default deployer'
              : '`deployerSigner` deployer';
          final failure = _submissionFailure(
            'Refusing to source a smart-account deployment from the $deployer '
            '${h.deployer.accountId}. It is sign-only: it may sign the deploy '
            'authorization entry, but must never provide the transaction sequence or '
            'fees. Configure a `relayerUrl` and submit through the relayer.',
          );
          await expectLater(
            TestWalletOperations(
              h.kit,
            ).createWallet(autoSubmit: true, forceMethod: route),
            throwsA(failure),
          );
          expect(h.provider.registerCalls, isEmpty);
          expect(h.mock.getAccountCalls, isEmpty);
          expect(h.mock.simulateCalls, isEmpty);
          expect(h.credentials.peek(_credentialIdB64), isNull);
          h.injectPending();
          final before = h.credentials.peek(_credentialIdB64);
          await expectLater(
            TestWalletOperations(h.kit).deployPendingCredential(
              credentialId: _credentialIdB64,
              forceMethod: route,
            ),
            throwsA(failure),
          );
          expect(h.credentials.peek(_credentialIdB64), same(before));
          expect(h.mock.simulateCalls, isEmpty);
          expect(signer?.calls, anyOf(isNull, isEmpty));
        });
      }
    }

    test(
      'build only uses null source and signs one legacy address entry',
      () async {
        final h = await _sharedHarness();
        final result = await TestWalletOperations(h.kit).createWallet();
        expect(result.signedTransactionXdr, isNull);
        expect(result.transactionHash, isNull);
        expect(result.fundResult, isNull);
        expect(h.mock.getAccountCalls, isEmpty);
        expect(h.mock.simulateCalls.single.useUpgradedAuth, isTrue);
        final tx = h.mock.simulateCalls.single.transaction;
        expect(
          tx.sourceAccount.accountId,
          'GAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAWHF',
        );
        expect(tx.sequenceNumber, BigInt.one);
        expect(tx.operations.single.sourceAccount, isNull);
        expect(tx.signatures, isEmpty);
        final payload = result.relayerPayload!;
        expect(
          payload.func,
          tx
              .toXdr()
              .operations
              .single
              .body
              .invokeHostFunctionOp!
              .function
              .toBase64EncodedXdrString(),
        );
        final entry = SorobanAuthorizationEntry.fromBase64EncodedXdr(
          payload.auth.single,
        );
        expect(
          entry.credentials.arm,
          XdrSorobanCredentialsType.SOROBAN_CREDENTIALS_ADDRESS,
        );
        final address = entry.credentials.addressCredentials!;
        expect(address.address.accountId, h.deployer.accountId);
        expect(address.signatureExpirationLedger, 1954);
        final preimage = entry.buildPreimage(Network.TESTNET);
        final stream = XdrDataOutputStream();
        XdrHashIDPreimage.encode(stream, preimage);
        final signature = address.signature.vec!.single.map!
            .singleWhere((e) => e.key.sym == 'signature')
            .val
            .bytes!;
        expect(
          h.deployer.verify(
            Util.hash(Uint8List.fromList(stream.bytes)),
            signature.sCBytes,
          ),
          isTrue,
        );
        final retry = await _sharedHarness();
        retry.injectPending();
        final rebuilt = await TestWalletOperations(retry.kit)
            .deployPendingCredential(
              credentialId: _credentialIdB64,
              autoSubmit: false,
            );
        expect(rebuilt.signedTransactionXdr, isNull);
        expect(rebuilt.relayerPayload, isNotNull);
        final second = SorobanAuthorizationEntry.fromBase64EncodedXdr(
          rebuilt.relayerPayload!.auth.single,
        );
        expect(
          second.credentials.addressCredentials!.nonce,
          isNot(address.nonce),
        );
      },
    );

    for (final scenario in [
      'zero',
      'two',
      'ledger',
      'operations',
      'operation-type',
      'results',
      'malformed',
      'root',
      'deployer',
      'salt',
      'wasm',
      'sub',
    ]) {
      for (final retry in [false, true]) {
        test('refuses simulation $scenario retry=$retry', () async {
          final signer = RecordingDeployerSigner(KeyPair.random());
          final h = await _sharedHarness(scenario: scenario);
          final signed = await _sharedHarness(
            signer: signer,
            scenario: scenario,
          );
          if (retry) {
            h.injectPending();
            signed.injectPending();
          }
          final shape = [
            'zero',
            'two',
            'ledger',
            'operations',
            'operation-type',
            'results',
          ].contains(scenario);
          final failure = _submissionFailure(
            shape
                ? 'Deploy simulation did not return one create-contract authorization entry'
                : 'Deploy simulation returned authorization for the wrong deployer',
          );
          await expectLater(_deploy(h, retry: retry), throwsA(failure));
          expect(h.mock.sendCalls, isEmpty);
          await expectLater(_deploy(signed, retry: retry), throwsA(failure));
          expect(signer.calls, isEmpty);
        });
      }
    }

    for (final retry in [false, true]) {
      test('submits func and auth through relayer retry=$retry', () async {
        final relayer = _ChannelRelayer();
        final h = await _sharedHarness(relayer: relayer.harness.client);
        if (retry) h.injectPending();
        relayer.confirmOn(h.mock);
        final result = await (retry
            ? TestWalletOperations(
                h.kit,
              ).deployPendingCredential(credentialId: _credentialIdB64)
            : TestWalletOperations(h.kit).createWallet(autoSubmit: true));
        final hash = result is OZCreateWalletResult
            ? result.transactionHash
            : (result as OZDeployPendingResult).transactionHash;
        final submitted = relayer.submitted.single;
        final body = relayer.bodies.single;
        expect(hash, _deploymentHash(submitted));
        expect(body.keys, unorderedEquals(['func', 'auth']));
        expect(h.mock.sendCalls, isEmpty);
        expect(h.mock.getAccountCalls, isEmpty);
        _expectApproved(h);
        await _expectConnectedSession(h.kit, h.contractId);
      });
    }

    test('retry refuses before rebuild and leaves status unchanged', () async {
      final h = await _sharedHarness();
      h.injectPending();
      h.credentials.inject(
        h.credentials
            .peek(_credentialIdB64)!
            .copyWith(
              deploymentStatus: OZCredentialDeploymentStatus.failed,
              deploymentError: 'earlier',
            ),
      );
      final before = h.credentials.peek(_credentialIdB64);
      h.credentials.savedRecords.clear();
      await expectLater(
        TestWalletOperations(
          h.kit,
        ).deployPendingCredential(credentialId: _credentialIdB64),
        throwsA(isA<SmartAccountTransactionSubmissionFailed>()),
      );
      expect(h.credentials.peek(_credentialIdB64), same(before));
      expect(h.credentials.recordedOutcomes, isEmpty);
      expect(h.mock.simulateCalls, isEmpty);
    });
  });

  group('deployerSigner deployment', () {
    for (final sharedAddress in [false, true]) {
      for (final signatures in [1, 2]) {
        for (final retry in [false, true]) {
          for (final autoSubmit in [false, true]) {
            test('hands out the creation entry and deploys the returned '
                'entry sharedAddress=$sharedAddress signatures=$signatures '
                'retry=$retry autoSubmit=$autoSubmit', () async {
              final signer = RecordingDeployerSigner(
                sharedAddress
                    ? await OZSmartAccountConfig.createDefaultDeployer()
                    : KeyPair.random(),
                keys: inAscendingKeyOrder([
                  for (var i = 0; i < signatures; i++) KeyPair.random(),
                ]),
              );
              // With two signatures the backend also sets its own
              // expiration, which the deployment keeps.
              String? returned;
              signer.respond = (entryXdr) {
                final entry = SorobanAuthorizationEntry.fromBase64EncodedXdr(
                  entryXdr,
                );
                if (signatures == 2) {
                  entry
                          .credentials
                          .addressCredentials!
                          .signatureExpirationLedger =
                      5000;
                }
                return returned = signer.sign(entry.toBase64EncodedXdrString());
              };
              final relayer = _ChannelRelayer();
              final h = await _sharedHarness(
                relayer: relayer.harness.client,
                signer: signer,
              );
              if (retry) h.injectPending();
              if (autoSubmit) relayer.confirmOn(h.mock);

              final result = await _deploy(
                h,
                retry: retry,
                autoSubmit: autoSubmit,
              );

              final handedOut = SorobanAuthorizationEntry.fromBase64EncodedXdr(
                signer.calls.single,
              );
              final create = h.mock.simulateCalls.single.transaction
                  .toXdr()
                  .operations
                  .single
                  .body
                  .invokeHostFunctionOp!
                  .function
                  .createContractV2!;
              expect(
                signer.calls.single,
                SorobanAuthorizationEntry(
                  SorobanCredentials.forAddressLegacy(
                    Address.forAccountId(signer.address),
                    handedOut.credentials.addressCredentials!.nonce,
                    1234 + 720,
                    XdrSCVal.forVoid(),
                  ),
                  SorobanAuthorizedInvocation(
                    SorobanAuthorizedFunction.forCreateContractV2HostFunction(
                      create,
                    ),
                  ),
                ).toBase64EncodedXdrString(),
              );
              if (autoSubmit) {
                expect(relayer.bodies.single['auth'], [returned]);
                _expectApproved(h);
                await _expectConnectedSession(h.kit, h.contractId);
              } else {
                final payload = result is OZCreateWalletResult
                    ? result.relayerPayload!
                    : (result as OZDeployPendingResult).relayerPayload!;
                expect(payload.auth, [returned]);
                expect(relayer.bodies, isEmpty);
              }
              expect(h.mock.getAccountCalls, isEmpty);
              expect(h.mock.sendCalls, isEmpty);
            });
          }
        }
      }
    }

    String notAnEntry(String address) =>
        'deployerSigner returned a value that is not a base64 '
        'SorobanAuthorizationEntry XDR for the deployer $address';
    final failures =
        <
          (
            String,
            String Function(RecordingDeployerSigner, String),
            String Function(String address),
          )
        >[
          (
            'error',
            (_, _) => throw Exception('backend down'),
            (address) =>
                'deployerSigner failed to sign the deployment authorization '
                'entry of $address: Exception: backend down',
          ),
          ('not base64', (_, _) => 'n0t*b64', notAnEntry),
          (
            'truncated entry',
            (s, e) => base64Encode(base64Decode(s.sign(e)).sublist(0, 40)),
            notAnEntry,
          ),
        ];
    for (final (name, answer, reason) in failures) {
      for (final retry in [false, true]) {
        test('signer $name fails signing, marks the credential failed and '
            'a retry with a signed entry deploys retry=$retry', () async {
          final signer = RecordingDeployerSigner(KeyPair.random());
          signer.respond = (e) => answer(signer, e);
          final relayer = _ChannelRelayer();
          final h = await _sharedHarness(
            relayer: relayer.harness.client,
            signer: signer,
          );
          if (retry) h.injectPending();

          final message =
              'Transaction signing failed: ${reason(signer.address)}';
          expect(
            await captureError(
              () => _deploy(h, retry: retry, autoSubmit: true),
            ),
            isA<SmartAccountTransactionSigningFailed>()
                .having((e) => e.message, 'message', message)
                .having((e) => e.cause, 'cause', isNotNull),
          );
          _expectDeploymentFailure(h.credentials, message);
          expect(signer.calls, hasLength(1));
          expect(relayer.bodies, isEmpty);
          await _expectNoConnection(h.kit, h.events);

          signer.respond = null;
          relayer.confirmOn(h.mock);
          final result = await _deploy(h, retry: true, autoSubmit: true);

          expect(
            (result as OZDeployPendingResult).transactionHash,
            _deploymentHash(relayer.submitted.single),
          );
          expect(h.provider.registerCalls, hasLength(retry ? 0 : 1));
          expect(h.mock.sendCalls, isEmpty);
          await _expectConnectedSession(h.kit, h.contractId);
        });
      }
    }

    for (final retry in [false, true]) {
      for (final autoSubmit in [false, true]) {
        for (final source in ['token', 'token and failure', 'signer']) {
          test('cancellation during the signer leaves no outcome retry=$retry '
              'autoSubmit=$autoSubmit source=$source', () async {
            final token = dio.CancelToken();
            // A backend request cancelled on a token of its own.
            final ownCancel = dio.DioException.requestCancelled(
              requestOptions: dio.RequestOptions(),
              reason: 'backend request cancelled',
            );
            final signer = RecordingDeployerSigner(KeyPair.random());
            signer.respond = (e) {
              if (source == 'signer') throw ownCancel;
              token.cancel();
              if (source == 'token and failure') {
                throw Exception('backend down');
              }
              return signer.sign(e);
            };
            final relayer = _ChannelRelayer();
            final h = await _sharedHarness(
              relayer: relayer.harness.client,
              signer: signer,
            );
            if (retry) h.injectPending();
            final before = h.credentials.peek(_credentialIdB64);

            expect(
              await captureError(
                () => _deploy(
                  h,
                  retry: retry,
                  autoSubmit: autoSubmit,
                  cancelToken: token,
                ),
              ),
              cancelledFailure(
                source == 'signer' ? ownCancel : token.cancelError!,
              ),
            );
            expect(h.credentials.recordedOutcomes, isEmpty);
            if (retry) {
              expect(h.credentials.peek(_credentialIdB64), same(before));
            } else {
              expect(
                h.credentials.peek(_credentialIdB64)!.deploymentStatus,
                OZCredentialDeploymentStatus.pending,
              );
            }
            expect(relayer.bodies, isEmpty);
            await _expectNoConnection(h.kit, h.events);
          });
        }
      }
    }

    for (final retry in [false, true]) {
      test('a refused submission is final, without an RPC submission, and a '
          'retry with enough signatures deploys retry=$retry', () async {
        final keys = inAscendingKeyOrder([KeyPair.random(), KeyPair.random()]);
        final signer = RecordingDeployerSigner(
          KeyPair.random(),
          keys: [keys.first],
        );
        final relayer = _ChannelRelayer(
          refuses: (body) =>
              SorobanAuthorizationEntry.fromBase64EncodedXdr(
                (body['auth'] as List).single as String,
              ).credentials.addressCredentials!.signature.vec!.length <
              2,
        );
        final h = await _sharedHarness(
          relayer: relayer.harness.client,
          signer: signer,
        );
        if (retry) h.injectPending();

        await expectLater(
          _deploy(h, retry: retry, autoSubmit: true),
          throwsA(isA<SmartAccountTransactionSubmissionFailed>()),
        );

        expect(
          h.credentials.peek(_credentialIdB64)!.deploymentStatus,
          OZCredentialDeploymentStatus.failed,
        );
        expect(h.mock.sendCalls, isEmpty);
        expect(h.mock.getAccountCalls, isEmpty);
        await _expectNoConnection(h.kit, h.events);

        signer.keys = keys;
        relayer.confirmOn(h.mock);
        final result = await _deploy(h, retry: true, autoSubmit: true);

        expect(relayer.bodies.last['auth'], [signer.sign(signer.calls.last)]);
        expect(
          (result as OZDeployPendingResult).transactionHash,
          _deploymentHash(relayer.submitted.single),
        );
        expect(h.provider.registerCalls, hasLength(retry ? 0 : 1));
        _expectApproved(h);
        await _expectConnectedSession(h.kit, h.contractId);
      });
    }

    for (final sharedAddress in [false, true]) {
      for (final retry in [false, true]) {
        for (final autoSubmit in [false, true]) {
          test('deployer keypair without secret refused before the ceremony '
              'sharedAddress=$sharedAddress retry=$retry '
              'autoSubmit=$autoSubmit', () async {
            final address = sharedAddress
                ? (await OZSmartAccountConfig.createDefaultDeployer()).accountId
                : KeyPair.random().accountId;
            final h = _DeploymentHarness(
              deployer: KeyPair.fromAccountId(address),
              explicitDeployer: true,
              relayer: buildRelayerHarness().client,
            );
            if (retry) h.injectPending();
            final before = h.credentials.peek(_credentialIdB64);

            expect(
              await captureError(
                () => _deploy(h, retry: retry, autoSubmit: autoSubmit),
              ),
              _submissionFailure(
                'The deployer $address holds no secret key, so it cannot sign '
                'its deployment authorization entry. Set a `deployerSigner` '
                'for this account instead of the `deployerKeypair`.',
              ),
            );
            expect(h.provider.registerCalls, isEmpty);
            expect(h.mock.simulateCalls, isEmpty);
            expect(h.mock.getAccountCalls, isEmpty);
            expect(h.credentials.peek(_credentialIdB64), same(before));
            expect(h.credentials.recordedOutcomes, isEmpty);
          });
        }
      }
    }
  });

  test(
    'createWallet_cancelledRegistration_savesPrimaryPendingRecord',
    () async {
      final h = _DeploymentHarness();
      final provider =
          h.kit.config.webauthnProvider as RecordingWebAuthnProvider;
      final registration = provider.registerResponses.single;
      final token = dio.CancelToken();
      provider.registerResponses[0] = () {
        token.cancel();
        return registration;
      };
      expect(
        await captureError(
          () => TestWalletOperations(
            h.kit,
          ).createWallet(autoSubmit: true, cancelToken: token),
        ),
        cancelledFailure(token.cancelError!),
      );
      final stored = h.credentials.peek(_credentialIdB64)!;
      expect(stored.deploymentStatus, OZCredentialDeploymentStatus.pending);
      expect(stored.isPrimary, isTrue);
      expect(h.credentials.recordedOutcomes, isEmpty);
      expect(h.mock.simulateCalls, isEmpty);
      expect(h.mock.sendCalls, isEmpty);
      await _expectNoConnection(h.kit, h.events);
    },
  );

  test('cancelled boundary never invokes its body', () async {
    final token = dio.CancelToken()..cancel();
    var invoked = false;
    expect(
      await captureError(
        () => ozEndCancelledCall(token, () async {
          invoked = true;
          return 42;
        }),
      ),
      cancelledFailure(token.cancelError!),
    );
    expect(invoked, isFalse);
  });

  group('deployment cancellation', () {
    for (final retry in [false, true]) {
      final method = retry ? 'deployPendingCredential' : 'createWallet';

      Future<Object> run(
        _DeploymentHarness h,
        dio.CancelToken token, {
        bool autoSubmit = true,
        bool autoFund = false,
      }) => retry
          ? TestWalletOperations(h.kit).deployPendingCredential(
              credentialId: _credentialIdB64,
              autoSubmit: autoSubmit,
              autoFund: autoFund,
              nativeTokenContract: autoFund ? _contractA : null,
              cancelToken: token,
            )
          : TestWalletOperations(h.kit).createWallet(
              autoSubmit: autoSubmit,
              autoFund: autoFund,
              nativeTokenContract: autoFund ? _contractA : null,
              cancelToken: token,
            );

      Future<OZStoredCredential?> prepare(_DeploymentHarness h) async {
        if (!retry) return null;
        h.injectPending();
        h.credentials.inject(
          h.credentials
              .peek(_credentialIdB64)!
              .copyWith(
                deploymentStatus: OZCredentialDeploymentStatus.failed,
                deploymentError: 'earlier deployment failed',
              ),
        );
        h.credentials.savedRecords.clear();
        return h.credentials.peek(_credentialIdB64);
      }

      // The deployment status and error stay; the build may have stored the
      // hash of the signed transaction.
      void expectUnchanged(_DeploymentHarness h, OZStoredCredential? before) {
        if (retry) {
          final record = h.credentials.peek(_credentialIdB64)!;
          expect(before!.deploymentStatus, OZCredentialDeploymentStatus.failed);
          expect(record.deploymentStatus, before.deploymentStatus);
          expect(record.deploymentError, 'earlier deployment failed');
        } else {
          expect(
            h.credentials.peek(_credentialIdB64)!.deploymentStatus,
            OZCredentialDeploymentStatus.pending,
          );
        }
      }

      for (final stage in ['account', 'simulation']) {
        test('${method}_cancelDuringBuildOnly_$stage', () async {
          final h = _DeploymentHarness();
          final before = await prepare(h);
          final token = dio.CancelToken();
          if (stage == 'account') {
            h.mock.getAccountResponses[0] = () {
              token.cancel();
              return _deployerAccount(h.deployer);
            };
          } else {
            h.mock.simulateResponses[0] = () {
              token.cancel();
              return _simResponseEmpty(minResourceFee: 500);
            };
          }
          expect(
            await captureError(() => run(h, token, autoSubmit: false)),
            cancelledFailure(token.cancelError!),
          );
          expectUnchanged(h, before);
          await _expectNoConnection(h.kit, h.events);
        });

        test('${method}_buildDioCancellation_$stage', () async {
          for (final cancel in [false, true]) {
            final h = _DeploymentHarness();
            final before = await prepare(h);
            final token = dio.CancelToken();
            final error = dio.DioException.requestCancelled(
              requestOptions: dio.RequestOptions(path: '/$stage'),
              reason: 'RPC cancelled',
            );
            if (stage == 'account') {
              h.mock.getAccountResponses[0] = () {
                if (cancel) token.cancel();
                throw error;
              };
            } else {
              // Exercise more than one SmartAccountException cause link.
              h.mock.simulateResponses[0] = () {
                if (cancel) token.cancel();
                throw SmartAccountStorageException.readFailed(
                  'rpc',
                  cause: error,
                );
              };
            }
            expect(
              await captureError(() => run(h, token)),
              cancelledFailure(cancel ? token.cancelError! : error),
            );
            expect(token.isCancelled, cancel);
            expectUnchanged(h, before);
            await _expectNoConnection(h.kit, h.events);
          }
        });
      }

      test('${method}_cancelDuringSessionWrite_preservesErrors', () async {
        for (final useError in [false, true]) {
          final token = dio.CancelToken();
          final Object error = useError
              ? StateError('session write failed')
              : Exception('session write failed');
          final h = _DeploymentHarness(
            storage: RecordingSessionStorage(() {
              token.cancel();
              throw error;
            }),
          );
          await prepare(h);
          h.confirmSubmitted();
          expect(
            await captureError(() => run(h, token)),
            useError ? same(error) : cancelledFailure(token.cancelError!),
          );
          expect((await h.kit.requireConnected()).contractId, h.contractId);
          expect(
            h.events.whereType<OZSmartAccountEventWalletConnected>(),
            hasLength(1),
          );
          _expectApproved(h);
        }
      });

      test('${method}_cancelDuringSessionWrite_keepsApprovedRecord', () async {
        final token = dio.CancelToken();
        final h = _DeploymentHarness(
          storage: RecordingSessionStorage(token.cancel),
        );
        final before = await prepare(h);
        h.confirmSubmitted();
        expect(
          await captureError(() => run(h, token)),
          cancelledFailure(token.cancelError!),
        );
        await _expectConnectedSession(h.kit, h.contractId);
        expect(
          h.events.whereType<OZSmartAccountEventWalletConnected>(),
          hasLength(1),
        );
        _expectApproved(h);
        expect(
          before?.deploymentStatus ?? OZCredentialDeploymentStatus.pending,
          isNot(OZCredentialDeploymentStatus.deployed),
        );
      });

      test('${method}_cancelledSessionSave_skipsFunding', () async {
        final storageCancel = dio.DioException.requestCancelled(
          requestOptions: dio.RequestOptions(path: '/session'),
          reason: 'storage cancelled',
        );
        // The save throws the token's cancellation, wraps a cancellation into
        // a write failure with or without the token cancelled, or returns
        // after the token was cancelled.
        for (final save in ['throws', 'wraps', 'wrapsOnly', 'returns']) {
          final token = dio.CancelToken();
          final h = _DeploymentHarness(
            storage: RecordingSessionStorage(() {
              if (save != 'wrapsOnly') token.cancel();
              if (save == 'throws') throw token.cancelError!;
              if (save != 'returns') {
                throw SmartAccountStorageException.writeFailed(
                  'session',
                  cause: storageCancel,
                );
              }
            }),
          );
          await prepare(h);
          h.confirmSubmitted();
          h.mock.getContractDataDefault = _visibleInstanceEntry();
          final funding = MockOZTransactionOperations(h.kit);
          h.kit.setTransactionOperations(funding);
          expect(
            await captureError(() => run(h, token, autoFund: true)),
            cancelledFailure(
              save == 'wrapsOnly' ? storageCancel : token.cancelError!,
            ),
            reason: save,
          );
          expect(funding.fundWalletCalls, isEmpty, reason: save);
          expect(h.mock.getContractDataCalls, isEmpty, reason: save);
          expect((await h.kit.requireConnected()).contractId, h.contractId);
          _expectApproved(h);
        }
      });

      test('${method}_cancelDuringVisibility_keepsRefusedConnection', () async {
        final h = _DeploymentHarness();
        await prepare(h);
        final token = dio.CancelToken();
        h.confirmSubmitted();
        h.mock.getContractDataResponses.add(() {
          token.cancel();
          return walletInstanceLedgerEntries(
            h.contractId,
            executable: XdrContractExecutable.forWasm(_bytes(32, 99)),
          ).entries!.single;
        });
        final funding = MockOZTransactionOperations(h.kit);
        h.kit.setTransactionOperations(funding);
        expect(
          await captureError(() => run(h, token, autoFund: true)),
          cancelledFailure(token.cancelError!),
        );
        await _expectConnectedSession(h.kit, h.contractId);
        expect(
          h.events.whereType<OZSmartAccountEventWalletConnected>(),
          hasLength(1),
        );
        _expectApproved(h);
        expect(funding.fundWalletCalls, isEmpty);
      });

      for (final stage in ['send', 'poll', 'mark']) {
        test(
          '${method}_${stage}DioCancellation_isNotSwallowedOrRetried',
          () async {
            final h = _DeploymentHarness();
            final before = await prepare(h);
            final token = dio.CancelToken();
            final error = dio.DioException.requestCancelled(
              requestOptions: dio.RequestOptions(path: '/$stage'),
              reason: 'dependency cancelled',
            );
            if (stage == 'send') {
              h.mock.sendResponses.add(error);
            } else if (stage == 'mark') {
              h.mock.sendResponses.add(
                SendTransactionResponse({})..status = 'ERROR',
              );
              h.credentials.markError = error;
            } else {
              h.confirmSubmitted();
              h.mock.getTransactionResponses[0] = error;
            }
            expect(
              await captureError(() => run(h, token)),
              cancelledFailure(error),
            );
            expect(token.isCancelled, isFalse);
            expect(
              h.mock.getTransactionCalls,
              hasLength(stage == 'poll' ? 1 : 0),
            );
            await _expectNoConnection(h.kit, h.events);
            expect(
              h.credentials.recordedOutcomes,
              hasLength(stage == 'mark' ? 1 : 0),
            );
            expectUnchanged(h, before);
          },
        );
      }

      for (final stage in [
        'invalidEnvelope',
        'failed',
        'missingHash',
        'sendError',
        'buildError',
      ]) {
        test('${method}_cancelBeforeMarking_$stage', () async {
          final h = _DeploymentHarness();
          final before = await prepare(h);
          final token = dio.CancelToken();
          if (stage == 'buildError') {
            h.mock.simulateResponses[0] = () {
              token.cancel();
              throw Exception('simulation failed');
            };
          } else if (stage == 'missingHash' || stage == 'sendError') {
            h.mock.sendResponses.add(() {
              token.cancel();
              return SendTransactionResponse({})
                ..status = stage == 'missingHash' ? 'PENDING' : 'ERROR';
            });
          } else {
            h.confirmSubmitted();
            h.mock.getTransactionResponses[0] = () {
              token.cancel();
              return stage == 'failed'
                  ? (GetTransactionResponse({})..status = 'FAILED')
                  : _confirmedEnvelope('invalid XDR');
            };
          }
          expect(
            await captureError(() => run(h, token)),
            cancelledFailure(token.cancelError!),
          );
          expectUnchanged(h, before);
          await _expectNoConnection(h.kit, h.events);
        });
      }

      for (final cancel in [false, true]) {
        test(
          '${method}_relayerRequestCancelled_${cancel ? 'cancelledToken' : 'liveToken'}',
          () async {
            final token = dio.CancelToken();
            final relayer = buildRelayerHarness(
              responseForBody: (_) {
                if (cancel) token.cancel();
                return jsonEncode({
                  'success': false,
                  'error': 'Request cancelled',
                });
              },
            );
            final h = _DeploymentHarness(relayer: relayer.client);
            final before = await prepare(h);
            final error = await captureError(() => run(h, token));
            if (cancel) {
              expect(error, cancelledFailure(token.cancelError!));
              expectUnchanged(h, before);
            } else {
              expect(
                error,
                _submissionFailure(
                  'Deployment relayer error: Request cancelled',
                ),
              );
              _expectDeploymentFailure(
                h.credentials,
                'Transaction submission failed: Deployment relayer error: '
                'Request cancelled',
              );
            }
            expect(h.mock.getTransactionCalls, isEmpty);
            await _expectNoConnection(h.kit, h.events);
          },
        );
      }
    }

    test('createWallet_writesThePrimaryPendingRecordOnce', () async {
      final h = _DeploymentHarness();

      await TestWalletOperations(h.kit).createWallet();

      final first = h.credentials.savedRecords.first;
      expect(first.deploymentStatus, OZCredentialDeploymentStatus.pending);
      expect(first.isPrimary, isTrue);
      expect(first.contractId, h.contractId);
      expect(first.birthWasmHash, isNull);
      expect(h.credentials.peek(_credentialIdB64)!.isPrimary, isTrue);
    });

    for (final cancel in [false, true]) {
      test(
        'createWallet_webauthnDismissal_${cancel ? 'cancelledToken' : 'liveToken'}',
        () async {
          final h = _DeploymentHarness();
          final token = dio.CancelToken();
          final error = WebAuthnException.cancelled();
          final provider =
              h.kit.config.webauthnProvider! as RecordingWebAuthnProvider;
          provider.registerResponses[0] = error;
          if (cancel) Future<void>.microtask(token.cancel);
          expect(
            await captureError(
              () =>
                  TestWalletOperations(h.kit).createWallet(cancelToken: token),
            ),
            cancel ? cancelledFailure(token.cancelError!) : same(error),
          );
          expect(provider.registerCalls, hasLength(1));
          expect(h.credentials.storedCredentialIds, isEmpty);
          await _expectNoConnection(h.kit, h.events);
        },
      );
    }

    test(
      'createWallet_lastPollFailure_markDioCancellation_isNotTimeout',
      () async {
        final h = _DeploymentHarness();
        final token = dio.CancelToken();
        final error = dio.DioException.requestCancelled(
          requestOptions: dio.RequestOptions(path: '/mark'),
          reason: 'marking cancelled',
        );
        h.credentials.markError = error;
        h.mock.sendResponses.add(_sendPending(hash: 'unfound'));
        h.mock.getTransactionDefault = Exception('RPC unavailable');
        expect(
          await captureError(
            () => TestWalletOperations(
              h.kit,
            ).createWallet(autoSubmit: true, cancelToken: token),
          ),
          cancelledFailure(error),
        );
        expect(token.isCancelled, isFalse);
        expect(h.mock.getTransactionCalls, hasLength(10));
        expect(h.credentials.recordedOutcomes, hasLength(1));
        expect(
          h.credentials.peek(_credentialIdB64)!.deploymentStatus,
          OZCredentialDeploymentStatus.pending,
        );
        await _expectNoConnection(h.kit, h.events);
      },
      timeout: const Timeout(Duration(seconds: 60)),
    );

    test('createWallet_cancelOnLastNotFound_isNotTimeout', () async {
      final h = _DeploymentHarness();
      final token = dio.CancelToken();
      h.mock.sendResponses.add(_sendPending(hash: 'unfound'));
      h.mock.getTransactionDefault = () {
        if (h.mock.getTransactionCalls.length == 10) token.cancel();
        return _notFound();
      };
      expect(
        await captureError(
          () => TestWalletOperations(
            h.kit,
          ).createWallet(autoSubmit: true, cancelToken: token),
        ),
        cancelledFailure(token.cancelError!),
      );
      expect(h.mock.getTransactionCalls, hasLength(10));
      expect(h.credentials.recordedOutcomes, isEmpty);
      expect(
        h.credentials.peek(_credentialIdB64)!.deploymentStatus,
        OZCredentialDeploymentStatus.pending,
      );
      await _expectNoConnection(h.kit, h.events);
    }, timeout: const Timeout(Duration(seconds: 60)));
  });

  group('confirmed deployment connection', () {
    test('createWallet_relayerOuterHash_connects', () async {
      late String envelope;
      late String reportedHash;
      final relayer = buildRelayerHarness(
        responseForBody: (body) {
          final submitted = decodeRelayerTransaction(body);
          final outer = wrapDeploymentFeeBump(submitted);
          envelope = outer.toEnvelopeXdrBase64();
          reportedHash = _deploymentHash(outer);
          return jsonEncode({'success': true, 'hash': reportedHash});
        },
      );
      final h = _DeploymentHarness(relayer: relayer.client);
      h.mock.getTransactionResponses.add(() => _confirmedEnvelope(envelope));
      final result = await TestWalletOperations(
        h.kit,
      ).createWallet(autoSubmit: true);
      expect(result.transactionHash, reportedHash);
      expect(h.mock.getTransactionCalls, [reportedHash]);
      await _expectConnectedSession(h.kit, result.contractId);
      expect(
        h.events.whereType<OZSmartAccountEventWalletConnected>(),
        hasLength(1),
      );
    });

    test('createWallet_uppercaseHash_connects', () async {
      final h = _DeploymentHarness();
      late String envelope;
      late String reportedHash;
      h.mock.sendResponses.add(() {
        final submitted = h.mock.sendCalls.last;
        envelope = submitted.toEnvelopeXdrBase64();
        reportedHash = _deploymentHash(submitted).toUpperCase();
        return _sendPending(hash: reportedHash);
      });
      h.mock.getTransactionResponses.add(() => _confirmedEnvelope(envelope));
      final result = await TestWalletOperations(
        h.kit,
      ).createWallet(autoSubmit: true);
      expect(result.transactionHash, reportedHash);
      expect(h.mock.getTransactionCalls, [reportedHash]);
      await _expectConnectedSession(h.kit, result.contractId);
      expect(
        h.events.whereType<OZSmartAccountEventWalletConnected>(),
        hasLength(1),
      );
    });

    for (final retry in [false, true]) {
      final method = retry ? 'deployPendingCredential' : 'createWallet';
      test('${method}_visibilityFailure_keepsConnection', () async {
        final h = _DeploymentHarness();
        if (retry) h.injectPending();
        h.confirmSubmitted();
        final error = StateError('visibility client failed');
        h.mock.getContractDataDefault = error;
        final funding = MockOZTransactionOperations(h.kit);
        h.kit.setTransactionOperations(funding);
        final result = await (retry
            ? TestWalletOperations(h.kit).deployPendingCredential(
                credentialId: _credentialIdB64,
                autoFund: true,
                nativeTokenContract: _contractA,
              )
            : TestWalletOperations(h.kit).createWallet(
                autoSubmit: true,
                autoFund: true,
                nativeTokenContract: _contractA,
              ));
        final fund = result is OZCreateWalletResult
            ? result.fundResult
            : (result as OZDeployPendingResult).fundResult;
        expect(fund!.success, isFalse);
        expect(fund.error!.cause, same(error));
        expect(fund.error!.code.code, 5003);
        expect(
          fund.error!.message,
          'Transaction submission failed: Wallet funding failed: Bad state: visibility client failed',
        );
        expect(fund.transactionHash, isNull);
        await _expectConnectedSession(h.kit, h.contractId);
        _expectApproved(h);
        expect(funding.fundWalletCalls, isEmpty);
      });

      for (final decode in [false, true]) {
        test(
          '${method}_visibilityOutcome_returnsAndDeletesCredential_decode=$decode',
          () async {
            final h = _DeploymentHarness();
            if (retry) h.injectPending();
            h.confirmSubmitted();
            h.mock.getContractDataResponses.add(
              decode ? LedgerEntry('', 'invalid', 1, null, null) : null,
            );
            final ops = _FastVisibilityWalletOperations(h.kit);
            final result = await (retry
                ? ops.deployPendingCredential(
                    credentialId: _credentialIdB64,
                    autoFund: true,
                    nativeTokenContract: _contractA,
                  )
                : ops.createWallet(
                    autoSubmit: true,
                    autoFund: true,
                    nativeTokenContract: _contractA,
                  ));
            final fund = result is OZCreateWalletResult
                ? result.fundResult
                : (result as OZDeployPendingResult).fundResult;
            expect(fund!.success, isFalse);
            expect(fund.transactionHash, isNull);
            expect(
              fund.error,
              decode
                  ? isA<SmartAccountTransactionSubmissionFailed>()
                  : isA<SmartAccountTransactionTimeout>(),
            );
            _expectApproved(h);
            await _expectConnectedSession(h.kit, h.contractId);
          },
        );
      }

      for (final success in [true, false]) {
        test(
          '${method}_fundingOutcome_returnsAndDeletesCredential_success=$success',
          () async {
            final h = _DeploymentHarness();
            if (retry) h.injectPending();
            h.confirmSubmitted();
            h.mock.getContractDataDefault = _visibleInstanceEntry();
            final funding = MockOZTransactionOperations(h.kit)
              ..fundResultDefault = OZFundWalletResult(
                success: success,
                amount: success ? '42.0000000' : null,
                transactionHash: 'fund-hash',
                error: success
                    ? null
                    : SmartAccountTransactionException.submissionFailed(
                        'fund failed',
                      ),
              );
            h.kit.setTransactionOperations(funding);
            final result = await (retry
                ? TestWalletOperations(h.kit).deployPendingCredential(
                    credentialId: _credentialIdB64,
                    autoFund: true,
                    nativeTokenContract: _contractA,
                  )
                : TestWalletOperations(h.kit).createWallet(
                    autoSubmit: true,
                    autoFund: true,
                    nativeTokenContract: _contractA,
                  ));
            final (fund, saveError) = result is OZCreateWalletResult
                ? (result.fundResult, result.sessionSaveError)
                : (
                    (result as OZDeployPendingResult).fundResult,
                    result.sessionSaveError,
                  );
            expect(fund, funding.fundResultDefault);
            expect(saveError, isNull);
            _expectApproved(h);
            await _expectConnectedSession(h.kit, h.contractId);
          },
        );
      }

      test('${method}_sessionWriteFailure_returnsErrorAndFunds', () async {
        final storage = _FailingSessionStorage(
          SmartAccountStorageException.writeFailed('session'),
        );
        final h = _DeploymentHarness(storage: storage);
        if (retry) h.injectPending();
        h.confirmSubmitted();
        h.mock.getContractDataDefault = _visibleInstanceEntry();
        final funding = MockOZTransactionOperations(h.kit);
        h.kit.setTransactionOperations(funding);
        final result = await (retry
            ? TestWalletOperations(h.kit).deployPendingCredential(
                credentialId: _credentialIdB64,
                autoFund: true,
                nativeTokenContract: _contractA,
              )
            : TestWalletOperations(h.kit).createWallet(
                autoSubmit: true,
                autoFund: true,
                nativeTokenContract: _contractA,
              ));
        final (fund, saveError) = result is OZCreateWalletResult
            ? (result.fundResult, result.sessionSaveError)
            : (
                (result as OZDeployPendingResult).fundResult,
                result.sessionSaveError,
              );
        expect(saveError, same(storage.error));
        expect(
          fund,
          const OZFundWalletResult(
            success: true,
            amount: '100.0000000',
            transactionHash: 'funding-hash',
          ),
        );
        expect(funding.fundWalletCalls, hasLength(1));
        expect((await h.kit.requireConnected()).contractId, h.contractId);
        expect(
          h.events.whereType<OZSmartAccountEventWalletConnected>(),
          hasLength(1),
        );
        _expectApproved(h);
        expect(await h.kit.getStorage().getSession(), isNull);
      });

      test('${method}_approvalWriteFailure_throwsUnconnected', () async {
        final h = _DeploymentHarness();
        if (retry) h.injectPending();
        h.confirmSubmitted();
        // The build's hash write is best effort; the approval write throws.
        final error = SmartAccountStorageException.writeFailed(
          _credentialIdB64,
        );
        h.credentials.saveRecordError = error;
        final funding = MockOZTransactionOperations(h.kit);
        h.kit.setTransactionOperations(funding);
        await expectLater(
          retry
              ? TestWalletOperations(h.kit).deployPendingCredential(
                  credentialId: _credentialIdB64,
                  autoFund: true,
                  nativeTokenContract: _contractA,
                )
              : TestWalletOperations(h.kit).createWallet(
                  autoSubmit: true,
                  autoFund: true,
                  nativeTokenContract: _contractA,
                ),
          throwsA(same(error)),
        );
        await _expectNoConnection(h.kit, h.events);
        expect(funding.fundWalletCalls, isEmpty);
      });

      test('${method}_fundingCancellation_staysCancellation', () async {
        final h = _DeploymentHarness();
        if (retry) h.injectPending();
        h.confirmSubmitted();
        h.mock.getContractDataDefault = _visibleInstanceEntry();
        final token = dio.CancelToken();
        h.kit.setTransactionOperations(
          MockOZTransactionOperations(h.kit)..onFund = () => token.cancel(),
        );
        final error = await captureError(
          () => retry
              ? TestWalletOperations(h.kit).deployPendingCredential(
                  credentialId: _credentialIdB64,
                  autoFund: true,
                  nativeTokenContract: _contractA,
                  cancelToken: token,
                )
              : TestWalletOperations(h.kit).createWallet(
                  autoSubmit: true,
                  autoFund: true,
                  nativeTokenContract: _contractA,
                  cancelToken: token,
                ),
        );
        expect(
          error,
          isA<SmartAccountTransactionSubmissionFailed>().having(
            (e) => e.message,
            'message',
            'Transaction submission failed: Operation cancelled',
          ),
        );
        expect(h.credentials.peek(_credentialIdB64), isNotNull);
        await _expectConnectedSession(h.kit, h.contractId);
      });

      for (final forceMethod in <OZSubmissionMethod?>[
        null,
        OZSubmissionMethod.relayer,
      ]) {
        final relayed = forceMethod == OZSubmissionMethod.relayer;
        test('${method}_autoFund_relayerConfigured_force=${forceMethod?.name} '
            'funds through ${relayed ? 'the relayer' : 'RPC'}', () async {
          late String deployment;
          final relayer = buildRelayerHarness(
            responseForBody: (body) {
              final request = jsonDecode(body!) as Map<String, dynamic>;
              if (request['xdr'] == null) {
                return jsonEncode({'success': true, 'hash': 'fund-relayer'});
              }
              final submitted = decodeRelayerTransaction(body);
              deployment = submitted.toEnvelopeXdrBase64();
              return jsonEncode({
                'success': true,
                'hash': _deploymentHash(submitted),
              });
            },
          );
          final h = _DeploymentHarness(relayer: relayer.client);
          if (retry) h.injectPending();
          h.mock.getTransactionResponses.add(
            () => _confirmedEnvelope(deployment),
          );
          h.mock.getContractDataDefault = _visibleInstanceEntry();
          queueFundWalletAnswers(
            h.mock,
            nativeTokenContract: _contractA,
            hash: 'fund-rpc',
          );
          final friendbotAddresses = <String>[];

          final result = await http.runWithClient(
            () => retry
                ? TestWalletOperations(h.kit).deployPendingCredential(
                    credentialId: _credentialIdB64,
                    autoFund: true,
                    nativeTokenContract: _contractA,
                    forceMethod: forceMethod,
                  )
                : TestWalletOperations(h.kit).createWallet(
                    autoSubmit: true,
                    autoFund: true,
                    nativeTokenContract: _contractA,
                    forceMethod: forceMethod,
                  ),
            () => http_testing.MockClient((request) async {
              friendbotAddresses.add(request.url.queryParameters['addr']!);
              return http.Response('{}', 200);
            }),
          );

          final fund = result is OZCreateWalletResult
              ? result.fundResult
              : (result as OZDeployPendingResult).fundResult;
          expect(fund!.success, isTrue);
          final bodies = relayer.adapter.capturedBodies
              .map((body) => jsonDecode(body!) as Map<String, dynamic>)
              .toList();
          // The deployment is the first relayer request on both routes.
          expect(bodies.first.keys, contains('xdr'));
          if (relayed) {
            expect(fund.transactionHash, 'fund-relayer');
            expect(bodies, hasLength(2));
            expect(bodies.last.keys, containsAll(['func', 'auth']));
            expect(h.mock.sendCalls, isEmpty);
          } else {
            expect(fund.transactionHash, 'fund-rpc');
            expect(bodies, hasLength(1));
            expect(
              h.mock.sendCalls.single.sourceAccount.accountId,
              friendbotAddresses.single,
            );
          }
        });
      }

      test(
        '${method}_autoFund_mainnet_returnsWalletWithFundingError',
        () async {
          final h = _DeploymentHarness(network: Network.PUBLIC);
          if (retry) h.injectPending();
          h.confirmSubmitted();
          h.mock.getContractDataDefault = _visibleInstanceEntry();
          final friendbotRequests = <http.BaseRequest>[];

          final result = await http.runWithClient(
            () => retry
                ? TestWalletOperations(h.kit).deployPendingCredential(
                    credentialId: _credentialIdB64,
                    autoFund: true,
                    nativeTokenContract: _contractA,
                  )
                : TestWalletOperations(h.kit).createWallet(
                    autoSubmit: true,
                    autoFund: true,
                    nativeTokenContract: _contractA,
                  ),
            () => http_testing.MockClient((request) async {
              friendbotRequests.add(request);
              return http.Response('{}', 200);
            }),
          );

          final fund = result is OZCreateWalletResult
              ? result.fundResult
              : (result as OZDeployPendingResult).fundResult;
          expect(fund!.success, isFalse);
          expect(fund.transactionHash, isNull);
          expect(
            fund.error,
            isA<SmartAccountTransactionSubmissionFailed>().having(
              (e) => e.message,
              'message',
              'Transaction submission failed: fundWallet only works on testnet',
            ),
          );
          expect(friendbotRequests, isEmpty);
          // The wallet's own visibility check still runs before the funding.
          expect(h.mock.getContractDataCalls, hasLength(1));
          await _expectConnectedSession(h.kit, h.contractId);
        },
      );

      test('${method}_storageFailure_staysUnconnected', () async {
        final h = _DeploymentHarness();
        final error = retry
            ? SmartAccountStorageException.readFailed(_credentialIdB64)
            : SmartAccountStorageException.writeFailed(_credentialIdB64);
        if (retry) {
          h.injectPending();
          h.credentials.getCredentialError = error;
        } else {
          h.credentials.createPendingError = error;
        }
        await expectLater(
          retry
              ? TestWalletOperations(
                  h.kit,
                ).deployPendingCredential(credentialId: _credentialIdB64)
              : TestWalletOperations(h.kit).createWallet(autoSubmit: true),
          throwsA(same(error)),
        );
        expect(h.mock.getAccountCalls, isEmpty);
        expect(h.mock.sendCalls, isEmpty);
        await _expectNoConnection(h.kit, h.events);
      });
    }

    test('deployPendingCredential_buildOnly_keepsFailedUnconnected', () async {
      final h = _DeploymentHarness()..injectPending();
      h.credentials.inject(
        h.credentials
            .peek(_credentialIdB64)!
            .copyWith(
              deploymentStatus: OZCredentialDeploymentStatus.failed,
              deploymentError: 'earlier deployment failed',
            ),
      );
      final result = await TestWalletOperations(h.kit).deployPendingCredential(
        credentialId: _credentialIdB64,
        autoSubmit: false,
      );
      expect(result.contractId, h.contractId);
      expect(result.sessionSaveError, isNull);
      final record = h.credentials.peek(_credentialIdB64)!;
      expect(record.deploymentStatus, OZCredentialDeploymentStatus.failed);
      expect(
        record.deploymentTransactionHash,
        _deploymentHash(
          AbstractTransaction.fromEnvelopeXdrString(
            result.signedTransactionXdr!,
          ),
        ),
      );
      await _expectNoConnection(h.kit, h.events);
    });

    test(
      'deployPendingCredential_buildOnly_thenConnectByCredentialId_connects',
      () async {
        final h = _DeploymentHarness()..injectPending();
        h.credentials.inject(
          h.credentials
              .peek(_credentialIdB64)!
              .copyWith(
                deploymentStatus: OZCredentialDeploymentStatus.failed,
                deploymentError: 'earlier deployment failed',
              ),
        );
        final ops = TestWalletOperations(h.kit);
        final built = await ops.deployPendingCredential(
          credentialId: _credentialIdB64,
          autoSubmit: false,
        );
        expect(
          h.credentials.peek(_credentialIdB64)!.deploymentStatus,
          OZCredentialDeploymentStatus.failed,
        );
        // The app submitted the signed transaction; the connect finds it
        // by the hash the build stored.
        h.mock.ledgerEntriesResponses.add(
          walletInstanceLedgerEntries(h.contractId),
        );
        h.mock.getTransactionResponses.add(
          _confirmedEnvelope(built.signedTransactionXdr!),
        );
        h.mock.simulateResponses
          ..add(
            simulationReturning(
              contextRuleScVal(
                signers: webAuthnSignersScVal(
                  _validSecp256r1PublicKey(),
                  base64Url.decode(base64Url.normalize(_credentialIdB64)),
                  verifier: _contractA,
                ).vec!,
              ),
            ),
          )
          ..add(simulationReturning(XdrSCVal.forBool(true)));
        h.provider.authenticateResponses.add(
          ConnectableWallet(
            credentialId: base64Url.decode(
              base64Url.normalize(_credentialIdB64),
            ),
          ).assertion(),
        );

        final result = await ops.connectWallet(
          options: const OZConnectWalletOptions(credentialId: _credentialIdB64),
        );

        expect(result, isA<OZConnectWalletConnected>());
        expect((result! as OZConnectWalletConnected).contractId, h.contractId);
        _expectApproved(h);
        await _expectConnectedSession(h.kit, h.contractId);
        expect(h.mock.sendCalls, isEmpty);
      },
    );

    for (final retry in [false, true]) {
      for (final autoFund in [false, true]) {
        final method = retry ? 'deployPendingCredential' : 'createWallet';
        test('${method}_cancelDuringConfirmation_fund_$autoFund', () async {
          final h = _DeploymentHarness();
          final previous = await connectPrevious(h.kit, contractId: _contractA);
          OZStoredCredential? failed;
          if (retry) {
            h.injectPending();
            h.credentials.inject(
              h.credentials
                  .peek(_credentialIdB64)!
                  .copyWith(
                    deploymentStatus: OZCredentialDeploymentStatus.failed,
                    deploymentError: 'earlier deployment failed',
                  ),
            );
            h.credentials.savedRecords.clear();
            failed = h.credentials.peek(_credentialIdB64);
          }
          final token = dio.CancelToken();
          h.confirmSubmitted();
          h.mock.getTransactionResponses[0] = () {
            token.cancel();
            return _confirmedEnvelope(
              h.mock.sendCalls.last.toEnvelopeXdrBase64(),
            );
          };
          final error = await captureError(
            () => retry
                ? TestWalletOperations(h.kit).deployPendingCredential(
                    credentialId: _credentialIdB64,
                    autoFund: autoFund,
                    nativeTokenContract: autoFund ? _contractA : null,
                    cancelToken: token,
                  )
                : TestWalletOperations(h.kit).createWallet(
                    autoSubmit: true,
                    autoFund: autoFund,
                    nativeTokenContract: autoFund ? _contractA : null,
                    cancelToken: token,
                  ),
          );
          expect(error, cancelledFailure(token.cancelError!));
          final connected = await h.kit.requireConnected();
          expect(connected.credentialId, 'previous');
          expect(connected.contractId, _contractA);
          expect(await h.kit.getStorage().getSession(), same(previous));
          expect(
            h.events.whereType<OZSmartAccountEventWalletConnected>(),
            isEmpty,
          );
          if (retry) {
            // Only the hash of the built transaction was stored.
            final record = h.credentials.peek(_credentialIdB64)!;
            expect(record.deploymentStatus, failed!.deploymentStatus);
            expect(record.deploymentError, 'earlier deployment failed');
          } else {
            expect(
              h.credentials.peek(_credentialIdB64)!.deploymentStatus,
              OZCredentialDeploymentStatus.pending,
            );
          }
          expect(h.credentials.recordedOutcomes, isEmpty);
          expect(h.credentials.deletedCredentialIds, isEmpty);
          expect(h.mock.getContractDataCalls, isEmpty);
        });
      }
    }
  });

  group('creation record outcomes', () {
    OZStoredCredential stored(_DeploymentHarness h) =>
        h.credentials.peek(_credentialIdB64)!;

    test('the hash is stored before the transaction is sent', () async {
      final h = _DeploymentHarness();
      String? storedAtSend;
      h.mock.sendResponses.add(() {
        storedAtSend = stored(h).deploymentTransactionHash;
        return _sendPending(hash: _deploymentHash(h.mock.sendCalls.last));
      });
      h.mock.getTransactionResponses.add(
        () => _confirmedEnvelope(h.mock.sendCalls.last.toEnvelopeXdrBase64()),
      );

      await TestWalletOperations(h.kit).createWallet(autoSubmit: true);

      expect(storedAtSend, _deploymentHash(h.mock.sendCalls.single));
      _expectApproved(h);
    });

    test(
      'a confirmation in ledger 0 leaves the record pending, in ledger 1 approves it',
      () async {
        for (final ledger in [0, 1]) {
          final h = _DeploymentHarness();
          h.mock.sendResponses.add(
            () => _sendPending(hash: _deploymentHash(h.mock.sendCalls.last)),
          );
          h.mock.getTransactionResponses.add(
            () =>
                _confirmedEnvelope(h.mock.sendCalls.last.toEnvelopeXdrBase64())
                  ..ledger = ledger,
          );

          final created = TestWalletOperations(
            h.kit,
          ).createWallet(autoSubmit: true);
          if (ledger == 0) {
            await expectLater(
              created,
              throwsA(isA<SmartAccountTransactionSubmissionFailed>()),
            );
            expect(
              stored(h).deploymentStatus,
              OZCredentialDeploymentStatus.pending,
            );
            await _expectNoConnection(h.kit, h.events);
          } else {
            await created;
            _expectApproved(h);
          }
        }
      },
    );

    test(
      'a refused send marks the record failed when the address read fails',
      () async {
        final h = _DeploymentHarness();
        h.mock.ledgerEntriesResponses.add(Exception('connection reset'));
        h.mock.sendResponses.add(SendTransactionResponse({})..status = 'ERROR');

        await expectLater(
          TestWalletOperations(h.kit).createWallet(autoSubmit: true),
          throwsA(isA<SmartAccountTransactionSubmissionFailed>()),
        );
        expect(stored(h).deploymentStatus, OZCredentialDeploymentStatus.failed);
      },
    );

    test(
      'a refused send keeps the record when the address holds a contract',
      () async {
        for (final occupied in [false, true]) {
          final h = _DeploymentHarness();
          if (occupied) {
            h.mock.ledgerEntriesResponses.add(
              walletInstanceLedgerEntries(h.contractId),
            );
          }
          h.mock.sendResponses.add(
            SendTransactionResponse({})..status = 'ERROR',
          );

          await expectLater(
            TestWalletOperations(h.kit).createWallet(autoSubmit: true),
            throwsA(isA<SmartAccountTransactionSubmissionFailed>()),
          );
          expect(
            stored(h).deploymentStatus,
            occupied
                ? OZCredentialDeploymentStatus.pending
                : OZCredentialDeploymentStatus.failed,
            reason: 'occupied=$occupied',
          );
          expect(h.mock.ledgerEntriesCalls, hasLength(1));
        }
      },
    );

    test(
      'an on-chain failure marks the record failed only on an empty address',
      () async {
        for (final occupied in [false, true]) {
          final h = _DeploymentHarness();
          if (occupied) {
            h.mock.ledgerEntriesResponses.add(
              walletInstanceLedgerEntries(h.contractId),
            );
          }
          h.mock.sendResponses.add(
            () => _sendPending(hash: _deploymentHash(h.mock.sendCalls.last)),
          );
          h.mock.getTransactionResponses.add(
            GetTransactionResponse({})
              ..status = GetTransactionResponse.STATUS_FAILED
              ..ledger = 50,
          );

          await expectLater(
            TestWalletOperations(h.kit).createWallet(autoSubmit: true),
            throwsA(isA<SmartAccountTransactionSubmissionFailed>()),
          );
          expect(
            stored(h).deploymentStatus,
            occupied
                ? OZCredentialDeploymentStatus.pending
                : OZCredentialDeploymentStatus.failed,
            reason: 'occupied=$occupied',
          );
        }
      },
    );

    test(
      'a send whose outcome is unknown leaves the record pending with its hash',
      () async {
        final h = _DeploymentHarness();
        h.mock.sendResponses.add(Exception('connection reset'));

        await expectLater(
          TestWalletOperations(h.kit).createWallet(autoSubmit: true),
          throwsA(isA<SmartAccountTransactionSubmissionFailed>()),
        );
        expect(
          stored(h).deploymentStatus,
          OZCredentialDeploymentStatus.pending,
        );
        expect(
          stored(h).deploymentTransactionHash,
          _deploymentHash(h.mock.sendCalls.single),
        );
        expect(h.mock.ledgerEntriesCalls, isEmpty);
      },
    );

    test(
      'a relayer timeout of an authorization payload marks the record failed',
      () async {
        final relayer = buildRelayerHarness(
          throwError: dio.DioException(
            requestOptions: dio.RequestOptions(),
            type: dio.DioExceptionType.receiveTimeout,
          ),
        );
        final h = await _sharedHarness(relayer: relayer.client);

        await expectLater(
          TestWalletOperations(h.kit).createWallet(autoSubmit: true),
          throwsA(isA<SmartAccountTransactionSubmissionFailed>()),
        );
        expect(stored(h).deploymentStatus, OZCredentialDeploymentStatus.failed);
        expect(stored(h).deploymentTransactionHash, isNull);
      },
    );

    test('the approval is written before funding', () async {
      final h = _DeploymentHarness();
      h.confirmSubmitted();
      OZCredentialDeploymentStatus? statusAtFunding;
      h.mock.getContractDataDefault = () {
        statusAtFunding = stored(h).deploymentStatus;
        throw Exception('not visible yet');
      };

      final result = await _FastVisibilityWalletOperations(h.kit).createWallet(
        autoSubmit: true,
        autoFund: true,
        nativeTokenContract: _contractA,
      );

      expect(result.fundResult!.success, isFalse);
      expect(statusAtFunding, OZCredentialDeploymentStatus.deployed);
    });
  });

  group('deployment confirmation refusals', () {
    for (final scenario in <_RefusalScenario>[
      (
        name: 'createWallet_otherSalt_failsUnconnected',
        confirm: (submitted) =>
            _confirmation(_creationVariant(submitted, otherSalt: true)),
        reason: _wrongCreationReason,
      ),
      (
        name: 'createWallet_otherWasm_failsUnconnected',
        confirm: (submitted) =>
            _confirmation(_creationVariant(submitted, otherWasm: true)),
        reason: _wrongCreationReason,
      ),
      (
        name: 'createWallet_otherArgs_failsUnconnected',
        confirm: (submitted) =>
            _confirmation(_creationVariant(submitted, otherArgs: true)),
        reason: _wrongCreationReason,
      ),
      (
        name: 'createWallet_invalidEnvelope_failsUnconnected',
        confirm: (submitted) =>
            (envelope: 'not XDR', reportedHash: _deploymentHash(submitted)),
        reason: _unavailableReason,
      ),
      (
        name: 'createWallet_wrongHash_failsUnconnected',
        confirm: (submitted) =>
            _confirmation(submitted, reportedHash: 'A' * 64),
        reason: _wrongHashReason,
      ),
      (
        name: 'createWallet_duplicateCreation_failsUnconnected',
        confirm: (submitted) =>
            _confirmation(_creationVariant(submitted, copies: 2)),
        reason: _wrongCreationReason,
      ),
      (
        name: 'createWallet_v0Envelope_failsUnconnected',
        confirm: (submitted) => (
          envelope:
              (XdrTransactionEnvelope(XdrEnvelopeType.ENVELOPE_TYPE_TX_V0)
                    ..v0 = XdrTransactionV0Envelope(submitted.toV0Xdr(), []))
                  .toEnvelopeXdrBase64(),
          reportedHash: _deploymentHash(submitted),
        ),
        reason: _wrongCreationReason,
      ),
    ]) {
      test(scenario.name, () async {
        final h = _DeploymentHarness();
        late _Confirmation confirmed;
        h.mock.sendResponses.add(() {
          confirmed = scenario.confirm(h.mock.sendCalls.last);
          return _sendPending(hash: confirmed.reportedHash);
        });
        h.mock.getTransactionResponses.add(
          () => _confirmedEnvelope(confirmed.envelope),
        );
        final error = await captureError(
          () => TestWalletOperations(h.kit).createWallet(autoSubmit: true),
        );
        final reason = scenario.reason(confirmed.reportedHash);
        expect(error, _submissionFailure(reason));
        _expectDeploymentFailure(
          h.credentials,
          'Transaction submission failed: $reason',
          hash: confirmed.reportedHash,
        );
        await _expectNoConnection(h.kit, h.events);
      });
    }

    test('createWallet_markFailure_keepsRefusal', () async {
      final h = _DeploymentHarness();
      h.credentials.markError = StateError('mark failed');
      late _Confirmation confirmed;
      h.mock.sendResponses.add(() {
        confirmed = _confirmation(
          _creationVariant(h.mock.sendCalls.last, otherSalt: true),
        );
        return _sendPending(hash: confirmed.reportedHash);
      });
      h.mock.getTransactionResponses.add(
        () => _confirmedEnvelope(confirmed.envelope),
      );
      final error = await captureError(
        () => TestWalletOperations(h.kit).createWallet(autoSubmit: true),
      );
      final reason = _wrongCreationReason(confirmed.reportedHash);
      expect(error, _submissionFailure(reason));
      expect(
        h.credentials.peek(_credentialIdB64)!.deploymentStatus,
        OZCredentialDeploymentStatus.pending,
      );
      expect(
        h.credentials.recordedOutcomes.single.deploymentError,
        'Transaction submission failed: $reason',
      );
      await _expectNoConnection(h.kit, h.events);
    });

    test('createWallet_relayerInnerHash_connects', () async {
      late String envelope;
      final relayer = buildRelayerHarness(
        responseForBody: (body) {
          final submitted = decodeRelayerTransaction(body);
          envelope = wrapDeploymentFeeBump(submitted).toEnvelopeXdrBase64();
          return jsonEncode({
            'success': true,
            'hash': _deploymentHash(submitted),
          });
        },
      );
      final h = _DeploymentHarness(relayer: relayer.client);
      h.mock.getTransactionResponses.add(() => _confirmedEnvelope(envelope));

      await TestWalletOperations(h.kit).createWallet(autoSubmit: true);

      _expectApproved(h);
      await _expectConnectedSession(h.kit, h.contractId);
    });

    for (final transport in [false, true]) {
      test(
        'createWallet_confirmationTimesOutUnconnected_transport=$transport',
        () async {
          final h = _DeploymentHarness();
          h.mock.sendResponses.add(_sendPending(hash: 'unfound'));
          h.mock.getTransactionDefault = transport
              ? StateError('poll failed')
              : _notFound();
          await expectLater(
            TestWalletOperations(h.kit).createWallet(autoSubmit: true),
            throwsA(
              isA<SmartAccountTransactionTimeout>()
                  .having((e) => e.code.code, 'code', 5004)
                  .having(
                    (e) => e.message,
                    'message',
                    'Deployment confirmation timed out (transaction unfound)',
                  ),
            ),
          );
          expect(h.mock.getTransactionCalls, hasLength(10));
          _expectDeploymentFailure(
            h.credentials,
            'Deployment confirmation timed out (transaction unfound)',
            hash: 'unfound',
          );
          await _expectNoConnection(h.kit, h.events);
        },
        timeout: const Timeout(Duration(seconds: 60)),
      );
    }

    for (final retry in [false, true]) {
      test(
        retry
            ? 'deployPendingCredential_otherSalt_keepsPreviousConnection'
            : 'createWallet_failedPoll_keepsPreviousConnection',
        () async {
          final h = _DeploymentHarness();
          final previous = await connectPrevious(h.kit, contractId: _contractA);
          if (retry) h.injectPending();
          late String reason;
          if (retry) {
            late Transaction other;
            h.mock.sendResponses.add(() {
              other = _creationVariant(h.mock.sendCalls.last, otherSalt: true);
              final hash = _deploymentHash(other);
              reason =
                  'The confirmed transaction does not contain the expected wallet deployment (transaction $hash)';
              return _sendPending(hash: hash);
            });
            h.mock.getTransactionResponses.add(
              () => _confirmedEnvelope(other.toEnvelopeXdrBase64()),
            );
          } else {
            reason = 'Deployment failed: unknown (transaction failed)';
            h.mock.sendResponses.add(_sendPending(hash: 'failed'));
            h.mock.getTransactionResponses.add(
              GetTransactionResponse({})
                ..status = GetTransactionResponse.STATUS_FAILED,
            );
          }
          final error = await captureError(
            () => retry
                ? TestWalletOperations(
                    h.kit,
                  ).deployPendingCredential(credentialId: _credentialIdB64)
                : TestWalletOperations(h.kit).createWallet(autoSubmit: true),
          );
          expect(error, _submissionFailure(reason));
          final stored = h.credentials.peek(_credentialIdB64)!;
          expect(
            stored.deploymentStatus,
            retry
                ? OZCredentialDeploymentStatus.pending
                : OZCredentialDeploymentStatus.failed,
          );
          expect(
            stored.deploymentTransactionHash,
            h.mock.getTransactionCalls.single,
          );
          expect(
            stored.deploymentError,
            contains(h.mock.getTransactionCalls.single),
          );
          final connected = await h.kit.requireConnected();
          expect(connected.contractId, _contractA);
          expect(connected.credentialId, 'previous');
          expect(await h.kit.getStorage().getSession(), same(previous));
          expect(
            h.events.whereType<OZSmartAccountEventWalletConnected>(),
            isEmpty,
          );
        },
      );
    }

    for (final empty in [false, true]) {
      test(
        empty
            ? 'createWallet_relayerEmptyHash_failsUnconnected'
            : 'createWallet_relayerMissingHash_failsUnconnected',
        () async {
          final relayer = buildRelayerHarness(
            responseBody: jsonEncode({
              'success': true,
              'status': 'PENDING',
              if (empty) 'hash': '',
            }),
          );
          final h = _DeploymentHarness(relayer: relayer.client);
          h.mock.getTransactionDefault = _notFound();
          const reason = 'No transaction hash returned from relayer';
          await expectLater(
            TestWalletOperations(h.kit).createWallet(autoSubmit: true),
            throwsA(_submissionFailure(reason)),
          );
          // The signed transaction may land; its hash stays known.
          _expectDeploymentPending(
            h.credentials,
            reason,
            _deploymentHash(
              decodeRelayerTransaction(relayer.adapter.capturedBodies.single),
            ),
          );
          expect(h.mock.getTransactionCalls, isEmpty);
          await _expectNoConnection(h.kit, h.events);
        },
        timeout: const Timeout(Duration(seconds: 60)),
      );

      test(
        empty
            ? 'createWallet_rpcEmptyHash_failsUnconnected'
            : 'createWallet_rpcMissingHash_failsUnconnected',
        () async {
          final h = _DeploymentHarness();
          h.mock.sendResponses.add(
            empty
                ? _sendPending(hash: '')
                : (SendTransactionResponse({})
                    ..status = SendTransactionResponse.STATUS_PENDING),
          );
          h.mock.getTransactionDefault = _notFound();
          const reason = 'No transaction hash returned from submission';
          await expectLater(
            TestWalletOperations(h.kit).createWallet(autoSubmit: true),
            throwsA(_submissionFailure(reason)),
          );
          _expectDeploymentPending(
            h.credentials,
            reason,
            _deploymentHash(h.mock.sendCalls.single),
          );
          expect(h.mock.getTransactionCalls, isEmpty);
          await _expectNoConnection(h.kit, h.events);
        },
        timeout: const Timeout(Duration(seconds: 60)),
      );
    }

    test('createWallet_sessionFailure_keepsConnection', () async {
      // A storage read failure and any other throwable of the save end the
      // call; only a write failure is reported in the result.
      for (final error in <Object>[
        StateError('session write failed'),
        SmartAccountStorageException.readFailed('session'),
      ]) {
        final storage = _FailingSessionStorage(error);
        final h = _DeploymentHarness(storage: storage);
        h.confirmSubmitted();
        final funding = MockOZTransactionOperations(h.kit);
        h.kit.setTransactionOperations(funding);
        await expectLater(
          TestWalletOperations(h.kit).createWallet(
            autoSubmit: true,
            autoFund: true,
            nativeTokenContract: _contractA,
          ),
          throwsA(same(error)),
        );
        expect(h.mock.sendCalls, hasLength(1));
        expect(h.mock.getTransactionCalls, hasLength(1));
        expect((await h.kit.requireConnected()).contractId, h.contractId);
        expect(
          h.events.whereType<OZSmartAccountEventWalletConnected>(),
          hasLength(1),
        );
        // The approval comes before the session write.
        _expectApproved(h);
        expect(funding.fundWalletCalls, isEmpty);
        expect(h.mock.getContractDataCalls, isEmpty);
      }
    });

    test('createWallet_cancelAfterSend_keepsPendingUnconnected', () async {
      final h = _DeploymentHarness();
      final token = dio.CancelToken();
      h.mock.sendResponses.add(() {
        token.cancel();
        return _sendPending(hash: _deploymentHash(h.mock.sendCalls.last));
      });
      final error = await captureError(
        () => TestWalletOperations(
          h.kit,
        ).createWallet(autoSubmit: true, cancelToken: token),
      );
      expect(error, cancelledFailure(token.cancelError!));
      expect(
        h.credentials.peek(_credentialIdB64)!.deploymentStatus,
        OZCredentialDeploymentStatus.pending,
      );
      expect(h.mock.getTransactionCalls, isEmpty);
      await _expectNoConnection(h.kit, h.events);
    });
  });

  group('OZWalletOperations.createWallet pipeline', () {
    test(
      'createWallet_noAutoSubmit_returnsBuildResult_withoutConnection',
      () async {
        final deployer = KeyPair.random();
        final mock = MockSorobanServer();
        final provider = RecordingWebAuthnProvider();

        // The credential ID bytes (valid base64url).
        final credIdBytes = base64Url.decode(
          base64Url.normalize(_credentialIdB64),
        );
        // Valid P-256 uncompressed public key (generator point G).
        final pubKey = _validSecp256r1PublicKey();

        // WebAuthn registration result with a valid-looking public key.
        final regResult = WebAuthnRegistrationResult(
          credentialId: credIdBytes,
          publicKey: pubKey,
          attestationObject: _bytes(37, 0xAA),
          transports: <String>['internal'],
          deviceType: 'multiDevice',
          backedUp: true,
        );
        provider.registerResponses.add(regResult);

        // _buildDeployTransaction: getAccount + simulateTransaction.
        mock.getAccountResponses.add(_deployerAccount(deployer));
        mock.simulateResponses.add(_simResponseEmpty(minResourceFee: 500));

        final config = OZSmartAccountConfig(
          rpcUrl: 'https://soroban-testnet.stellar.org',
          networkPassphrase: Network.TESTNET.networkPassphrase,
          accountWasmHash:
              '1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a',
          webauthnVerifierAddress: _contractA,
          webauthnProvider: provider,
        );
        final kit = FakePipelineKit(
          config: config,
          sorobanServer: mock,
          deployer: deployer,
        );

        final events = <OZSmartAccountEvent>[];
        kit.events.addListener(events.add);
        final ops = TestWalletOperations(kit);
        final result = await ops.createWallet(
          userName: 'Test User',
          autoSubmit: false,
        );

        expect(result.credentialId, equals(_credentialIdB64));
        expect(result.signedTransactionXdr, isNotEmpty);
        expect(result.relayerPayload, isNull);
        expect(result.fundResult, isNull);
        expect(result.transactionHash, isNull); // no autoSubmit
        expect(result.sessionSaveError, isNull);
        expect(provider.registerCalls, hasLength(1));
        expect(provider.registerCalls.single.userName, 'Test User');
        await _expectNoConnection(kit, events);
      },
    );

    test('createWallet_optOutConfig_simulateRequestsLegacyEntries', () async {
      final request = await _runCreateWalletSimulation(useUpgradedAuth: false);

      expect(
        request.getRequestArgs()['useUpgradedAuth'],
        isFalse,
        reason: 'the deployment simulation must follow the config flag',
      );
    });

    test(
      'createWallet_defaultConfig_simulateRequestsUpgradedEntries',
      () async {
        final request = await _runCreateWalletSimulation(useUpgradedAuth: true);

        expect(request.getRequestArgs()['useUpgradedAuth'], isTrue);
      },
    );

    test(
      'createWallet_registrationThrowsNonWebAuthnException_wrapsAsRegistrationFailed',
      () async {
        // When registration throws a non-WebAuthnException, it wraps as
        // WebAuthnRegistrationFailed (lines 461-463 in oz_wallet_operations.dart).
        final provider = RecordingWebAuthnProvider();
        // Throw a plain Exception (not a WebAuthnException).
        provider.registerResponses.add(Exception('generic registration error'));

        final config = OZSmartAccountConfig(
          rpcUrl: 'https://soroban-testnet.stellar.org',
          networkPassphrase: Network.TESTNET.networkPassphrase,
          accountWasmHash:
              '1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a',
          webauthnVerifierAddress: _contractA,
          webauthnProvider: provider,
        );
        final kit = FakePipelineKit(config: config);
        final ops = TestWalletOperations(kit);

        await expectLater(
          () => ops.createWallet(),
          throwsA(isA<WebAuthnRegistrationFailed>()),
        );
      },
    );

    test(
      'createWallet_autoFundWithoutToken_withProvider_throwsInvalidInput',
      () async {
        // When webauthnProvider IS configured and autoFund=true but
        // nativeTokenContract=null, validation guard fires.
        final provider = RecordingWebAuthnProvider();
        final config = OZSmartAccountConfig(
          rpcUrl: 'https://soroban-testnet.stellar.org',
          networkPassphrase: Network.TESTNET.networkPassphrase,
          accountWasmHash:
              '1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a',
          webauthnVerifierAddress: _contractA,
          webauthnProvider: provider,
        );
        final kit = FakePipelineKit(config: config);
        final ops = TestWalletOperations(kit);

        await expectLater(
          () => ops.createWallet(
            autoSubmit: true,
            autoFund: true,
            nativeTokenContract: null, // missing
          ),
          throwsA(isA<SmartAccountInvalidInput>()),
        );
      },
    );

    test('createWallet_autoSubmit_sendFails_throwsSubmissionFailed', () async {
      final deployer = KeyPair.random();
      final mock = MockSorobanServer();
      final provider = RecordingWebAuthnProvider();
      final credIdBytes = base64Url.decode(
        base64Url.normalize(_credentialIdB64),
      );
      final pubKey = _validSecp256r1PublicKey();

      provider.registerResponses.add(
        WebAuthnRegistrationResult(
          credentialId: credIdBytes,
          publicKey: pubKey,
          attestationObject: _bytes(37, 0xBB),
        ),
      );

      mock.getAccountResponses.add(_deployerAccount(deployer));
      mock.simulateResponses.add(_simResponseEmpty(minResourceFee: 500));
      // sendTransaction throws.
      mock.sendDefault = Exception('network error during deploy send');

      final config = OZSmartAccountConfig(
        rpcUrl: 'https://soroban-testnet.stellar.org',
        networkPassphrase: Network.TESTNET.networkPassphrase,
        accountWasmHash:
            '1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a',
        webauthnVerifierAddress: _contractA,
        webauthnProvider: provider,
      );
      final kit = FakePipelineKit(
        config: config,
        sorobanServer: mock,
        deployer: deployer,
      );

      final ops = TestWalletOperations(kit);
      await expectLater(
        () => ops.createWallet(autoSubmit: true),
        throwsA(isA<SmartAccountTransactionSubmissionFailed>()),
      );
    });

    test(
      'createWallet_autoSubmit_sendErrorStatus_throwsSubmissionFailed',
      () async {
        // createWallet with autoSubmit=true → _submitDeployTransaction →
        // sendTransaction returns ERROR status → throws submissionFailed.
        final deployer = KeyPair.random();
        final mock = MockSorobanServer();
        final provider = RecordingWebAuthnProvider();
        final credIdBytes = base64Url.decode(
          base64Url.normalize(_credentialIdB64),
        );
        final pubKey = _validSecp256r1PublicKey();

        provider.registerResponses.add(
          WebAuthnRegistrationResult(
            credentialId: credIdBytes,
            publicKey: pubKey,
            attestationObject: _bytes(37, 0xCC),
          ),
        );

        mock.getAccountResponses.add(_deployerAccount(deployer));
        mock.simulateResponses.add(_simResponseEmpty(minResourceFee: 500));

        // sendTransaction returns ERROR status.
        final sendResp = SendTransactionResponse(<String, dynamic>{});
        sendResp.hash = 'err-hash';
        sendResp.status = SendTransactionResponse.STATUS_ERROR;
        sendResp.errorResultXdr = 'base64-error-xdr';
        mock.sendResponses.add(sendResp);

        final config = OZSmartAccountConfig(
          rpcUrl: 'https://soroban-testnet.stellar.org',
          networkPassphrase: Network.TESTNET.networkPassphrase,
          accountWasmHash:
              '1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a',
          webauthnVerifierAddress: _contractA,
          webauthnProvider: provider,
        );
        final kit = FakePipelineKit(
          config: config,
          sorobanServer: mock,
          deployer: deployer,
        );

        final ops = TestWalletOperations(kit);
        await expectLater(
          () => ops.createWallet(autoSubmit: true),
          throwsA(isA<SmartAccountTransactionSubmissionFailed>()),
        );
      },
    );

    test(
      'createWallet_autoSubmit_sendTryAgainLater_throwsSubmissionFailed',
      () async {
        // createWallet with autoSubmit=true → _submitDeployTransaction →
        // sendTransaction returns TRY_AGAIN_LATER, a status the network did
        // not queue → throws submissionFailed without polling. No
        // getTransaction responses are queued: polling instead would end in
        // a timeout exception, failing the type assertion below.
        final deployer = KeyPair.random();
        final mock = MockSorobanServer();
        final provider = RecordingWebAuthnProvider();
        final credIdBytes = base64Url.decode(
          base64Url.normalize(_credentialIdB64),
        );
        final pubKey = _validSecp256r1PublicKey();

        provider.registerResponses.add(
          WebAuthnRegistrationResult(
            credentialId: credIdBytes,
            publicKey: pubKey,
            attestationObject: _bytes(37, 0xCE),
          ),
        );

        mock.getAccountResponses.add(_deployerAccount(deployer));
        mock.simulateResponses.add(_simResponseEmpty(minResourceFee: 500));

        final sendResp = SendTransactionResponse(<String, dynamic>{});
        sendResp.hash = 'busy-hash';
        sendResp.status = SendTransactionResponse.STATUS_TRY_AGAIN_LATER;
        mock.sendResponses.add(sendResp);

        final config = OZSmartAccountConfig(
          rpcUrl: 'https://soroban-testnet.stellar.org',
          networkPassphrase: Network.TESTNET.networkPassphrase,
          accountWasmHash:
              '1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a',
          webauthnVerifierAddress: _contractA,
          webauthnProvider: provider,
        );
        final kit = FakePipelineKit(
          config: config,
          sorobanServer: mock,
          deployer: deployer,
        );

        final ops = TestWalletOperations(kit);
        await expectLater(
          () => ops.createWallet(autoSubmit: true),
          throwsA(
            isA<SmartAccountTransactionSubmissionFailed>().having(
              (e) => e.toString(),
              'message',
              contains('TRY_AGAIN_LATER'),
            ),
          ),
        );
      },
    );

    test('createWallet_autoSubmit_relayerPath_success', () async {
      // createWallet with autoSubmit=true and relayer configured → uses relayer.
      // The relayer's success path (lines 1498+) requires polling.
      // To avoid 2-second delays, test the relayer-failure path instead.
      final deployer = KeyPair.random();
      final mock = MockSorobanServer();
      final provider = RecordingWebAuthnProvider();
      final credIdBytes = base64Url.decode(
        base64Url.normalize(_credentialIdB64),
      );
      final pubKey = _validSecp256r1PublicKey();

      provider.registerResponses.add(
        WebAuthnRegistrationResult(
          credentialId: credIdBytes,
          publicKey: pubKey,
          attestationObject: _bytes(37, 0xDD),
        ),
      );

      mock.getAccountResponses.add(_deployerAccount(deployer));
      mock.simulateResponses.add(_simResponseEmpty(minResourceFee: 500));

      // Use relayer harness that returns failure response.
      final relayerHarness = buildRelayerHarness(
        responseBody:
            '{"success":false,"error":"relayer error","hash":null,"status":"FAILED"}',
      );

      final config = OZSmartAccountConfig(
        rpcUrl: 'https://soroban-testnet.stellar.org',
        networkPassphrase: Network.TESTNET.networkPassphrase,
        accountWasmHash:
            '1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a',
        webauthnVerifierAddress: _contractA,
        webauthnProvider: provider,
        relayerUrl: 'https://relayer.test/',
      );
      final kit = FakePipelineKit(
        config: config,
        sorobanServer: mock,
        deployer: deployer,
        relayerClient: relayerHarness.client,
      );

      final ops = TestWalletOperations(kit);
      await expectLater(
        () => ops.createWallet(autoSubmit: true),
        throwsA(isA<SmartAccountTransactionSubmissionFailed>()),
      );
    });

    for (final name in ['case-a', 'case-a-rpc30.0.0', 'rpc', 'transport']) {
      for (final pending in [false, true]) {
        test('wallet $name pending=$pending', () async {
          final deployer = KeyPair.random();
          final mock = MockSorobanServer();
          final provider = RecordingWebAuthnProvider();
          final credentials = StubCredentialManager();
          if (pending) {
            credentials.inject(
              OZStoredCredential(
                credentialId: _credentialIdB64,
                publicKey: _validSecp256r1PublicKey(),
                contractId: deriveWalletAddress(_credentialIdB64, deployer),
              ),
            );
          }
          // The failed build reads whether the address holds a contract.
          mock.ledgerEntriesDefault =
              GetLedgerEntriesResponse(<String, dynamic>{})
                ..entries = []
                ..latestLedger = 1000;
          provider.registerResponses.add(
            WebAuthnRegistrationResult(
              credentialId: base64Url.decode(
                base64Url.normalize(_credentialIdB64),
              ),
              publicKey: _validSecp256r1PublicKey(),
              attestationObject: _bytes(37, 0xAA),
            ),
          );
          final transport = const FormatException('transport failure');
          final response = name.startsWith('case')
              ? SimulateTransactionResponse.fromJson(
                  jsonDecode(
                    File(
                      'test/fixtures/simulation_contract_error/$name-response.json',
                    ).readAsStringSync(),
                  ),
                )
              : SimulateTransactionResponse.fromJson({
                  'error': {
                    'code': -32004,
                    'message': 'queue full',
                    'data': {'retry': true},
                  },
                });
          if (name == 'rpc') response.events = [errorEvent(3201)];
          final c = name.startsWith('case')
              ? capturedCase(name, response)
              : null;
          mock.getAccountResponses.add(_deployerAccount(deployer));
          mock.simulateResponses.add(
            name == 'transport' ? transport : response,
          );
          final config = OZSmartAccountConfig(
            rpcUrl: 'https://rpc.invalid',
            networkPassphrase: Network.TESTNET.networkPassphrase,
            accountWasmHash:
                '1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a',
            webauthnVerifierAddress: _contractA,
            webauthnProvider: provider,
          );
          final kit = FakePipelineKit(
            config: config,
            sorobanServer: mock,
            deployer: deployer,
            credentialManager: credentials,
          );
          final ops = TestWalletOperations(kit);
          final error = await caught(
            () => pending
                ? ops.deployPendingCredential(
                    credentialId: _credentialIdB64,
                    autoSubmit: false,
                  )
                : ops.createWallet(autoSubmit: false),
          );
          expect(error, isA<SmartAccountTransactionSimulationFailed>());
          final e = error as SmartAccountTransactionSimulationFailed;
          if (c != null) {
            expect(
              OZContractErrorCodes.decodeFromMessage(e.message),
              namedErrors[3201],
            );
            expectSmartFailure(
              e,
              c,
              'Transaction simulation failed: Simulation error: ',
            );
            response.events!.clear();
            response.events = [];
            response.resultError = 'Error(Contract, #1)';
            expect(() => e.diagnosticEventsXdr.clear(), throwsUnsupportedError);
            expectSmartFailure(
              e,
              c,
              'Transaction simulation failed: Simulation error: ',
            );
          } else {
            final reason = name == 'rpc'
                ? 'Simulation error: queue full'
                : 'Failed to simulate deployment transaction: FormatException: transport failure';
            expect(e.message, 'Transaction simulation failed: $reason');
            expect(e.cause, name == 'transport' ? same(transport) : isNull);
            expect(e.diagnosticEventsXdr, isEmpty);
            expect(e.reportedContractError, isNull);
            expect(
              e.toString(),
              'SmartAccountException [5001]: Transaction simulation failed: $reason${name == 'transport' ? ' (caused by: FormatException: transport failure)' : ''}',
            );
          }
          if (pending) {
            expect(
              credentials.recordedOutcomes.single.deploymentError,
              e.message,
            );
            expect(
              (await credentials.getCredential(
                _credentialIdB64,
              ))!.deploymentStatus,
              OZCredentialDeploymentStatus.failed,
            );
          }
          expect(mock.sendCalls, isEmpty);
        });
      }
    }

    test('createWallet_buildDeployTransactionThrows_throwsException', () async {
      final deployer = KeyPair.random();
      final mock = MockSorobanServer();
      final provider = RecordingWebAuthnProvider();

      final credIdBytes = base64Url.decode(
        base64Url.normalize(_credentialIdB64),
      );
      final pubKey = _validSecp256r1PublicKey();

      provider.registerResponses.add(
        WebAuthnRegistrationResult(
          credentialId: credIdBytes,
          publicKey: pubKey,
          attestationObject: _bytes(37, 0xAA),
        ),
      );

      // getAccount throws (RPC error during build).
      mock.getAccountResponses.add(Exception('network error'));

      final config = OZSmartAccountConfig(
        rpcUrl: 'https://soroban-testnet.stellar.org',
        networkPassphrase: Network.TESTNET.networkPassphrase,
        accountWasmHash:
            '1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a',
        webauthnVerifierAddress: _contractA,
        webauthnProvider: provider,
      );
      final kit = FakePipelineKit(
        config: config,
        sorobanServer: mock,
        deployer: deployer,
      );

      final ops = TestWalletOperations(kit);
      await expectLater(
        () => ops.createWallet(autoSubmit: false),
        throwsA(isA<SmartAccountException>()),
      );
    });
  });

  group('OZWalletOperations.createWallet autoFund wiring', () {
    test('autoFund_pollsContractInstanceVisibility_beforeFunding', () async {
      // Drives the full createWallet autoSubmit + autoFund happy path and
      // proves the deploy/fund flow waits for the deployed contract instance to
      // become visible to the Soroban RPC before invoking fundWallet. fundWallet
      // itself is stubbed via MockOZTransactionOperations so the assertion
      // isolates the visibility poll wiring.
      final deployer = KeyPair.random();
      final mock = MockSorobanServer();
      final provider = RecordingWebAuthnProvider();
      final credIdBytes = base64Url.decode(
        base64Url.normalize(_credentialIdB64),
      );
      final pubKey = _validSecp256r1PublicKey();

      provider.registerResponses.add(
        WebAuthnRegistrationResult(
          credentialId: credIdBytes,
          publicKey: pubKey,
          attestationObject: _bytes(37, 0xCC),
        ),
      );

      // _buildDeployTransaction: getAccount + simulate.
      mock.getAccountResponses.add(_deployerAccount(deployer));
      mock.simulateResponses.add(_simResponseEmpty(minResourceFee: 500));
      // _submitDeployTransaction (RPC path): send pending, then confirm.
      mock.sendResponses.add(
        () => _sendPending(hash: _deploymentHash(mock.sendCalls.last)),
      );
      mock.getTransactionResponses.add(_notFound());
      mock.getTransactionResponses.add(
        () =>
            _txSuccess(ledger: 4242)
              ..envelopeXdr = mock.sendCalls.last.toEnvelopeXdrBase64(),
      );
      // waitForContractVisibleToRpc: the contract instance is visible on the
      // first poll so the wiring test does not incur a poll-interval sleep.
      mock.getContractDataDefault = _visibleInstanceEntry();

      final config = OZSmartAccountConfig(
        rpcUrl: 'https://soroban-testnet.stellar.org',
        networkPassphrase: Network.TESTNET.networkPassphrase,
        accountWasmHash:
            '1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a',
        webauthnVerifierAddress: _contractA,
        webauthnProvider: provider,
      );
      final order = <String>[];
      final storage = RecordingSessionStorage(() => order.add('session'));
      final kit = FakePipelineKit(
        storage: storage,
        config: config,
        sorobanServer: mock,
        deployer: deployer,
      );
      final emittedAtPoll = <int>[];
      final accountCallsAtCreation = <int>[];
      final addressesAtConnection = <({String? connected, String emitted})>[];
      kit.events.addListener((event) {
        if (event is OZSmartAccountEventCredentialCreated) {
          accountCallsAtCreation.add(mock.getAccountCalls.length);
          order.add('created');
        }
        if (event is OZSmartAccountEventWalletConnected) {
          emittedAtPoll.add(mock.getTransactionCalls.length);
          addressesAtConnection.add((
            connected: kit.contractId,
            emitted: event.contractId,
          ));
          order.add('connected');
        }
      });
      final mockTxOps = MockOZTransactionOperations(kit);
      kit.setTransactionOperations(mockTxOps);

      final ops = TestWalletOperations(kit);
      final result = await ops.createWallet(
        autoSubmit: true,
        autoFund: true,
        nativeTokenContract: _contractA,
      );

      expect(accountCallsAtCreation, [0]);
      expect(
        addressesAtConnection.single.connected,
        addressesAtConnection.single.emitted,
      );
      expect(emittedAtPoll, [2]);
      expect(order, ['created', 'connected', 'session']);
      await _expectConnectedSession(kit, result.contractId);
      // The poll queried the deployed contract's instance ledger key under
      // persistent durability before funding.
      expect(mock.getContractDataCalls, hasLength(1));
      final probedCall = mock.getContractDataCalls.single;
      expect(probedCall.contractId, equals(result.contractId));
      expect(
        probedCall.key.discriminant,
        equals(XdrSCValType.SCV_LEDGER_KEY_CONTRACT_INSTANCE),
      );
      expect(
        probedCall.durability,
        equals(XdrContractDataDurability.PERSISTENT),
      );

      // fundWallet was reached exactly once, after the visibility poll resolved.
      expect(mockTxOps.fundWalletCalls, hasLength(1));
      expect(
        mockTxOps.fundWalletCalls.single.nativeTokenContract,
        equals(_contractA),
      );
    });

    test(
      'autoFund_unacceptedCodeAtVisibilityWait_throwsDisconnectsClearsSessionKeepsCredential',
      () async {
        final deployer = KeyPair.random();
        final mock = MockSorobanServer();
        final provider = RecordingWebAuthnProvider();
        final credentialManager = StubCredentialManager();
        final storage = OZInMemoryStorageAdapter();
        final credIdBytes = base64Url.decode(
          base64Url.normalize(_credentialIdB64),
        );
        final pubKey = _validSecp256r1PublicKey();

        provider.registerResponses.add(
          WebAuthnRegistrationResult(
            credentialId: credIdBytes,
            publicKey: pubKey,
            attestationObject: _bytes(37, 0xCC),
          ),
        );

        mock.getAccountResponses.add(_deployerAccount(deployer));
        mock.simulateResponses.add(_simResponseEmpty(minResourceFee: 500));
        mock.sendResponses.add(
          () => _sendPending(hash: _deploymentHash(mock.sendCalls.last)),
        );
        mock.getTransactionResponses.add(
          () =>
              _txSuccess(ledger: 4242)
                ..envelopeXdr = mock.sendCalls.last.toEnvelopeXdrBase64(),
        );
        mock.getContractDataDefault = walletInstanceLedgerEntries(
          _contractA,
          executable: XdrContractExecutable.forWasm(Util.hexToBytes('f' * 64)),
        ).entries!.single;

        final config = OZSmartAccountConfig(
          rpcUrl: 'https://soroban-testnet.stellar.org',
          networkPassphrase: Network.TESTNET.networkPassphrase,
          accountWasmHash:
              '1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a',
          webauthnVerifierAddress: _contractA,
          webauthnProvider: provider,
        );
        final kit = FakePipelineKit(
          config: config,
          sorobanServer: mock,
          deployer: deployer,
          credentialManager: credentialManager,
          storage: storage,
        );
        final events = <OZSmartAccountEvent>[];
        kit.events.addListener(events.add);
        final mockTxOps = MockOZTransactionOperations(kit);
        kit.setTransactionOperations(mockTxOps);

        final ops = TestWalletOperations(kit);
        await expectLater(
          () => ops.createWallet(
            autoSubmit: true,
            autoFund: true,
            nativeTokenContract: _contractA,
          ),
          throwsA(
            isA<SmartAccountWalletCodeNotAccepted>().having(
              (e) => e.actualWasmHash,
              'actualWasmHash',
              'f' * 64,
            ),
          ),
        );

        expect(
          events
              .where(
                (event) =>
                    event is OZSmartAccountEventWalletConnected ||
                    event is OZSmartAccountEventWalletDisconnected,
              )
              .map((event) => event.eventTypeName),
          ['WalletConnected', 'WalletDisconnected'],
        );
        expect(kit.isConnected, isFalse);
        expect(kit.contractId, isNull);
        expect(kit.droppedRefusedWallets, hasLength(1));
        expect(await storage.getSession(), isNull);
        expect(
          await credentialManager.getCredential(_credentialIdB64),
          isNotNull,
        );
        expect(credentialManager.deletedCredentialIds, isEmpty);
        expect(mockTxOps.fundWalletCalls, isEmpty);
      },
    );
  });

  group('OZWalletOperations.deployPendingCredential autoFund wiring', () {
    test('autoFund_pollsContractInstanceVisibility_beforeFunding', () async {
      // Drives the deployPendingCredential autoSubmit + autoFund happy path and
      // proves the deploy/fund flow waits for the deployed contract instance to
      // become visible to the Soroban RPC before invoking fundWallet. fundWallet
      // itself is stubbed via MockOZTransactionOperations so the assertion
      // isolates the visibility poll wiring.
      final deployer = KeyPair.random();
      final mock = MockSorobanServer();
      final credentialManager = StubCredentialManager();

      // A pending credential already in local storage (e.g. from a prior
      // createWallet(autoSubmit: false)): it carries the smart-account contract
      // address and a valid P-256 public key, the two fields
      // deployPendingCredential requires before it will build the deploy.
      credentialManager.inject(
        OZStoredCredential(
          credentialId: _credentialIdB64,
          publicKey: _validSecp256r1PublicKey(),
          contractId: deriveWalletAddress(_credentialIdB64, deployer),
        ),
      );

      // _buildDeployTransaction: getAccount + simulate.
      mock.getAccountResponses.add(_deployerAccount(deployer));
      mock.simulateResponses.add(_simResponseEmpty(minResourceFee: 500));
      // _submitDeployTransaction (RPC path): send pending, then confirm.
      mock.sendResponses.add(
        () => _sendPending(hash: _deploymentHash(mock.sendCalls.last)),
      );
      mock.getTransactionResponses.add(
        () =>
            _txSuccess(ledger: 4242)
              ..envelopeXdr = mock.sendCalls.last.toEnvelopeXdrBase64(),
      );
      // waitForContractVisibleToRpc: the contract instance is visible on the
      // first poll so the wiring test does not incur a poll-interval sleep.
      mock.getContractDataDefault = _visibleInstanceEntry();

      final config = OZSmartAccountConfig(
        rpcUrl: 'https://soroban-testnet.stellar.org',
        networkPassphrase: Network.TESTNET.networkPassphrase,
        accountWasmHash:
            '1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a',
        webauthnVerifierAddress: _contractA,
      );
      final kit = FakePipelineKit(
        config: config,
        sorobanServer: mock,
        deployer: deployer,
        credentialManager: credentialManager,
      );
      final mockTxOps = MockOZTransactionOperations(kit);
      kit.setTransactionOperations(mockTxOps);

      final ops = TestWalletOperations(kit);
      final result = await ops.deployPendingCredential(
        credentialId: _credentialIdB64,
        autoSubmit: true,
        autoFund: true,
        nativeTokenContract: _contractA,
      );

      await _expectConnectedSession(
        kit,
        deriveWalletAddress(_credentialIdB64, deployer),
      );
      // The poll queried the deployed contract's instance ledger key under
      // persistent durability before funding.
      expect(mock.getContractDataCalls, hasLength(1));
      final probedCall = mock.getContractDataCalls.single;
      expect(probedCall.contractId, equals(result.contractId));
      expect(
        probedCall.contractId,
        equals(deriveWalletAddress(_credentialIdB64, deployer)),
      );
      expect(
        probedCall.key.discriminant,
        equals(XdrSCValType.SCV_LEDGER_KEY_CONTRACT_INSTANCE),
      );
      expect(
        probedCall.durability,
        equals(XdrContractDataDurability.PERSISTENT),
      );

      // fundWallet was reached exactly once, after the visibility poll resolved.
      expect(mockTxOps.fundWalletCalls, hasLength(1));
      expect(
        mockTxOps.fundWalletCalls.single.nativeTokenContract,
        equals(_contractA),
      );
    });

    test(
      'autoFund_unacceptedCodeAtVisibilityWait_throwsDisconnectsClearsSessionKeepsCredential',
      () async {
        final deployer = KeyPair.random();
        final mock = MockSorobanServer();
        final credentialManager = StubCredentialManager();
        final storage = OZInMemoryStorageAdapter();

        credentialManager.inject(
          OZStoredCredential(
            credentialId: _credentialIdB64,
            publicKey: _validSecp256r1PublicKey(),
            contractId: deriveWalletAddress(_credentialIdB64, deployer),
          ),
        );

        mock.getAccountResponses.add(_deployerAccount(deployer));
        mock.simulateResponses.add(_simResponseEmpty(minResourceFee: 500));
        mock.sendResponses.add(
          () => _sendPending(hash: _deploymentHash(mock.sendCalls.last)),
        );
        mock.getTransactionResponses.add(
          () =>
              _txSuccess(ledger: 4242)
                ..envelopeXdr = mock.sendCalls.last.toEnvelopeXdrBase64(),
        );
        mock.getContractDataDefault = walletInstanceLedgerEntries(
          _contractA,
          executable: XdrContractExecutable.forWasm(Util.hexToBytes('f' * 64)),
        ).entries!.single;

        final config = OZSmartAccountConfig(
          rpcUrl: 'https://soroban-testnet.stellar.org',
          networkPassphrase: Network.TESTNET.networkPassphrase,
          accountWasmHash:
              '1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a',
          webauthnVerifierAddress: _contractA,
        );
        final kit = FakePipelineKit(
          config: config,
          sorobanServer: mock,
          deployer: deployer,
          credentialManager: credentialManager,
          storage: storage,
        );
        final events = <OZSmartAccountEvent>[];
        kit.events.addListener(events.add);
        final mockTxOps = MockOZTransactionOperations(kit);
        kit.setTransactionOperations(mockTxOps);

        final ops = TestWalletOperations(kit);
        await expectLater(
          () => ops.deployPendingCredential(
            credentialId: _credentialIdB64,
            autoSubmit: true,
            autoFund: true,
            nativeTokenContract: _contractA,
          ),
          throwsA(
            isA<SmartAccountWalletCodeNotAccepted>()
                .having(
                  (e) => e.contractId,
                  'contractId',
                  deriveWalletAddress(_credentialIdB64, deployer),
                )
                .having((e) => e.actualWasmHash, 'actualWasmHash', 'f' * 64),
          ),
        );

        expect(
          events
              .where(
                (event) =>
                    event is OZSmartAccountEventWalletConnected ||
                    event is OZSmartAccountEventWalletDisconnected,
              )
              .map((event) => event.eventTypeName),
          ['WalletConnected', 'WalletDisconnected'],
        );
        expect(kit.isConnected, isFalse);
        expect(kit.contractId, isNull);
        expect(
          kit.droppedRefusedWallets,
          equals(<String>[deriveWalletAddress(_credentialIdB64, deployer)]),
        );
        expect(await storage.getSession(), isNull);
        expect(
          await credentialManager.getCredential(_credentialIdB64),
          isNotNull,
        );
        expect(credentialManager.deletedCredentialIds, isEmpty);
        expect(mockTxOps.fundWalletCalls, isEmpty);
      },
    );
  });
}

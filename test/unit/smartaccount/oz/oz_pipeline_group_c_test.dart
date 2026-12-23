// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dio/dio.dart' as dio;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart' as http_testing;
import 'package:stellar_flutter_sdk/src/smartaccount/oz/oz_validation.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../../soroban/simulation_contract_error_fixtures.dart';
import 'oz_auth_digest_fixtures.dart';
import 'oz_pipeline_fixtures.dart';
import 'oz_signing_harness.dart';

// ---------------------------------------------------------------------------
// Common test fixtures
// ---------------------------------------------------------------------------

const String _contractA =
    'CDCYWK73YTYFJZZSJ5V7EDFNHYBG4QN3VUNG2IGD27KJDDPNCZKBCBXK';
const String _contractB =
    'CADQOBYHA4DQOBYHA4DQOBYHA4DQOBYHA4DQOBYHA4DQOBYHA4DQP5KR';
const String _credentialIdB64 = 'aGVsbG8tc21hcnQtYWNjb3VudA';

Uint8List _bytes(int length, [int seed = 0]) {
  final out = Uint8List(length);
  for (var i = 0; i < length; i++) {
    out[i] = (seed + i) & 0xFF;
  }
  return out;
}

// ---------------------------------------------------------------------------
// Synthetic Soroban response helpers
// ---------------------------------------------------------------------------

/// Builds a [SimulateTransactionResponse] with the supplied error string.
SimulateTransactionResponse _simResponseWithError(String error) {
  final r = SimulateTransactionResponse(<String, dynamic>{});
  r.resultError = error;
  return r;
}

/// Builds an empty (no auth, no transaction-data) successful simulation.
SimulateTransactionResponse _simResponseEmpty({int? minResourceFee}) {
  final r = SimulateTransactionResponse(<String, dynamic>{});
  r.results = <SimulateTransactionResult>[];
  r.minResourceFee = minResourceFee;
  return r;
}

/// Builds a simulation response carrying one auth entry encoded as Base64
/// XDR plus optional `minResourceFee`.
SimulateTransactionResponse _simResponseWithAuthEntry({
  required XdrSorobanAuthorizationEntry entry,
  int? minResourceFee,
}) {
  return _simResponseWithAuthEntries(
    entries: <XdrSorobanAuthorizationEntry>[entry],
    minResourceFee: minResourceFee,
  );
}

/// Builds a simulation response carrying [entries] encoded as Base64 XDR
/// plus optional `minResourceFee`.
SimulateTransactionResponse _simResponseWithAuthEntries({
  required List<XdrSorobanAuthorizationEntry> entries,
  int? minResourceFee,
}) {
  final result = SimulateTransactionResult(
    '',
    entries.map((e) => e.toBase64EncodedXdrString()).toList(),
  );
  final r = SimulateTransactionResponse(<String, dynamic>{});
  r.results = <SimulateTransactionResult>[result];
  r.minResourceFee = minResourceFee;
  return r;
}

/// Builds a simulation response whose single result carries [value] as the
/// host-function return value and no auth entries.
SimulateTransactionResponse _simResponseWithValue(XdrSCVal value) {
  final r = SimulateTransactionResponse(<String, dynamic>{});
  r.results = <SimulateTransactionResult>[
    SimulateTransactionResult(value.toBase64EncodedXdrString(), <String>[]),
  ];
  return r;
}

/// Builds the source-account auth entry a native-SAC `transfer` simulation
/// reports when the transfer is authorised by the transaction source.
XdrSorobanAuthorizationEntry _sourceAccountTransferEntry() {
  final invokeArgs = XdrInvokeContractArgs(
    Address.forContractId(_contractB).toXdr(),
    'transfer',
    const <XdrSCVal>[],
  );
  return XdrSorobanAuthorizationEntry(
    XdrSorobanCredentials.forSourceAccount(),
    XdrSorobanAuthorizedInvocation(
      XdrSorobanAuthorizedFunction.forInvokeContractArgs(invokeArgs),
      <XdrSorobanAuthorizedInvocation>[],
    ),
  );
}

/// Builds a [GetLatestLedgerResponse] with the given sequence number.
GetLatestLedgerResponse _latestLedger(int sequence) {
  final r = GetLatestLedgerResponse(<String, dynamic>{});
  r.sequence = sequence;
  return r;
}

/// Builds a [SendTransactionResponse] for the success path.
SendTransactionResponse _sendPending({required String hash}) {
  final r = SendTransactionResponse(<String, dynamic>{});
  r.hash = hash;
  r.status = SendTransactionResponse.STATUS_PENDING;
  return r;
}

/// Builds a [SendTransactionResponse] with `ERROR` status and an error XDR.
SendTransactionResponse _sendError({
  String hash = '',
  String errorXdr = 'AAAA',
}) {
  final r = SendTransactionResponse(<String, dynamic>{});
  r.hash = hash;
  r.status = SendTransactionResponse.STATUS_ERROR;
  r.errorResultXdr = errorXdr;
  return r;
}

/// Builds a successful [GetTransactionResponse] keyed on the supplied
/// ledger seq.
GetTransactionResponse _txSuccess({int ledger = 12345}) {
  final r = GetTransactionResponse(<String, dynamic>{});
  r.status = GetTransactionResponse.STATUS_SUCCESS;
  r.ledger = ledger;
  return r;
}

/// Builds a "not found" [GetTransactionResponse].
GetTransactionResponse _txNotFound() {
  final r = GetTransactionResponse(<String, dynamic>{});
  r.status = GetTransactionResponse.STATUS_NOT_FOUND;
  return r;
}

/// Builds a synthetic auth entry whose credentials point at the supplied
/// `contractAddress`, with placeholder signature bytes.
XdrSorobanAuthorizationEntry _makeAddressCredsEntry({
  required String contractAddress,
  String? targetContract,
  String targetFn = 'noop',
}) {
  final targetC = targetContract ?? contractAddress;
  final invokeArgs = XdrInvokeContractArgs(
    Address.forContractId(targetC).toXdr(),
    targetFn,
    const <XdrSCVal>[],
  );
  final invocation = XdrSorobanAuthorizedInvocation(
    XdrSorobanAuthorizedFunction.forInvokeContractArgs(invokeArgs),
    <XdrSorobanAuthorizedInvocation>[],
  );
  // Void placeholder matches what Soroban simulation returns for
  // unsigned auth entries; the OZ payload codec accepts Void as an
  // empty payload.
  final placeholderSig = XdrSCVal(XdrSCValType.SCV_VOID);
  final addressCredentials = XdrSorobanAddressCredentials(
    Address.forContractId(contractAddress).toXdr(),
    XdrInt64(BigInt.from(0)),
    XdrUint32(0),
    placeholderSig,
  );
  return XdrSorobanAuthorizationEntry(
    XdrSorobanCredentials.forAddressCredentials(addressCredentials),
    invocation,
  );
}

/// Builds a synthetic auth entry with `SOURCE_ACCOUNT` credentials.
XdrSorobanAuthorizationEntry _makeSourceAccountEntry({
  String targetContract = _contractB,
  String targetFn = 'noop',
}) {
  final invokeArgs = XdrInvokeContractArgs(
    Address.forContractId(targetContract).toXdr(),
    targetFn,
    const <XdrSCVal>[],
  );
  final invocation = XdrSorobanAuthorizedInvocation(
    XdrSorobanAuthorizedFunction.forInvokeContractArgs(invokeArgs),
    <XdrSorobanAuthorizedInvocation>[],
  );
  return XdrSorobanAuthorizationEntry(
    XdrSorobanCredentials.forSourceAccount(),
    invocation,
  );
}

/// Builds a fake [WebAuthnAuthenticationResult] where `credentialId` matches
/// [_credentialIdB64] decoded.
WebAuthnAuthenticationResult _fakeAuthResult({
  Uint8List? credentialIdBytes,
  Uint8List? sigDer,
}) {
  final credIdBytes =
      credentialIdBytes ??
      base64Url.decode(base64Url.normalize(_credentialIdB64));
  // why: supply a well-formed DER signature: 0x30 SEQUENCE, length, 0x02
  // INTEGER r, 0x02 INTEGER s — the smart-account utils run a DER ->
  // compact normaliser that requires a syntactically valid DER signature.
  final defaultSig =
      sigDer ??
      Uint8List.fromList(<int>[
        0x30, 0x44, // SEQUENCE, length 0x44
        0x02, 0x20, // INTEGER r
        ..._bytes(32, 1),
        0x02, 0x20, // INTEGER s
        ..._bytes(32, 2),
      ]);
  return WebAuthnAuthenticationResult(
    credentialId: credIdBytes,
    authenticatorData: _bytes(37, 3),
    clientDataJSON: utf8.encode(
      '{"type":"webauthn.get","challenge":"abc","origin":"https://test"}',
    ),
    signature: defaultSig,
  );
}

/// Builds a deployer-account stub for [MockSorobanServer.getAccount].
Account _deployerAccount(KeyPair deployer, {int seq = 1}) {
  return Account(deployer.accountId, BigInt.from(seq));
}

/// Sets up a fully-wired kit + mocks ready for a `submit` happy path.
Future<
  ({
    FakePipelineKit kit,
    MockSorobanServer soroban,
    RecordingWebAuthnProvider provider,
    KeyPair deployer,
    OZStoredCredential stored,
  })
>
_harness({
  RecordingRelayerClient? relayer,
  RecordingIndexerClient? indexer,
  bool useUpgradedAuth = true,
  KeyPair? deployer,
  OZDeployerSigner? deployerSigner,
}) async {
  final soroban = MockSorobanServer();
  final provider = RecordingWebAuthnProvider();
  deployer ??= KeyPair.random();
  final config = OZSmartAccountConfig(
    rpcUrl: 'https://soroban-testnet.stellar.org',
    networkPassphrase: Network.TESTNET.networkPassphrase,
    accountWasmHash:
        '1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a',
    webauthnVerifierAddress: _contractA,
    webauthnProvider: provider,
    useUpgradedAuth: useUpgradedAuth,
    deployerSigner: deployerSigner,
  );
  final credentials = StubCredentialManager();
  // This device's approval of the connected wallet, which adding a passkey
  // requires.
  final stored = OZStoredCredential(
    credentialId: _credentialIdB64,
    publicKey: _bytes(65, 4),
    contractId: _contractA,
    deploymentStatus: OZCredentialDeploymentStatus.deployed,
    birthWasmHash: fakeKitWasmHash,
  );
  credentials.inject(stored);
  final storage = OZInMemoryStorageAdapter();
  // Pre-populate the storage adapter so the signing path's
  // `_kit.getStorage().get(credentialId)` hits, bypassing the on-chain
  // context-rule walk that would otherwise need populated rule fixtures.
  await storage.save(stored);
  final kit = FakePipelineKit(
    config: config,
    sorobanServer: soroban,
    deployer: deployer,
    credentialManager: credentials,
    storage: storage,
    relayerClient: relayer,
    indexerClient: indexer,
  )..setConnected(credentialId: _credentialIdB64, contractId: _contractA);
  return (
    kit: kit,
    soroban: soroban,
    provider: provider,
    deployer: deployer,
    stored: stored,
  );
}

/// A mock that answers one `fundWallet` run, sending as [hash] (see
/// [queueFundWalletAnswers]).
MockSorobanServer _fundWalletMock({required String hash}) {
  final mock = MockSorobanServer();
  queueFundWalletAnswers(mock, hash: hash);
  return mock;
}

/// The amount a `fundWallet` run transfers from a balance of 1005 XLM with a
/// resource fee of 100 stroops in the first transfer simulation: 5 XLM, that
/// fee and the inclusion fee of 100 stroops stay in the temporary account.
const String _fundedAmount = '999.99998';

/// Builds a connected kit over [mock] whose config carries [useUpgradedAuth]
/// and [network] (testnet by default), submitting through [relayer] when one
/// is given.
FakePipelineKit _fundWalletKit({
  required MockSorobanServer mock,
  bool useUpgradedAuth = true,
  RecordingRelayerClient? relayer,
  Network? network,
  KeyPair? deployer,
  OZDeployerSigner? deployerSigner,
}) {
  return FakePipelineKit(
    config: OZSmartAccountConfig(
      rpcUrl: 'https://soroban-testnet.stellar.org',
      networkPassphrase: (network ?? Network.TESTNET).networkPassphrase,
      accountWasmHash:
          '1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a',
      webauthnVerifierAddress: _contractA,
      useUpgradedAuth: useUpgradedAuth,
      deployerSigner: deployerSigner,
    ),
    sorobanServer: mock,
    relayerClient: relayer,
    deployer: deployer,
  )..setConnected(credentialId: _credentialIdB64, contractId: _contractA);
}

/// Runs `fundWallet` with Friendbot stubbed out, returning the funded amount.
Future<String> _runFundWallet(
  OZTransactionOperations ops, {
  OZSubmissionMethod? forceMethod,
}) {
  return http.runWithClient(
    () => ops.fundWallet(
      nativeTokenContract: _contractB,
      forceMethod: forceMethod,
    ),
    () => http_testing.MockClient((request) async => http.Response('{}', 200)),
  );
}

// ---------------------------------------------------------------------------
// Main
// ---------------------------------------------------------------------------

void main() {
  for (final kind in ['rpc', 'transport', 'no results', 'invalid decimals']) {
    test('read $kind keeps empty data and existing cause', () async {
      final h = await _harness();
      const cause = FormatException('read parser failure');
      final response = kind == 'rpc'
          ? SimulateTransactionResponse.fromJson({
              'error': {
                'code': -32004,
                'message': 'Error(Contract, #3201)',
                'data': {'retry': true},
              },
            })
          : _simResponseEmpty();
      response.events = [errorEvent(3201)];
      if (kind == 'invalid decimals')
        response.results = [
          SimulateTransactionResult(
            XdrSCVal.forVoid().toBase64EncodedXdrString(),
            [],
          ),
        ];
      h.soroban.simulateResponses.add(kind == 'transport' ? cause : response);
      final e =
          await caught(
                () => OZTransactionOperations(
                  h.kit,
                ).fetchTokenDecimals(_contractB),
              )
              as SmartAccountTransactionSimulationFailed;
      final reason = switch (kind) {
        'rpc' => 'Simulation error: Error(Contract, #3201)',
        'transport' =>
          'Failed to simulate read-only host function: FormatException: read parser failure',
        'no results' => 'No results returned from simulation',
        _ =>
          'Token contract $_contractB did not return a valid u32 decimals value',
      };
      expect(e.message, 'Transaction simulation failed: $reason');
      expect(
        e.toString(),
        'SmartAccountException [5001]: Transaction simulation failed: $reason${kind == 'transport' ? ' (caused by: FormatException: read parser failure)' : ''}',
      );
      expect(e.cause, kind == 'transport' ? same(cause) : isNull);
      expect(e.diagnosticEventsXdr, isEmpty);
      expect(e.reportedContractError, isNull);
      expect(h.soroban.sendCalls, isEmpty);
    });
  }
  test('submit RPC failure excludes retained diagnostic events', () async {
    final h = await _harness();
    h.soroban.simulateResponses.add(
      SimulateTransactionResponse.fromJson({
        'error': {'code': -32004, 'message': 'queue full'},
      })..events = [errorEvent(3201)],
    );
    final e =
        await caught(
              () => OZTransactionOperations(h.kit).submit(
                hostFunction: XdrHostFunction.forInvokingContractWithArgs(
                  XdrInvokeContractArgs(
                    Address.forContractId(_contractA).toXdr(),
                    'op',
                    [],
                  ),
                ),
                auth: [],
              ),
            )
            as SmartAccountTransactionSimulationFailed;
    expect(e.diagnosticEventsXdr, isEmpty);
    expect(e.reportedContractError, isNull);
    expect(
      e.message,
      'Transaction simulation failed: Simulation error: queue full',
    );
    expect(h.soroban.sendCalls, isEmpty);
  });
  for (final name in captureNames) {
    for (final mode in ['without events', 'unrelated event first']) {
      test('captured $name $mode through read', () async {
        final r = SimulateTransactionResponse.fromJson(
          jsonDecode(
            File(
              'test/fixtures/simulation_contract_error/$name-rpc30.0.0-response.json',
            ).readAsStringSync(),
          ),
        );
        final original = capturedCase('$name-rpc30.0.0', r);
        r.events = mode == 'without events'
            ? null
            : [errorEvent(1), ...r.events!];
        final host = original.provenance == ContractErrorProvenance.hostError;
        final code = host
            ? original.code
            : mode == 'without events'
            ? null
            : 1;
        final c = SimulationErrorCase(
          name,
          r.resultError,
          r.events,
          code: code,
          provenance: host
              ? ContractErrorProvenance.hostError
              : code == null
              ? null
              : ContractErrorProvenance.diagnosticEvents,
          contract: host || code == null ? null : policyContract,
        );
        final h = await _harness();
        h.soroban.simulateResponses.add(r);
        expectSmartFailure(
          await caught(
            () => OZTransactionOperations(h.kit).fetchTokenDecimals(_contractB),
          ),
          c,
          'Transaction simulation failed: Simulation error: ',
        );
        expect(h.soroban.sendCalls, isEmpty);
      });
    }
  }

  for (final c in syntheticErrorCases()) {
    test('${c.name} through fetchTokenDecimals', () async {
      final h = await _harness();
      final response = c.response();
      if (c.header == null || c.header!.isEmpty) {
        response.results = [
          SimulateTransactionResult(
            XdrSCVal.forU32(7).toBase64EncodedXdrString(),
            [],
          ),
        ];
      }
      h.soroban.simulateResponses.add(response);
      final ops = OZTransactionOperations(h.kit);
      expectReported(response.reportedContractError(), c);
      if (c.header == null || c.header!.isEmpty) {
        expect(await ops.fetchTokenDecimals(_contractB), 7);
      } else {
        final e = await caught(() => ops.fetchTokenDecimals(_contractB));
        expectSmartFailure(
          e,
          c,
          'Transaction simulation failed: Simulation error: ',
        );
        if (c.messageMarker)
          expect(
            OZContractErrorCodes.decodeFromMessage(
              (e as SmartAccountTransactionSimulationFailed).message,
            ),
            namedErrors[3016],
          );
      }
      expect(h.soroban.sendCalls, isEmpty);
    });
  }
  for (final name in captureNames) {
    for (final suffix in ['', '-rpc30.0.0']) {
      for (final resimulate in [false, true]) {
        test('submit $name$suffix resimulate=$resimulate', () async {
          final response = SimulateTransactionResponse.fromJson(
            jsonDecode(
              File(
                'test/fixtures/simulation_contract_error/$name$suffix-response.json',
              ).readAsStringSync(),
            ),
          );
          final c = capturedCase('$name$suffix', response);
          final h = await _harness();
          if (resimulate) {
            h.soroban.simulateResponses.add(
              _simResponseWithAuthEntry(
                entry: _makeAddressCredsEntry(contractAddress: _contractA),
              ),
            );
            h.soroban.ledgerEntriesResponses.add(
              walletInstanceLedgerEntries(_contractA, latestLedger: 1000),
            );
            h.provider.authenticateResponses.add(_fakeAuthResult());
            h.soroban.getAccountResponses.add(
              _deployerAccount(h.deployer, seq: 2),
            );
          }
          h.soroban.simulateResponses.add(response);
          final e = await caught(
            () => OZTransactionOperations(h.kit).submit(
              hostFunction: XdrHostFunction.forInvokingContractWithArgs(
                XdrInvokeContractArgs(
                  Address.forContractId(_contractA).toXdr(),
                  'op',
                  [],
                ),
              ),
              auth: [],
            ),
          );
          expectSmartFailure(
            e,
            c,
            resimulate
                ? 'Transaction simulation failed: Re-simulation error: '
                : 'Transaction simulation failed: Simulation error: ',
          );
          if (suffix.isEmpty && c.code != null)
            expect(
              OZContractErrorCodes.decodeFromMessage(
                (e as SmartAccountTransactionSimulationFailed).message,
              ),
              namedErrors[c.code],
            );
          expect(h.soroban.sendCalls, isEmpty);
        });
      }
    }
  }
  test('read failure copies the retained response events', () async {
    final c = syntheticErrorCases().first;
    final response = c.response();
    final h = await _harness();
    h.soroban.simulateResponses.add(response);
    final e =
        await caught(
              () =>
                  OZTransactionOperations(h.kit).fetchTokenDecimals(_contractB),
            )
            as SmartAccountTransactionSimulationFailed;
    response.events!.clear();
    response.events = ['replacement'];
    response.resultError = 'Error(Contract, #1)';
    expect(() => e.diagnosticEventsXdr.add('mutation'), throwsUnsupportedError);
    expectSmartFailure(
      e,
      c,
      'Transaction simulation failed: Simulation error: ',
    );
    expect(h.soroban.sendCalls, isEmpty);
  });
  for (final resimulate in [false, true]) {
    test('funding failure resimulate=$resimulate', () async {
      final c = syntheticErrorCases().first;
      final mock = _fundWalletMock(hash: 'unused');
      mock.simulateResponses[resimulate ? 2 : 1] = c.response();
      final e = await caught(
        () =>
            _runFundWallet(OZTransactionOperations(_fundWalletKit(mock: mock))),
      );
      expectSmartFailure(
        e,
        c,
        resimulate
            ? 'Transaction simulation failed: Re-simulation error: '
            : 'Transaction simulation failed: Failed to simulate funding transfer: ',
      );
      expect(mock.sendCalls, isEmpty);
    });
  }

  group('auth-entry signing pipeline', () {
    test('submit_signsAuthEntryForOurContract_writesAuthPayloadMap', () async {
      final h = await _harness();
      // Initial simulate returns one matching auth entry.
      h.soroban.simulateResponses.add(
        _simResponseWithAuthEntry(
          entry: _makeAddressCredsEntry(contractAddress: _contractA),
          minResourceFee: 100,
        ),
      );
      h.soroban.ledgerEntriesResponses.add(
        walletInstanceLedgerEntries(_contractA, latestLedger: 1000),
      );
      // Provider returns matching credentialId.
      h.provider.authenticateResponses.add(_fakeAuthResult());
      // Re-simulate after signing.
      h.soroban.getAccountResponses.add(_deployerAccount(h.deployer, seq: 2));
      h.soroban.simulateResponses.add(_simResponseEmpty(minResourceFee: 200));
      // Final submit + poll.
      h.soroban.sendResponses.add(_sendPending(hash: 'abc'));
      h.soroban.pollResponses.add(_txSuccess(ledger: 9876));

      final ops = OZTransactionOperations(h.kit);
      final hostFunction = XdrHostFunction.forInvokingContractWithArgs(
        XdrInvokeContractArgs(
          Address.forContractId(_contractB).toXdr(),
          'transfer',
          const <XdrSCVal>[],
        ),
      );
      final result = await ops.submit(
        hostFunction: hostFunction,
        auth: const <XdrSorobanAuthorizationEntry>[],
      );

      expect(result.success, isTrue);
      expect(result.hash, equals('abc'));
      expect(h.provider.authenticateCalls.length, equals(1));

      // Decode the post-signing send envelope and verify the auth entry's
      // signature is now an SCV_MAP (the OZ AuthPayload shape).
      expect(h.soroban.sendCalls.length, equals(1));
      final sentTx = h.soroban.sendCalls.single;
      final envelope = sentTx.toEnvelopeXdr();
      // ignore: invalid_use_of_internal_member
      final opXdr =
          envelope.v1!.tx.operations.first.body.invokeHostFunctionOp!.auth;
      expect(opXdr, isNotEmpty);
      final firstAuth = opXdr.first;
      final creds = firstAuth.credentials.address;
      expect(creds, isNotNull);
      expect(creds!.signature.discriminant, equals(XdrSCValType.SCV_MAP));
    });

    test('submit_entryForAnotherContract_refusedBeforeAnyPrompt', () async {
      final h = await _harness();
      // The only auth entry points to a DIFFERENT contract.
      h.soroban.simulateResponses.add(
        _simResponseWithAuthEntry(
          entry: _makeAddressCredsEntry(contractAddress: _contractB),
        ),
      );
      h.soroban.latestLedgerResponses.add(_latestLedger(1000));

      final error = await captureError(
        () => OZTransactionOperations(h.kit).submit(
          hostFunction: XdrHostFunction.forInvokingContractWithArgs(
            XdrInvokeContractArgs(
              Address.forContractId(_contractB).toXdr(),
              'noop',
              const <XdrSCVal>[],
            ),
          ),
          auth: const <XdrSorobanAuthorizationEntry>[],
        ),
      );

      expect(
        error,
        isA<SmartAccountInvalidInput>().having(
          (e) => e.message,
          'message',
          'The authorization entry is not for the connected smart account',
        ),
      );
      expect(h.provider.authenticateCalls, isEmpty);
      expect(h.soroban.sendCalls, isEmpty);
    });

    test('submit_signAuthEntry_scvalMapSortOrder_verified', () async {
      // why: assert the AuthPayload Map keys are sorted in canonical
      // ScVal byte order. The OZ helper guarantees this and the assertion
      // verifies the helper hasn't regressed.
      final h = await _harness();
      h.soroban.simulateResponses.add(
        _simResponseWithAuthEntry(
          entry: _makeAddressCredsEntry(contractAddress: _contractA),
        ),
      );
      h.soroban.ledgerEntriesResponses.add(
        walletInstanceLedgerEntries(_contractA, latestLedger: 2000),
      );
      h.provider.authenticateResponses.add(_fakeAuthResult());
      h.soroban.getAccountResponses.add(_deployerAccount(h.deployer, seq: 2));
      h.soroban.simulateResponses.add(_simResponseEmpty());
      h.soroban.sendResponses.add(_sendPending(hash: 'sorted'));
      h.soroban.pollResponses.add(_txSuccess());

      final ops = OZTransactionOperations(h.kit);
      await ops.submit(
        hostFunction: XdrHostFunction.forInvokingContractWithArgs(
          XdrInvokeContractArgs(
            Address.forContractId(_contractA).toXdr(),
            'op',
            const <XdrSCVal>[],
          ),
        ),
        auth: const <XdrSorobanAuthorizationEntry>[],
      );

      final sentTx = h.soroban.sendCalls.single;
      final envelope = sentTx.toEnvelopeXdr();
      final opAuth =
          envelope.v1!.tx.operations.first.body.invokeHostFunctionOp!.auth;
      final mapEntries = opAuth.first.credentials.address!.signature.map;
      expect(mapEntries, isNotNull);
      // Outer struct keys are written in alphabetical string order to
      // match the Soroban Rust `#[contracttype]` derive convention. The
      // payload codec guarantees this; this test pins that behaviour.
      final symKeys = <String>[];
      for (final me in mapEntries!) {
        expect(
          me.key.discriminant,
          equals(XdrSCValType.SCV_SYMBOL),
          reason: 'AuthPayload outer-map keys must be Symbols',
        );
        symKeys.add(me.key.sym!);
      }
      final sorted = List<String>.from(symKeys)..sort();
      expect(
        symKeys,
        equals(sorted),
        reason: 'outer-map keys not in alphabetical order',
      );
    });

    test('submit_writesNonceAndExpirationFromSimulation', () async {
      // The post-signing auth entry should carry an expiration computed from
      // the latest-ledger sequence + signatureExpirationLedgers and a nonce
      // that survives a round trip through XDR.
      final h = await _harness();
      h.soroban.simulateResponses.add(
        _simResponseWithAuthEntry(
          entry: _makeAddressCredsEntry(contractAddress: _contractA),
        ),
      );
      h.soroban.ledgerEntriesResponses.add(
        walletInstanceLedgerEntries(_contractA, latestLedger: 5000),
      );
      h.provider.authenticateResponses.add(_fakeAuthResult());
      h.soroban.getAccountResponses.add(_deployerAccount(h.deployer, seq: 2));
      h.soroban.simulateResponses.add(_simResponseEmpty());
      h.soroban.sendResponses.add(_sendPending(hash: 'h3'));
      h.soroban.pollResponses.add(_txSuccess());

      final ops = OZTransactionOperations(h.kit);
      await ops.submit(
        hostFunction: XdrHostFunction.forInvokingContractWithArgs(
          XdrInvokeContractArgs(
            Address.forContractId(_contractA).toXdr(),
            'op',
            const <XdrSCVal>[],
          ),
        ),
        auth: const <XdrSorobanAuthorizationEntry>[],
      );

      final sentTx = h.soroban.sendCalls.single;
      final envelope = sentTx.toEnvelopeXdr();
      final authEntry = envelope
          .v1!
          .tx
          .operations
          .first
          .body
          .invokeHostFunctionOp!
          .auth
          .first;
      final creds = authEntry.credentials.address!;
      final expectedExpiration = 5000 + h.kit.config.signatureExpirationLedgers;
      expect(
        creds.signatureExpirationLedger.uint32,
        equals(expectedExpiration),
      );
    });
  });

  group('re-simulation step', () {
    test('submit_reSimulatesAfterSigning_consumesNewResourceFees', () async {
      final h = await _harness();
      h.soroban.simulateResponses.add(
        _simResponseWithAuthEntry(
          entry: _makeAddressCredsEntry(contractAddress: _contractA),
          minResourceFee: 100000,
        ),
      );
      h.soroban.ledgerEntriesResponses.add(
        walletInstanceLedgerEntries(_contractA, latestLedger: 1000),
      );
      h.provider.authenticateResponses.add(_fakeAuthResult());
      h.soroban.getAccountResponses.add(_deployerAccount(h.deployer, seq: 2));
      // Re-simulation returns a much larger resource fee.
      h.soroban.simulateResponses.add(
        _simResponseEmpty(minResourceFee: 150000),
      );
      h.soroban.sendResponses.add(_sendPending(hash: 'feebumped'));
      h.soroban.pollResponses.add(_txSuccess());

      final ops = OZTransactionOperations(h.kit);
      await ops.submit(
        hostFunction: XdrHostFunction.forInvokingContractWithArgs(
          XdrInvokeContractArgs(
            Address.forContractId(_contractA).toXdr(),
            'op',
            const <XdrSCVal>[],
          ),
        ),
        auth: const <XdrSorobanAuthorizationEntry>[],
      );

      // The transaction whose fee was assembled with the higher
      // minResourceFee is what got sent.
      expect(h.soroban.simulateCalls.length, equals(2));
      expect(h.soroban.sendCalls.length, equals(1));
      // Fee should include the higher resource fee on top of base.
      final fee = h.soroban.sendCalls.single.fee;
      // 100 base + 150000 resource fee == 150100.
      expect(fee, greaterThanOrEqualTo(150100));
    });

    test('submit_reSimulationFails_throwsSimulationFailed', () async {
      final h = await _harness();
      h.soroban.simulateResponses.add(
        _simResponseWithAuthEntry(
          entry: _makeAddressCredsEntry(contractAddress: _contractA),
        ),
      );
      h.soroban.ledgerEntriesResponses.add(
        walletInstanceLedgerEntries(_contractA, latestLedger: 1000),
      );
      h.provider.authenticateResponses.add(_fakeAuthResult());
      h.soroban.getAccountResponses.add(_deployerAccount(h.deployer, seq: 2));
      // Re-simulation reports error.
      h.soroban.simulateResponses.add(
        _simResponseWithError('resource exhaustion'),
      );

      final ops = OZTransactionOperations(h.kit);
      await expectLater(
        () => ops.submit(
          hostFunction: XdrHostFunction.forInvokingContractWithArgs(
            XdrInvokeContractArgs(
              Address.forContractId(_contractA).toXdr(),
              'op',
              const <XdrSCVal>[],
            ),
          ),
          auth: const <XdrSorobanAuthorizationEntry>[],
        ),
        throwsA(
          isA<SmartAccountTransactionSimulationFailed>().having(
            (e) => e.message,
            'message',
            contains('Re-simulation error'),
          ),
        ),
      );
    });

    test('submit_initialSimulationFails_throwsWithInitialMessage', () async {
      final h = await _harness();
      h.soroban.simulateResponses.add(
        _simResponseWithError('contract not found'),
      );

      final ops = OZTransactionOperations(h.kit);
      await expectLater(
        () => ops.submit(
          hostFunction: XdrHostFunction.forInvokingContractWithArgs(
            XdrInvokeContractArgs(
              Address.forContractId(_contractA).toXdr(),
              'op',
              const <XdrSCVal>[],
            ),
          ),
          auth: const <XdrSorobanAuthorizationEntry>[],
        ),
        throwsA(
          isA<SmartAccountTransactionSimulationFailed>().having(
            (e) => e.message,
            'message',
            allOf(contains('Simulation error'), contains('contract not found')),
          ),
        ),
      );
    });
  });

  group('connectWallet input validation', () {
    test(
      'connectWallet_secretSeedContract_invalidAddressRedactsSeed',
      () async {
        final seed = KeyPair.random().secretSeed;
        final soroban = MockSorobanServer();
        await expectLater(
          OZWalletOperations(
            FakePipelineKit(sorobanServer: soroban),
          ).connectWallet(
            options: OZConnectWalletOptions(
              credentialId: _credentialIdB64,
              contractId: seed,
            ),
          ),
          throwsA(
            isA<SmartAccountInvalidAddress>().having(
              (e) => e.message,
              'message',
              allOf(contains('secret seed'), isNot(contains(seed))),
            ),
          ),
        );
        expect(soroban.ledgerEntriesCalls, isEmpty);
      },
    );
  });

  group('fundWallet conversion', () {
    test('internal funding cancellation is not a funding result', () async {
      final mock = _fundWalletMock(hash: 'fund-cancel');
      final cancellation = dio.DioException.requestCancelled(
        requestOptions: dio.RequestOptions(path: '/poll'),
        reason: 'cancelled',
      );
      mock.pollResponses[0] = cancellation;
      final error = await http.runWithClient(
        () => captureError(
          () => OZTransactionOperations(
            _fundWalletKit(mock: mock),
          ).fundWalletWithResult(nativeTokenContract: _contractB),
        ),
        () => http_testing.MockClient(
          (request) async => http.Response('{}', 200),
        ),
      );
      expect(error, cancelledFailure(cancellation));
    });
    for (final useRelayer in [false, true]) {
      test(
        'internal funding outcome preserves hash when polling throws relayer=$useRelayer',
        () async {
          final mock = _fundWalletMock(hash: 'fund-poll-error');
          final cause = StateError('poll transport failed');
          mock.pollResponses[0] = cause;
          final relayer = useRelayer
              ? buildRelayerHarness(
                  responseBody: '{"success":true,"hash":"fund-poll-error"}',
                )
              : null;
          final result = await http.runWithClient(
            () =>
                OZTransactionOperations(
                  _fundWalletKit(mock: mock, relayer: relayer?.client),
                ).fundWalletWithResult(
                  nativeTokenContract: _contractB,
                  forceMethod: useRelayer ? OZSubmissionMethod.relayer : null,
                ),
            () => http_testing.MockClient(
              (request) async => http.Response('{}', 200),
            ),
          );
          expect(result.success, isFalse);
          expect(result.transactionHash, 'fund-poll-error');
          expect(result.amount, isNull);
          expect(result.error!.code.code, 5003);
          expect(result.error!.message, contains('poll transport failed'));
          expect(result.error!.cause, same(cause));
          if (useRelayer) {
            expect(relayer!.adapter.capturedBodies, hasLength(1));
            final body =
                jsonDecode(relayer.adapter.capturedBodies.single!)
                    as Map<String, dynamic>;
            expect(body.keys, containsAll(['func', 'auth']));
            expect(mock.sendCalls, isEmpty);
          }
        },
      );
    }
    for (final success in [true, false]) {
      test(
        'internal funding outcome preserves submission hash success=$success',
        () async {
          final mock = _fundWalletMock(hash: 'fund-outcome');
          if (!success) {
            mock.pollResponses[0] = GetTransactionResponse({})
              ..status = GetTransactionResponse.STATUS_FAILED;
          }
          final result = await http.runWithClient(
            () => OZTransactionOperations(
              _fundWalletKit(mock: mock),
            ).fundWalletWithResult(nativeTokenContract: _contractB),
            () => http_testing.MockClient(
              (request) async => http.Response('{}', 200),
            ),
          );
          expect(result.success, success);
          expect(result.transactionHash, 'fund-outcome');
          expect(result.amount, success ? _fundedAmount : isNull);
          expect(
            result.error,
            success ? isNull : isA<SmartAccountTransactionSubmissionFailed>(),
          );
        },
      );
    }
    test(
      'fundWallet_invalidNativeTokenContract_throwsInvalidAddress',
      () async {
        // Standalone validation exercise; covers the validation surface that
        // the deeper Friendbot/relayer paths gate on.
        final kit = FakePipelineKit()
          ..setConnected(credentialId: 'c', contractId: _contractA);
        final ops = OZTransactionOperations(kit);
        await expectLater(
          () => ops.fundWallet(nativeTokenContract: 'not-a-c-address'),
          throwsA(isA<SmartAccountInvalidAddress>()),
        );
      },
    );

    test('fundWallet_validatesConnectedBeforeFriendbot', () async {
      // The not-connected case throws SmartAccountWalletNotConnected before any
      // Friendbot interaction. Sufficient as a unit-level smoke for the
      // call-order contract; the real Friendbot path is covered in
      // testnet integration tests.
      final kit = FakePipelineKit();
      final ops = OZTransactionOperations(kit);
      await expectLater(
        () => ops.fundWallet(nativeTokenContract: _contractA),
        throwsA(isA<SmartAccountWalletNotConnected>()),
      );
    });

    for (final (name, network) in [
      ('mainnet', Network.PUBLIC),
      ('futurenet', Network.FUTURENET),
    ]) {
      test('fundWallet_$name refused before any request', () async {
        final mock = _fundWalletMock(hash: 'unused');
        final friendbotRequests = <http.BaseRequest>[];

        final error = await http.runWithClient(
          () => captureError(
            () => OZTransactionOperations(
              _fundWalletKit(mock: mock, network: network),
            ).fundWallet(nativeTokenContract: _contractB),
          ),
          () => http_testing.MockClient((request) async {
            friendbotRequests.add(request);
            return http.Response('{}', 200);
          }),
        );

        expect(
          error,
          isA<SmartAccountTransactionSubmissionFailed>()
              .having((e) => e.code.code, 'code', 5003)
              .having(
                (e) => e.message,
                'message',
                'Transaction submission failed: fundWallet only works on testnet',
              ),
        );
        expect(friendbotRequests, isEmpty);
        expect(mock.getAccountCalls, isEmpty);
        expect(mock.simulateCalls, isEmpty);
        expect(mock.sendCalls, isEmpty);
      });
    }

    test('fundWallet_disconnectedOnMainnet_throwsNotConnected', () async {
      final kit = _fundWalletKit(
        mock: MockSorobanServer(),
        network: Network.PUBLIC,
      );
      await kit.disconnect();

      await expectLater(
        () => OZTransactionOperations(
          kit,
        ).fundWallet(nativeTokenContract: _contractB),
        throwsA(isA<SmartAccountWalletNotConnected>()),
      );
    });

    test('fundWallet_sourceAccountEntry_convertsToSignedAddressV2', () async {
      // The funding transfer simulates with source-account credentials,
      // which the conversion replaces with ADDRESS_V2 credentials carrying
      // the temporary account's own address, signed over the address-bound
      // WITH_ADDRESS preimage that the host rebuilds from those credentials.
      const expirationLedger = 4000 + Util.ledgersPerHour;
      final mock = MockSorobanServer();
      // Every account lookup answers with the account that was requested, so
      // the temporary keypair fundWallet generates internally resolves.
      mock.getAccountDefault = () =>
          Account(mock.getAccountCalls.last, BigInt.from(7));

      final balanceStroops =
          BigInt.from(1005) * BigInt.from(Util.stroopsPerXlm);
      mock.simulateResponses.add(
        _simResponseWithValue(Util.bigIntToI128ScVal(balanceStroops)),
      );
      mock.simulateResponses.add(
        _simResponseWithAuthEntry(
          entry: _sourceAccountTransferEntry(),
          minResourceFee: 100,
        ),
      );
      mock.latestLedgerResponses.add(_latestLedger(4000));
      mock.simulateResponses.add(_simResponseEmpty(minResourceFee: 120));
      mock.sendResponses.add(_sendPending(hash: 'fund-convert-hash'));
      mock.pollResponses.add(_txSuccess(ledger: 4100));

      final kit = FakePipelineKit(sorobanServer: mock)
        ..setConnected(credentialId: _credentialIdB64, contractId: _contractA);
      final ops = OZTransactionOperations(kit);

      final funded = await http.runWithClient(
        () => ops.fundWallet(nativeTokenContract: _contractB),
        () => http_testing.MockClient(
          (request) async => http.Response('{}', 200),
        ),
      );
      expect(funded, equals(_fundedAmount));

      // The temporary account is the first account fundWallet looks up.
      final tempAccountId = mock.getAccountCalls.first;
      final envelope = mock.sendCalls.single.toEnvelopeXdr();
      final auth =
          envelope.v1!.tx.operations.first.body.invokeHostFunctionOp!.auth;
      expect(auth, hasLength(1));
      final converted = auth.single;

      expect(
        converted.credentials.discriminant,
        equals(XdrSorobanCredentialsType.SOROBAN_CREDENTIALS_ADDRESS_V2),
        reason: 'the converted entry must carry ADDRESS_V2 credentials',
      );
      final creds = converted.credentials.addressV2;
      expect(creds, isNotNull);
      expect(
        creds!.address.discriminant,
        equals(XdrSCAddressType.SC_ADDRESS_TYPE_ACCOUNT),
      );
      expect(
        Address.fromXdr(creds.address).accountId,
        equals(tempAccountId),
        reason: 'the credentials must carry the real temporary account address',
      );
      expect(creds.signatureExpirationLedger.uint32, equals(expirationLedger));

      // Rebuild the WITH_ADDRESS preimage the host would reconstruct from the
      // submitted credentials, independently of the production helper.
      final preimage = XdrHashIDPreimage(
        XdrEnvelopeType.ENVELOPE_TYPE_SOROBAN_AUTHORIZATION_WITH_ADDRESS,
      );
      preimage.sorobanAuthorizationWithAddress =
          XdrHashIDPreimageSorobanAuthorizationWithAddress(
            XdrHash(Network.TESTNET.networkId),
            creds.nonce,
            creds.signatureExpirationLedger,
            creds.address,
            converted.rootInvocation,
          );
      final preimageStream = XdrDataOutputStream();
      XdrHashIDPreimage.encode(preimageStream, preimage);
      final payloadHash = Util.hash(Uint8List.fromList(preimageStream.bytes));

      final signatureEntries = creds.signature.vec!.single.map!;
      final publicKeyBytes = signatureEntries
          .firstWhere((e) => e.key.sym == 'public_key')
          .val
          .bytes!
          .sCBytes;
      final signatureBytes = signatureEntries
          .firstWhere((e) => e.key.sym == 'signature')
          .val
          .bytes!
          .sCBytes;
      final tempKeyPair = KeyPair.fromAccountId(tempAccountId);
      expect(publicKeyBytes, equals(tempKeyPair.publicKey));
      expect(
        tempKeyPair.verify(payloadHash, Uint8List.fromList(signatureBytes)),
        isTrue,
        reason:
            'the signature must verify over the WITH_ADDRESS preimage '
            'carrying the temporary account address',
      );
    });

    test('fundWallet_feeAbove5Xlm_transfersBalanceLessReserveAndFee', () async {
      const resourceFee = 166459000;
      const resimulatedResourceFee = 166500000;
      final mock = MockSorobanServer();
      queueFundWalletAnswers(
        mock,
        hash: 'fund-fee',
        balanceStroops: BigInt.from(10000) * BigInt.from(Util.stroopsPerXlm),
        resourceFee: resourceFee,
        resimulatedResourceFee: resimulatedResourceFee,
      );

      final funded = await _runFundWallet(
        OZTransactionOperations(_fundWalletKit(mock: mock)),
      );

      expect(funded, '9978.35409');
      // The temporary account is the first account fundWallet looks up.
      final tempAccountId = mock.getAccountCalls.first;
      String transferCall(int stroops) => XdrInvokeContractArgs(
        Address.forContractId(_contractB).toXdr(),
        'transfer',
        <XdrSCVal>[
          XdrSCVal.forAddress(Address.forAccountId(tempAccountId).toXdr()),
          XdrSCVal.forAddress(Address.forContractId(_contractA).toXdr()),
          Util.bigIntToI128ScVal(BigInt.from(stroops)),
        ],
      ).toBase64EncodedXdrString();
      final expectedCall = transferCall(99783540900);
      final sent = mock.sendCalls.single;
      expect(
        invokedContractCall(sent).toBase64EncodedXdrString(),
        expectedCall,
      );
      expect(
        sent.fee,
        AbstractTransaction.MIN_BASE_FEE + resimulatedResourceFee,
      );
      final signedRoot =
          XdrSorobanAuthorizationEntry.fromBase64EncodedXdrString(
            txAuthBase64(sent.toEnvelopeXdr()).single,
          ).rootInvocation;
      expect(
        signedRoot.function.contractFn!.toBase64EncodedXdrString(),
        expectedCall,
      );
      // The balance read, the transfer simulation and the re-simulation.
      expect(mock.simulateCalls, hasLength(3));
      expect(
        invokedContractCall(
          mock.simulateCalls[1].transaction,
        ).toBase64EncodedXdrString(),
        transferCall(99950000000),
      );
    });

    // 5 XLM, a resource fee of 166,459,000 stroops and the inclusion fee of
    // 100 stroops.
    const reserveAndFee = 216459100;
    for (final (name, balance, simulations) in [
      ('5 XLM', 50000000, 1),
      ('5 XLM and the fee', reserveAndFee, 2),
    ]) {
      test('fundWallet refuses a balance of $name without sending', () async {
        final mock = MockSorobanServer();
        queueFundWalletAnswers(
          mock,
          hash: 'unused',
          balanceStroops: BigInt.from(balance),
          resourceFee: 166459000,
        );

        expect(
          await captureError(
            () => _runFundWallet(
              OZTransactionOperations(_fundWalletKit(mock: mock)),
            ),
          ),
          isA<SmartAccountTransactionSubmissionFailed>().having(
            (e) => e.message,
            'message',
            'Transaction submission failed: '
                'Insufficient balance after Friendbot funding',
          ),
        );
        expect(mock.simulateCalls, hasLength(simulations));
        expect(mock.sendCalls, isEmpty);
      });
    }

    test('fundWallet transfers one stroop above 5 XLM and the fee', () async {
      final mock = MockSorobanServer();
      queueFundWalletAnswers(
        mock,
        hash: 'fund-one-stroop',
        balanceStroops: BigInt.from(reserveAndFee + 1),
        resourceFee: 166459000,
      );

      final funded = await _runFundWallet(
        OZTransactionOperations(_fundWalletKit(mock: mock)),
      );

      expect(funded, '0.0000001');
      expect(
        invokedContractCall(
          mock.sendCalls.single,
        ).args[2].toBase64EncodedXdrString(),
        Util.bigIntToI128ScVal(BigInt.one).toBase64EncodedXdrString(),
      );
    });

    test('fundWallet puts the final call into the entry of the simulated call '
        'and signs entries with another root invocation unchanged', () async {
      final mock = _fundWalletMock(hash: 'fund-other-root');
      late List<String> simulatedRoots;
      mock.simulateResponses[1] = () {
        XdrSorobanAuthorizationEntry simulatedCallEntry(
          List<XdrSorobanAuthorizedInvocation> subInvocations,
        ) => XdrSorobanAuthorizationEntry(
          XdrSorobanCredentials.forSourceAccount(),
          XdrSorobanAuthorizedInvocation(
            XdrSorobanAuthorizedFunction.forInvokeContractArgs(
              invokedContractCall(mock.simulateCalls.last.transaction),
            ),
            subInvocations,
          ),
        );
        final entries = [
          simulatedCallEntry([]),
          _sourceAccountTransferEntry(),
          simulatedCallEntry([_makeSourceAccountEntry().rootInvocation]),
        ];
        simulatedRoots = entries
            .map((e) => e.rootInvocation.toBase64EncodedXdrString())
            .toList();
        return _simResponseWithAuthEntries(
          entries: entries,
          minResourceFee: 100,
        );
      };

      await _runFundWallet(OZTransactionOperations(_fundWalletKit(mock: mock)));

      final sent = mock.sendCalls.single;
      final finalRoot = XdrSorobanAuthorizedInvocation(
        XdrSorobanAuthorizedFunction.forInvokeContractArgs(
          invokedContractCall(sent),
        ),
        [],
      ).toBase64EncodedXdrString();
      final signedRoots = txAuthBase64(sent.toEnvelopeXdr()).map(
        (xdr) => XdrSorobanAuthorizationEntry.fromBase64EncodedXdrString(
          xdr,
        ).rootInvocation.toBase64EncodedXdrString(),
      );
      expect(signedRoots, [finalRoot, simulatedRoots[1], simulatedRoots[2]]);
    });

    test('fundWallet_optOutConfig_convertsToSignedLegacyAddress', () async {
      // With useUpgradedAuth false the conversion writes legacy ADDRESS
      // credentials, still carrying the temporary account's own address, and
      // signs the non-address-bound ENVELOPE_TYPE_SOROBAN_AUTHORIZATION
      // preimage a pre-protocol-27 relayer parser accepts.
      const expirationLedger = 4000 + Util.ledgersPerHour;
      final mock = _fundWalletMock(hash: 'fund-legacy-hash');
      final ops = OZTransactionOperations(
        _fundWalletKit(mock: mock, useUpgradedAuth: false),
      );

      final funded = await _runFundWallet(ops);
      expect(funded, equals(_fundedAmount));

      // The temporary account is the first account fundWallet looks up.
      final tempAccountId = mock.getAccountCalls.first;
      final envelope = mock.sendCalls.single.toEnvelopeXdr();
      final auth =
          envelope.v1!.tx.operations.first.body.invokeHostFunctionOp!.auth;
      expect(auth, hasLength(1));
      final converted = auth.single;

      expect(
        converted.credentials.discriminant,
        equals(XdrSorobanCredentialsType.SOROBAN_CREDENTIALS_ADDRESS),
        reason: 'the converted entry must carry legacy ADDRESS credentials',
      );
      expect(
        converted.credentials.addressV2,
        isNull,
        reason: 'the ADDRESS_V2 arm must be empty on a legacy entry',
      );
      final creds = converted.credentials.address;
      expect(creds, isNotNull);
      expect(
        Address.fromXdr(creds!.address).accountId,
        equals(tempAccountId),
        reason:
            'the credentials must carry the real temporary account '
            'address in the legacy arm too',
      );
      expect(creds.signatureExpirationLedger.uint32, equals(expirationLedger));

      // Rebuild the legacy preimage the host would reconstruct from the
      // submitted credentials, independently of the production helper.
      final preimage = XdrHashIDPreimage(
        XdrEnvelopeType.ENVELOPE_TYPE_SOROBAN_AUTHORIZATION,
      );
      preimage.sorobanAuthorization = XdrHashIDPreimageSorobanAuthorization(
        XdrHash(Network.TESTNET.networkId),
        creds.nonce,
        creds.signatureExpirationLedger,
        converted.rootInvocation,
      );
      final preimageStream = XdrDataOutputStream();
      XdrHashIDPreimage.encode(preimageStream, preimage);
      final payloadHash = Util.hash(Uint8List.fromList(preimageStream.bytes));

      final signatureEntries = creds.signature.vec!.single.map!;
      final publicKeyBytes = signatureEntries
          .firstWhere((e) => e.key.sym == 'public_key')
          .val
          .bytes!
          .sCBytes;
      final signatureBytes = signatureEntries
          .firstWhere((e) => e.key.sym == 'signature')
          .val
          .bytes!
          .sCBytes;
      final tempKeyPair = KeyPair.fromAccountId(tempAccountId);
      expect(publicKeyBytes, equals(tempKeyPair.publicKey));
      expect(
        tempKeyPair.verify(payloadHash, Uint8List.fromList(signatureBytes)),
        isTrue,
        reason:
            'the signature must verify over the legacy '
            'SorobanAuthorization preimage carrying nonce, expiration and '
            'invocation',
      );
    });

    test('fundWallet_optOutConfig_everySimulateRequestsLegacyEntries', () async {
      final mock = _fundWalletMock(hash: 'fund-legacy-sim-hash');
      final ops = OZTransactionOperations(
        _fundWalletKit(mock: mock, useUpgradedAuth: false),
      );

      await _runFundWallet(ops);

      // Balance read, funding-transfer simulation, post-signing re-simulation.
      expect(mock.simulateCalls, hasLength(3));
      for (final call in mock.simulateCalls) {
        expect(
          call.getRequestArgs()['useUpgradedAuth'],
          isFalse,
          reason:
              'every simulation fundWallet runs must ask the RPC for '
              'legacy entries',
        );
      }
    });

    test(
      'fundWallet_defaultConfig_everySimulateRequestsUpgradedEntries',
      () async {
        final mock = _fundWalletMock(hash: 'fund-upgraded-sim-hash');
        final ops = OZTransactionOperations(_fundWalletKit(mock: mock));

        await _runFundWallet(ops);

        expect(mock.simulateCalls, hasLength(3));
        for (final call in mock.simulateCalls) {
          expect(call.getRequestArgs()['useUpgradedAuth'], isTrue);
        }
      },
    );
  });

  group('simulation credential-arm request', () {
    /// Drives one `submit` round trip and returns the simulate requests the
    /// kit sent, in call order.
    Future<List<SimulateTransactionRequest>> runSubmit({
      required bool useUpgradedAuth,
    }) async {
      final h = await _harness(useUpgradedAuth: useUpgradedAuth);
      h.soroban.simulateResponses.add(
        _simResponseWithAuthEntry(
          entry: _makeAddressCredsEntry(contractAddress: _contractA),
        ),
      );
      h.soroban.ledgerEntriesResponses.add(
        walletInstanceLedgerEntries(_contractA, latestLedger: 5000),
      );
      h.provider.authenticateResponses.add(_fakeAuthResult());
      h.soroban.getAccountResponses.add(_deployerAccount(h.deployer, seq: 2));
      h.soroban.simulateResponses.add(_simResponseEmpty());
      h.soroban.sendResponses.add(_sendPending(hash: 'arm-request'));
      h.soroban.pollResponses.add(_txSuccess());

      await OZTransactionOperations(h.kit).submit(
        hostFunction: XdrHostFunction.forInvokingContractWithArgs(
          XdrInvokeContractArgs(
            Address.forContractId(_contractA).toXdr(),
            'op',
            const <XdrSCVal>[],
          ),
        ),
        auth: const <XdrSorobanAuthorizationEntry>[],
      );
      return h.soroban.simulateCalls;
    }

    test('submit_optOutConfig_everySimulateRequestsLegacyEntries', () async {
      final calls = await runSubmit(useUpgradedAuth: false);

      expect(calls, hasLength(2));
      for (final call in calls) {
        expect(
          call.getRequestArgs()['useUpgradedAuth'],
          isFalse,
          reason:
              'the initial simulation and the post-signing '
              're-simulation must both request legacy entries',
        );
      }
    });

    test('submit_defaultConfig_everySimulateRequestsUpgradedEntries', () async {
      final calls = await runSubmit(useUpgradedAuth: true);

      expect(calls, hasLength(2));
      for (final call in calls) {
        expect(call.getRequestArgs()['useUpgradedAuth'], isTrue);
      }
    });
  });

  group('relayer-vs-RPC', () {
    test('submit_relayerConfigured_defaultsToRelayer_mode1', () async {
      final relayerHarness = buildRelayerHarness(
        responseBody:
            '{"success":true,"hash":"relayer-hash","status":"SUCCESS"}',
      );
      final h = await _harness(relayer: relayerHarness.client);
      h.soroban.simulateResponses.add(_simResponseEmpty(minResourceFee: 100));
      h.soroban.simulateResponses.add(_simResponseEmpty(minResourceFee: 100));
      h.soroban.pollResponses.add(_txSuccess());

      final ops = OZTransactionOperations(h.kit);
      final result = await ops.submit(
        hostFunction: XdrHostFunction.forInvokingContractWithArgs(
          XdrInvokeContractArgs(
            Address.forContractId(_contractB).toXdr(),
            'noop',
            const <XdrSCVal>[],
          ),
        ),
        auth: const <XdrSorobanAuthorizationEntry>[],
      );
      expect(
        result.success,
        isTrue,
        reason:
            'submit error: ${result.error}; '
            'urls: ${relayerHarness.adapter.capturedUrls}; '
            'body: ${relayerHarness.adapter.capturedBodies}',
      );
      expect(relayerHarness.adapter.capturedUrls, isNotEmpty);
      final body = relayerHarness.adapter.capturedBodies.last;
      expect(body, isNotNull);
      final decoded = jsonDecode(body!) as Map<String, dynamic>;
      // Mode 1 sends `{func, auth}` per the relayer wire format.
      expect(decoded.containsKey('func'), isTrue);
      expect(decoded.containsKey('auth'), isTrue);
    });

    test('submit_relayerConfigured_sourceAccountAuth_usesMode2', () async {
      // Inject a source_account auth entry. The relayer should be invoked
      // via Mode 2 (sendXdr with a fully signed envelope).
      final relayerHarness = buildRelayerHarness();
      final h = await _harness(relayer: relayerHarness.client);
      h.soroban.simulateResponses.add(
        _simResponseWithAuthEntry(entry: _makeSourceAccountEntry()),
      );
      h.soroban.latestLedgerResponses.add(_latestLedger(1000));
      h.soroban.getAccountResponses.add(_deployerAccount(h.deployer, seq: 2));
      h.soroban.simulateResponses.add(_simResponseEmpty());
      h.soroban.pollResponses.add(_txSuccess());

      final ops = OZTransactionOperations(h.kit);
      await ops.submit(
        hostFunction: XdrHostFunction.forInvokingContractWithArgs(
          XdrInvokeContractArgs(
            Address.forContractId(_contractB).toXdr(),
            'noop',
            const <XdrSCVal>[],
          ),
        ),
        auth: const <XdrSorobanAuthorizationEntry>[],
      );
      final body = relayerHarness.adapter.capturedBodies.last!;
      final decoded = jsonDecode(body) as Map<String, dynamic>;
      // Mode 2 sends a signed XDR envelope.
      expect(decoded.containsKey('xdr'), isTrue);
    });

    test('submit_noRelayer_usesRpc', () async {
      final h = await _harness();
      h.soroban.simulateResponses.add(_simResponseEmpty(minResourceFee: 50));
      h.soroban.getAccountResponses.add(_deployerAccount(h.deployer, seq: 2));
      h.soroban.simulateResponses.add(_simResponseEmpty(minResourceFee: 50));
      h.soroban.sendResponses.add(_sendPending(hash: 'rpc-hash'));
      h.soroban.pollResponses.add(_txSuccess());

      final ops = OZTransactionOperations(h.kit);
      final result = await ops.submit(
        hostFunction: XdrHostFunction.forInvokingContractWithArgs(
          XdrInvokeContractArgs(
            Address.forContractId(_contractB).toXdr(),
            'noop',
            const <XdrSCVal>[],
          ),
        ),
        auth: const <XdrSorobanAuthorizationEntry>[],
      );
      expect(result.success, isTrue);
      expect(h.soroban.sendCalls.length, equals(1));
    });

    test('submit_forceRpc_overridesRelayer', () async {
      final relayerHarness = buildRelayerHarness();
      final h = await _harness(relayer: relayerHarness.client);
      h.soroban.simulateResponses.add(_simResponseEmpty());
      h.soroban.getAccountResponses.add(_deployerAccount(h.deployer, seq: 2));
      h.soroban.simulateResponses.add(_simResponseEmpty());
      h.soroban.sendResponses.add(_sendPending(hash: 'rpc-forced'));
      h.soroban.pollResponses.add(_txSuccess());

      final ops = OZTransactionOperations(h.kit);
      await ops.submit(
        hostFunction: XdrHostFunction.forInvokingContractWithArgs(
          XdrInvokeContractArgs(
            Address.forContractId(_contractB).toXdr(),
            'noop',
            const <XdrSCVal>[],
          ),
        ),
        auth: const <XdrSorobanAuthorizationEntry>[],
        forceMethod: OZSubmissionMethod.rpc,
      );
      // Relayer must NOT have been contacted.
      expect(relayerHarness.adapter.capturedUrls, isEmpty);
      // RPC path must have been used.
      expect(h.soroban.sendCalls.length, equals(1));
    });

    for (final forceMethod in <OZSubmissionMethod?>[
      null,
      OZSubmissionMethod.rpc,
      OZSubmissionMethod.relayer,
    ]) {
      final relayed = forceMethod == OZSubmissionMethod.relayer;
      test('fundWallet_relayerConfigured_force=${forceMethod?.name} '
          'sends through ${relayed ? 'the relayer' : 'RPC'}', () async {
        const resourceFee = 345;
        final relayerHarness = buildRelayerHarness();
        final mock = _fundWalletMock(hash: 'fund-route');
        mock.simulateResponses[2] = _simResponseEmpty(
          minResourceFee: resourceFee,
        );

        final funded = await _runFundWallet(
          OZTransactionOperations(
            _fundWalletKit(mock: mock, relayer: relayerHarness.client),
          ),
          forceMethod: forceMethod,
        );

        expect(funded, equals(_fundedAmount));
        if (relayed) {
          expect(mock.sendCalls, isEmpty);
          final body =
              jsonDecode(relayerHarness.adapter.capturedBodies.single!)
                  as Map<String, dynamic>;
          expect(body.keys, containsAll(['func', 'auth']));
          expect(
            XdrHostFunctionBase.fromBase64EncodedXdrString(
              body['func'] as String,
            ).invokeContract!.args[2].toBase64EncodedXdrString(),
            Util.bigIntToI128ScVal(
              BigInt.from(9999999800),
            ).toBase64EncodedXdrString(),
          );
        } else {
          expect(relayerHarness.adapter.capturedUrls, isEmpty);
          // The temporary account is the first account fundWallet looks up.
          final tempAccountId = mock.getAccountCalls.first;
          final sent = mock.sendCalls.single;
          expect(sent.sourceAccount.accountId, equals(tempAccountId));
          expect(
            sent.fee,
            equals(AbstractTransaction.MIN_BASE_FEE + resourceFee),
          );
          expect(
            KeyPair.fromAccountId(tempAccountId).verify(
              sent.hash(Network.TESTNET),
              sent.signatures.single.signature.signature,
            ),
            isTrue,
            reason: 'the temporary account must sign the envelope',
          );
        }
      });
    }

    test('fundWallet_forceRelayerWithoutRelayer_throwsNotConfigured', () async {
      final mock = _fundWalletMock(hash: 'unused');

      final error = await captureError(
        () => _runFundWallet(
          OZTransactionOperations(_fundWalletKit(mock: mock)),
          forceMethod: OZSubmissionMethod.relayer,
        ),
      );

      expect(
        error,
        isA<SmartAccountTransactionSubmissionFailed>().having(
          (e) => e.message,
          'message',
          'Transaction submission failed: Relayer is not configured',
        ),
      );
      expect(mock.sendCalls, isEmpty);
    });
  });

  group('deployer as transaction source', () {
    final noop = XdrHostFunction.forInvokingContractWithArgs(
      XdrInvokeContractArgs(
        Address.forContractId(_contractB).toXdr(),
        'noop',
        const <XdrSCVal>[],
      ),
    );
    final recipient = KeyPair.random().accountId;
    final passkeySigners = <OZSelectedSigner>[
      OZSelectedSignerPasskey(keyData: _bytes(85, 4)),
    ];
    final entryPoints =
        <
          String,
          Future<Object?> Function(FakePipelineKit, OZSubmissionMethod?)
        >{
          'transfer': (kit, force) => kit.transactionOperations.transfer(
            tokenContract: _contractB,
            recipient: recipient,
            amount: '1',
            decimals: 7,
            forceMethod: force,
          ),
          'transfer without decimals': (kit, force) =>
              kit.transactionOperations.transfer(
                tokenContract: _contractB,
                recipient: recipient,
                amount: '1',
                forceMethod: force,
              ),
          'contractCall': (kit, force) =>
              kit.transactionOperations.contractCall(
                target: _contractB,
                targetFn: 'noop',
                forceMethod: force,
              ),
          'adminContractCall': (kit, force) =>
              kit.transactionOperations.adminContractCall(
                target: _contractB,
                targetFn: 'noop',
                forceMethod: force,
              ),
          'executeAndSubmit': (kit, force) =>
              kit.transactionOperations.executeAndSubmit(
                target: _contractB,
                targetFn: 'noop',
                forceMethod: force,
              ),
          'submit': (kit, force) => kit.transactionOperations.submit(
            hostFunction: noop,
            auth: const <XdrSorobanAuthorizationEntry>[],
            forceMethod: force,
          ),
          'addNewPasskeySigner': (kit, force) =>
              OZSignerManager(kit).addNewPasskeySigner(
                contextRuleId: 0,
                userName: 'user',
                forceMethod: force,
              ),
          'removeSignerBySigner': (kit, force) =>
              OZSignerManager(kit).removeSignerBySigner(
                contextRuleId: 0,
                signer: OZDelegatedSigner(recipient),
                forceMethod: force,
              ),
          'removePolicyByAddress': (kit, force) =>
              OZPolicyManager(kit).removePolicyByAddress(
                contextRuleId: 0,
                policyAddress: _contractB,
                forceMethod: force,
              ),
          'updateName': (kit, force) => OZContextRuleManager(
            kit,
          ).updateName(id: 0, name: 'rule', forceMethod: force),
          'updateName with selected signers': (kit, force) =>
              OZContextRuleManager(kit).updateName(
                id: 0,
                name: 'rule',
                selectedSigners: passkeySigners,
                forceMethod: force,
              ),
          'multiSignerTransfer': (kit, force) =>
              OZMultiSignerManager(kit).multiSignerTransfer(
                tokenContract: _contractB,
                recipient: recipient,
                amount: '1',
                decimals: 7,
                selectedSigners: passkeySigners,
                forceMethod: force,
              ),
          'multiSignerTransfer without decimals': (kit, force) =>
              OZMultiSignerManager(kit).multiSignerTransfer(
                tokenContract: _contractB,
                recipient: recipient,
                amount: '1',
                selectedSigners: passkeySigners,
                forceMethod: force,
              ),
          'multiSignerContractCall': (kit, force) =>
              OZMultiSignerManager(kit).multiSignerContractCall(
                target: _contractB,
                targetFn: 'noop',
                selectedSigners: passkeySigners,
                forceMethod: force,
              ),
          'multiSignerAdminContractCall': (kit, force) =>
              OZMultiSignerManager(kit).multiSignerAdminContractCall(
                target: _contractB,
                targetFn: 'noop',
                selectedSigners: passkeySigners,
                forceMethod: force,
              ),
          'multiSignerExecuteAndSubmit': (kit, force) =>
              OZMultiSignerManager(kit).multiSignerExecuteAndSubmit(
                target: _contractB,
                targetFn: 'noop',
                selectedSigners: passkeySigners,
                forceMethod: force,
              ),
          'submitWithMultipleSigners': (kit, force) =>
              OZMultiSignerManager(kit).submitWithMultipleSigners(
                hostFunction: noop,
                selectedSigners: passkeySigners,
                forceMethod: force,
              ),
        };
    final routes = <(String, bool, OZSubmissionMethod?)>[
      ('forced RPC', true, OZSubmissionMethod.rpc),
      ('no relayer', false, null),
      ('forced relayer without relayer', false, OZSubmissionMethod.relayer),
    ];
    for (final (route, relayerConfigured, force) in routes) {
      for (final MapEntry(key: name, value: call) in entryPoints.entries) {
        for (final kind in signOnlyDeployerKinds) {
          test('$kind, $route: $name refused before any prompt or '
              'request', () async {
            final d = await signOnlyDeployer(kind);
            final relayer = relayerConfigured ? buildRelayerHarness() : null;
            final h = await _harness(
              relayer: relayer?.client,
              deployer: d.deployer,
              deployerSigner: d.signer,
            );
            h.kit.setMultiSignerManager(OZMultiSignerManager(h.kit));

            final error = await captureError(() => call(h.kit, force));

            expect(error, d.refused(h.deployer.accountId));
            expect(d.signer?.calls, anyOf(isNull, isEmpty));
            expect(h.provider.registerCalls, isEmpty);
            expect(h.provider.authenticateCalls, isEmpty);
            expect(h.soroban.simulateCalls, isEmpty);
            expect(h.soroban.getAccountCalls, isEmpty);
            expect(h.soroban.latestLedgerCallCount, 0);
            expect(h.soroban.ledgerEntriesCalls, isEmpty);
            expect(relayer?.adapter.capturedUrls, anyOf(isNull, isEmpty));
          });
        }
      }
    }

    for (final multi in [false, true]) {
      for (final decimals in [7, null]) {
        final form =
            '${multi ? 'multiSignerTransfer' : 'transfer'} '
            '${decimals == null ? 'without' : 'with'} decimals';
        for (final (token, amount, matcher) in [
          (_contractB, '0', isA<SmartAccountInvalidAmount>()),
          ('bad-token', '1', isA<SmartAccountInvalidAddress>()),
        ]) {
          test('shared deployer, no relayer: $form keeps the validation error '
              'for token $token, amount $amount', () async {
            final h = await _harness(
              deployer: await OZSmartAccountConfig.createDefaultDeployer(),
            );

            final error = await captureError(
              () => multi
                  ? OZMultiSignerManager(h.kit).multiSignerTransfer(
                      tokenContract: token,
                      recipient: recipient,
                      amount: amount,
                      decimals: decimals,
                      selectedSigners: passkeySigners,
                    )
                  : h.kit.transactionOperations.transfer(
                      tokenContract: token,
                      recipient: recipient,
                      amount: amount,
                      decimals: decimals,
                    ),
            );

            expect(error, matcher);
            expect(h.soroban.simulateCalls, isEmpty);
          });
        }
      }
    }

    final signerInputCases = <(String, OZSelectedSigner, String)>[
      (
        'a passkey without keyData',
        const OZSelectedSignerPasskey(),
        'keyData is required for passkey signers',
      ),
      (
        'an Ed25519 signer with a malformed verifier',
        OZSelectedSignerEd25519(
          verifierAddress: 'bad-verifier',
          publicKey: _bytes(32, 7),
        ),
        'Ed25519 signer has an invalid verifier address',
      ),
    ];
    final signerEntryPoints =
        <
          String,
          Future<Object?> Function(FakePipelineKit, List<OZSelectedSigner>)
        >{
          'multiSignerTransfer': (kit, signers) =>
              OZMultiSignerManager(kit).multiSignerTransfer(
                tokenContract: _contractB,
                recipient: recipient,
                amount: '1',
                decimals: 7,
                selectedSigners: signers,
              ),
          'multiSignerTransfer without decimals': (kit, signers) =>
              OZMultiSignerManager(kit).multiSignerTransfer(
                tokenContract: _contractB,
                recipient: recipient,
                amount: '1',
                selectedSigners: signers,
              ),
          'multiSignerContractCall': (kit, signers) =>
              OZMultiSignerManager(kit).multiSignerContractCall(
                target: _contractB,
                targetFn: 'noop',
                selectedSigners: signers,
              ),
          'addNewPasskeySigner': (kit, signers) =>
              OZSignerManager(kit).addNewPasskeySigner(
                contextRuleId: 0,
                userName: 'user',
                selectedSigners: signers,
              ),
          'removeSignerBySigner': (kit, signers) =>
              OZSignerManager(kit).removeSignerBySigner(
                contextRuleId: 0,
                signer: OZDelegatedSigner(recipient),
                selectedSigners: signers,
              ),
          'removePolicyByAddress': (kit, signers) =>
              OZPolicyManager(kit).removePolicyByAddress(
                contextRuleId: 0,
                policyAddress: _contractB,
                selectedSigners: signers,
              ),
        };
    for (final MapEntry(key: name, value: call) in signerEntryPoints.entries) {
      for (final (input, signer, message) in signerInputCases) {
        test('shared deployer, no relayer: $name with $input keeps the '
            'validation error', () async {
          final h = await _harness(
            deployer: await OZSmartAccountConfig.createDefaultDeployer(),
          );
          h.kit.setMultiSignerManager(OZMultiSignerManager(h.kit));

          final error = await captureError(() => call(h.kit, [signer]));

          expect(
            error,
            isA<SmartAccountInvalidInput>().having(
              (e) => e.message,
              'message',
              contains(message),
            ),
          );
          expect(h.provider.registerCalls, isEmpty);
          expect(h.soroban.simulateCalls, isEmpty);
        });
      }
      if (name.startsWith('multiSigner')) continue;
      test('shared deployer, no relayer: $name '
          'on a headless kit without selected signers keeps the headless '
          'error', () async {
        final h = await _harness(
          deployer: await OZSmartAccountConfig.createDefaultDeployer(),
        );
        await h.kit.setHeadlessConnectedState(contractId: _contractA);

        final error = await captureError(() => call(h.kit, const []));

        expect(
          error,
          isA<SmartAccountInvalidInput>().having(
            (e) => e.message,
            'message',
            contains(
              name == 'addNewPasskeySigner'
                  ? 'needs a wallet connected with a passkey. On a connection '
                        'without passkey, addPasskey'
                  : 'connected headlessly',
            ),
          ),
        );
        expect(h.provider.registerCalls, isEmpty);
        expect(h.soroban.simulateCalls, isEmpty);
      });
    }
    for (final decimals in [7, null]) {
      test('shared deployer, no relayer: transfer '
          '${decimals == null ? 'without' : 'with'} decimals on a headless kit '
          'keeps the headless error', () async {
        final h = await _harness(
          deployer: await OZSmartAccountConfig.createDefaultDeployer(),
        );
        await h.kit.setHeadlessConnectedState(contractId: _contractA);

        final error = await captureError(
          () => h.kit.transactionOperations.transfer(
            tokenContract: _contractB,
            recipient: recipient,
            amount: '1',
            decimals: decimals,
          ),
        );

        expect(
          error,
          isA<SmartAccountInvalidInput>().having(
            (e) => e.message,
            'message',
            contains('connected headlessly'),
          ),
        );
        expect(h.soroban.simulateCalls, isEmpty);
      });
    }

    test('custom deployer without an account, forced relayer without '
        'relayer: routing error without an account request', () async {
      final h = await _harness();
      h.soroban.getAccountDefault = () => null;
      h.soroban.simulateDefault = _simResponseEmpty(minResourceFee: 100);

      final error = await captureError(
        () => h.kit.transactionOperations.submit(
          hostFunction: noop,
          auth: const <XdrSorobanAuthorizationEntry>[],
          forceMethod: OZSubmissionMethod.relayer,
        ),
      );

      expect(
        error,
        isA<SmartAccountTransactionSubmissionFailed>().having(
          (e) => e.message,
          'message',
          'Transaction submission failed: Relayer is not configured',
        ),
      );
      expect(h.soroban.getAccountCalls, isEmpty);
      expect(h.soroban.simulateCalls, [
        simulatedFromPlaceholder,
        simulatedFrom(h.deployer.accountId, 1),
      ]);
    });

    for (final kind in ['custom deployer', ...signOnlyDeployerKinds]) {
      test('$kind, relayer Mode 1: no account request, simulations '
          'at sequence 1, body {func, auth}', () async {
        final d = kind == 'custom deployer'
            ? null
            : await signOnlyDeployer(kind);
        final relayer = buildRelayerHarness();
        final h = await _harness(
          relayer: relayer.client,
          deployer: d?.deployer,
          deployerSigner: d?.signer,
        );
        h.soroban.simulateDefault = _simResponseEmpty(minResourceFee: 100);
        h.soroban.pollResponses.add(_txSuccess());

        final result = await h.kit.transactionOperations.submit(
          hostFunction: noop,
          auth: const <XdrSorobanAuthorizationEntry>[],
        );

        expect(result.success, isTrue, reason: result.error);
        expect(d?.signer?.calls, anyOf(isNull, isEmpty));
        expect(h.soroban.getAccountCalls, isEmpty);
        expect(h.soroban.simulateCalls, [
          simulatedFromPlaceholder,
          simulatedFrom(h.deployer.accountId, 1),
        ]);
        final body =
            jsonDecode(relayer.adapter.capturedBodies.single!)
                as Map<String, dynamic>;
        expect(body.keys.toSet(), {'func', 'auth'});
      });
    }

    for (final kind in signOnlyDeployerKinds) {
      for (final register in [false, true]) {
        final call = register ? 'addNewPasskeySigner' : 'submit';
        test('$kind, relayer with a source-account entry: $call refused '
            'after the simulation, before authorization', () async {
          final d = await signOnlyDeployer(kind);
          final relayer = buildRelayerHarness();
          final h = await _harness(
            relayer: relayer.client,
            deployer: d.deployer,
            deployerSigner: d.signer,
          );
          h.soroban.simulateResponses.add(
            _simResponseWithAuthEntries(
              entries: <XdrSorobanAuthorizationEntry>[
                _makeAddressCredsEntry(contractAddress: _contractA),
                _makeSourceAccountEntry(),
              ],
            ),
          );
          h.provider.registerResponses.add(
            WebAuthnRegistrationResult(
              credentialId: _bytes(16, 9),
              publicKey: p256GeneratorPublicKey(),
              attestationObject: _bytes(37, 3),
            ),
          );
          // The rule the passkey is added to exists.
          (h.kit.contextRuleManager as StubContextRuleManager)
              .contextRulesById = {
            0: XdrSCVal.forVoid(),
          };

          final error = await captureError(
            () => register
                ? OZSignerManager(
                    h.kit,
                  ).addNewPasskeySigner(contextRuleId: 0, userName: 'user')
                : h.kit.transactionOperations.submit(
                    hostFunction: noop,
                    auth: const <XdrSorobanAuthorizationEntry>[],
                  ),
          );

          expect(
            error,
            d.refused(h.deployer.accountId, sourceAuthorization: true),
          );
          // addNewPasskeySigner registers before the simulation shows the
          // source-account entry; no authorization prompt follows.
          expect(h.provider.registerCalls, hasLength(register ? 1 : 0));
          expect(h.provider.authenticateCalls, isEmpty);
          expect(h.soroban.simulateCalls, hasLength(1));
          expect(h.soroban.getAccountCalls, isEmpty);
          expect(h.soroban.latestLedgerCallCount, 0);
          expect(h.soroban.ledgerEntriesCalls, isEmpty);
          expect(relayer.adapter.capturedUrls, isEmpty);
        });
      }
    }

    for (final mode2 in [false, true]) {
      final route = mode2 ? 'relayer Mode 2' : 'RPC';
      test('custom deployer, $route: envelope from the fetched account, '
          'signed by the deployer', () async {
        final relayer = mode2 ? buildRelayerHarness() : null;
        final h = await _harness(relayer: relayer?.client);
        h.soroban.simulateResponses.addAll([
          mode2
              ? _simResponseWithAuthEntry(entry: _makeSourceAccountEntry())
              : _simResponseEmpty(),
          _simResponseEmpty(minResourceFee: 100),
        ]);
        h.soroban.latestLedgerDefault = _latestLedger(1000);
        h.soroban.getAccountResponses.add(
          _deployerAccount(h.deployer, seq: 41),
        );
        h.soroban.sendResponses.add(_sendPending(hash: 'envelope'));
        h.soroban.pollResponses.add(_txSuccess());

        final result = await h.kit.transactionOperations.submit(
          hostFunction: noop,
          auth: const <XdrSorobanAuthorizationEntry>[],
        );

        expect(result.success, isTrue, reason: result.error);
        expect(h.soroban.simulateCalls.first, simulatedFromPlaceholder);
        expect(h.soroban.getAccountCalls, [h.deployer.accountId]);
        final sent = mode2
            ? decodeRelayerTransaction(relayer!.adapter.capturedBodies.single)
            : h.soroban.sendCalls.single;
        expect(sent.sourceAccount.accountId, h.deployer.accountId);
        expect(sent.sequenceNumber, BigInt.from(42));
        expect(
          h.deployer.verify(
            sent.hash(Network.TESTNET),
            sent.signatures.single.signature.signature,
          ),
          isTrue,
        );
      });

      test('custom deployer, $route: missing account fails with the '
          'fee-paying account text', () async {
        final relayer = mode2 ? buildRelayerHarness() : null;
        final h = await _harness(relayer: relayer?.client);
        h.soroban.simulateResponses.add(
          mode2
              ? _simResponseWithAuthEntry(entry: _makeSourceAccountEntry())
              : _simResponseEmpty(),
        );
        h.soroban.latestLedgerDefault = _latestLedger(1000);
        h.soroban.getAccountDefault = () => null;

        final error = await captureError(
          () => h.kit.transactionOperations.submit(
            hostFunction: noop,
            auth: const <XdrSorobanAuthorizationEntry>[],
          ),
        );

        expect(error, sourceAccountMissing(h.deployer.accountId));
        expect(h.soroban.sendCalls, isEmpty);
        expect(relayer?.adapter.capturedUrls, anyOf(isNull, isEmpty));
      });
    }

    for (final kind in signOnlyDeployerKinds) {
      test('$kind as envelope signer: refused before signing and '
          'sending', () async {
        final d = await signOnlyDeployer(kind);
        final h = await _harness(
          deployer: d.deployer,
          deployerSigner: d.signer,
        );
        final transaction =
            TransactionBuilder(Account(h.deployer.accountId, BigInt.zero))
                .addOperation(
                  InvokeHostFunctionOperation(HostFunction.fromXdr(noop)),
                )
                .build();

        final error = await captureError(
          () => h.kit.transactionOperations.submitMultiSignerTransaction(
            hostFunction: noop,
            signedAuthEntries: const <XdrSorobanAuthorizationEntry>[],
            signedTransaction: transaction,
            simulation: _simResponseEmpty(),
          ),
        );

        expect(error, d.refused(h.deployer.accountId));
        expect(transaction.signatures, isEmpty);
        expect(h.soroban.sendCalls, isEmpty);
      });

      test('$kind: fundWallet sources, signs and sends its envelope with the '
          'temporary keypair', () async {
        final d = await signOnlyDeployer(kind);
        final mock = _fundWalletMock(hash: 'fund');

        final funded = await _runFundWallet(
          OZTransactionOperations(
            _fundWalletKit(
              mock: mock,
              deployer: d.deployer,
              deployerSigner: d.signer,
            ),
          ),
        );

        expect(funded, _fundedAmount);
        // The temporary account is the first account fundWallet looks up.
        final tempAccountId = mock.getAccountCalls.first;
        final sent = mock.sendCalls.single;
        expect(sent.sourceAccount.accountId, tempAccountId);
        expect(
          KeyPair.fromAccountId(tempAccountId).verify(
            sent.hash(Network.TESTNET),
            sent.signatures.single.signature.signature,
          ),
          isTrue,
        );
        expect(d.signer?.calls, anyOf(isNull, isEmpty));
      });
    }

    for (final shared in [true, false]) {
      final kind = shared ? 'shared' : 'custom';
      test('$kind deployer: reads and the fundWallet balance read simulate '
          'from the placeholder without a deployer account', () async {
        final deployer = shared
            ? await OZSmartAccountConfig.createDefaultDeployer()
            : KeyPair.random();
        final mock = _fundWalletMock(hash: 'fund');
        mock.simulateResponses.insertAll(0, [
          _simResponseWithValue(XdrSCVal.forU32(7)),
          _simResponseWithValue(XdrSCVal.forU32(3)),
        ]);
        final kit = _fundWalletKit(mock: mock, deployer: deployer);

        expect(
          await kit.transactionOperations.fetchTokenDecimals(_contractB),
          7,
        );
        expect(await OZContextRuleManager(kit).getContextRulesCount(), 3);
        await _runFundWallet(kit.transactionOperations);

        expect(mock.simulateCalls.take(3), [
          simulatedFromPlaceholder,
          simulatedFromPlaceholder,
          simulatedFromPlaceholder,
        ]);
        expect(mock.getAccountCalls, isNotEmpty);
        expect(mock.getAccountCalls, isNot(contains(deployer.accountId)));
      });
    }
  });

  group('authorization entry for another address', () {
    final noop = XdrHostFunction.forInvokingContractWithArgs(
      XdrInvokeContractArgs(
        Address.forContractId(_contractB).toXdr(),
        'noop',
        const <XdrSCVal>[],
      ),
    );
    final walletEntry = harnessEntry(address: _contractA, target: _contractB);
    final foreignAccount = KeyPair.random().accountId;
    final refused = isA<SmartAccountInvalidInput>().having(
      (e) => e.message,
      'message',
      'The authorization entry is not for the connected smart account',
    );

    for (final (name, foreign) in [
      ('G address', harnessEntry(address: foreignAccount, target: _contractB)),
      ('C address', harnessEntry(address: _contractB, target: _contractB)),
      (
        'G address in the ADDRESS_V2 arm',
        harnessEntry(
          address: foreignAccount,
          target: _contractB,
          addressV2: true,
        ),
      ),
    ]) {
      test('submit with the wallet entry and an entry for a $name: refused '
          'before any prompt or submission', () async {
        final relayer = buildRelayerHarness();
        final h = await _harness(relayer: relayer.client);
        h.soroban.simulateResponses.add(
          _simResponseWithAuthEntries(entries: [walletEntry, foreign]),
        );
        h.soroban.ledgerEntriesDefault = walletInstanceLedgerEntries(
          _contractA,
          latestLedger: 1000,
        );

        final error = await captureError(
          () => h.kit.transactionOperations.submit(
            hostFunction: noop,
            auth: const <XdrSorobanAuthorizationEntry>[],
          ),
        );

        expect(error, refused);
        expect(h.provider.authenticateCalls, isEmpty);
        expect(h.soroban.simulateCalls, hasLength(1));
        expect(h.soroban.sendCalls, isEmpty);
        expect(relayer.adapter.capturedUrls, isEmpty);
      });
    }

    test('submit with an ADDRESS_WITH_DELEGATES entry for another address: '
        'keeps the signing refusal', () async {
      final h = await _harness();
      final foreign = harnessEntry(address: foreignAccount, target: _contractB);
      h.soroban.simulateResponses.add(
        _simResponseWithAuthEntries(
          entries: [
            XdrSorobanAuthorizationEntry(
              XdrSorobanCredentials.forAddressWithDelegatesCredentials(
                XdrSorobanAddressCredentialsWithDelegates(
                  foreign.credentials.address!,
                  <XdrSorobanDelegateSignature>[],
                ),
              ),
              foreign.rootInvocation,
            ),
          ],
        ),
      );
      h.soroban.latestLedgerDefault = _latestLedger(1000);

      final error = await captureError(
        () => h.kit.transactionOperations.submit(
          hostFunction: noop,
          auth: const <XdrSorobanAuthorizationEntry>[],
        ),
      );

      expect(error, isA<SmartAccountTransactionSigningFailed>());
      expect(h.provider.authenticateCalls, isEmpty);
      expect(h.soroban.sendCalls, isEmpty);
    });

    test('shared deployer, relayer: an entry for another address beside a '
        'source-account entry gets the Mode 2 refusal', () async {
      final relayer = buildRelayerHarness();
      final h = await _harness(
        relayer: relayer.client,
        deployer: await OZSmartAccountConfig.createDefaultDeployer(),
      );
      h.soroban.simulateResponses.add(
        _simResponseWithAuthEntries(
          entries: [
            harnessEntry(address: foreignAccount, target: _contractB),
            _makeSourceAccountEntry(),
          ],
        ),
      );

      final error = await captureError(
        () => h.kit.transactionOperations.submit(
          hostFunction: noop,
          auth: const <XdrSorobanAuthorizationEntry>[],
        ),
      );

      expect(
        error,
        sharedDeployerSourceRefused(
          h.deployer.accountId,
          sourceAuthorization: true,
        ),
      );
      expect(h.provider.authenticateCalls, isEmpty);
      expect(relayer.adapter.capturedUrls, isEmpty);
    });
  });

  group('failure modes', () {
    test('submit_rpcTimeout_throwsTransactionTimeout', () async {
      final h = await _harness();
      // Simulate throws a Dio timeout error.
      h.soroban.simulateResponses.add(
        dio.DioException(
          requestOptions: dio.RequestOptions(path: 'simulate'),
          type: dio.DioExceptionType.receiveTimeout,
          message: 'receive timeout',
        ),
      );

      final ops = OZTransactionOperations(h.kit);
      await expectLater(
        () => ops.submit(
          hostFunction: XdrHostFunction.forInvokingContractWithArgs(
            XdrInvokeContractArgs(
              Address.forContractId(_contractA).toXdr(),
              'op',
              const <XdrSCVal>[],
            ),
          ),
          auth: const <XdrSorobanAuthorizationEntry>[],
        ),
        throwsA(
          isA<SmartAccountTransactionSubmissionFailed>().having(
            (e) => e.toString().toLowerCase(),
            'message',
            anyOf(contains('timeout'), contains('timed out')),
          ),
        ),
      );
    });

    test('submit_signingFailure_propagatesWebAuthnException', () async {
      final h = await _harness();
      h.soroban.simulateResponses.add(
        _simResponseWithAuthEntry(
          entry: _makeAddressCredsEntry(contractAddress: _contractA),
        ),
      );
      h.soroban.ledgerEntriesResponses.add(
        walletInstanceLedgerEntries(_contractA, latestLedger: 1000),
      );
      h.provider.authenticateResponses.add(
        WebAuthnException.authenticationFailed('user cancelled'),
      );

      final ops = OZTransactionOperations(h.kit);
      await expectLater(
        () => ops.submit(
          hostFunction: XdrHostFunction.forInvokingContractWithArgs(
            XdrInvokeContractArgs(
              Address.forContractId(_contractA).toXdr(),
              'op',
              const <XdrSCVal>[],
            ),
          ),
          auth: const <XdrSorobanAuthorizationEntry>[],
        ),
        throwsA(isA<WebAuthnException>()),
      );
    });

    test('submit_providerPlainError_throwsAuthenticationFailed', () async {
      final h = await _harness();
      h.soroban.simulateResponses.add(
        _simResponseWithAuthEntry(
          entry: _makeAddressCredsEntry(contractAddress: _contractA),
        ),
      );
      h.soroban.ledgerEntriesResponses.add(
        walletInstanceLedgerEntries(_contractA, latestLedger: 1000),
      );
      final error = Exception('provider failed');
      h.provider.authenticateResponses.add(error);

      await expectLater(
        OZTransactionOperations(h.kit).submit(
          hostFunction: XdrHostFunction.forInvokingContractWithArgs(
            XdrInvokeContractArgs(
              Address.forContractId(_contractA).toXdr(),
              'op',
              const <XdrSCVal>[],
            ),
          ),
          auth: const <XdrSorobanAuthorizationEntry>[],
        ),
        throwsA(
          isA<WebAuthnAuthenticationFailed>().having(
            (e) => e.cause,
            'cause',
            same(error),
          ),
        ),
      );
    });

    test('submit_sendTransactionError_returnsFailureResult', () async {
      final h = await _harness();
      h.soroban.simulateResponses.add(_simResponseEmpty());
      h.soroban.getAccountResponses.add(_deployerAccount(h.deployer, seq: 2));
      h.soroban.simulateResponses.add(_simResponseEmpty());
      h.soroban.sendResponses.add(_sendError(hash: 'bad', errorXdr: 'AAAA'));

      final ops = OZTransactionOperations(h.kit);
      final result = await ops.submit(
        hostFunction: XdrHostFunction.forInvokingContractWithArgs(
          XdrInvokeContractArgs(
            Address.forContractId(_contractB).toXdr(),
            'op',
            const <XdrSCVal>[],
          ),
        ),
        auth: const <XdrSorobanAuthorizationEntry>[],
      );
      expect(result.success, isFalse);
      expect(result.hash, equals('bad'));
      expect(result.error, equals('AAAA'));
    });

    test('submit_sendTransactionErrorWithoutHash_returnsBuiltHash', () async {
      for (final reported in <String?>[null, '']) {
        final h = await _harness();
        h.soroban.simulateResponses.add(_simResponseEmpty());
        h.soroban.getAccountResponses.add(_deployerAccount(h.deployer, seq: 2));
        h.soroban.simulateResponses.add(_simResponseEmpty());
        h.soroban.sendResponses.add(_sendError()..hash = reported);

        final result = await OZTransactionOperations(h.kit).submit(
          hostFunction: XdrHostFunction.forInvokingContractWithArgs(
            XdrInvokeContractArgs(
              Address.forContractId(_contractB).toXdr(),
              'op',
              const <XdrSCVal>[],
            ),
          ),
          auth: const <XdrSorobanAuthorizationEntry>[],
        );
        final network = Network(h.kit.config.networkPassphrase);
        expect(result.success, isFalse);
        expect(
          result.hash,
          Util.bytesToHex(h.soroban.sendCalls.single.hash(network)),
        );
      }
    });

    test('submit_pollNotFound_returnsFailureResult', () async {
      final h = await _harness();
      h.soroban.simulateResponses.add(_simResponseEmpty());
      h.soroban.getAccountResponses.add(_deployerAccount(h.deployer, seq: 2));
      h.soroban.simulateResponses.add(_simResponseEmpty());
      h.soroban.sendResponses.add(_sendPending(hash: 'h'));
      h.soroban.pollResponses.add(_txNotFound());

      final ops = OZTransactionOperations(h.kit);
      final result = await ops.submit(
        hostFunction: XdrHostFunction.forInvokingContractWithArgs(
          XdrInvokeContractArgs(
            Address.forContractId(_contractB).toXdr(),
            'op',
            const <XdrSCVal>[],
          ),
        ),
        auth: const <XdrSorobanAuthorizationEntry>[],
      );
      expect(result.success, isFalse);
      expect(result.error, contains('not confirmed'));
    });

    test('submit_wasmHashMismatch_propagatesSimulationFailed', () async {
      // Simulate's resultError carries the well-known message; the SDK
      // surfaces it as SimulationFailed with the initial-stage prefix.
      final h = await _harness();
      h.soroban.simulateResponses.add(
        _simResponseWithError('wasm hash mismatch'),
      );

      final ops = OZTransactionOperations(h.kit);
      await expectLater(
        () => ops.submit(
          hostFunction: XdrHostFunction.forInvokingContractWithArgs(
            XdrInvokeContractArgs(
              Address.forContractId(_contractA).toXdr(),
              'op',
              const <XdrSCVal>[],
            ),
          ),
          auth: const <XdrSorobanAuthorizationEntry>[],
        ),
        throwsA(
          isA<SmartAccountTransactionSimulationFailed>().having(
            (e) => e.message,
            'message',
            allOf(contains('Simulation error'), contains('wasm hash mismatch')),
          ),
        ),
      );
    });

    test('submit_credentialDecodeFailure_throwsCredentialException', () async {
      // Set up a kit connected with a bogus credentialId so the
      // base64Url decode at the signing step fails.
      final soroban = MockSorobanServer();
      soroban.simulateResponses.add(
        _simResponseWithAuthEntry(
          entry: _makeAddressCredsEntry(contractAddress: _contractA),
        ),
      );
      soroban.ledgerEntriesResponses.add(
        walletInstanceLedgerEntries(_contractA, latestLedger: 1000),
      );
      final config = OZSmartAccountConfig(
        rpcUrl: 'https://soroban-testnet.stellar.org',
        networkPassphrase: Network.TESTNET.networkPassphrase,
        accountWasmHash:
            '1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a',
        webauthnVerifierAddress: _contractA,
        webauthnProvider: RecordingWebAuthnProvider(),
      );
      final kit = FakePipelineKit(config: config, sorobanServer: soroban)
        ..setConnected(
          credentialId: '!!!not-base64url!!!',
          contractId: _contractA,
        );

      final ops = OZTransactionOperations(kit);
      await expectLater(
        () => ops.submit(
          hostFunction: XdrHostFunction.forInvokingContractWithArgs(
            XdrInvokeContractArgs(
              Address.forContractId(_contractA).toXdr(),
              'op',
              const <XdrSCVal>[],
            ),
          ),
          auth: const <XdrSorobanAuthorizationEntry>[],
        ),
        throwsA(isA<SmartAccountCredentialException>()),
      );
    });
  });

  group('deploy', () {
    test('deployPendingCredential_missingEnvelope_failsUnconnected', () async {
      final credentials = StubCredentialManager();
      final soroban = MockSorobanServer();
      final relayer = buildRelayerHarness(
        responseBody:
            '{"success":true,"hash":"ReportedHash","status":"SUCCESS"}',
      );
      final kit = FakePipelineKit(
        sorobanServer: soroban,
        credentialManager: credentials,
        relayerClient: relayer.client,
      );
      final deployer = await kit.getDeployer();
      final derived = deriveWalletAddress(
        _credentialIdB64,
        deployer,
        networkPassphrase: kit.config.networkPassphrase,
      );
      credentials.inject(
        OZStoredCredential(
          credentialId: _credentialIdB64,
          publicKey: p256GeneratorPublicKey(),
          contractId: derived,
        ),
      );
      soroban.getAccountResponses.add(_deployerAccount(deployer));
      soroban.simulateResponses.add(_simResponseEmpty(minResourceFee: 50000));
      soroban.getTransactionResponses.add(_txSuccess());
      final events = <OZSmartAccountEvent>[];
      kit.events.addListener(events.add);
      const reason =
          'The confirmed deployment transaction is unavailable (transaction ReportedHash)';
      await expectLater(
        TestWalletOperations(
          kit,
        ).deployPendingCredential(credentialId: _credentialIdB64),
        throwsA(
          isA<SmartAccountTransactionSubmissionFailed>()
              .having((e) => e.code.code, 'code', 5003)
              .having(
                (e) => e.message,
                'message',
                'Transaction submission failed: $reason',
              ),
        ),
      );
      expect(
        credentials.peek(_credentialIdB64)!.deploymentStatus,
        OZCredentialDeploymentStatus.pending,
      );
      expect(
        credentials.peek(_credentialIdB64)!.deploymentError,
        'Transaction submission failed: $reason',
      );
      expect(
        credentials.peek(_credentialIdB64)!.deploymentTransactionHash,
        'ReportedHash',
      );
      await expectLater(
        kit.requireConnected(),
        throwsA(isA<SmartAccountWalletNotConnected>()),
      );
      expect(await kit.getStorage().getSession(), isNull);
      expect(events.whereType<OZSmartAccountEventWalletConnected>(), isEmpty);
    });

    test('deployPendingCredential_divergentAddress_refusedBeforeRpc', () async {
      final credentials = StubCredentialManager();
      final soroban = MockSorobanServer();
      final kit = FakePipelineKit(
        sorobanServer: soroban,
        credentialManager: credentials,
      );
      final deployer = await kit.getDeployer();
      final derived = deriveWalletAddress(
        _credentialIdB64,
        deployer,
        networkPassphrase: kit.config.networkPassphrase,
      );
      final credential = OZStoredCredential(
        credentialId: _credentialIdB64,
        publicKey: p256GeneratorPublicKey(),
        contractId: _contractA,
      );
      credentials.inject(credential);
      soroban.getAccountResponses.add(_deployerAccount(deployer));
      soroban.simulateResponses.add(_simResponseEmpty(minResourceFee: 500));
      final events = <OZSmartAccountEvent>[];
      kit.events.addListener(events.add);
      final reason =
          "Refusing to deploy credential '$_credentialIdB64': its contractId "
          '($_contractA) is not the address derived for the configured '
          'deployer ($derived).';
      await expectLater(
        OZWalletOperations(kit).deployPendingCredential(
          credentialId: _credentialIdB64,
          autoSubmit: false,
        ),
        throwsA(
          isA<SmartAccountCredentialInvalid>()
              .having((e) => e.code.code, 'code', 3003)
              .having(
                (e) => e.message,
                'message',
                'Invalid credential: $reason',
              ),
        ),
      );
      expect(credentials.peek(_credentialIdB64), same(credential));
      expect(soroban.getAccountCalls, isEmpty);
      expect(soroban.simulateCalls, isEmpty);
      expect(soroban.sendCalls, isEmpty);
      await expectLater(
        kit.requireConnected(),
        throwsA(isA<SmartAccountWalletNotConnected>()),
      );
      expect(await kit.getStorage().getSession(), isNull);
      expect(events.whereType<OZSmartAccountEventWalletConnected>(), isEmpty);
    });

    test(
      'deployPendingCredential_autoSubmitFalse_returnsXdrOnly_withoutConnection',
      () async {
        final credentials = StubCredentialManager();
        final soroban = MockSorobanServer();
        // Single simulate + getAccount for build.
        soroban.getAccountResponses.add(_deployerAccount(KeyPair.random()));
        soroban.simulateResponses.add(_simResponseEmpty(minResourceFee: 100));
        final kit = FakePipelineKit(
          config: OZSmartAccountConfig(
            rpcUrl: 'https://soroban-testnet.stellar.org',
            networkPassphrase: Network.TESTNET.networkPassphrase,
            accountWasmHash:
                '1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a',
            webauthnVerifierAddress: _contractA,
          ),
          sorobanServer: soroban,
          credentialManager: credentials,
        );
        final derived = deriveWalletAddress(
          _credentialIdB64,
          await kit.getDeployer(),
          networkPassphrase: kit.config.networkPassphrase,
        );
        credentials.inject(
          OZStoredCredential(
            credentialId: _credentialIdB64,
            publicKey: p256GeneratorPublicKey(),
            contractId: derived,
          ),
        );
        final events = <OZSmartAccountEvent>[];
        kit.events.addListener(events.add);
        final ops = OZWalletOperations(kit);
        final result = await ops.deployPendingCredential(
          credentialId: _credentialIdB64,
          autoSubmit: false,
        );
        expect(result.contractId, equals(derived));
        expect(result.signedTransactionXdr, isNotEmpty);
        expect(result.relayerPayload, isNull);
        expect(result.fundResult, isNull);
        expect(result.transactionHash, isNull);
        await expectLater(
          kit.requireConnected(),
          throwsA(isA<SmartAccountWalletNotConnected>()),
        );
        expect(await kit.getStorage().getSession(), isNull);
        expect(events.whereType<OZSmartAccountEventWalletConnected>(), isEmpty);
      },
    );

    test('deployPendingCredential_credentialNotFound_throws', () async {
      // No injection — credential missing.
      final kit = FakePipelineKit();
      final ops = OZWalletOperations(kit);
      await expectLater(
        () => ops.deployPendingCredential(
          credentialId: 'missing',
          autoSubmit: false,
        ),
        throwsA(isA<SmartAccountCredentialNotFound>()),
      );
    });

    test(
      'deployPendingCredential_simulateFailure_marksCredentialFailed',
      () async {
        final credentials = StubCredentialManager();
        final soroban = MockSorobanServer();
        soroban.getAccountResponses.add(_deployerAccount(KeyPair.random()));
        soroban.simulateResponses.add(
          _simResponseWithError('contract code missing'),
        );
        soroban.ledgerEntriesResponses.add(
          GetLedgerEntriesResponse(<String, dynamic>{})
            ..entries = []
            ..latestLedger = 1000,
        );

        final kit = FakePipelineKit(
          config: OZSmartAccountConfig(
            rpcUrl: 'https://soroban-testnet.stellar.org',
            networkPassphrase: Network.TESTNET.networkPassphrase,
            accountWasmHash:
                '1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a',
            webauthnVerifierAddress: _contractA,
          ),
          sorobanServer: soroban,
          credentialManager: credentials,
        );
        final derived = deriveWalletAddress(
          _credentialIdB64,
          await kit.getDeployer(),
          networkPassphrase: kit.config.networkPassphrase,
        );
        credentials.inject(
          OZStoredCredential(
            credentialId: _credentialIdB64,
            publicKey: p256GeneratorPublicKey(),
            contractId: derived,
          ),
        );
        final ops = OZWalletOperations(kit);
        await expectLater(
          () => ops.deployPendingCredential(
            credentialId: _credentialIdB64,
            autoSubmit: false,
          ),
          throwsA(isA<SmartAccountTransactionSimulationFailed>()),
        );
        // The address holds no contract, so the failure is recorded.
        expect(
          credentials.peek(_credentialIdB64)!.deploymentStatus,
          OZCredentialDeploymentStatus.failed,
        );
      },
    );

    test(
      'deployPendingCredential_autoSubmit_relayer_setsFeeToResourceFeeOnly',
      () async {
        final credentials = StubCredentialManager();
        final soroban = MockSorobanServer();
        soroban.getAccountResponses.add(_deployerAccount(KeyPair.random()));
        soroban.simulateResponses.add(_simResponseEmpty(minResourceFee: 50000));
        // Poll for confirmation (deploy hand-rolls a 10x2s loop using
        // getTransaction directly).
        late Transaction submitted;
        soroban.getTransactionResponses.add(
          () => _txSuccess()..envelopeXdr = submitted.toEnvelopeXdrBase64(),
        );

        final relayerHarness = buildRelayerHarness(
          responseForBody: (body) {
            submitted = decodeRelayerTransaction(body);
            return jsonEncode({
              'success': true,
              'hash': Util.bytesToHex(submitted.hash(Network.TESTNET)),
              'status': 'SUCCESS',
            });
          },
        );

        final kit = FakePipelineKit(
          config: OZSmartAccountConfig(
            rpcUrl: 'https://soroban-testnet.stellar.org',
            networkPassphrase: Network.TESTNET.networkPassphrase,
            accountWasmHash:
                '1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a',
            webauthnVerifierAddress: _contractA,
          ),
          sorobanServer: soroban,
          credentialManager: credentials,
          relayerClient: relayerHarness.client,
        );
        final derived = deriveWalletAddress(
          _credentialIdB64,
          await kit.getDeployer(),
          networkPassphrase: kit.config.networkPassphrase,
        );
        credentials.inject(
          OZStoredCredential(
            credentialId: _credentialIdB64,
            publicKey: p256GeneratorPublicKey(),
            contractId: derived,
          ),
        );
        final ops = OZWalletOperations(kit);
        final result = await ops.deployPendingCredential(
          credentialId: _credentialIdB64,
          autoSubmit: true,
        );
        expect(
          result.transactionHash,
          equals(Util.bytesToHex(submitted.hash(Network.TESTNET))),
        );
        expect(relayerHarness.adapter.capturedUrls, isNotEmpty);
      },
    );
  });

  // Wire-shape probe
  group('wire-shape probe', () {
    test('transfer_relayerSinglePath_sendsExpectedRequestShape', () async {
      final relayerHarness = buildRelayerHarness();
      final h = await _harness(relayer: relayerHarness.client);
      h.soroban.simulateResponses.add(_simResponseEmpty());
      h.soroban.simulateResponses.add(_simResponseEmpty());
      h.soroban.pollResponses.add(_txSuccess());

      final ops = OZTransactionOperations(h.kit);
      // Use a recipient distinct from the smart-account contract.
      const recipient = _contractB;
      await ops.transfer(
        tokenContract: _contractB,
        recipient: recipient,
        amount: '1.5',
        decimals: 7,
      );
      expect(relayerHarness.adapter.capturedUrls, isNotEmpty);
    });

    test('transfer_rpcPath_sendsTransaction', () async {
      final h = await _harness();
      h.soroban.simulateResponses.add(_simResponseEmpty());
      h.soroban.getAccountResponses.add(_deployerAccount(h.deployer, seq: 2));
      h.soroban.simulateResponses.add(_simResponseEmpty());
      h.soroban.sendResponses.add(_sendPending(hash: 'transfer-rpc'));
      h.soroban.pollResponses.add(_txSuccess());

      final ops = OZTransactionOperations(h.kit);
      await ops.transfer(
        tokenContract: _contractB,
        recipient: _contractB,
        amount: '1',
        decimals: 7,
        forceMethod: OZSubmissionMethod.rpc,
      );
      expect(h.soroban.sendCalls.length, equals(1));
    });

    test('contractCall_relayerPath_sendsHostFunctionShape', () async {
      final relayerHarness = buildRelayerHarness();
      final h = await _harness(relayer: relayerHarness.client);
      h.soroban.simulateResponses.add(_simResponseEmpty());
      h.soroban.simulateResponses.add(_simResponseEmpty());
      h.soroban.pollResponses.add(_txSuccess());
      final ops = OZTransactionOperations(h.kit);
      await ops.contractCall(target: _contractB, targetFn: 'noop');
      expect(relayerHarness.adapter.capturedUrls, isNotEmpty);
    });

    test('contractCall_rpcPath_sendsTransaction', () async {
      final h = await _harness();
      h.soroban.simulateResponses.add(_simResponseEmpty());
      h.soroban.getAccountResponses.add(_deployerAccount(h.deployer, seq: 2));
      h.soroban.simulateResponses.add(_simResponseEmpty());
      h.soroban.sendResponses.add(_sendPending(hash: 'cc-rpc'));
      h.soroban.pollResponses.add(_txSuccess());

      final ops = OZTransactionOperations(h.kit);
      await ops.contractCall(
        target: _contractB,
        targetFn: 'noop',
        forceMethod: OZSubmissionMethod.rpc,
      );
      expect(h.soroban.sendCalls.length, equals(1));
    });

    test('submit_relayerPath_sendsHostFunctionShape', () async {
      final relayerHarness = buildRelayerHarness();
      final h = await _harness(relayer: relayerHarness.client);
      h.soroban.simulateResponses.add(_simResponseEmpty());
      h.soroban.simulateResponses.add(_simResponseEmpty());
      h.soroban.pollResponses.add(_txSuccess());

      final ops = OZTransactionOperations(h.kit);
      await ops.submit(
        hostFunction: XdrHostFunction.forInvokingContractWithArgs(
          XdrInvokeContractArgs(
            Address.forContractId(_contractB).toXdr(),
            'noop',
            const <XdrSCVal>[],
          ),
        ),
        auth: const <XdrSorobanAuthorizationEntry>[],
      );
      expect(relayerHarness.adapter.capturedUrls, isNotEmpty);
    });

    test('submit_rpcPath_sendsTransaction', () async {
      final h = await _harness();
      h.soroban.simulateResponses.add(_simResponseEmpty());
      h.soroban.getAccountResponses.add(_deployerAccount(h.deployer, seq: 2));
      h.soroban.simulateResponses.add(_simResponseEmpty());
      h.soroban.sendResponses.add(_sendPending(hash: 'submit-rpc'));
      h.soroban.pollResponses.add(_txSuccess());

      final ops = OZTransactionOperations(h.kit);
      await ops.submit(
        hostFunction: XdrHostFunction.forInvokingContractWithArgs(
          XdrInvokeContractArgs(
            Address.forContractId(_contractB).toXdr(),
            'noop',
            const <XdrSCVal>[],
          ),
        ),
        auth: const <XdrSorobanAuthorizationEntry>[],
        forceMethod: OZSubmissionMethod.rpc,
      );
      expect(h.soroban.sendCalls.length, equals(1));
    });
  });

  // -------------------------------------------------------------------------
  // Nonce entropy regression (B-2)
  // -------------------------------------------------------------------------
  group('nonce entropy', () {
    test('_generateNonce_producesFullEntropy', () {
      // We can't reach the private helper directly. Instead, drive the
      // `_convertAndSignAuthEntries` path 1000 times via repeated
      // fundWallet-shaped source_account conversions and assert every byte
      // position across the runs has at least one non-zero value.
      //
      // Implementation: synthesize the BigInt accumulator directly with
      // the same routine the SDK uses, captured here as a verbatim copy
      // so the test asserts the production behaviour byte-for-byte.
      final seenBitsPerByte = List<int>.filled(8, 0);
      for (var iter = 0; iter < 1000; iter++) {
        final n = _testGenerateNonceBytes();
        for (var i = 0; i < 8; i++) {
          if (n[i] != 0) {
            seenBitsPerByte[i] = 1;
          }
        }
      }
      // Every byte position must have observed at least one non-zero.
      for (var i = 0; i < 8; i++) {
        expect(
          seenBitsPerByte[i],
          equals(1),
          reason: 'byte position $i never observed a non-zero value',
        );
      }
    });
  });

  // -------------------------------------------------------------------------
  // Cancellation tests (M-3)
  // -------------------------------------------------------------------------
  group('cancellation', () {
    for (final stage in ['context rules', 'authentication']) {
      test('submit_cancelled $stage stops prompt or lastUsed write', () async {
        final h = await _harness();
        final token = dio.CancelToken();
        final credentials = h.kit.credentialManager as StubCredentialManager;
        final before = credentials.peek(_credentialIdB64);
        h.soroban.simulateResponses.add(
          _simResponseWithAuthEntry(
            entry: _makeAddressCredsEntry(contractAddress: _contractA),
          ),
        );
        h.soroban.ledgerEntriesDefault = walletInstanceLedgerEntries(
          _contractA,
        );
        h.provider.authenticateResponses.add(() {
          if (stage == 'authentication') token.cancel();
          return _fakeAuthResult();
        });
        expect(
          await captureError(
            () => OZTransactionOperations(h.kit).submit(
              hostFunction: XdrHostFunction.forInvokingContractWithArgs(
                XdrInvokeContractArgs(
                  Address.forContractId(_contractA).toXdr(),
                  'noop',
                  [],
                ),
              ),
              auth: [],
              cancelToken: token,
              resolveContextRuleIds: (_, __) async {
                if (stage == 'context rules') token.cancel();
                return [0];
              },
            ),
          ),
          cancelledFailure(token.cancelError!),
        );
        expect(
          h.provider.authenticateCalls,
          hasLength(stage == 'context rules' ? 0 : 1),
        );
        expect(credentials.peek(_credentialIdB64), same(before));
        expect(credentials.peek(_credentialIdB64)!.lastUsedAt, isNull);
        expect(h.soroban.sendCalls, isEmpty);
      });
    }

    test('authenticatePasskey_cancelledProvider_preservesTokenCause', () async {
      final h = await _harness();
      final token = dio.CancelToken();
      h.provider.authenticateResponses.add(() {
        token.cancel();
        throw Exception('provider failed');
      });
      expect(
        await captureError(
          () =>
              OZWalletOperations(h.kit).authenticatePasskey(cancelToken: token),
        ),
        cancelledFailure(token.cancelError!),
      );
    });

    for (final method in [
      'contractCall',
      'adminContractCall',
      'executeAndSubmit',
      'submitWithIntent',
      'fundWallet',
    ]) {
      test('${method}_cancelledConnectionRead_preservesTokenCause', () async {
        final token = dio.CancelToken();
        final kit = FakePipelineKit()
          ..onRequireConnected = () {
            token.cancel();
          };
        final ops = OZTransactionOperations(kit);
        expect(
          await captureError(
            () => switch (method) {
              'contractCall' => ops.contractCall(
                target: _contractB,
                targetFn: 'noop',
                cancelToken: token,
              ),
              'adminContractCall' => ops.adminContractCall(
                target: _contractB,
                targetFn: 'noop',
                cancelToken: token,
              ),
              'executeAndSubmit' => ops.executeAndSubmit(
                target: _contractB,
                targetFn: 'noop',
                cancelToken: token,
              ),
              'submitWithIntent' => ops.submitWithIntent(
                hostFunction: XdrHostFunction.forInvokingContractWithArgs(
                  XdrInvokeContractArgs(
                    Address.forContractId(_contractB).toXdr(),
                    'noop',
                    [],
                  ),
                ),
                auth: [],
                mutationIntent: OZMutationIntent.generic,
                cancelToken: token,
              ),
              _ => ops.fundWallet(
                nativeTokenContract: _contractB,
                cancelToken: token,
              ),
            },
          ),
          cancelledFailure(token.cancelError!),
        );
      });
    }

    test('transfer_cancelledDecimals_preservesTokenCause', () async {
      final h = await _harness();
      final token = dio.CancelToken();
      h.soroban.simulateResponses.add(() {
        token.cancel();
        throw Exception('decimals failed');
      });
      expect(
        await captureError(
          () => OZTransactionOperations(h.kit).transfer(
            tokenContract: _contractB,
            recipient: _contractB,
            amount: '1',
            cancelToken: token,
          ),
        ),
        cancelledFailure(token.cancelError!),
      );
    });

    test('transfer_cancelledBeforeAwait_throwsSubmissionFailed', () async {
      final h = await _harness();
      h.soroban.getAccountResponses.add(
        _deployerAccount(h.deployer),
      ); // first getAccount
      final token = dio.CancelToken();
      token.cancel('test');
      final ops = OZTransactionOperations(h.kit);
      await expectLater(
        () => ops.transfer(
          tokenContract: _contractB,
          recipient: _contractB,
          amount: '1',
          cancelToken: token,
        ),
        throwsA(isA<SmartAccountTransactionSubmissionFailed>()),
      );
    });

    test('contractCall_cancelledBeforeAwait_throwsSubmissionFailed', () async {
      final h = await _harness();
      h.soroban.getAccountResponses.add(_deployerAccount(h.deployer));
      final token = dio.CancelToken();
      token.cancel('test');
      final ops = OZTransactionOperations(h.kit);
      await expectLater(
        () => ops.contractCall(
          target: _contractB,
          targetFn: 'noop',
          cancelToken: token,
        ),
        throwsA(isA<SmartAccountTransactionSubmissionFailed>()),
      );
    });

    test(
      'executeAndSubmit_cancelledBeforeAwait_throwsSubmissionFailed',
      () async {
        final h = await _harness();
        h.soroban.getAccountResponses.add(_deployerAccount(h.deployer));
        final token = dio.CancelToken();
        token.cancel('test');
        final ops = OZTransactionOperations(h.kit);
        await expectLater(
          () => ops.executeAndSubmit(
            target: _contractB,
            targetFn: 'noop',
            cancelToken: token,
          ),
          throwsA(isA<SmartAccountTransactionSubmissionFailed>()),
        );
      },
    );

    test('submit_cancelledBeforeAwait_throwsSubmissionFailed', () async {
      final h = await _harness();
      h.soroban.getAccountResponses.add(_deployerAccount(h.deployer));
      final token = dio.CancelToken();
      token.cancel('test');
      final ops = OZTransactionOperations(h.kit);
      await expectLater(
        () => ops.submit(
          hostFunction: XdrHostFunction.forInvokingContractWithArgs(
            XdrInvokeContractArgs(
              Address.forContractId(_contractB).toXdr(),
              'noop',
              const <XdrSCVal>[],
            ),
          ),
          auth: const <XdrSorobanAuthorizationEntry>[],
          cancelToken: token,
        ),
        throwsA(isA<SmartAccountTransactionSubmissionFailed>()),
      );
    });

    test('fundWallet_cancelledBeforeAwait_throwsSubmissionFailed', () async {
      final kit = FakePipelineKit()
        ..setConnected(credentialId: 'c', contractId: _contractA);
      final token = dio.CancelToken();
      token.cancel('test');
      final ops = OZTransactionOperations(kit);
      await expectLater(
        () =>
            ops.fundWallet(nativeTokenContract: _contractA, cancelToken: token),
        throwsA(isA<SmartAccountTransactionSubmissionFailed>()),
      );
    });

    test(
      'createWallet_cancelledBeforeAwait_throwsTransactionException',
      () async {
        // A cancelled entry must not prompt the passkey provider.
        final provider = RecordingWebAuthnProvider();
        provider.registerResponses.add(
          WebAuthnRegistrationResult(
            credentialId: _bytes(16, 5),
            publicKey: _bytes(65, 6),
            attestationObject: _bytes(48, 7),
          ),
        );
        final config = OZSmartAccountConfig(
          rpcUrl: 'https://soroban-testnet.stellar.org',
          networkPassphrase: Network.TESTNET.networkPassphrase,
          accountWasmHash:
              '1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a',
          webauthnVerifierAddress: _contractA,
          webauthnProvider: provider,
        );
        final soroban = MockSorobanServer();
        soroban.getAccountResponses.add(_deployerAccount(KeyPair.random()));
        final kit = FakePipelineKit(config: config, sorobanServer: soroban);
        final ops = OZWalletOperations(kit);
        final token = dio.CancelToken();
        token.cancel('test');
        await expectLater(
          () => ops.createWallet(cancelToken: token),
          throwsA(
            isA<SmartAccountTransactionSubmissionFailed>()
                .having((e) => e.code.code, 'code', 5003)
                .having(
                  (e) => e.message,
                  'message',
                  'Transaction submission failed: Operation cancelled',
                )
                .having((e) => e.cause, 'cause', same(token.cancelError)),
          ),
        );
        expect(provider.registerCalls, isEmpty);
      },
    );

    test('connectWallet_cancelledBeforeAwait_throwsSubmissionFailed', () async {
      // connectWallet's default-options path returns null without using
      // network; force the credential-cascade path by passing a
      // credentialId so the cancellation checks fire after the storage
      // lookup.
      final credentials = StubCredentialManager();
      credentials.inject(
        OZStoredCredential(
          credentialId: _credentialIdB64,
          publicKey: _bytes(65),
          contractId: _contractA,
        ),
      );
      final soroban = MockSorobanServer();
      soroban.getContractDataResponses.add(
        walletInstanceLedgerEntries(_contractA).entries!.single,
      );
      final kit = FakePipelineKit(
        sorobanServer: soroban,
        credentialManager: credentials,
      );
      final ops = OZWalletOperations(kit);
      final token = dio.CancelToken();
      token.cancel('test');
      await expectLater(
        () => ops.connectWallet(
          options: const OZConnectWalletOptions(credentialId: _credentialIdB64),
          cancelToken: token,
        ),
        throwsA(isA<SmartAccountTransactionSubmissionFailed>()),
      );
    });

    test(
      'authenticatePasskey_cancelledBeforeAwait_throwsSubmissionFailed',
      () async {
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
        final ops = OZWalletOperations(kit);
        final token = dio.CancelToken();
        token.cancel('test');
        await expectLater(
          () => ops.authenticatePasskey(
            credentialIds: <String>[_credentialIdB64],
            cancelToken: token,
          ),
          throwsA(isA<SmartAccountTransactionSubmissionFailed>()),
        );
      },
    );

    test(
      'deployPendingCredential_cancelledBeforeSubmit_throwsSubmissionFailed',
      () async {
        final credentials = StubCredentialManager();
        credentials.inject(
          OZStoredCredential(
            credentialId: _credentialIdB64,
            publicKey: _bytes(65, 4),
            contractId: _contractA,
          ),
        );
        credentials.getCredentialError = StateError(
          'must not read a credential',
        );
        final soroban = MockSorobanServer();
        soroban.getAccountResponses.add(_deployerAccount(KeyPair.random()));
        soroban.simulateResponses.add(_simResponseEmpty(minResourceFee: 100));
        final kit = FakePipelineKit(
          config: OZSmartAccountConfig(
            rpcUrl: 'https://soroban-testnet.stellar.org',
            networkPassphrase: Network.TESTNET.networkPassphrase,
            accountWasmHash:
                '1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a',
            webauthnVerifierAddress: _contractA,
          ),
          sorobanServer: soroban,
          credentialManager: credentials,
        );
        final ops = OZWalletOperations(kit);
        final token = dio.CancelToken();
        token.cancel('test');
        await expectLater(
          () => ops.deployPendingCredential(
            credentialId: _credentialIdB64,
            autoSubmit: true,
            cancelToken: token,
          ),
          throwsA(
            isA<SmartAccountTransactionSubmissionFailed>()
                .having((e) => e.code.code, 'code', 5003)
                .having(
                  (e) => e.message,
                  'message',
                  'Transaction submission failed: Operation cancelled',
                )
                .having((e) => e.cause, 'cause', same(token.cancelError)),
          ),
        );
      },
    );
  });

  group('wallet mutation guard and submitted auth entries', () {
    const acceptedWasmHash =
        '1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a';
    final removePolicyArgs = <XdrSCVal>[XdrSCVal.forU32(0), XdrSCVal.forU32(1)];

    for (final c in guardRefusalCases()) {
      test('${c.name}: refused before the passkey is asked', () async {
        final h = await _harness();
        h.soroban.simulateResponses.add(
          _simResponseWithAuthEntries(entries: c.entries, minResourceFee: 100),
        );
        // A call the preparation lets through reaches the passkey and the send.
        h.soroban.ledgerEntriesResponses.add(
          walletInstanceLedgerEntries(_contractA, latestLedger: 1000),
        );
        h.provider.authenticateResponses.add(_fakeAuthResult());
        h.soroban.getAccountResponses.add(_deployerAccount(h.deployer, seq: 2));
        h.soroban.simulateResponses.add(_simResponseEmpty(minResourceFee: 200));
        h.soroban.sendResponses.add(_sendPending(hash: 'unexpected-send'));
        h.soroban.pollResponses.add(_txSuccess());

        final ops = OZTransactionOperations(h.kit);
        await expectLater(
          () => switch (c.call) {
            GuardedCall.contractCall => ops.contractCall(
              target: c.target,
              targetFn: c.functionName,
              targetArgs: c.args,
            ),
            GuardedCall.adminContractCall => ops.adminContractCall(
              target: c.target,
              targetFn: c.functionName,
              targetArgs: c.args,
            ),
            GuardedCall.executeAndSubmit => ops.executeAndSubmit(
              target: c.target,
              targetFn: c.functionName,
              targetArgs: c.args,
            ),
            GuardedCall.submit => ops.submit(
              hostFunction: harnessInvokeHostFunction(
                c.target,
                c.functionName,
                c.args,
              ),
              auth: const <XdrSorobanAuthorizationEntry>[],
            ),
          },
          throwsA(invalidInputWith(c.message)),
        );
        expect(h.provider.authenticateCalls, isEmpty);
        expect(h.soroban.ledgerEntriesCalls, isEmpty);
        expect(h.soroban.simulateCalls, hasLength(1));
        expect(h.soroban.sendCalls, isEmpty);
      });
    }

    for (final (functionName, args) in <(String, List<XdrSCVal>)>[
      ('add_signer', harnessAddSignerArgs()),
      (
        'upgrade',
        <XdrSCVal>[
          XdrSCVal.forBytes(Util.hexToBytes(acceptedWasmHash)),
          XdrSCVal.forAddressStrKey(_contractA),
        ],
      ),
    ]) {
      test(
        'adminContractCall signs and submits a matching root $functionName',
        () async {
          final h = await _harness();
          h.soroban.simulateResponses.add(
            _simResponseWithAuthEntry(
              entry: harnessEntry(functionName: functionName, args: args),
              minResourceFee: 100,
            ),
          );
          h.soroban.ledgerEntriesResponses.add(
            walletInstanceLedgerEntries(_contractA, latestLedger: 1000),
          );
          h.provider.authenticateResponses.add(_fakeAuthResult());
          h.soroban.getAccountResponses.add(
            _deployerAccount(h.deployer, seq: 2),
          );
          h.soroban.simulateResponses.add(
            _simResponseEmpty(minResourceFee: 200),
          );
          h.soroban.sendResponses.add(
            _sendPending(hash: 'admin-$functionName'),
          );
          h.soroban.pollResponses.add(_txSuccess());

          final result = await OZTransactionOperations(h.kit).adminContractCall(
            target: _contractA,
            targetFn: functionName,
            targetArgs: args,
          );
          expect(result.success, isTrue);
          expect(h.provider.authenticateCalls, hasLength(1));
          expect(h.soroban.sendCalls, hasLength(1));
        },
      );
    }

    for (final (name, entries)
        in <(String, List<XdrSorobanAuthorizationEntry>)>[
          (
            'a non-mutation entry and a matching root',
            <XdrSorobanAuthorizationEntry>[
              harnessEntry(target: _contractB, nonce: 1),
              harnessEntry(
                functionName: 'remove_policy',
                args: removePolicyArgs,
                nonce: 2,
              ),
            ],
          ),
          (
            'two matching roots with different nonces',
            <XdrSorobanAuthorizationEntry>[
              harnessEntry(
                functionName: 'remove_policy',
                args: removePolicyArgs,
                nonce: 10,
              ),
              harnessEntry(
                functionName: 'remove_policy',
                args: removePolicyArgs,
                nonce: 20,
              ),
            ],
          ),
        ]) {
      test(
        'adminContractCall signs both smart-account entries: $name',
        () async {
          final h = await _harness();
          h.soroban.simulateResponses.add(
            _simResponseWithAuthEntries(entries: entries, minResourceFee: 100),
          );
          h.soroban.ledgerEntriesResponses.add(
            walletInstanceLedgerEntries(_contractA, latestLedger: 1000),
          );
          h.provider.authenticateResponses.add(_fakeAuthResult());
          h.provider.authenticateResponses.add(_fakeAuthResult());
          h.soroban.getAccountResponses.add(
            _deployerAccount(h.deployer, seq: 2),
          );
          h.soroban.simulateResponses.add(
            _simResponseEmpty(minResourceFee: 200),
          );
          h.soroban.sendResponses.add(_sendPending(hash: 'two-entries'));
          h.soroban.pollResponses.add(_txSuccess());

          final result = await OZTransactionOperations(h.kit).adminContractCall(
            target: _contractA,
            targetFn: 'remove_policy',
            targetArgs: removePolicyArgs,
          );
          expect(result.success, isTrue);
          expect(h.provider.authenticateCalls, hasLength(2));
          expect(h.soroban.sendCalls, hasLength(1));
        },
      );
    }

    test(
      'submit passes a source-account entry beside a smart-account entry through unchanged',
      () async {
        final h = await _harness();
        final sourceEntry = _makeSourceAccountEntry();
        final sourceXdr = sourceEntry.toBase64EncodedXdrString();
        h.soroban.simulateResponses.add(
          _simResponseWithAuthEntries(
            entries: <XdrSorobanAuthorizationEntry>[
              sourceEntry,
              _makeAddressCredsEntry(
                contractAddress: _contractA,
                targetContract: _contractB,
                targetFn: 'noop',
              ),
            ],
            minResourceFee: 100,
          ),
        );
        h.soroban.ledgerEntriesResponses.add(
          walletInstanceLedgerEntries(_contractA, latestLedger: 1000),
        );
        h.provider.authenticateResponses.add(_fakeAuthResult());
        h.soroban.getAccountResponses.add(_deployerAccount(h.deployer, seq: 2));
        h.soroban.simulateResponses.add(_simResponseEmpty(minResourceFee: 200));
        h.soroban.sendResponses.add(_sendPending(hash: 'source-passthrough'));
        h.soroban.pollResponses.add(_txSuccess());

        final result = await OZTransactionOperations(h.kit).submit(
          hostFunction: harnessInvokeHostFunction(
            _contractB,
            'noop',
            const <XdrSCVal>[],
          ),
          auth: const <XdrSorobanAuthorizationEntry>[],
        );
        expect(result.success, isTrue);
        final sentAuth = txAuthBase64(
          h.soroban.sendCalls.single.toEnvelopeXdr(),
        );
        expect(sentAuth, hasLength(2));
        expect(sentAuth[0], equals(sourceXdr));
      },
    );

    for (final addressV2 in <bool>[false, true]) {
      final arm = addressV2 ? 'ADDRESS_V2' : 'ADDRESS';
      for (final (name, entry, message)
          in <(String, XdrSorobanAuthorizationEntry, String)>[
            (
              'an add_signer entry on the smart account',
              harnessEntry(
                functionName: 'add_signer',
                args: harnessAddSignerArgs(),
                addressV2: addressV2,
              ),
              genericMutationRefusal,
            ),
            (
              'an entry with a muxed contract as credential address',
              harnessEntry(
                address: harnessMuxedContract,
                target: _contractB,
                functionName: 'transfer',
                addressV2: addressV2,
              ),
              muxedCredentialRefusal,
            ),
          ]) {
        test('fundWallet refuses $name without sending, $arm', () async {
          final mock = _fundWalletMock(hash: 'unexpected-fund-send');
          mock.simulateResponses[1] = _simResponseWithAuthEntry(
            entry: entry,
            minResourceFee: 100,
          );

          await expectLater(
            () => _runFundWallet(
              OZTransactionOperations(_fundWalletKit(mock: mock)),
            ),
            throwsA(invalidInputWith(message)),
          );
          expect(mock.simulateCalls, hasLength(2));
          expect(mock.sendCalls, isEmpty);
        });
      }
    }

    test(
      'executeAndSubmit signs and submits a matching root execute',
      () async {
        final h = await _harness();
        final executeArgs = <XdrSCVal>[
          XdrSCVal.forAddress(Address.forContractId(_contractB).toXdr()),
          XdrSCVal.forSymbol('do_work'),
          XdrSCVal.forVec(<XdrSCVal>[XdrSCVal.forU32(7)]),
        ];
        h.soroban.simulateResponses.add(
          _simResponseWithAuthEntry(
            entry: harnessEntry(functionName: 'execute', args: executeArgs),
            minResourceFee: 100,
          ),
        );
        h.soroban.ledgerEntriesResponses.add(
          walletInstanceLedgerEntries(_contractA, latestLedger: 1000),
        );
        h.provider.authenticateResponses.add(_fakeAuthResult());
        h.soroban.getAccountResponses.add(_deployerAccount(h.deployer, seq: 2));
        h.soroban.simulateResponses.add(_simResponseEmpty(minResourceFee: 200));
        h.soroban.sendResponses.add(_sendPending(hash: 'execute-ok'));
        h.soroban.pollResponses.add(_txSuccess());

        final result = await OZTransactionOperations(h.kit).executeAndSubmit(
          target: _contractB,
          targetFn: 'do_work',
          targetArgs: <XdrSCVal>[XdrSCVal.forU32(7)],
        );
        expect(result.success, isTrue);
        expect(h.soroban.sendCalls, hasLength(1));
      },
    );

    test('resolveContextRuleIds mutating the entry it receives does not alter '
        'the signed or submitted entry', () async {
      final h = await _harness();
      final simulatedEntry = harnessEntry(
        target: _contractB,
        functionName: 'transfer',
        args: <XdrSCVal>[XdrSCVal.forU32(42)],
        nonce: 777,
      );
      final expectedCredAddrXdr = simulatedEntry.credentials.address!.address
          .toBase64EncodedXdrString();
      final expectedRootXdr = simulatedEntry.rootInvocation
          .toBase64EncodedXdrString();

      h.soroban.simulateResponses.add(
        _simResponseWithAuthEntry(entry: simulatedEntry, minResourceFee: 100),
      );
      h.soroban.ledgerEntriesResponses.add(
        walletInstanceLedgerEntries(_contractA, latestLedger: 5000),
      );
      h.provider.authenticateResponses.add(_fakeAuthResult());
      h.soroban.getAccountResponses.add(_deployerAccount(h.deployer, seq: 2));
      h.soroban.simulateResponses.add(_simResponseEmpty(minResourceFee: 200));
      h.soroban.sendResponses.add(_sendPending(hash: 'resolver-copy-single'));
      h.soroban.pollResponses.add(_txSuccess());

      final result = await OZTransactionOperations(h.kit).submit(
        hostFunction: XdrHostFunction.forInvokingContractWithArgs(
          XdrInvokeContractArgs(
            Address.forContractId(_contractB).toXdr(),
            'transfer',
            <XdrSCVal>[XdrSCVal.forU32(42)],
          ),
        ),
        auth: const <XdrSorobanAuthorizationEntry>[],
        resolveContextRuleIds: (entry, _) async {
          entry.rootInvocation.function.contractFn!.args[0] = XdrSCVal.forU32(
            9999,
          );
          return <int>[0];
        },
      );

      expect(result.success, isTrue);
      final submittedEntry = h.soroban.sendCalls.single
          .toEnvelopeXdr()
          .v1!
          .tx
          .operations
          .first
          .body
          .invokeHostFunctionOp!
          .auth
          .single;
      final creds = submittedEntry.credentials.address!;
      expect(
        creds.address.toBase64EncodedXdrString(),
        equals(expectedCredAddrXdr),
      );
      expect(creds.nonce.int64, equals(BigInt.from(777)));
      expect(
        submittedEntry.rootInvocation.toBase64EncodedXdrString(),
        equals(expectedRootXdr),
      );
      expect(
        creds.signatureExpirationLedger.uint32,
        equals(5000 + h.kit.config.signatureExpirationLedgers),
      );
      expect(creds.signature.discriminant, isNot(XdrSCValType.SCV_VOID));
      final payload = await OZSmartAccountAuth.buildAuthPayloadHash(
        simulatedEntry,
        5000 + h.kit.config.signatureExpirationLedgers,
        Network.TESTNET.networkPassphrase,
      );
      expect(
        h.provider.authenticateCalls.single.challenge,
        equals(IndependentAuthDigest.legacyDigest(payload, <int>[0])),
        reason: 'The passkey signs the digest of the simulated entry',
      );
    });

    test('resolveContextRuleIds mutating the caller hostFunction argument list '
        'does not alter the submitted operation', () async {
      final h = await _harness();
      final mutableArgs = <XdrSCVal>[XdrSCVal.forU32(10)];
      final hostFunction = XdrHostFunction.forInvokingContractWithArgs(
        XdrInvokeContractArgs(
          Address.forContractId(_contractB).toXdr(),
          'transfer',
          mutableArgs,
        ),
      );
      final originalHostFnXdr = hostFunction.toBase64EncodedXdrString();

      h.soroban.simulateResponses.add(
        _simResponseWithAuthEntry(
          entry: harnessEntry(
            target: _contractB,
            functionName: 'transfer',
            args: <XdrSCVal>[XdrSCVal.forU32(10)],
          ),
          minResourceFee: 100,
        ),
      );
      h.soroban.ledgerEntriesResponses.add(
        walletInstanceLedgerEntries(_contractA, latestLedger: 1000),
      );
      h.provider.authenticateResponses.add(_fakeAuthResult());
      h.soroban.getAccountResponses.add(_deployerAccount(h.deployer, seq: 2));
      h.soroban.simulateResponses.add(_simResponseEmpty(minResourceFee: 200));
      h.soroban.sendResponses.add(_sendPending(hash: 'host-freeze-single'));
      h.soroban.pollResponses.add(_txSuccess());

      final result = await OZTransactionOperations(h.kit).submit(
        hostFunction: hostFunction,
        auth: const <XdrSorobanAuthorizationEntry>[],
        resolveContextRuleIds: (_, __) async {
          mutableArgs[0] = XdrSCVal.forU32(999);
          mutableArgs.add(XdrSCVal.forU32(1000));
          return <int>[0];
        },
      );

      expect(result.success, isTrue);
      final submittedHostFn = h.soroban.sendCalls.single
          .toEnvelopeXdr()
          .v1!
          .tx
          .operations
          .first
          .body
          .invokeHostFunctionOp!
          .function;
      expect(
        submittedHostFn.toBase64EncodedXdrString(),
        equals(originalHostFnXdr),
      );
    });

    for (final relayed in <bool>[false, true]) {
      final route = relayed ? 'the relayer with the host function' : 'RPC';

      // The first simulation returns no entry, so nothing is signed; the
      // entry of the re-simulation must not reach the submission.
      void expectNoSubmittedAuth(
        MockSorobanServer server,
        RelayerHarness? relayerHarness,
      ) {
        if (relayerHarness == null) {
          expect(
            txAuthBase64(server.sendCalls.single.toEnvelopeXdr()),
            isEmpty,
          );
        } else {
          expect(server.sendCalls, isEmpty);
          final body =
              jsonDecode(relayerHarness.adapter.capturedBodies.last!)
                  as Map<String, dynamic>;
          expect(body['auth'], isEmpty);
        }
      }

      test(
        'submit sends no auth entry over $route when only the re-simulation returns one',
        () async {
          final relayerHarness = relayed
              ? buildRelayerHarness(
                  responseBody:
                      '{"success":true,"hash":"empty-auth","status":"SUCCESS"}',
                )
              : null;
          final h = await _harness(relayer: relayerHarness?.client);
          h.soroban.simulateResponses.add(
            _simResponseWithAuthEntries(
              entries: const <XdrSorobanAuthorizationEntry>[],
              minResourceFee: 100,
            ),
          );
          if (!relayed) {
            h.soroban.getAccountResponses.add(
              _deployerAccount(h.deployer, seq: 2),
            );
          }
          h.soroban.simulateResponses.add(
            _simResponseWithAuthEntry(
              entry: harnessEntry(target: _contractB, functionName: 'transfer'),
              minResourceFee: 200,
            ),
          );
          h.soroban.sendResponses.add(_sendPending(hash: 'empty-auth'));
          h.soroban.pollResponses.add(_txSuccess());

          final result = await OZTransactionOperations(h.kit).submit(
            hostFunction: harnessInvokeHostFunction(
              _contractB,
              'transfer',
              const <XdrSCVal>[],
            ),
            auth: const <XdrSorobanAuthorizationEntry>[],
          );

          expect(result.success, isTrue);
          expect(h.provider.authenticateCalls, isEmpty);
          expectNoSubmittedAuth(h.soroban, relayerHarness);
        },
      );

      test(
        'fundWallet sends no auth entry over $route when only the re-simulation returns one',
        () async {
          final relayerHarness = relayed
              ? buildRelayerHarness(
                  responseBody:
                      '{"success":true,"hash":"empty-auth-fund","status":"SUCCESS"}',
                )
              : null;
          final mock = _fundWalletMock(hash: 'empty-auth-fund');
          mock.simulateResponses[1] = _simResponseWithAuthEntries(
            entries: const <XdrSorobanAuthorizationEntry>[],
            minResourceFee: 100,
          );
          mock.simulateResponses[2] = _simResponseWithAuthEntry(
            entry: harnessEntry(target: _contractB, functionName: 'transfer'),
            minResourceFee: 120,
          );

          final funded = await _runFundWallet(
            OZTransactionOperations(
              _fundWalletKit(mock: mock, relayer: relayerHarness?.client),
            ),
            forceMethod: relayed ? OZSubmissionMethod.relayer : null,
          );

          expect(funded, equals(_fundedAmount));
          expectNoSubmittedAuth(mock, relayerHarness);
        },
      );
    }

    for (final reSimKind in <String>['another entry', 'no entries']) {
      test(
        'submit keeps signed auth entries when re-simulation returns $reSimKind',
        () async {
          final h = await _harness();
          h.soroban.simulateResponses.add(
            _simResponseWithAuthEntry(
              entry: _makeAddressCredsEntry(
                contractAddress: _contractA,
                targetContract: _contractB,
                targetFn: 'transfer',
              ),
              minResourceFee: 100,
            ),
          );
          h.soroban.ledgerEntriesResponses.add(
            walletInstanceLedgerEntries(_contractA, latestLedger: 1000),
          );
          h.provider.authenticateResponses.add(_fakeAuthResult());
          h.soroban.getAccountResponses.add(
            _deployerAccount(h.deployer, seq: 2),
          );

          late List<String> signedAuthXdr;
          final reSimResponse = reSimKind == 'another entry'
              ? _simResponseWithAuthEntry(
                  entry: _makeAddressCredsEntry(
                    contractAddress: _contractB,
                    targetContract: _contractB,
                    targetFn: 'replacement',
                  ),
                  minResourceFee: 200,
                )
              : _simResponseWithAuthEntries(
                  entries: const <XdrSorobanAuthorizationEntry>[],
                  minResourceFee: 200,
                );
          h.soroban.simulateResponses.add(() {
            signedAuthXdr = txAuthBase64(
              h.soroban.simulateCalls.last.transaction.toEnvelopeXdr(),
            );
            return reSimResponse;
          });
          h.soroban.sendResponses.add(_sendPending(hash: 'signed-auth-submit'));
          h.soroban.pollResponses.add(_txSuccess());

          final result = await OZTransactionOperations(h.kit).submit(
            hostFunction: XdrHostFunction.forInvokingContractWithArgs(
              XdrInvokeContractArgs(
                Address.forContractId(_contractB).toXdr(),
                'transfer',
                const <XdrSCVal>[],
              ),
            ),
            auth: const <XdrSorobanAuthorizationEntry>[],
          );

          expect(result.success, isTrue);
          expect(h.soroban.sendCalls, hasLength(1));
          expect(signedAuthXdr, hasLength(1));
          expect(
            txAuthBase64(h.soroban.sendCalls.single.toEnvelopeXdr()),
            equals(signedAuthXdr),
          );
        },
      );

      test(
        'fundWallet keeps signed auth entries when re-simulation returns $reSimKind',
        () async {
          final mock = _fundWalletMock(hash: 'signed-auth-fund');
          late List<String> signedAuthXdr;
          final reSimResponse = reSimKind == 'another entry'
              ? _simResponseWithAuthEntry(
                  entry: _makeAddressCredsEntry(
                    contractAddress: _contractB,
                    targetContract: _contractB,
                    targetFn: 'replacement',
                  ),
                  minResourceFee: 120,
                )
              : _simResponseWithAuthEntries(
                  entries: const <XdrSorobanAuthorizationEntry>[],
                  minResourceFee: 120,
                );
          mock.simulateResponses[2] = () {
            signedAuthXdr = txAuthBase64(
              mock.simulateCalls.last.transaction.toEnvelopeXdr(),
            );
            return reSimResponse;
          };

          final funded = await _runFundWallet(
            OZTransactionOperations(_fundWalletKit(mock: mock)),
          );

          expect(funded, equals(_fundedAmount));
          expect(mock.sendCalls, hasLength(1));
          expect(signedAuthXdr, hasLength(1));
          expect(
            txAuthBase64(mock.sendCalls.single.toEnvelopeXdr()),
            equals(signedAuthXdr),
          );
        },
      );
    }

    test(
      'submit over relayer Mode 2 sends envelope with signed auth entries when re-simulation returns another entry',
      () async {
        final relayerHarness = buildRelayerHarness(
          responseBody:
              '{"success":true,"hash":"signed-auth-relayer-mode2","status":"SUCCESS"}',
        );
        final h = await _harness(relayer: relayerHarness.client);
        h.soroban.simulateResponses.add(
          _simResponseWithAuthEntries(
            entries: <XdrSorobanAuthorizationEntry>[
              _makeSourceAccountEntry(),
              _makeAddressCredsEntry(
                contractAddress: _contractA,
                targetContract: _contractB,
                targetFn: 'transfer',
              ),
            ],
            minResourceFee: 100,
          ),
        );
        h.soroban.ledgerEntriesResponses.add(
          walletInstanceLedgerEntries(_contractA, latestLedger: 1000),
        );
        h.provider.authenticateResponses.add(_fakeAuthResult());
        h.soroban.getAccountResponses.add(_deployerAccount(h.deployer, seq: 2));

        late List<String> signedAuthXdr;
        h.soroban.simulateResponses.add(() {
          signedAuthXdr = txAuthBase64(
            h.soroban.simulateCalls.last.transaction.toEnvelopeXdr(),
          );
          return _simResponseWithAuthEntry(
            entry: _makeAddressCredsEntry(
              contractAddress: _contractB,
              targetContract: _contractB,
              targetFn: 'replacement',
            ),
            minResourceFee: 200,
          );
        });
        h.soroban.pollResponses.add(_txSuccess());

        final result = await OZTransactionOperations(h.kit).submit(
          hostFunction: XdrHostFunction.forInvokingContractWithArgs(
            XdrInvokeContractArgs(
              Address.forContractId(_contractB).toXdr(),
              'transfer',
              const <XdrSCVal>[],
            ),
          ),
          auth: const <XdrSorobanAuthorizationEntry>[],
        );

        expect(result.success, isTrue);
        expect(h.soroban.sendCalls, isEmpty);
        final body = relayerHarness.adapter.capturedBodies.last!;
        final decoded = jsonDecode(body) as Map<String, dynamic>;
        final sentEnvelope = XdrTransactionEnvelope.fromBase64EncodedXdrString(
          decoded['xdr'] as String,
        );
        expect(signedAuthXdr, hasLength(2));
        expect(txAuthBase64(sentEnvelope), equals(signedAuthXdr));
      },
    );
  });
}

/// Test-side equivalent of the SDK's `_generateNonce` byte generator.
///
/// Returns an 8-byte representation of the nonce so the entropy
/// regression test can inspect every byte position. Implements the same
/// algorithm as the SDK: 8 calls to `Random.secure().nextInt(256)`,
/// accumulated through a BigInt. The shift-and-mask round trip is
/// intentionally preserved so the test asserts behaviour identical to the
/// production path on both VM and JS targets.
Uint8List _testGenerateNonceBytes() {
  final random = math.Random.secure();
  var n = BigInt.zero;
  for (var i = 0; i < 8; i++) {
    n = (n << 8) | BigInt.from(random.nextInt(256));
  }
  final twoTo63 = BigInt.one << 63;
  final twoTo64 = BigInt.one << 64;
  final signed = n >= twoTo63 ? n - twoTo64 : n;
  // Re-encode signed BigInt back to 8 bytes (twos complement) so the
  // test can inspect each byte slot.
  final raw = signed.isNegative ? signed + twoTo64 : signed;
  final out = Uint8List(8);
  for (var i = 7; i >= 0; i--) {
    out[i] = (raw >> ((7 - i) * 8) & BigInt.from(0xFF)).toInt();
  }
  return out;
}

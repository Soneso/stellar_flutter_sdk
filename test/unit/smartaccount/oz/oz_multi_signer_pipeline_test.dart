// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/src/smartaccount/oz/oz_submission_routing.dart';
import 'package:stellar_flutter_sdk/src/smartaccount/oz/oz_validation.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../../soroban/simulation_contract_error_fixtures.dart';
import 'oz_auth_digest_fixtures.dart';
import 'oz_pipeline_fixtures.dart';
import 'oz_signing_harness.dart';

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

SimulateTransactionResponse _simResponseWithAuthEntry({
  required XdrSorobanAuthorizationEntry entry,
  int? minResourceFee,
}) {
  return _simResponseWithAuthEntries(
    entries: <XdrSorobanAuthorizationEntry>[entry],
    minResourceFee: minResourceFee,
  );
}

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

SimulateTransactionResponse _simResponseEmpty({int? minResourceFee}) {
  final r = SimulateTransactionResponse(<String, dynamic>{});
  r.results = <SimulateTransactionResult>[];
  r.minResourceFee = minResourceFee;
  return r;
}

GetLatestLedgerResponse _latestLedger(int sequence) {
  final r = GetLatestLedgerResponse(<String, dynamic>{});
  r.sequence = sequence;
  return r;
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

XdrSorobanAuthorizationEntry _makeAddressCredsEntry(String contractAddress) {
  final invokeArgs = XdrInvokeContractArgs(
    Address.forContractId(contractAddress).toXdr(),
    'noop',
    const <XdrSCVal>[],
  );
  final invocation = XdrSorobanAuthorizedInvocation(
    XdrSorobanAuthorizedFunction.forInvokeContractArgs(invokeArgs),
    <XdrSorobanAuthorizedInvocation>[],
  );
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

WebAuthnAuthenticationResult _fakeAuthResult({Uint8List? credentialIdBytes}) {
  final credIdBytes =
      credentialIdBytes ??
      base64Url.decode(base64Url.normalize(_credentialIdB64));
  final sig = Uint8List.fromList(<int>[
    0x30,
    0x44,
    0x02,
    0x20,
    ..._bytes(32, 1),
    0x02,
    0x20,
    ..._bytes(32, 2),
  ]);
  return WebAuthnAuthenticationResult(
    credentialId: credIdBytes,
    authenticatorData: _bytes(37, 3),
    clientDataJSON: utf8.encode(
      '{"type":"webauthn.get","challenge":"abc","origin":"https://test"}',
    ),
    signature: sig,
  );
}

Account _deployerAccount(KeyPair deployer, {int seq = 1}) {
  return Account(deployer.accountId, BigInt.from(seq));
}

Uint8List _passkeyKeyData() {
  final pk = Uint8List(65);
  pk[0] = 0x04;
  for (var i = 1; i < 65; i++) pk[i] = (4 + i) & 0xFF;
  final credIdBytes = base64Url.decode(base64Url.normalize(_credentialIdB64));
  return Uint8List(pk.length + credIdBytes.length)
    ..setRange(0, pk.length, pk)
    ..setRange(pk.length, pk.length + credIdBytes.length, credIdBytes);
}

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
    deployerSigner: deployerSigner,
  );
  final credentials = StubCredentialManager();
  final stored = OZStoredCredential(
    credentialId: _credentialIdB64,
    publicKey: _bytes(65, 4),
    contractId: _contractA,
  );
  credentials.inject(stored);
  final storage = OZInMemoryStorageAdapter();
  await storage.save(stored);
  final kit = FakePipelineKit(
    config: config,
    sorobanServer: soroban,
    deployer: deployer,
    credentialManager: credentials,
    storage: storage,
    relayerClient: relayer,
  )..setConnected(credentialId: _credentialIdB64, contractId: _contractA);
  return (
    kit: kit,
    soroban: soroban,
    provider: provider,
    deployer: deployer,
    stored: stored,
  );
}

/// A wallet adapter that always reports it can sign for a specific address
/// and returns a dummy signature.
class _AlwaysSignWallet extends OZExternalWalletAdapter {
  _AlwaysSignWallet(this._address);

  final String _address;

  /// Every base64 preimage handed to [signAuthEntry], in call order. Lets
  /// tests assert what the external wallet is asked to sign.
  final List<String> signedPreimages = <String>[];

  @override
  Future<OZConnectedWallet?> connect() async => OZConnectedWallet(
    address: _address,
    walletId: 'test-wallet',
    walletName: 'Test Wallet',
  );

  @override
  Future<void> disconnect() async {}

  @override
  bool canSignFor(String address) => address == _address;

  @override
  List<OZConnectedWallet> getConnectedWallets() => <OZConnectedWallet>[
    OZConnectedWallet(
      address: _address,
      walletId: 'test-wallet',
      walletName: 'Test Wallet',
    ),
  ];

  @override
  OZConnectedWallet? getWalletForAddress(String address) {
    if (address != _address) return null;
    return OZConnectedWallet(
      address: _address,
      walletId: 'test-wallet',
      walletName: 'Test Wallet',
    );
  }

  @override
  Future<OZSignAuthEntryResult> signAuthEntry(
    String preimageXdr, {
    OZSignAuthEntryOptions? options,
  }) async {
    signedPreimages.add(preimageXdr);
    // Return a dummy 64-byte signature (all zeros) encoded as base64.
    final dummySig = List<int>.filled(64, 0);
    return OZSignAuthEntryResult(
      signedAuthEntry: base64.encode(dummySig),
      signerAddress: _address,
    );
  }
}

void main() {
  for (final kind in ['rpc', 'transport', 'no auth']) {
    test('multi-signer $kind preserves empty data', () async {
      final h = await _harness();
      const cause = FormatException('multi parser failure');
      final response = kind == 'rpc'
          ? SimulateTransactionResponse.fromJson({
              'error': {
                'code': -32004,
                'message': 'queue full',
                'data': {'retry': true},
              },
            })
          : _simResponseEmpty();
      response.events = [errorEvent(3201)];
      h.soroban.simulateResponses.add(kind == 'transport' ? cause : response);
      final e =
          await caught(
                () => OZMultiSignerManager(h.kit).submitWithMultipleSigners(
                  hostFunction: XdrHostFunction.forInvokingContractWithArgs(
                    XdrInvokeContractArgs(
                      Address.forContractId(_contractB).toXdr(),
                      'vote',
                      [],
                    ),
                  ),
                  selectedSigners: [
                    OZSelectedSignerPasskey(keyData: _passkeyKeyData()),
                  ],
                ),
              )
              as SmartAccountTransactionSimulationFailed;
      final reason = kind == 'rpc'
          ? 'Simulation error: queue full'
          : kind == 'no auth'
          ? 'No auth entries returned from simulation'
          : 'Failed to simulate multi-signer transaction: FormatException: multi parser failure';
      expect(e.message, 'Transaction simulation failed: $reason');
      expect(
        e.toString(),
        'SmartAccountException [5001]: Transaction simulation failed: $reason${kind == 'transport' ? ' (caused by: FormatException: multi parser failure)' : ''}',
      );
      expect(e.cause, kind == 'transport' ? same(cause) : isNull);
      expect(e.diagnosticEventsXdr, isEmpty);
      expect(e.reportedContractError, isNull);
      expect(h.soroban.sendCalls, isEmpty);
    });
  }

  for (final name in [...captureNames.take(4), 'rpc']) {
    for (final resimulate in [false, true]) {
      test('multiple signers $name resimulate=$resimulate', () async {
        final response = SimulateTransactionResponse.fromJson(
          name == 'rpc'
              ? {
                  'error': {'code': -32004, 'message': 'queue full'},
                }
              : jsonDecode(
                  File(
                    'test/fixtures/simulation_contract_error/$name-response.json',
                  ).readAsStringSync(),
                ),
        );
        if (name == 'rpc') response.events = [errorEvent(3201)];
        final c = name == 'rpc'
            ? SimulationErrorCase('RPC failure', 'queue full', [])
            : capturedCase(name, response);
        final h = await _harness();
        if (resimulate) {
          h.soroban.simulateResponses.add(
            _simResponseWithAuthEntry(
              entry: _makeAddressCredsEntry(_contractA),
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
        }
        h.soroban.simulateResponses.add(response);
        final e = await caught(
          () => OZMultiSignerManager(h.kit).submitWithMultipleSigners(
            hostFunction: XdrHostFunction.forInvokingContractWithArgs(
              XdrInvokeContractArgs(
                Address.forContractId(_contractB).toXdr(),
                'vote',
                [],
              ),
            ),
            selectedSigners: [
              OZSelectedSignerPasskey(keyData: _passkeyKeyData()),
            ],
          ),
        );
        expectSmartFailure(
          e,
          c,
          resimulate
              ? 'Transaction simulation failed: Re-simulation error: '
              : 'Transaction simulation failed: Simulation error: ',
        );
        expect(h.soroban.sendCalls, isEmpty);
      });
    }
  }

  group('OZMultiSignerManager - passkey signing pipeline', () {
    test('passkey_fullPipeline_success', () async {
      final h = await _harness();

      // Initial simulation returns one auth entry targeting the smart account.
      h.soroban.simulateResponses.add(
        _simResponseWithAuthEntry(
          entry: _makeAddressCredsEntry(_contractA),
          minResourceFee: 100,
        ),
      );
      h.soroban.ledgerEntriesResponses.add(
        walletInstanceLedgerEntries(_contractA, latestLedger: 1000),
      );
      // WebAuthn provider returns a valid auth result.
      h.provider.authenticateResponses.add(_fakeAuthResult());
      // Re-simulate after signing.
      h.soroban.getAccountResponses.add(_deployerAccount(h.deployer, seq: 2));
      h.soroban.simulateResponses.add(_simResponseEmpty(minResourceFee: 200));
      // Submit + poll.
      h.soroban.sendResponses.add(_sendPending(hash: 'multi-hash'));
      h.soroban.pollResponses.add(_txSuccess(ledger: 9999));

      final manager = OZMultiSignerManager(h.kit);
      final hostFn = XdrHostFunction.forInvokingContractWithArgs(
        XdrInvokeContractArgs(
          Address.forContractId(_contractB).toXdr(),
          'vote',
          const <XdrSCVal>[],
        ),
      );

      final keyData = _passkeyKeyData();
      // Also provide credentialIdBytes to cover the allowCredentials branch.
      final credentialIdBytes = base64Url.decode(
        base64Url.normalize(_credentialIdB64),
      );
      final result = await manager.submitWithMultipleSigners(
        hostFunction: hostFn,
        selectedSigners: <OZSelectedSigner>[
          OZSelectedSignerPasskey(
            keyData: keyData,
            credentialIdBytes: credentialIdBytes,
            transports: const <String>['internal'],
          ),
        ],
      );

      expect(result.success, isTrue);
      expect(result.hash, equals('multi-hash'));
      expect(h.provider.authenticateCalls, hasLength(1));
    });

    test('the submission reports its hash and outcome through the '
        'multi-signer pipeline', () async {
      final h = await _harness();
      h.soroban.simulateResponses.add(
        _simResponseWithAuthEntry(
          entry: _makeAddressCredsEntry(_contractA),
          minResourceFee: 100,
        ),
      );
      h.soroban.ledgerEntriesResponses.add(
        walletInstanceLedgerEntries(_contractA, latestLedger: 1000),
      );
      h.provider.authenticateResponses.add(_fakeAuthResult());
      h.soroban.getAccountResponses.add(_deployerAccount(h.deployer, seq: 2));
      h.soroban.simulateResponses.add(_simResponseEmpty(minResourceFee: 200));
      h.soroban.sendResponses.add(_sendPending(hash: 'multi-hash'));
      h.soroban.pollResponses.add(_txSuccess(ledger: 9999));
      final submitted = <String>[];
      final outcomes = <OZSubmissionOutcome>[];

      await OZMultiSignerManager(h.kit).submitWithMultipleSignersWithIntent(
        hostFunction: XdrHostFunction.forInvokingContractWithArgs(
          XdrInvokeContractArgs(
            Address.forContractId(_contractB).toXdr(),
            'vote',
            const <XdrSCVal>[],
          ),
        ),
        selectedSigners: <OZSelectedSigner>[
          OZSelectedSignerPasskey(keyData: _passkeyKeyData()),
        ],
        mutationIntent: OZMutationIntent.generic,
        onSubmitted: submitted.add,
        onOutcome: outcomes.add,
      );

      // The envelope hash before the send, then the hash the RPC answered.
      expect(submitted, [
        testnetHash(h.soroban.sendCalls.single),
        'multi-hash',
      ]);
      expect(
        outcomes.single,
        isA<OZSubmissionKnown>().having((o) => o.hash, 'hash', 'multi-hash'),
      );
    });

    test('passkey_customResolveContextRuleIds_isUsed', () async {
      final h = await _harness();

      h.soroban.simulateResponses.add(
        _simResponseWithAuthEntry(
          entry: _makeAddressCredsEntry(_contractA),
          minResourceFee: 100,
        ),
      );
      h.soroban.ledgerEntriesResponses.add(
        walletInstanceLedgerEntries(_contractA, latestLedger: 500),
      );
      h.provider.authenticateResponses.add(_fakeAuthResult());
      h.soroban.getAccountResponses.add(_deployerAccount(h.deployer, seq: 2));
      h.soroban.simulateResponses.add(_simResponseEmpty(minResourceFee: 150));
      h.soroban.sendResponses.add(_sendPending(hash: 'resolved-hash'));
      h.soroban.pollResponses.add(_txSuccess(ledger: 5000));

      var resolverCalled = false;
      final manager = OZMultiSignerManager(h.kit);
      final hostFn = XdrHostFunction.forInvokingContractWithArgs(
        XdrInvokeContractArgs(
          Address.forContractId(_contractB).toXdr(),
          'vote',
          const <XdrSCVal>[],
        ),
      );

      final keyData = _passkeyKeyData();
      final result = await manager.submitWithMultipleSigners(
        hostFunction: hostFn,
        selectedSigners: <OZSelectedSigner>[
          OZSelectedSignerPasskey(keyData: keyData),
        ],
        resolveContextRuleIds: (entry, idx) async {
          resolverCalled = true;
          return <int>[0];
        },
      );

      expect(result.success, isTrue);
      expect(resolverCalled, isTrue);
    });

    test('multiSignerExecuteAndSubmit_passkeyFullPipeline', () async {
      final h = await _harness();

      h.soroban.simulateResponses.add(
        _simResponseWithAuthEntry(
          entry: _makeAddressCredsEntry(_contractA),
          minResourceFee: 100,
        ),
      );
      h.soroban.ledgerEntriesResponses.add(
        walletInstanceLedgerEntries(_contractA, latestLedger: 800),
      );
      h.provider.authenticateResponses.add(_fakeAuthResult());
      h.soroban.getAccountResponses.add(_deployerAccount(h.deployer, seq: 2));
      h.soroban.simulateResponses.add(_simResponseEmpty(minResourceFee: 120));
      h.soroban.sendResponses.add(_sendPending(hash: 'exec-hash'));
      h.soroban.pollResponses.add(_txSuccess(ledger: 8001));

      final manager = OZMultiSignerManager(h.kit);
      final keyData = _passkeyKeyData();

      final result = await manager.multiSignerExecuteAndSubmit(
        target: _contractB,
        targetFn: 'execute_me',
        selectedSigners: <OZSelectedSigner>[
          OZSelectedSignerPasskey(keyData: keyData),
        ],
      );

      expect(result.success, isTrue);
      expect(result.hash, equals('exec-hash'));
    });

    test('multiSignerTransfer_passkeyFullPipeline', () async {
      final h = await _harness();

      h.soroban.simulateResponses.add(
        _simResponseWithAuthEntry(
          entry: _makeAddressCredsEntry(_contractA),
          minResourceFee: 100,
        ),
      );
      h.soroban.ledgerEntriesResponses.add(
        walletInstanceLedgerEntries(_contractA, latestLedger: 300),
      );
      h.provider.authenticateResponses.add(_fakeAuthResult());
      h.soroban.getAccountResponses.add(_deployerAccount(h.deployer, seq: 2));
      h.soroban.simulateResponses.add(_simResponseEmpty(minResourceFee: 80));
      h.soroban.sendResponses.add(_sendPending(hash: 'transfer-hash'));
      h.soroban.pollResponses.add(_txSuccess(ledger: 3001));

      final manager = OZMultiSignerManager(h.kit);
      final keyData = _passkeyKeyData();

      final result = await manager.multiSignerTransfer(
        tokenContract: _contractB,
        recipient: 'GAAZI4TCR3TY5OJHCTJC2A4QSY6CJWJH5IAJTGKIN2ER7LBNVKOCCWN7',
        amount: '10',
        decimals: 7,
        selectedSigners: <OZSelectedSigner>[
          OZSelectedSignerPasskey(keyData: keyData),
        ],
      );

      expect(result.success, isTrue);
    });

    test('walletSigner_authEntryForWalletAddress_signsEntry', () async {
      // When simulation returns an auth entry pointing at the wallet signer's
      // G-address, the pipeline routes to _signWalletAddressAuthEntry
      // (lines 368-380 in oz_multi_signer_manager.dart).
      final walletAddress =
          'GAAZI4TCR3TY5OJHCTJC2A4QSY6CJWJH5IAJTGKIN2ER7LBNVKOCCWN7';
      final walletAdapter = _AlwaysSignWallet(walletAddress);

      // Build an auth entry with ADDRESS credentials for the wallet address.
      final walletAddrXdr = Address.forAccountId(walletAddress).toXdr();
      final invokeArgs = XdrInvokeContractArgs(
        Address.forContractId(_contractB).toXdr(),
        'noop',
        const <XdrSCVal>[],
      );
      final invocation = XdrSorobanAuthorizedInvocation(
        XdrSorobanAuthorizedFunction.forInvokeContractArgs(invokeArgs),
        <XdrSorobanAuthorizedInvocation>[],
      );
      final placeholderSig = XdrSCVal(XdrSCValType.SCV_VOID);
      final addressCreds = XdrSorobanAddressCredentials(
        walletAddrXdr,
        XdrInt64(BigInt.from(0)),
        XdrUint32(0),
        placeholderSig,
      );
      final walletEntry = XdrSorobanAuthorizationEntry(
        XdrSorobanCredentials.forAddressCredentials(addressCreds),
        invocation,
      );
      final entryXdr = walletEntry.toBase64EncodedXdrString();

      final deployer = KeyPair.random();
      final mock = MockSorobanServer();
      final simResp = SimulateTransactionResponse(<String, dynamic>{});
      simResp.results = <SimulateTransactionResult>[
        SimulateTransactionResult('', <String>[entryXdr]),
      ];
      mock.simulateResponses.add(simResp);
      mock.latestLedgerResponses.add(_latestLedger(200));
      mock.getAccountResponses.add(_deployerAccount(deployer, seq: 2));
      mock.simulateResponses.add(_simResponseEmpty(minResourceFee: 60));
      mock.sendResponses.add(_sendPending(hash: 'wallet-addr-hash'));
      mock.pollResponses.add(_txSuccess(ledger: 2001));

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
      );
      kit.setExternalWallet(walletAdapter);
      kit.setConnected(credentialId: _credentialIdB64, contractId: _contractA);

      final manager = OZMultiSignerManager(kit);
      final result = await manager.submitWithMultipleSigners(
        hostFunction: XdrHostFunction.forInvokingContractWithArgs(
          XdrInvokeContractArgs(
            Address.forContractId(_contractB).toXdr(),
            'noop',
            const <XdrSCVal>[],
          ),
        ),
        selectedSigners: <OZSelectedSigner>[
          OZSelectedSignerWallet(walletAddress),
        ],
      );

      expect(result.success, isTrue);
    });

    test('walletSigner_smartAccountAuthEntry_signsViaCheckAuth', () async {
      // When a wallet signer participates in signing a smart-account auth entry,
      // lines 482-536 execute (wallet produces __check_auth delegated entry).
      final walletAddress =
          'GAAZI4TCR3TY5OJHCTJC2A4QSY6CJWJH5IAJTGKIN2ER7LBNVKOCCWN7';
      final walletAdapter = _AlwaysSignWallet(walletAddress);

      final h = await _harness();
      // Smart-account auth entry (points at _contractA, the connected contract).
      h.soroban.simulateResponses.add(
        _simResponseWithAuthEntry(
          entry: _makeAddressCredsEntry(_contractA),
          minResourceFee: 100,
        ),
      );
      h.soroban.ledgerEntriesResponses.add(
        walletInstanceLedgerEntries(_contractA, latestLedger: 600),
      );
      h.provider.authenticateResponses.add(_fakeAuthResult());
      h.soroban.getAccountResponses.add(_deployerAccount(h.deployer, seq: 2));
      h.soroban.simulateResponses.add(_simResponseEmpty(minResourceFee: 80));
      h.soroban.sendResponses.add(_sendPending(hash: 'wallet-sa-hash'));
      h.soroban.pollResponses.add(_txSuccess(ledger: 6001));

      h.kit.setExternalWallet(walletAdapter);

      final keyData = _passkeyKeyData();
      final manager = OZMultiSignerManager(h.kit);
      final result = await manager.submitWithMultipleSigners(
        hostFunction: XdrHostFunction.forInvokingContractWithArgs(
          XdrInvokeContractArgs(
            Address.forContractId(_contractB).toXdr(),
            'vote',
            const <XdrSCVal>[],
          ),
        ),
        selectedSigners: <OZSelectedSigner>[
          OZSelectedSignerPasskey(keyData: keyData),
          OZSelectedSignerWallet(walletAddress),
        ],
      );

      expect(result.success, isTrue);
    });

    test(
      'walletSigner_authEntryForUnmatchedAddress_throwsSigningFailed',
      () async {
        // When auth entry address is neither the smart-account contract nor
        // a wallet signer address, line 382 throws SmartAccountTransactionSigningFailed.
        final walletAddress =
            'GAAZI4TCR3TY5OJHCTJC2A4QSY6CJWJH5IAJTGKIN2ER7LBNVKOCCWN7';
        final unmatchedAddress =
            'GDAT5HWTGIU4TSSZ4752OUC4SABDLTLZFRPZUJ3D6LKBNEPA7V2CIG54';
        final walletAdapter = _AlwaysSignWallet(walletAddress);

        // Auth entry for an address not in selectedSigners.
        final addrXdr = Address.forAccountId(unmatchedAddress).toXdr();
        final invArgs = XdrInvokeContractArgs(
          Address.forContractId(_contractB).toXdr(),
          'noop',
          const <XdrSCVal>[],
        );
        final inv = XdrSorobanAuthorizedInvocation(
          XdrSorobanAuthorizedFunction.forInvokeContractArgs(invArgs),
          <XdrSorobanAuthorizedInvocation>[],
        );
        final addrCreds = XdrSorobanAddressCredentials(
          addrXdr,
          XdrInt64(BigInt.from(0)),
          XdrUint32(0),
          XdrSCVal(XdrSCValType.SCV_VOID),
        );
        final entry = XdrSorobanAuthorizationEntry(
          XdrSorobanCredentials.forAddressCredentials(addrCreds),
          inv,
        );

        final deployer = KeyPair.random();
        final mock = MockSorobanServer();
        final simResp = SimulateTransactionResponse(<String, dynamic>{});
        simResp.results = <SimulateTransactionResult>[
          SimulateTransactionResult('', <String>[
            entry.toBase64EncodedXdrString(),
          ]),
        ];
        mock.simulateResponses.add(simResp);
        mock.latestLedgerResponses.add(_latestLedger(50));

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
        );
        kit.setExternalWallet(walletAdapter);
        kit.setConnected(
          credentialId: _credentialIdB64,
          contractId: _contractA,
        );

        final manager = OZMultiSignerManager(kit);
        await expectLater(
          () => manager.submitWithMultipleSigners(
            hostFunction: XdrHostFunction.forInvokingContractWithArgs(
              XdrInvokeContractArgs(
                Address.forContractId(_contractB).toXdr(),
                'noop',
                const <XdrSCVal>[],
              ),
            ),
            selectedSigners: <OZSelectedSigner>[
              OZSelectedSignerWallet(
                walletAddress,
              ), // wallet signs walletAddress entries
              // but the auth entry points to unmatchedAddress - no match
            ],
          ),
          throwsA(isA<SmartAccountTransactionSigningFailed>()),
        );
      },
    );

    test(
      'walletSigner_withSourceAccountEntry_passthroughWithoutWalletSign',
      () async {
        // When the only selected signer is a wallet signer and all auth entries
        // are source-account type (not targeting a wallet address), the entries
        // pass through unsigned. The wallet signer's address is added to the
        // smartAccountSigners list for context-rule resolution (lines 339-340).
        final sourceAccountEntry = XdrSorobanAuthorizationEntry(
          XdrSorobanCredentials.forSourceAccount(),
          XdrSorobanAuthorizedInvocation(
            XdrSorobanAuthorizedFunction.forInvokeContractArgs(
              XdrInvokeContractArgs(
                Address.forContractId(_contractB).toXdr(),
                'noop',
                const <XdrSCVal>[],
              ),
            ),
            <XdrSorobanAuthorizedInvocation>[],
          ),
        );
        final entryXdr = sourceAccountEntry.toBase64EncodedXdrString();

        final deployer = KeyPair.random();
        final mock = MockSorobanServer();
        final simResp = SimulateTransactionResponse(<String, dynamic>{});
        simResp.results = <SimulateTransactionResult>[
          SimulateTransactionResult('', <String>[entryXdr]),
        ];
        mock.simulateResponses.add(simResp);
        mock.latestLedgerResponses.add(_latestLedger(100));

        // Re-simulate.
        mock.getAccountResponses.add(_deployerAccount(deployer, seq: 2));
        mock.simulateResponses.add(_simResponseEmpty(minResourceFee: 50));

        // submit + poll.
        final sendResp = SendTransactionResponse(<String, dynamic>{});
        sendResp.hash = 'wallet-hash';
        sendResp.status = SendTransactionResponse.STATUS_PENDING;
        mock.sendResponses.add(sendResp);
        mock.pollResponses.add(_txSuccess(ledger: 200));

        // A wallet adapter that can sign for the wallet address.
        final walletAddress =
            'GAAZI4TCR3TY5OJHCTJC2A4QSY6CJWJH5IAJTGKIN2ER7LBNVKOCCWN7';
        final walletAdapter = _AlwaysSignWallet(walletAddress);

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
        );
        kit.setExternalWallet(walletAdapter);
        kit.setConnected(
          credentialId: _credentialIdB64,
          contractId: _contractA,
        );

        final manager = OZMultiSignerManager(kit);
        final result = await manager.submitWithMultipleSigners(
          hostFunction: XdrHostFunction.forInvokingContractWithArgs(
            XdrInvokeContractArgs(
              Address.forContractId(_contractB).toXdr(),
              'noop',
              const <XdrSCVal>[],
            ),
          ),
          selectedSigners: <OZSelectedSigner>[
            OZSelectedSignerWallet(walletAddress),
          ],
        );

        expect(result.success, isTrue);
      },
    );

    test('ed25519Signer_fullPipeline_signsSmartAccountEntry', () async {
      // Full pipeline with Ed25519 signer + smart-account auth entry.
      // Covers lines 688-736 in oz_multi_signer_manager.dart.
      final extManager = OZExternalSignerManager(
        networkPassphrase: Network.TESTNET.networkPassphrase,
      );
      final rawSeed = Uint8List.fromList(List<int>.generate(32, (i) => i + 20));
      final publicKey = extManager.addEd25519FromRawKey(
        secretKeyBytes: rawSeed,
        verifierAddress: _contractA,
      );

      final deployer = KeyPair.random();
      final mock = MockSorobanServer();
      // Smart-account auth entry targeting _contractA (the connected contract).
      mock.simulateResponses.add(
        _simResponseWithAuthEntry(
          entry: _makeAddressCredsEntry(_contractA),
          minResourceFee: 100,
        ),
      );
      mock.ledgerEntriesResponses.add(
        walletInstanceLedgerEntries(_contractA, latestLedger: 300),
      );
      // Re-simulate after signing.
      mock.getAccountResponses.add(_deployerAccount(deployer, seq: 2));
      mock.simulateResponses.add(_simResponseEmpty(minResourceFee: 80));
      mock.sendResponses.add(_sendPending(hash: 'ed25519-sa-hash'));
      mock.pollResponses.add(_txSuccess(ledger: 3001));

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
        externalSigners: extManager,
      );
      kit.setConnected(credentialId: _credentialIdB64, contractId: _contractA);

      final manager = OZMultiSignerManager(kit);
      final result = await manager.submitWithMultipleSigners(
        hostFunction: XdrHostFunction.forInvokingContractWithArgs(
          XdrInvokeContractArgs(
            Address.forContractId(_contractB).toXdr(),
            'noop',
            const <XdrSCVal>[],
          ),
        ),
        selectedSigners: <OZSelectedSigner>[
          OZSelectedSignerEd25519(
            verifierAddress: _contractA,
            publicKey: publicKey,
          ),
        ],
        // Use a custom resolver returning rule ID 0.
        resolveContextRuleIds: (entry, idx) async => <int>[0],
      );

      expect(result.success, isTrue);
    });

    test('ed25519Signer_hoist_executes_lines341_345', () async {
      // When an OZSelectedSignerEd25519 is in selectedSigners, the hoist loop
      // at lines 341-345 in oz_multi_signer_manager.dart executes.
      // The Ed25519 signing path requires a matching signer in extManager.
      final extManager = OZExternalSignerManager(
        networkPassphrase: Network.TESTNET.networkPassphrase,
      );
      final rawSeed = Uint8List.fromList(List<int>.generate(32, (i) => i + 10));
      final publicKey = extManager.addEd25519FromRawKey(
        secretKeyBytes: rawSeed,
        verifierAddress: _contractA,
      );

      final deployer = KeyPair.random();
      final mock = MockSorobanServer();
      // Source-account entry passes through; no smart-account entry to sign.
      final sourceAccountEntry = XdrSorobanAuthorizationEntry(
        XdrSorobanCredentials.forSourceAccount(),
        XdrSorobanAuthorizedInvocation(
          XdrSorobanAuthorizedFunction.forInvokeContractArgs(
            XdrInvokeContractArgs(
              Address.forContractId(_contractB).toXdr(),
              'noop',
              const <XdrSCVal>[],
            ),
          ),
          <XdrSorobanAuthorizedInvocation>[],
        ),
      );
      mock.simulateResponses.add(
        _simResponseWithAuthEntry(
          entry: sourceAccountEntry,
          minResourceFee: 100,
        ),
      );
      mock.latestLedgerResponses.add(_latestLedger(500));
      mock.getAccountResponses.add(_deployerAccount(deployer, seq: 2));
      mock.simulateResponses.add(_simResponseEmpty(minResourceFee: 80));
      mock.sendResponses.add(_sendPending(hash: 'ed25519-hash'));
      mock.pollResponses.add(_txSuccess(ledger: 5001));

      final config = OZSmartAccountConfig(
        rpcUrl: 'https://soroban-testnet.stellar.org',
        networkPassphrase: Network.TESTNET.networkPassphrase,
        accountWasmHash:
            '1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a',
        webauthnVerifierAddress: _contractA,
        // No webauthnProvider: source-account entries don't need passkey signing.
      );
      final kit = FakePipelineKit(
        config: config,
        sorobanServer: mock,
        deployer: deployer,
        externalSigners: extManager,
      );
      kit.setConnected(credentialId: _credentialIdB64, contractId: _contractA);

      final manager = OZMultiSignerManager(kit);
      final result = await manager.submitWithMultipleSigners(
        hostFunction: XdrHostFunction.forInvokingContractWithArgs(
          XdrInvokeContractArgs(
            Address.forContractId(_contractB).toXdr(),
            'noop',
            const <XdrSCVal>[],
          ),
        ),
        selectedSigners: <OZSelectedSigner>[
          OZSelectedSignerEd25519(
            verifierAddress: _contractA,
            publicKey: publicKey,
          ),
        ],
      );

      expect(result.success, isTrue);
    });

    test('sourceAccountEntry_passesThrough', () async {
      final h = await _harness();

      // Simulation returns a SOURCE_ACCOUNT entry (not our contract).
      final sourceAccountEntry = XdrSorobanAuthorizationEntry(
        XdrSorobanCredentials.forSourceAccount(),
        XdrSorobanAuthorizedInvocation(
          XdrSorobanAuthorizedFunction.forInvokeContractArgs(
            XdrInvokeContractArgs(
              Address.forContractId(_contractB).toXdr(),
              'noop',
              const <XdrSCVal>[],
            ),
          ),
          <XdrSorobanAuthorizedInvocation>[],
        ),
      );
      h.soroban.simulateResponses.add(
        _simResponseWithAuthEntry(
          entry: sourceAccountEntry,
          minResourceFee: 100,
        ),
      );
      h.soroban.latestLedgerResponses.add(_latestLedger(100));
      // No WebAuthn needed since source-account entry passes through.
      h.soroban.getAccountResponses.add(_deployerAccount(h.deployer, seq: 2));
      h.soroban.simulateResponses.add(_simResponseEmpty(minResourceFee: 50));
      h.soroban.sendResponses.add(_sendPending(hash: 'pass-thru-hash'));
      h.soroban.pollResponses.add(_txSuccess(ledger: 1001));

      final manager = OZMultiSignerManager(h.kit);
      final keyData = _passkeyKeyData();

      final result = await manager.submitWithMultipleSigners(
        hostFunction: XdrHostFunction.forInvokingContractWithArgs(
          XdrInvokeContractArgs(
            Address.forContractId(_contractB).toXdr(),
            'noop',
            const <XdrSCVal>[],
          ),
        ),
        selectedSigners: <OZSelectedSigner>[
          OZSelectedSignerPasskey(keyData: keyData),
        ],
      );

      expect(result.success, isTrue);
      // Provider should NOT have been called since entry was source-account.
      expect(h.provider.authenticateCalls, isEmpty);
    });
  });

  group('OZMultiSignerManager - deployer as transaction source', () {
    final noop = XdrHostFunction.forInvokingContractWithArgs(
      XdrInvokeContractArgs(
        Address.forContractId(_contractB).toXdr(),
        'noop',
        const <XdrSCVal>[],
      ),
    );
    final sourceAccountEntry = XdrSorobanAuthorizationEntry(
      XdrSorobanCredentials.forSourceAccount(),
      XdrSorobanAuthorizedInvocation(
        XdrSorobanAuthorizedFunction.forInvokeContractArgs(
          XdrInvokeContractArgs(
            Address.forContractId(_contractB).toXdr(),
            'noop',
            const <XdrSCVal>[],
          ),
        ),
        <XdrSorobanAuthorizedInvocation>[],
      ),
    );
    Future<OZTransactionResult> submit(FakePipelineKit kit) =>
        OZMultiSignerManager(kit).submitWithMultipleSigners(
          hostFunction: noop,
          selectedSigners: <OZSelectedSigner>[
            OZSelectedSignerPasskey(keyData: _passkeyKeyData()),
          ],
        );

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
        h.soroban.simulateResponses.addAll([
          _simResponseWithAuthEntry(entry: _makeAddressCredsEntry(_contractA)),
          _simResponseEmpty(minResourceFee: 100),
        ]);
        h.soroban.ledgerEntriesResponses.add(
          walletInstanceLedgerEntries(_contractA),
        );
        h.provider.authenticateResponses.add(_fakeAuthResult());
        h.soroban.pollResponses.add(_txSuccess());

        final result = await submit(h.kit);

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

    test('custom deployer without an account, forced relayer without '
        'relayer: routing error without an account request', () async {
      final h = await _harness();
      h.soroban.getAccountDefault = () => null;
      h.soroban.simulateResponses.addAll([
        _simResponseWithAuthEntry(entry: _makeAddressCredsEntry(_contractA)),
        _simResponseEmpty(minResourceFee: 100),
      ]);
      h.soroban.ledgerEntriesResponses.add(
        walletInstanceLedgerEntries(_contractA),
      );
      h.provider.authenticateResponses.add(_fakeAuthResult());

      final error = await captureError(
        () => OZMultiSignerManager(h.kit).submitWithMultipleSigners(
          hostFunction: noop,
          selectedSigners: <OZSelectedSigner>[
            OZSelectedSignerPasskey(keyData: _passkeyKeyData()),
          ],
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

    for (final kind in signOnlyDeployerKinds) {
      test('$kind, relayer with a source-account entry: refused before the '
          'signing pass', () async {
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
              _makeAddressCredsEntry(_contractA),
              sourceAccountEntry,
            ],
          ),
        );

        final error = await captureError(() => submit(h.kit));

        expect(
          error,
          d.refused(h.deployer.accountId, sourceAuthorization: true),
        );
        expect(h.soroban.simulateCalls, hasLength(1));
        expect(h.soroban.getAccountCalls, isEmpty);
        expect(h.soroban.latestLedgerCallCount, 0);
        expect(h.soroban.ledgerEntriesCalls, isEmpty);
        expect(h.provider.authenticateCalls, isEmpty);
        expect(relayer.adapter.capturedUrls, isEmpty);
      });
    }

    for (final mode2 in [false, true]) {
      final route = mode2 ? 'relayer Mode 2' : 'RPC';
      test('custom deployer, $route: envelope from the fetched account, '
          'signed by the deployer', () async {
        final relayer = mode2 ? buildRelayerHarness() : null;
        final h = await _harness(relayer: relayer?.client);
        h.soroban.simulateResponses.addAll([
          _simResponseWithAuthEntry(entry: sourceAccountEntry),
          _simResponseEmpty(minResourceFee: 100),
        ]);
        h.soroban.latestLedgerDefault = _latestLedger(1000);
        h.soroban.getAccountResponses.add(
          _deployerAccount(h.deployer, seq: 41),
        );
        h.soroban.sendResponses.add(_sendPending(hash: 'envelope'));
        h.soroban.pollResponses.add(_txSuccess());

        final result = await submit(h.kit);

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
          _simResponseWithAuthEntry(entry: sourceAccountEntry),
        );
        h.soroban.latestLedgerDefault = _latestLedger(1000);
        h.soroban.getAccountDefault = () => null;

        final error = await captureError(() => submit(h.kit));

        expect(error, sourceAccountMissing(h.deployer.accountId));
        expect(h.soroban.sendCalls, isEmpty);
        expect(relayer?.adapter.capturedUrls, anyOf(isNull, isEmpty));
      });
    }
  });

  group('OZMultiSignerManager - delegated wallet credential arm', () {
    const walletAddress =
        'GAAZI4TCR3TY5OJHCTJC2A4QSY6CJWJH5IAJTGKIN2ER7LBNVKOCCWN7';

    /// Drives one wallet-only multi-signer submission against a
    /// smart-account auth entry and returns the delegated `__check_auth`
    /// entry the pipeline appended plus the wallet adapter that signed it.
    Future<({XdrSorobanAuthorizationEntry delegated, _AlwaysSignWallet wallet})>
    runWalletSubmission({required bool useUpgradedAuth}) async {
      final deployer = KeyPair.random();
      final mock = MockSorobanServer();
      mock.simulateResponses.add(
        _simResponseWithAuthEntry(
          entry: _makeAddressCredsEntry(_contractA),
          minResourceFee: 100,
        ),
      );
      mock.ledgerEntriesResponses.add(
        walletInstanceLedgerEntries(_contractA, latestLedger: 600),
      );
      mock.getAccountResponses.add(_deployerAccount(deployer, seq: 2));
      mock.simulateResponses.add(_simResponseEmpty(minResourceFee: 80));
      mock.sendResponses.add(_sendPending(hash: 'delegated-arm-hash'));
      mock.pollResponses.add(_txSuccess(ledger: 6001));

      final config = OZSmartAccountConfig(
        rpcUrl: 'https://soroban-testnet.stellar.org',
        networkPassphrase: Network.TESTNET.networkPassphrase,
        accountWasmHash:
            '1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a',
        webauthnVerifierAddress: _contractA,
        useUpgradedAuthForWalletSigners: useUpgradedAuth,
      );
      final wallet = _AlwaysSignWallet(walletAddress);
      final kit = FakePipelineKit(
        config: config,
        sorobanServer: mock,
        deployer: deployer,
      );
      kit.setExternalWallet(wallet);
      kit.setConnected(credentialId: _credentialIdB64, contractId: _contractA);

      final manager = OZMultiSignerManager(kit);
      final result = await manager.submitWithMultipleSigners(
        hostFunction: XdrHostFunction.forInvokingContractWithArgs(
          XdrInvokeContractArgs(
            Address.forContractId(_contractB).toXdr(),
            'vote',
            const <XdrSCVal>[],
          ),
        ),
        selectedSigners: <OZSelectedSigner>[
          OZSelectedSignerWallet(walletAddress),
        ],
      );
      expect(result.success, isTrue);

      final envelope = mock.sendCalls.single.toEnvelopeXdr();
      // ignore: invalid_use_of_internal_member
      final auth =
          envelope.v1!.tx.operations.first.body.invokeHostFunctionOp!.auth;
      final delegated = auth.singleWhere(
        (e) => _entryAddress(e) == walletAddress,
        orElse: () => throw StateError(
          'no delegated entry for $walletAddress in the submitted envelope',
        ),
      );
      return (delegated: delegated, wallet: wallet);
    }

    test('delegatedWalletEntry_defaultConfig_carriesAddressV2', () async {
      final outcome = await runWalletSubmission(useUpgradedAuth: true);

      expect(
        outcome.delegated.credentials.discriminant,
        equals(XdrSorobanCredentialsType.SOROBAN_CREDENTIALS_ADDRESS_V2),
      );
      expect(outcome.delegated.credentials.addressV2, isNotNull);
      expect(
        outcome.delegated.credentials.address,
        isNull,
        reason: 'the legacy arm must be empty on an ADDRESS_V2 entry',
      );
    });

    test('delegatedWalletEntry_optOutConfig_carriesLegacyAddress', () async {
      final outcome = await runWalletSubmission(useUpgradedAuth: false);

      expect(
        outcome.delegated.credentials.discriminant,
        equals(XdrSorobanCredentialsType.SOROBAN_CREDENTIALS_ADDRESS),
      );
      expect(outcome.delegated.credentials.address, isNotNull);
      expect(outcome.delegated.credentials.addressV2, isNull);
    });

    test('delegatedWalletEntry_signerReceivesAddressBoundPreimage', () async {
      final outcome = await runWalletSubmission(useUpgradedAuth: true);

      final preimage = XdrHashIDPreimage.decode(
        XdrDataInputStream(base64Decode(outcome.wallet.signedPreimages.single)),
      );
      expect(
        preimage.discriminant,
        equals(
          XdrEnvelopeType.ENVELOPE_TYPE_SOROBAN_AUTHORIZATION_WITH_ADDRESS,
        ),
      );
      final withAddress = preimage.sorobanAuthorizationWithAddress;
      expect(withAddress, isNotNull);
      expect(
        Address.fromXdr(withAddress!.address).accountId,
        equals(walletAddress),
        reason: 'the signed preimage must bind the delegated wallet address',
      );
    });

    test('delegatedWalletEntry_optOut_signerReceivesLegacyPreimage', () async {
      final outcome = await runWalletSubmission(useUpgradedAuth: false);

      final preimage = XdrHashIDPreimage.decode(
        XdrDataInputStream(base64Decode(outcome.wallet.signedPreimages.single)),
      );
      expect(
        preimage.discriminant,
        equals(XdrEnvelopeType.ENVELOPE_TYPE_SOROBAN_AUTHORIZATION),
      );
      expect(preimage.sorobanAuthorizationWithAddress, isNull);
    });
  });

  group('OZMultiSignerManager - simulation credential-arm request', () {
    const walletAddress =
        'GAAZI4TCR3TY5OJHCTJC2A4QSY6CJWJH5IAJTGKIN2ER7LBNVKOCCWN7';

    /// Drives one wallet-only multi-signer submission with the supplied
    /// [useUpgradedAuth] config value and returns the simulate requests the
    /// manager sent, in call order.
    Future<List<SimulateTransactionRequest>> runSubmission({
      required bool useUpgradedAuth,
    }) async {
      final deployer = KeyPair.random();
      final mock = MockSorobanServer();
      mock.simulateResponses.add(
        _simResponseWithAuthEntry(
          entry: _makeAddressCredsEntry(_contractA),
          minResourceFee: 100,
        ),
      );
      mock.ledgerEntriesResponses.add(
        walletInstanceLedgerEntries(_contractA, latestLedger: 600),
      );
      mock.getAccountResponses.add(_deployerAccount(deployer, seq: 2));
      mock.simulateResponses.add(_simResponseEmpty(minResourceFee: 80));
      mock.sendResponses.add(_sendPending(hash: 'simulation-arm-hash'));
      mock.pollResponses.add(_txSuccess(ledger: 6001));

      final kit = FakePipelineKit(
        config: OZSmartAccountConfig(
          rpcUrl: 'https://soroban-testnet.stellar.org',
          networkPassphrase: Network.TESTNET.networkPassphrase,
          accountWasmHash:
              '1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a',
          webauthnVerifierAddress: _contractA,
          useUpgradedAuth: useUpgradedAuth,
        ),
        sorobanServer: mock,
        deployer: deployer,
      );
      kit.setExternalWallet(_AlwaysSignWallet(walletAddress));
      kit.setConnected(credentialId: _credentialIdB64, contractId: _contractA);

      final result = await OZMultiSignerManager(kit).submitWithMultipleSigners(
        hostFunction: XdrHostFunction.forInvokingContractWithArgs(
          XdrInvokeContractArgs(
            Address.forContractId(_contractB).toXdr(),
            'vote',
            const <XdrSCVal>[],
          ),
        ),
        selectedSigners: <OZSelectedSigner>[
          OZSelectedSignerWallet(walletAddress),
        ],
      );
      expect(result.success, isTrue);
      return mock.simulateCalls;
    }

    test(
      'multiSignerSubmission_optOutConfig_simulateRequestsLegacyEntries',
      () async {
        final calls = await runSubmission(useUpgradedAuth: false);

        expect(calls, hasLength(2));
        for (final call in calls) {
          expect(
            call.getRequestArgs()['useUpgradedAuth'],
            isFalse,
            reason:
                'the initial simulation and the signed re-simulation '
                'must both request legacy entries',
          );
        }
      },
    );

    test(
      'multiSignerSubmission_defaultConfig_simulateRequestsUpgradedEntries',
      () async {
        final calls = await runSubmission(useUpgradedAuth: true);

        expect(calls, hasLength(2));
        for (final call in calls) {
          expect(call.getRequestArgs()['useUpgradedAuth'], isTrue);
        }
      },
    );
  });

  group('OZMultiSignerManager - auth digest scheme', () {
    Future<void> expectEd25519Digest(
      XdrContractExecutable executable,
      Uint8List Function(Uint8List payload) expectedDigest,
    ) async {
      final entry = harnessEntry();
      final run = await runMultiSignerSubmit(
        (_) => <XdrSorobanAuthorizationEntry>[entry],
        harnessInstanceRead(executable),
        ruleIds: const <int>[3],
      );

      expect(run.error, isNull);
      expect(run.result!.success, isTrue);
      expect(run.ed25519.digests, <Uint8List>[
        expectedDigest(await harnessPayload(entry)),
      ]);
      expect(run.server.ledgerEntriesCalls, hasLength(1));
      expect(
        run.server.latestLedgerCallCount,
        0,
        reason: 'The instance read sets the expiration',
      );
    }

    test('an Ed25519 signer of a 0.8.0 wallet signs the preimage digest', () {
      return expectEd25519Digest(
        v080Executable(),
        (payload) => IndependentAuthDigest.preimageDigest(
          harnessWallet,
          payload,
          <int>[3],
        ),
      );
    });

    test('an Ed25519 signer of a legacy wallet signs the 0.7 digest', () {
      return expectEd25519Digest(
        legacyExecutable(),
        (payload) => IndependentAuthDigest.legacyDigest(payload, <int>[3]),
      );
    });

    Future<List<XdrSCVal>> delegatedArgs(
      XdrContractExecutable executable,
      XdrSorobanAuthorizationEntry entry,
    ) async {
      final run = await runMultiSignerSubmit(
        (_) => <XdrSorobanAuthorizationEntry>[entry],
        harnessInstanceRead(executable),
        withEd25519: false,
        withWalletSigner: true,
        ruleIds: const <int>[3],
      );
      expect(run.error, isNull);
      expect(run.result!.success, isTrue);
      return checkAuthArgs(run.wallet.preimages.single);
    }

    test('a wallet signer of a 0.8.0 wallet authorizes the preimage', () async {
      final entry = harnessEntry();
      final args = await delegatedArgs(v080Executable(), entry);
      final expected = IndependentAuthDigest.preimage(
        harnessWallet,
        await harnessPayload(entry),
        <int>[3],
      );
      expect(args.map(scValXdrBase64).toList(), <String>[
        scValXdrBase64(expected),
      ], reason: 'The 0.8 argument is the AuthDigestPreimage map');
    });

    test(
      'a wallet signer of a legacy wallet authorizes the digest bytes',
      () async {
        final entry = harnessEntry();
        final args = await delegatedArgs(legacyExecutable(), entry);
        final expected = XdrSCVal.forBytes(
          IndependentAuthDigest.legacyDigest(await harnessPayload(entry), <int>[
            3,
          ]),
        );
        expect(args.map(scValXdrBase64).toList(), <String>[
          scValXdrBase64(expected),
        ]);
      },
    );

    test('a foreign entry first and a failed instance read: no signer is '
        'asked', () async {
      final run = await runMultiSignerSubmit(
        (walletSigner) => <XdrSorobanAuthorizationEntry>[
          harnessEntry(address: walletSigner, target: _contractB),
          harnessEntry(),
        ],
        harnessInstanceReadError(),
        withWalletSigner: true,
      );

      expect(run.error, isA<SmartAccountTransactionSubmissionFailed>());
      expect(
        run.wallet.preimages,
        isEmpty,
        reason: 'The foreign entry of the wallet signer must not be signed',
      );
      expect(run.ed25519.digests, isEmpty);
      expect(run.server.sendCalls, isEmpty);
    });

    test('a mapped but unlisted build throws code not accepted and asks no '
        'signer', () async {
      final run = await runMultiSignerSubmit(
        (walletSigner) => <XdrSorobanAuthorizationEntry>[
          harnessEntry(address: walletSigner, target: _contractB),
          harnessEntry(),
        ],
        harnessInstanceRead(v080Executable()),
        withWalletSigner: true,
        acceptedWasmHashes: null,
      );

      expect(
        run.error,
        isA<SmartAccountWalletCodeNotAccepted>()
            .having((e) => e.code.code, 'code', 2005)
            .having((e) => e.contractId, 'contractId', harnessWallet)
            .having(
              (e) => e.actualWasmHash,
              'actualWasmHash',
              v080AccountWasmHash,
            ),
      );
      expect(run.wallet.preimages, isEmpty);
      expect(run.ed25519.digests, isEmpty);
      expect(run.server.sendCalls, isEmpty);
    });

    test('without a smart account entry no instance is read', () async {
      final run = await runMultiSignerSubmit(
        (walletSigner) => <XdrSorobanAuthorizationEntry>[
          harnessEntry(address: walletSigner, target: _contractB),
        ],
        _latestLedger(harnessSigningLedger),
        withEd25519: false,
        withWalletSigner: true,
      );

      expect(run.result!.success, isTrue);
      expect(run.server.ledgerEntriesCalls, isEmpty);
      expect(run.server.latestLedgerCallCount, 1);
      expect(run.wallet.preimages, hasLength(1));
    });

    test(
      'an expired rule on chain is left out and the rule valid at the latest ledger signs with the Ed25519 signer',
      () async {
        final entry = harnessEntry();
        final run = await runMultiSignerSubmit(
          (_) => <XdrSorobanAuthorizationEntry>[entry],
          harnessInstanceRead(v080Executable()),
          onChainRules: <XdrSCVal>[
            harnessDefaultRule(0, validUntil: harnessSigningLedger - 1),
            harnessDefaultRule(1, validUntil: harnessSigningLedger),
          ],
        );

        expect(run.error, isNull);
        expect(run.result!.success, isTrue);
        expect(
          run.ed25519.digests,
          <Uint8List>[
            IndependentAuthDigest.preimageDigest(
              harnessWallet,
              await harnessPayload(entry),
              <int>[1],
            ),
          ],
          reason:
              'Rule 0 expired one ledger before the signing read, rule 1 is valid at it',
        );
      },
    );
  });

  group('OZMultiSignerManager - wallet mutation guard and submitted auth entries', () {
    const walletSignerAccount =
        'GAAZI4TCR3TY5OJHCTJC2A4QSY6CJWJH5IAJTGKIN2ER7LBNVKOCCWN7';
    final removePolicyArgs = <XdrSCVal>[XdrSCVal.forU32(0), XdrSCVal.forU32(1)];
    final OZResolveContextRuleIds ruleZero = (_, __) async => <int>[0];

    Future<
      ({
        FakePipelineKit kit,
        MockSorobanServer soroban,
        RecordingWebAuthnProvider provider,
        RecordingEd25519Adapter ed25519,
        _AlwaysSignWallet wallet,
        KeyPair deployer,
        OZSelectedSigner selectedSigner,
      })
    >
    signerKindHarness(String signerKind) async {
      final h = await _harness();
      final ed25519 = RecordingEd25519Adapter();
      final wallet = _AlwaysSignWallet(walletSignerAccount);
      h.kit.setExternalSigners(
        OZExternalSignerManager(
          networkPassphrase: Network.TESTNET.networkPassphrase,
          walletAdapter: wallet,
          ed25519Adapter: ed25519,
        ),
      );
      final OZSelectedSigner selected;
      switch (signerKind) {
        case 'passkey':
          selected = OZSelectedSignerPasskey(keyData: _passkeyKeyData());
        case 'ed25519':
          selected = OZSelectedSignerEd25519(
            verifierAddress: harnessEd25519Verifier,
            publicKey: ed25519.publicKey,
          );
        case 'wallet':
          selected = OZSelectedSignerWallet(walletSignerAccount);
        default:
          throw StateError('Unknown signerKind: $signerKind');
      }
      return (
        kit: h.kit,
        soroban: h.soroban,
        provider: h.provider,
        ed25519: ed25519,
        wallet: wallet,
        deployer: h.deployer,
        selectedSigner: selected,
      );
    }

    for (final signerKind in <String>['passkey', 'ed25519', 'wallet']) {
      for (final c in guardRefusalCases()) {
        test(
          '${c.name}: refused before the $signerKind signer is asked',
          () async {
            final h = await signerKindHarness(signerKind);
            h.soroban.simulateResponses.add(
              _simResponseWithAuthEntries(
                entries: c.entries,
                minResourceFee: 100,
              ),
            );
            // A call the preparation lets through reaches the signer and the
            // send.
            h.soroban.ledgerEntriesResponses.add(
              walletInstanceLedgerEntries(_contractA, latestLedger: 1000),
            );
            if (signerKind == 'passkey') {
              h.provider.authenticateResponses.add(_fakeAuthResult());
            }
            h.soroban.getAccountResponses.add(
              _deployerAccount(h.deployer, seq: 2),
            );
            h.soroban.simulateResponses.add(
              _simResponseEmpty(minResourceFee: 120),
            );
            h.soroban.sendResponses.add(_sendPending(hash: 'unexpected-send'));
            h.soroban.pollResponses.add(_txSuccess());

            final manager = OZMultiSignerManager(h.kit);
            final selectedSigners = <OZSelectedSigner>[h.selectedSigner];
            await expectLater(
              () => switch (c.call) {
                GuardedCall.contractCall => manager.multiSignerContractCall(
                  target: c.target,
                  targetFn: c.functionName,
                  targetArgs: c.args,
                  selectedSigners: selectedSigners,
                  resolveContextRuleIds: ruleZero,
                ),
                GuardedCall.adminContractCall =>
                  manager.multiSignerAdminContractCall(
                    target: c.target,
                    targetFn: c.functionName,
                    targetArgs: c.args,
                    selectedSigners: selectedSigners,
                    resolveContextRuleIds: ruleZero,
                  ),
                GuardedCall.executeAndSubmit =>
                  manager.multiSignerExecuteAndSubmit(
                    target: c.target,
                    targetFn: c.functionName,
                    targetArgs: c.args,
                    selectedSigners: selectedSigners,
                    resolveContextRuleIds: ruleZero,
                  ),
                GuardedCall.submit => manager.submitWithMultipleSigners(
                  hostFunction: harnessInvokeHostFunction(
                    c.target,
                    c.functionName,
                    c.args,
                  ),
                  selectedSigners: selectedSigners,
                  resolveContextRuleIds: ruleZero,
                ),
              },
              throwsA(invalidInputWith(c.message)),
            );
            expect(h.provider.authenticateCalls, isEmpty);
            expect(h.ed25519.digests, isEmpty);
            expect(h.wallet.signedPreimages, isEmpty);
            expect(h.soroban.ledgerEntriesCalls, isEmpty);
            expect(h.soroban.simulateCalls, hasLength(1));
            expect(h.soroban.sendCalls, isEmpty);
          },
        );
      }

      test(
        'multiSignerAdminContractCall signs and submits a matching root mutation with $signerKind signer',
        () async {
          final h = await signerKindHarness(signerKind);
          final args = harnessAddSignerArgs();
          h.soroban.simulateResponses.add(
            _simResponseWithAuthEntry(
              entry: harnessEntry(
                address: _contractA,
                target: _contractA,
                functionName: 'add_signer',
                args: args,
              ),
              minResourceFee: 100,
            ),
          );
          h.soroban.ledgerEntriesResponses.add(
            walletInstanceLedgerEntries(_contractA, latestLedger: 1000),
          );
          if (signerKind == 'passkey') {
            h.provider.authenticateResponses.add(_fakeAuthResult());
          }
          h.soroban.getAccountResponses.add(
            _deployerAccount(h.deployer, seq: 2),
          );
          h.soroban.simulateResponses.add(
            _simResponseEmpty(minResourceFee: 120),
          );
          h.soroban.sendResponses.add(_sendPending(hash: 'admin-$signerKind'));
          h.soroban.pollResponses.add(_txSuccess());

          final result = await OZMultiSignerManager(h.kit)
              .multiSignerAdminContractCall(
                target: _contractA,
                targetFn: 'add_signer',
                targetArgs: args,
                selectedSigners: <OZSelectedSigner>[h.selectedSigner],
                resolveContextRuleIds: ruleZero,
              );

          expect(result.success, isTrue);
          expect(h.soroban.sendCalls, hasLength(1));
          switch (signerKind) {
            case 'passkey':
              expect(h.provider.authenticateCalls, hasLength(1));
            case 'ed25519':
              expect(h.ed25519.digests, hasLength(1));
            case 'wallet':
              expect(h.wallet.signedPreimages, hasLength(1));
          }
        },
      );
    }

    test(
      'a refused smart-account entry after a foreign wallet-signer entry asks no signer at all',
      () async {
        final h = await signerKindHarness('ed25519');
        final foreignEntry = harnessEntry(
          address: walletSignerAccount,
          target: _contractB,
        );
        final refusedSmartAccountEntry = harnessEntry(
          functionName: 'remove_policy',
          args: <XdrSCVal>[XdrSCVal.forU32(0), XdrSCVal.forU32(1)],
        );
        h.soroban.simulateResponses.add(
          _simResponseWithAuthEntries(
            entries: <XdrSorobanAuthorizationEntry>[
              foreignEntry,
              refusedSmartAccountEntry,
            ],
            minResourceFee: 100,
          ),
        );

        await expectLater(
          () => OZMultiSignerManager(h.kit).submitWithMultipleSigners(
            hostFunction: harnessInvokeHostFunction(
              _contractB,
              'noop',
              const <XdrSCVal>[],
            ),
            selectedSigners: <OZSelectedSigner>[
              OZSelectedSignerWallet(walletSignerAccount),
              h.selectedSigner,
            ],
            resolveContextRuleIds: ruleZero,
          ),
          throwsA(invalidInputWith(genericMutationRefusal)),
        );
        expect(h.wallet.signedPreimages, isEmpty);
        expect(h.ed25519.digests, isEmpty);
        expect(h.soroban.ledgerEntriesCalls, isEmpty);
        expect(h.soroban.simulateCalls, hasLength(1));
        expect(h.soroban.sendCalls, isEmpty);
      },
    );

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
        'multiSignerAdminContractCall signs both smart-account entries: $name',
        () async {
          final h = await signerKindHarness('ed25519');
          h.soroban.simulateResponses.add(
            _simResponseWithAuthEntries(entries: entries, minResourceFee: 100),
          );
          h.soroban.ledgerEntriesResponses.add(
            walletInstanceLedgerEntries(_contractA, latestLedger: 1000),
          );
          h.soroban.getAccountResponses.add(
            _deployerAccount(h.deployer, seq: 2),
          );
          h.soroban.simulateResponses.add(
            _simResponseEmpty(minResourceFee: 120),
          );
          h.soroban.sendResponses.add(_sendPending(hash: 'multi-two-entries'));
          h.soroban.pollResponses.add(_txSuccess());

          final result = await OZMultiSignerManager(h.kit)
              .multiSignerAdminContractCall(
                target: _contractA,
                targetFn: 'remove_policy',
                targetArgs: removePolicyArgs,
                selectedSigners: <OZSelectedSigner>[h.selectedSigner],
                resolveContextRuleIds: ruleZero,
              );
          expect(result.success, isTrue);
          expect(h.ed25519.digests, hasLength(2));
          expect(h.soroban.sendCalls, hasLength(1));
        },
      );
    }

    test(
      'submitWithMultipleSigners passes a source-account entry beside a smart-account entry through unchanged',
      () async {
        final h = await signerKindHarness('ed25519');
        final sourceEntry = XdrSorobanAuthorizationEntry(
          XdrSorobanCredentials.forSourceAccount(),
          XdrSorobanAuthorizedInvocation(
            XdrSorobanAuthorizedFunction.forInvokeContractArgs(
              XdrInvokeContractArgs(
                Address.forContractId(_contractB).toXdr(),
                'noop',
                const <XdrSCVal>[],
              ),
            ),
            const <XdrSorobanAuthorizedInvocation>[],
          ),
        );
        final sourceXdr = sourceEntry.toBase64EncodedXdrString();
        h.soroban.simulateResponses.add(
          _simResponseWithAuthEntries(
            entries: <XdrSorobanAuthorizationEntry>[
              sourceEntry,
              harnessEntry(target: _contractB),
            ],
            minResourceFee: 100,
          ),
        );
        h.soroban.ledgerEntriesResponses.add(
          walletInstanceLedgerEntries(_contractA, latestLedger: 1000),
        );
        h.soroban.getAccountResponses.add(_deployerAccount(h.deployer, seq: 2));
        h.soroban.simulateResponses.add(_simResponseEmpty(minResourceFee: 120));
        h.soroban.sendResponses.add(
          _sendPending(hash: 'multi-source-passthrough'),
        );
        h.soroban.pollResponses.add(_txSuccess());

        final result = await OZMultiSignerManager(h.kit)
            .submitWithMultipleSigners(
              hostFunction: harnessInvokeHostFunction(
                _contractB,
                'noop',
                const <XdrSCVal>[],
              ),
              selectedSigners: <OZSelectedSigner>[h.selectedSigner],
              resolveContextRuleIds: ruleZero,
            );
        expect(result.success, isTrue);
        final sentAuth = txAuthBase64(
          h.soroban.sendCalls.single.toEnvelopeXdr(),
        );
        expect(sentAuth, hasLength(2));
        expect(sentAuth[0], equals(sourceXdr));
      },
    );

    test(
      'multiSignerExecuteAndSubmit signs and submits a matching root execute',
      () async {
        final h = await signerKindHarness('ed25519');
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
        h.soroban.getAccountResponses.add(_deployerAccount(h.deployer, seq: 2));
        h.soroban.simulateResponses.add(_simResponseEmpty(minResourceFee: 120));
        h.soroban.sendResponses.add(_sendPending(hash: 'multi-execute-ok'));
        h.soroban.pollResponses.add(_txSuccess());

        final result = await OZMultiSignerManager(h.kit)
            .multiSignerExecuteAndSubmit(
              target: _contractB,
              targetFn: 'do_work',
              targetArgs: <XdrSCVal>[XdrSCVal.forU32(7)],
              selectedSigners: <OZSelectedSigner>[h.selectedSigner],
              resolveContextRuleIds: ruleZero,
            );
        expect(result.success, isTrue);
        expect(h.soroban.sendCalls, hasLength(1));
      },
    );

    test('resolveContextRuleIds mutating the entry it receives does not alter '
        'the signed or submitted entry', () async {
      final h = await signerKindHarness('ed25519');
      final simulatedEntry = harnessEntry(
        target: _contractB,
        functionName: 'transfer',
        args: <XdrSCVal>[XdrSCVal.forU32(42)],
        nonce: 888,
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
      h.soroban.getAccountResponses.add(_deployerAccount(h.deployer, seq: 2));
      h.soroban.simulateResponses.add(_simResponseEmpty(minResourceFee: 120));
      h.soroban.sendResponses.add(_sendPending(hash: 'resolver-copy-multi'));
      h.soroban.pollResponses.add(_txSuccess());

      final result = await OZMultiSignerManager(h.kit)
          .submitWithMultipleSigners(
            hostFunction: XdrHostFunction.forInvokingContractWithArgs(
              XdrInvokeContractArgs(
                Address.forContractId(_contractB).toXdr(),
                'transfer',
                <XdrSCVal>[XdrSCVal.forU32(42)],
              ),
            ),
            selectedSigners: <OZSelectedSigner>[h.selectedSigner],
            resolveContextRuleIds: (entry, _) async {
              entry.rootInvocation.function.contractFn!.args[0] =
                  XdrSCVal.forU32(9999);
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
      expect(creds.nonce.int64, equals(BigInt.from(888)));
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
        h.ed25519.digests.single,
        equals(IndependentAuthDigest.legacyDigest(payload, <int>[0])),
        reason: 'The Ed25519 signer signs the digest of the simulated entry',
      );
    });

    test('resolveContextRuleIds mutating the caller hostFunction argument list '
        'does not alter the submitted operation', () async {
      final h = await signerKindHarness('ed25519');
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
      h.soroban.getAccountResponses.add(_deployerAccount(h.deployer, seq: 2));
      h.soroban.simulateResponses.add(_simResponseEmpty(minResourceFee: 120));
      h.soroban.sendResponses.add(_sendPending(hash: 'host-freeze-multi'));
      h.soroban.pollResponses.add(_txSuccess());

      final result = await OZMultiSignerManager(h.kit)
          .submitWithMultipleSigners(
            hostFunction: hostFunction,
            selectedSigners: <OZSelectedSigner>[h.selectedSigner],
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

    for (final reSimKind in <String>['another entry', 'no entries']) {
      test(
        'submitWithMultipleSigners keeps signed auth entries when re-simulation returns $reSimKind',
        () async {
          final h = await _harness();
          h.soroban.simulateResponses.add(
            _simResponseWithAuthEntry(
              entry: _makeAddressCredsEntry(_contractA),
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
                  entry: _makeAddressCredsEntry(_contractB),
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
          h.soroban.sendResponses.add(_sendPending(hash: 'signed-auth-multi'));
          h.soroban.pollResponses.add(_txSuccess());

          final result = await OZMultiSignerManager(h.kit)
              .submitWithMultipleSigners(
                hostFunction: XdrHostFunction.forInvokingContractWithArgs(
                  XdrInvokeContractArgs(
                    Address.forContractId(_contractB).toXdr(),
                    'vote',
                    const <XdrSCVal>[],
                  ),
                ),
                selectedSigners: <OZSelectedSigner>[
                  OZSelectedSignerPasskey(keyData: _passkeyKeyData()),
                ],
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
    }
  });
}

/// Returns the strkey of the address carried by [entry]'s credentials, or
/// `null` for arms without a top-level address.
String? _entryAddress(XdrSorobanAuthorizationEntry entry) {
  final creds = entry.credentials;
  final XdrSorobanAddressCredentials? inner;
  switch (creds.discriminant) {
    case XdrSorobanCredentialsType.SOROBAN_CREDENTIALS_ADDRESS:
      inner = creds.address;
      break;
    case XdrSorobanCredentialsType.SOROBAN_CREDENTIALS_ADDRESS_V2:
      inner = creds.addressV2;
      break;
    default:
      inner = null;
  }
  if (inner == null) return null;
  final address = Address.fromXdr(inner.address);
  return address.accountId ?? address.contractId;
}

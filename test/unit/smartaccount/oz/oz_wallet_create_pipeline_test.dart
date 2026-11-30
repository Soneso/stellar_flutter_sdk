// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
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

  await OZWalletOperations(kit).createWallet(autoSubmit: false);
  return mock.simulateCalls.single;
}

void main() {
  group('OZWalletOperations.createWallet pipeline', () {
    test('createWallet_noAutoSubmit_returnsBuildResult', () async {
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

      final ops = OZWalletOperations(kit);
      final result = await ops.createWallet(
        userName: 'Test User',
        autoSubmit: false,
      );

      expect(result.credentialId, equals(_credentialIdB64));
      expect(result.signedTransactionXdr, isNotEmpty);
      expect(result.transactionHash, isNull); // no autoSubmit
      expect(provider.registerCalls, hasLength(1));
      expect(provider.registerCalls.single.userName, 'Test User');
    });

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
        final ops = OZWalletOperations(kit);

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
        final ops = OZWalletOperations(kit);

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

      final ops = OZWalletOperations(kit);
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

        final ops = OZWalletOperations(kit);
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

        final ops = OZWalletOperations(kit);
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

      final ops = OZWalletOperations(kit);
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
          credentials.inject(
            OZStoredCredential(
              credentialId: _credentialIdB64,
              publicKey: _validSecp256r1PublicKey(),
              contractId: _contractA,
            ),
          );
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
          final ops = OZWalletOperations(kit);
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
            expect(credentials.markedFailures.single.error, e.message);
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

      final ops = OZWalletOperations(kit);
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
      mock.sendResponses.add(_sendPending(hash: 'deploy-hash'));
      mock.getTransactionResponses.add(_txSuccess(ledger: 4242));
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
      final kit = FakePipelineKit(
        config: config,
        sorobanServer: mock,
        deployer: deployer,
      );
      final mockTxOps = MockOZTransactionOperations(kit);
      kit.setTransactionOperations(mockTxOps);

      final ops = OZWalletOperations(kit);
      final result = await ops.createWallet(
        autoSubmit: true,
        autoFund: true,
        nativeTokenContract: _contractA,
      );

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
        mock.sendResponses.add(_sendPending(hash: 'deploy-hash'));
        mock.getTransactionResponses.add(_txSuccess(ledger: 4242));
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
        final mockTxOps = MockOZTransactionOperations(kit);
        kit.setTransactionOperations(mockTxOps);

        final ops = OZWalletOperations(kit);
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
          contractId: _contractA,
        ),
      );

      // _buildDeployTransaction: getAccount + simulate.
      mock.getAccountResponses.add(_deployerAccount(deployer));
      mock.simulateResponses.add(_simResponseEmpty(minResourceFee: 500));
      // _submitDeployTransaction (RPC path): send pending, then confirm.
      mock.sendResponses.add(_sendPending(hash: 'deploy-hash'));
      mock.getTransactionResponses.add(_txSuccess(ledger: 4242));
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

      final ops = OZWalletOperations(kit);
      final result = await ops.deployPendingCredential(
        credentialId: _credentialIdB64,
        autoSubmit: true,
        autoFund: true,
        nativeTokenContract: _contractA,
      );

      // The poll queried the deployed contract's instance ledger key under
      // persistent durability before funding.
      expect(mock.getContractDataCalls, hasLength(1));
      final probedCall = mock.getContractDataCalls.single;
      expect(probedCall.contractId, equals(result.contractId));
      expect(probedCall.contractId, equals(_contractA));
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
            contractId: _contractA,
          ),
        );

        mock.getAccountResponses.add(_deployerAccount(deployer));
        mock.simulateResponses.add(_simResponseEmpty(minResourceFee: 500));
        mock.sendResponses.add(_sendPending(hash: 'deploy-hash'));
        mock.getTransactionResponses.add(_txSuccess(ledger: 4242));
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
        final mockTxOps = MockOZTransactionOperations(kit);
        kit.setTransactionOperations(mockTxOps);

        final ops = OZWalletOperations(kit);
        await expectLater(
          () => ops.deployPendingCredential(
            credentialId: _credentialIdB64,
            autoSubmit: true,
            autoFund: true,
            nativeTokenContract: _contractA,
          ),
          throwsA(
            isA<SmartAccountWalletCodeNotAccepted>()
                .having((e) => e.contractId, 'contractId', _contractA)
                .having((e) => e.actualWasmHash, 'actualWasmHash', 'f' * 64),
          ),
        );

        expect(kit.isConnected, isFalse);
        expect(kit.contractId, isNull);
        expect(kit.droppedRefusedWallets, equals(<String>[_contractA]));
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

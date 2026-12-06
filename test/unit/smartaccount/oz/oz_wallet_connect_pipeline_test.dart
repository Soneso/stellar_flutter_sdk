// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart' as dio;
import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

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

// P-256 generator point (valid on-curve public key).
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

Uint8List _validSecp256r1PublicKey() {
  final out = Uint8List(65);
  out[0] = 0x04;
  out.setRange(1, 33, _bigIntToBytes(_gx, 32));
  out.setRange(33, 65, _bigIntToBytes(_gy, 32));
  return out;
}

LedgerEntry _fakeLedgerEntry() =>
    walletInstanceLedgerEntries(_contractA).entries!.single;

void main() {
  group('connect cancellation side effects', () {
    for (final stage in [
      'missing restore',
      'refused read',
      'expired',
      'session read',
      'verify',
      'delete',
      'refused clear',
      'connected event',
    ]) {
      test(stage, () async {
        final token = dio.CancelToken();
        final mock = MockSorobanServer();
        final storage = RecordingSessionStorage();
        final provider = RecordingWebAuthnProvider();
        final credentials = StubCredentialManager();
        final kit = FakePipelineKit(
          sorobanServer: mock,
          storage: storage,
          credentialManager: credentials,
        );
        kit.replaceConfig(kit.config.copyWith(webauthnProvider: provider));
        var previous = await connectPrevious(kit, contractId: _contractA);
        final events = <OZSmartAccountEvent>[];
        kit.events.addListener(events.add);
        var options = const OZConnectWalletOptions();
        if (stage == 'missing restore') {
          mock.getContractDataResponses.add(() {
            token.cancel();
            return null;
          });
        } else if (stage == 'refused read' || stage == 'refused clear') {
          mock.getContractDataResponses.add(() {
            if (stage == 'refused read') token.cancel();
            return walletInstanceLedgerEntries(
              _contractA,
              executable: XdrContractExecutable.forWasm(_bytes(32, 99)),
            ).entries!.single;
          });
          if (stage == 'refused clear') {
            storage.onClear = () {
              if (storage.clearAttempts == 1) {
                token.cancel();
                throw Exception('clear failed');
              }
            };
          }
        } else if (stage == 'expired') {
          previous = OZStoredSession(
            credentialId: previous.credentialId,
            contractId: previous.contractId,
            connectedAt: 0,
            expiresAt: 1,
          );
          await storage.saveSession(previous);
          kit.events.on<OZSmartAccountEventSessionExpired>(
            (_) => token.cancel(),
          );
        } else if (stage == 'session read') {
          await storage.clearSession();
          storage.onRead = token.cancel;
          options = const OZConnectWalletOptions(prompt: true);
        } else {
          options = const OZConnectWalletOptions(
            credentialId: _credentialIdB64,
            contractId: _contractA,
          );
          mock.getContractDataResponses.add(() {
            if (stage == 'verify') token.cancel();
            return _fakeLedgerEntry();
          });
          if (stage == 'delete') credentials.onDeleteCredential = token.cancel;
          if (stage == 'connected event') {
            kit.events.on<OZSmartAccountEventWalletConnected>(
              (_) => token.cancel(),
            );
          }
        }
        expect(
          await captureError(
            () => OZWalletOperations(
              kit,
            ).connectWallet(options: options, cancelToken: token),
          ),
          cancelledFailure(token.cancelError!),
        );
        expect(provider.authenticateCalls, isEmpty);
        expect(
          await storage.getSession(),
          stage == 'session read' ? isNull : same(previous),
        );
        if (stage == 'refused clear') {
          expect(storage.clearAttempts, 1);
          await expectLater(
            kit.requireConnected(),
            throwsA(isA<SmartAccountWalletNotConnected>()),
          );
        } else {
          expect(
            (await kit.requireConnected()).credentialId,
            stage == 'connected event' ? _credentialIdB64 : 'previous',
          );
        }
        expect(
          events.whereType<OZSmartAccountEventWalletConnected>(),
          hasLength(stage == 'connected event' ? 1 : 0),
        );
        expect(
          credentials.deletedCredentialIds,
          stage == 'delete' || stage == 'connected event'
              ? [_credentialIdB64]
              : isEmpty,
        );
      });
    }

    test(
      'guard: active token swallows dependency cancellation during deletion',
      () async {
        final token = dio.CancelToken();
        final credentials = StubCredentialManager()
          ..deleteCredentialError = dio.DioException.requestCancelled(
            requestOptions: dio.RequestOptions(),
            reason: 'dependency',
          );
        final mock = MockSorobanServer()
          ..getContractDataResponses.add(_fakeLedgerEntry());
        final kit = FakePipelineKit(
          sorobanServer: mock,
          credentialManager: credentials,
        );
        final result = await OZWalletOperations(kit).connectWallet(
          options: const OZConnectWalletOptions(
            credentialId: _credentialIdB64,
            contractId: _contractA,
          ),
          cancelToken: token,
        );
        expect(result, isA<OZConnectWalletConnected>());
        expect(token.isCancelled, isFalse);
      },
    );
  });

  test('connectWallet_cancelledLookup_preservesTokenCause', () async {
    final token = dio.CancelToken();
    final mock = MockSorobanServer();
    mock.getContractDataResponses.add(() {
      token.cancel();
      throw Exception('lookup failed');
    });
    final kit = FakePipelineKit(sorobanServer: mock);
    expect(
      await captureError(
        () => OZWalletOperations(kit).connectWallet(
          options: const OZConnectWalletOptions(
            credentialId: _credentialIdB64,
            contractId: _contractA,
          ),
          cancelToken: token,
        ),
      ),
      cancelledFailure(token.cancelError!),
    );
  });

  group('OZConnectWalletConnected equality and copyWith', () {
    test('equalInstances_areEqual', () {
      const a = OZConnectWalletConnected(
        credentialId: _credentialIdB64,
        contractId: _contractA,
        restoredFromSession: false,
      );
      const b = OZConnectWalletConnected(
        credentialId: _credentialIdB64,
        contractId: _contractA,
        restoredFromSession: false,
      );
      expect(a, equals(b));
      expect(a.hashCode, equals(b.hashCode));
    });

    test('differentContractId_notEqual', () {
      const a = OZConnectWalletConnected(
        credentialId: _credentialIdB64,
        contractId: _contractA,
        restoredFromSession: false,
      );
      const b = OZConnectWalletConnected(
        credentialId: _credentialIdB64,
        contractId: 'CDLZFC3SYJYDZT7K67VZ75HPJVIEUVNIXF47ZG2FB2RMQQVU2HHGCYSC',
        restoredFromSession: false,
      );
      expect(a == b, isFalse);
    });

    test('copyWith_changesRestoredFromSession', () {
      const original = OZConnectWalletConnected(
        credentialId: _credentialIdB64,
        contractId: _contractA,
        restoredFromSession: false,
      );
      final copy = original.copyWith(restoredFromSession: true);
      expect(copy.restoredFromSession, isTrue);
      expect(copy.contractId, equals(_contractA));
    });
  });

  group('OZConnectWalletResult polymorphism', () {
    test('connected_and_ambiguous_are_different_subtypes', () {
      const connected = OZConnectWalletConnected(
        credentialId: _credentialIdB64,
        contractId: _contractA,
        restoredFromSession: false,
      );
      final ambiguous = OZConnectWalletAmbiguous(
        credentialId: _credentialIdB64,
        candidates: <String>[_contractA],
      );
      expect(connected, isA<OZConnectWalletConnected>());
      expect(ambiguous, isA<OZConnectWalletAmbiguous>());
      expect(connected == ambiguous, isFalse);
    });
  });

  group('OZWalletOperations.connectWallet authentication error paths', () {
    test('webAuthnThrowsGenericException_wrapsAsAuthenticationFailed', () async {
      // When the WebAuthn provider throws a non-WebAuthnException during
      // connectWallet, lines 715-717 wrap it.
      final provider = RecordingWebAuthnProvider();
      provider.authenticateResponses.add(Exception('network error'));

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
        () => ops.connectWallet(
          options: const OZConnectWalletOptions(prompt: true),
        ),
        throwsA(isA<WebAuthnAuthenticationFailed>()),
      );
    });

    test('connectWallet_derivedContractOnChain_returnsConnected', () async {
      // _resolveViaDerivation finds the contract on-chain (lines 725-735).
      // No credential in storage → derivation is tried.
      // The credential manager has no credential → storage lookup returns null.
      // Then derivation is tried: deriveContractAddress + verifyContractExists.
      final provider = RecordingWebAuthnProvider();
      final credIdBytes = base64Url.decode(
        base64Url.normalize(_credentialIdB64),
      );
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
      provider.authenticateResponses.add(
        WebAuthnAuthenticationResult(
          credentialId: credIdBytes,
          authenticatorData: _bytes(37, 3),
          clientDataJSON: utf8.encode(
            '{"type":"webauthn.get","challenge":"abc","origin":"https://test"}',
          ),
          signature: sig,
        ),
      );

      final mock = MockSorobanServer();
      // getContractData returns a LedgerEntry → contract is on-chain (derivation succeeds).
      // Add two entries: one for _resolveViaDerivation, one for _finalizeConnect.
      mock.getContractDataResponses.add(_fakeLedgerEntry());
      mock.getContractDataResponses.add(_fakeLedgerEntry());

      final config = OZSmartAccountConfig(
        rpcUrl: 'https://soroban-testnet.stellar.org',
        networkPassphrase: Network.TESTNET.networkPassphrase,
        accountWasmHash:
            '1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a',
        webauthnVerifierAddress: _contractA,
        webauthnProvider: provider,
      );
      // No credential in storage → storage lookup returns null.
      final kit = FakePipelineKit(config: config, sorobanServer: mock);
      final ops = OZWalletOperations(kit);

      final result = await ops.connectWallet(
        options: const OZConnectWalletOptions(prompt: true),
      );

      expect(result, isNotNull);
      expect(result, isA<OZConnectWalletConnected>());
    });
  });

  group('OZWalletOperations.connectWallet indexer edge cases', () {
    test('indexerReturnsEmpty_throwsWalletNotFound', () async {
      // _resolveViaIndexer with empty candidates → line 1258 throws SmartAccountWalletNotFound.
      final provider = RecordingWebAuthnProvider();
      final credIdBytes = base64Url.decode(
        base64Url.normalize(_credentialIdB64),
      );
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
      provider.authenticateResponses.add(
        WebAuthnAuthenticationResult(
          credentialId: credIdBytes,
          authenticatorData: _bytes(37),
          clientDataJSON: utf8.encode(
            '{"type":"webauthn.get","challenge":"abc"}',
          ),
          signature: sig,
        ),
      );

      final mock = MockSorobanServer();
      // Storage: no credential. Derivation: not on-chain.
      mock.getContractDataResponses.add(null); // derivation check

      // Indexer returns empty contracts.
      final indexerJson = jsonEncode(<String, dynamic>{
        'credentialId': _credentialIdB64,
        'contracts': <Map<String, dynamic>>[],
        'count': 0,
      });
      final indexerHarness = buildIndexerHarness(responseBody: indexerJson);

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
        indexerClient: indexerHarness.client,
      );
      final ops = OZWalletOperations(kit);

      await expectLater(
        () => ops.connectWallet(
          options: const OZConnectWalletOptions(prompt: true),
        ),
        throwsA(isA<SmartAccountWalletNotFound>()),
      );
    });
  });

  group('OZWalletOperations.connectWallet indexer resolution', () {
    test('indexerResolvesOneCandidate_contractOnChain_returnsConnected', () async {
      // _resolveViaIndexer with one candidate that verifies → OZConnectWalletConnected.
      // Covers lines 1262-1265 in oz_wallet_operations.dart.
      final provider = RecordingWebAuthnProvider();
      final credIdBytes = base64Url.decode(
        base64Url.normalize(_credentialIdB64),
      );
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
      provider.authenticateResponses.add(
        WebAuthnAuthenticationResult(
          credentialId: credIdBytes,
          authenticatorData: _bytes(37, 3),
          clientDataJSON: utf8.encode(
            '{"type":"webauthn.get","challenge":"abc","origin":"https://test"}',
          ),
          signature: sig,
        ),
      );

      // No credential in storage → storage lookup returns null.
      // No contract at derived address → derivation returns null.
      // Indexer returns one candidate.
      final mock = MockSorobanServer();
      // Derivation check: getContractData returns null (not at derived address).
      mock.getContractDataResponses.add(null);
      // Indexer verification: getContractData returns LedgerEntry (candidate exists).
      mock.getContractDataResponses.add(_fakeLedgerEntry());
      // _finalizeConnect → _connectWithCredentials → _verifyContractExists.
      mock.getContractDataResponses.add(_fakeLedgerEntry());

      // Indexer returns one candidate matching _contractA.
      final indexerJson = jsonEncode(<String, dynamic>{
        'credentialId': _credentialIdB64,
        'contracts': <Map<String, dynamic>>[
          <String, dynamic>{
            'contract_id': _contractA,
            'context_rule_count': 1,
            'external_signer_count': 1,
            'delegated_signer_count': 0,
            'native_signer_count': 0,
            'first_seen_ledger': 1000,
            'last_seen_ledger': 2000,
            'context_rule_ids': <int>[0],
          },
        ],
        'count': 1,
      });
      final indexerHarness = buildIndexerHarness(responseBody: indexerJson);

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
        indexerClient: indexerHarness.client,
      );
      final ops = OZWalletOperations(kit);

      final result = await ops.connectWallet(
        options: const OZConnectWalletOptions(prompt: true),
      );

      expect(result, isNotNull);
      expect(result, isA<OZConnectWalletConnected>());
      final connected = result as OZConnectWalletConnected;
      expect(connected.contractId, equals(_contractA));
    });
  });

  group('OZWalletOperations.connectWallet session restoration pipeline', () {
    test('validSession_contractOnChain_returnsConnectedFromSession', () async {
      // Restore from a valid non-expired session when the contract is on-chain.
      final storage = OZInMemoryStorageAdapter();
      await storage.saveSession(
        OZStoredSession(
          credentialId: _credentialIdB64,
          contractId: _contractA,
          connectedAt: DateTime.now().millisecondsSinceEpoch,
          expiresAt: DateTime.now().millisecondsSinceEpoch + 60000,
        ),
      );

      final mock = MockSorobanServer();
      // getContractData returns a non-null LedgerEntry → contract is on-chain.
      mock.getContractDataResponses.add(_fakeLedgerEntry());

      final kit = FakePipelineKit(storage: storage, sorobanServer: mock);
      final ops = OZWalletOperations(kit);

      final result = await ops.connectWallet();

      expect(result, isNotNull);
      expect(result, isA<OZConnectWalletConnected>());
      final connected = result as OZConnectWalletConnected;
      expect(connected.contractId, equals(_contractA));
      expect(connected.credentialId, equals(_credentialIdB64));
      expect(connected.restoredFromSession, isTrue);
    });
  });

  group('OZWalletOperations.connectWallet WebAuthn prompt pipeline', () {
    test(
      'promptConnect_credentialFoundInStorage_contractOnChain_returnsConnected',
      () async {
        // Prompt=true + WebAuthn auth → credential found in storage → contract on-chain.
        final credentials = StubCredentialManager();
        final pubKey = _validSecp256r1PublicKey();
        credentials.inject(
          OZStoredCredential(
            credentialId: _credentialIdB64,
            publicKey: pubKey,
            contractId: _contractA,
            deploymentStatus: OZCredentialDeploymentStatus.pending,
            createdAt: 1700000000000,
          ),
        );

        final provider = RecordingWebAuthnProvider();
        final credIdBytes = base64Url.decode(
          base64Url.normalize(_credentialIdB64),
        );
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
        provider.authenticateResponses.add(
          WebAuthnAuthenticationResult(
            credentialId: credIdBytes,
            authenticatorData: _bytes(37, 3),
            clientDataJSON: utf8.encode(
              '{"type":"webauthn.get","challenge":"abc","origin":"https://test"}',
            ),
            signature: sig,
          ),
        );

        final mock = MockSorobanServer();
        // getContractData returns a LedgerEntry (contract is on-chain).
        mock.getContractDataResponses.add(_fakeLedgerEntry());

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
          credentialManager: credentials,
        );
        final ops = OZWalletOperations(kit);

        final result = await ops.connectWallet(
          options: const OZConnectWalletOptions(prompt: true),
        );

        expect(result, isNotNull);
        expect(result, isA<OZConnectWalletConnected>());
        final connected = result as OZConnectWalletConnected;
        expect(connected.contractId, equals(_contractA));
      },
    );
  });

  group('OZWalletOperations.authenticatePasskey edge cases', () {
    test('authThrowsGenericException_wrapsAsAuthenticationFailed', () async {
      // When the WebAuthn provider throws a non-WebAuthnException,
      // lines 872-873 wrap it as WebAuthnAuthenticationFailed.
      final provider = RecordingWebAuthnProvider();
      provider.authenticateResponses.add(Exception('generic auth error'));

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
        () => ops.authenticatePasskey(),
        throwsA(isA<WebAuthnAuthenticationFailed>()),
      );
    });

    test('invalidSignature_throwsValidationException', () async {
      // When the WebAuthn signature is malformed, normalizeSignature throws
      // SmartAccountValidationException which is rethrown via line 906 of oz_wallet_operations.
      final provider = RecordingWebAuthnProvider();
      final credIdBytes = base64Url.decode(
        base64Url.normalize(_credentialIdB64),
      );
      // Invalid DER signature (wrong prefix).
      final invalidSig = Uint8List.fromList(<int>[0xFF, 0x00, 0x01]);

      provider.authenticateResponses.add(
        WebAuthnAuthenticationResult(
          credentialId: credIdBytes,
          authenticatorData: _bytes(37),
          clientDataJSON: utf8.encode(
            '{"type":"webauthn.get","challenge":"abc"}',
          ),
          signature: invalidSig,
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
      final kit = FakePipelineKit(config: config);
      final ops = OZWalletOperations(kit);

      await expectLater(
        () => ops.authenticatePasskey(),
        throwsA(isA<SmartAccountValidationException>()),
      );
    });

    test('credentialIdMismatch_throwsCredentialInvalid', () async {
      // When allowCredentials is specified and the returned credentialId
      // doesn't match, line 892 throws SmartAccountCredentialInvalid.
      final provider = RecordingWebAuthnProvider();
      final requestedCredIdBytes = Uint8List.fromList(<int>[0x01, 0x02, 0x03]);
      final returnedCredIdBytes = Uint8List.fromList(<int>[
        0x99,
        0x98,
      ]); // different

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
      provider.authenticateResponses.add(
        WebAuthnAuthenticationResult(
          credentialId: returnedCredIdBytes, // different from requested
          authenticatorData: _bytes(37),
          clientDataJSON: utf8.encode(
            '{"type":"webauthn.get","challenge":"abc"}',
          ),
          signature: sig,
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
      final kit = FakePipelineKit(config: config);
      final ops = OZWalletOperations(kit);

      // Provide credentialIds to restrict which credential can be returned.
      await expectLater(
        () => ops.authenticatePasskey(
          credentialIds: <String>[base64Url.encode(requestedCredIdBytes)],
        ),
        throwsA(isA<SmartAccountCredentialInvalid>()),
      );
    });
  });

  group('OZWalletOperations.authenticatePasskey', () {
    test('authenticatePasskey_withProvider_success', () async {
      final provider = RecordingWebAuthnProvider();
      final credIdBytes = base64Url.decode(
        base64Url.normalize(_credentialIdB64),
      );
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
      provider.authenticateResponses.add(
        WebAuthnAuthenticationResult(
          credentialId: credIdBytes,
          authenticatorData: _bytes(37, 3),
          clientDataJSON: utf8.encode(
            '{"type":"webauthn.get","challenge":"abc","origin":"https://test"}',
          ),
          signature: sig,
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
      final kit = FakePipelineKit(config: config);
      final ops = OZWalletOperations(kit);

      final result = await ops.authenticatePasskey();

      expect(result.credentialId, equals(_credentialIdB64));
      expect(result.signature, isNotNull);
    });

    test('authenticatePasskey_withCustomChallenge_usesChallenge', () async {
      final provider = RecordingWebAuthnProvider();
      final credIdBytes = base64Url.decode(
        base64Url.normalize(_credentialIdB64),
      );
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
      provider.authenticateResponses.add(
        WebAuthnAuthenticationResult(
          credentialId: credIdBytes,
          authenticatorData: _bytes(37),
          clientDataJSON: utf8.encode(
            '{"type":"webauthn.get","challenge":"xyz","origin":"https://test"}',
          ),
          signature: sig,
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
      final kit = FakePipelineKit(config: config);
      final ops = OZWalletOperations(kit);
      final challenge = _bytes(32, 99);

      final result = await ops.authenticatePasskey(challenge: challenge);

      expect(result.credentialId, equals(_credentialIdB64));
      expect(provider.authenticateCalls.single.challenge, equals(challenge));
    });
  });

  group('OZWalletOperations.connectWallet code identity refusal', () {
    test(
      'connectByCredential_unacceptedCode_throwsLeavesDisconnectedNoSessionAndKeepsCredential',
      () async {
        final credentials = StubCredentialManager();
        credentials.inject(
          OZStoredCredential(
            credentialId: _credentialIdB64,
            publicKey: _validSecp256r1PublicKey(),
            contractId: _contractA,
          ),
        );
        final mock = MockSorobanServer();
        mock.getContractDataResponses.add(
          walletInstanceLedgerEntries(
            _contractA,
            executable: XdrContractExecutable.forWasm(
              Util.hexToBytes('f' * 64),
            ),
          ).entries!.single,
        );
        final storage = OZInMemoryStorageAdapter();
        final kit = FakePipelineKit(
          sorobanServer: mock,
          credentialManager: credentials,
          storage: storage,
        );
        final ops = OZWalletOperations(kit);

        await expectLater(
          () => ops.connectWallet(
            options: const OZConnectWalletOptions(
              credentialId: _credentialIdB64,
            ),
          ),
          throwsA(
            isA<SmartAccountWalletCodeNotAccepted>()
                .having((e) => e.contractId, 'contractId', _contractA)
                .having((e) => e.actualWasmHash, 'actualWasmHash', 'f' * 64),
          ),
        );

        expect(kit.isConnected, isFalse);
        expect(kit.contractId, isNull);
        expect(await storage.getSession(), isNull);
        expect(await credentials.getCredential(_credentialIdB64), isNotNull);
        expect(credentials.deletedCredentialIds, isEmpty);
      },
    );
  });
}

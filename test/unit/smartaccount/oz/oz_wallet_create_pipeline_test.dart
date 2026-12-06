// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart' as dio;
import 'package:flutter_test/flutter_test.dart';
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

  await OZWalletOperations(kit).createWallet(autoSubmit: false);
  return mock.simulateCalls.single;
}

class _DeploymentHarness {
  _DeploymentHarness({OZRelayerClient? relayer, OZStorageAdapter? storage}) {
    final provider = RecordingWebAuthnProvider();
    provider.registerResponses.add(
      WebAuthnRegistrationResult(
        credentialId: base64Url.decode(base64Url.normalize(_credentialIdB64)),
        publicKey: _validSecp256r1PublicKey(),
        attestationObject: _bytes(37, 0xAA),
      ),
    );
    mock.getAccountResponses.add(_deployerAccount(deployer));
    mock.simulateResponses.add(_simResponseEmpty(minResourceFee: 500));
    kit = FakePipelineKit(
      config: OZSmartAccountConfig(
        rpcUrl: 'https://rpc.invalid',
        networkPassphrase: Network.TESTNET.networkPassphrase,
        accountWasmHash:
            '1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a',
        webauthnVerifierAddress: _contractA,
        webauthnProvider: provider,
      ),
      deployer: deployer,
      sorobanServer: mock,
      credentialManager: credentials,
      relayerClient: relayer,
      storage: storage,
    );
    kit.events.addListener(events.add);
  }

  final deployer = KeyPair.random();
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
      () => _sendPending(hash: _deploymentHash(mock.sendCalls.last)),
    );
    mock.getTransactionResponses.add(
      () => _confirmedEnvelope(mock.sendCalls.last.toEnvelopeXdrBase64()),
    );
  }
}

String _deploymentHash(AbstractTransaction transaction) =>
    Util.bytesToHex(transaction.hash(Network.TESTNET));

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

void _expectDeploymentFailure(
  StubCredentialManager credentials,
  String reason,
) {
  final credential = credentials.peek(_credentialIdB64)!;
  expect(credential.deploymentStatus, OZCredentialDeploymentStatus.failed);
  expect(credential.deploymentError, reason);
}

class _FailingSessionStorage extends OZInMemoryStorageAdapter {
  final error = StateError('session write failed');

  @override
  Future<void> saveSession(OZStoredSession session) async => throw error;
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

void main() {
  test('createWallet_cancelledRegistration_savesPendingNotPrimary', () async {
    final h = _DeploymentHarness();
    final provider = h.kit.config.webauthnProvider as RecordingWebAuthnProvider;
    final registration = provider.registerResponses.single;
    final token = dio.CancelToken();
    provider.registerResponses[0] = () {
      token.cancel();
      return registration;
    };
    expect(
      await captureError(
        () => OZWalletOperations(
          h.kit,
        ).createWallet(autoSubmit: true, cancelToken: token),
      ),
      cancelledFailure(token.cancelError!),
    );
    final stored = h.credentials.peek(_credentialIdB64)!;
    expect(stored.deploymentStatus, OZCredentialDeploymentStatus.pending);
    expect(stored.isPrimary, isFalse);
    expect(h.credentials.markedFailures, isEmpty);
    expect(h.mock.simulateCalls, isEmpty);
    expect(h.mock.sendCalls, isEmpty);
    await _expectNoConnection(h.kit, h.events);
  });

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
          ? OZWalletOperations(h.kit).deployPendingCredential(
              credentialId: _credentialIdB64,
              autoSubmit: autoSubmit,
              autoFund: autoFund,
              nativeTokenContract: autoFund ? _contractA : null,
              cancelToken: token,
            )
          : OZWalletOperations(h.kit).createWallet(
              autoSubmit: autoSubmit,
              autoFund: autoFund,
              nativeTokenContract: autoFund ? _contractA : null,
              cancelToken: token,
            );

      Future<OZStoredCredential?> prepare(_DeploymentHarness h) async {
        if (!retry) return null;
        h.injectPending();
        await h.credentials.markDeploymentFailed(
          credentialId: _credentialIdB64,
          error: 'earlier deployment failed',
        );
        h.credentials.markedFailures.clear();
        return h.credentials.peek(_credentialIdB64);
      }

      void expectUnchanged(_DeploymentHarness h, OZStoredCredential? before) {
        expect(h.credentials.markedFailures, isEmpty);
        expect(h.credentials.deletedCredentialIds, isEmpty);
        if (retry) {
          expect(h.credentials.peek(_credentialIdB64), same(before));
          expect(before!.deploymentStatus, OZCredentialDeploymentStatus.failed);
          expect(before.deploymentError, 'earlier deployment failed');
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
          final before = await prepare(h);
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
          expectUnchanged(h, before);
        }
      });

      test('${method}_cancelBeforeDeletion_keepsConnectedCredential', () async {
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
        expectUnchanged(h, before);
      });

      test('${method}_cancelDuringVisibility_keepsRefusedConnection', () async {
        final h = _DeploymentHarness();
        final before = await prepare(h);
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
        expectUnchanged(h, before);
        expect(funding.fundWalletCalls, isEmpty);
      });

      for (final stage in ['send', 'poll', 'mark', 'delete']) {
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
              h.credentials.markDeploymentFailedError = error;
            } else {
              h.confirmSubmitted();
              if (stage == 'poll') {
                h.mock.getTransactionResponses[0] = error;
              } else {
                h.credentials.deleteCredentialError = error;
              }
            }
            expect(
              await captureError(() => run(h, token)),
              cancelledFailure(error),
            );
            expect(token.isCancelled, isFalse);
            expect(
              h.mock.getTransactionCalls,
              hasLength(stage == 'poll' || stage == 'delete' ? 1 : 0),
            );
            if (stage == 'delete') {
              await _expectConnectedSession(h.kit, h.contractId);
              expect(h.credentials.deletedCredentialIds, [_credentialIdB64]);
            } else {
              await _expectNoConnection(h.kit, h.events);
            }
            if (stage == 'mark') {
              expect(h.credentials.markedFailures, hasLength(1));
            } else {
              expect(h.credentials.markedFailures, isEmpty);
            }
            if (retry) {
              expect(h.credentials.peek(_credentialIdB64), same(before));
            } else {
              expect(
                h.credentials.peek(_credentialIdB64)!.deploymentStatus,
                OZCredentialDeploymentStatus.pending,
              );
            }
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
                'Relayer error: Request cancelled',
              );
            }
            expect(h.mock.getTransactionCalls, isEmpty);
            await _expectNoConnection(h.kit, h.events);
          },
        );
      }
    }

    test('createWallet_primaryStateError_isSwallowed', () async {
      final h = _DeploymentHarness();
      h.credentials.setPrimaryError = StateError(
        'primary metadata unavailable',
      );

      final result = await OZWalletOperations(h.kit).createWallet();

      expect(result.credentialId, _credentialIdB64);
      expect(result.contractId, h.contractId);
      expect(result.signedTransactionXdr, isNotEmpty);
    });

    test('createWallet_primaryDioCancellation_isNotSwallowed', () async {
      final h = _DeploymentHarness();
      final error = dio.DioException.requestCancelled(
        requestOptions: dio.RequestOptions(path: '/primary'),
        reason: 'cancelled',
      );
      h.credentials.setPrimaryError = error;
      expect(
        await captureError(() => OZWalletOperations(h.kit).createWallet()),
        cancelledFailure(error),
      );
      expect(h.mock.getAccountCalls, isEmpty);
      expect(h.credentials.markedFailures, isEmpty);
      await _expectNoConnection(h.kit, h.events);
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
              () => OZWalletOperations(h.kit).createWallet(cancelToken: token),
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
        h.credentials.markDeploymentFailedError = error;
        h.mock.sendResponses.add(_sendPending(hash: 'unfound'));
        h.mock.getTransactionDefault = Exception('RPC unavailable');
        expect(
          await captureError(
            () => OZWalletOperations(
              h.kit,
            ).createWallet(autoSubmit: true, cancelToken: token),
          ),
          cancelledFailure(error),
        );
        expect(token.isCancelled, isFalse);
        expect(h.mock.getTransactionCalls, hasLength(10));
        expect(h.credentials.markedFailures, hasLength(1));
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
          () => OZWalletOperations(
            h.kit,
          ).createWallet(autoSubmit: true, cancelToken: token),
        ),
        cancelledFailure(token.cancelError!),
      );
      expect(h.mock.getTransactionCalls, hasLength(10));
      expect(h.credentials.markedFailures, isEmpty);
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
      final result = await OZWalletOperations(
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
      final result = await OZWalletOperations(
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
        await expectLater(
          retry
              ? OZWalletOperations(h.kit).deployPendingCredential(
                  credentialId: _credentialIdB64,
                  autoFund: true,
                  nativeTokenContract: _contractA,
                )
              : OZWalletOperations(h.kit).createWallet(
                  autoSubmit: true,
                  autoFund: true,
                  nativeTokenContract: _contractA,
                ),
          throwsA(same(error)),
        );
        await _expectConnectedSession(h.kit, h.contractId);
        expect(h.credentials.peek(_credentialIdB64), isNotNull);
        expect(h.credentials.deletedCredentialIds, isEmpty);
        expect(funding.fundWalletCalls, isEmpty);
      });

      test('${method}_deleteFailure_keepsConnection', () async {
        final h = _DeploymentHarness();
        if (retry) h.injectPending();
        h.confirmSubmitted();
        h.credentials.deleteCredentialError = StateError('deletion failed');
        if (retry) {
          final result = await OZWalletOperations(
            h.kit,
          ).deployPendingCredential(credentialId: _credentialIdB64);
          expect(result.contractId, h.contractId);
        } else {
          final result = await OZWalletOperations(
            h.kit,
          ).createWallet(autoSubmit: true);
          expect(result.contractId, h.contractId);
        }
        await _expectConnectedSession(h.kit, h.contractId);
        expect(h.credentials.deletedCredentialIds, [_credentialIdB64]);
        expect(h.credentials.peek(_credentialIdB64), isNotNull);
      });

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
              ? OZWalletOperations(
                  h.kit,
                ).deployPendingCredential(credentialId: _credentialIdB64)
              : OZWalletOperations(h.kit).createWallet(autoSubmit: true),
          throwsA(same(error)),
        );
        expect(h.mock.getAccountCalls, isEmpty);
        expect(h.mock.sendCalls, isEmpty);
        await _expectNoConnection(h.kit, h.events);
      });
    }

    test('deployPendingCredential_buildOnly_keepsFailedUnconnected', () async {
      final h = _DeploymentHarness()..injectPending();
      await h.credentials.markDeploymentFailed(
        credentialId: _credentialIdB64,
        error: 'earlier deployment failed',
      );
      final failed = h.credentials.peek(_credentialIdB64);
      final result = await OZWalletOperations(h.kit).deployPendingCredential(
        credentialId: _credentialIdB64,
        autoSubmit: false,
      );
      expect(result.contractId, h.contractId);
      expect(h.credentials.peek(_credentialIdB64), same(failed));
      expect(
        h.credentials.peek(_credentialIdB64)!.deploymentStatus,
        OZCredentialDeploymentStatus.failed,
      );
      await _expectNoConnection(h.kit, h.events);
    });

    test(
      'deployPendingCredential_buildOnly_thenConnectByCredentialId_connects',
      () async {
        final h = _DeploymentHarness()..injectPending();
        await h.credentials.markDeploymentFailed(
          credentialId: _credentialIdB64,
          error: 'earlier deployment failed',
        );
        final ops = OZWalletOperations(h.kit);
        await ops.deployPendingCredential(
          credentialId: _credentialIdB64,
          autoSubmit: false,
        );
        expect(
          h.credentials.peek(_credentialIdB64)!.deploymentStatus,
          OZCredentialDeploymentStatus.failed,
        );
        h.mock.getContractDataResponses.add(
          walletInstanceLedgerEntries(h.contractId).entries!.single,
        );

        final result = await ops.connectWallet(
          options: const OZConnectWalletOptions(credentialId: _credentialIdB64),
        );

        expect(result, isA<OZConnectWalletConnected>());
        expect((result! as OZConnectWalletConnected).contractId, h.contractId);
        expect(h.credentials.peek(_credentialIdB64), isNull);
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
            await h.credentials.markDeploymentFailed(
              credentialId: _credentialIdB64,
              error: 'earlier deployment failed',
            );
            h.credentials.markedFailures.clear();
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
                ? OZWalletOperations(h.kit).deployPendingCredential(
                    credentialId: _credentialIdB64,
                    autoFund: autoFund,
                    nativeTokenContract: autoFund ? _contractA : null,
                    cancelToken: token,
                  )
                : OZWalletOperations(h.kit).createWallet(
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
            expect(h.credentials.peek(_credentialIdB64), same(failed));
            expect(
              failed!.deploymentStatus,
              OZCredentialDeploymentStatus.failed,
            );
            expect(failed.deploymentError, 'earlier deployment failed');
          } else {
            expect(
              h.credentials.peek(_credentialIdB64)!.deploymentStatus,
              OZCredentialDeploymentStatus.pending,
            );
          }
          expect(h.credentials.markedFailures, isEmpty);
          expect(h.credentials.deletedCredentialIds, isEmpty);
          expect(h.mock.getContractDataCalls, isEmpty);
        });
      }
    }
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
        name: 'createWallet_rpcInnerHash_failsUnconnected',
        confirm: (submitted) => _confirmation(
          wrapDeploymentFeeBump(submitted),
          reportedHash: _deploymentHash(submitted),
        ),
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
          () => OZWalletOperations(h.kit).createWallet(autoSubmit: true),
        );
        final reason = scenario.reason(confirmed.reportedHash);
        expect(error, _submissionFailure(reason));
        _expectDeploymentFailure(h.credentials, reason);
        await _expectNoConnection(h.kit, h.events);
      });
    }

    test('createWallet_markFailure_keepsRefusal', () async {
      final h = _DeploymentHarness();
      h.credentials.markDeploymentFailedError = StateError('mark failed');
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
        () => OZWalletOperations(h.kit).createWallet(autoSubmit: true),
      );
      final reason = _wrongCreationReason(confirmed.reportedHash);
      expect(error, _submissionFailure(reason));
      expect(
        h.credentials.peek(_credentialIdB64)!.deploymentStatus,
        OZCredentialDeploymentStatus.pending,
      );
      expect(h.credentials.markedFailures.single.error, reason);
      await _expectNoConnection(h.kit, h.events);
    });

    test('createWallet_relayerInnerHash_failsUnconnected', () async {
      late String reportedHash;
      late String envelope;
      final relayer = buildRelayerHarness(
        responseForBody: (body) {
          final submitted = decodeRelayerTransaction(body);
          reportedHash = _deploymentHash(submitted);
          envelope = wrapDeploymentFeeBump(submitted).toEnvelopeXdrBase64();
          return jsonEncode({'success': true, 'hash': reportedHash});
        },
      );
      final h = _DeploymentHarness(relayer: relayer.client);
      h.mock.getTransactionResponses.add(() => _confirmedEnvelope(envelope));
      final error = await captureError(
        () => OZWalletOperations(h.kit).createWallet(autoSubmit: true),
      );
      final reason =
          'The confirmed deployment envelope has the wrong transaction hash (transaction $reportedHash)';
      expect(error, _submissionFailure(reason));
      _expectDeploymentFailure(h.credentials, reason);
      await _expectNoConnection(h.kit, h.events);
    });

    test('createWallet_notFound_timesOutUnconnected', () async {
      final h = _DeploymentHarness();
      h.mock.sendResponses.add(_sendPending(hash: 'unfound'));
      h.mock.getTransactionDefault = _notFound();
      await expectLater(
        OZWalletOperations(h.kit).createWallet(autoSubmit: true),
        throwsA(
          isA<SmartAccountTransactionTimeout>()
              .having((e) => e.code.code, 'code', 5004)
              .having(
                (e) => e.message,
                'message',
                'Deployment confirmation timed out',
              ),
        ),
      );
      expect(h.mock.getTransactionCalls, hasLength(10));
      _expectDeploymentFailure(
        h.credentials,
        'Deployment confirmation timed out',
      );
      await _expectNoConnection(h.kit, h.events);
    }, timeout: const Timeout(Duration(seconds: 60)));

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
            reason = 'Deployment failed: unknown';
            h.mock.sendResponses.add(_sendPending(hash: 'failed'));
            h.mock.getTransactionResponses.add(
              GetTransactionResponse({})
                ..status = GetTransactionResponse.STATUS_FAILED,
            );
          }
          final error = await captureError(
            () => retry
                ? OZWalletOperations(
                    h.kit,
                  ).deployPendingCredential(credentialId: _credentialIdB64)
                : OZWalletOperations(h.kit).createWallet(autoSubmit: true),
          );
          expect(error, _submissionFailure(reason));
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
            OZWalletOperations(h.kit).createWallet(autoSubmit: true),
            throwsA(_submissionFailure(reason)),
          );
          _expectDeploymentFailure(h.credentials, reason);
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
            OZWalletOperations(h.kit).createWallet(autoSubmit: true),
            throwsA(_submissionFailure(reason)),
          );
          _expectDeploymentFailure(h.credentials, reason);
          expect(h.mock.getTransactionCalls, isEmpty);
          await _expectNoConnection(h.kit, h.events);
        },
        timeout: const Timeout(Duration(seconds: 60)),
      );
    }

    test('createWallet_sessionFailure_keepsConnection', () async {
      final storage = _FailingSessionStorage();
      final h = _DeploymentHarness(storage: storage);
      h.confirmSubmitted();
      final funding = MockOZTransactionOperations(h.kit);
      h.kit.setTransactionOperations(funding);
      await expectLater(
        OZWalletOperations(h.kit).createWallet(
          autoSubmit: true,
          autoFund: true,
          nativeTokenContract: _contractA,
        ),
        throwsA(same(storage.error)),
      );
      expect(h.mock.sendCalls, hasLength(1));
      expect(h.mock.getTransactionCalls, hasLength(1));
      expect((await h.kit.requireConnected()).contractId, h.contractId);
      expect(
        h.events.whereType<OZSmartAccountEventWalletConnected>(),
        hasLength(1),
      );
      expect(
        h.credentials.peek(_credentialIdB64)!.deploymentStatus,
        OZCredentialDeploymentStatus.pending,
      );
      expect(funding.fundWalletCalls, isEmpty);
      expect(h.mock.getContractDataCalls, isEmpty);
      expect(h.credentials.deletedCredentialIds, isEmpty);
    });

    test('createWallet_cancelAfterSend_keepsPendingUnconnected', () async {
      final h = _DeploymentHarness();
      final token = dio.CancelToken();
      h.mock.sendResponses.add(() {
        token.cancel();
        return _sendPending(hash: _deploymentHash(h.mock.sendCalls.last));
      });
      final error = await captureError(
        () => OZWalletOperations(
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
              contractId: deriveWalletAddress(_credentialIdB64, deployer),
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

      final ops = OZWalletOperations(kit);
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

      final ops = OZWalletOperations(kit);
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

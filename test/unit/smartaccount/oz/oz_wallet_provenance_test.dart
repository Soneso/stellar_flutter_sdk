// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart' as dio;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart' as http_testing;
import 'package:stellar_flutter_sdk/src/smartaccount/oz/oz_wallet_provenance.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import 'oz_pipeline_fixtures.dart';

final Uint8List _credentialId = Uint8List.fromList(utf8.encode('birth-key'));

/// One wallet birth: its deployer, creation, RPC and Horizon answers, and a
/// kit with a real context-rule parser.
class _Birth {
  _Birth({OZSmartAccountConfig? config, bool indexer = true})
    : deployer = KeyPair.random() {
    contractId = SmartAccountUtils.deriveContractAddress(
      credentialId: _credentialId,
      deployerPublicKey: deployer.accountId,
      networkPassphrase: Network.TESTNET.networkPassphrase,
    );
    indexerHarness = buildIndexerHarness();
    final parserKit = FakePipelineKit();
    kit = FakePipelineKit(
      config: config,
      sorobanServer: rpc,
      deployer: deployer,
      indexerClient: indexer ? indexerHarness.client : null,
      horizon: StellarSDK('https://horizon.test')
        ..httpClient = http_testing.MockClient((request) async {
          horizonCalls.add(request.url.path);
          return horizonAnswer;
        }),
      contextRuleManager: OZContextRuleManager(parserKit),
    );
  }

  final KeyPair deployer;
  late final String contractId;
  final MockSorobanServer rpc = MockSorobanServer();
  late final IndexerHarness indexerHarness;
  late final FakePipelineKit kit;
  final List<String> horizonCalls = <String>[];
  http.Response horizonAnswer = http.Response('{}', 404);

  OZWalletProvenance get provenance => OZWalletProvenance(kit);

  /// Answers the indexer with [contracts], the wallet's candidate for
  /// [creation] by default.
  void index(
    AbstractTransaction creation, {
    List<Map<String, Object?>>? contracts,
    bool complete = true,
    int indexedThroughLedger = 1000,
    List<String>? reasons,
  }) {
    indexerHarness.adapter.responseBody = indexerAnswer(
      _credentialId,
      contracts:
          contracts ??
          [indexerCandidate(contractId, creationHash: testnetHash(creation))],
      complete: complete,
      indexedThroughLedger: indexedThroughLedger,
      incompleteReasons: reasons,
    );
  }

  Future<OZVerifiedBirth> verify({
    String? localHash,
    Uint8List? publicKey,
    Uint8List? credentialId,
    int latestLedger = 1000,
  }) => provenance.verifyBirth(
    contractId: contractId,
    credentialId: credentialId ?? _credentialId,
    publicKey: publicKey,
    localHash: localHash,
    latestLedger: latestLedger,
  );

  Transaction creation({
    String wasmHash = fakeKitWasmHash,
    List<XdrSCVal>? constructorArgs,
    Uint8List? salt,
    int copies = 1,
    KeyPair? by,
  }) => walletCreation(
    deployer: by ?? deployer,
    credentialId: _credentialId,
    wasmHash: wasmHash,
    constructorArgs: constructorArgs,
    salt: salt,
    copies: copies,
  );
}

Matcher _provenance(SmartAccountWalletProvenanceReason reason) => throwsA(
  isA<SmartAccountWalletProvenanceUnverified>().having(
    (e) => e.reason,
    'reason',
    reason,
  ),
);

final Matcher _ownership = throwsA(
  isA<SmartAccountWalletOwnershipUnverified>(),
);

void main() {
  group('verifyBirth from the indexer claim', () {
    test('a wallet created as the kit creates it verifies', () async {
      final b = _Birth();
      final creation = b.creation();
      b.index(creation);
      b.rpc.getTransactionResponses.add(transactionFound(creation));

      final birth = await b.verify(publicKey: p256GeneratorPublicKey());

      expect(birth.birthWasmHash, fakeKitWasmHash);
      expect(birth.birthSignerKey, p256GeneratorPublicKey());
      expect(b.rpc.getTransactionCalls, [testnetHash(creation)]);
      expect(b.horizonCalls, isEmpty);
    });

    test('a fee bump verifies by its inner and its outer hash', () async {
      for (final inner in [true, false]) {
        final b = _Birth();
        final creation = b.creation();
        final feeBump = wrapDeploymentFeeBump(creation);
        b.index(
          creation,
          contracts: [
            indexerCandidate(
              b.contractId,
              creationHash: testnetHash(inner ? creation : feeBump),
            ),
          ],
        );
        b.rpc.getTransactionResponses.add(transactionFound(feeBump));
        expect(
          (await b.verify()).birthWasmHash,
          fakeKitWasmHash,
          reason: inner ? 'inner' : 'outer',
        );
      }
    });

    test('claims the transaction does not keep are refused', () async {
      final cases = <String, void Function(_Birth b, Transaction creation)>{
        'another hash': (b, creation) => b.rpc.getTransactionResponses.add(
          transactionFound(b.creation(copies: 1, salt: Uint8List(32))),
        ),
        'failed': (b, creation) => b.rpc.getTransactionResponses.add(
          transactionFound(creation, successful: false),
        ),
        'other ledger': (b, creation) => b.rpc.getTransactionResponses.add(
          transactionFound(creation, ledger: 51),
        ),
        'other ledger with reducer errors': (b, creation) {
          b.index(creation, complete: false, reasons: ['reducer_errors']);
          b.rpc.getTransactionResponses.add(
            transactionFound(creation, ledger: 51),
          );
        },
        'ledger 0': (b, creation) {
          b.index(
            creation,
            contracts: [
              indexerCandidate(
                b.contractId,
                creationHash: testnetHash(creation),
              )..['creation_ledger'] = 1,
            ],
          );
          b.rpc.getTransactionResponses.add(
            transactionFound(creation, ledger: 0),
          );
        },
        'other WASM claimed': (b, creation) {
          b.index(
            creation,
            contracts: [
              indexerCandidate(
                b.contractId,
                creationHash: testnetHash(creation),
                birthWasmHash: v080AccountWasmHash,
              ),
            ],
          );
          b.rpc.getTransactionResponses.add(transactionFound(creation));
        },
        'two creations': (b, _) {
          final twice = b.creation(copies: 2);
          b.index(twice);
          b.rpc.getTransactionResponses.add(transactionFound(twice));
        },
      };
      for (final entry in cases.entries) {
        final b = _Birth();
        final creation = b.creation();
        b.index(creation);
        entry.value(b, creation);
        await expectLater(
          b.verify(),
          _provenance(SmartAccountWalletProvenanceReason.claimMismatch),
          reason: entry.key,
        );
        final claimed = entry.key == 'two creations'
            ? b.creation(copies: 2)
            : creation;
        expect(b.rpc.getTransactionCalls, [
          testnetHash(claimed),
        ], reason: entry.key);
      }
    });

    test('a creation outside the birth profile is refused', () async {
      final other = KeyPair.random();
      final key = p256GeneratorPublicKey();
      final cases =
          <
            String,
            (Transaction Function(_Birth b), SmartAccountWalletProvenanceReason)
          >{
            'birth WASM not accepted': (
              (b) => b.creation(wasmHash: v080AccountWasmHash),
              SmartAccountWalletProvenanceReason.birthBuildNotAccepted,
            ),
            'two signers': (
              (b) => b.creation(
                constructorArgs: [
                  XdrSCVal.forVec([
                    ...webAuthnSignersScVal(key, _credentialId).vec!,
                    ...webAuthnSignersScVal(key, _credentialId).vec!,
                  ]),
                  XdrSCVal.forMap([]),
                ],
              ),
              SmartAccountWalletProvenanceReason.birthProfileMismatch,
            ),
            'signer type not UTF-8': (
              (b) => b.creation(
                constructorArgs: [
                  XdrSCVal.forVec([
                    XdrSCVal.forVec([
                      XdrSCVal.forSymbolBytes(Uint8List.fromList([0x61, 0xFF])),
                      ...webAuthnSignersScVal(
                        key,
                        _credentialId,
                      ).vec!.single.vec!.skip(1),
                    ]),
                  ]),
                  XdrSCVal.forMap([]),
                ],
              ),
              SmartAccountWalletProvenanceReason.birthProfileMismatch,
            ),
            'other verifier': (
              (b) => b.creation(
                constructorArgs: [
                  webAuthnSignersScVal(
                    key,
                    _credentialId,
                    verifier:
                        'CA2LVQXQLGPWHV2QO5ENVAGWM2TYICRMWXW4UXBPVKV26WLKU2V3UTH5',
                  ),
                  XdrSCVal.forMap([]),
                ],
              ),
              SmartAccountWalletProvenanceReason.birthProfileMismatch,
            ),
            'policies not accepted': (
              (b) => b.creation(
                constructorArgs: [
                  webAuthnSignersScVal(key, _credentialId),
                  OZPolicyManager.policiesToScVal({
                    'CA2LVQXQLGPWHV2QO5ENVAGWM2TYICRMWXW4UXBPVKV26WLKU2V3UTH5':
                        XdrSCVal.forVoid(),
                  }),
                ],
              ),
              SmartAccountWalletProvenanceReason.birthProfileMismatch,
            ),
            'birth signer key off the curve': (
              (b) => b.creation(
                constructorArgs: [
                  webAuthnSignersScVal(
                    Uint8List.fromList(key)..[64] ^= 1,
                    _credentialId,
                  ),
                  XdrSCVal.forMap([]),
                ],
              ),
              SmartAccountWalletProvenanceReason.birthProfileMismatch,
            ),
            'salt of another credential': (
              (b) => b.creation(
                constructorArgs: [
                  webAuthnSignersScVal(key, Uint8List.fromList([1, 2, 3])),
                  XdrSCVal.forMap([]),
                ],
              ),
              SmartAccountWalletProvenanceReason.birthProfileMismatch,
            ),
            'deployer not accepted': (
              (b) =>
                  walletCreation(deployer: other, credentialId: _credentialId),
              SmartAccountWalletProvenanceReason.birthProfileMismatch,
            ),
          };
      for (final entry in cases.entries) {
        // The deployer case derives the target from the other deployer.
        final b = _Birth();
        final creation = entry.value.$1(b);
        final target = entry.key == 'deployer not accepted'
            ? SmartAccountUtils.deriveContractAddress(
                credentialId: _credentialId,
                deployerPublicKey: other.accountId,
                networkPassphrase: Network.TESTNET.networkPassphrase,
              )
            : b.contractId;
        b.index(
          creation,
          contracts: [
            indexerCandidate(
              target,
              creationHash: testnetHash(creation),
              birthWasmHash: entry.key == 'birth WASM not accepted'
                  ? v080AccountWasmHash
                  : fakeKitWasmHash,
            ),
          ],
        );
        b.rpc.getTransactionResponses.add(transactionFound(creation));
        await expectLater(
          b.provenance.verifyBirth(
            contractId: target,
            credentialId: _credentialId,
            publicKey: null,
            localHash: null,
            latestLedger: 1000,
          ),
          _provenance(entry.value.$2),
          reason: entry.key,
        );
      }
    });

    test('an accepted policy set verifies', () async {
      const policy = 'CA2LVQXQLGPWHV2QO5ENVAGWM2TYICRMWXW4UXBPVKV26WLKU2V3UTH5';
      final b = _Birth(
        config: FakePipelineKit().config.copyWith(
          acceptedPolicySets: [
            {policy: const OZSimpleThresholdPolicyParams(threshold: 1)},
          ],
        ),
      );
      final creation = b.creation(
        constructorArgs: [
          webAuthnSignersScVal(p256GeneratorPublicKey(), _credentialId),
          OZPolicyManager.policiesToScVal({
            policy: const OZSimpleThresholdPolicyParams(threshold: 1).toScVal(),
          }),
        ],
      );
      b.index(creation);
      b.rpc.getTransactionResponses.add(transactionFound(creation));
      expect((await b.verify()).birthWasmHash, fakeKitWasmHash);
    });

    test(
      'a top-level CreateContract v1 or no top-level creation is refused',
      () async {
        final b = _Birth();
        final v1 = Transaction(
          MuxedAccount.fromAccountId(b.deployer.accountId)!,
          100,
          BigInt.one,
          [
            InvokeHostFunctionOperation(
              HostFunction.fromXdr(
                XdrHostFunction(
                    XdrHostFunctionType.HOST_FUNCTION_TYPE_CREATE_CONTRACT,
                  )
                  ..createContract = XdrCreateContractArgs(
                    XdrContractIDPreimage(
                        XdrContractIDPreimageType
                            .CONTRACT_ID_PREIMAGE_FROM_ADDRESS,
                      )
                      ..fromAddress = XdrContractIDPreimageFromAddress(
                        XdrSCAddress.forAccountId(b.deployer.accountId),
                        XdrUint256(
                          SmartAccountUtils.getContractSalt(_credentialId),
                        ),
                      ),
                    XdrContractExecutable.forWasm(
                      Util.hexToBytes(fakeKitWasmHash),
                    ),
                  ),
              ),
            ),
          ],
          Memo.none(),
          null,
        );
        b.index(v1);
        b.rpc.getTransactionResponses.add(transactionFound(v1));
        await expectLater(
          b.verify(),
          _provenance(SmartAccountWalletProvenanceReason.birthProfileMismatch),
        );

        final c = _Birth();
        final unrelated = walletCreation(
          deployer: c.deployer,
          credentialId: Uint8List.fromList([9, 9]),
        );
        c.index(unrelated);
        c.rpc.getTransactionResponses.add(transactionFound(unrelated));
        await expectLater(
          c.verify(),
          _provenance(SmartAccountWalletProvenanceReason.notTopLevelCreation),
        );
      },
    );

    test('an undecodable creation is refused', () async {
      final b = _Birth();
      final creation = b.creation();
      b.index(creation);
      b.rpc.getTransactionResponses.add(
        transactionFound(creation)..envelopeXdr = 'AAAA',
      );
      await expectLater(
        b.verify(),
        _provenance(SmartAccountWalletProvenanceReason.historyUndecodable),
      );
    });

    test('another passkey or key as birth signer is refused', () async {
      for (final other in ['credential', 'key']) {
        final b = _Birth();
        final creation = b.creation();
        b.index(creation);
        b.rpc.getTransactionResponses.add(transactionFound(creation));
        final otherKey = Uint8List.fromList(p256GeneratorPublicKey())
          ..[64] ^= 1;
        await expectLater(
          other == 'key'
              ? b.verify(publicKey: otherKey)
              : b.provenance.verifyBirth(
                  contractId: b.contractId,
                  credentialId: Uint8List.fromList([7]),
                  publicKey: null,
                  localHash: testnetHash(creation),
                  latestLedger: 1000,
                ),
          _ownership,
          reason: other,
        );
      }
    });
  });

  group('verifyBirth from the local hash', () {
    test('a local hash of the creation decides without the indexer', () async {
      final b = _Birth();
      final creation = b.creation();
      b.rpc.getTransactionResponses.add(transactionFound(creation));
      expect(
        (await b.verify(localHash: testnetHash(creation))).birthWasmHash,
        fakeKitWasmHash,
      );
      expect(b.indexerHarness.adapter.capturedUrls, isEmpty);
    });

    test(
      'a contradiction of the local creation ends without the indexer',
      () async {
        final b = _Birth();
        final creation = b.creation(wasmHash: v080AccountWasmHash);
        b.rpc.getTransactionResponses.add(transactionFound(creation));
        await expectLater(
          b.verify(localHash: testnetHash(creation)),
          _provenance(SmartAccountWalletProvenanceReason.birthBuildNotAccepted),
        );
        expect(b.indexerHarness.adapter.capturedUrls, isEmpty);
      },
    );

    test(
      'a local hash that is unknown, failed or creates nothing asks the indexer',
      () async {
        for (final local in ['unknown', 'failed', 'unrelated']) {
          final b = _Birth();
          final creation = b.creation();
          final unrelated = walletCreation(
            deployer: b.deployer,
            credentialId: Uint8List.fromList([4]),
          );
          b.rpc.getTransactionResponses.add(switch (local) {
            'unknown' => transactionNotFound(),
            'failed' => transactionFound(creation, successful: false),
            _ => transactionFound(unrelated),
          });
          b.index(creation);
          b.rpc.getTransactionResponses.add(transactionFound(creation));
          expect(
            (await b.verify(localHash: testnetHash(unrelated))).birthWasmHash,
            fakeKitWasmHash,
            reason: local,
          );
          expect(
            b.indexerHarness.adapter.capturedUrls,
            isNotEmpty,
            reason: local,
          );
        }
      },
    );

    test('without hash and indexer the creation hash is unknown', () async {
      final b = _Birth(indexer: false);
      await expectLater(
        b.verify(),
        _provenance(SmartAccountWalletProvenanceReason.creationHashUnknown),
      );
    });

    test(
      'without indexer a local hash nobody holds is missing history',
      () async {
        final b = _Birth(indexer: false);
        final hash = testnetHash(b.creation());
        b.rpc.getTransactionResponses.add(transactionNotFound());
        await expectLater(
          b.verify(localHash: hash),
          throwsA(
            isA<SmartAccountWalletProvenanceUnverified>()
                .having(
                  (e) => e.reason,
                  'reason',
                  SmartAccountWalletProvenanceReason.creationHistoryUnavailable,
                )
                .having(
                  (e) => e.message,
                  'message',
                  allOf(
                    contains(hash),
                    contains(
                      'Configure a full-history Horizon server as horizonUrl.',
                    ),
                  ),
                ),
          ),
        );
      },
    );

    test(
      'without indexer a failed or unrelated local hash is no usable hash',
      () async {
        for (final local in ['failed', 'unrelated']) {
          final b = _Birth(indexer: false);
          final creation = b.creation();
          final unrelated = walletCreation(
            deployer: b.deployer,
            credentialId: Uint8List.fromList([4]),
          );
          b.rpc.getTransactionResponses.add(
            local == 'failed'
                ? transactionFound(creation, successful: false)
                : transactionFound(unrelated),
          );
          await expectLater(
            b.verify(localHash: testnetHash(creation)),
            throwsA(
              isA<SmartAccountWalletProvenanceUnverified>()
                  .having(
                    (e) => e.reason,
                    'reason',
                    SmartAccountWalletProvenanceReason.creationHashUnknown,
                  )
                  .having((e) => e.message, 'message', contains('No usable')),
            ),
            reason: local,
          );
        }
      },
    );
  });

  group('creation history source', () {
    test('Horizon holds a creation the RPC no longer has', () async {
      final b = _Birth();
      final creation = b.creation();
      b.index(creation);
      b.rpc.getTransactionResponses.add(transactionNotFound());
      b.horizonAnswer = http.Response(
        jsonEncode(_horizonTransaction(creation)),
        200,
      );
      expect((await b.verify()).birthWasmHash, fakeKitWasmHash);
      expect(b.horizonCalls, ['/transactions/${testnetHash(creation)}']);
    });

    test('Horizon 404 and 410 mean unavailable; other errors throw', () async {
      for (final status in [404, 410, 500]) {
        final b = _Birth();
        final creation = b.creation();
        b.index(creation);
        b.rpc.getTransactionResponses.add(transactionNotFound());
        b.horizonAnswer = http.Response('{}', status);
        await expectLater(
          b.verify(),
          status == 500
              ? throwsA(isA<ErrorResponse>())
              : _provenance(
                  SmartAccountWalletProvenanceReason.creationHistoryUnavailable,
                ),
          reason: '$status',
        );
      }
    });
  });

  group('RPC answers', () {
    test('an RPC error or unknown status throws', () async {
      final rpcError = SorobanRpcErrorResponse.fromJson({
        'error': {'code': -32603, 'message': 'internal'},
      });
      for (final answer in [
        GetTransactionResponse(<String, dynamic>{})..error = rpcError,
        GetTransactionResponse(<String, dynamic>{})..status = 'LATER',
      ]) {
        final b = _Birth();
        b.rpc.getTransactionResponses.add(answer);
        await expectLater(
          b.verify(localHash: 'ab' * 32),
          throwsA(isA<SmartAccountTransactionSubmissionFailed>()),
        );
      }
      final b = _Birth();
      b.rpc.ledgerEntriesResponses.add(
        GetLedgerEntriesResponse(<String, dynamic>{})..error = rpcError,
      );
      await expectLater(
        b.provenance.readInstances([b.contractId]),
        throwsA(isA<SmartAccountTransactionSubmissionFailed>()),
      );
    });
  });

  group('indexer candidate', () {
    Future<void> expectRefusal(
      _Birth b,
      Matcher matcher, {
      int latestLedger = 1000,
    }) async {
      await expectLater(b.verify(latestLedger: latestLedger), matcher);
      expect(b.rpc.getTransactionCalls, isEmpty);
    }

    test('a missing target refuses by the answer\'s currency', () async {
      final current = _Birth();
      current.index(current.creation(), contracts: []);
      await expectRefusal(
        current,
        _provenance(SmartAccountWalletProvenanceReason.indexerTargetMissing),
      );

      final behind = _Birth();
      behind.index(behind.creation(), contracts: [], indexedThroughLedger: 999);
      await expectRefusal(
        behind,
        throwsA(
          isA<SmartAccountWalletIndexerBehind>()
              .having((e) => e.indexedThroughLedger, 'indexed', 999)
              .having((e) => e.latestLedger, 'latest', 1000),
        ),
      );

      final flagged = _Birth();
      flagged.index(
        flagged.creation(),
        contracts: [],
        complete: false,
        reasons: ['index_behind'],
      );
      await expectRefusal(
        flagged,
        throwsA(isA<SmartAccountWalletIndexerBehind>()),
      );

      for (final behind in [false, true]) {
        final reducer = _Birth();
        reducer.index(
          reducer.creation(),
          contracts: [],
          complete: false,
          indexedThroughLedger: behind ? 999 : 1000,
          reasons: ['reducer_errors'],
        );
        await expectRefusal(
          reducer,
          behind
              ? throwsA(isA<SmartAccountWalletIndexerBehind>())
              : _provenance(
                  SmartAccountWalletProvenanceReason.indexerReducerErrors,
                ),
        );
      }
      final flaggedReducer = _Birth();
      flaggedReducer.index(
        flaggedReducer.creation(),
        contracts: [],
        complete: false,
        reasons: ['index_behind', 'reducer_errors'],
      );
      await expectRefusal(
        flaggedReducer,
        throwsA(isA<SmartAccountWalletIndexerBehind>()),
      );
    });

    test('a duplicate, incomplete or later target is refused', () async {
      Map<String, Object?> candidate(_Birth b) => indexerCandidate(
        b.contractId,
        creationHash: testnetHash(b.creation()),
      );
      final cases =
          <
            String,
            (
              List<Map<String, Object?>> Function(_Birth),
              SmartAccountWalletProvenanceReason,
            )
          >{
            'duplicate': (
              (b) => [candidate(b), candidate(b)],
              SmartAccountWalletProvenanceReason.indexerTargetDuplicate,
            ),
            'incomplete': (
              (b) => [
                candidate(b)
                  ..['incomplete'] = true
                  ..['incompleteReasons'] = ['rpc_unchecked'],
              ],
              SmartAccountWalletProvenanceReason.indexerTargetIncomplete,
            ),
            'missing birth hash': (
              (b) => [candidate(b)..remove('birth_wasm_hash')],
              SmartAccountWalletProvenanceReason.indexerTargetIncomplete,
            ),
            'created after the indexed ledger': (
              (b) => [candidate(b)..['creation_ledger'] = 1001],
              SmartAccountWalletProvenanceReason.indexerTargetIncomplete,
            ),
          };
      for (final reducer in [false, true]) {
        for (final entry in cases.entries) {
          final b = _Birth();
          b.index(
            b.creation(),
            contracts: entry.value.$1(b),
            complete:
                !reducer &&
                (entry.key == 'duplicate' ||
                    entry.key == 'created after the indexed ledger'),
            reasons: reducer ? ['reducer_errors'] : null,
          );
          await expectRefusal(b, _provenance(entry.value.$2));
        }
      }
    });

    test('a target created in the indexed ledger verifies', () async {
      final b = _Birth();
      final creation = b.creation();
      b.index(
        creation,
        contracts: [
          // The indexer may spell a hash with 0x and in upper case.
          indexerCandidate(
            b.contractId,
            creationHash: '0x${testnetHash(creation).toUpperCase()}',
            creationLedger: 1000,
          ),
        ],
      );
      b.rpc.getTransactionResponses.add(
        transactionFound(creation, ledger: 1000),
      );
      expect((await b.verify()).birthWasmHash, fakeKitWasmHash);
    });

    test('lag and other incomplete contracts do not block', () async {
      final b = _Birth();
      final creation = b.creation();
      b.index(
        creation,
        complete: false,
        indexedThroughLedger: 900,
        reasons: ['index_behind'],
        contracts: [
          indexerCandidate(b.contractId, creationHash: testnetHash(creation)),
          indexerCandidate(
              'CA2LVQXQLGPWHV2QO5ENVAGWM2TYICRMWXW4UXBPVKV26WLKU2V3UTH5',
              creationHash: testnetHash(creation),
            )
            ..['incomplete'] = true
            ..['incompleteReasons'] = ['signer_unconfirmed'],
        ],
      );
      b.rpc.getTransactionResponses.add(transactionFound(creation));
      expect((await b.verify()).birthWasmHash, fakeKitWasmHash);
    });

    test('reducer errors do not block a complete target', () async {
      for (final behind in [false, true]) {
        final b = _Birth();
        final creation = b.creation();
        b.index(
          creation,
          complete: false,
          reasons: ['reducer_errors', if (behind) 'index_behind'],
        );
        b.rpc.getTransactionResponses.add(transactionFound(creation));
        expect((await b.verify()).birthWasmHash, fakeKitWasmHash);
      }
    });

    test(
      'a malformed answer and an unexplained incomplete answer are refused',
      () async {
        final malformed = _Birth();
        malformed.indexerHarness.adapter.responseBody =
            '{"credentialId": "${Util.bytesToHex(_credentialId)}", '
            '"contracts": [], "count": 0}';
        await expectRefusal(
          malformed,
          _provenance(SmartAccountWalletProvenanceReason.indexerMalformed),
        );

        final unexplained = _Birth();
        unexplained.index(unexplained.creation(), complete: false);
        await expectRefusal(
          unexplained,
          _provenance(SmartAccountWalletProvenanceReason.indexerMalformed),
        );
      },
    );
  });

  test('WebAuthn key data holds at most 256 bytes', () {
    final key = p256GeneratorPublicKey();
    expect(ozWebAuthnKeyData(key, Uint8List(191)), hasLength(256));
    for (final credentialId in [Uint8List(192), Uint8List(0)]) {
      expect(
        () => ozWebAuthnKeyData(key, credentialId),
        throwsA(isA<SmartAccountInvalidInput>()),
      );
    }
  });

  test('an approval names a wallet', () {
    final record = OZStoredCredential(
      credentialId: 'AQI',
      publicKey: p256GeneratorPublicKey(),
      contractId: 'CA2LVQXQLGPWHV2QO5ENVAGWM2TYICRMWXW4UXBPVKV26WLKU2V3UTH5',
      deploymentStatus: OZCredentialDeploymentStatus.deployed,
      birthWasmHash: fakeKitWasmHash,
    );
    expect(ozIsApproved(record), isTrue);
    expect(ozIsApproved(record.copyWith(contractId: '')), isFalse);
  });

  test('a candidate created in ledger 0 is incomplete', () async {
    final b = _Birth(indexer: false);
    final creation = b.creation();
    final kit = FakePipelineKit(
      sorobanServer: b.rpc,
      deployer: b.deployer,
      indexerClient: _FixedIndexer(
        OZCredentialLookupResponse(
          credentialId: Util.bytesToHex(_credentialId),
          contracts: [
            OZIndexedContractSummary.fromJson(
              indexerCandidate(
                b.contractId,
                creationHash: testnetHash(creation),
              ),
            ).withCreationLedger(0),
          ],
          count: 1,
          schema: 2,
          complete: true,
          indexedThroughLedger: 1000,
        ),
      ),
    );
    await expectLater(
      OZWalletProvenance(kit).verifyBirth(
        contractId: b.contractId,
        credentialId: _credentialId,
        publicKey: null,
        localHash: null,
        latestLedger: 1000,
      ),
      _provenance(SmartAccountWalletProvenanceReason.indexerTargetIncomplete),
    );
  });

  group('requireLiveRule', () {
    final key = p256GeneratorPublicKey();
    final signer = webAuthnSignersScVal(key, _credentialId).vec!.single;

    Future<void> check(_Birth b) => b.provenance.requireLiveRule(
      contractId: b.contractId,
      ruleId: 0,
      publicKey: key,
      credentialId: _credentialId,
    );

    test('an unexpired rule holding the passkey once passes', () async {
      for (final validUntil in [null, 1000]) {
        final b = _Birth();
        b.rpc.simulateResponses.add(
          simulationReturning(
            contextRuleScVal(signers: [signer], validUntil: validUntil),
          ),
        );
        await check(b);
      }
    });

    test(
      'a missing, undecodable, expired or wrong rule refuses ownership',
      () async {
        final otherSigner = webAuthnSignersScVal(
          key,
          Uint8List.fromList([5]),
        ).vec!.single;
        final answers = <String, SimulateTransactionResponse>{
          '#3000': simulationFailing('HostError: Error(Contract, #3000)'),
          'undecodable': simulationReturning(XdrSCVal.forU32(1)),
          'expired': simulationReturning(
            contextRuleScVal(signers: [signer], validUntil: 999),
          ),
          'no signer': simulationReturning(
            contextRuleScVal(signers: [otherSigner]),
          ),
          'twice': simulationReturning(
            contextRuleScVal(signers: [signer, signer]),
          ),
        };
        for (final entry in answers.entries) {
          final b = _Birth();
          b.rpc.simulateResponses.add(entry.value);
          await expectLater(check(b), _ownership, reason: entry.key);
        }
      },
    );

    test('another simulation failure throws', () async {
      final b = _Birth();
      b.rpc.simulateResponses.add(
        simulationFailing('HostError: Error(Storage, MissingValue)'),
      );
      await expectLater(
        check(b),
        throwsA(isA<SmartAccountTransactionSimulationFailed>()),
      );
    });
  });
}

/// A Horizon transaction answer for [transaction] in ledger 50.
Map<String, Object?> _horizonTransaction(AbstractTransaction transaction) => {
  'id': testnetHash(transaction),
  'hash': testnetHash(transaction),
  'ledger': 50,
  'created_at': '2026-12-01T00:00:00Z',
  'source_account': 'GAAZI4TCR3TY5OJHCTJC2A4QSY6CJWJH5IAJTGKIN2ER7LBNVKOCCWN7',
  'fee_account': 'GAAZI4TCR3TY5OJHCTJC2A4QSY6CJWJH5IAJTGKIN2ER7LBNVKOCCWN7',
  'successful': true,
  'paging_token': '1',
  'source_account_sequence': 1,
  'max_fee': 100,
  'fee_charged': 100,
  'operation_count': 1,
  'envelope_xdr': transaction.toEnvelopeXdrBase64(),
  'result_xdr': 'AAAAAAAAAGQAAAAAAAAAAQAAAAAAAAABAAAAAAAAAAA=',
  'result_meta_xdr': 'AAAAAwAAAAA=',
  'fee_meta_xdr': 'AAAAAgAAAAA=',
  'memo_type': 'none',
  'signatures': <String>[],
  '_links': {
    for (final link in [
      'account',
      'effects',
      'ledger',
      'operations',
      'precedes',
      'succeeds',
      'self',
    ])
      link: {'href': '/$link'},
  },
};

/// An indexer that answers every credential lookup with [answer].
class _FixedIndexer extends OZIndexerClient {
  _FixedIndexer(this.answer) : super('https://indexer.invalid');

  final OZCredentialLookupResponse answer;

  @override
  Future<OZCredentialLookupResponse> lookupByCredentialId(
    String credentialId, {
    dio.CancelToken? cancelToken,
  }) async => answer;
}

extension on OZIndexedContractSummary {
  OZIndexedContractSummary withCreationLedger(int ledger) =>
      OZIndexedContractSummary(
        contractId: contractId,
        contextRuleCount: contextRuleCount,
        externalSignerCount: externalSignerCount,
        delegatedSignerCount: delegatedSignerCount,
        nativeSignerCount: nativeSignerCount,
        firstSeenLedger: firstSeenLedger,
        lastSeenLedger: lastSeenLedger,
        contextRuleIds: contextRuleIds,
        birthWasmHash: birthWasmHash,
        creationTransactionHash: creationTransactionHash,
        creationLedger: ledger,
        currentWasmHash: currentWasmHash,
        derivedAddress: derivedAddress,
        collision: collision,
        incomplete: incomplete,
      );
}

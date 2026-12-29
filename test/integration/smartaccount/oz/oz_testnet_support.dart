// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pointycastle/asn1.dart';
import 'package:pointycastle/export.dart' as pc;
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../../soroban_test_support.dart';

// The code and the contracts of OpenZeppelin stellar-accounts on testnet, and
// the relayer. A reset of testnet removes the code and the contracts.

/// Installed account code with the policy contracts of its release.
typedef OZAccountBuild = ({
  String wasmHash,
  String spendingLimitPolicy,
  String thresholdPolicy,
});

/// stellar-accounts 0.8.0.
const OZAccountBuild build080 = (
  wasmHash: 'c514d35ea67eaea9bfc1fb3327854c0c06111bc1ddebd4fe217c504c1004b9e1',
  spendingLimitPolicy:
      'CC3CEYQAP6NPNFIYSWL5MVZRCPJZGWX4XO7WDEJOUVGO2FZX5OONYPA5',
  thresholdPolicy: 'CAZ2WFUDXGX265LOEARFEOYYUL6F4BYWXZLGUAWZNJY3MRFPNLSZVS4S',
);

/// stellar-accounts 0.7.0.
const OZAccountBuild build070 = (
  wasmHash: '86b49fe03f7df0ad1c2a28bd8361b923ab57096e09f397f92f0c00ae3bd06d28',
  spendingLimitPolicy:
      'CBQE7L3UNP5IR4I7IBKLS7NV256WHR5TTH26HTMUIK7WXJC6J64RSE2L',
  thresholdPolicy: 'CAZJ3UVRY3R3S5C5BH32GMYBRSN23N75ZEEXEOLXOUUAHDFIMVP4AXUC',
);

const _webauthnVerifier =
    'CB26VN37RCVNTHJZDEPK6IRO2MMTS3Z2IEO5JD5BINY2OOJ5KKJG7NKY';
const ed25519Verifier =
    'CAW2Z46INPO5VIJEILMYSSEOLBVJIIII5GOE3TN5EUURSRM2FJCF7AJ6';
const relayerUrl =
    'https://smart-account-relayer-proxy-next.soneso.workers.dev';

// Kits and wallets

/// The configuration of a kit for [build] on testnet.
OZSmartAccountConfig testnetConfig(
  OZAccountBuild build, {
  KeyPair? deployer,
  OZDeployerSigner? deployerSigner,
  WebAuthnProvider? webauthnProvider,
  String? relayerUrl,
  OZStorageAdapter? storage,
  SorobanServer? sorobanServer,
  List<String>? acceptedWasmHashes,
  List<Map<String, OZPolicyInstallParams>> acceptedPolicySets = const [],
}) => OZSmartAccountConfig(
  rpcUrl: testnetRpcUrl,
  networkPassphrase: Network.TESTNET.networkPassphrase,
  accountWasmHash: build.wasmHash,
  webauthnVerifierAddress: _webauthnVerifier,
  deployerKeypair: deployer,
  deployerSigner: deployerSigner,
  webauthnProvider: webauthnProvider,
  relayerUrl: relayerUrl,
  storage: storage,
  sorobanServer: sorobanServer,
  // The SDK knows the scheme of [build080], but not that of [build070].
  authDigestSchemes: {build070.wasmHash: OZAuthDigestScheme.legacyConcat},
  acceptedWasmHashes: acceptedWasmHashes,
  acceptedPolicySets: acceptedPolicySets,
);

/// Runs [body] with a kit and closes the kit afterwards.
Future<T> withKit<T>(
  OZSmartAccountConfig config,
  Future<T> Function(OZSmartAccountKit kit) body,
) async {
  final kit = OZSmartAccountKit.create(config: config);
  try {
    return await body(kit);
  } finally {
    await kit.close();
  }
}

/// Deploys a wallet of [build] whose Default rule holds [signers] and
/// [policies], and returns its address. The next transaction of [source] can
/// follow at once.
Future<String> deployWallet(
  SorobanServer server,
  OZAccountBuild build, {
  required KeyPair source,
  required List<OZSmartAccountSigner> signers,
  Map<String, OZPolicyInstallParams> policies = const {},
}) async {
  final client = await deployInstalled(
    server,
    build.wasmHash,
    source: source,
    constructorArgs: [
      XdrSCVal.forVec([for (final signer in signers) signer.toScVal()]),
      OZPolicyManager.policiesToScVal({
        for (final MapEntry(:key, :value) in policies.entries)
          key: value.toScVal(),
      }),
    ],
  );
  return client.getContractId();
}

// Results of the kit

/// The transaction with [hash], once the RPC serves its ledger. It has to be
/// successful.
Future<GetTransactionResponse> confirmedTransaction(
  SorobanServer server,
  String hash,
) async {
  final response = answered(
    await server.pollTransaction(hash, maxAttempts: 60),
  );
  await awaitSuccess(server, response);
  return response;
}

/// The confirmed transaction of the call [step] that a kit sent for [wallet].
/// A failure that the kit reports fails the test.
Future<GetTransactionResponse> confirmedCall(
  SorobanServer server,
  OZTransactionResult result, {
  required String step,
  required String wallet,
}) {
  final hash = result.hash;
  if (!result.success || hash == null) {
    fail(
      'The kit reports a failure of $step, wallet $wallet, '
      'transaction $hash: ${result.error}',
    );
  }
  return confirmedTransaction(server, hash);
}

/// The confirmed transaction that funded [wallet], as [confirmedCall].
Future<GetTransactionResponse> confirmedFunding(
  SorobanServer server,
  OZFundWalletResult result, {
  required String wallet,
}) => confirmedCall(
  server,
  OZTransactionResult(
    success: result.success,
    hash: result.transactionHash,
    error: result.error?.message,
  ),
  step: 'the funding',
  wallet: wallet,
);

/// Matches a call that throws because its simulation failed with [error].
Matcher throwsSimulationFailure(OZContractError error) => throwsA(
  isA<SmartAccountTransactionSimulationFailed>().having(
    OZContractErrorCodes.decodeFromSimulationException,
    'contract error',
    error,
  ),
);

/// Checks that [record] holds the approval of its device for the wallet
/// [created] of [build].
void expectApproved(
  OZStoredCredential? record,
  OZCreateWalletResult created,
  OZAccountBuild build,
) {
  expect(record!.deploymentStatus, OZCredentialDeploymentStatus.deployed);
  expect(record.birthWasmHash, build.wasmHash);
  expect(record.contractId, created.contractId);
}

// Passkeys

/// A WebAuthn authenticator in software: a P-256 key per registration, and
/// assertions with the flags for a present and verified user. Signatures are
/// DER encoded, as a platform authenticator returns them.
class SoftwareP256WebAuthnProvider extends WebAuthnProvider {
  /// The key of every registered passkey, by credential ID in hex.
  final Map<String, pc.ECPrivateKey> _keys = {};

  /// The number of assertions the authenticator was asked for.
  int authenticateCalls = 0;

  /// Signs client data with another challenge than the requested one.
  bool tamperChallenge = false;

  @override
  Future<WebAuthnRegistrationResult> register({
    required Uint8List challenge,
    required Uint8List userId,
    required String userName,
  }) async {
    final secureRandom = pc.FortunaRandom()
      ..seed(pc.KeyParameter(randomBytes32()));
    final generator = pc.ECKeyGenerator()
      ..init(
        pc.ParametersWithRandom(
          pc.ECKeyGeneratorParameters(pc.ECCurve_secp256r1()),
          secureRandom,
        ),
      );
    final keyPair = generator.generateKeyPair();
    final id = randomBytes32();
    _keys[Util.bytesToHex(id)] = keyPair.privateKey;
    // The SDK takes the public key from publicKey and does not read the
    // attestation.
    return WebAuthnRegistrationResult(
      credentialId: id,
      publicKey: keyPair.publicKey.Q!.getEncoded(false),
      attestationObject: Uint8List(0),
      transports: const ['internal'],
      deviceType: 'singleDevice',
      backedUp: false,
    );
  }

  /// Signs with the first allowed passkey, or with the first registered one
  /// when the prompt names none.
  @override
  Future<WebAuthnAuthenticationResult> authenticate({
    required Uint8List challenge,
    List<WebAuthnAllowCredential>? allowCredentials,
  }) async {
    authenticateCalls++;
    final id = allowCredentials == null
        ? _keys.keys.first
        : allowCredentials
              .map((credential) => Util.bytesToHex(credential.id))
              .firstWhere(_keys.containsKey);
    final signedChallenge = tamperChallenge
        ? Uint8List.fromList([challenge.first ^ 1, ...challenge.skip(1)])
        : challenge;
    final clientDataJson = utf8.encode(
      jsonEncode({
        'type': 'webauthn.get',
        'challenge': base64Url.encode(signedChallenge).replaceAll('=', ''),
        'origin': 'https://localhost',
        'crossOrigin': false,
      }),
    );
    const userPresentAndVerified = 0x05;
    const signCount = [0, 0, 0, 1];
    final authenticatorData = Uint8List.fromList([
      ...Util.hash(utf8.encode('localhost')),
      userPresentAndVerified,
      ...signCount,
    ]);
    final signer = pc.ECDSASigner(
      pc.SHA256Digest(),
      pc.HMac(pc.SHA256Digest(), 64),
    )..init(true, pc.PrivateKeyParameter<pc.ECPrivateKey>(_keys[id]!));
    final signature =
        signer.generateSignature(
              Uint8List.fromList([
                ...authenticatorData,
                ...Util.hash(clientDataJson),
              ]),
            )
            as pc.ECSignature;
    return WebAuthnAuthenticationResult(
      credentialId: Util.hexToBytes(id),
      authenticatorData: authenticatorData,
      clientDataJSON: clientDataJson,
      signature: ASN1Sequence(
        elements: [ASN1Integer(signature.r), ASN1Integer(signature.s)],
      ).encode(),
    );
  }
}

// Indexer

/// A client of the default testnet indexer.
OZIndexerClient testnetIndexer() =>
    OZIndexerClient.forNetwork(Network.TESTNET.networkPassphrase)!;

/// Waits until the indexer lists the wallet of [created] for its passkey as
/// complete, in an answer that covers [creationLedger].
Future<void> awaitIndexedCredential(
  OZCreateWalletResult created, {
  required int creationLedger,
}) => _pollIndexer(created.contractId, (indexer) async {
  final answer = await indexer.lookupByCredentialId(created.credentialId);
  final wallet = answer.contracts
      .where((contract) => contract.contractId == created.contractId)
      .firstOrNull;
  return (
    answer: answer,
    isIndexed:
        wallet?.incomplete == false &&
        answer.indexedThroughLedger >= creationLedger,
    summary:
        'indexed through ledger ${answer.indexedThroughLedger}, wallet of '
        'ledger $creationLedger: ${jsonEncode(wallet?.toJson())}',
  );
});

/// Waits until the indexer lists [wallet] for the [address] of one of its
/// signers, and returns this answer. The answer does not tell whether the
/// wallet is complete.
Future<OZAddressLookupResponse> awaitIndexedAddress(
  String address, {
  required String wallet,
}) => _pollIndexer(wallet, (indexer) async {
  final answer = await indexer.lookupByAddress(address);
  return (
    answer: answer,
    isIndexed:
        answer.signerAddress == address &&
        answer.contracts.any((contract) => contract.contractId == wallet),
    summary: '${answer.count} wallets for ${answer.signerAddress}',
  );
});

/// Repeats [lookup] once a minute until its answer holds [wallet] as the
/// caller needs it. A failed lookup does not end the wait, three in a row do.
Future<T> _pollIndexer<T>(
  String wallet,
  Future<({T answer, bool isIndexed, String summary})> Function(
    OZIndexerClient indexer,
  )
  lookup,
) async {
  // The testnet indexer completes the creation data of new wallets about once
  // an hour.
  const limit = Duration(minutes: 70);
  const pause = Duration(minutes: 1);
  const maxFailedLookups = 3;
  final url = OZIndexerClient.getDefaultUrl(Network.TESTNET.networkPassphrase);
  final indexer = testnetIndexer();
  final watch = Stopwatch()..start();
  var failedLookups = 0;
  try {
    while (true) {
      String lastAnswer;
      try {
        final (:answer, :isIndexed, :summary) = await lookup(indexer);
        if (isIndexed) {
          return answer;
        }
        failedLookups = 0;
        lastAnswer = summary;
      } on SmartAccountIndexerException catch (error) {
        failedLookups++;
        lastAnswer = error.toString();
      }
      if (failedLookups == maxFailedLookups) {
        fail(
          'The indexer $url failed $failedLookups lookups of the wallet '
          '$wallet in a row, last answer: $lastAnswer',
        );
      }
      if (watch.elapsed + pause > limit) {
        fail(
          'The indexer $url did not list the wallet $wallet within '
          '${limit.inMinutes} minutes, last answer: $lastAnswer',
        );
      }
      await Future.delayed(pause);
    }
  } finally {
    await indexer.close();
  }
}

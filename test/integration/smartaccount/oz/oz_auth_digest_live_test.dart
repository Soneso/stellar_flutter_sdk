// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

/// Signing, deploying and connecting OpenZeppelin stellar-accounts wallets on
/// testnet.
///
/// The signing cases deploy a wallet with one signer on the Default rule and
/// fund it with the native asset. The network accepts a transfer only when the
/// signer signed the digest that the code of the wallet checks.
///
/// - Case A: a passkey signer from `createWallet`, a transfer through
///   `transfer`.
/// - Case B: an Ed25519 External signer, a transfer through
///   `multiSignerTransfer`.
/// - Case C: a Delegated signer, a transfer through `multiSignerTransfer`.
/// - Case D: as B. The signer adds a `CallContract` rule for the native asset
///   contract with a second Ed25519 signer and a spending limit. The second
///   signer transfers under the limit with this rule selected explicitly, and
///   a transfer over the limit is refused.
/// - Case E: as B. The signer adds a `CreateContractExternalRef` rule with a
///   second Ed25519 signer, which deploys a contract by that reference. The
///   kit resolves the rule.
/// - Case F: the `auth_digest` view of the wallet returns the digest that the
///   signer of case B signed.
///
/// Cases E and F need stellar-accounts 0.8.0. The other cases also run on
/// wallets of 0.7.0.
///
/// Further tests cover the accepted account code, admin calls, deployments
/// with the shared deployer and with a `deployerSigner`, the relayer, the
/// indexer, the creation history, and passkeys on a device that holds no
/// approval for them.
@Timeout(Duration(minutes: 10))
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/src/smartaccount/oz/oz_wallet_provenance.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../../../tests_util.dart';
import '../../../unit/smartaccount/oz/oz_auth_digest_fixtures.dart';
import '../../../unit/smartaccount/oz/oz_pipeline_fixtures.dart'
    show RecordingDeployerSigner, inAscendingKeyOrder;
import '../../horizon_test_support.dart';
import '../../soroban_test_support.dart';
import 'oz_testnet_support.dart';

final _server = SorobanServer(testnetRpcUrl);

final _nativeToken = Asset.NATIVE.contractId(Network.TESTNET);

final _stroopsPerXlm = BigInt.from(Util.stroopsPerXlm);

/// The time limit of a test that waits for the indexer: the wait and the setup.
const _indexerTimeout = Timeout(Duration(minutes: 90));

void main() {
  group('wallet of stellar-accounts 0.8.0,', () {
    test('case A: a passkey signs a transfer', () => _caseA(build080));

    test('cases B and F: an Ed25519 signer signs a transfer, and the contract '
        'returns the signed digest', () async {
      await _caseF(await _caseB(build080));
    });

    test('case C: a delegated signer signs a transfer', () => _caseC(build080));

    test(
      'case D: the signer of an added rule transfers only within its spending '
      'limit',
      () => _caseD(build080, spendingLimitPolicy: build080.spendingLimitPolicy),
    );

    test(
      'case E: the signer of an added rule deploys by its external reference',
      _caseE,
    );
  });

  group('wallet of stellar-accounts 0.7.0,', () {
    test('case A: a passkey signs a transfer', () => _caseA(build070));

    test('case B: an Ed25519 signer signs a transfer', () => _caseB(build070));

    test('case C: a delegated signer signs a transfer', () => _caseC(build070));

    test(
      'case D: the signer of an added rule transfers only within its spending '
      'limit',
      () => _caseD(build070, spendingLimitPolicy: build070.spendingLimitPolicy),
    );

    test(
      'case D with the spending limit policy of 0.8.0',
      () => _caseD(build070, spendingLimitPolicy: build080.spendingLimitPolicy),
    );
  });

  test('a kit refuses a build that is not accepted and connects to a listed '
      'one', () async {
    final deployer = await fundedKeyPair(_server);
    final walletId = await deployWallet(
      _server,
      build070,
      source: deployer,
      signers: [OZExternalSigner(ed25519Verifier, KeyPair.random().publicKey)],
    );

    await withKit(testnetConfig(build080, deployer: deployer), (kit) async {
      await expectLater(
        kit.walletOperations.connectToContract(walletId),
        throwsA(
          isA<SmartAccountWalletCodeNotAccepted>()
              .having((e) => e.contractId, 'contractId', walletId)
              .having(
                (e) => e.actualWasmHash,
                'actualWasmHash',
                build070.wasmHash,
              ),
        ),
      );
      expect(kit.isConnected, isFalse);
    });

    final accepting = testnetConfig(
      build080,
      deployer: deployer,
      acceptedWasmHashes: [build080.wasmHash, build070.wasmHash],
    );
    await withKit(accepting, (kit) async {
      await kit.walletOperations.connectToContract(walletId);
      expect(kit.isConnected, isTrue);
      expect(kit.contractId, walletId);
    });
  });

  test('a rule is renamed by an admin call and not by a generic call', () async {
    final deployer = await fundedKeyPair(_server);
    await withKit(testnetConfig(build080, deployer: deployer), (kit) async {
      final (:walletId, :publicKey) = await _connectEd25519Wallet(
        kit,
        build080,
        deployer: deployer,
      );
      final ruleId = (await kit.contextRuleManager.listContextRules()).first.id;
      const function = 'update_context_rule_name';
      final args = [XdrSCVal.forU32(ruleId), XdrSCVal.forString('Renamed')];
      final signers = [_selectedEd25519(publicKey)];

      await expectLater(
        kit.multiSignerManager.multiSignerContractCall(
          target: walletId,
          targetFn: function,
          targetArgs: args,
          selectedSigners: signers,
        ),
        throwsA(
          isA<SmartAccountInvalidInput>()
              .having((e) => e.code.code, 'code', 7003)
              .having(
                (e) => e.message,
                'message',
                'Refusing a smart-account mutation on a generic signing path. '
                    'Use the dedicated admin signing method.',
              ),
        ),
      );

      final renamed = await kit.multiSignerManager.multiSignerAdminContractCall(
        target: walletId,
        targetFn: function,
        targetArgs: args,
        selectedSigners: signers,
      );
      await confirmedCall(
        _server,
        renamed,
        step: 'renaming the rule',
        wallet: walletId,
      );
      final rules = await kit.contextRuleManager.listContextRules();
      expect(rules.singleWhere((rule) => rule.id == ruleId).name, 'Renamed');
    });
  });

  test('the shared deployer creates a wallet through the relayer', () async {
    final config = testnetConfig(
      build080,
      webauthnProvider: SoftwareP256WebAuthnProvider(),
      relayerUrl: relayerUrl,
    );
    await withKit(config, (kit) async {
      final created = await kit.walletOperations.createWallet(autoSubmit: true);
      expect(created.signedTransactionXdr, isNull);
      expect(created.relayerPayload, isNotNull);
      await confirmedTransaction(_server, created.transactionHash!);
      // The kit connects only to a contract that runs the code of the build.
      await kit.walletOperations.connectToContract(created.contractId);
    });
  });

  test('a deployment needs both signatures of a deployerSigner deployer with '
      'two signers', () async {
    final (:deployer, :signers) = await _twoSignerDeployer();
    final signer = RecordingDeployerSigner(deployer, keys: [signers.first]);
    final config = testnetConfig(
      build080,
      deployerSigner: signer,
      webauthnProvider: SoftwareP256WebAuthnProvider(),
      relayerUrl: relayerUrl,
    );
    await withKit(config, (kit) async {
      await expectLater(
        kit.walletOperations.createWallet(autoSubmit: true),
        throwsA(
          isA<SmartAccountTransactionSubmissionFailed>().having(
            (e) => e.message,
            'message',
            'Transaction submission failed: Deployment relayer error: '
                'Submission simulation failed',
          ),
        ),
      );
      final record = (await kit.getStorage().getAll()).single;
      expect(record.deploymentStatus, OZCredentialDeploymentStatus.failed);

      signer.keys = signers;
      final deployed = await kit.walletOperations.deployPendingCredential(
        credentialId: record.credentialId,
      );
      expect(deployed.contractId, record.contractId);
      expect(kit.isConnected, isTrue);
      expect(kit.contractId, deployed.contractId);
      await confirmedTransaction(_server, deployed.transactionHash!);
      // The kit connects only to a contract that runs the code of the build.
      await kit.walletOperations.connectToContract(deployed.contractId);
    });
  });

  // The kit sends the deployment of an own deployer as a signed transaction,
  // which the relayer wraps in a fee bump. It sends a transfer as a host
  // function with its authorization, and the relayer builds the transaction.
  test('the relayer pays the deployment of a passkey wallet and sends its '
      'transfer', () async {
    final deployer = await fundedKeyPair(_server);
    final config = testnetConfig(
      build080,
      deployer: deployer,
      webauthnProvider: SoftwareP256WebAuthnProvider(),
      relayerUrl: relayerUrl,
    );
    await withKit(config, (kit) async {
      final created = await kit.walletOperations.createWallet(autoSubmit: true);
      expect(created.signedTransactionXdr, isNotNull);
      expect(created.relayerPayload, isNull);
      final creation = await confirmedTransaction(
        _server,
        created.transactionHash!,
      );
      expect(_sourceOf(creation), deployer.accountId);
      expect(
        AbstractTransaction.fromEnvelopeXdrString(creation.envelopeXdr!),
        isA<FeeBumpTransaction>().having(
          (transaction) => transaction.feeAccount.accountId,
          'fee account',
          isNot(deployer.accountId),
        ),
      );

      await _fundWallet(kit);
      final transfer = await kit.transactionOperations.transfer(
        tokenContract: _nativeToken,
        recipient: deployer.accountId,
        amount: '1',
      );
      final confirmed = await confirmedCall(
        _server,
        transfer,
        step: 'the passkey transfer',
        wallet: created.contractId,
      );
      expect(_sourceOf(confirmed), isNot(deployer.accountId));
    });
  });

  test('the indexer finds a wallet by both signers, and the relayer sends the '
      'transfer of one of them', () async {
    final deployer = await fundedKeyPair(_server);
    final delegate = KeyPair.random().accountId;
    final config = testnetConfig(
      build080,
      deployer: deployer,
      relayerUrl: relayerUrl,
    );
    await withKit(config, (kit) async {
      final publicKey = _newEd25519Key(kit);
      final walletId = await deployWallet(
        _server,
        build080,
        source: deployer,
        signers: [
          OZExternalSigner(ed25519Verifier, publicKey),
          OZDelegatedSigner(delegate),
        ],
        // A rule without a policy needs the signatures of all its signers.
        policies: _oneSigner,
      );

      final [_, ofDelegate] = await Future.wait([
        awaitIndexedAddress(ed25519Verifier, wallet: walletId),
        awaitIndexedAddress(delegate, wallet: walletId),
      ], eagerError: true);
      expect(ofDelegate.contracts.map((contract) => contract.contractId), [
        walletId,
      ]);

      await kit.walletOperations.connectToContract(walletId);
      await _fundWallet(kit);
      final confirmed = await _transferOneXlm(
        kit,
        recipient: deployer.accountId,
        signer: _selectedEd25519(publicKey),
      );
      expect(_sourceOf(confirmed), isNot(deployer.accountId));
    });
  }, timeout: _indexerTimeout);

  // The kit reads a creation from the RPC and falls back to Horizon without a
  // word, so each source is read alone. The relayer wraps the creation in a fee
  // bump, and a device can hold the hash of either transaction.
  test('the creation of a wallet verifies from the RPC and from Horizon by its '
      'inner and its outer hash', () async {
    final wallet = await _createPasskeyWallet();
    final created = wallet.created;
    final outerHash = created.transactionHash!;
    final innerHash = Util.bytesToHex(
      AbstractTransaction.fromEnvelopeXdrString(
        created.signedTransactionXdr!,
      ).hash(Network.TESTNET),
    );
    expect(outerHash, isNot(innerHash));
    await readIngested(
      () => StellarSDK.TESTNET.transactions.transaction(outerHash),
    );

    for (final hash in [innerHash, outerHash]) {
      for (final (rpc, horizon) in [
        (SorobanServer(testnetRpcUrl), null),
        (_HistoryRpc(holdsHistory: false), _testnetHorizon()),
      ]) {
        final birth = await _verifyBirth(
          wallet,
          hash,
          rpc: rpc,
          horizon: horizon,
        );
        expect(birth.birthWasmHash, build080.wasmHash);
        expect(birth.birthSignerKey, created.publicKey);
      }
    }

    await expectLater(
      _verifyBirth(
        wallet,
        Util.bytesToHex(randomBytes32()),
        rpc: _HistoryRpc(holdsHistory: false),
        horizon: _testnetHorizon(),
      ),
      throwsA(
        isA<SmartAccountWalletProvenanceUnverified>().having(
          (e) => e.reason,
          'reason',
          SmartAccountWalletProvenanceReason.creationHistoryUnavailable,
        ),
      ),
    );
  });

  test('a device without the approval connects by prompt, restores without one '
      'and refuses a tampered assertion', () async {
    final wallet = (await _indexedWallets).policySet;
    final provider = wallet.provider;
    final created = wallet.created;
    expectApproved(
      await wallet.storage.get(created.credentialId),
      created,
      build080,
    );

    const byPrompt = OZConnectWalletOptions(prompt: true);
    final storage = OZInMemoryStorageAdapter();
    final connectRpc = _HistoryRpc();
    final connected = await _onDevice(
      wallet,
      storage: storage,
      rpc: connectRpc,
      (kit) => kit.walletOperations.connectWallet(options: byPrompt),
    );
    expect(
      connected,
      OZConnectWalletConnected(
        credentialId: created.credentialId,
        contractId: created.contractId,
        restoredFromSession: false,
      ),
    );
    expect(connectRpc.transactionReads, isPositive);
    expectApproved(await storage.get(created.credentialId), created, build080);

    final promptsBefore = provider.authenticateCalls;
    final restoreRpc = _HistoryRpc();
    final restored = await _onDevice(
      wallet,
      storage: storage,
      rpc: restoreRpc,
      (kit) => kit.walletOperations.connectWallet(),
    );
    expect(
      restored,
      OZConnectWalletConnected(
        credentialId: created.credentialId,
        contractId: created.contractId,
        restoredFromSession: true,
      ),
    );
    expect(provider.authenticateCalls, promptsBefore);
    expect(restoreRpc.transactionReads, 0);

    provider.tamperChallenge = true;
    await expectLater(
      _onDevice(
        wallet,
        storage: OZInMemoryStorageAdapter(),
        (kit) => kit.walletOperations.connectWallet(options: byPrompt),
      ),
      throwsA(
        isA<SmartAccountWalletOwnershipUnverified>()
            .having((e) => e.contractId, 'contractId', created.contractId)
            .having((e) => e.credentialId, 'credentialId', created.credentialId)
            // The type also stands for a passkey that is no signer.
            .having(
              (e) => e.message,
              'message',
              contains('The WebAuthn verifier did not verify the assertion'),
            ),
      ),
    );
  }, timeout: _indexerTimeout);

  test('an added passkey connects without a prompt on the adding device and, '
      'once confirmed, on a second one', () async {
    final (policySet: _, addedPasskey: wallet, :added) = await _indexedWallets;
    final provider = wallet.provider;
    final storage = wallet.storage;
    final created = wallet.created;
    final connectedWithAdded = OZConnectWalletConnected(
      credentialId: added.credentialId,
      contractId: created.contractId,
      restoredFromSession: false,
    );
    final withAdded = OZConnectWalletOptions(credentialId: added.credentialId);

    final addedRecord = await storage.get(added.credentialId);
    expect(addedRecord!.contextRuleId, 0);
    expect(addedRecord.birthWasmHash, build080.wasmHash);
    expect(addedRecord.contractId, created.contractId);
    final promptsBefore = provider.authenticateCalls;
    await _onDevice(wallet, storage: storage, (kit) async {
      expect(await kit.credentialManager.sync(created.credentialId), isTrue);
      expect(
        await kit.walletOperations.connectWallet(options: withAdded),
        connectedWithAdded,
      );
    });
    expect(provider.authenticateCalls, promptsBefore);
    // The addition leaves its record pending when the RPC does not serve the
    // changed rule yet. The connect approves it.
    expectApproved(await storage.get(added.credentialId), created, build080);

    await _onDevice(wallet, storage: OZInMemoryStorageAdapter(), (kit) async {
      final credentials = kit.credentialManager;
      await credentials.saveCredential(
        credentialId: created.credentialId,
        publicKey: created.publicKey,
        contractId: created.contractId,
      );
      expect(await credentials.sync(created.credentialId), isTrue);
      final record = await credentials.getCredential(created.credentialId);
      expect(record!.deploymentStatus, OZCredentialDeploymentStatus.pending);
    });

    await _onDevice(wallet, storage: OZInMemoryStorageAdapter(), (kit) async {
      await kit.walletOperations.connectWallet(
        options: const OZConnectWalletOptions(prompt: true),
      );
      final confirmed = await kit.signerManager.confirmPasskeySigner(
        credentialId: added.credentialId,
      );
      expectApproved(confirmed, created, build080);
      expect(confirmed.contextRuleId, 0);

      final promptsBefore = provider.authenticateCalls;
      expect(
        await kit.walletOperations.connectWallet(options: withAdded),
        connectedWithAdded,
      );
      expect(provider.authenticateCalls, promptsBefore);
    });
  }, timeout: _indexerTimeout);
}

// Cases

Future<void> _caseA(OZAccountBuild build) async {
  final deployer = await fundedKeyPair(_server);
  final config = testnetConfig(
    build,
    deployer: deployer,
    webauthnProvider: SoftwareP256WebAuthnProvider(),
  );
  await withKit(config, (kit) async {
    final created = await kit.walletOperations.createWallet(
      autoSubmit: true,
      autoFund: true,
      nativeTokenContract: _nativeToken,
    );
    final walletId = created.contractId;
    await confirmedFunding(_server, created.fundResult!, wallet: walletId);
    final transfer = await kit.transactionOperations.transfer(
      tokenContract: _nativeToken,
      recipient: deployer.accountId,
      amount: '1',
    );
    final confirmed = await confirmedCall(
      _server,
      transfer,
      step: 'the passkey transfer',
      wallet: walletId,
    );
    _expectOneXlmTransfer(confirmed, from: walletId, to: deployer);
  });
}

/// A wallet with the entry that its Ed25519 signer signed in a confirmed
/// transaction.
typedef _SignedWalletEntry = ({
  String walletId,
  KeyPair deployer,
  Uint8List publicKey,
  SorobanAuthorizationEntry entry,
});

Future<_SignedWalletEntry> _caseB(OZAccountBuild build) async {
  final deployer = await fundedKeyPair(_server);
  return withKit(testnetConfig(build, deployer: deployer), (kit) async {
    final (:walletId, :publicKey) = await _connectEd25519Wallet(
      kit,
      build,
      deployer: deployer,
    );
    await _fundWallet(kit);
    final confirmed = await _transferOneXlm(
      kit,
      recipient: deployer.accountId,
      signer: _selectedEd25519(publicKey),
    );
    _expectOneXlmTransfer(confirmed, from: walletId, to: deployer);

    final operation =
        _innerTransaction(confirmed).operations.single
            as InvokeHostFunctionOperation;
    return (
      walletId: walletId,
      deployer: deployer,
      publicKey: publicKey,
      entry: operation.auth.singleWhere(
        (entry) =>
            entry.credentials.innerAddressCredentials?.address
                .toXdr()
                .toStrKey() ==
            walletId,
      ),
    );
  });
}

Future<void> _caseC(OZAccountBuild build) async {
  final deployer = await fundedKeyPair(_server);
  final delegate = await fundedKeyPair(_server);
  await withKit(testnetConfig(build, deployer: deployer), (kit) async {
    await kit.externalSigners.addFromSecret(delegate.secretSeed);
    final walletId = await deployWallet(
      _server,
      build,
      source: deployer,
      signers: [OZDelegatedSigner(delegate.accountId)],
    );
    await kit.walletOperations.connectToContract(walletId);
    await _fundWallet(kit);
    await _transferOneXlm(
      kit,
      recipient: deployer.accountId,
      signer: OZSelectedSignerWallet(delegate.accountId),
    );
  });
}

Future<void> _caseD(
  OZAccountBuild build, {
  required String spendingLimitPolicy,
}) async {
  final deployer = await fundedKeyPair(_server);
  await withKit(testnetConfig(build, deployer: deployer), (kit) async {
    final (:walletId, publicKey: firstKey) = await _connectEd25519Wallet(
      kit,
      build,
      deployer: deployer,
    );
    final secondKey = _newEd25519Key(kit);
    await _fundWallet(kit);

    final rule = await _addRule(
      kit,
      contextType: OZContextRuleTypeCallContract(_nativeToken),
      ruleSigner: secondKey,
      policies: {
        spendingLimitPolicy: OZSpendingLimitPolicyParams(
          spendingLimit: BigInt.from(10) * _stroopsPerXlm,
          periodLedgers: Util.ledgersPerDay,
        ),
      },
      signedBy: firstKey,
    );
    expect(rule.policies, [spendingLimitPolicy]);

    Future<OZTransactionResult> transfer(String amount) =>
        kit.multiSignerManager.multiSignerTransfer(
          tokenContract: _nativeToken,
          recipient: deployer.accountId,
          amount: amount,
          selectedSigners: [_selectedEd25519(secondKey)],
          resolveContextRuleIds: (_, _) async => [rule.id],
        );
    await confirmedCall(
      _server,
      await transfer('1'),
      step: 'the transfer under the limit',
      wallet: walletId,
    );
    await expectLater(
      transfer('20'),
      throwsSimulationFailure(
        const OZContractError(
          3221,
          'SpendingLimitError',
          'SpendingLimitExceeded',
        ),
      ),
    );
  });
}

Future<void> _caseE() async {
  final deployer = await fundedKeyPair(_server);
  await withKit(testnetConfig(build080, deployer: deployer), (kit) async {
    final (:walletId, publicKey: firstKey) = await _connectEd25519Wallet(
      kit,
      build080,
      deployer: deployer,
    );
    final secondKey = _newEd25519Key(kit);

    // The owner contract stores the hash of the code under the tag.
    final owner = await deployContract(
      _server,
      'p28_owner_fixture',
      source: deployer,
    );
    final ownerId = owner.getContractId();
    final helloWasmHash = await installContract(
      _server,
      'soroban_hello_world_contract',
      source: deployer,
    );
    const tag = 'sdk-wallet-v1';
    final tagging = await owner.buildInvokeMethodTx(
      name: 'set_executable',
      args: [
        XdrSCVal.forString(tag),
        XdrSCVal.forBytes(Util.hexToBytes(helloWasmHash)),
      ],
    );
    await awaitSuccess(_server, await tagging.signAndSend());

    final rule = await _addRule(
      kit,
      contextType: OZBuilders.createCreateContractExternalRefContextType(
        ownerId,
        tag,
      ),
      ruleSigner: secondKey,
      signedBy: firstKey,
    );
    expect(
      rule.contextType,
      isA<OZContextRuleTypeCreateContractExternalRef>()
          .having((type) => type.owner, 'owner', ownerId)
          .having((type) => type.tag, 'tag', tag),
    );

    final salt = randomBytes32();
    final deployment = CreateContractFromExternalRefHostFunction.forTagString(
      Address.forContractId(walletId),
      Address.forContractId(ownerId),
      tag,
      salt: XdrUint256(salt),
    );
    final deployed = await kit.multiSignerManager.submitWithMultipleSigners(
      hostFunction: deployment.toXdr(),
      selectedSigners: [_selectedEd25519(secondKey)],
    );
    await confirmedCall(
      _server,
      deployed,
      step: 'the deployment by reference',
      wallet: walletId,
    );

    final hello = await SorobanClient.forClientOptions(
      options: testnetClientOptions(
        _server,
        contractId: Address.deriveContractId(
          deployer: Address.forContractId(walletId),
          salt: salt,
          network: Network.TESTNET,
        ),
        source: deployer,
      ),
    );
    final answer = await hello.invokeMethod(
      name: 'hello',
      args: [XdrSCVal.forSymbol('friend')],
    );
    expect(answer.vec!.map((word) => word.sym), ['Hello', 'friend']);
  });
}

/// The digest that the `auth_digest` view returns for the entry of case B is
/// the one the SDK computes, the one built from the definition of
/// stellar-accounts, and the one the signature of the entry verifies over.
Future<void> _caseF(_SignedWalletEntry signed) async {
  final credentials = signed.entry.credentials.innerAddressCredentials!;
  final payload = OZSmartAccountAuthPayloadCodec.read(credentials.signature);
  final local = await OZSmartAccountAuth.computeEntryAuthDigest(
    signed.entry.toXdr(),
    credentials.signatureExpirationLedger,
    Network.TESTNET.networkPassphrase,
    payload.contextRuleIds,
    OZAuthDigestScheme.preimageV1,
  );
  final preimage = IndependentAuthDigest.preimage(
    signed.walletId,
    local.signaturePayload,
    payload.contextRuleIds,
  );

  final transaction = await buildTransaction(
    _server,
    InvokeHostFuncOpBuilder(
      InvokeContractHostFunction(
        signed.walletId,
        'auth_digest',
        arguments: [preimage],
      ),
    ).build(),
    source: signed.deployer,
  );
  final simulation = await simulate(
    _server,
    SimulateTransactionRequest(transaction),
  );
  final contractDigest = simulation.results!.single.resultValue!.bytes!.sCBytes;

  expect(local.authDigest, contractDigest);
  expect(
    IndependentAuthDigest.preimageDigest(
      signed.walletId,
      local.signaturePayload,
      payload.contextRuleIds,
    ),
    contractDigest,
  );
  // A delegated signer authorizes the preimage.
  expect(local.delegatedAuthArgs.map(scValXdrBase64), [
    scValXdrBase64(preimage),
  ]);
  expect(
    KeyPair.fromPublicKey(
      signed.publicKey,
    ).verify(contractDigest, payload.signers.values.single),
    isTrue,
  );
}

// Signers and rules

/// Gives [kit] a new Ed25519 key to sign with and returns the public key.
Uint8List _newEd25519Key(OZSmartAccountKit kit) =>
    kit.externalSigners.addEd25519FromRawKey(
      secretKeyBytes: randomBytes32(),
      verifierAddress: ed25519Verifier,
    );

OZSelectedSigner _selectedEd25519(Uint8List publicKey) =>
    OZSelectedSignerEd25519(
      verifierAddress: ed25519Verifier,
      publicKey: publicKey,
    );

/// Deploys a wallet whose only signer is a new Ed25519 key that [kit] holds,
/// and connects [kit] to it.
Future<({String walletId, Uint8List publicKey})> _connectEd25519Wallet(
  OZSmartAccountKit kit,
  OZAccountBuild build, {
  required KeyPair deployer,
}) async {
  final publicKey = _newEd25519Key(kit);
  final walletId = await deployWallet(
    _server,
    build,
    source: deployer,
    signers: [OZExternalSigner(ed25519Verifier, publicKey)],
  );
  await kit.walletOperations.connectToContract(walletId);
  return (walletId: walletId, publicKey: publicKey);
}

/// Adds a rule with the Ed25519 key [ruleSigner] as its signer to the wallet
/// of [kit], signed by the Ed25519 key [signedBy], and returns the rule as the
/// wallet lists it.
Future<OZParsedContextRule> _addRule(
  OZSmartAccountKit kit, {
  required OZContextRuleType contextType,
  required Uint8List ruleSigner,
  required Uint8List signedBy,
  Map<String, OZPolicyInstallParams> policies = const {},
}) async {
  const name = 'Added rule';
  final added = await kit.contextRuleManager.addContextRule(
    contextType: contextType,
    name: name,
    signers: [OZExternalSigner(ed25519Verifier, ruleSigner)],
    policies: policies,
    selectedSigners: [_selectedEd25519(signedBy)],
  );
  await confirmedCall(
    _server,
    added,
    step: 'adding the rule',
    wallet: kit.contractId!,
  );
  final rules = await kit.contextRuleManager.listContextRules();
  return rules.singleWhere((rule) => rule.name == name);
}

// Transfers

/// Funds the wallet that [kit] is connected to with the native asset.
Future<void> _fundWallet(OZSmartAccountKit kit) async {
  final funding = await kit.transactionOperations.fundWalletWithResult(
    nativeTokenContract: _nativeToken,
  );
  await confirmedFunding(_server, funding, wallet: kit.contractId!);
}

/// Sends 1 XLM from the wallet that [kit] is connected to, signed by [signer]
/// alone, and returns the confirmed transaction.
Future<GetTransactionResponse> _transferOneXlm(
  OZSmartAccountKit kit, {
  required String recipient,
  required OZSelectedSigner signer,
}) async {
  final transfer = await kit.multiSignerManager.multiSignerTransfer(
    tokenContract: _nativeToken,
    recipient: recipient,
    amount: '1',
    selectedSigners: [signer],
  );
  return confirmedCall(
    _server,
    transfer,
    step: 'the transfer',
    wallet: kit.contractId!,
  );
}

/// Checks that a transaction holds a single transfer event, over 1 XLM from
/// the wallet [from] to the account [to].
void _expectOneXlmTransfer(
  GetTransactionResponse response, {
  required String from,
  required KeyPair to,
}) {
  final event = transferEvent(response);
  expect(StrKey.encodeContractId(event.hash!.hash), _nativeToken);
  final body = event.body.v0!;
  expect(
    body.topics.map(scValXdrBase64),
    [
      XdrSCVal.forSymbol('transfer'),
      XdrSCVal.forContractAddress(from),
      XdrSCVal.forAccountAddress(to.accountId),
      XdrSCVal.forString('native'),
    ].map(scValXdrBase64),
  );
  expect(body.data.toBigInt(), _stroopsPerXlm);
}

/// The transaction with the operations: the inner one of a fee bump.
Transaction _innerTransaction(GetTransactionResponse response) =>
    switch (AbstractTransaction.fromEnvelopeXdrString(response.envelopeXdr!)) {
      FeeBumpTransaction(:final innerTransaction) => innerTransaction,
      final transaction => transaction as Transaction,
    };

String _sourceOf(GetTransactionResponse response) =>
    _innerTransaction(response).sourceAccount.accountId;

// Deployer with two signers

/// The fixed deployer that the relayer accepts, and its two signers in the
/// order in which the network checks their signatures. The deployer account
/// has the master key weight 0, both signers with weight 1 and all thresholds
/// 2. It is set up when testnet does not have it.
Future<({KeyPair deployer, List<KeyPair> signers})> _twoSignerDeployer() async {
  KeyPair seeded(String label) =>
      KeyPair.fromSecretSeedList(Util.hash(utf8.encode(label)));

  final deployer = seeded('soneso-smart-account-deployer-signer-test');
  expect(
    deployer.accountId,
    'GDQPJLYUUOATPPYMSLTSTVVW4N3XV73CDY3YH4EPFC34I5EISQYWT5PS',
  );
  final signers = inAscendingKeyOrder([
    seeded('soneso-smart-account-deployer-signer-test-signer-1'),
    seeded('soneso-smart-account-deployer-signer-test-signer-2'),
  ]);

  bool needsBothSigners(AccountResponse account) {
    final weights = {for (final s in account.signers) s.key: s.weight};
    final thresholds = account.thresholds;
    return (weights[deployer.accountId] ?? 0) == 0 &&
        signers.every((signer) => weights[signer.accountId] == 1) &&
        [
          thresholds.lowThreshold,
          thresholds.medThreshold,
          thresholds.highThreshold,
        ].every((threshold) => threshold == 2);
  }

  final horizon = StellarSDK.TESTNET;
  Future<AccountResponse> account() =>
      horizon.accounts.account(deployer.accountId);

  await fundTestAccountAndAwaitVisibility(
    deployer.accountId,
    rpc: _server,
    horizon: horizon,
  );
  final current = await account();
  if (!needsBothSigners(current)) {
    // A SetOptions operation adds one signer.
    final setup = await submit(
      horizon,
      [
        SetOptionsOperationBuilder()
            .setSigner(signers.first.xdrSignerKey, 1)
            .build(),
        SetOptionsOperationBuilder()
            .setSigner(signers.last.xdrSignerKey, 1)
            .setMasterKeyWeight(0)
            .setLowThreshold(2)
            .setMediumThreshold(2)
            .setHighThreshold(2)
            .build(),
      ],
      source: current,
      signers: [deployer],
    );
    final updated = await readIngested(
      account,
      ledgerOf: (account) => account.lastModifiedLedger,
      atLeast: setup.ledger,
    );
    expect(needsBothSigners(updated), isTrue);
    await awaitLedger(_server, setup.ledger);
  }
  return (deployer: deployer, signers: signers);
}

// Passkey wallets on several devices

/// The policies of a Default rule for which one signature is enough.
final _oneSigner = {
  build080.thresholdPolicy: const OZSimpleThresholdPolicyParams(threshold: 1),
};

/// A wallet that was created through the relayer, with the passkeys of its
/// owner and the storage of the device that created it.
typedef _PasskeyWallet = ({
  KeyPair deployer,
  SoftwareP256WebAuthnProvider provider,
  OZStorageAdapter storage,
  OZCreateWalletResult created,
  int creationLedger,
});

Future<_PasskeyWallet> _createPasskeyWallet({
  Map<String, OZPolicyInstallParams> policies = const {},
}) async {
  final deployer = await fundedKeyPair(_server);
  final provider = SoftwareP256WebAuthnProvider();
  final storage = OZInMemoryStorageAdapter();
  final created = await withKit(
    _deviceConfig(deployer, provider, storage),
    (kit) =>
        kit.walletOperations.createWallet(autoSubmit: true, policies: policies),
  );
  final creation = await confirmedTransaction(
    _server,
    created.transactionHash!,
  );
  return (
    deployer: deployer,
    provider: provider,
    storage: storage,
    created: created,
    creationLedger: creation.ledger!,
  );
}

/// The configuration of an app that accepts wallets without policies and with
/// [_oneSigner].
OZSmartAccountConfig _deviceConfig(
  KeyPair deployer,
  WebAuthnProvider provider,
  OZStorageAdapter storage, {
  SorobanServer? rpc,
}) => testnetConfig(
  build080,
  deployer: deployer,
  webauthnProvider: provider,
  relayerUrl: relayerUrl,
  storage: storage,
  sorobanServer: rpc,
  acceptedPolicySets: [_oneSigner],
);

/// Runs [body] with the kit of a device that has the passkeys of [wallet] and
/// its own [storage].
Future<T> _onDevice<T>(
  _PasskeyWallet wallet,
  Future<T> Function(OZSmartAccountKit kit) body, {
  required OZStorageAdapter storage,
  SorobanServer? rpc,
}) => withKit(
  _deviceConfig(wallet.deployer, wallet.provider, storage, rpc: rpc),
  body,
);

typedef _IndexedWallets = ({
  _PasskeyWallet policySet,
  _PasskeyWallet addedPasskey,
  OZAddPasskeySignerResult added,
});

/// The wallets that tests connect to by prompt, once the indexer lists both as
/// complete: one with a policy set, one with a second passkey. The tests share
/// them and the one long wait, and change neither wallet.
final _indexedWallets = _createIndexedWallets();

Future<_IndexedWallets> _createIndexedWallets() async {
  final (policySet, (addedPasskey, added)) = await (
    _createPasskeyWallet(policies: _oneSigner),
    _createAddedPasskeyWallet(),
  ).wait;
  await Future.wait([
    for (final wallet in [policySet, addedPasskey])
      awaitIndexedCredential(
        wallet.created,
        creationLedger: wallet.creationLedger,
      ),
  ], eagerError: true);
  return (policySet: policySet, addedPasskey: addedPasskey, added: added);
}

Future<(_PasskeyWallet, OZAddPasskeySignerResult)>
_createAddedPasskeyWallet() async {
  final wallet = await _createPasskeyWallet();
  final added = await _onDevice(wallet, storage: wallet.storage, (kit) async {
    await kit.walletOperations.connectWallet();
    return kit.signerManager.addNewPasskeySigner(
      contextRuleId: 0,
      userName: 'Added passkey',
    );
  });
  await confirmedCall(
    _server,
    added.transactionResult,
    step: 'adding the passkey',
    wallet: wallet.created.contractId,
  );
  return (wallet, added);
}

// Creation history

/// The testnet RPC, counting the reads of transactions. Without
/// [holdsHistory] it knows no transaction.
class _HistoryRpc extends SorobanServer {
  _HistoryRpc({this.holdsHistory = true}) : super(testnetRpcUrl);

  final bool holdsHistory;
  int transactionReads = 0;

  @override
  Future<GetTransactionResponse> getTransaction(String transactionHash) async {
    transactionReads++;
    return holdsHistory
        ? super.getTransaction(transactionHash)
        : (GetTransactionResponse({})
            ..status = GetTransactionResponse.STATUS_NOT_FOUND);
  }
}

/// A client that a kit can close. `StellarSDK.TESTNET` is shared.
StellarSDK _testnetHorizon() =>
    StellarSDK('https://horizon-testnet.stellar.org');

/// Verifies the creation of [wallet] from the transaction [hash] as [rpc] and
/// [horizon] hold it, without an indexer.
Future<OZVerifiedBirth> _verifyBirth(
  _PasskeyWallet wallet,
  String hash, {
  required SorobanServer rpc,
  required StellarSDK? horizon,
}) async {
  final kit = OZSmartAccountKit.forTesting(
    config: testnetConfig(build080, deployer: wallet.deployer),
    storage: OZInMemoryStorageAdapter(),
    relayerClient: null,
    indexerClient: null,
    externalSigners: OZExternalSignerManager(
      networkPassphrase: Network.TESTNET.networkPassphrase,
    ),
    sorobanServer: rpc,
    horizon: horizon,
  );
  try {
    return await OZWalletProvenance(kit).verifyBirth(
      contractId: wallet.created.contractId,
      credentialId: base64Url.decode(
        base64Url.normalize(wallet.created.credentialId),
      ),
      publicKey: wallet.created.publicKey,
      localHash: hash,
      latestLedger: wallet.creationLedger,
    );
  } finally {
    await kit.close();
  }
}

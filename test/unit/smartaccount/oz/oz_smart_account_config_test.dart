import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

const String _validRpcUrl = 'https://soroban-testnet.stellar.org';
const String _validPassphrase = 'Test SDF Network ; September 2015';
const String _publicPassphrase =
    'Public Global Stellar Network ; September 2015';
const String _validWasmHash =
    '1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a';
const String _validVerifier =
    'CAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAD2KM';

OZSmartAccountConfig _validConfig({
  String rpcUrl = _validRpcUrl,
  String networkPassphrase = _validPassphrase,
  String accountWasmHash = _validWasmHash,
  String webauthnVerifierAddress = _validVerifier,
}) {
  return OZSmartAccountConfig(
    rpcUrl: rpcUrl,
    networkPassphrase: networkPassphrase,
    accountWasmHash: accountWasmHash,
    webauthnVerifierAddress: webauthnVerifierAddress,
  );
}

void main() {
  group('OZSmartAccountConfig - ConfigValidationTest', () {
    test('testConfigDefaults_optionalFieldsHaveCorrectDefaults', () {
      final config = _validConfig();

      expect(config.deployerKeypair, isNull);
      expect(config.sessionExpiryMs, OZConstants.defaultSessionExpiryMs);
      expect(config.signatureExpirationLedgers, Util.ledgersPerHour);
      expect(config.timeoutInSeconds, OZConstants.defaultTimeoutSeconds);
      expect(config.relayerUrl, isNull);
      expect(config.indexerUrl, isNull);
      expect(config.webauthnProvider, isNull);
    });

    test('testConfigDefaults_requiredFieldsStored', () {
      final config = _validConfig();

      expect(config.rpcUrl, _validRpcUrl);
      expect(config.networkPassphrase, _validPassphrase);
      expect(config.accountWasmHash, _validWasmHash);
      expect(config.webauthnVerifierAddress, _validVerifier);
    });

    test('testWebauthnVerifierAddress_whitespaceOnlyThrows', () {
      expect(
        () => OZSmartAccountConfig(
          rpcUrl: _validRpcUrl,
          networkPassphrase: _validPassphrase,
          accountWasmHash: _validWasmHash,
          webauthnVerifierAddress: '    ',
        ),
        throwsA(isA<SmartAccountInvalidConfig>()),
      );
    });

    test('testWebauthnVerifierAddress_rejectsNonContractKeys', () {
      expect(
        () => OZSmartAccountConfig(
          rpcUrl: _validRpcUrl,
          networkPassphrase: _validPassphrase,
          accountWasmHash: _validWasmHash,
          webauthnVerifierAddress: 'G${'A' * 55}',
        ),
        throwsA(isA<SmartAccountInvalidConfig>()),
      );

      final input = KeyPair.random().secretSeed;

      Object? failure;
      try {
        _validConfig(webauthnVerifierAddress: input);
      } catch (e) {
        failure = e;
      }
      expect(failure.runtimeType == SmartAccountInvalidConfig, isTrue);
      final error = failure as SmartAccountInvalidConfig;
      expect(error.message.contains(input), isFalse);
      expect(error.message.contains('a secret seed (S...)'), isTrue);
    });

    test('testWebauthnVerifierAddress_tooShortThrows', () {
      expect(
        () => OZSmartAccountConfig(
          rpcUrl: _validRpcUrl,
          networkPassphrase: _validPassphrase,
          accountWasmHash: _validWasmHash,
          webauthnVerifierAddress: 'CABC',
        ),
        throwsA(isA<SmartAccountInvalidConfig>()),
      );
    });

    test('testWebauthnVerifierAddress_tooLongThrows', () {
      expect(
        () => OZSmartAccountConfig(
          rpcUrl: _validRpcUrl,
          networkPassphrase: _validPassphrase,
          accountWasmHash: _validWasmHash,
          webauthnVerifierAddress: 'C${'A' * 56}',
        ),
        throwsA(isA<SmartAccountInvalidConfig>()),
      );
    });

    test('testRpcUrl_whitespaceOnlyThrows', () {
      expect(
        () => OZSmartAccountConfig(
          rpcUrl: '   ',
          networkPassphrase: _validPassphrase,
          accountWasmHash: _validWasmHash,
          webauthnVerifierAddress: _validVerifier,
        ),
        throwsA(isA<SmartAccountMissingConfig>()),
      );
    });

    test('testNetworkPassphrase_whitespaceOnlyThrows', () {
      expect(
        () => OZSmartAccountConfig(
          rpcUrl: _validRpcUrl,
          networkPassphrase: '   ',
          accountWasmHash: _validWasmHash,
          webauthnVerifierAddress: _validVerifier,
        ),
        throwsA(isA<SmartAccountMissingConfig>()),
      );
    });

    test('testAccountWasmHash_whitespaceOnlyThrows', () {
      expect(
        () => OZSmartAccountConfig(
          rpcUrl: _validRpcUrl,
          networkPassphrase: _validPassphrase,
          accountWasmHash: '   ',
          webauthnVerifierAddress: _validVerifier,
        ),
        throwsA(isA<SmartAccountMissingConfig>()),
      );
    });

    test('testAccountWasmHash_invalidHexThrows', () {
      expect(
        () => OZSmartAccountConfig(
          rpcUrl: _validRpcUrl,
          networkPassphrase: _validPassphrase,
          accountWasmHash: 'not_a_valid_hex_hash',
          webauthnVerifierAddress: _validVerifier,
        ),
        throwsA(isA<SmartAccountInvalidConfig>()),
      );
    });

    test('testAccountWasmHash_tooShortHexThrows', () {
      expect(
        () => OZSmartAccountConfig(
          rpcUrl: _validRpcUrl,
          networkPassphrase: _validPassphrase,
          accountWasmHash: 'abcdef',
          webauthnVerifierAddress: _validVerifier,
        ),
        throwsA(isA<SmartAccountInvalidConfig>()),
      );
    });

    test('testAccountWasmHash_unmappedHashThrows', () {
      expect(
        () => OZSmartAccountConfig(
          rpcUrl: _validRpcUrl,
          networkPassphrase: _validPassphrase,
          accountWasmHash: 'f' * 64,
          webauthnVerifierAddress: _validVerifier,
        ),
        throwsA(isA<SmartAccountInvalidConfig>()),
      );
    });

    test('testBuilder_allOptionalFields', () {
      final config =
          OZSmartAccountConfig.builder(
                rpcUrl: _validRpcUrl,
                networkPassphrase: _validPassphrase,
                accountWasmHash: _validWasmHash,
                webauthnVerifierAddress: _validVerifier,
              )
              .sessionExpiryMs(86400000)
              .signatureExpirationLedgers(1440)
              .timeoutInSeconds(60)
              .relayerUrl('https://relayer.example.com')
              .indexerUrl('https://indexer.example.com')
              .build();

      expect(config.sessionExpiryMs, 86400000);
      expect(config.signatureExpirationLedgers, 1440);
      expect(config.timeoutInSeconds, 60);
      expect(config.relayerUrl, 'https://relayer.example.com');
      expect(config.indexerUrl, 'https://indexer.example.com');
    });

    test('testBuilder_defaultValues', () {
      final config = OZSmartAccountConfig.builder(
        rpcUrl: _validRpcUrl,
        networkPassphrase: _validPassphrase,
        accountWasmHash: _validWasmHash,
        webauthnVerifierAddress: _validVerifier,
      ).build();

      expect(config.sessionExpiryMs, OZConstants.defaultSessionExpiryMs);
      expect(config.signatureExpirationLedgers, Util.ledgersPerHour);
      expect(config.timeoutInSeconds, OZConstants.defaultTimeoutSeconds);
      expect(config.relayerUrl, isNull);
      expect(config.indexerUrl, isNull);
      expect(config.deployerKeypair, isNull);
    });

    test('testBuilder_producesIdenticalConfigToConstructor', () {
      final constructorConfig = OZSmartAccountConfig(
        rpcUrl: _validRpcUrl,
        networkPassphrase: _validPassphrase,
        accountWasmHash: _validWasmHash,
        webauthnVerifierAddress: _validVerifier,
        sessionExpiryMs: 100000,
        relayerUrl: 'https://relayer.test',
      );

      final builderConfig = OZSmartAccountConfig.builder(
        rpcUrl: _validRpcUrl,
        networkPassphrase: _validPassphrase,
        accountWasmHash: _validWasmHash,
        webauthnVerifierAddress: _validVerifier,
      ).sessionExpiryMs(100000).relayerUrl('https://relayer.test').build();

      expect(builderConfig, equals(constructorConfig));
    });

    test('testBuilder_nullOptionalValues', () {
      final config = OZSmartAccountConfig.builder(
        rpcUrl: _validRpcUrl,
        networkPassphrase: _validPassphrase,
        accountWasmHash: _validWasmHash,
        webauthnVerifierAddress: _validVerifier,
      ).relayerUrl(null).indexerUrl(null).deployerKeypair(null).build();

      expect(config.relayerUrl, isNull);
      expect(config.indexerUrl, isNull);
      expect(config.deployerKeypair, isNull);
    });

    test('testBuilder_chainable', () {
      final builder = OZSmartAccountConfig.builder(
        rpcUrl: _validRpcUrl,
        networkPassphrase: _validPassphrase,
        accountWasmHash: _validWasmHash,
        webauthnVerifierAddress: _validVerifier,
      );

      final result = builder
          .sessionExpiryMs(1000)
          .signatureExpirationLedgers(100)
          .timeoutInSeconds(10)
          .relayerUrl('https://r.com')
          .indexerUrl('https://i.com')
          .deployerKeypair(null);

      expect(identical(result, builder), isTrue);

      final config = result.build();
      expect(config.sessionExpiryMs, 1000);
      expect(config.relayerUrl, 'https://r.com');
    });

    test('testConfigEquality_identicalConfigsAreEqual', () {
      final config1 = _validConfig();
      final config2 = _validConfig();

      expect(config1, equals(config2));
      expect(config1.hashCode, config2.hashCode);
    });

    test('testConfigEquality_differentRpcUrlNotEqual', () {
      final config1 = OZSmartAccountConfig(
        rpcUrl: 'https://rpc1.example.com',
        networkPassphrase: _validPassphrase,
        accountWasmHash: _validWasmHash,
        webauthnVerifierAddress: _validVerifier,
      );
      final config2 = OZSmartAccountConfig(
        rpcUrl: 'https://rpc2.example.com',
        networkPassphrase: _validPassphrase,
        accountWasmHash: _validWasmHash,
        webauthnVerifierAddress: _validVerifier,
      );

      expect(config1 == config2, isFalse);
    });

    test('testConfigCopy_withModifiedFields', () {
      final original = _validConfig();
      final modified = original.copyWith(sessionExpiryMs: 999000);

      expect(modified.sessionExpiryMs, 999000);
      expect(modified.rpcUrl, original.rpcUrl);
      expect(modified.networkPassphrase, original.networkPassphrase);
    });

    test('testEffectiveIndexerUrl_explicitUrlTakesPrecedence', () {
      final config = OZSmartAccountConfig(
        rpcUrl: _validRpcUrl,
        networkPassphrase: _validPassphrase,
        accountWasmHash: _validWasmHash,
        webauthnVerifierAddress: _validVerifier,
        indexerUrl: 'https://custom-indexer.example.com',
      );

      expect(
        config.effectiveIndexerUrl(),
        'https://custom-indexer.example.com',
      );
    });

    test('testEffectiveIndexerUrl_noExplicitUrlFallsBackToDefault', () {
      final config = OZSmartAccountConfig(
        rpcUrl: _validRpcUrl,
        networkPassphrase: _validPassphrase,
        accountWasmHash: _validWasmHash,
        webauthnVerifierAddress: _validVerifier,
      );

      // For testnet a built-in default is configured; for mainnet a default
      // also exists. The test requires only that the call resolves without
      // throwing.
      final url = config.effectiveIndexerUrl();
      expect(url, isNotNull);
    });

    test('testEffectiveIndexerUrl_unknownNetworkReturnsNull', () {
      final config = OZSmartAccountConfig(
        rpcUrl: _validRpcUrl,
        networkPassphrase: 'Unknown Network ; January 2099',
        accountWasmHash: _validWasmHash,
        webauthnVerifierAddress: _validVerifier,
      );
      expect(
        config.effectiveIndexerUrl(),
        isNull,
        reason:
            'No explicit indexerUrl + no default for the passphrase must '
            'resolve to null',
      );
    });

    test('testGetDeployer_defaultDeployerIsDeterministic', () async {
      final config = _validConfig();

      final deployer1 = await config.effectiveDeployer();
      final deployer2 = await config.effectiveDeployer();

      expect(deployer1, isNotNull);
      expect(deployer2, isNotNull);
      expect(deployer1.accountId, deployer2.accountId);
    });

    test('testGetDeployer_customDeployerTakesPrecedence', () async {
      final customDeployer = KeyPair.random();
      final config = OZSmartAccountConfig(
        rpcUrl: _validRpcUrl,
        networkPassphrase: _validPassphrase,
        accountWasmHash: _validWasmHash,
        webauthnVerifierAddress: _validVerifier,
        deployerKeypair: customDeployer,
      );

      final deployer = await config.effectiveDeployer();
      expect(deployer.accountId, customDeployer.accountId);
    });

    test('testConfig_testnetPassphrase', () {
      final config = OZSmartAccountConfig(
        rpcUrl: _validRpcUrl,
        networkPassphrase: _validPassphrase,
        accountWasmHash: _validWasmHash,
        webauthnVerifierAddress: _validVerifier,
      );
      expect(config.networkPassphrase, _validPassphrase);
    });

    test('testConfig_mainnetPassphrase', () {
      final config = OZSmartAccountConfig(
        rpcUrl: 'https://soroban-mainnet.stellar.org',
        networkPassphrase: _publicPassphrase,
        accountWasmHash: _validWasmHash,
        webauthnVerifierAddress: _validVerifier,
      );
      expect(config.networkPassphrase, _publicPassphrase);
    });

    test('testConfig_customPassphrase', () {
      const customPassphrase = 'My Custom Stellar Network ; January 2026';
      final config = OZSmartAccountConfig(
        rpcUrl: _validRpcUrl,
        networkPassphrase: customPassphrase,
        accountWasmHash: _validWasmHash,
        webauthnVerifierAddress: _validVerifier,
      );
      expect(config.networkPassphrase, customPassphrase);
    });

    test('testOZConstants_defaultSessionExpiryMs', () {
      expect(OZConstants.defaultSessionExpiryMs, 7 * 24 * 60 * 60 * 1000);
    });

    test('testUtil_ledgersPerHour', () {
      expect(Util.ledgersPerHour, 720);
    });

    test('testOZConstants_defaultTimeoutSeconds', () {
      expect(OZConstants.defaultTimeoutSeconds, 30);
    });

    test('testSignatureExpirationLedgers_zeroThrows', () {
      expect(
        () => OZSmartAccountConfig(
          rpcUrl: _validRpcUrl,
          networkPassphrase: _validPassphrase,
          accountWasmHash: _validWasmHash,
          webauthnVerifierAddress: _validVerifier,
          signatureExpirationLedgers: 0,
        ),
        throwsA(
          isA<SmartAccountInvalidConfig>().having(
            (e) => e.toString(),
            'message',
            contains('signatureExpirationLedgers must be >= 1'),
          ),
        ),
      );
    });

    test('testSignatureExpirationLedgers_negativeThrows', () {
      expect(
        () => OZSmartAccountConfig(
          rpcUrl: _validRpcUrl,
          networkPassphrase: _validPassphrase,
          accountWasmHash: _validWasmHash,
          webauthnVerifierAddress: _validVerifier,
          signatureExpirationLedgers: -1,
        ),
        throwsA(
          isA<SmartAccountInvalidConfig>().having(
            (e) => e.toString(),
            'message',
            contains('signatureExpirationLedgers must be >= 1'),
          ),
        ),
      );
    });

    test('testSignatureExpirationLedgers_largeValueAccepted', () {
      // No upper bound is enforced client-side; the network's maxEntryTTL
      // is the real ceiling, checked by the host at submission.
      final config = OZSmartAccountConfig(
        rpcUrl: _validRpcUrl,
        networkPassphrase: _validPassphrase,
        accountWasmHash: _validWasmHash,
        webauthnVerifierAddress: _validVerifier,
        signatureExpirationLedgers: 1000000,
      );
      expect(config.signatureExpirationLedgers, equals(1000000));
    });

    test('testSignatureExpirationLedgers_previousCapValueAccepted', () {
      // 535680 was formerly the upper cap; it is now an ordinary accepted value.
      final config = OZSmartAccountConfig(
        rpcUrl: _validRpcUrl,
        networkPassphrase: _validPassphrase,
        accountWasmHash: _validWasmHash,
        webauthnVerifierAddress: _validVerifier,
        signatureExpirationLedgers: 535680,
      );
      expect(config.signatureExpirationLedgers, equals(535680));
    });

    test('testTimeoutInSeconds_zeroAccepted', () {
      final config = OZSmartAccountConfig(
        rpcUrl: _validRpcUrl,
        networkPassphrase: _validPassphrase,
        accountWasmHash: _validWasmHash,
        webauthnVerifierAddress: _validVerifier,
        timeoutInSeconds: 0,
      );
      expect(config.timeoutInSeconds, equals(0));
    });

    test('testTimeoutInSeconds_negativeThrows', () {
      expect(
        () => OZSmartAccountConfig(
          rpcUrl: _validRpcUrl,
          networkPassphrase: _validPassphrase,
          accountWasmHash: _validWasmHash,
          webauthnVerifierAddress: _validVerifier,
          timeoutInSeconds: -5,
        ),
        throwsA(
          isA<SmartAccountInvalidConfig>().having(
            (e) => e.toString(),
            'message',
            contains('timeoutInSeconds must be >= 0'),
          ),
        ),
      );
    });

    test('testTimeoutInSeconds_largeValueAccepted', () {
      final config = OZSmartAccountConfig(
        rpcUrl: _validRpcUrl,
        networkPassphrase: _validPassphrase,
        accountWasmHash: _validWasmHash,
        webauthnVerifierAddress: _validVerifier,
        timeoutInSeconds: 100000,
      );
      expect(config.timeoutInSeconds, equals(100000));
    });

    test('testTimeoutInSeconds_accepted', () {
      final config = OZSmartAccountConfig(
        rpcUrl: _validRpcUrl,
        networkPassphrase: _validPassphrase,
        accountWasmHash: _validWasmHash,
        webauthnVerifierAddress: _validVerifier,
        timeoutInSeconds: 600,
      );
      expect(config.timeoutInSeconds, equals(600));
    });

    test('testMaxContextRuleScanId_negativeThrows', () {
      expect(
        () => OZSmartAccountConfig(
          rpcUrl: _validRpcUrl,
          networkPassphrase: _validPassphrase,
          accountWasmHash: _validWasmHash,
          webauthnVerifierAddress: _validVerifier,
          maxContextRuleScanId: -1,
        ),
        throwsA(
          isA<SmartAccountInvalidConfig>().having(
            (e) => e.toString(),
            'message',
            contains('maxContextRuleScanId must be non-negative'),
          ),
        ),
      );
    });

    test('testMaxContextRuleScanId_zeroAccepted', () {
      final config = OZSmartAccountConfig(
        rpcUrl: _validRpcUrl,
        networkPassphrase: _validPassphrase,
        accountWasmHash: _validWasmHash,
        webauthnVerifierAddress: _validVerifier,
        maxContextRuleScanId: 0,
      );
      expect(config.maxContextRuleScanId, 0);
    });

    test('testBuilder_webauthnProvider_setter', () {
      final config = OZSmartAccountConfig.builder(
        rpcUrl: _validRpcUrl,
        networkPassphrase: _validPassphrase,
        accountWasmHash: _validWasmHash,
        webauthnVerifierAddress: _validVerifier,
      ).webauthnProvider(null).build();

      expect(config.webauthnProvider, isNull);
    });

    test('testBuilder_storage_setter', () {
      final storage = OZInMemoryStorageAdapter();
      final config = OZSmartAccountConfig.builder(
        rpcUrl: _validRpcUrl,
        networkPassphrase: _validPassphrase,
        accountWasmHash: _validWasmHash,
        webauthnVerifierAddress: _validVerifier,
      ).storage(storage).build();

      expect(config.storage, same(storage));
    });

    test('testBuilder_externalWallet_setter', () {
      final config = OZSmartAccountConfig.builder(
        rpcUrl: _validRpcUrl,
        networkPassphrase: _validPassphrase,
        accountWasmHash: _validWasmHash,
        webauthnVerifierAddress: _validVerifier,
      ).externalWallet(null).build();

      expect(config.externalWallet, isNull);
    });

    test('testBuilder_externalEd25519Adapter_setter', () {
      final config = OZSmartAccountConfig.builder(
        rpcUrl: _validRpcUrl,
        networkPassphrase: _validPassphrase,
        accountWasmHash: _validWasmHash,
        webauthnVerifierAddress: _validVerifier,
      ).externalEd25519Adapter(null).build();

      expect(config.externalEd25519Adapter, isNull);
    });

    test('testBuilder_maxContextRuleScanId_setter', () {
      final config = OZSmartAccountConfig.builder(
        rpcUrl: _validRpcUrl,
        networkPassphrase: _validPassphrase,
        accountWasmHash: _validWasmHash,
        webauthnVerifierAddress: _validVerifier,
      ).maxContextRuleScanId(25).build();

      expect(config.maxContextRuleScanId, 25);
    });

    test('testUseUpgradedAuth_defaultsToTrue', () {
      expect(_validConfig().useUpgradedAuth, isTrue);
    });

    test('testBuilder_useUpgradedAuth_setter', () {
      final config = OZSmartAccountConfig.builder(
        rpcUrl: _validRpcUrl,
        networkPassphrase: _validPassphrase,
        accountWasmHash: _validWasmHash,
        webauthnVerifierAddress: _validVerifier,
      ).useUpgradedAuth(false).build();

      expect(config.useUpgradedAuth, isFalse);
      expect(
        config.useUpgradedAuthForWalletSigners,
        isTrue,
        reason: 'the wallet-signer flag is set separately',
      );
    });

    test('testUseUpgradedAuth_copyWithAndEquality', () {
      final original = _validConfig();
      final optedOut = original.copyWith(useUpgradedAuth: false);

      expect(optedOut.useUpgradedAuth, isFalse);
      expect(
        optedOut.useUpgradedAuthForWalletSigners,
        isTrue,
        reason:
            'copyWith must not carry the flag over to the '
            'wallet-signer flag',
      );
      expect(
        original.useUpgradedAuth,
        isTrue,
        reason: 'copyWith must not mutate the original',
      );
      expect(original == optedOut, isFalse);
      expect(optedOut.hashCode == original.hashCode, isFalse);
      expect(optedOut.copyWith(useUpgradedAuth: true), equals(original));
    });

    test('testUseUpgradedAuth_isIndependentOfWalletSignerFlag', () {
      final base = _validConfig();
      final simulationOptOut = base.copyWith(useUpgradedAuth: false);
      final walletOptOut = base.copyWith(
        useUpgradedAuthForWalletSigners: false,
      );

      expect(simulationOptOut == walletOptOut, isFalse);
      expect(simulationOptOut.useUpgradedAuthForWalletSigners, isTrue);
      expect(walletOptOut.useUpgradedAuth, isTrue);
    });

    test('testUseUpgradedAuthForWalletSigners_defaultsToTrue', () {
      expect(_validConfig().useUpgradedAuthForWalletSigners, isTrue);
    });

    test('testBuilder_useUpgradedAuthForWalletSigners_setter', () {
      final config = OZSmartAccountConfig.builder(
        rpcUrl: _validRpcUrl,
        networkPassphrase: _validPassphrase,
        accountWasmHash: _validWasmHash,
        webauthnVerifierAddress: _validVerifier,
      ).useUpgradedAuthForWalletSigners(false).build();

      expect(config.useUpgradedAuthForWalletSigners, isFalse);
    });

    test('testUseUpgradedAuthForWalletSigners_copyWithAndEquality', () {
      final original = _validConfig();
      final optedOut = original.copyWith(
        useUpgradedAuthForWalletSigners: false,
      );

      expect(optedOut.useUpgradedAuthForWalletSigners, isFalse);
      expect(
        original.useUpgradedAuthForWalletSigners,
        isTrue,
        reason: 'copyWith must not mutate the original',
      );
      expect(original == optedOut, isFalse);
      expect(optedOut.hashCode == original.hashCode, isFalse);
      expect(
        optedOut.copyWith(useUpgradedAuthForWalletSigners: true),
        equals(original),
      );
    });

    test('testCreateDefaultDeployer_succeeds', () async {
      final deployer = await OZSmartAccountConfig.createDefaultDeployer();
      expect(deployer, isNotNull);
      expect(deployer.accountId.startsWith('G'), isTrue);
    });

    // -------------------------------------------------------------------------
    // copyWith — externalEd25519Adapter both branches
    //
    // The sentinel flag pattern mirrors the existing setExternalWallet pattern.
    // Both branches of the ternary in copyWith must be exercised:
    //   (a) without the flag → the adapter is preserved from the original.
    //   (b) with the flag + null → the adapter is cleared to null.
    // -------------------------------------------------------------------------

    test(
      'testCopyWith_externalEd25519Adapter_withoutFlag_preservesOriginalAdapter',
      () {
        final adapter = _StubEd25519Adapter();
        final original = OZSmartAccountConfig(
          rpcUrl: _validRpcUrl,
          networkPassphrase: _validPassphrase,
          accountWasmHash: _validWasmHash,
          webauthnVerifierAddress: _validVerifier,
          externalEd25519Adapter: adapter,
        );

        // copyWith without setExternalEd25519Adapter: true must preserve the
        // adapter from the original config even when the param is omitted.
        final copied = original.copyWith(sessionExpiryMs: 999000);

        expect(
          identical(copied.externalEd25519Adapter, adapter),
          isTrue,
          reason:
              'externalEd25519Adapter must be preserved when setExternalEd25519Adapter is false',
        );
      },
    );

    test('testCopyWith_externalEd25519Adapter_withFlagAndNull_clearsAdapter', () {
      final adapter = _StubEd25519Adapter();
      final original = OZSmartAccountConfig(
        rpcUrl: _validRpcUrl,
        networkPassphrase: _validPassphrase,
        accountWasmHash: _validWasmHash,
        webauthnVerifierAddress: _validVerifier,
        externalEd25519Adapter: adapter,
      );

      // Setting the sentinel flag to true with a null adapter must clear the
      // field to null in the produced config.
      final cleared = original.copyWith(
        setExternalEd25519Adapter: true,
        externalEd25519Adapter: null,
      );

      expect(
        cleared.externalEd25519Adapter,
        isNull,
        reason:
            'externalEd25519Adapter must be null when setExternalEd25519Adapter is true and adapter is null',
      );
    });

    test(
      'testCopyWith_externalEd25519Adapter_withFlagAndNonNull_replacesAdapter',
      () {
        final original = OZSmartAccountConfig(
          rpcUrl: _validRpcUrl,
          networkPassphrase: _validPassphrase,
          accountWasmHash: _validWasmHash,
          webauthnVerifierAddress: _validVerifier,
        );
        final adapter = _StubEd25519Adapter();

        final updated = original.copyWith(
          setExternalEd25519Adapter: true,
          externalEd25519Adapter: adapter,
        );

        expect(
          identical(updated.externalEd25519Adapter, adapter),
          isTrue,
          reason: 'copyWith with flag true must install the supplied adapter',
        );
      },
    );

    test('testEquality_differentExternalEd25519Adapter_notEqual', () {
      final a = OZSmartAccountConfig(
        rpcUrl: _validRpcUrl,
        networkPassphrase: _validPassphrase,
        accountWasmHash: _validWasmHash,
        webauthnVerifierAddress: _validVerifier,
        externalEd25519Adapter: _StubEd25519Adapter(),
      );
      final b = OZSmartAccountConfig(
        rpcUrl: _validRpcUrl,
        networkPassphrase: _validPassphrase,
        accountWasmHash: _validWasmHash,
        webauthnVerifierAddress: _validVerifier,
        externalEd25519Adapter: _StubEd25519Adapter(),
      );

      // Two distinct adapter instances must break equality (identical() check).
      expect(a == b, isFalse);
    });

    test('testEquality_sameExternalEd25519AdapterInstance_equal', () {
      final adapter = _StubEd25519Adapter();
      final a = OZSmartAccountConfig(
        rpcUrl: _validRpcUrl,
        networkPassphrase: _validPassphrase,
        accountWasmHash: _validWasmHash,
        webauthnVerifierAddress: _validVerifier,
        externalEd25519Adapter: adapter,
      );
      final b = OZSmartAccountConfig(
        rpcUrl: _validRpcUrl,
        networkPassphrase: _validPassphrase,
        accountWasmHash: _validWasmHash,
        webauthnVerifierAddress: _validVerifier,
        externalEd25519Adapter: adapter,
      );

      // Same instance must produce equal configs.
      expect(a == b, isTrue);
      expect(a.hashCode, equals(b.hashCode));
    });

    // -------------------------------------------------------------------------
    // sorobanServer — same identity-equality and copyWith sentinel-flag
    // contract as externalEd25519Adapter.
    // -------------------------------------------------------------------------

    test('testCopyWith_sorobanServer_withoutFlag_preservesOriginalServer', () {
      final server = SorobanServer(_validRpcUrl);
      final original = OZSmartAccountConfig(
        rpcUrl: _validRpcUrl,
        networkPassphrase: _validPassphrase,
        accountWasmHash: _validWasmHash,
        webauthnVerifierAddress: _validVerifier,
        sorobanServer: server,
      );

      final copied = original.copyWith(sessionExpiryMs: 999000);

      expect(
        identical(copied.sorobanServer, server),
        isTrue,
        reason:
            'sorobanServer must be preserved when setSorobanServer is false',
      );
    });

    test('testCopyWith_sorobanServer_withFlagAndNull_clearsServer', () {
      final server = SorobanServer(_validRpcUrl);
      final original = OZSmartAccountConfig(
        rpcUrl: _validRpcUrl,
        networkPassphrase: _validPassphrase,
        accountWasmHash: _validWasmHash,
        webauthnVerifierAddress: _validVerifier,
        sorobanServer: server,
      );

      final cleared = original.copyWith(
        setSorobanServer: true,
        sorobanServer: null,
      );

      expect(
        cleared.sorobanServer,
        isNull,
        reason:
            'sorobanServer must be null when setSorobanServer is true and server is null',
      );
    });

    test('testCopyWith_sorobanServer_withFlagAndNonNull_replacesServer', () {
      final original = OZSmartAccountConfig(
        rpcUrl: _validRpcUrl,
        networkPassphrase: _validPassphrase,
        accountWasmHash: _validWasmHash,
        webauthnVerifierAddress: _validVerifier,
      );
      final server = SorobanServer(_validRpcUrl);

      final updated = original.copyWith(
        setSorobanServer: true,
        sorobanServer: server,
      );

      expect(
        identical(updated.sorobanServer, server),
        isTrue,
        reason: 'copyWith with flag true must install the supplied server',
      );
    });

    test('testBuilder_sorobanServer_setsServer', () {
      final server = SorobanServer(_validRpcUrl);
      final config = OZSmartAccountConfig.builder(
        rpcUrl: _validRpcUrl,
        networkPassphrase: _validPassphrase,
        accountWasmHash: _validWasmHash,
        webauthnVerifierAddress: _validVerifier,
      ).sorobanServer(server).build();

      expect(identical(config.sorobanServer, server), isTrue);
    });

    test('testEquality_differentSorobanServerInstance_notEqual', () {
      final a = OZSmartAccountConfig(
        rpcUrl: _validRpcUrl,
        networkPassphrase: _validPassphrase,
        accountWasmHash: _validWasmHash,
        webauthnVerifierAddress: _validVerifier,
        sorobanServer: SorobanServer(_validRpcUrl),
      );
      final b = OZSmartAccountConfig(
        rpcUrl: _validRpcUrl,
        networkPassphrase: _validPassphrase,
        accountWasmHash: _validWasmHash,
        webauthnVerifierAddress: _validVerifier,
        sorobanServer: SorobanServer(_validRpcUrl),
      );

      // Two distinct server instances must break equality (identical() check).
      expect(a == b, isFalse);
    });

    test('testEquality_sameSorobanServerInstance_equal', () {
      final server = SorobanServer(_validRpcUrl);
      final a = OZSmartAccountConfig(
        rpcUrl: _validRpcUrl,
        networkPassphrase: _validPassphrase,
        accountWasmHash: _validWasmHash,
        webauthnVerifierAddress: _validVerifier,
        sorobanServer: server,
      );
      final b = OZSmartAccountConfig(
        rpcUrl: _validRpcUrl,
        networkPassphrase: _validPassphrase,
        accountWasmHash: _validWasmHash,
        webauthnVerifierAddress: _validVerifier,
        sorobanServer: server,
      );

      // Same instance must produce equal configs.
      expect(a == b, isTrue);
      expect(a.hashCode, equals(b.hashCode));
    });
  });

  group('acceptedWasmHashes', () {
    const hash1e51 =
        '1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a';
    const hash073 =
        '203e2970d9fed24fb5fca2e0aeebb3c1e4648b76dd6601567178e6474c9fec6f';
    const hash080 =
        'c514d35ea67eaea9bfc1fb3327854c0c06111bc1ddebd4fe217c504c1004b9e1';
    final unmappedHash = 'f' * 64;

    OZSmartAccountConfig makeConfig({
      String accountWasmHash = hash1e51,
      Map<String, OZAuthDigestScheme> authDigestSchemes =
          const <String, OZAuthDigestScheme>{},
      List<String>? acceptedWasmHashes,
    }) => OZSmartAccountConfig(
      rpcUrl: _validRpcUrl,
      networkPassphrase: _validPassphrase,
      accountWasmHash: accountWasmHash,
      webauthnVerifierAddress: _validVerifier,
      authDigestSchemes: authDigestSchemes,
      acceptedWasmHashes: acceptedWasmHashes,
    );

    test('default resolves to lowercase accountWasmHash alone', () {
      final config = makeConfig(accountWasmHash: hash1e51.toUpperCase());

      expect(config.acceptedWasmHashes, const <String>[hash1e51]);
      expect(
        () => config.acceptedWasmHashes.add(hash073),
        throwsUnsupportedError,
      );
    });

    test('explicit empty list throws SmartAccountInvalidConfig', () {
      expect(
        () => makeConfig(acceptedWasmHashes: const <String>[]),
        throwsA(
          isA<SmartAccountInvalidConfig>().having(
            (e) => e.message,
            'message',
            'Invalid configuration: acceptedWasmHashes must not be empty; '
                'omit it to accept only accountWasmHash',
          ),
        ),
      );
    });

    test('invalid hex entries throw naming the entry', () {
      for (final bad in <String>['a' * 63, 'g' * 64]) {
        expect(
          () => makeConfig(acceptedWasmHashes: <String>[hash1e51, bad]),
          throwsA(
            isA<SmartAccountInvalidConfig>().having(
              (e) => e.message,
              'message',
              'Invalid configuration: acceptedWasmHashes entry must be a '
                  '64-character hex string (SHA-256 of WASM), got: $bad',
            ),
          ),
        );
      }
    });

    test(
      'uppercase and mixed-case entries normalize and collapse duplicates',
      () {
        final mixed =
            '${hash073.substring(0, 32).toUpperCase()}${hash073.substring(32)}';
        final config = makeConfig(
          acceptedWasmHashes: <String>[
            hash1e51.toUpperCase(),
            mixed,
            hash1e51,
            hash073.toUpperCase(),
          ],
        );

        expect(config.acceptedWasmHashes, const <String>[hash1e51, hash073]);
        expect(config.acceptedCodeSchemes, const <String, OZAuthDigestScheme>{
          hash1e51: OZAuthDigestScheme.legacyConcat,
          hash073: OZAuthDigestScheme.legacyConcat,
        });
      },
    );

    test('list without accountWasmHash throws naming accountWasmHash', () {
      expect(
        () => makeConfig(
          accountWasmHash: hash1e51.toUpperCase(),
          acceptedWasmHashes: const <String>[hash073, hash080],
        ),
        throwsA(
          isA<SmartAccountInvalidConfig>().having(
            (e) => e.message,
            'message',
            'Invalid configuration: acceptedWasmHashes must contain '
                'accountWasmHash ($hash1e51)',
          ),
        ),
      );
    });

    test('unmapped entry throws unless mapped in authDigestSchemes', () {
      expect(
        () => makeConfig(acceptedWasmHashes: <String>[hash1e51, unmappedHash]),
        throwsA(
          isA<SmartAccountInvalidConfig>().having(
            (e) => e.message,
            'message',
            'Invalid configuration: acceptedWasmHashes entry $unmappedHash '
                'has no digest scheme; add it to authDigestSchemes',
          ),
        ),
      );

      final mapped = makeConfig(
        acceptedWasmHashes: <String>[hash1e51, unmappedHash],
        authDigestSchemes: <String, OZAuthDigestScheme>{
          unmappedHash: OZAuthDigestScheme.preimageV1,
        },
      );
      expect(mapped.acceptedWasmHashes, <String>[hash1e51, unmappedHash]);
      expect(
        mapped.acceptedCodeSchemes[unmappedHash],
        OZAuthDigestScheme.preimageV1,
      );
    });

    test(
      'built-in table maps 1b5f4534, 203e2970 and c514d35e without config',
      () {
        final c1 = makeConfig(accountWasmHash: hash1e51);
        final c2 = makeConfig(accountWasmHash: hash073);
        final c3 = makeConfig(accountWasmHash: hash080);

        expect(
          c1.acceptedCodeSchemes[hash1e51],
          OZAuthDigestScheme.legacyConcat,
        );
        expect(
          c2.acceptedCodeSchemes[hash073],
          OZAuthDigestScheme.legacyConcat,
        );
        expect(c3.acceptedCodeSchemes[hash080], OZAuthDigestScheme.preimageV1);
      },
    );

    test('builder and copyWith pass acceptedWasmHashes through', () {
      final built = OZSmartAccountConfig.builder(
        rpcUrl: _validRpcUrl,
        networkPassphrase: _validPassphrase,
        accountWasmHash: hash1e51,
        webauthnVerifierAddress: _validVerifier,
      ).acceptedWasmHashes(const <String>[hash1e51, hash073]).build();

      expect(built.acceptedWasmHashes, const <String>[hash1e51, hash073]);
      expect(
        built.copyWith(timeoutInSeconds: 45).acceptedWasmHashes,
        const <String>[hash1e51, hash073],
      );
      expect(
        built
            .copyWith(acceptedWasmHashes: const <String>[hash1e51, hash080])
            .acceptedWasmHashes,
        const <String>[hash1e51, hash080],
      );
    });

    test('builder setting a list then null builds the default', () {
      final built =
          OZSmartAccountConfig.builder(
                rpcUrl: _validRpcUrl,
                networkPassphrase: _validPassphrase,
                accountWasmHash: hash1e51,
                webauthnVerifierAddress: _validVerifier,
              )
              .acceptedWasmHashes(const <String>[hash1e51, hash073])
              .acceptedWasmHashes(null)
              .build();

      expect(built.acceptedWasmHashes, const <String>[hash1e51]);
      expect(built, equals(makeConfig(accountWasmHash: hash1e51)));
    });

    test(
      'copyWith follows accountWasmHash when omitted, validates explicit list',
      () {
        final implicitConfig = makeConfig(accountWasmHash: hash1e51);
        final copiedImplicit = implicitConfig.copyWith(
          accountWasmHash: hash080,
        );
        expect(copiedImplicit.acceptedWasmHashes, const <String>[hash080]);
        expect(
          copiedImplicit.acceptedCodeSchemes,
          const <String, OZAuthDigestScheme>{
            hash080: OZAuthDigestScheme.preimageV1,
          },
        );

        final explicitConfig = makeConfig(
          accountWasmHash: hash1e51,
          acceptedWasmHashes: const <String>[hash1e51, hash073],
        );
        expect(
          () => explicitConfig.copyWith(accountWasmHash: hash080),
          throwsA(
            isA<SmartAccountInvalidConfig>().having(
              (e) => e.message,
              'message',
              'Invalid configuration: acceptedWasmHashes must contain '
                  'accountWasmHash ($hash080)',
            ),
          ),
        );
      },
    );

    test('equality and hashCode compare resolved acceptedWasmHashes', () {
      final defaultConfig = makeConfig(accountWasmHash: hash1e51);
      final explicitUpper = makeConfig(
        accountWasmHash: hash1e51,
        acceptedWasmHashes: <String>[hash1e51.toUpperCase()],
      );
      final wider = makeConfig(
        accountWasmHash: hash1e51,
        acceptedWasmHashes: const <String>[hash1e51, hash073],
      );

      expect(defaultConfig, equals(explicitUpper));
      expect(defaultConfig.hashCode, equals(explicitUpper.hashCode));
      expect(defaultConfig == wider, isFalse);
    });
  });

  group('birth profile configuration', () {
    const hash1e51 =
        '1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a';
    final unmappedHash = 'f' * 64;
    final policy = StrKey.encodeContractId(Uint8List(32));
    final policySet = <String, OZPolicyInstallParams>{
      policy: const OZSimpleThresholdPolicyParams(threshold: 1),
    };

    OZSmartAccountConfig makeConfig({
      String networkPassphrase = _validPassphrase,
      List<String>? acceptedBirthWasmHashes,
      List<String> acceptedDeployers = const <String>[],
      List<Map<String, OZPolicyInstallParams>> acceptedPolicySets =
          const <Map<String, OZPolicyInstallParams>>[],
      OZHorizonUrl horizonUrl = const OZHorizonUrlNetworkDefault(),
    }) => OZSmartAccountConfig(
      rpcUrl: _validRpcUrl,
      networkPassphrase: networkPassphrase,
      accountWasmHash: hash1e51.toUpperCase(),
      webauthnVerifierAddress: _validVerifier,
      acceptedBirthWasmHashes: acceptedBirthWasmHashes,
      acceptedDeployers: acceptedDeployers,
      acceptedPolicySets: acceptedPolicySets,
      horizonUrl: horizonUrl,
    );

    Matcher invalidConfig(String message) => throwsA(
      isA<SmartAccountInvalidConfig>().having(
        (e) => e.message,
        'message',
        'Invalid configuration: $message',
      ),
    );

    test('defaults', () {
      final config = makeConfig();
      expect(config.acceptedBirthWasmHashes, const <String>[hash1e51]);
      expect(config.acceptedDeployers, isEmpty);
      expect(config.acceptedPolicySets, isEmpty);
      expect(config.encodedAcceptedPolicySets, isEmpty);
      expect(config.horizonUrl, const OZHorizonUrlNetworkDefault());
    });

    test('acceptedBirthWasmHashes needs no digest scheme and normalizes', () {
      final config = makeConfig(
        acceptedBirthWasmHashes: <String>[
          unmappedHash.toUpperCase(),
          hash1e51,
          unmappedHash,
        ],
      );
      expect(config.acceptedBirthWasmHashes, <String>[unmappedHash, hash1e51]);
      expect(config.acceptedWasmHashes, const <String>[hash1e51]);
    });

    test('acceptedBirthWasmHashes refuses an empty or invalid list', () {
      expect(
        () => makeConfig(acceptedBirthWasmHashes: const <String>[]),
        invalidConfig(
          'acceptedBirthWasmHashes must not be empty; omit it to accept only '
          'accountWasmHash',
        ),
      );
      expect(
        () => makeConfig(acceptedBirthWasmHashes: <String>[hash1e51, 'a' * 63]),
        invalidConfig(
          'acceptedBirthWasmHashes entry must be a 64-character hex string '
          '(SHA-256 of WASM), got: ${'a' * 63}',
        ),
      );
      expect(
        () => makeConfig(acceptedBirthWasmHashes: <String>[unmappedHash]),
        invalidConfig(
          'acceptedBirthWasmHashes must contain accountWasmHash ($hash1e51)',
        ),
      );
      final seed = KeyPair.random().secretSeed;
      expect(
        () => makeConfig(acceptedBirthWasmHashes: <String>[seed]),
        throwsA(
          isA<SmartAccountInvalidConfig>().having(
            (e) => e.message,
            'message',
            allOf(contains('a secret seed (S...)'), isNot(contains(seed))),
          ),
        ),
      );
    });

    test('acceptedDeployers takes account addresses only', () {
      final deployer = KeyPair.random().accountId;
      expect(makeConfig(acceptedDeployers: [deployer]).acceptedDeployers, [
        deployer,
      ]);
      expect(
        () => makeConfig(acceptedDeployers: [deployer, _validVerifier]),
        invalidConfig(
          'acceptedDeployers entry must be an account (G...) address, got: '
          'a contract (C...) address: $_validVerifier',
        ),
      );
      final seed = KeyPair.random().secretSeed;
      expect(
        () => makeConfig(acceptedDeployers: [seed]),
        throwsA(
          isA<SmartAccountInvalidConfig>().having(
            (e) => e.message,
            'message',
            allOf(contains('a secret seed (S...)'), isNot(contains(seed))),
          ),
        ),
      );
    });

    test('acceptedPolicySets are validated and encoded at construction', () {
      final config = makeConfig(
        acceptedPolicySets: [<String, OZPolicyInstallParams>{}, policySet],
      );
      expect(
        config.encodedAcceptedPolicySets.map(OZPolicyManager.scValToXdrBytes),
        [
          OZPolicyManager.scValToXdrBytes(
            XdrSCVal.forMap(const <XdrSCMapEntry>[]),
          ),
          OZPolicyManager.scValToXdrBytes(
            OZPolicyManager.policiesToScVal({
              policy: policySet[policy]!.toScVal(),
            }),
          ),
        ],
      );
      expect(
        () => makeConfig(
          acceptedPolicySets: [
            policySet,
            <String, OZPolicyInstallParams>{
              policy: const OZSimpleThresholdPolicyParams(threshold: 0),
            },
          ],
        ),
        throwsA(
          isA<SmartAccountInvalidConfig>().having(
            (e) => e.message,
            'message',
            startsWith('Invalid configuration: acceptedPolicySets[1]: '),
          ),
        ),
      );
    });

    test('horizonUrl resolves the network default, disabled and custom', () {
      expect(
        makeConfig().effectiveHorizonUrl(),
        'https://horizon-testnet.stellar.org',
      );
      expect(
        makeConfig(networkPassphrase: _publicPassphrase).effectiveHorizonUrl(),
        'https://horizon.stellar.org',
      );
      expect(
        makeConfig(
          networkPassphrase: 'Standalone Network ; February 2017',
        ).effectiveHorizonUrl(),
        isNull,
      );
      expect(
        makeConfig(
          horizonUrl: const OZHorizonUrlDisabled(),
        ).effectiveHorizonUrl(),
        isNull,
      );
      expect(
        makeConfig(
          horizonUrl: const OZHorizonUrlCustom('https://history.example/'),
        ).effectiveHorizonUrl(),
        'https://history.example',
      );
      expect(
        makeConfig(
          horizonUrl: const OZHorizonUrlCustom('http://localhost:8000'),
        ).effectiveHorizonUrl(),
        'http://localhost:8000',
      );
    });

    test('a custom horizonUrl uses the indexer URL rule', () {
      expect(
        () => makeConfig(
          horizonUrl: const OZHorizonUrlCustom('http://history.example'),
        ),
        invalidConfig(
          'Horizon URL must use HTTPS (or http://localhost for development): '
          'http://history.example',
        ),
      );
      expect(
        () => makeConfig(horizonUrl: const OZHorizonUrlCustom('https://')),
        invalidConfig('Horizon URL must include a host: https://'),
      );
    });

    test('builder, copyWith and equality carry the new fields', () {
      final deployer = KeyPair.random().accountId;
      const custom = OZHorizonUrlCustom('https://history.example');
      final built =
          OZSmartAccountConfig.builder(
                rpcUrl: _validRpcUrl,
                networkPassphrase: _validPassphrase,
                accountWasmHash: hash1e51.toUpperCase(),
                webauthnVerifierAddress: _validVerifier,
              )
              .acceptedBirthWasmHashes([hash1e51, unmappedHash])
              .acceptedDeployers([deployer])
              .acceptedPolicySets([policySet])
              .horizonUrl(custom)
              .build();
      final direct = makeConfig(
        acceptedBirthWasmHashes: [hash1e51, unmappedHash],
        acceptedDeployers: [deployer],
        acceptedPolicySets: [policySet],
        horizonUrl: custom,
      );
      expect(built, direct);
      expect(built.hashCode, direct.hashCode);
      expect(
        built.copyWith(timeoutInSeconds: 45).copyWith(timeoutInSeconds: 30),
        direct,
      );

      for (final changed in [
        built.copyWith(acceptedBirthWasmHashes: [hash1e51]),
        built.copyWith(acceptedDeployers: const <String>[]),
        built.copyWith(acceptedPolicySets: const []),
        built.copyWith(horizonUrl: const OZHorizonUrlDisabled()),
      ]) {
        expect(changed == direct, isFalse);
      }
      // New instances, so equality does not rest on one canonical constant.
      final disabled = makeConfig(horizonUrl: OZHorizonUrlDisabled());
      final disabledAgain = makeConfig(horizonUrl: OZHorizonUrlDisabled());
      expect(disabled, disabledAgain);
      expect(disabled.hashCode, disabledAgain.hashCode);
      expect(disabled == makeConfig(), isFalse);
      final url = 'https://a.example';
      expect(OZHorizonUrlCustom(url), OZHorizonUrlCustom(url));
      expect(
        OZHorizonUrlCustom(url).hashCode,
        OZHorizonUrlCustom(url).hashCode,
      );
      expect(OZHorizonUrlCustom(url) == OZHorizonUrlCustom('$url/x'), isFalse);
    });
  });

  group('deployerSigner', () {
    final address = KeyPair.random().accountId;
    OZSmartAccountConfig Function(OZDeployerSigner?, KeyPair?) via(
      String entry,
    ) =>
        (signer, keypair) => switch (entry) {
          'constructor' => OZSmartAccountConfig(
            rpcUrl: _validRpcUrl,
            networkPassphrase: _validPassphrase,
            accountWasmHash: _validWasmHash,
            webauthnVerifierAddress: _validVerifier,
            deployerKeypair: keypair,
            deployerSigner: signer,
          ),
          'builder' => OZSmartAccountConfig.builder(
            rpcUrl: _validRpcUrl,
            networkPassphrase: _validPassphrase,
            accountWasmHash: _validWasmHash,
            webauthnVerifierAddress: _validVerifier,
          ).deployerKeypair(keypair).deployerSigner(signer).build(),
          _ => _validConfig().copyWith(
            deployerKeypair: keypair,
            deployerSigner: signer,
          ),
        };

    Matcher invalid(String details) => isA<SmartAccountInvalidConfig>().having(
      (e) => e.message,
      'message',
      'Invalid configuration: $details',
    );

    for (final entry in ['constructor', 'builder', 'copyWith']) {
      test('$entry refuses deployerKeypair with deployerSigner', () {
        expect(
          () => via(entry)(_TestDeployerSigner(address), KeyPair.random()),
          throwsA(
            invalid(
              'deployerKeypair and deployerSigner are mutually exclusive; '
              'set one of them',
            ),
          ),
        );
      });

      test('$entry refuses a signer address that is not a G-address', () {
        final seed = KeyPair.random().secretSeed;
        final muxed = StrKey.encodeStellarMuxedAccountId(Uint8List(40));
        final contract = StrKey.encodeContractId(Uint8List(32));
        final muxedContract = StrKey.encodeMuxedContractId(Uint8List(40));
        for (final (value, shown) in [
          (muxed, 'a muxed account (M...) address: $muxed'),
          (contract, 'a contract (C...) address: $contract'),
          (muxedContract, 'a muxed contract (W...) address: $muxedContract'),
          (seed, 'a secret seed (S...)'),
        ]) {
          expect(
            () => via(entry)(_TestDeployerSigner(value), null),
            throwsA(
              invalid(
                'deployerSigner.address must be an account (G...) address, '
                'got: $shown',
              ),
            ),
          );
        }
      });

      test('$entry carries the signer and resolves a deployer without a '
          'secret', () async {
        final signer = _TestDeployerSigner(address);
        final config = via(entry)(signer, null);

        expect(config.deployerSigner, same(signer));
        final deployer = await config.effectiveDeployer();
        expect(deployer.accountId, address);
        expect(deployer.canSign(), isFalse);

        final kit = OZSmartAccountKit.create(config: config);
        try {
          final first = await kit.getDeployer();
          expect(first.accountId, address);
          expect(first.canSign(), isFalse);
          expect(await kit.getDeployer(), same(first));
        } finally {
          await kit.close();
        }
      });
    }

    test('copyWith keeps or clears the signer', () {
      final signer = _TestDeployerSigner(address);
      final config = _validConfig().copyWith(deployerSigner: signer);

      expect(config.copyWith(timeoutInSeconds: 5).deployerSigner, same(signer));
      expect(
        config
            .copyWith(deployerSigner: null, setDeployerSigner: true)
            .deployerSigner,
        isNull,
      );
    });

    test('equality compares the signer by identity', () {
      final signer = _TestDeployerSigner(address);
      final config = _validConfig().copyWith(deployerSigner: signer);
      final copy = config.copyWith(timeoutInSeconds: config.timeoutInSeconds);
      final other = _validConfig().copyWith(
        deployerSigner: _TestDeployerSigner(address),
      );

      expect(_TestDeployerSigner(address), _TestDeployerSigner(address));
      expect(copy, config);
      expect(copy.hashCode, config.hashCode);
      expect(other == config, isFalse);
      expect(other == _validConfig(), isFalse);
    });
  });
}

/// An [OZDeployerSigner] whose instances all compare equal, so that config
/// equality must compare signers by identity to tell them apart.
class _TestDeployerSigner extends OZDeployerSigner {
  _TestDeployerSigner(this.address);

  @override
  final String address;

  @override
  Future<OZSignAuthEntryResult> signAuthEntry(
    String preimageXdr, {
    required OZSignAuthEntryOptions options,
  }) => throw UnsupportedError('not used in config tests');

  @override
  bool operator ==(Object other) => other is _TestDeployerSigner;

  @override
  int get hashCode => 0;
}

/// Minimal [OZExternalEd25519SignerAdapter] stub used to test equality and
/// copyWith behaviour. Never asked to sign in config-level tests.
class _StubEd25519Adapter extends OZExternalEd25519SignerAdapter {
  @override
  bool canSignFor(String verifierAddress, Uint8List publicKey) => false;

  @override
  Future<Uint8List> signAuthDigest(
    Uint8List authDigest,
    Uint8List publicKey,
  ) async => throw UnsupportedError(
    '_StubEd25519Adapter.signAuthDigest not used in config tests',
  );
}

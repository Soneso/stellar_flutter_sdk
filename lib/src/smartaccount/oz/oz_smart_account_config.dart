// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:meta/meta.dart';

import '../../soroban/contract_address_guard.dart';
import '../../key_pair.dart';
import '../../util.dart';
import '../../xdr/xdr.dart';
import '../core/smart_account_errors.dart';
import '../core/web_authn_provider.dart';
import 'oz_constants.dart';
import 'oz_external_signer_manager.dart';
import '../../soroban/soroban_server.dart';
import 'oz_http_internal.dart';
import 'oz_indexer_client.dart';
import 'oz_policy_manager.dart';
import 'oz_smart_account_auth.dart';
import 'oz_storage_adapter.dart';
import 'oz_validation.dart';

/// Account WASM hashes (lowercase hex) whose digest scheme needs no
/// configuration. Configured [OZSmartAccountConfig.authDigestSchemes] entries
/// take precedence.
const Map<String, OZAuthDigestScheme> _knownAuthDigestSchemes =
    <String, OZAuthDigestScheme>{
      // stellar-contracts 1e513890 (Stellar CLI 27.0.0)
      '1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a':
          OZAuthDigestScheme.legacyConcat,
      // stellar-accounts 0.7.3 (Stellar CLI 27.0.0)
      '203e2970d9fed24fb5fca2e0aeebb3c1e4648b76dd6601567178e6474c9fec6f':
          OZAuthDigestScheme.legacyConcat,
      // stellar-accounts 0.8.0 (Stellar CLI 28.1.0)
      'c514d35ea67eaea9bfc1fb3327854c0c06111bc1ddebd4fe217c504c1004b9e1':
          OZAuthDigestScheme.preimageV1,
    };

final RegExp _wasmHashPattern = RegExp(r'^[0-9a-fA-F]{64}$');

/// SDF's public Horizon server per network passphrase.
const Map<String, String> _defaultHorizonUrls = <String, String>{
  'Test SDF Network ; September 2015': 'https://horizon-testnet.stellar.org',
  'Public Global Stellar Network ; September 2015':
      'https://horizon.stellar.org',
};

/// The Horizon server from which the kit reads a wallet's creation
/// transaction when the RPC no longer holds it. See
/// [OZSmartAccountConfig.horizonUrl].
sealed class OZHorizonUrl {
  const OZHorizonUrl();
}

/// SDF's Horizon on testnet and mainnet; no Horizon on other networks.
final class OZHorizonUrlNetworkDefault extends OZHorizonUrl {
  /// Selects SDF's Horizon for testnet and mainnet.
  const OZHorizonUrlNetworkDefault();

  @override
  bool operator ==(Object other) => other is OZHorizonUrlNetworkDefault;

  @override
  int get hashCode => (OZHorizonUrlNetworkDefault).hashCode;
}

/// No Horizon: the creation transaction is read from the RPC only.
final class OZHorizonUrlDisabled extends OZHorizonUrl {
  /// Selects no Horizon.
  const OZHorizonUrlDisabled();

  @override
  bool operator ==(Object other) => other is OZHorizonUrlDisabled;

  @override
  int get hashCode => (OZHorizonUrlDisabled).hashCode;
}

/// A Horizon server at [url], for example a full-history provider. The URL
/// uses HTTPS, or `http://` against localhost.
final class OZHorizonUrlCustom extends OZHorizonUrl {
  /// Selects the Horizon server at [url].
  const OZHorizonUrlCustom(this.url);

  /// The Horizon base URL.
  final String url;

  @override
  bool operator ==(Object other) =>
      other is OZHorizonUrlCustom && other.url == url;

  @override
  int get hashCode => url.hashCode;
}

/// Signs the wallet deployments of the app's own deployer account, for
/// example on the app's backend, so that the app holds no secret of it.
abstract class OZDeployerSigner {
  const OZDeployerSigner();

  /// The deployer account (G...). Every wallet address derives from it.
  String get address;

  /// Returns [entryXdr] signed, as base64 `SorobanAuthorizationEntry` XDR.
  ///
  /// [entryXdr] is the base64 XDR of the wallet creation entry of [address],
  /// complete except for the signature. The SDK deploys the returned entry
  /// as it is; the network checks its signatures against the account's
  /// signers and thresholds.
  Future<String> signAuthEntry(String entryXdr);
}

/// Configuration for OpenZeppelin Smart Account operations.
///
/// Defines all parameters required to interact with OpenZeppelin smart
/// accounts on Stellar/Soroban: network connectivity settings, contract
/// addresses, and operational parameters.
///
/// Example:
///
/// ```dart
/// final config = OZSmartAccountConfig(
///   rpcUrl: 'https://soroban-testnet.stellar.org',
///   networkPassphrase: 'Test SDF Network ; September 2015',
///   accountWasmHash: 'abc123...',
///   webauthnVerifierAddress: 'CBCD1234...',
/// );
///
/// // With custom settings using the builder
/// final customConfig = OZSmartAccountConfig.builder(
///   rpcUrl: 'https://soroban-testnet.stellar.org',
///   networkPassphrase: 'Test SDF Network ; September 2015',
///   accountWasmHash: 'abc123...',
///   webauthnVerifierAddress: 'CBCD1234...',
/// )
///     .sessionExpiryMs(86400000)
///     .relayerUrl('https://relayer.example.com')
///     .storage(myPersistentStorage)
///     .externalWallet(freighterAdapter)
///     .build();
/// ```
///
/// Throws [SmartAccountConfigurationException] if required parameters are blank or
/// invalid (e.g. `accountWasmHash` or an `authDigestSchemes` key is not a
/// 64-character hex string, two `authDigestSchemes` keys that differ only in
/// case map to different schemes, `webauthnVerifierAddress` is not a valid
/// C-address, an `acceptedWasmHashes` list that is empty, holds an entry
/// that is not a 64-character hex string, lacks `accountWasmHash`, or holds a
/// hash without a digest scheme, an `acceptedBirthWasmHashes` list that is
/// empty, holds an entry that is not a 64-character hex string or lacks
/// `accountWasmHash`, an `acceptedDeployers` entry that is not a G-address,
/// a `defaultPolicies` map or `acceptedPolicySets` entry that fails
/// validation or encoding, a custom `horizonUrl` without HTTPS or a host,
/// `deployerSigner` set together with `deployerKeypair`, or a
/// `deployerSigner` address that is not a G-address).
class OZSmartAccountConfig {
  /// Constructs a configuration for OpenZeppelin Smart Account operations.
  ///
  /// The required parameters [rpcUrl], [networkPassphrase], [accountWasmHash],
  /// and [webauthnVerifierAddress] are validated in the constructor; all
  /// optional parameters fall back to their documented defaults.
  ///
  /// When [storage] is omitted a fresh [OZInMemoryStorageAdapter] is allocated.
  /// All [OZInMemoryStorageAdapter] instances compare equal so two configs
  /// constructed with identical inputs (including the default storage) are
  /// equal as well.
  OZSmartAccountConfig({
    required this.rpcUrl,
    required this.networkPassphrase,
    required this.accountWasmHash,
    required this.webauthnVerifierAddress,
    this.deployerKeypair,
    this.deployerSigner,
    this.sessionExpiryMs = OZConstants.defaultSessionExpiryMs,
    this.signatureExpirationLedgers = Util.ledgersPerHour,
    this.timeoutInSeconds = OZConstants.defaultTimeoutSeconds,
    this.relayerUrl,
    this.indexerUrl,
    this.webauthnProvider,
    OZStorageAdapter? storage,
    this.externalWallet,
    this.externalEd25519Adapter,
    this.maxContextRuleScanId = 50,
    Map<String, OZPolicyInstallParams> defaultPolicies =
        const <String, OZPolicyInstallParams>{},
    this.sorobanServer,
    this.useUpgradedAuth = true,
    this.useUpgradedAuthForWalletSigners = true,
    Map<String, OZAuthDigestScheme> authDigestSchemes =
        const <String, OZAuthDigestScheme>{},
    List<String>? acceptedWasmHashes,
    List<String>? acceptedBirthWasmHashes,
    List<String> acceptedDeployers = const <String>[],
    List<Map<String, OZPolicyInstallParams>> acceptedPolicySets =
        const <Map<String, OZPolicyInstallParams>>[],
    this.horizonUrl = const OZHorizonUrlNetworkDefault(),
  }) : storage = storage ?? OZInMemoryStorageAdapter(),
       defaultPolicies = Map<String, OZPolicyInstallParams>.unmodifiable(
         defaultPolicies,
       ),
       authDigestSchemes = Map<String, OZAuthDigestScheme>.unmodifiable(
         authDigestSchemes,
       ),
       _explicitAcceptedWasmHashes = acceptedWasmHashes == null
           ? null
           : List<String>.unmodifiable(acceptedWasmHashes),
       _explicitAcceptedBirthWasmHashes = acceptedBirthWasmHashes == null
           ? null
           : List<String>.unmodifiable(acceptedBirthWasmHashes),
       acceptedDeployers = List<String>.unmodifiable(acceptedDeployers),
       acceptedPolicySets =
           List<Map<String, OZPolicyInstallParams>>.unmodifiable(
             acceptedPolicySets.map(
               Map<String, OZPolicyInstallParams>.unmodifiable,
             ),
           ) {
    if (rpcUrl.trim().isEmpty) {
      throw SmartAccountConfigurationException.missingConfig('rpcUrl');
    }
    if (networkPassphrase.trim().isEmpty) {
      throw SmartAccountConfigurationException.missingConfig(
        'networkPassphrase',
      );
    }
    if (accountWasmHash.trim().isEmpty) {
      throw SmartAccountConfigurationException.missingConfig('accountWasmHash');
    }
    if (!_wasmHashPattern.hasMatch(accountWasmHash)) {
      throw SmartAccountConfigurationException.invalidConfig(
        'accountWasmHash must be a 64-character hex string '
        '(SHA-256 of WASM), got: $accountWasmHash',
      );
    }
    if (!StrKey.isValidContractId(webauthnVerifierAddress)) {
      throw SmartAccountConfigurationException.invalidConfig(
        'webauthnVerifierAddress must be a valid contract address '
        '(C...), got: ${keyForMessage(webauthnVerifierAddress)}',
      );
    }
    final signer = deployerSigner;
    if (signer != null) {
      if (deployerKeypair != null) {
        throw SmartAccountConfigurationException.invalidConfig(
          'deployerKeypair and deployerSigner are mutually exclusive; '
          'set one of them',
        );
      }
      if (!StrKey.isValidStellarAccountId(signer.address)) {
        throw SmartAccountConfigurationException.invalidConfig(
          'deployerSigner.address must be an account (G...) address, got: '
          '${addressForMessage(signer.address)}',
        );
      }
    }
    if (maxContextRuleScanId < 0) {
      throw SmartAccountConfigurationException.invalidConfig(
        'maxContextRuleScanId must be non-negative, '
        'got: $maxContextRuleScanId',
      );
    }
    // why: reject zero and negative values — an auth entry with
    // signatureExpirationLedgers < 1 would be immediately expired or invalid
    // before submission. No upper bound is enforced client-side: the maximum
    // is the network's configurable maxEntryTTL (CAP-0046-11), which is not
    // a fixed constant and may change between network upgrades. The host
    // enforces the upper bound at submission and reports an out-of-range
    // expiration ledger as a transaction error.
    if (signatureExpirationLedgers < 1) {
      throw SmartAccountConfigurationException.invalidConfig(
        'signatureExpirationLedgers must be >= 1, '
        'got: $signatureExpirationLedgers',
      );
    }
    // why: reject negative `timeoutInSeconds` only. Zero is a valid value
    // that maps to a transaction max_time of 0 (Stellar's "no upper bound",
    // i.e. the transaction never expires by time); any positive value sets
    // max_time = now + timeoutInSeconds.
    if (timeoutInSeconds < 0) {
      throw SmartAccountConfigurationException.invalidConfig(
        'timeoutInSeconds must be >= 0 (0 means no expiry), '
        'got: $timeoutInSeconds',
      );
    }
    final authDigestSchemeTable = _mergeAuthDigestSchemes(
      this.authDigestSchemes,
    );
    final resolvedAccepted = _resolveAcceptedWasmHashes(
      acceptedWasmHashes,
      accountWasmHash,
      authDigestSchemeTable,
    );
    _acceptedWasmHashes = resolvedAccepted.hashes;
    _acceptedCodeSchemes = resolvedAccepted.schemes;
    _acceptedBirthWasmHashes = _resolveHashList(
      'acceptedBirthWasmHashes',
      acceptedBirthWasmHashes,
      accountWasmHash,
    );
    for (final deployer in this.acceptedDeployers) {
      if (!StrKey.isValidStellarAccountId(deployer)) {
        throw SmartAccountConfigurationException.invalidConfig(
          'acceptedDeployers entry must be an account (G...) address, got: '
          '${addressForMessage(deployer)}',
        );
      }
    }
    _encodedDefaultPolicies = _encodePolicySet(
      'defaultPolicies',
      this.defaultPolicies,
    );
    _encodedAcceptedPolicySets = List<XdrSCVal>.unmodifiable([
      for (var i = 0; i < this.acceptedPolicySets.length; i++)
        _encodePolicySet('acceptedPolicySets[$i]', this.acceptedPolicySets[i]),
    ]);
    _effectiveHorizonUrl = switch (horizonUrl) {
      OZHorizonUrlNetworkDefault() => _defaultHorizonUrls[networkPassphrase],
      OZHorizonUrlDisabled() => null,
      OZHorizonUrlCustom(:final url) => normalizeOZUrl(
        url,
        serviceName: 'Horizon',
      ),
    };
  }

  final List<String>? _explicitAcceptedWasmHashes;
  late final List<String> _acceptedWasmHashes;
  late final Map<String, OZAuthDigestScheme> _acceptedCodeSchemes;
  final List<String>? _explicitAcceptedBirthWasmHashes;
  late final List<String> _acceptedBirthWasmHashes;
  late final XdrSCVal _encodedDefaultPolicies;
  late final List<XdrSCVal> _encodedAcceptedPolicySets;
  late final String? _effectiveHorizonUrl;

  /// The digest scheme of each accepted WASM hash, keyed by the lowercase
  /// hash.
  @internal
  Map<String, OZAuthDigestScheme> get acceptedCodeSchemes =>
      _acceptedCodeSchemes;

  static ({List<String> hashes, Map<String, OZAuthDigestScheme> schemes})
  _resolveAcceptedWasmHashes(
    List<String>? configured,
    String accountWasmHash,
    Map<String, OZAuthDigestScheme> schemeTable,
  ) {
    final deduplicated = _resolveHashList(
      'acceptedWasmHashes',
      configured,
      accountWasmHash,
    );

    // A hash without a scheme would fail at the first signature, after the
    // passkey prompt; the config fails at construction.
    final schemes = <String, OZAuthDigestScheme>{};
    for (final hash in deduplicated) {
      final scheme = schemeTable[hash];
      if (scheme == null) {
        throw SmartAccountConfigurationException.invalidConfig(
          'acceptedWasmHashes entry $hash has no digest scheme; '
          'add it to authDigestSchemes',
        );
      }
      schemes[hash] = scheme;
    }

    return (
      hashes: deduplicated,
      schemes: Map<String, OZAuthDigestScheme>.unmodifiable(schemes),
    );
  }

  /// Returns the WASM hash list [field] in lowercase without duplicates, or
  /// `[accountWasmHash]` when [configured] is `null`.
  static List<String> _resolveHashList(
    String field,
    List<String>? configured,
    String accountWasmHash,
  ) {
    if (configured != null && configured.isEmpty) {
      throw SmartAccountConfigurationException.invalidConfig(
        '$field must not be empty; omit it to accept only accountWasmHash',
      );
    }

    final normalizedAccountHash = accountWasmHash.toLowerCase();
    final List<String> deduplicated;
    if (configured == null) {
      deduplicated = <String>[normalizedAccountHash];
    } else {
      final seen = <String>{};
      deduplicated = <String>[];
      for (final entry in configured) {
        if (!_wasmHashPattern.hasMatch(entry)) {
          throw SmartAccountConfigurationException.invalidConfig(
            '$field entry must be a 64-character hex string '
            '(SHA-256 of WASM), got: ${keyForMessage(entry)}',
          );
        }
        final normalized = entry.toLowerCase();
        if (seen.add(normalized)) {
          deduplicated.add(normalized);
        }
      }
    }

    // createWallet deploys accountWasmHash, so a list without it would refuse
    // the wallets this kit creates.
    if (!deduplicated.contains(normalizedAccountHash)) {
      throw SmartAccountConfigurationException.invalidConfig(
        '$field must contain accountWasmHash ($normalizedAccountHash)',
      );
    }
    return List<String>.unmodifiable(deduplicated);
  }

  /// Validates [policies] and encodes them into the policy map of the account
  /// constructor. Throws [SmartAccountInvalidConfig] naming [field].
  static XdrSCVal _encodePolicySet(
    String field,
    Map<String, OZPolicyInstallParams> policies,
  ) {
    try {
      requireValidPolicies(policies);
      return OZPolicyManager.policiesToScVal(<String, XdrSCVal>{
        for (final entry in policies.entries) entry.key: entry.value.toScVal(),
      });
    } on SmartAccountValidationException catch (e) {
      throw SmartAccountConfigurationException.invalidConfig(
        '$field: ${e.message}',
        cause: e,
      );
    } on ArgumentError catch (e) {
      // An amount outside the i128 range fails in the encoding.
      throw SmartAccountConfigurationException.invalidConfig(
        '$field: ${e.message ?? e}',
        cause: e,
      );
    }
  }

  static Map<String, OZAuthDigestScheme> _mergeAuthDigestSchemes(
    Map<String, OZAuthDigestScheme> configured,
  ) {
    final table = Map<String, OZAuthDigestScheme>.of(_knownAuthDigestSchemes);
    final normalizedEntries = <String, OZAuthDigestScheme>{};
    for (final MapEntry(key: wasmHash, value: scheme) in configured.entries) {
      if (!_wasmHashPattern.hasMatch(wasmHash)) {
        throw SmartAccountConfigurationException.invalidConfig(
          'authDigestSchemes key must be a 64-character hex string '
          '(SHA-256 of WASM), got: $wasmHash',
        );
      }
      final normalizedHash = wasmHash.toLowerCase();
      final previous = normalizedEntries[normalizedHash];
      if (previous != null && previous != scheme) {
        throw SmartAccountConfigurationException.invalidConfig(
          'authDigestSchemes maps $normalizedHash to both ${previous.name} '
          'and ${scheme.name}',
        );
      }
      normalizedEntries[normalizedHash] = scheme;
      table[normalizedHash] = scheme;
    }
    return table;
  }

  /// Soroban RPC endpoint URL. Example:
  /// `https://soroban-testnet.stellar.org`.
  final String rpcUrl;

  /// Stellar network passphrase.
  ///
  /// Examples:
  /// - Testnet: `Test SDF Network ; September 2015`
  /// - Mainnet: `Public Global Stellar Network ; September 2015`
  final String networkPassphrase;

  /// WASM hash of the smart account contract (64-character hex string).
  ///
  /// SHA-256 hash of the smart account contract WASM code, used for
  /// deploying new smart account instances.
  final String accountWasmHash;

  /// Contract address of the WebAuthn signature verifier (C-address).
  ///
  /// Verifier contract validates secp256r1 signatures from
  /// WebAuthn/passkeys.
  final String webauthnVerifierAddress;

  /// The keypair of the app's own deployer account. It signs wallet
  /// creations, sources the transactions the SDK builds itself, and pays
  /// their fees when they do not go through a relayer. Its secret key is in
  /// the app and can be extracted from it; [deployerSigner] with a relayer is
  /// recommended instead. Without either, the kit uses the shared default
  /// deployer, derived from `SHA256("openzeppelin-smart-account-kit")`,
  /// which needs a relayer. No deployer controls user wallets.
  final KeyPair? deployerKeypair;

  /// Signs the deployments of the app's own deployer without its secret.
  /// That deployer never sources or pays a transaction, so submissions need
  /// a relayer. Mutually exclusive with [deployerKeypair]. Default: `null`.
  ///
  /// If the signer throws or does not return a valid entry, the call throws
  /// [SmartAccountTransactionSigningFailed] (5002).
  /// `deployPendingCredential` tries the deployment again, also after the
  /// network refused the signatures. A call cancelled through its
  /// `cancelToken`, or by a Dio cancellation the signer throws, throws
  /// [SmartAccountTransactionSubmissionFailed] (5003) with "Operation
  /// cancelled".
  final OZDeployerSigner? deployerSigner;

  /// Session expiry time in milliseconds. Sessions enable silent
  /// reconnection without re-authentication. Default: 604_800_000
  /// (7 days).
  final int sessionExpiryMs;

  /// Signature expiration in ledgers for auth entries. Auth entries expire
  /// after this many ledgers to prevent replay attacks. Default: 720
  /// (about one hour at five seconds per ledger). Must be >= 1.
  final int signatureExpirationLedgers;

  /// Sets each transaction's TimeBounds max_time (min_time is always 0),
  /// bounding how long a signed transaction stays valid for submission.
  ///
  /// A positive value sets `max_time = now + timeoutInSeconds`. A value of
  /// `0` sets `max_time = 0`, which is Stellar's "no upper bound" (the
  /// transaction never expires by time / infinite validity). Must be `>= 0`.
  /// Default: 30.
  final int timeoutInSeconds;

  /// The relayer that submits wallet creations and wallet transactions and
  /// pays their fees. Recommended for every app; required to submit with the
  /// shared default deployer or a [deployerSigner].
  final String? relayerUrl;

  /// Optional indexer endpoint URL for the creation claims of wallets.
  ///
  /// A passkey connect and a credential sync read the indexer only for the
  /// creation claim of a wallet that this device has not confirmed. Such a
  /// wallet has neither this device's approval nor an addition marker, and
  /// its record holds no confirmed creation transaction. Without an indexer,
  /// its connect throws [SmartAccountWalletProvenanceUnverified]. `null` uses
  /// the default indexer of testnet and mainnet.
  final String? indexerUrl;

  /// Optional WebAuthn provider for passkey authentication.
  ///
  /// Platform-specific implementation that handles WebAuthn registration
  /// and authentication. Required for signing transactions with passkeys.
  final WebAuthnProvider? webauthnProvider;

  /// Storage adapter for persisting credentials and session data. Defaults
  /// to [OZInMemoryStorageAdapter] (non-persistent, suitable for testing).
  final OZStorageAdapter storage;

  /// External wallet adapter for signing transactions with an external
  /// signer. When set, the kit injects it into the kit-owned
  /// [OZExternalSignerManager] at construction so all wallet-signer
  /// operations route through `kit.externalSigners`.
  final OZExternalWalletAdapter? externalWallet;

  /// Optional adapter for out-of-process Ed25519 signing.
  ///
  /// When set, the kit injects it into the kit-owned
  /// [OZExternalSignerManager] at construction. The adapter is consulted
  /// first (adapter-first precedence) before the in-memory keypair
  /// registry for every [OZSelectedSignerEd25519] entry during multi-signer
  /// operations.
  final OZExternalEd25519SignerAdapter? externalEd25519Adapter;

  /// Exclusive upper bound on the rule IDs scanned for context rules.
  ///
  /// The contract assigns monotonically increasing IDs to context rules.
  /// When rules are removed, their IDs leave gaps. Iteration walks the IDs
  /// lower than this value and finds the stored rules, expired ones included.
  /// Increase if the account has had many add/remove cycles. Default: 50.
  final int maxContextRuleScanId;

  /// Policies installed on a new wallet's default context rule at deploy
  /// time, keyed by policy contract address (C...) with the policy's
  /// install parameters as the value. Applied through the account
  /// constructor by [OZWalletOperations.createWallet] and
  /// [OZWalletOperations.deployPendingCredential]; a per-call `policies`
  /// argument overrides this default. Defaults to no policies. At most
  /// [OZConstants.maxPolicies]; validated and encoded at configuration.
  final Map<String, OZPolicyInstallParams> defaultPolicies;

  /// Further constructor policy sets a wallet may have been created with,
  /// beside [defaultPolicies]: a wallet passes the birth check when its
  /// constructor installed exactly [defaultPolicies] or one of these sets.
  /// List the earlier set when [defaultPolicies] changes, and the set of
  /// every per-call `policies` argument of the app. Each set is validated
  /// and encoded at configuration. Default: empty.
  final List<Map<String, OZPolicyInstallParams>> acceptedPolicySets;

  /// [defaultPolicies] encoded as the account constructor's policy map.
  @internal
  XdrSCVal get encodedDefaultPolicies => _encodedDefaultPolicies;

  /// [acceptedPolicySets] encoded as account constructor policy maps, in
  /// list order.
  @internal
  List<XdrSCVal> get encodedAcceptedPolicySets => _encodedAcceptedPolicySets;

  /// Deployer accounts (G...) whose wallets the kit accepts beside the
  /// configured deployer: the kit derives a passkey's wallet addresses from
  /// each of them. List a deployer the app used before. Default: empty.
  final List<String> acceptedDeployers;

  /// The Horizon server from which the kit reads a wallet's creation
  /// transaction when the RPC no longer holds it. The default,
  /// [OZHorizonUrlNetworkDefault], is SDF's Horizon on testnet and mainnet,
  /// which keeps about one year of history, and none on other networks.
  final OZHorizonUrl horizonUrl;

  /// Optional preconfigured Soroban RPC server used by the kit, e.g. one
  /// created with a custom Dio httpClient for proxies or interceptors.
  /// When omitted, the kit creates a server from [rpcUrl].
  final SorobanServer? sorobanServer;

  /// Governs the credential arm of the kit's internal simulations and of the
  /// `fundWallet` source-account conversion.
  ///
  /// When `true`, every simulation the kit runs requests upgraded ADDRESS_V2
  /// entries and the `fundWallet` conversion writes ADDRESS_V2 credentials
  /// signed over the address-bound preimage
  /// (ENVELOPE_TYPE_SOROBAN_AUTHORIZATION_WITH_ADDRESS). When `false`,
  /// simulations request legacy ADDRESS entries and the conversion writes
  /// legacy ADDRESS credentials signed over
  /// ENVELOPE_TYPE_SOROBAN_AUTHORIZATION, so the submitted authorization XDR
  /// stays within the pre-protocol-27 schema that relayer services parse.
  /// Default: `true`.
  ///
  /// Separate from [useUpgradedAuthForWalletSigners], which governs only the
  /// entries a delegated external wallet signs.
  final bool useUpgradedAuth;

  /// Governs the credential arm of delegated external-wallet auth entries.
  ///
  /// When `true`, delegated entries built for [OZSelectedSignerWallet]
  /// signers carry upgraded ADDRESS_V2 credentials, whose signed preimage
  /// (ENVELOPE_TYPE_SOROBAN_AUTHORIZATION_WITH_ADDRESS: networkID, nonce,
  /// signatureExpirationLedger, address, invocation) carries the wallet
  /// address. When `false`, they carry the legacy ADDRESS arm with its
  /// non-address-bound preimage, for wallet software that cannot sign the
  /// address-bound preimage type. Default: `true`.
  final bool useUpgradedAuthForWalletSigners;

  /// Maps account WASM hashes (64-character hex, any case) to the digest
  /// their `__check_auth` checks.
  ///
  /// Before it asks the first signer of an operation, the kit reads the WASM
  /// hash the wallet runs with one `getLedgerEntries` request, whose latest
  /// ledger also sets the signature expiration, and signs the digest this
  /// map gives for it. The built-in table maps the builds `1b5f4534...`
  /// (stellar-contracts 1e513890) and `203e2970...` (stellar-accounts 0.7.3)
  /// to the legacy digest and the stellar-accounts 0.8.0 build `c514d35e...`
  /// to the preimage digest. An entry here takes precedence over it. A hash in
  /// [acceptedWasmHashes] without an entry in either table is a configuration
  /// error.
  ///
  /// Map each own build to the digest it implements and list its hash in
  /// [acceptedWasmHashes]. With an entry that names the wrong scheme, the
  /// contract rejects the authorization after the signers have signed, the
  /// passkey prompt included, and nothing executes. Default: empty.
  final Map<String, OZAuthDigestScheme> authDigestSchemes;

  /// The account builds this kit connects to, as WASM hashes (64-character
  /// hex, any case). The default is [accountWasmHash] alone. Every connect, a
  /// session restore included, and every signing operation with an
  /// authorization entry of the smart account read the WASM hash the smart
  /// account runs and refuse an account whose hash is not listed. The list
  /// must contain [accountWasmHash], and every listed hash needs a digest
  /// scheme, from the built-in table or from [authDigestSchemes]. List the
  /// hash of each build the wallets of the app run, an upgraded build
  /// included.
  List<String> get acceptedWasmHashes => _acceptedWasmHashes;

  /// The account builds a wallet may have been created with, as WASM hashes
  /// in lowercase. A wallet passes the birth check only when its creation
  /// transaction deployed one of them. The constructor's
  /// `acceptedBirthWasmHashes` defaults to [accountWasmHash] alone; a given
  /// list must not be empty and must contain [accountWasmHash]. A build
  /// listed here needs no digest scheme; while wallets run it, it also
  /// belongs in [acceptedWasmHashes].
  List<String> get acceptedBirthWasmHashes => _acceptedBirthWasmHashes;

  /// Creates a deterministic deployer keypair for smart account deployment.
  ///
  /// Derives an Ed25519 keypair from
  /// `SHA-256("openzeppelin-smart-account-kit")`. The seed string is fixed
  /// by the contract spec so the resulting account ID is reproducible and
  /// recognisable on-chain. The shared deployer signs only the deployment
  /// authorization entry and requires a relayer for automatic deployment and
  /// for every transaction. It never supplies a transaction sequence or fees
  /// and does not control user wallets.
  ///
  /// Throws [SmartAccountConfigurationException] if seed generation fails.
  static Future<KeyPair> createDefaultDeployer() async {
    try {
      // why: this exact UTF-8 byte sequence is the protocol-defined constant
      // for the default deployer seed. Every wallet deployed via the default
      // deployer has a contract address that depends on it; changing this
      // string would orphan all previously deployed wallets.
      const seedString = 'openzeppelin-smart-account-kit';
      final seedBytes = Uint8List.fromList(utf8.encode(seedString));
      final seedHash = Util.hash(seedBytes);
      return KeyPair.fromSecretSeedList(seedHash);
    } catch (e) {
      throw SmartAccountConfigurationException.invalidConfig(
        'Failed to create default deployer keypair: $e',
        cause: e,
      );
    }
  }

  /// Recognizes the shared deployer by its resolved account identity.
  @internal
  static Future<bool> isSharedDeployer(KeyPair deployer) async =>
      deployer.accountId == (await createDefaultDeployer()).accountId;

  /// Whether [deployer] signs only deployment authorization entries: it is
  /// the shared default deployer, or [deployerSigner] is set.
  @internal
  Future<bool> isSignOnlyDeployer(KeyPair deployer) async =>
      deployerSigner != null || await isSharedDeployer(deployer);

  /// Returns a [OZSmartAccountConfigBuilder] for fluent construction. See the
  /// class-level doc for a usage example.
  ///
  /// The four required parameters seed the builder; all optional settings are
  /// applied through the builder's setter methods before [build] runs
  /// constructor validation.
  ///
  /// Parameters:
  ///
  /// - [rpcUrl]: Soroban RPC endpoint URL.
  /// - [networkPassphrase]: Stellar network passphrase.
  /// - [accountWasmHash]: SHA-256 hash of the smart account contract WASM as
  ///   a 64-character hex string.
  /// - [webauthnVerifierAddress]: WebAuthn signature verifier contract
  ///   address (C-address).
  static OZSmartAccountConfigBuilder builder({
    required String rpcUrl,
    required String networkPassphrase,
    required String accountWasmHash,
    required String webauthnVerifierAddress,
  }) => OZSmartAccountConfigBuilder(
    rpcUrl: rpcUrl,
    networkPassphrase: networkPassphrase,
    accountWasmHash: accountWasmHash,
    webauthnVerifierAddress: webauthnVerifierAddress,
  );

  /// Returns the deployer keypair, creating the deterministic default if
  /// none is configured. With [deployerSigner] it holds no secret.
  ///
  /// Asynchronous because the default-deployer derivation hashes a fixed
  /// seed and constructs an Ed25519 keypair.
  ///
  /// Throws [SmartAccountConfigurationException] if default deployer creation fails.
  Future<KeyPair> effectiveDeployer() async {
    final configured = deployerKeypair;
    if (configured != null) return configured;
    final signer = deployerSigner;
    if (signer != null) return KeyPair.fromAccountId(signer.address);
    return createDefaultDeployer();
  }

  /// Returns the indexer URL after applying fallback logic.
  ///
  /// If [indexerUrl] is explicitly configured it is returned. Otherwise the
  /// well-known default URL for the network's passphrase is returned, or
  /// `null` when no default exists.
  String? effectiveIndexerUrl() {
    return indexerUrl ?? OZIndexerClient.getDefaultUrl(networkPassphrase);
  }

  /// Returns the Horizon URL that [horizonUrl] selects for this network, or
  /// `null` when there is none.
  String? effectiveHorizonUrl() => _effectiveHorizonUrl;

  /// Returns a copy of this configuration with the given fields replaced.
  ///
  /// Each named argument defaults to the current value of the corresponding
  /// field. Pass [setDeployerKeypair] / [setDeployerSigner] /
  /// [setRelayerUrl] / [setIndexerUrl] / [setWebauthnProvider] /
  /// [setExternalWallet] / [setExternalEd25519Adapter] / [setSorobanServer]
  /// as `true` together with the corresponding `null` argument to clear an
  /// optional field.
  OZSmartAccountConfig copyWith({
    String? rpcUrl,
    String? networkPassphrase,
    String? accountWasmHash,
    String? webauthnVerifierAddress,
    KeyPair? deployerKeypair,
    bool setDeployerKeypair = false,
    OZDeployerSigner? deployerSigner,
    bool setDeployerSigner = false,
    int? sessionExpiryMs,
    int? signatureExpirationLedgers,
    int? timeoutInSeconds,
    String? relayerUrl,
    bool setRelayerUrl = false,
    String? indexerUrl,
    bool setIndexerUrl = false,
    WebAuthnProvider? webauthnProvider,
    bool setWebauthnProvider = false,
    OZStorageAdapter? storage,
    OZExternalWalletAdapter? externalWallet,
    bool setExternalWallet = false,
    OZExternalEd25519SignerAdapter? externalEd25519Adapter,
    bool setExternalEd25519Adapter = false,
    int? maxContextRuleScanId,
    Map<String, OZPolicyInstallParams>? defaultPolicies,
    SorobanServer? sorobanServer,
    bool setSorobanServer = false,
    bool? useUpgradedAuth,
    bool? useUpgradedAuthForWalletSigners,
    Map<String, OZAuthDigestScheme>? authDigestSchemes,
    List<String>? acceptedWasmHashes,
    List<String>? acceptedBirthWasmHashes,
    List<String>? acceptedDeployers,
    List<Map<String, OZPolicyInstallParams>>? acceptedPolicySets,
    OZHorizonUrl? horizonUrl,
  }) {
    return OZSmartAccountConfig(
      rpcUrl: rpcUrl ?? this.rpcUrl,
      networkPassphrase: networkPassphrase ?? this.networkPassphrase,
      accountWasmHash: accountWasmHash ?? this.accountWasmHash,
      webauthnVerifierAddress:
          webauthnVerifierAddress ?? this.webauthnVerifierAddress,
      deployerKeypair: setDeployerKeypair
          ? deployerKeypair
          : (deployerKeypair ?? this.deployerKeypair),
      deployerSigner: setDeployerSigner
          ? deployerSigner
          : (deployerSigner ?? this.deployerSigner),
      sessionExpiryMs: sessionExpiryMs ?? this.sessionExpiryMs,
      signatureExpirationLedgers:
          signatureExpirationLedgers ?? this.signatureExpirationLedgers,
      timeoutInSeconds: timeoutInSeconds ?? this.timeoutInSeconds,
      relayerUrl: setRelayerUrl ? relayerUrl : (relayerUrl ?? this.relayerUrl),
      indexerUrl: setIndexerUrl ? indexerUrl : (indexerUrl ?? this.indexerUrl),
      webauthnProvider: setWebauthnProvider
          ? webauthnProvider
          : (webauthnProvider ?? this.webauthnProvider),
      storage: storage ?? this.storage,
      externalWallet: setExternalWallet
          ? externalWallet
          : (externalWallet ?? this.externalWallet),
      externalEd25519Adapter: setExternalEd25519Adapter
          ? externalEd25519Adapter
          : (externalEd25519Adapter ?? this.externalEd25519Adapter),
      maxContextRuleScanId: maxContextRuleScanId ?? this.maxContextRuleScanId,
      defaultPolicies: defaultPolicies ?? this.defaultPolicies,
      sorobanServer: setSorobanServer
          ? sorobanServer
          : (sorobanServer ?? this.sorobanServer),
      useUpgradedAuth: useUpgradedAuth ?? this.useUpgradedAuth,
      useUpgradedAuthForWalletSigners:
          useUpgradedAuthForWalletSigners ??
          this.useUpgradedAuthForWalletSigners,
      authDigestSchemes: authDigestSchemes ?? this.authDigestSchemes,
      acceptedWasmHashes: acceptedWasmHashes ?? _explicitAcceptedWasmHashes,
      acceptedBirthWasmHashes:
          acceptedBirthWasmHashes ?? _explicitAcceptedBirthWasmHashes,
      acceptedDeployers: acceptedDeployers ?? this.acceptedDeployers,
      acceptedPolicySets: acceptedPolicySets ?? this.acceptedPolicySets,
      horizonUrl: horizonUrl ?? this.horizonUrl,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! OZSmartAccountConfig) return false;
    return rpcUrl == other.rpcUrl &&
        networkPassphrase == other.networkPassphrase &&
        accountWasmHash == other.accountWasmHash &&
        webauthnVerifierAddress == other.webauthnVerifierAddress &&
        deployerKeypair == other.deployerKeypair &&
        // Identity: a deployer signer is stateful, as the adapters below.
        identical(deployerSigner, other.deployerSigner) &&
        sessionExpiryMs == other.sessionExpiryMs &&
        signatureExpirationLedgers == other.signatureExpirationLedgers &&
        timeoutInSeconds == other.timeoutInSeconds &&
        relayerUrl == other.relayerUrl &&
        indexerUrl == other.indexerUrl &&
        webauthnProvider == other.webauthnProvider &&
        storage == other.storage &&
        externalWallet == other.externalWallet &&
        // why: OZExternalEd25519SignerAdapter is a stateful object; value
        // equality is meaningless. Use identity (identical) so two configs that
        // reference the same adapter instance compare equal, while different
        // instances do not.
        identical(externalEd25519Adapter, other.externalEd25519Adapter) &&
        // why: SorobanServer is a stateful client object; value equality is
        // meaningless. Use identity so two configs referencing the same
        // server instance compare equal, while different instances do not.
        identical(sorobanServer, other.sorobanServer) &&
        maxContextRuleScanId == other.maxContextRuleScanId &&
        useUpgradedAuth == other.useUpgradedAuth &&
        useUpgradedAuthForWalletSigners ==
            other.useUpgradedAuthForWalletSigners &&
        const MapEquality<String, OZPolicyInstallParams>().equals(
          defaultPolicies,
          other.defaultPolicies,
        ) &&
        const MapEquality<String, OZAuthDigestScheme>().equals(
          authDigestSchemes,
          other.authDigestSchemes,
        ) &&
        const ListEquality<String>().equals(
          acceptedWasmHashes,
          other.acceptedWasmHashes,
        ) &&
        const ListEquality<String>().equals(
          acceptedBirthWasmHashes,
          other.acceptedBirthWasmHashes,
        ) &&
        const ListEquality<String>().equals(
          acceptedDeployers,
          other.acceptedDeployers,
        ) &&
        _policySetsEquality.equals(
          acceptedPolicySets,
          other.acceptedPolicySets,
        ) &&
        horizonUrl == other.horizonUrl;
  }

  static const _policySetsEquality =
      ListEquality<Map<String, OZPolicyInstallParams>>(
        MapEquality<String, OZPolicyInstallParams>(),
      );

  @override
  int get hashCode => Object.hashAll([
    rpcUrl,
    networkPassphrase,
    accountWasmHash,
    webauthnVerifierAddress,
    deployerKeypair,
    identityHashCode(deployerSigner),
    sessionExpiryMs,
    signatureExpirationLedgers,
    timeoutInSeconds,
    relayerUrl,
    indexerUrl,
    webauthnProvider,
    storage,
    externalWallet,
    identityHashCode(externalEd25519Adapter),
    identityHashCode(sorobanServer),
    maxContextRuleScanId,
    useUpgradedAuth,
    useUpgradedAuthForWalletSigners,
    const MapEquality<String, OZPolicyInstallParams>().hash(defaultPolicies),
    const MapEquality<String, OZAuthDigestScheme>().hash(authDigestSchemes),
    const ListEquality<String>().hash(acceptedWasmHashes),
    const ListEquality<String>().hash(acceptedBirthWasmHashes),
    const ListEquality<String>().hash(acceptedDeployers),
    _policySetsEquality.hash(acceptedPolicySets),
    horizonUrl,
  ]);
}

/// Builder for constructing [OZSmartAccountConfig] with a fluent API.
///
/// Example:
///
/// ```dart
/// final config = OZSmartAccountConfig.builder(
///   rpcUrl: 'https://soroban-testnet.stellar.org',
///   networkPassphrase: 'Test SDF Network ; September 2015',
///   accountWasmHash: 'abc123...',
///   webauthnVerifierAddress: 'CBCD1234...',
/// )
///     .sessionExpiryMs(86400000)
///     .build();
/// ```
class OZSmartAccountConfigBuilder {
  /// Constructs a builder with the four required configuration fields.
  OZSmartAccountConfigBuilder({
    required String rpcUrl,
    required String networkPassphrase,
    required String accountWasmHash,
    required String webauthnVerifierAddress,
  }) : _rpcUrl = rpcUrl,
       _networkPassphrase = networkPassphrase,
       _accountWasmHash = accountWasmHash,
       _webauthnVerifierAddress = webauthnVerifierAddress;

  final String _rpcUrl;
  final String _networkPassphrase;
  final String _accountWasmHash;
  final String _webauthnVerifierAddress;
  KeyPair? _deployerKeypair;
  OZDeployerSigner? _deployerSigner;
  int _sessionExpiryMs = OZConstants.defaultSessionExpiryMs;
  int _signatureExpirationLedgers = Util.ledgersPerHour;
  int _timeoutInSeconds = OZConstants.defaultTimeoutSeconds;
  String? _relayerUrl;
  String? _indexerUrl;
  WebAuthnProvider? _webauthnProvider;
  OZStorageAdapter? _storage;
  OZExternalWalletAdapter? _externalWallet;
  OZExternalEd25519SignerAdapter? _externalEd25519Adapter;
  int _maxContextRuleScanId = 50;
  Map<String, OZPolicyInstallParams> _defaultPolicies =
      const <String, OZPolicyInstallParams>{};
  SorobanServer? _sorobanServer;
  bool _useUpgradedAuth = true;
  bool _useUpgradedAuthForWalletSigners = true;
  Map<String, OZAuthDigestScheme> _authDigestSchemes =
      const <String, OZAuthDigestScheme>{};
  List<String>? _acceptedWasmHashes;
  List<String>? _acceptedBirthWasmHashes;
  List<String> _acceptedDeployers = const <String>[];
  List<Map<String, OZPolicyInstallParams>> _acceptedPolicySets =
      const <Map<String, OZPolicyInstallParams>>[];
  OZHorizonUrl _horizonUrl = const OZHorizonUrlNetworkDefault();

  /// Sets the deployer keypair. With `null` and no deployer signer the kit
  /// uses the deterministic default.
  OZSmartAccountConfigBuilder deployerKeypair(KeyPair? value) {
    _deployerKeypair = value;
    return this;
  }

  /// Sets [OZSmartAccountConfig.deployerSigner].
  OZSmartAccountConfigBuilder deployerSigner(OZDeployerSigner? value) {
    _deployerSigner = value;
    return this;
  }

  /// Sets the session expiry in milliseconds.
  OZSmartAccountConfigBuilder sessionExpiryMs(int value) {
    _sessionExpiryMs = value;
    return this;
  }

  /// Sets the signature expiration in ledgers.
  OZSmartAccountConfigBuilder signatureExpirationLedgers(int value) {
    _signatureExpirationLedgers = value;
    return this;
  }

  /// Sets the operation timeout in seconds.
  OZSmartAccountConfigBuilder timeoutInSeconds(int value) {
    _timeoutInSeconds = value;
    return this;
  }

  /// Sets the relayer URL. Pass `null` to disable.
  OZSmartAccountConfigBuilder relayerUrl(String? value) {
    _relayerUrl = value;
    return this;
  }

  /// Sets the indexer URL. Pass `null` for the default indexer of testnet and
  /// mainnet.
  OZSmartAccountConfigBuilder indexerUrl(String? value) {
    _indexerUrl = value;
    return this;
  }

  /// Sets the WebAuthn provider. Pass `null` to disable passkey support.
  OZSmartAccountConfigBuilder webauthnProvider(WebAuthnProvider? value) {
    _webauthnProvider = value;
    return this;
  }

  /// Sets the storage adapter for persisting credentials and sessions.
  OZSmartAccountConfigBuilder storage(OZStorageAdapter value) {
    _storage = value;
    return this;
  }

  /// Sets the external wallet adapter. Pass `null` to disable external
  /// signing.
  OZSmartAccountConfigBuilder externalWallet(OZExternalWalletAdapter? value) {
    _externalWallet = value;
    return this;
  }

  /// Sets the Ed25519 adapter for out-of-process Ed25519 signing. Pass
  /// `null` to disable adapter-backed Ed25519 signing.
  OZSmartAccountConfigBuilder externalEd25519Adapter(
    OZExternalEd25519SignerAdapter? value,
  ) {
    _externalEd25519Adapter = value;
    return this;
  }

  /// Sets the maximum context rule ID to scan when iterating rules.
  OZSmartAccountConfigBuilder maxContextRuleScanId(int value) {
    _maxContextRuleScanId = value;
    return this;
  }

  /// Sets the policies installed on a new wallet's default context rule at
  /// deploy time, keyed by policy contract address (C...). A per-call
  /// `policies` argument to `createWallet` / `deployPendingCredential`
  /// overrides this default.
  OZSmartAccountConfigBuilder defaultPolicies(
    Map<String, OZPolicyInstallParams> value,
  ) {
    _defaultPolicies = value;
    return this;
  }

  /// Sets a preconfigured Soroban RPC server, e.g. one created with a
  /// custom Dio httpClient. Pass `null` to let the kit create a server
  /// from the rpcUrl.
  OZSmartAccountConfigBuilder sorobanServer(SorobanServer? value) {
    _sorobanServer = value;
    return this;
  }

  /// Sets the credential arm used by the kit's internal simulations and by
  /// the `fundWallet` source-account conversion. Pass `false` to keep the
  /// submitted authorization XDR within the pre-protocol-27 schema that
  /// relayer services parse.
  OZSmartAccountConfigBuilder useUpgradedAuth(bool value) {
    _useUpgradedAuth = value;
    return this;
  }

  /// Sets the credential arm used for delegated external-wallet auth
  /// entries. Pass `false` to build the legacy ADDRESS arm for wallet
  /// software that cannot sign the address-bound preimage type.
  OZSmartAccountConfigBuilder useUpgradedAuthForWalletSigners(bool value) {
    _useUpgradedAuthForWalletSigners = value;
    return this;
  }

  /// Sets the digest scheme of account builds by WASM hash: account WASM
  /// hashes (64-character hex, any case) mapped to the digest their
  /// `__check_auth` checks; see [OZSmartAccountConfig.authDigestSchemes].
  OZSmartAccountConfigBuilder authDigestSchemes(
    Map<String, OZAuthDigestScheme> value,
  ) {
    _authDigestSchemes = value;
    return this;
  }

  /// Sets the account builds the kit connects to. Pass `null` to accept only
  /// `accountWasmHash`. See [OZSmartAccountConfig.acceptedWasmHashes].
  OZSmartAccountConfigBuilder acceptedWasmHashes(List<String>? value) {
    _acceptedWasmHashes = value;
    return this;
  }

  /// Sets the account builds a wallet may have been created with. Pass
  /// `null` to accept only `accountWasmHash`. See
  /// [OZSmartAccountConfig.acceptedBirthWasmHashes].
  OZSmartAccountConfigBuilder acceptedBirthWasmHashes(List<String>? value) {
    _acceptedBirthWasmHashes = value;
    return this;
  }

  /// Sets the deployer accounts accepted beside the configured deployer. See
  /// [OZSmartAccountConfig.acceptedDeployers].
  OZSmartAccountConfigBuilder acceptedDeployers(List<String> value) {
    _acceptedDeployers = value;
    return this;
  }

  /// Sets the constructor policy sets accepted beside `defaultPolicies`. See
  /// [OZSmartAccountConfig.acceptedPolicySets].
  OZSmartAccountConfigBuilder acceptedPolicySets(
    List<Map<String, OZPolicyInstallParams>> value,
  ) {
    _acceptedPolicySets = value;
    return this;
  }

  /// Sets the Horizon server for creation transactions. See
  /// [OZSmartAccountConfig.horizonUrl].
  OZSmartAccountConfigBuilder horizonUrl(OZHorizonUrl value) {
    _horizonUrl = value;
    return this;
  }

  /// Builds the [OZSmartAccountConfig], running constructor validation.
  ///
  /// Throws [SmartAccountConfigurationException] when validation fails.
  OZSmartAccountConfig build() {
    return OZSmartAccountConfig(
      rpcUrl: _rpcUrl,
      networkPassphrase: _networkPassphrase,
      accountWasmHash: _accountWasmHash,
      webauthnVerifierAddress: _webauthnVerifierAddress,
      deployerKeypair: _deployerKeypair,
      deployerSigner: _deployerSigner,
      sessionExpiryMs: _sessionExpiryMs,
      signatureExpirationLedgers: _signatureExpirationLedgers,
      timeoutInSeconds: _timeoutInSeconds,
      relayerUrl: _relayerUrl,
      indexerUrl: _indexerUrl,
      webauthnProvider: _webauthnProvider,
      storage: _storage,
      externalWallet: _externalWallet,
      externalEd25519Adapter: _externalEd25519Adapter,
      maxContextRuleScanId: _maxContextRuleScanId,
      defaultPolicies: _defaultPolicies,
      sorobanServer: _sorobanServer,
      useUpgradedAuth: _useUpgradedAuth,
      useUpgradedAuthForWalletSigners: _useUpgradedAuthForWalletSigners,
      authDigestSchemes: _authDigestSchemes,
      acceptedWasmHashes: _acceptedWasmHashes,
      acceptedBirthWasmHashes: _acceptedBirthWasmHashes,
      acceptedDeployers: _acceptedDeployers,
      acceptedPolicySets: _acceptedPolicySets,
      horizonUrl: _horizonUrl,
    );
  }
}

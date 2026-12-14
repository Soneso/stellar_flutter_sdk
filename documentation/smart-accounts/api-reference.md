# Smart Accounts API Reference

OpenZeppelin Smart Account Kit for Stellar/Soroban. This reference documents all public APIs for creating, managing, and operating smart accounts with WebAuthn/passkey authentication.

**Location**: `package:stellar_flutter_sdk` (barrel export)

**Platform Support**: iOS, Android, Web

All public symbols listed here are re-exported from the top-level package barrel. Imports throughout this document assume the consumer pulls everything from the barrel.

```dart
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';
```

The kit requires Dart SDK >=3.8.0 <4.0.0 and Flutter >=3.32.0. Its web facades use `dart:js_interop` conditional imports, and `package:dio` supplies the optional `dio.CancelToken` parameter on every cancellable async method.

```dart
import 'package:dio/dio.dart' as dio;
```

---

## Table of Contents

- [Quick Start](#quick-start)
- [OZSmartAccountKit (Main Entry Point)](#ozsmartaccountkit-main-entry-point)
- [OZSmartAccountConfig](#ozsmartaccountconfig)
- [Wallet Operations](#wallet-operations)
- [Transaction Operations](#transaction-operations)
- [Credential Management](#credential-management)
- [Signer Types](#signer-types)
- [Signer Management](#signer-management)
- [Multi-Signer Operations](#multi-signer-operations)
- [External Signer Management](#external-signer-management)
- [Context Rule Management](#context-rule-management)
- [Policy Management](#policy-management)
- [Events](#events)
- [Errors](#errors)
- [Constants](#constants)
- [WebAuthn Provider](#webauthn-provider)
- [Storage Adapter](#storage-adapter)
- [Indexer Client](#indexer-client)
- [Relayer Client](#relayer-client)
- [Auth Helpers](#auth-helpers)
- [Builder Helpers](#builder-helpers)
- [Utilities](#utilities)
- [Selected Signer](#selected-signer)
  - [OZSelectedSignerPasskey](#ozselectedsignerpasskey)
  - [OZSelectedSignerWallet](#ozselectedsignerwallet)
  - [OZSelectedSignerEd25519](#ozselectedsignered25519)
- [Error Handling Example](#error-handling-example)

---

## Quick Start

See the [Quick Start in the README](README.md#quick-start) for an end-to-end example covering kit configuration, wallet creation, token transfer, and the reconnection patterns. The sections below document each public symbol in detail.

---

## OZSmartAccountKit (Main Entry Point)

The `OZSmartAccountKit` class is the central facade for OpenZeppelin smart-account operations. It wires together the configuration, RPC and HTTP transports, storage, events, and every manager so the consumer holds a single live handle.

The kit's library-private constructor (`OZSmartAccountKit._`) is not callable from consumer code. Instances must be obtained through the static `create` factory or, in tests, through the `@visibleForTesting` `OZSmartAccountKit.forTesting` constructor.

### Factory Method

```dart
static OZSmartAccountKit create({required OZSmartAccountConfig config})
```

Creates a new `OZSmartAccountKit` bound to the supplied configuration.

The factory eagerly allocates network resources without performing any network call:

- A `SorobanServer` is always constructed and bound to `config.rpcUrl`.
- An `OZRelayerClient` is constructed when `config.relayerUrl` is non-null, with `OZConstants.defaultRelayerTimeoutMs` as the per-request timeout.
- An `OZIndexerClient` is constructed when `config.effectiveIndexerUrl()` resolves to a non-null URL (either an explicit `config.indexerUrl` override or the well-known default URL for the configured network), with `OZConstants.defaultIndexerTimeoutMs` as the per-request timeout.

Every required input has already been validated by the `OZSmartAccountConfig` constructor, so no additional invariants are checked here.

**Parameters:**

- `config`: Configuration carrying the RPC endpoint, network passphrase, contract WASM hash, WebAuthn verifier contract address, optional relayer / indexer URLs, optional WebAuthn provider, optional storage adapter, optional external-wallet adapter, and optional Ed25519 adapter for out-of-process Ed25519 signing. The kit constructs one `OZExternalSignerManager` from these adapters and exposes it as `externalSigners`.

**Returns:** A new, unconnected `OZSmartAccountKit`. Restore a previously-saved session via `kit.walletOperations.connectWallet()`.

### Properties

#### config

```dart
final OZSmartAccountConfig config
```

The configuration captured at construction time. Defines network endpoints, contract addresses, and operational parameters.

#### events

```dart
final OZSmartAccountEventEmitter events
```

The shared event emitter. Subscribers receive lifecycle events for wallet connection / disconnection, credential creation / deletion, session expiry, credential sync failures, transaction signing, and transaction submission. The emitter is callback-based, not `Stream`-based; see [Events](#events).

#### isConnected

```dart
bool get isConnected
```

`true` when a contract address is bound — covering both a passkey connection and a headless connection (see [`connectToContract`](#connecttocontract)). `false` after `disconnect()` or before any wallet has been created or connected.

#### credentialId

```dart
String? get credentialId
```

Base64URL-encoded WebAuthn credential ID (no padding) of the currently connected wallet, or `null` when no wallet is connected or the wallet is connected headlessly via [`connectToContract`](#connecttocontract). Use [`isHeadless`](#isheadless) to tell a headless connection from no connection.

#### contractId

```dart
String? get contractId
```

Smart account contract address (`C…`) of the currently connected wallet, or `null` when no wallet is connected.

#### isHeadless

```dart
bool get isHeadless
```

`true` when a contract address is bound but no passkey credential is present — a connection established via [`connectToContract`](#connecttocontract). A headless connection supports only the multi-signer / external-signer pipeline; the single-passkey operations reject it.

#### requireConnected

```dart
Future<OZConnectedState> requireConnected()
```

Returns the connected wallet's contract address and, for a passkey connection, its credential ID together as an `OZConnectedState`, or throws `SmartAccountWalletException.notConnected` when no wallet is connected.

`OZConnectedState` is an immutable value type:

- `credentialId` (`String?`): Base64URL-encoded WebAuthn credential ID, or `null` for a headless connection.
- `contractId` (`String`): smart account contract address (`C…`).
- `isHeadless` (`bool`): `true` when `credentialId` is `null`.

### Manager Properties

The kit exposes its managers as identity-preserving properties; every property returns the same instance for the lifetime of the kit. The seven core managers below are lazy `late final` fields; `externalSigners` is a getter over a manager constructed at initialization.

#### walletOperations

```dart
late final OZWalletOperations walletOperations
```

Wallet lifecycle: create, connect, deploy a pending credential, and standalone passkey authentication. See [Wallet Operations](#wallet-operations).

#### transactionOperations

```dart
late final OZTransactionOperations transactionOperations
```

Transaction pipeline: token transfer, direct contract call, smart-account-mediated `execute`, low-level `submit`, testnet wallet funding. See [Transaction Operations](#transaction-operations).

#### signerManager

```dart
late final OZSignerManager signerManager
```

Signer management on context rules: add a new passkey, add an existing passkey, add a delegated signer, add an Ed25519 signer, remove by ID, remove by signer value. See [Signer Management](#signer-management).

#### contextRuleManager

```dart
late final OZContextRuleManager contextRuleManager
```

Context-rule add / update / remove operations, plus rule iteration and parsing utilities. See [Context Rule Management](#context-rule-management).

#### policyManager

```dart
late final OZPolicyManager policyManager
```

Policy attach / detach operations with convenience helpers for the built-in `SimpleThreshold`, `WeightedThreshold`, and `SpendingLimit` policy types. See [Policy Management](#policy-management).

#### credentialManager

```dart
late final OZCredentialManager credentialManager
```

Credential storage lifecycle: create / save / sync / delete pending credentials. See [Credential Management](#credential-management).

#### multiSignerManager

```dart
late final OZMultiSignerManager multiSignerManager
```

Multi-signature operations across passkey and external-wallet signers. See [Signer Management](#signer-management).

#### externalSigners

```dart
OZExternalSignerManager get externalSigners
```

The unified external-signer manager, constructed by the kit from the supplied configuration. Non-null for the lifetime of the kit. Provides in-memory keypair registration and adapter-backed signing for both G-address wallet signers and Ed25519 external signers.

- **Wallet signers (G-address):** supply `config.externalWallet` at kit construction for out-of-process signing, or call `kit.externalSigners.addFromSecret(secretKey)` at runtime to register an in-memory keypair.
- **Ed25519 signers:** supply `config.externalEd25519Adapter` at kit construction for out-of-process signing, or call `kit.externalSigners.addEd25519FromRawKey(...)` at runtime to register an in-memory key.

See [External Signer Management](#external-signer-management).

### Client Properties

#### indexerClient

```dart
final OZIndexerClient? indexerClient
```

The credential-to-contract indexer client. `null` when neither `config.indexerUrl` is set nor a network-default URL is registered for the configured passphrase. Use for direct credential or address lookups, contract-detail retrieval, and indexer statistics. See [Indexer Client](#indexer-client).

#### relayerClient

```dart
final OZRelayerClient? relayerClient
```

The fee-sponsoring relayer client. `null` when `config.relayerUrl` is unset. The kit uses this internally to submit transactions when present; direct access is available for advanced submission flows. See [Relayer Client](#relayer-client).

### Lifecycle Methods

#### disconnect

```dart
Future<void> disconnect() async
```

Disconnects the currently-connected wallet, clearing the in-memory connection state and removing the persisted session via `OZStorageAdapter.clearSession`. When a wallet was connected at the time of the call, emits an `OZSmartAccountEventWalletDisconnected` event. Stored credential entries remain in storage and can be reconnected later via `walletOperations.connectWallet`. Safe to call when no wallet is connected; the call is a no-op aside from the storage-clear request.

#### close

```dart
Future<void> close() async
```

Releases every held HTTP-client resource and removes every registered event listener. Closes the shared `sorobanServer` transport first, then the optional `indexerClient` and `relayerClient` HTTP clients, tears down the kit's event subscriptions, and clears any in-memory external signers (registered keypairs and Ed25519 keys). Idempotent: a second invocation is a no-op. Storage and connection state are not touched — persisted external-wallet connections are retained; call `disconnect()` first to end an active session. The kit is not usable for new operations after `close()` returns.

#### getDeployer

```dart
Future<KeyPair> getDeployer() async
```

Returns the deployer keypair, resolving to the deterministic default when neither `config.deployerKeypair` nor `config.deployerSigner` is set. With `deployerSigner`, it is a keypair of the signer's `address` without a secret. The first call resolves the deployer via `OZSmartAccountConfig.effectiveDeployer` and caches the result; subsequent calls return the cached keypair.

---

## OZSmartAccountConfig

Configuration for the OpenZeppelin smart-account kit. Carries network endpoints, contract addresses, optional service URLs, and the pluggable provider / storage / external-wallet adapters. All validation runs in the constructor so a successfully constructed config is guaranteed to be well-formed.

### Constructor

```dart
OZSmartAccountConfig({
  required String rpcUrl,
  required String networkPassphrase,
  required String accountWasmHash,
  required String webauthnVerifierAddress,
  KeyPair? deployerKeypair,
  OZDeployerSigner? deployerSigner,
  int sessionExpiryMs = OZConstants.defaultSessionExpiryMs,
  int signatureExpirationLedgers = Util.ledgersPerHour,
  int timeoutInSeconds = OZConstants.defaultTimeoutSeconds,
  String? relayerUrl,
  String? indexerUrl,
  WebAuthnProvider? webauthnProvider,
  OZStorageAdapter? storage,
  OZExternalWalletAdapter? externalWallet,
  OZExternalEd25519SignerAdapter? externalEd25519Adapter,
  int maxContextRuleScanId = 50,
  Map<String, OZPolicyInstallParams> defaultPolicies = const {},
  SorobanServer? sorobanServer,
  bool useUpgradedAuth = true,
  bool useUpgradedAuthForWalletSigners = true,
  Map<String, OZAuthDigestScheme> authDigestSchemes = const {},
  List<String>? acceptedWasmHashes,
  List<String>? acceptedBirthWasmHashes,
  List<String> acceptedDeployers = const [],
  List<Map<String, OZPolicyInstallParams>> acceptedPolicySets = const [],
  OZHorizonUrl horizonUrl = const OZHorizonUrlNetworkDefault(),
})
```

**Required fields:**

- `rpcUrl`: Soroban RPC endpoint, e.g. `https://soroban-testnet.stellar.org`. Must be non-empty.
- `networkPassphrase`: Stellar network passphrase. Examples: `Test SDF Network ; September 2015`, `Public Global Stellar Network ; September 2015`. Must be non-empty.
- `accountWasmHash`: SHA-256 hash of the smart-account contract WASM as a 64-character hex string. Validated against `^[0-9a-fA-F]{64}$`.
- `webauthnVerifierAddress`: Contract address (`C…`) of the WebAuthn signature verifier. Validated with `StrKey.isValidContractId`.

**Optional fields and defaults:**

- `deployerKeypair`: Keypair that deploys wallets. Without it and without `deployerSigner`, the kit uses the shared default deployer of [`createDefaultDeployer`](#createdefaultdeployer), which submits only through a relayer. Every deployer must have an account ([Deployer](onboarding.md#deployer)); routes: [`OZSubmissionMethod`](#ozsubmissionmethod). A keypair without a secret cannot sign a deployment: `createWallet` throws `SmartAccountTransactionSubmissionFailed` (5003) before the passkey prompt, `deployPendingCredential` before it builds the deployment.
- `deployerSigner`: An [`OZDeployerSigner`](#ozdeployersigner) that signs the deployments of your own deployer account, for example on your backend, so that the app holds no secret of it. Deployments and wallet transactions then go through a relayer.
- `sessionExpiryMs`: Session validity in milliseconds. Default `OZConstants.defaultSessionExpiryMs` (7 days).
- `signatureExpirationLedgers`: Auth-entry expiration in ledgers. Default `Util.ledgersPerHour` (720). Must be `>= 1`. No upper bound is enforced client-side; the network's configurable `maxEntryTTL` (CAP-0046-11) is the real ceiling, checked by the host at submission.
- `timeoutInSeconds`: Sets each transaction's TimeBounds (`max_time = now + timeoutInSeconds`, `min_time = 0`), bounding how long a signed transaction stays valid for submission. A value of `0` sets `max_time = 0` (Stellar's "no upper bound", i.e. no expiry / infinite validity). Default `OZConstants.defaultTimeoutSeconds` (30). Must be `>= 0`.
- `relayerUrl`: Optional relayer endpoint. When set, transactions can be fee-sponsored via the relayer pipeline.
- `indexerUrl`: Optional indexer endpoint. When unset, `effectiveIndexerUrl()` falls back to the well-known default URL for the configured network when available.
- `webauthnProvider`: Platform-specific WebAuthn provider. Required for any passkey-driven operation; an absent provider causes `createWallet`, `connectWallet(prompt: true)`, `authenticatePasskey`, and signer / transaction WebAuthn flows to throw `WebAuthnNotSupported`.
- `storage`: Storage adapter for credentials and sessions. Defaults to a fresh `OZInMemoryStorageAdapter()` when omitted. All `OZInMemoryStorageAdapter` instances compare equal, so two configs with the default storage are structurally equal.
- `externalWallet`: Optional adapter for out-of-process wallet signing (for example WalletConnect). The kit injects this into the internally-constructed `OZExternalSignerManager`. In-memory G-address keypairs can also be registered at runtime via `kit.externalSigners.addFromSecret(secretKey)` without an adapter.
- `externalEd25519Adapter`: Optional adapter for out-of-process Ed25519 signing (for example hardware wallets and remote signing services). The kit injects this into the internally-constructed `OZExternalSignerManager`. In-memory Ed25519 keys can also be registered at runtime via `kit.externalSigners.addEd25519FromRawKey(...)` without an adapter.
- `maxContextRuleScanId`: Upper bound on rule IDs to scan when iterating context rules. Default `50`. Increase if the account has had many add / remove cycles. Must be non-negative.
- `defaultPolicies`: Policies installed on a new wallet's default context rule at deploy time, keyed by policy contract address (`C…`) with the policy's install parameters (an [OZPolicyInstallParams](#ozpolicyinstallparams-sealed)) as the value. Applied through the account constructor by `createWallet` and `deployPendingCredential`. A per-call `policies` argument must equal this map or an entry of `acceptedPolicySets`; other maps throw `SmartAccountInvalidInput` (7003) before the passkey prompt and any storage access. Defaults to no policies. Maximum 5 (`OZConstants.maxPolicies`); validated and encoded at construction. See the `createWallet` `policies` parameter for the built-in policies' install constraints at deploy time.
- `sorobanServer`: Optional preconfigured `SorobanServer` used by the kit, for example one created with a custom Dio `httpClient` for proxies or interceptors. When omitted, the kit creates a server from `rpcUrl`.
- `useUpgradedAuth`: Governs the credential arm of the kit's internal simulations and of the `fundWallet` source-account conversion. When `true` (the default), simulations request `ADDRESS_V2` entries and the conversion writes `ADDRESS_V2` credentials signed over the address-bound preimage (`ENVELOPE_TYPE_SOROBAN_AUTHORIZATION_WITH_ADDRESS`). When `false`, simulations request legacy `ADDRESS` entries and the conversion writes legacy `ADDRESS` credentials signed over `ENVELOPE_TYPE_SOROBAN_AUTHORIZATION`, so the submitted authorization XDR stays within the pre-protocol-27 schema that relayer services parse. Separate from `useUpgradedAuthForWalletSigners`, which governs only the entries a delegated external wallet signs.
- `useUpgradedAuthForWalletSigners`: Governs the credential arm of delegated external-wallet auth entries. When `true` (the default), delegated entries built for `OZSelectedSignerWallet` signers carry `ADDRESS_V2` credentials, whose signed preimage carries the wallet address. When `false`, they carry the legacy `ADDRESS` arm with its non-address-bound preimage, for wallet software that cannot sign the address-bound preimage type.
- `authDigestSchemes`: Maps account WASM hashes (64 hex characters, any case) to the `OZAuthDigestScheme` their `__check_auth` checks. An entry here takes precedence over the built-in table of three builds, and every hash in `acceptedWasmHashes` needs a scheme from one of the two: see [Accepted account builds](README.md#accepted-account-builds). Defaults to empty.
- `acceptedWasmHashes`: The account builds the kit connects to, as WASM hashes (64 hex characters, any case). `null` accepts `accountWasmHash` alone. It is the default of the constructor and of a builder that does not call `acceptedWasmHashes(...)`; that builder method takes a list or an explicit `null`. A list must contain `accountWasmHash`, and every hash in it needs a digest scheme ([Accepted account builds](README.md#accepted-account-builds)). The getter `acceptedWasmHashes` returns the list as the kit applies it, a `List<String>` in lowercase without duplicates. Two configs whose applied lists differ are not equal.
- `acceptedBirthWasmHashes`: The account builds a wallet may have been created with, as WASM hashes. A connect refuses a wallet whose creation deployed another build. `null` accepts `accountWasmHash` alone; a list must contain it.
- `acceptedDeployers`: Deployer accounts (`G…`) accepted beside the configured deployer. A connect looks for a passkey's wallet at the addresses derived for each of them. List a deployer your app used before. Defaults to empty.
- `acceptedPolicySets`: Constructor policy sets a wallet may have been created with, beside `defaultPolicies`. List the earlier set when you change `defaultPolicies`, and every per-call `policies` map your app passes. Defaults to empty.
- `horizonUrl`: The Horizon server from which a connect reads a wallet's creation transaction when the RPC no longer holds it. `OZHorizonUrlNetworkDefault()` (the default) selects SDF's Horizon on testnet and mainnet and none elsewhere, `OZHorizonUrlDisabled()` selects none, and `OZHorizonUrlCustom(url)` names a server.

Throws `SmartAccountConfigurationException.missingConfig` when a required parameter is blank, and `SmartAccountConfigurationException.invalidConfig` when `accountWasmHash`, `webauthnVerifierAddress`, `signatureExpirationLedgers`, `timeoutInSeconds`, or `maxContextRuleScanId` fails validation. It also throws `invalidConfig` when an `authDigestSchemes` key is not 64 hex characters, or when two keys that differ only in case map to different schemes. A `deployerSigner` set together with `deployerKeypair`, or a signer `address` that is not a `G…` address, throws `SmartAccountInvalidConfig` (1001). So does an empty `acceptedBirthWasmHashes`, an entry of it that is not 64 hex characters, or a list without `accountWasmHash`. The same error covers an `acceptedDeployers` entry that is not a `G…` address, and a `defaultPolicies` map or `acceptedPolicySets` entry that fails validation. It also covers an `OZHorizonUrlCustom` URL without a host, or one that uses neither HTTPS nor `http://` on a loopback host without user info.

It throws `SmartAccountInvalidConfig` for an empty `acceptedWasmHashes`, an entry that is not 64 hex characters, a list without `accountWasmHash`, and an accepted hash without a digest scheme. The last case also covers an `accountWasmHash` without a scheme when the config omits `acceptedWasmHashes`. The messages, in this order:

```
Invalid configuration: acceptedWasmHashes must not be empty; omit it to accept only accountWasmHash
Invalid configuration: acceptedWasmHashes entry must be a 64-character hex string (SHA-256 of WASM), got: <entry>
Invalid configuration: acceptedWasmHashes must contain accountWasmHash (<accountWasmHash in lowercase>)
Invalid configuration: acceptedWasmHashes entry <hash in lowercase> has no digest scheme; add it to authDigestSchemes
```

Every constructor parameter except `acceptedWasmHashes` and `acceptedBirthWasmHashes` is also exposed as a public `final` field with the same name. Each field has the type of its parameter, except `storage`: the field is a non-nullable `OZStorageAdapter`, an `OZInMemoryStorageAdapter` when the call omits `storage`. The getter `acceptedBirthWasmHashes` returns a `List<String>`: the applied list in lowercase, `[accountWasmHash]` when the parameter is `null`.

### Platform-specific provider integration

See [WebAuthn Provider](#webauthn-provider), [Storage Adapter](#storage-adapter), and [OZExternalWalletAdapter](#ozexternalwalletadapter-abstract-class) for the platform-specific implementations and the abstract contracts.

### Static Factories

#### createDefaultDeployer

```dart
static Future<KeyPair> createDefaultDeployer() async
```

Derives the deterministic deployer keypair from `SHA-256("openzeppelin-smart-account-kit")`. The seed string is fixed by the contract spec so the derived account ID is reproducible. Anyone can derive its secret key, so it signs only the authorization of a wallet creation and never sources or pays a transaction. With it, submitting a deployment and every wallet transaction need a relayer ([`OZSubmissionMethod`](#ozsubmissionmethod)); building a deployment with `autoSubmit: false` and [`fundWallet`](#fundwallet) do not. It does not control user wallets. Throws `SmartAccountConfigurationException.invalidConfig` on derivation failure.

#### builder

```dart
static OZSmartAccountConfigBuilder builder({
  required String rpcUrl,
  required String networkPassphrase,
  required String accountWasmHash,
  required String webauthnVerifierAddress,
})
```

Creates a fluent builder pre-populated with the four required fields. Use `OZSmartAccountConfigBuilder` setters to override defaults, then call `build()` to obtain a validated `OZSmartAccountConfig`. See [OZSmartAccountConfigBuilder](#ozsmartaccountconfigbuilder).

### Instance Methods

#### effectiveDeployer

```dart
Future<KeyPair> effectiveDeployer() async
```

Returns `deployerKeypair` when set, a keypair of `deployerSigner.address` without a secret when the signer is set, and otherwise the deterministic default. Throws `SmartAccountConfigurationException` if default derivation fails.

#### effectiveIndexerUrl

```dart
String? effectiveIndexerUrl()
```

Returns `indexerUrl` when set; otherwise the well-known default URL for `networkPassphrase` (testnet and mainnet) when one exists, or `null`.

#### copyWith

`copyWith(...)` returns a modified copy. For nullable optional fields, pass the matching `set...` flag (for example `setRelayerUrl: true, relayerUrl: null`) to clear the field; otherwise `null` means "no change". Constructor validation runs on the copy.

`acceptedWasmHashes` has no such flag. A copy keeps an explicit list, which cannot return to the default, and keeps the default, which follows a changed `accountWasmHash`. A copy that changes `accountWasmHash` under an explicit list without the new hash throws `SmartAccountInvalidConfig`.

### OZDeployerSigner

```dart
abstract class OZDeployerSigner {
  const OZDeployerSigner();

  String get address;

  Future<OZSignAuthEntryResult> signAuthEntry(
    String preimageXdr, {
    required OZSignAuthEntryOptions options,
  });
}
```

Signs the wallet deployments of the deployer account `address` (`G…`). The kit calls `signAuthEntry` with the base64 `HashIDPreimage` XDR of the deployer's authorization entry, and with [`OZSignAuthEntryOptions`](#ozsignauthentryoptions) that hold the network passphrase and the deployer address. The returned [`OZSignAuthEntryResult`](#ozsignauthentryresult) must carry a base64 Ed25519 signature of 64 bytes over SHA-256 of the preimage bytes, and a `signerAddress` that is `null` or the deployer address. The kit verifies the signature; a failed check or a thrown error ends the call with `SmartAccountTransactionSigningFailed` (5002) and marks the stored credential `failed`, so `deployPendingCredential` can retry. Routes, relayer requirements, and the check a signing backend runs before it signs: [Keeping the deployer key on your backend](onboarding.md#keeping-the-deployer-key-on-your-backend).

### OZSmartAccountConfigBuilder

Fluent builder returned by `OZSmartAccountConfig.builder`.

```dart
OZSmartAccountConfigBuilder({
  required String rpcUrl,
  required String networkPassphrase,
  required String accountWasmHash,
  required String webauthnVerifierAddress,
})
```

Setter methods (each returns the builder for chaining):

- `deployerKeypair(KeyPair? value)`
- `deployerSigner(OZDeployerSigner? value)`
- `sessionExpiryMs(int value)`
- `signatureExpirationLedgers(int value)`
- `timeoutInSeconds(int value)`
- `relayerUrl(String? value)`
- `indexerUrl(String? value)`
- `webauthnProvider(WebAuthnProvider? value)`
- `storage(OZStorageAdapter value)`
- `externalWallet(OZExternalWalletAdapter? value)`
- `externalEd25519Adapter(OZExternalEd25519SignerAdapter? value)`
- `maxContextRuleScanId(int value)`
- `defaultPolicies(Map<String, OZPolicyInstallParams> value)`
- `sorobanServer(SorobanServer? value)`
- `useUpgradedAuth(bool value)`
- `useUpgradedAuthForWalletSigners(bool value)`
- `authDigestSchemes(Map<String, OZAuthDigestScheme> value)`
- `acceptedWasmHashes(List<String>? value)`
- `acceptedBirthWasmHashes(List<String>? value)`
- `acceptedDeployers(List<String> value)`
- `acceptedPolicySets(List<Map<String, OZPolicyInstallParams>> value)`
- `horizonUrl(OZHorizonUrl value)`

#### build

```dart
OZSmartAccountConfig build()
```

Constructs the `OZSmartAccountConfig`, applying constructor validation. Throws `SmartAccountConfigurationException` on failure.

---

## Wallet Operations

### OZWalletOperations

Manages the wallet lifecycle: passkey registration, contract derivation, deployment, session restoration, connection to the wallet at a passkey's derived addresses, and standalone authentication. Accessed via `kit.walletOperations`.

```dart
final walletOps = kit.walletOperations;
```

#### createWallet

```dart
Future<OZCreateWalletResult> createWallet({
  String userName = 'Smart Account User',
  bool autoSubmit = false,
  bool autoFund = false,
  String? nativeTokenContract,
  OZSubmissionMethod? forceMethod,
  Map<String, OZPolicyInstallParams>? policies,
  dio.CancelToken? cancelToken,
}) async
```

Creates a new smart-account wallet with a fresh WebAuthn passkey.

Flow:

1. Require a configured `WebAuthnProvider`, validate auto-fund preconditions, and resolve + validate the constructor policies (per-call `policies`, else `defaultPolicies`).
2. Generate a 32-byte random challenge and a 32-byte random user ID; trigger the WebAuthn registration ceremony.
3. Extract the uncompressed secp256r1 public key from the registration result via `SmartAccountUtils.extractPublicKeyFromRegistration`.
4. Derive the deterministic smart-account contract address from the credential ID and the effective deployer.
5. Persist the credential as pending via the credential manager and emit an `OZSmartAccountEventCredentialCreated` event.
6. Build the deployment, also when `autoSubmit` is `false`. With the shared default deployer or a `deployerSigner`, it is the creation host function and its authorization entry signed by the deployer. With your own `deployerKeypair`, it is the deploy transaction that deployer sources and signs; its account must exist.
7. When `autoSubmit` is `true`, submit the deployment, poll until the network confirms it, and check the confirmed transaction against step 6 (see **Throws**). The shared default deployer and a `deployerSigner` submit only through the relayer (`send`); a `deployerKeypair` submits through the relayer (`sendXdr`) or the RPC.
8. After the confirmation, set the kit's connected state and emit `OZSmartAccountEventWalletConnected`; save the session.
9. When `autoFund` is also `true`, wait briefly for RPC visibility and then fund the wallet through [`fundWallet`](#fundwallet) (testnet only). The outcome is in `fundResult`.

After the confirmation check of step 7, and before the kit connects in step 8, the stored credential records that this device approved the wallet: status `deployed` with the wallet's birth WASM hash. This device approved a wallet for a passkey when the passkey's stored credential records that this device verified that wallet's creation and the passkey; see the [credential state machine](#ozcredentialmanager).

**Parameters:**

- `userName`: Display name passed to WebAuthn and stored as the credential's nickname.
- `autoSubmit`: When `true`, submit the deployment and connect to the new wallet after the confirmation. When `false` (the default), return the unsubmitted deployment in `signedTransactionXdr`, or in `relayerPayload` for the shared default deployer or a `deployerSigner`, so a consumer can submit it externally. The kit then keeps its previous connection and session and emits no `OZSmartAccountEventWalletConnected`. Once the network confirms that transaction, connect with `connectWallet(options: OZConnectWalletOptions(credentialId: credentialId))`, passing the result's `credentialId`.
- `autoFund`: When `true`, poll the RPC every `OZConstants.rpcVisibilityPollIntervalMs` milliseconds until it returns the deployed contract instance, then fund the wallet through Friendbot. When the RPC does not return the instance within `OZConstants.rpcVisibilityTimeoutSeconds` seconds, `fundResult` holds `SmartAccountTransactionTimeout`. Requires `nativeTokenContract != null` and runs only with `autoSubmit: true`. Off testnet, `fundResult` holds the 5003 of [`fundWallet`](#fundwallet).
- `nativeTokenContract`: Native-token Soroban contract address required when `autoFund` is `true`.
- `forceMethod`: Optional submission-method override for the deployment and the funding; see [`OZSubmissionMethod`](#ozsubmissionmethod).
- `policies`: Policies to install on the new wallet's default context rule at deploy time (through the account constructor), keyed by policy contract address (`C…`) with the policy's install parameters as the value. When `null` (default), `OZSmartAccountConfig.defaultPolicies` is used. A map must equal `defaultPolicies` or an entry of `OZSmartAccountConfig.acceptedPolicySets`: a connect verifies the wallet's creation against these sets, so a wallet created with another map could not connect. Validated and encoded before the passkey ceremony and any storage access, so a refused or invalid policy configuration (including structurally invalid install parameters) fails without creating an orphaned credential. Maximum 5 policies. The built-in policies' own install rules apply against this default rule and its single initial signer. A spending-limit policy installs only on call-contract rules and cannot be installed here, and a threshold must not exceed the signer count. A threshold of 1 installs and keeps the rule at 1-of-N as more signers are added; beyond that, constructor policies are primarily useful for custom policies.
- `cancelToken`: Optional Dio cancel token. When the app cancels it before the call returns, the call throws `SmartAccountTransactionSubmissionFailed` (5003), even when it already has its result. The message is `Transaction submission failed: Operation cancelled`, and `cause` holds the token's `DioException`. A catch for `SmartAccountTransactionSubmissionFailed` receives it; `cancelToken.isCancelled` tells it apart from a failed submission. A canceled call does not mark the stored credential `failed` or approved, or start connecting the kit. A connection or a credential update that has already started may complete, and a submitted transaction stays submitted.

**Returns:** An `OZCreateWalletResult` carrying the credential ID, contract address, 65-byte public key, the deployment of step 6, the optional transaction hash and funding outcome, and the nickname used for the credential.

**Throws:** `WebAuthnException.notSupported` when no provider is configured; `SmartAccountValidationException.invalidInput` (7003) for missing auto-fund prerequisites, an over-limit `policies` map, structurally invalid policy install parameters, or a `policies` map that is neither `defaultPolicies` nor in `acceptedPolicySets` (thrown before the passkey ceremony); `SmartAccountInvalidAddress` for an invalid policy contract address; `SmartAccountCredentialException.alreadyExists` when a duplicate credential ID is encountered; `SmartAccountStorageException.writeFailed` on persistence failures; `SmartAccountTransactionException` for build, sign, simulation, or submission failures. With `autoSubmit: true` and the shared default deployer or a `deployerSigner`, it throws `SmartAccountTransactionSubmissionFailed` (5003) before the passkey prompt when no `relayerUrl` is configured or `forceMethod` is `OZSubmissionMethod.rpc`. A failed passkey ceremony throws the provider's `WebAuthnException` as it is, such as `WebAuthnCancelled` when the user dismisses the prompt, or `WebAuthnException.registrationFailed` for any other failure. When the app cancels `cancelToken`, the call throws `SmartAccountTransactionSubmissionFailed` (5003) in place of any other exception. The relayer or the RPC must return the hash of the transaction it submits; for a fee bump, that is the fee-bump hash, not the inner one. When the network does not confirm a transaction under the returned hash within the polling time, the call throws `SmartAccountTransactionTimeout` (5004). The confirmed transaction must have the returned hash and contain the wallet creation of step 6, exactly once. Otherwise the call throws `SmartAccountTransactionSubmissionFailed` (5003), as it does at once for a missing or empty hash. The credential's status after these errors follows the [credential state machine](#ozcredentialmanager). An error before step 8, including a failed check in step 7, leaves the kit's previous connection and session as they were. A failed session save in step 8, or a failed funding in step 9, keeps the kit connected to the new wallet. The exception is a wallet whose code is not in [`acceptedWasmHashes`](README.md#accepted-account-builds): step 9 then throws `SmartAccountWalletCodeNotAccepted`, disconnects the kit from the new wallet, and removes its stored session. When the app cancels the call before this code check, the check does not run and a connection from step 8 stays. With both flags, `fundResult` holds `SmartAccountInvalidInput` (7003) when the simulated funding transfer through `nativeTokenContract` holds a wallet change; see [`adminContractCall`](#admincontractcall).

#### connectWallet

```dart
Future<OZConnectWalletResult?> connectWallet({
  OZConnectWalletOptions options = const OZConnectWalletOptions(),
  dio.CancelToken? cancelToken,
}) async
```

Connects to an existing smart-account wallet.

Options decision matrix:

| Options | Behaviour |
| --- | --- |
| Default (`prompt: false`, `fresh: false`) | Silent session restore. Returns `null` when no valid session exists. |
| `credentialId` set, alone or with `contractId` | Direct connection; skips the session. Prompts for the passkey unless this device approved the wallet or added the passkey to it, and always when `fresh: true` is set. A passkey added on this device is one whose stored credential records that this device added it to the wallet. A `contractId` must be an address derived from the passkey or the wallet of its stored credential, else `SmartAccountWalletProvenanceUnverified` (2006, `notDerivedAddress`) before any request. |
| `fresh: true` | Skip the session and always trigger WebAuthn. |
| `prompt: true` | Session restore with WebAuthn fallback when no session exists. |
| `fresh: true, prompt: true` | `fresh` takes priority and always triggers WebAuthn. |

Connection (when a credential ID is available, either supplied or obtained from the passkey prompt):

1. Wallet: the named `contractId`, else the contract of the stored credential. Without either, the kit reads the addresses derived from the passkey for the configured deployer and `acceptedDeployers` through the RPC. None on chain throws `SmartAccountWalletNotFound` (2003), one connects, and several return `OZConnectWalletAmbiguous` with these unverified addresses, without setting the connected state. A stored credential whose wallet is not on chain throws `SmartAccountWalletNotFound` with a hint to retry with `deployPendingCredential` or to call `deleteCredential`.
2. Checks: the wallet's code first. For a wallet this device approved, or a passkey it added, the kit checks that the stored birth build is still in `acceptedBirthWasmHashes`. For any other wallet it verifies the wallet's creation transaction: an accepted deployer and birth build, the passkey as the one WebAuthn signer of the configured verifier, and accepted constructor policies. It finds that transaction by the stored hash, else through the indexer, and reads it through the RPC or the `horizonUrl` server. Then the kit reads the passkey's live context rule: the rule stored with the credential when one is stored (a passkey confirmed or added on this device), otherwise rule 0. It verifies a passkey assertion: the one from the prompt, or a new one when this device neither approved the wallet nor added the passkey, or when `fresh: true` is set.
3. The stored credential then records that this device approved the wallet; it is saved before the session. When the passkey's stored credential holds this device's approval of another wallet, that credential stays, the stored session is cleared, and no session is saved.

Every connect checks the code of the wallet in the instance entry it reads to verify the contract, so the check adds no request ([Accepted account builds](README.md#accepted-account-builds)).

A session restore (`connectWallet()` without `credentialId` and `fresh`) connects only when this device approved the session's wallet or added the session's passkey to it, and it still checks code and context rule. The restore ends the session when the session has expired or neither holds, before any network read. It also ends it when the wallet is refused with 2005, 2006 or 2007, or is gone (2003). Ending the session clears the stored session and ends a connection made with the session's credential and contract. It emits `OZSmartAccountEventSessionExpired` for an expired session, then `OZSmartAccountEventWalletDisconnected` when the connection ended. Nothing is cleared or emitted when the connection changed after the restore began, or when the stored session was replaced before the restore read it a second time. The restore then returns `null`, or prompts with `prompt: true`. A failed clear throws the storage error; the connection stays and no event is emitted.

An RPC lookup failure propagates unchanged and keeps the stored session for retry, including when the server returns a JSON-RPC error response.

**Returns:** `null` when no session exists and `prompt` is `false`; otherwise an `OZConnectWalletConnected` (single-contract success, state set and session saved) or `OZConnectWalletAmbiguous` (caller must let the user pick a contract and reconnect with `credentialId` + the chosen `contractId`).

**Throws:** `SmartAccountValidationException.invalidInput` when `contractId` is supplied without `credentialId`; `WebAuthnException` family on WebAuthn failures; `SmartAccountInvalidAddress` (7001) when `contractId` is not a contract address; `SmartAccountWalletException.notFound` when no on-chain contract is resolved; `SmartAccountTransactionSubmissionFailed` when the instance entry cannot be decoded. It throws `SmartAccountWalletCodeNotAccepted` (2005) when the wallet runs code that is not in `acceptedWasmHashes`, and `SmartAccountWalletProvenanceUnverified` (2006) when the wallet's creation cannot be verified. It throws `SmartAccountWalletOwnershipUnverified` (2007) when the passkey does not prove that it is the wallet's signer, and `SmartAccountWalletIndexerBehind` (2008) when the indexer has not caught up with the wallet. 2005, 2006 and 2007 end the kit's connection to that wallet and remove its stored session; 2008 is thrown without that cleanup. A failed request or storage read throws and keeps the session. A failed session write throws the storage error; the kit keeps its previous connection and emits no `OZSmartAccountEventWalletConnected`. No stored credential is deleted. Token cancellation follows [Cancellation semantics](#cancellation-semantics).

#### connectToContract

```dart
Future<OZConnectToContractResult> connectToContract(
  String contractId, {
  dio.CancelToken? cancelToken,
}) async
```

Connects to an existing smart account by its contract address alone, with no passkey credential — no WebAuthn ceremony and no saved session. Sets the in-memory connected state and emits `OZSmartAccountEventHeadlessConnected`. Intended for autonomous signing processes and backend services that operate the account through the multi-signer / external-signer path.

A headless connection holds no credential, so the single-passkey operations (`submit`, `transfer`, `contractCall`, `adminContractCall`, `executeAndSubmit`, and any manager call left at the default empty `selectedSigners`) throw `SmartAccountValidationException`; calls must pass an explicit signer. After connecting, `isHeadless` is `true` and `credentialId` is `null`.

**Returns:** `OZConnectToContractResult`, carrying the connected `contractId`.

**Throws:** `SmartAccountInvalidAddress` for a malformed `C…` address; `SmartAccountWalletException.notFound` when no contract exists at `contractId`; `SmartAccountTransactionSubmissionFailed` on token cancellation or an undecodable instance entry; `SmartAccountWalletCodeNotAccepted` when the contract runs code that is not in [`acceptedWasmHashes`](README.md#accepted-account-builds), checked in the instance entry the verification reads, before the kit connects. RPC lookup failures propagate unchanged.

#### authenticatePasskey

```dart
Future<OZAuthenticatePasskeyResult> authenticatePasskey({
  Uint8List? challenge,
  List<String>? credentialIds,
  dio.CancelToken? cancelToken,
}) async
```

Triggers a WebAuthn authentication ceremony without modifying the kit's connection state. Useful for pre-authentication or multi-signer flows that need a fresh signature before a wallet is selected. The result is no proof for a connect, which runs its own ceremony.

**Parameters:**

- `challenge`: Optional challenge bytes. When omitted, a 32-byte secure random challenge is generated.
- `credentialIds`: Optional list of Base64URL-encoded credential IDs. When supplied, the authenticator is restricted to these credentials (the WebAuthn `allowCredentials` constraint). Padded and unpadded forms are accepted interchangeably; transport hints from local storage are forwarded into each `WebAuthnAllowCredential` entry.

**Returns:** An `OZAuthenticatePasskeyResult` carrying the credential ID, the normalised (64-byte compact, low-S) `OZWebAuthnSignature`, and the 65-byte public key when the credential is in local storage (empty otherwise).

**Throws:** `WebAuthnException.notSupported` when no provider is configured; the provider's `WebAuthnException` on ceremony failure, including `WebAuthnCancelled` on dismissal; `WebAuthnAuthenticationFailed` for other ceremony failures; `SmartAccountCredentialException.invalid` when the provider returns a signature for a credential outside the requested allow-list; `SmartAccountValidationException.invalidInput` when signature normalisation fails; `SmartAccountStorageReadFailed` (8001) when reading the stored transport hints or the public key fails. Token cancellation follows [Cancellation semantics](#cancellation-semantics).

#### deployPendingCredential

```dart
Future<OZDeployPendingResult> deployPendingCredential({
  required String credentialId,
  bool autoSubmit = true,
  bool autoFund = false,
  String? nativeTokenContract,
  OZSubmissionMethod? forceMethod,
  Map<String, OZPolicyInstallParams>? policies,
  dio.CancelToken? cancelToken,
}) async
```

Deploys a wallet from a previously-created pending credential. Use this to retry a failed deployment, or to submit a wallet that was created with `autoSubmit: false`. The call builds a new deployment, as in step 6 of [`createWallet`](#createwallet); pass the `policies` that `createWallet` received. The credential must exist in local storage with a `publicKey` that is a P-256 point. Its stored `contractId` must be empty or the address the kit derives from the credential ID, the configured deployer, and the network passphrase; an empty one deploys to the derived address. A credential this device approved for a wallet, and one with a context rule ID, cannot be deployed. When `deployerKeypair` changed after `createWallet`, configure the earlier deployer again, or delete the credential and create a new wallet.

With `autoSubmit: true`, the kit connects to the wallet once the network confirms its creation, as in steps 7 and 8 of [`createWallet`](#createwallet). With `autoSubmit: false`, the kit keeps its previous connection and session; once the network confirms the transaction you submitted, connect with `connectWallet(options: OZConnectWalletOptions(credentialId: credentialId))`. Always returns the deployment, in `signedTransactionXdr` or `relayerPayload` as for [`createWallet`](#createwallet), regardless of `autoSubmit`.

**Parameters:**

- `credentialId`: Base64URL-encoded credential ID of the pending credential. Padded forms are accepted and normalised internally.
- `autoSubmit`: When `true` (default), submit the deployment. When `false`, return it unsubmitted; the stored credential keeps its deployment status, `pending` or `failed`.
- `autoFund`: When `true`, fund the wallet via Friendbot after submission and return the outcome in `fundResult`, as for [`createWallet`](#createwallet). Requires `nativeTokenContract != null`.
- `nativeTokenContract`: Native-token Soroban contract address required when `autoFund` is `true`.
- `forceMethod`: Optional submission-method override.
- `policies`: Policies to install on the wallet's default context rule at deploy time (through the account constructor), keyed by policy contract address (`C…`). When `null` (default), `OZSmartAccountConfig.defaultPolicies` is used. A map must equal `defaultPolicies` or an entry of `OZSmartAccountConfig.acceptedPolicySets`. Maximum 5 policies. Constructor arguments are not part of the contract-address preimage, so the derived address is unchanged. See the `createWallet` `policies` parameter for the built-in policies' install constraints at deploy time.

**Returns:** An `OZDeployPendingResult` carrying the contract address, the deployment, the optional transaction hash when submitted, and the funding outcome.

**Throws:** `SmartAccountValidationException.invalidInput` (7003) when the auto-fund prerequisites are unmet, the `policies` map is over the limit or neither `defaultPolicies` nor in `acceptedPolicySets`, or a policy install parameter is structurally invalid (thrown before any storage or network access); `SmartAccountInvalidAddress` for an invalid policy contract address; `SmartAccountCredentialException.notFound` when the credential is missing from storage; `SmartAccountCredentialException.invalid` when required fields are absent; `SmartAccountTransactionException` on build, sign, simulation, or submission failure. With `autoSubmit: true` and the shared default deployer or a `deployerSigner`, it throws `SmartAccountTransactionSubmissionFailed` (5003) before it builds the transaction, and keeps the stored credential as it was, when no `relayerUrl` is configured or `forceMethod` is `OZSubmissionMethod.rpc`. It throws `SmartAccountCredentialException.invalid` (3003) before it builds the transaction for a credential this device approved, one with a context rule ID, and one whose stored `contractId` is neither empty nor the derived address. A stored public key that is no P-256 point throws `SmartAccountInvalidInput` (7003). The rules for the returned hash, with their `SmartAccountTransactionTimeout` (5004) and `SmartAccountTransactionSubmissionFailed` (5003) cases, and the kit's connection after an error, are those of [`createWallet`](#createwallet). When the app cancels `cancelToken`, the call throws `SmartAccountTransactionSubmissionFailed` (5003) in place of any other exception, as described for the `cancelToken` of [`createWallet`](#createwallet). With `autoSubmit` and `autoFund`, it throws `SmartAccountWalletCodeNotAccepted` when the deployed wallet runs code that is not in [`acceptedWasmHashes`](README.md#accepted-account-builds), and disconnects the kit from that wallet and removes its stored session, unless the app canceled the call before that check. With both flags, `fundResult` holds `SmartAccountInvalidInput` (7003) when the simulated funding transfer through `nativeTokenContract` holds a wallet change; see [`adminContractCall`](#admincontractcall).

### Result Types

#### OZCreateWalletResult

```dart
class OZCreateWalletResult {
  const OZCreateWalletResult({
    required String credentialId,
    required String contractId,
    required Uint8List publicKey,
    String? signedTransactionXdr,
    OZRelayerDeploymentPayload? relayerPayload,
    OZFundWalletResult? fundResult,
    String? transactionHash,
    String? nickname,
  });

  final String credentialId;
  final String contractId;
  final Uint8List publicKey;
  final String? signedTransactionXdr;
  final OZRelayerDeploymentPayload? relayerPayload;
  final OZFundWalletResult? fundResult;
  final String? transactionHash;
  final String? nickname;
}
```

- `credentialId`: Base64URL-encoded WebAuthn credential ID (no padding).
- `contractId`: Smart account contract address (`C…`).
- `publicKey`: Uncompressed secp256r1 public key (65 bytes starting with `0x04`).
- `signedTransactionXdr`: Base64-encoded deploy-transaction envelope signed by your own `deployerKeypair`; `null` for the shared default deployer and a `deployerSigner`.
- `relayerPayload`: The deployment for the relayer's `send` with the shared default deployer or a `deployerSigner`; `null` for a `deployerKeypair`. Exactly one of the two is set.
- `fundResult`: The funding outcome with `autoSubmit` and `autoFund`, `null` otherwise.
- `transactionHash`: Transaction hash when auto-submitted, `null` otherwise.
- `nickname`: User-supplied display name stored with the credential.

Equality compares `publicKey` in constant time; `hashCode` is byte-content-derived.

#### OZConnectWalletResult (sealed)

```dart
sealed class OZConnectWalletResult {
  const OZConnectWalletResult();
  String get credentialId;
}
```

`OZConnectWalletResult` is the base class for connect outcomes. Two concrete arms:

##### OZConnectWalletConnected

```dart
final class OZConnectWalletConnected extends OZConnectWalletResult {
  const OZConnectWalletConnected({
    required String credentialId,
    required String contractId,
    required bool restoredFromSession,
  });

  final String credentialId;
  final String contractId;
  final bool restoredFromSession;

  OZConnectWalletConnected copyWith({...});
}
```

- `credentialId`: Base64URL-encoded credential ID.
- `contractId`: Resolved smart-account contract address.
- `restoredFromSession`: `true` when the connection came from a saved session; `false` otherwise.

##### OZConnectWalletAmbiguous

```dart
final class OZConnectWalletAmbiguous extends OZConnectWalletResult {
  const OZConnectWalletAmbiguous({
    required String credentialId,
    required List<String> candidates,
  });

  final String credentialId;
  final List<String> candidates;
}
```

- `credentialId`: Base64URL-encoded credential ID. Reuse it for the disambiguation reconnect, which prompts for the passkey again unless this device holds its approval of the chosen wallet.
- `candidates`: The addresses derived from the passkey that hold a contract; they are not verified. Let the user pick one and call `connectWallet` again with `OZConnectWalletOptions(credentialId: …, contractId: chosen)`.

#### OZDeployPendingResult

```dart
class OZDeployPendingResult {
  const OZDeployPendingResult({
    required String contractId,
    String? signedTransactionXdr,
    OZRelayerDeploymentPayload? relayerPayload,
    OZFundWalletResult? fundResult,
    String? transactionHash,
  });

  final String contractId;
  final String? signedTransactionXdr;
  final OZRelayerDeploymentPayload? relayerPayload;
  final OZFundWalletResult? fundResult;
  final String? transactionHash;
}
```

- `contractId`: Smart account contract address.
- `signedTransactionXdr`, `relayerPayload`, `fundResult`: As in [`OZCreateWalletResult`](#ozcreatewalletresult).
- `transactionHash`: Present when `autoSubmit` was `true`, `null` otherwise.

#### OZRelayerDeploymentPayload

```dart
class OZRelayerDeploymentPayload {
  OZRelayerDeploymentPayload({required String func, required List<String> auth});

  final String func;
  final List<String> auth;
}
```

The wallet creation for the shared default deployer or a `deployerSigner`, as base64 XDR: `func` is the host function and `auth` holds the authorization entry the deployer signed. Submit it with the relayer's [`send`](#send) after decoding both, then connect as described for `autoSubmit` of [`createWallet`](#createwallet).

#### OZFundWalletResult

```dart
class OZFundWalletResult {
  const OZFundWalletResult({
    required bool success,
    String? amount,
    String? transactionHash,
    SmartAccountException? error,
  });

  final bool success;
  final String? amount;
  final String? transactionHash;
  final SmartAccountException? error;
}
```

The funding outcome of `createWallet` and `deployPendingCredential` with `autoFund`. `amount` is the funded XLM as a decimal string on success, `transactionHash` the funding transaction when the submission returned one, and `error` the failure. After a failure, fund again with [`fundWallet`](#fundwallet).

#### OZAuthenticatePasskeyResult

```dart
class OZAuthenticatePasskeyResult {
  const OZAuthenticatePasskeyResult({
    required String credentialId,
    required OZWebAuthnSignature signature,
    required Uint8List publicKey,
  });

  final String credentialId;
  final OZWebAuthnSignature signature;
  final Uint8List publicKey;
}
```

- `credentialId`: Base64URL-encoded credential ID of the authenticated passkey.
- `signature`: Normalised (64-byte compact, low-S) `OZWebAuthnSignature`.
- `publicKey`: 65-byte uncompressed secp256r1 public key when present locally; otherwise an empty `Uint8List`.

#### OZConnectWalletOptions

```dart
class OZConnectWalletOptions {
  const OZConnectWalletOptions({
    String? credentialId,
    String? contractId,
    bool fresh = false,
    bool prompt = false,
  });

  final String? credentialId;
  final String? contractId;
  final bool fresh;
  final bool prompt;
}
```

#### OZConnectToContractResult

```dart
class OZConnectToContractResult {
  const OZConnectToContractResult({required String contractId});
  final String contractId;
}
```

- `contractId`: the smart account the headless connection is bound to.

---

## Transaction Operations

### OZTransactionOperations

High-level transaction building, signing, and submission for smart-account operations. Accessed via `kit.transactionOperations`.

Before the kit asks a signer, every signing operation with an authorization entry of the smart account reads its instance entry once and checks the code. Code that is not in [`acceptedWasmHashes`](README.md#accepted-account-builds) throws `SmartAccountWalletCodeNotAccepted`. A smart account whose instance entry the RPC does not return throws `SmartAccountTransactionSigningFailed` with this message:

```
Transaction signing failed: Smart account <contractId> has no contract instance entry, so its code cannot be checked before signing
```

The operations that sign with the connected passkey alone (`transfer`, `contractCall`, `adminContractCall`, `executeAndSubmit`, `submit`, and the manager methods without `selectedSigners`) sign only entries of the smart account. For an entry with `ADDRESS` or `ADDRESS_V2` credentials for another address, they throw `SmartAccountInvalidInput` (7003) with `The authorization entry is not for the connected smart account` before the passkey signs. An entry with delegates for another address throws `SmartAccountTransactionSigningFailed` (5002).

Routes and the deployer they need: [`OZSubmissionMethod`](#ozsubmissionmethod).

#### transfer

```dart
Future<OZTransactionResult> transfer({
  required String tokenContract,
  required String recipient,
  required String amount,
  int? decimals,
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
  dio.CancelToken? cancelToken,
}) async
```

SEP-41 token transfer from the connected smart account to `recipient`. The decimal `amount` is converted to the token's base units and the transaction is built as a direct `transfer(from, to, amount)` invocation on the token contract. Authorisation runs against the [context rule that the SDK resolves](#ozresolvecontextruleids-typedef) for the call or that `resolveContextRuleIds` supplies.

**Parameters:**

- `tokenContract`: Token contract address (`C…`). Use the SAC address for XLM or the contract address for any SEP-41 custom token.
- `recipient`: Recipient address (`G…` or `C…`). Validated against Stellar address format.
- `amount`: Decimal amount, e.g. `"100"` or `"10.5"`. Converted to the token's base units.
- `decimals`: Token decimal scale used to convert `amount`. When `null` (default), the token's on-chain `decimals()` is fetched via `fetchTokenDecimals`.
- `forceMethod`: Optional `OZSubmissionMethod` override.
- `resolveContextRuleIds`: Optional callback supplying per-entry context-rule IDs. Provide a callback when automatic resolution cannot choose one rule or to bypass auto-resolution.

**Returns:** An `OZTransactionResult` carrying the submission outcome.

**Throws:** `SmartAccountWalletNotConnected`; `SmartAccountValidationException.invalidAddress` for malformed recipients; `SmartAccountValidationException.invalidInput` for self-transfer; `SmartAccountInvalidAmount` (7002) for an invalid amount; `SmartAccountInvalidInput` (7003) when the simulated token call holds a wallet change, see [`adminContractCall`](#admincontractcall); downstream `SmartAccountTransactionException`, `WebAuthnException`, `SmartAccountCredentialException`.

#### fetchTokenDecimals

```dart
Future<int> fetchTokenDecimals(String tokenContract) async
```

Simulates the SEP-41 token contract's `decimals()` function and returns the reported `u32` scale.

**Parameters:**

- `tokenContract`: Token contract address (`C…`).

**Returns:** The token's decimal scale as an `int`.

**Throws:** `SmartAccountValidationException.invalidAddress` when `tokenContract` is malformed; `SmartAccountTransactionException` when the simulation fails or the contract does not return a valid `u32`.

#### amountToBaseUnits

```dart
static BigInt amountToBaseUnits(String amount, {required int decimals})
```

Converts a positive decimal `amount` string to its base-units `BigInt` value scaled by `decimals` decimal places. Rejects scientific notation, empty or non-numeric strings, values less than or equal to zero, and values with more fractional digits than `decimals` allows.

**Parameters:**

- `amount`: Positive decimal string, e.g. `"100"` or `"10.5"`.
- `decimals`: Token decimal scale, in `0..OZTransactionOperations.maxTokenDecimals` (`38`). A value of `0` accepts only integer amounts.

**Returns:** The amount expressed in base units as a `BigInt`.

**Throws:** `SmartAccountValidationException.invalidAmount` when `amount` is invalid or `decimals` is out of range.

#### contractCall

```dart
Future<OZTransactionResult> contractCall({
  required String target,
  required String targetFn,
  List<XdrSCVal> targetArgs = const <XdrSCVal>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
  dio.CancelToken? cancelToken,
}) async
```

Invokes an arbitrary function on an external contract directly from the smart account. The host function calls `target.targetFn(targetArgs)` without going through the smart account's `execute()` entry point. Authorisation runs against the [context rule that the SDK resolves](#ozresolvecontextruleids-typedef) for the call or that `resolveContextRuleIds` supplies. It refuses every wallet change, including a nested one such as a wallet function that the target contract calls, with `SmartAccountInvalidInput` (7003) before the kit asks a signer. To change the wallet, submit the wallet function directly through [`adminContractCall`](#admincontractcall).

**Parameters:**

- `target`: Target contract address (`C…`).
- `targetFn`: Function name to invoke on `target`.
- `targetArgs`: Pre-encoded XDR arguments. Construct via `XdrSCVal.forU32`, `XdrSCVal.forAddress`, `Util.bigIntToI128ScVal`, etc.
- `forceMethod`: Optional submission-method override.
- `resolveContextRuleIds`: Optional callback supplying per-entry context-rule IDs when auto-resolution is ambiguous.

#### adminContractCall

```dart
Future<OZTransactionResult> adminContractCall({
  required String target,
  required String targetFn,
  List<XdrSCVal> targetArgs = const <XdrSCVal>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
  dio.CancelToken? cancelToken,
})
```

Calls `targetFn` on `target` on the admin signing path, the path that signs a change of the smart account itself. The parameters and the signing flow are those of [`contractCall`](#contractcall).

A wallet change is a call to one of these functions on the connected smart account, at any depth of an authorization entry of that smart account:

- `execute` and `upgrade`
- `add_signer`, `remove_signer`, and `batch_add_signer`
- `add_policy` and `remove_policy`
- `add_context_rule`, `remove_context_rule`, `update_context_rule_name`, and `update_context_rule_valid_until`

The generic methods refuse every wallet change: `transfer`, `contractCall`, `submit`, and `fundWallet` of this class, and `multiSignerTransfer`, `multiSignerContractCall`, and `submitWithMultipleSigners` of `OZMultiSignerManager`. The check runs after the simulation and before the kit asks any signer, so a refused call signs and submits nothing. The refusal covers a wallet change you pass, and a host function whose simulation holds one, such as a target contract that calls a wallet function. The error is `SmartAccountInvalidInput` (code 7003) with this message:

```text
Refusing a smart-account mutation on a generic signing path. Use the dedicated admin signing method.
```

Use the method that builds the change. Each of them signs on the admin path:

- the methods of `OZSignerManager`, `OZPolicyManager`, and `OZContextRuleManager` for signers, policies, and context rules;
- `executeAndSubmit` and `multiSignerExecuteAndSubmit` for `execute`;
- `adminContractCall` and [`multiSignerAdminContractCall`](#multisigneradmincontractcall) for a wallet function that no manager builds, such as `upgrade` or `batch_add_signer`.

On the admin path, each authorization entry of the smart account holds at most one wallet change, at the root of its tree. That root equals the submitted call byte for byte. An entry without a wallet change passes, so the kit signs a call that changes nothing on the wallet as `contractCall` does. A second or nested wallet change in one tree, and a root wallet change that differs from the submitted call, throw `SmartAccountInvalidInput` (7003).

An `upgrade` root follows the contract signature `upgrade(new_wasm_hash: BytesN<32>, operator: Address)`. The first argument must be a 32-byte WASM hash listed in `acceptedWasmHashes` ([Accepted account builds](README.md#accepted-account-builds)), and the operator must be the smart account itself. After a successful simulation, the kit checks the `upgrade` root and throws `SmartAccountInvalidInput` (7003) when its hash or operator fails one of these requirements. An initial simulation failure, such as a malformed argument or a hash whose WASM is not uploaded, throws `SmartAccountTransactionSimulationFailed` (5001) before this check. For a hash outside the accepted list, the message reads:

```text
newWasmHash <hex> is not in `acceptedWasmHashes`, so the SDK would refuse to connect to the wallet after the upgrade
```

[`signAuthEntry`](#signauthentry) and [`signEd25519AuthDigest`](#signed25519authdigest) of `OZExternalSignerManager` produce signatures, and `signAuthEntry` and `addRawSignatureMapEntry` of [`OZSmartAccountAuth`](#ozsmartaccountauth) attach a supplied signature or map entry. None of the four checks whether the entry changes the smart account; the signing pipelines of the kit make that check.

The example upgrades the connected wallet. `newWasmHash` is the hex hash of the new build's WASM, already uploaded on the configured network and listed in `acceptedWasmHashes`.

```dart
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

Future<OZTransactionResult> upgradeWallet(
  OZSmartAccountKit kit,
  String newWasmHash,
) {
  final wallet = kit.contractId!;
  return kit.transactionOperations.adminContractCall(
    target: wallet,
    targetFn: 'upgrade',
    targetArgs: <XdrSCVal>[
      XdrSCVal.forBytes(Util.hexToBytes(newWasmHash)), // new_wasm_hash
      XdrSCVal.forAddressStrKey(wallet), // operator: the smart account itself
    ],
  );
}
```

#### executeAndSubmit

```dart
Future<OZTransactionResult> executeAndSubmit({
  required String target,
  required String targetFn,
  List<XdrSCVal> targetArgs = const <XdrSCVal>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
  dio.CancelToken? cancelToken,
}) async
```

Executes a contract call through the smart account's `execute(target, target_fn, target_args)` entry point. The smart account becomes the direct invoker of the target contract, which is required by contracts that check their caller (for example policy contracts that verify the smart account is the caller).

The auth context is `CallContract(smartAccountAddress)`, so only `Default` rules, or rules targeting the smart account address explicitly, match. For external-contract calls with contract-specific rules use `contractCall` instead.

It signs on the admin path, with `execute` as the one wallet change of the authorization tree; see [`adminContractCall`](#admincontractcall). Passing the connected wallet as `target` fails the simulation with `SmartAccountTransactionSimulationFailed` (5001), because Soroban prohibits contract re-entry. To change the wallet, use the matching manager method, or submit the wallet function directly through `adminContractCall`.

#### submit

```dart
Future<OZTransactionResult> submit({
  required XdrHostFunction hostFunction,
  required List<XdrSorobanAuthorizationEntry> auth,
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
  dio.CancelToken? cancelToken,
}) async
```

Low-level submission. Accepts a pre-built host function and handles the full authorisation lifecycle: simulation, auth-entry extraction, context-rule resolution, WebAuthn signing, re-simulation for accurate resource fees, source-account or deployer signing as required, relayer-or-RPC dispatch, and on-chain polling.

It signs on the generic path that `transfer` and `contractCall` use, so it refuses a host function whose simulation holds a wallet change; see [`adminContractCall`](#admincontractcall). Use it directly for a host function that the higher-level methods do not build. Supplied `auth` entries go into the first simulation; the kit signs the entries of the connected smart account that the simulation returns.

#### fundWallet

```dart
Future<String> fundWallet({
  required String nativeTokenContract,
  OZSubmissionMethod? forceMethod,
  dio.CancelToken? cancelToken,
}) async
```

Funds the connected smart-account wallet on testnet using Friendbot. Creates a temporary keypair, funds it via Friendbot, transfers all but `OZConstants.friendbotReserveXlm` to the smart account using the native-token contract, and returns the amount funded as a decimal XLM string. The transfer goes through the RPC with the temporary account as source and fee payer, also when a relayer is configured; `forceMethod: OZSubmissionMethod.relayer` sends it through the relayer.

**Throws:** `SmartAccountValidationException.invalidAddress` for malformed `nativeTokenContract`; `SmartAccountInvalidInput` (7003) when the simulated transfer through `nativeTokenContract` holds a wallet change, see [`adminContractCall`](#admincontractcall); `SmartAccountTransactionSubmissionFailed` (5003) before any request when the kit's network is not testnet; `SmartAccountTransactionException` on any step failure.

### Result Types

#### OZTransactionResult

```dart
class OZTransactionResult {
  const OZTransactionResult({
    required bool success,
    String? hash,
    int? ledger,
    String? error,
  });

  final bool success;
  final String? hash;
  final int? ledger;
  final String? error;
}
```

- `success`: Whether the transaction succeeded.
- `hash`: Transaction hash when submission succeeded.
- `ledger`: Ledger number where the transaction was confirmed.
- `error`: Error message when `success` is `false`.

#### OZResolveContextRuleIds (typedef)

```dart
typedef OZResolveContextRuleIds = Future<List<int>> Function(
  XdrSorobanAuthorizationEntry entry,
  int index,
);
```

Optional callback invoked during signing for each authorisation entry that matches the connected smart account. Receives the entry and its index in the auth-entries list and returns the context-rule IDs to use for the entry. When no callback is supplied the SDK auto-resolves the rule IDs from the connected signer and the active context rules.

Automatic resolution picks one rule for each invocation context of the entry. It reads the rules through `listContextRules`, which scans the rule IDs lower than `maxContextRuleScanId`. It considers the rules whose type matches the context and leaves out every rule whose `validUntil` lies before the latest ledger. `listContextRules` still returns such rules. The signers that sign are the connected passkey, or the `selectedSigners` when that list is not empty.

- When exactly one rule remains, automatic resolution uses it, whatever its signers.
- When several rules remain, three steps compare them with the signers that sign. First: a rule whose signers are exactly those signers. Second: a rule without policies whose signers are all among those signers. The first of these two steps that leaves exactly one rule decides. Third, when the second step finds no rule and at least one signer signs: among the rules with policies, a Default rule included, the one whose signers include every signer that signs. Its policies decide on chain whether those signers suffice.
- A Default rule matches any operation. Each of the first two steps prefers rules for a specific context over a Default rule that qualifies with them, then checks whether exactly one rule remains.

Provide a callback when automatic resolution cannot choose one rule or to bypass auto-resolution. A call that names an expired rule through the callback fails in the contract with 3002 `UnvalidatedContext`.

When automatic resolution cannot choose, signing throws `SmartAccountInvalidInput` before the SDK submits the transaction. The message names the context in the printed form of [`OZContextRuleType`](#ozcontextruletype-sealed). When no rule for the context remains, the message reads:

```text
Invalid input for contextRuleIds: No context rule matches <context>. Add a rule for this context type or a Default rule.
```

The account then needs a rule for the context or a Default rule that has not expired. When such a rule has an ID the scan does not reach, raise `maxContextRuleScanId` or pass the ID through the callback. When automatic resolution left out expired rules for the context, the message continues with `Automatic resolution left out the rules that expired before ledger <ledger>: <ids>.`

When several rules remain and no step leaves exactly one, the message reads as follows; pass the rule IDs through `resolveContextRuleIds`:

```text
Invalid input for contextRuleIds: Unable to resolve a unique context rule for <context>. Pass the rule IDs through resolveContextRuleIds. Matched <n> rules: <ids>.
```

#### OZSubmissionMethod

```dart
enum OZSubmissionMethod {
  relayer,
  rpc,
}
```

- `relayer`: Submit via the configured relayer. Fails when no relayer is configured.
- `rpc`: Submit directly via Soroban RPC, with the deployer as source account and fee payer.

Without `forceMethod`, the kit uses the relayer when `relayerUrl` is set and the RPC otherwise. The relayer receives the host function and the signed authorization entries ([`send`](#send)), or, when an entry has source-account credentials, the transaction signed by the deployer ([`sendXdr`](#sendxdr)). Reads and the first simulation run from a placeholder source account and need no deployer account. Wallet deployment and [`fundWallet`](#fundwallet) follow their own sections.

A deployer without a usable secret never sources a transaction: the shared default deployer ([`createDefaultDeployer`](#createdefaultdeployer)), whose secret anyone can derive, a [`deployerSigner`](#ozdeployersigner), and a `deployerKeypair` without a secret. With one of them, every submission of `OZTransactionOperations`, `OZMultiSignerManager`, `OZSignerManager`, `OZPolicyManager` and `OZContextRuleManager` that would send a transaction through the RPC or to `sendXdr` throws `SmartAccountTransactionSubmissionFailed` (5003), with one of these messages:

```text
Transaction submission failed: The shared default deployer, whose key is public, <G...> cannot source or pay a transaction. Use a relayer or a `deployerKeypair` with its secret.
Transaction submission failed: The `deployerSigner` deployer <G...> cannot source or pay a transaction. Use a relayer or a `deployerKeypair` with its secret.
Transaction submission failed: The deployer without a secret <G...> cannot source or pay a transaction. Use a relayer or a `deployerKeypair` with its secret.
```

The call throws after its input checks and before any passkey or external signer is asked. Through the RPC, or with `forceMethod: OZSubmissionMethod.relayer` and no relayer configured, it throws before any request; for `sendXdr`, after the simulation.

Your own `deployerKeypair` sources the transactions sent through the RPC or to `sendXdr`; it pays the fee on the RPC route, and the relayer pays for `sendXdr`. When its account does not exist, the call throws `SmartAccountTransactionSubmissionFailed` (5003) after signing:

```text
Transaction submission failed: The fee-paying source account <G...> must exist on-chain to submit this transaction. Use a relayer (fee sponsoring) so a sponsor account sources fees, or configure a dedicated `deployerKeypair` you control and fund that account.
```

---

## Credential Management

### OZCredentialManager

Manages the lifecycle of stored smart-account credentials (WebAuthn passkeys). Accessed via `kit.credentialManager`.

Credential state machine:

- `pending` or `failed` → `createWallet` or `deployPendingCredential` with `autoSubmit: true`, and the network confirms the wallet creation → `deployed` with the wallet's birth WASM hash in `birthWasmHash`, which records that this device approved the wallet.
- `pending` or `failed` → building or submitting the deployment fails, or it fails on chain → `failed` (with `deploymentError`, and `deploymentTransactionHash` after an on-chain failure).
- `pending` or `failed` → the confirmation times out or the check of the confirmed transaction fails → `pending` (with `deploymentError` and `deploymentTransactionHash`), because the network may still create the wallet.
- `pending`, `failed` or `occupied` → a verified `connectWallet` with this credential ID or its passkey → `deployed` with `birthWasmHash`.
- [`sync`](#sync), for a credential of the passkey a wallet was created with that this device has not approved: a creation that verifies returns a `failed` or `occupied` credential to `pending`. A creation that fails the check → `occupied`. It fails when it used a deployer or build outside the accepted lists, or a constructor other than one WebAuthn signer of the configured verifier with accepted policies. It also fails when it names another passkey as signer.
- [`sync`](#sync), for a passkey added on this device whose credential holds the wallet's birth build: a rule that holds the passkey → `deployed`. When the wallet exists, the rule does not hold the passkey, and the stored addition transaction failed, a credential that is neither approved nor already `failed` → `failed`.
- [`deleteCredential`](#deletecredential) runs `sync` first and removes the credential only when that check allows it.

The credential of a wallet this device approved lets later connects on this device skip the creation check. A deployment that the app submits itself and a successful `deployPendingCredential` call with `autoSubmit: false` keep the credential and its status. A call canceled through `cancelToken` keeps them too, apart from a status update that had already started. In `createWallet` and `deployPendingCredential`, marking a credential `failed` or `pending` is best effort: a failed storage write leaves the stored entry as it was and does not change the result of the call. A canceled `createWallet` or `deployPendingCredential` call still ends with the cancellation error described under the `cancelToken` of [`createWallet`](#createwallet).

#### createPendingCredential

```dart
Future<OZStoredCredential> createPendingCredential({
  required String credentialId,
  required Uint8List publicKey,
  required String contractId,
  String? nickname,
  List<String>? transports,
  String? deviceType,
  bool? backedUp,
}) async
```

Creates a credential with `deploymentStatus = pending` and `isPrimary = false`. Validates that `publicKey` is an uncompressed point (65 bytes, `0x04` prefix) on the P-256 curve, that `credentialId` is Base64URL, and that no credential with the same ID exists, padded or unpadded. The ID is stored unpadded.

Throws `SmartAccountValidationException.invalidInput`, `SmartAccountCredentialException.alreadyExists`, `SmartAccountStorageException.writeFailed`.

#### saveCredential

```dart
Future<OZStoredCredential> saveCredential({
  required String credentialId,
  required Uint8List publicKey,
  String? nickname,
  String? contractId,
}) async
```

Persists a credential with `deploymentStatus = pending` and `isPrimary = false`, replacing an existing credential with the same ID. A stored credential with status `deployed` and a `birthWasmHash` is kept: the call throws `SmartAccountCredentialAlreadyExists` (3002). A public key off the P-256 curve or a credential ID that is not Base64 throws `SmartAccountInvalidInput` (7003). Deployment metadata (`transports`, `deviceType`, `backedUp`) is not retained. A `null` `contractId` is stored as the empty string.

#### sync

```dart
Future<bool> sync(String credentialId) async
```

Returns whether the credential's passkey is a signer of its wallet, checked by the credential's kind, and keeps the credential (status changes: [credential state machine](#ozcredentialmanager)). For the wallet's birth signer it verifies the wallet's creation, or reads rule 0 when this device approved the wallet. For a passkey added to a wallet it reads the stored context rule. Any other credential gives `false`. A check that cannot finish emits `OZSmartAccountEventCredentialSyncFailed`, then throws and leaves the credential unchanged.

Throws `SmartAccountCredentialException.notFound` when the credential is absent from storage; `SmartAccountStorageException.readFailed` on storage failure; `SmartAccountWalletProvenanceUnverified` (2006) when the wallet's creation cannot be verified; `SmartAccountWalletIndexerBehind` (2008) when the indexer has not caught up; the error of a failed request.

#### syncAll

```dart
Future<OZSyncResult> syncAll() async
```

Runs `sync` against every stored credential and returns an `OZSyncResult` with the outcome of each credential, the errors of the syncs that threw, and the counts per outcome. It continues past a credential whose sync throws.

#### deleteCredential

```dart
Future<void> deleteCredential({required String credentialId}) async
```

Runs `sync` first and deletes the credential only when `sync` returns `false`. When `sync` throws, the call throws that error and keeps the credential. The exception is `SmartAccountWalletProvenanceUnverified` with a permanent reason (`reason.isPermanent`): the call then deletes the credential, because that wallet's creation can never be verified. Emits `OZSmartAccountEventCredentialDeleted` on success.

Throws `SmartAccountCredentialException.notFound`, `SmartAccountCredentialException.invalid` (3003, when `sync` returns `true`), the error of a `sync` that throws, `SmartAccountStorageReadFailed` (8001) when the credential cannot be read, with a message that names `clearAll` as the remedy, and `SmartAccountStorageException` when the deletion fails.

#### getCredential

```dart
Future<OZStoredCredential?> getCredential(String credentialId) async
```

Returns the stored credential or `null` when not present.

#### getCredentialsByContract

```dart
Future<List<OZStoredCredential>> getCredentialsByContract(String contractId) async
```

Returns all stored credentials whose `contractId` equals the supplied value.

#### getAllCredentials

```dart
Future<List<OZStoredCredential>> getAllCredentials() async
```

Returns every stored credential.

#### getForConnectedWallet

```dart
Future<List<OZStoredCredential>> getForConnectedWallet() async
```

Returns all credentials whose `contractId` matches `kit.contractId`. Returns an empty list when no wallet is connected. `createWallet` and `deployPendingCredential` with `autoSubmit: false` leave the kit's connection as it is. Read the new wallet's credential with [`getCredential`](#getcredential) instead. The connect to the new wallet keeps the credential and approves it (see the [credential state machine](#ozcredentialmanager)).

#### getPendingCredentials

```dart
Future<List<OZStoredCredential>> getPendingCredentials() async
```

Returns every stored credential whose `deploymentStatus` is `pending`, `failed` or `occupied`. Useful for surfacing wallets that still need attention (retry, sync, or delete).

#### updateNickname

```dart
Future<void> updateNickname(String credentialId, String? nickname) async
```

Updates the credential's nickname. Throws `SmartAccountCredentialException.notFound` when the credential is absent.

#### clearAll

```dart
Future<void> clearAll() async
```

Removes every credential and the session from storage and ends the kit's connection, emitting `OZSmartAccountEventWalletDisconnected` when a wallet was connected. It clears the session and ends the connection also when clearing the credentials fails, then throws. Irreversible; intended for account-deletion or reset flows.

### OZSyncResult

```dart
class OZSyncResult {
  const OZSyncResult({
    required int deployed,
    required int pending,
    required int failed,
    int occupied = 0,
    int signerAbsent = 0,
    int notApplicable = 0,
    Map<String, OZCredentialSyncOutcome> outcomes = const {},
    Map<String, Object> errors = const {},
  });

  final int deployed;
  final int pending;
  final int failed;
  final int occupied;
  final int signerAbsent;
  final int notApplicable;
  final Map<String, OZCredentialSyncOutcome> outcomes;
  final Map<String, Object> errors;
}

enum OZCredentialSyncOutcome {
  deployed,
  pending,
  failed,
  occupied,
  signerAbsent,
  notApplicable,
  error,
}
```

- `deployed`: Number of credentials whose passkey is a signer of their wallet.
- `pending`, `failed`, `occupied`: Number of credentials with that status after the sync.
- `signerAbsent`: Number of credentials with status `deployed` whose passkey the sync did not find as a signer of their wallet.
- `notApplicable`: Number of credentials of neither kind, which the sync does not check.
- `outcomes`: The outcome per credential ID; `error` marks a sync that threw.
- `errors`: The error per credential ID whose sync threw.

---

## Signer Types

`OZSmartAccountSigner` is the central signer abstraction. It identifies *who* may authorise a transaction under a context rule and appears across the API: rule signer lists, [`removeSignerBySigner`](#removesignerbysigner), weighted-threshold maps (`Map<OZSmartAccountSigner, int>`), the auth-payload `signers` map, and the [`OZSmartAccountBuilders`](#ozsmartaccountbuilders) signer helpers.

### OZSmartAccountSigner (sealed)

```dart
sealed class OZSmartAccountSigner {
  const OZSmartAccountSigner();

  XdrSCVal toScVal();
  String get uniqueKey;
}
```

Base type with two concrete arms: [`OZDelegatedSigner`](#ozdelegatedsigner) and [`OZExternalSigner`](#ozexternalsigner).

- `toScVal()`: Converts the signer to its on-chain `XdrSCVal` representation for contract calls. Throws `SmartAccountValidationException.invalidInput` when the underlying address or key data cannot be encoded.
- `uniqueKey`: Stable identifier used for deduplication. Delegated signers yield `"delegated:<address>"`; external signers yield `"external:<verifierAddress>:<keyDataHex>"` (lowercase hex of the key data).

### OZDelegatedSigner

```dart
final class OZDelegatedSigner extends OZSmartAccountSigner {
  OZDelegatedSigner(String address);

  final String address;
}
```

A delegated signer using a Soroban address with the built-in `require_auth` verification mechanism. `address` is a Stellar account ID (`G…`) or contract ID (`C…`). The constructor throws `SmartAccountValidationException.invalidAddress` when the address is neither a valid account ID nor a valid contract ID.

`toScVal()` returns `Vec([Symbol("Delegated"), Address(address)])`.

### OZExternalSigner

```dart
final class OZExternalSigner extends OZSmartAccountSigner {
  OZExternalSigner(String verifierAddress, Uint8List keyData);

  final String verifierAddress;
  final Uint8List keyData;

  static OZExternalSigner webAuthn({
    required String verifierAddress,
    required Uint8List publicKey,
    required Uint8List credentialId,
  });

  static OZExternalSigner ed25519({
    required String verifierAddress,
    required Uint8List publicKey,
  });
}
```

An external signer that delegates signature verification to a Soroban verifier contract, enabling non-native schemes such as WebAuthn (secp256r1) and Ed25519.

- `verifierAddress`: Contract address (`C…`) of the signature verifier.
- `keyData`: Public-key bytes plus any additional authentication data (for WebAuthn this is `publicKey || credentialId`). Copied defensively on construction.

The unnamed constructor throws `SmartAccountValidationException.invalidAddress` when `verifierAddress` is not a valid contract ID, and `SmartAccountValidationException.invalidInput` when `keyData` is empty.

`toScVal()` returns `Vec([Symbol("External"), Address(verifierAddress), Bytes(keyData)])`.

**Static factories:**

- `webAuthn({required verifierAddress, required publicKey, required credentialId})`: Builds a WebAuthn signer. `publicKey` must be exactly `SmartAccountConstants.secp256r1PublicKeySize` (65) bytes starting with `SmartAccountConstants.uncompressedPubkeyPrefix` (`0x04`), and `credentialId` must be non-empty; the resulting `keyData` is `publicKey || credentialId`. Throws `SmartAccountValidationException.invalidInput` when any precondition fails.
- `ed25519({required verifierAddress, required publicKey})`: Builds an Ed25519 signer. `publicKey` must be exactly `SmartAccountConstants.ed25519PublicKeySize` (32) bytes; `keyData` is the public key itself. Throws `SmartAccountValidationException.invalidInput` when the length is wrong.

`OZExternalSigner` uses constant-time byte equality across `verifierAddress` and `keyData`, with a content-derived `hashCode`, so logically equal signers compare and hash equally.

---

## Signer Management

### OZSignerManager

Manages signers attached to context rules. Accessed via `kit.signerManager`. See [Signer Types](#signer-types) for the `OZSmartAccountSigner` hierarchy these methods operate on.

Each context rule may carry up to `OZConstants.maxSigners` signers (15), and each external signer's key data (for a passkey: the 65-byte public key plus the credential ID) may be at most `OZConstants.maxExternalKeySize` (256) bytes; both limits are validated client-side before submission. The signer manager supports three signer kinds:

- WebAuthn passkeys (secp256r1 via the WebAuthn verifier contract).
- Delegated signers (Stellar accounts authorizing through Soroban's native `require_auth`).
- Ed25519 signers (32-byte Ed25519 keys verified by a deployed Ed25519 verifier contract).

Every state-changing method accepts an optional `List<OZSelectedSigner>`; an empty list (the default) routes through the single-signer pipeline that authorises with the connected passkey, while a non-empty list routes through the multi-signer pipeline of `OZMultiSignerManager`. Both pipelines sign these calls on the [admin signing path](#admincontractcall).

#### addNewPasskeySigner

```dart
Future<OZAddPasskeySignerResult> addNewPasskeySigner({
  required int contextRuleId,
  required String userName,
  List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
}) async
```

Registers a new WebAuthn passkey and adds it as a signer to `contextRuleId` in one flow. It needs a wallet connected with a passkey for which this device approved that wallet, and a `contextRuleId` that exists; both are checked before the registration prompt. On a connection made with `connectToContract` it throws `SmartAccountInvalidInput` (7003); [`addPasskey`](#addpasskey) adds a passkey there. When this device did not approve the wallet for the connected passkey, it throws `SmartAccountWalletOwnershipUnverified` (2007), and for a missing rule `SmartAccountInvalidInput` (7003). The registered key is read as `SmartAccountUtils.extractPublicKeyFromRegistration` reads it.

The call saves the new passkey's credential as `pending` with the rule ID and the wallet's birth WASM hash, emits `OZSmartAccountEventCredentialCreated`, and adds the transaction hash once known. When the transaction's outcome is known, the kit reads the rule, because a repeated addition of a signer that is already in the rule fails on chain. A rule that holds the passkey approves the credential, also after a failed transaction. Otherwise a failed transaction marks it `failed` and a successful one leaves it `pending`. A refused or unsent transaction marks it `failed`. An unknown outcome leaves it `pending`: a polling timeout returns `success: false` with the hash, and a thrown send or failed polling throws. [`sync`](#sync) or a connect approves the credential once the rule holds the passkey. With the shared default deployer, the [`OZSubmissionMethod`](#ozsubmissionmethod) refusal comes before the registration on the RPC route and after it for `sendXdr`.

Provider `WebAuthnException`s pass through unchanged, including `WebAuthnCancelled` when the user dismisses the registration prompt. Other registration failures throw `WebAuthnRegistrationFailed`.

Returns an `OZAddPasskeySignerResult` carrying the new credential ID, the 65-byte uncompressed public key, and the on-chain `OZTransactionResult`.

#### confirmPasskeySigner

```dart
Future<OZStoredCredential> confirmPasskeySigner({
  required String credentialId,
  int? contextRuleId,
});
```

Approves on this device a passkey that is already a signer of the connected wallet, such as one added on another device, and returns its approved credential. It needs a wallet connected with a passkey for which this device approved that wallet. It reads rule `contextRuleId`, or every rule below `maxContextRuleScanId`, verifies a fresh assertion of the passkey, and sends no transaction. Until then, `connectWallet` with such a passkey on this device throws `SmartAccountWalletNotFound` (2003), whose message names this method.

Throws `SmartAccountWalletNotConnected`; `SmartAccountInvalidInput` (7003) for an invalid `credentialId`, on a connection without passkey, for the wallet's birth signer, for several signers with this credential ID, and for a signer of another verifier; `SmartAccountWalletOwnershipUnverified` (2007) when this device did not approve the wallet for the connected passkey or the verifier refuses the assertion; `WebAuthnNotSupported` without a WebAuthn provider; `SmartAccountSignerNotFound` when no unexpired rule holds the passkey.

#### addPasskey

```dart
Future<OZTransactionResult> addPasskey({
  required int contextRuleId,
  required Uint8List publicKey,
  required Uint8List credentialId,
  List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
}) async
```

Adds a previously-registered WebAuthn passkey as a signer to `contextRuleId`. Validates that `publicKey` is exactly 65 bytes starting with `0x04` and that `credentialId` is non-empty, constructs an `OZExternalSigner.webAuthn` against `config.webauthnVerifierAddress`, and submits the signer-addition transaction.

#### addDelegated

```dart
Future<OZTransactionResult> addDelegated({
  required int contextRuleId,
  required String address,
  List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
}) async
```

Adds a Stellar account (`G…`) as a delegated signer to `contextRuleId`. It refuses a contract address, because a contract delegate can let anyone authorize the account (GHSA-jpg9-m7w4-c7wc).

**Throws:** `SmartAccountInvalidInput` when `address` is the wallet itself or the shared default deployer; `SmartAccountInvalidAddress` for any other address that is not a `G…` address.

#### addEd25519

```dart
Future<OZTransactionResult> addEd25519({
  required int contextRuleId,
  required String verifierAddress,
  required Uint8List publicKey,
  List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
}) async
```

Adds an Ed25519 signer to `contextRuleId`. Validates that `verifierAddress` is a contract address and that `publicKey` is exactly 32 bytes.

#### removeSigner

```dart
Future<OZTransactionResult> removeSigner({
  required int contextRuleId,
  required int signerId,
  List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
}) async
```

Removes a signer from `contextRuleId` by its on-chain signer ID.

The contract rejects removing the last signer from a rule that has no policies. Callers must ensure either at least one signer remains or that policies provide an authorisation path.

#### removeSignerBySigner

```dart
Future<OZTransactionResult> removeSignerBySigner({
  required int contextRuleId,
  required OZSmartAccountSigner signer,
  List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
}) async
```

Removes a signer from `contextRuleId` by matching the [`OZSmartAccountSigner`](#signer-types) value. Fetches the rule, parses it, finds the matching signer index via `OZSmartAccountBuilders.signersEqual`, and delegates to the ID-based `removeSigner`. Throws `SmartAccountValidationException.invalidInput` when the signer is not on the rule.

### Result Types

#### OZAddPasskeySignerResult

```dart
class OZAddPasskeySignerResult {
  const OZAddPasskeySignerResult({
    required String credentialId,
    required Uint8List publicKey,
    required OZTransactionResult transactionResult,
  });

  final String credentialId;
  final Uint8List publicKey;
  final OZTransactionResult transactionResult;
}
```

---

## Multi-Signer Operations

### OZMultiSignerManager

Manages multi-signature smart-account operations. Accessed via `kit.multiSignerManager`.

For each auth entry, every `OZSelectedSignerPasskey` signs first, then every `OZSelectedSignerWallet`, then every `OZSelectedSignerEd25519`, each kind in list order. Dismissing a passkey prompt throws `WebAuthnCancelled`; remaining signers are not prompted. Each `OZSelectedSignerPasskey` triggers one WebAuthn authentication prompt; each `OZSelectedSignerWallet` signs via the configured `OZExternalWalletAdapter`; each `OZSelectedSignerEd25519` calls `OZExternalSignerManager.signEd25519AuthDigest(...)` using the signing source registered for that `(verifierAddress, publicKey)` pair. The connected passkey is not added implicitly; include an `OZSelectedSignerPasskey` referencing it when it should sign.

The code check of [OZTransactionOperations](#oztransactionoperations) runs here too, with the same errors, before the kit asks the first signer.

Every multi-signer method requires a non-null `keyData` on each `OZSelectedSignerPasskey`, the connected passkey included, and throws `SmartAccountInvalidInput` before any prompt or request when one lacks it.

#### multiSignerTransfer

```dart
Future<OZTransactionResult> multiSignerTransfer({
  required String tokenContract,
  required String recipient,
  required String amount,
  int? decimals,
  required List<OZSelectedSigner> selectedSigners,
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
}) async
```

SEP-41 transfer signed by the explicit list of signers in `selectedSigners`. The decimal `amount` is converted to the token's base units, then the `transfer(from, to, amount)` host function is built and signed on the generic multi-signer path that `submitWithMultipleSigners` uses. `decimals` is the token decimal scale used to convert `amount`; when `null` (default), the token's on-chain `decimals()` is fetched via `fetchTokenDecimals`.

#### multiSignerContractCall

```dart
Future<OZTransactionResult> multiSignerContractCall({
  required String target,
  required String targetFn,
  List<XdrSCVal> targetArgs = const <XdrSCVal>[],
  required List<OZSelectedSigner> selectedSigners,
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
}) async
```

Calls an arbitrary function on an external contract directly, with multi-signer authorisation. Authorisation runs against the [context rule that the SDK resolves](#ozresolvecontextruleids-typedef) for the call or that `resolveContextRuleIds` supplies. It refuses every wallet change, including a nested one such as a wallet function that the target contract calls, with `SmartAccountInvalidInput` (7003) before the kit asks a signer. To change the wallet, submit the wallet function directly through [`multiSignerAdminContractCall`](#multisigneradmincontractcall).

#### multiSignerAdminContractCall

```dart
Future<OZTransactionResult> multiSignerAdminContractCall({
  required String target,
  required String targetFn,
  List<XdrSCVal> targetArgs = const <XdrSCVal>[],
  required List<OZSelectedSigner> selectedSigners,
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
})
```

The multi-signer form of [`adminContractCall`](#admincontractcall): it signs a wallet change on the admin path under the same rules. `selectedSigners` names the signers as for `multiSignerContractCall`.

#### multiSignerExecuteAndSubmit

```dart
Future<OZTransactionResult> multiSignerExecuteAndSubmit({
  required String target,
  required String targetFn,
  List<XdrSCVal> targetArgs = const <XdrSCVal>[],
  required List<OZSelectedSigner> selectedSigners,
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
}) async
```

Executes a contract call through the smart account's `execute()` entry point with multi-signer authorisation. It signs on the admin path, with `execute` as the one wallet change of the authorization tree; see [`adminContractCall`](#admincontractcall). Passing the connected wallet as `target` fails the simulation with `SmartAccountTransactionSimulationFailed` (5001), because Soroban prohibits contract re-entry. To change the wallet, use the matching manager method, or submit the wallet function directly through [`multiSignerAdminContractCall`](#multisigneradmincontractcall).

#### submitWithMultipleSigners

```dart
Future<OZTransactionResult> submitWithMultipleSigners({
  required XdrHostFunction hostFunction,
  required List<OZSelectedSigner> selectedSigners,
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
}) async
```

Shared low-level multi-signer signing pipeline. It validates the complete signer set and simulates the host function to discover authorization entries. It signs every matching entry with every supplied signer (passkey signatures via WebAuthn, wallet and Ed25519 signatures via `kit.externalSigners`). It re-simulates so the resource fees reflect the real signature payload size, then submits through the relayer or the RPC. It signs on the generic multi-signer path that `multiSignerTransfer` and `multiSignerContractCall` use, so it refuses a host function whose simulation holds a wallet change; see [`adminContractCall`](#admincontractcall).

---

## External Signer Management

### OZExternalSignerManager

Manager for non-passkey signers used by multi-signer smart-account operations. Coordinates Stellar account signers that originate from Ed25519 secret keys (memory-only) or from external wallet connections through an `OZExternalWalletAdapter`, and Ed25519 external signers identified by a `(verifierAddress, publicKey)` tuple.

The kit constructs one `OZExternalSignerManager` at creation time, injecting the wallet and Ed25519 adapters from the config, and exposes it as `kit.externalSigners`. Access this instance to register in-memory keys at runtime or inspect registered signers. The manager can also be instantiated directly when needed outside a kit context.

```dart
OZExternalSignerManager({
  required String networkPassphrase,
  OZExternalWalletAdapter? walletAdapter,
  OZExternalEd25519SignerAdapter? ed25519Adapter,
})
```

**Constructor parameters** (stored internally; not exposed as readable properties):

- `networkPassphrase`: Network passphrase used when delegating to `walletAdapter`.
- `walletAdapter`: Optional external-wallet adapter. When `null`, only keypair-backed wallet signers are supported.
- `ed25519Adapter`: Optional adapter for out-of-process Ed25519 signing. Takes adapter-first precedence over in-memory keypairs when set.

#### hasWalletAdapter

```dart
bool get hasWalletAdapter
```

`true` when an external-wallet adapter is configured.

#### addFromSecret

```dart
Future<String> addFromSecret(String secretKey) async
```

Adds an Ed25519 keypair signer derived from `secretKey`. The keypair is held in memory only and never persisted. Returns the derived G-address. When a signer with the same address already exists, the keypair entry takes precedence.

Throws `SmartAccountSignerException.invalid` when the secret key is invalid.

#### canSignFor

```dart
Future<bool> canSignFor(String address) async
```

`true` when any managed signer (keypair or wallet) can sign for `address`. Keypair signers are checked first.

#### get

```dart
Future<OZExternalSignerInfo?> get(String address) async
```

Returns the signer info for `address`, preferring keypair entries over wallet entries.

#### getAll

```dart
Future<List<OZExternalSignerInfo>> getAll() async
```

Lists every managed signer. Keypair signers come first; wallet signers whose addresses overlap with keypair signers are skipped.

#### hasSigners

```dart
Future<bool> hasSigners() async
```

`true` when at least one signer is registered.

#### signAuthEntry

```dart
Future<OZSignAuthEntryResult> signAuthEntry(
  String address,
  String authEntry,
) async
```

Signs an authorisation-entry preimage for `address`. For keypair signers the base64-encoded preimage is decoded, SHA-256-hashed, and signed with the in-memory Ed25519 keypair. For wallet signers the call is delegated to `OZExternalWalletAdapter.signAuthEntry`. Keypair signers take precedence over wallet signers for the same address. It does not check whether the entry changes the smart account; the signing pipelines of the kit make that check.

Throws `SmartAccountSignerException.notFound` when no signer is available for `address`; `SmartAccountTransactionException.signingFailed` on signing failure.

#### remove

```dart
Future<void> remove(String address) async
```

Removes the signer registered for `address`. Removes the keypair entry and asks the wallet adapter to release per-address state via `disconnectByAddress`.

#### removeAll

```dart
Future<void> removeAll() async
```

Removes every managed signer. Clears the keypair map, all Ed25519 keypair registrations, and disconnects every external wallet connection via `OZExternalWalletAdapter.disconnect`. The `ed25519Adapter` is immutable and is not affected by this call.

---

### Ed25519 Signing

The following methods and types support Ed25519 external signers identified by a `(verifierAddress, publicKey)` tuple. They complement the wallet-based signing methods above. See also [`OZSelectedSignerEd25519`](#ozselectedsignered25519) for how to reference these signers in multi-signer calls.

#### addEd25519FromRawKey

```dart
Uint8List addEd25519FromRawKey({
  required Uint8List secretKeyBytes,
  required String verifierAddress,
})
```

Derives an Ed25519 keypair from raw 32-byte seed material and registers it in memory under the `(verifierAddress, publicKey)` tuple. The keypair is never persisted to storage; it is cleared when `removeEd25519(...)` is called or when `removeAll()` runs.

If a keypair is already registered for the same tuple, it is silently overwritten.

For hardware wallets, HSMs, or remote signing services, supply an `OZExternalEd25519SignerAdapter` via `config.externalEd25519Adapter` at kit construction — the raw secret never enters process memory.

**Parameters:**

- `secretKeyBytes`: Exactly 32 bytes of raw Ed25519 seed material. This is not a Stellar S-strkey; it is the raw seed.
- `verifierAddress`: C-strkey of the Ed25519 verifier contract under which this key is registered on-chain.

**Returns:** The derived 32-byte Ed25519 public key as a `Uint8List`. Pass this as the `publicKey` argument of `OZSelectedSignerEd25519(verifierAddress: ..., publicKey: ...)` to route multi-signer signing through this keypair.

**Throws:** `SmartAccountValidationException.invalidInput` when `secretKeyBytes` is not exactly 32 bytes. `SmartAccountSignerException.invalid` when keypair construction fails.

```dart
import 'dart:typed_data';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

const ed25519VerifierAddress =
    'CAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAD2KM';

// 1. Construct the kit.
final config = OZSmartAccountConfig(
  rpcUrl: 'https://soroban-testnet.stellar.org',
  networkPassphrase: 'Test SDF Network ; September 2015',
  accountWasmHash:
      '86b49fe03f7df0ad1c2a28bd8361b923ab57096e09f397f92f0c00ae3bd06d28',
  webauthnVerifierAddress:
      'CB26VN37RCVNTHJZDEPK6IRO2MMTS3Z2IEO5JD5BINY2OOJ5KKJG7NKY',
  // This build is not in the built-in digest scheme table.
  authDigestSchemes: const <String, OZAuthDigestScheme>{
    '86b49fe03f7df0ad1c2a28bd8361b923ab57096e09f397f92f0c00ae3bd06d28':
        OZAuthDigestScheme.legacyConcat,
  },
);
final kit = OZSmartAccountKit.create(config: config);

// 2. Register the in-memory signing source at runtime.
// Raw 32-byte seed obtained from secure storage or a key derivation function.
final rawSeed = Uint8List.fromList([
  0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07,
  0x08, 0x09, 0x0a, 0x0b, 0x0c, 0x0d, 0x0e, 0x0f,
  0x10, 0x11, 0x12, 0x13, 0x14, 0x15, 0x16, 0x17,
  0x18, 0x19, 0x1a, 0x1b, 0x1c, 0x1d, 0x1e, 0x1f,
]);

final ed25519PublicKey = kit.externalSigners.addEd25519FromRawKey(
  secretKeyBytes: rawSeed,
  verifierAddress: ed25519VerifierAddress,
);

// 3. Pass the identifier to the multi-signer call.
final signer = OZSelectedSignerEd25519(
  verifierAddress: ed25519VerifierAddress,
  publicKey: ed25519PublicKey,
);
```

See also: [`OZSelectedSignerEd25519`](#ozselectedsignered25519).

#### canSignEd25519For

```dart
bool canSignEd25519For({
  required String verifierAddress,
  required Uint8List publicKey,
})
```

Returns `true` when a signing source is available for the given `(verifierAddress, publicKey)` tuple. Checks the adapter first (adapter-first precedence rule): if `ed25519Adapter?.canSignFor(verifierAddress, publicKey)` returns `true`, this method returns `true` without consulting the in-memory registry. Falls back to checking whether an in-memory keypair is registered for the tuple.

**Parameters:**

- `verifierAddress`: C-strkey of the Ed25519 verifier contract.
- `publicKey`: 32-byte Ed25519 public key identifying the signer slot.

**Returns:** `true` when a signing source (adapter or in-memory keypair) can sign for this tuple.

#### signEd25519AuthDigest

```dart
Future<Uint8List> signEd25519AuthDigest({
  required String verifierAddress,
  required Uint8List publicKey,
  required Uint8List authDigest,
}) async
```

Produces a 64-byte Ed25519 signature over the supplied auth digest. Resolves the signing source using adapter-first precedence: the adapter is consulted first; if it claims it can sign, it signs. Otherwise the in-memory keypair registry is used. Throws when neither source is available.

The multi-signer pipeline calls this method automatically for each `OZSelectedSignerEd25519` entry in `selectedSigners`. Direct calls are available for advanced integrations that need to produce signatures outside the pipeline. A direct call does not check whether the entry behind the digest changes the smart account; the signing pipelines of the kit make that check.

After the signing source returns the 64-byte signature, the pipeline locally verifies it against `publicKey` via `KeyPair.fromPublicKey(publicKey).verify(authDigest, signature)` before incorporating it into the authorization payload. A wrong signature throws `SmartAccountTransactionException.signingFailed`.

**Parameters:**

- `verifierAddress`: C-strkey of the Ed25519 verifier contract.
- `publicKey`: 32-byte Ed25519 public key identifying the signer slot.
- `authDigest`: 32-byte auth digest to sign, in the wallet's `OZAuthDigestScheme`: `SHA-256(signaturePayload || contextRuleIds.toXDR())` for stellar-accounts 0.7, `SHA-256(XDR(AuthDigestPreimage))` for 0.8.0.

**Returns:** 64-byte raw Ed25519 signature over `authDigest`.

**Throws:** `SmartAccountValidationException.invalidInput` (field `"selectedSigners"`) when no signing source is registered for the tuple; `SmartAccountTransactionException.signingFailed` when the adapter or in-memory keypair fails to produce a valid signature.

> **Quirk — adapter-first precedence**: when `ed25519Adapter` is set and its `canSignFor(verifierAddress, publicKey)` returns `true`, the adapter always signs, even if an in-memory keypair is also registered for the same tuple. To use only the in-memory keypair, construct the manager without supplying an `ed25519Adapter`.

> **Quirk — tuple-keyed storage**: the same 32-byte public key registered under two different verifier addresses is stored as two distinct entries. This matches the on-chain signer identity, where an `External(verifierAddress, publicKey)` entry is uniquely identified by both fields. Passing the wrong `verifierAddress` results in `SmartAccountValidationException.invalidInput` even when the public key is correct.

See also: [`OZExternalEd25519SignerAdapter`](#ozexternaled25519signeradapter), [`OZSelectedSignerEd25519`](#ozselectedsignered25519).

#### removeEd25519

```dart
void removeEd25519({
  required String verifierAddress,
  required Uint8List publicKey,
})
```

Removes the keypair registered under `(verifierAddress, publicKey)` from the in-memory registry. No-op when no keypair is registered for that tuple. The `ed25519Adapter` is not affected by this call.

**Parameters:**

- `verifierAddress`: C-strkey of the Ed25519 verifier contract.
- `publicKey`: 32-byte Ed25519 public key identifying the signer slot to remove.

---

### OZExternalEd25519SignerAdapter

```dart
abstract class OZExternalEd25519SignerAdapter {
  const OZExternalEd25519SignerAdapter();

  bool canSignFor(String verifierAddress, Uint8List publicKey);
  Future<Uint8List> signAuthDigest(Uint8List authDigest, Uint8List publicKey);
}
```

Adapter for out-of-process Ed25519 signing sources such as hardware wallets and remote signing services. Supply a conforming instance via `config.externalEd25519Adapter` at kit construction to intercept Ed25519 signing requests before the in-memory keypair registry is consulted.

`canSignFor(verifierAddress, publicKey)`:

- Called synchronously by the pipeline before every Ed25519 sign request.
- `verifierAddress` — C-strkey of the Ed25519 verifier contract.
- `publicKey` — 32-byte Ed25519 public key identifying the signer slot.
- Return `true` if and only if a subsequent `signAuthDigest(authDigest, publicKey)` call for the same key will succeed without error. The pipeline trusts this return value.

`signAuthDigest(authDigest, publicKey)`:

- Called only when `canSignFor` returned `true` for the same `publicKey`.
- `authDigest`: 32-byte digest in the wallet's `OZAuthDigestScheme`: `SHA-256(signaturePayload || contextRuleIds.toXDR())` for stellar-accounts 0.7, `SHA-256(XDR(AuthDigestPreimage))` for 0.8.0.
- `publicKey` — the same 32-byte Ed25519 public key passed to `canSignFor`.
- Returns a 64-byte raw Ed25519 signature over `authDigest`. The pipeline locally verifies the returned signature before incorporating it; a wrong signature throws `SmartAccountTransactionException.signingFailed`.
- Throws any error that prevents signing (hardware unavailable, user cancelled, etc.).

```dart
import 'dart:typed_data';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

// The client library of your hardware wallet.
abstract class HardwareWalletClient {
  bool hasSigner(Uint8List publicKey);
  Future<Uint8List> sign(Uint8List message, Uint8List publicKey);
}

class MyHardwareWalletAdapter implements OZExternalEd25519SignerAdapter {
  const MyHardwareWalletAdapter(this._wallet);

  final HardwareWalletClient _wallet;

  @override
  bool canSignFor(String verifierAddress, Uint8List publicKey) {
    // Check whether the hardware wallet holds the key for this public key.
    return _wallet.hasSigner(publicKey);
  }

  @override
  Future<Uint8List> signAuthDigest(
      Uint8List authDigest, Uint8List publicKey) async {
    // Request a 64-byte Ed25519 signature from the hardware wallet.
    return _wallet.sign(authDigest, publicKey);
  }
}

// Supply the adapter via config at kit construction.
OZSmartAccountKit createKit(HardwareWalletClient wallet) {
  final config = OZSmartAccountConfig(
    rpcUrl: 'https://soroban-testnet.stellar.org',
    networkPassphrase: 'Test SDF Network ; September 2015',
    accountWasmHash:
        '86b49fe03f7df0ad1c2a28bd8361b923ab57096e09f397f92f0c00ae3bd06d28',
    webauthnVerifierAddress:
        'CB26VN37RCVNTHJZDEPK6IRO2MMTS3Z2IEO5JD5BINY2OOJ5KKJG7NKY',
    // This build is not in the built-in digest scheme table.
    authDigestSchemes: const <String, OZAuthDigestScheme>{
      '86b49fe03f7df0ad1c2a28bd8361b923ab57096e09f397f92f0c00ae3bd06d28':
          OZAuthDigestScheme.legacyConcat,
    },
    externalEd25519Adapter: MyHardwareWalletAdapter(wallet),
  );
  return OZSmartAccountKit.create(config: config);
}
```

> **Quirk — adapter-first precedence**: the adapter always signs when `canSignFor` returns `true`, even when an in-memory keypair is registered for the same `(verifierAddress, publicKey)` pair. To use only the in-memory keypair, construct the kit without supplying an `externalEd25519Adapter`.

See also: [`OZExternalSignerManager.signEd25519AuthDigest`](#signed25519authdigest).

### Supporting types

#### OZExternalSignerInfo

```dart
class OZExternalSignerInfo {
  const OZExternalSignerInfo({
    required String address,
    required OZExternalSignerType type,
    String? walletName,
    String? walletId,
  });
}
```

- `address`: Stellar G-address.
- `type`: `keypair` or `wallet`.
- `walletName`, `walletId`: Only meaningful when `type == wallet`.

#### OZExternalSignerType

```dart
enum OZExternalSignerType { keypair, wallet }
```

---

## Context Rule Management

### OZContextRuleManager

Manages context rules on the connected smart account. Accessed via `kit.contextRuleManager`.

A context rule pairs an `OZContextRuleType` match (default, call-contract, create-contract, or create-contract from an executable reference) with a signer list and a policy list. When a transaction matches a rule, the smart account authorizes it only if the rule's signer and policy requirements are met. Per-rule limits (validated client-side before submission): at most `OZConstants.maxSigners` (15) signers, at most `OZConstants.maxPolicies` (5) policies, a rule name of at most `OZConstants.maxNameSize` (20) UTF-8 bytes, and at most `OZConstants.maxExternalKeySize` (256) bytes of key data per external signer.

Every state-changing method accepts an optional `List<OZSelectedSigner>` with the same semantics as on [OZSignerManager](#ozsignermanager): an empty list (the default) authorises with the connected passkey; a non-empty list routes through the multi-signer pipeline of `OZMultiSignerManager`. Both pipelines sign these calls on the [admin signing path](#admincontractcall).

#### addContextRule

```dart
Future<OZTransactionResult> addContextRule({
  required OZContextRuleType contextType,
  required String name,
  int? validUntil,
  required List<OZSmartAccountSigner> signers,
  Map<String, OZPolicyInstallParams> policies =
      const <String, OZPolicyInstallParams>{},
  List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
}) async
```

Adds a new context rule.

**Parameters:**

- `contextType`: The `OZContextRuleType` (default, call-contract, create-contract, or create-contract from an executable reference).
- `name`: Human-readable rule name. Must be non-empty and at most `OZConstants.maxNameSize` (20) UTF-8 bytes.
- `validUntil`: Optional expiration ledger. `null` means no expiration.
- `signers`: Signers attached to the rule. Must obey the per-rule maximum; each external signer's key data must be at most `OZConstants.maxExternalKeySize` (256) bytes.
- `policies`: Map from policy contract address to its installation parameters as an `OZPolicyInstallParams`. Use a typed subclass such as `OZSimpleThresholdPolicyParams`, or `OZRawPolicyParams` to wrap a pre-encoded `XdrSCVal` for custom policies. Validated and ordered deterministically before submission.
- `resolveContextRuleIds`: Optional callback supplying per-entry context-rule IDs. Provide a callback when automatic resolution cannot choose one rule or to bypass auto-resolution.

Throws `SmartAccountValidationException.invalidInput` when the name is empty or exceeds the byte limit, when both `signers` and `policies` are empty, or when the signer, key-data, or policy limits are exceeded. It throws the same for a Delegated signer that is the wallet itself or the shared default deployer. Throws `SmartAccountInvalidAddress` when any other Delegated signer is not a `G…` address or a policy address is malformed.

#### getContextRule

```dart
Future<XdrSCVal> getContextRule(int id) async
```

Returns the raw `XdrSCVal` for the rule with the supplied on-chain `id`. Use `listContextRules` to obtain parsed `OZParsedContextRule` objects directly.

#### getContextRulesCount

```dart
Future<int> getContextRulesCount() async
```

Returns the number of context rules on the connected smart account.

#### getAllContextRules

```dart
Future<List<XdrSCVal>> getAllContextRules({int? maxScanId}) async
```

Returns the raw `XdrSCVal` representation of the stored context rules with an ID lower than `maxScanId` (defaulting to `config.maxContextRuleScanId`), expired rules included. Iterates monotonic IDs from 0 and stops once the resolved count equals the on-chain reported rule count. It skips only a rule the contract reports missing, as for a removed rule; every other simulation failure throws `SmartAccountTransactionSimulationFailed` (5001).

#### listContextRules

```dart
Future<List<OZParsedContextRule>> listContextRules({int? maxScanId}) async
```

Calls `getAllContextRules` with `maxScanId` and returns each rule parsed into an `OZParsedContextRule`, expired rules included.

#### updateName

```dart
Future<OZTransactionResult> updateName({
  required int id,
  required String name,
  List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
}) async
```

Updates the human-readable name of a context rule. Throws `SmartAccountValidationException.invalidInput` for an empty name or one exceeding `OZConstants.maxNameSize` (20) UTF-8 bytes.

#### updateValidUntil

```dart
Future<OZTransactionResult> updateValidUntil({
  required int id,
  int? validUntil,
  List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
}) async
```

Updates the expiration ledger of a context rule. Pass `null` to remove the expiration (encoded on-chain as `Option::None`).

#### removeContextRule

```dart
Future<OZTransactionResult> removeContextRule({
  required int id,
  List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
}) async
```

Removes a context rule.

### Supporting types

See [Builder Helpers](#builder-helpers) for `OZContextRuleType` (sealed: `OZContextRuleTypeDefault`, `OZContextRuleTypeCallContract`, `OZContextRuleTypeCreateContract`, `OZContextRuleTypeCreateContractExternalRef`), `OZParsedContextRule`, and `OZBuilders`.

---

## Policy Management

### OZPolicyManager

Manages policies on context rules. Accessed via `kit.policyManager`.

A context rule may carry up to `OZConstants.maxPolicies` (5) policies. Every policy must be satisfied for the rule to authorise a transaction. Three convenience helpers are provided for the built-in policy types; custom policy contracts use `addPolicy` directly with an `OZPolicyInstallParams` (a typed subclass, or `OZRawPolicyParams` wrapping a pre-encoded `XdrSCVal`).

Every state-changing method accepts an optional `List<OZSelectedSigner>` with the same semantics as on [OZSignerManager](#ozsignermanager).

#### addSimpleThreshold

```dart
Future<OZTransactionResult> addSimpleThreshold({
  required int contextRuleId,
  required String policyAddress,
  required int threshold,
  List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
}) async
```

Installs an `OZSimpleThresholdPolicyParams` policy at `policyAddress` requiring at least `threshold` equal-weight signers from the rule's signer list.

#### addWeightedThreshold

```dart
Future<OZTransactionResult> addWeightedThreshold({
  required int contextRuleId,
  required String policyAddress,
  required Map<OZSmartAccountSigner, int> signerWeights,
  required int threshold,
  List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
}) async
```

Installs an `OZWeightedThresholdPolicyParams` policy where each signer carries a vote weight and the sum of approving-signer weights must reach `threshold`.

#### addSpendingLimit

```dart
Future<OZTransactionResult> addSpendingLimit({
  required int contextRuleId,
  required String policyAddress,
  required String spendingLimit,
  required int periodLedgers,
  int decimals = 7,
  List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
}) async
```

Installs an `OZSpendingLimitPolicyParams` policy capping the total amount spent within a rolling ledger window. The decimal `spendingLimit` string is converted to the token's base units using `decimals`. `decimals` defaults to `7`; this method has no token-contract parameter and does not fetch the scale automatically.

#### addPolicy

```dart
Future<OZTransactionResult> addPolicy({
  required int contextRuleId,
  required String policyAddress,
  required OZPolicyInstallParams installParams,
  List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
}) async
```

Adds a policy with custom installation parameters. This is the generic entry point used by `addSimpleThreshold`, `addWeightedThreshold`, and `addSpendingLimit`. Call directly for custom policy contracts whose installation parameters are not covered by the convenience helpers.

**Parameters:**

- `contextRuleId`: On-chain id of the rule the policy is installed on.
- `policyAddress`: Policy contract C-address.
- `installParams`: The policy's installation parameters as an `OZPolicyInstallParams`. Use a typed subclass such as `OZSimpleThresholdPolicyParams`, or `OZRawPolicyParams` to wrap a pre-encoded `XdrSCVal` for custom policies.
- `selectedSigners`: Empty routes the single-signer passkey path; non-empty routes the multi-signer pipeline.
- `forceMethod`: Overrides direct-vs-relayer submission.
- `resolveContextRuleIds`: Optional callback supplying per-entry context-rule IDs. Provide a callback when automatic resolution cannot choose one rule or to bypass auto-resolution.

#### removePolicy

```dart
Future<OZTransactionResult> removePolicy({
  required int contextRuleId,
  required int policyId,
  List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
}) async
```

Removes a policy by its on-chain policy ID.

#### removePolicyByAddress

```dart
Future<OZTransactionResult> removePolicyByAddress({
  required int contextRuleId,
  required String policyAddress,
  List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
}) async
```

Removes a policy by matching the policy contract address. Fetches the rule, parses it, finds the policy index, and delegates to the ID-based `removePolicy`.

#### Static helpers

```dart
static List<XdrSCMapEntry> sortMapByKeyXdr(List<XdrSCMapEntry> entries)
static XdrSCVal policiesToScVal(Map<String, XdrSCVal> policies)
// Test utility; consumer flows typically do not need this.
static List<int> scValToXdrBytes(XdrSCVal scVal)
```

`sortMapByKeyXdr` sorts a list of `XdrSCMapEntry` into the Soroban host's ScMap key order — semantic content order with length only a tiebreaker on a common prefix, the order the host validates when it materializes a map from an `SCVal` contract argument. `policiesToScVal` encodes a policies map (policy contract address to install-param `XdrSCVal`) into the ScMap `XdrSCVal` the smart-account contract expects, with keys sorted the same way. `scValToXdrBytes` encodes an `XdrSCVal` to its raw XDR byte representation; exposed for tests verifying deterministic ordering.

### Policy parameter types

The policy parameter classes are exposed as a sealed hierarchy under `OZPolicyInstallParams`. `toScVal()` encodes a parameter set to its on-chain `XdrSCVal` map. Pass an instance to `OZContextRuleManager.addContextRule` or `OZPolicyManager.addPolicy`; the manager encodes it internally. The convenience helpers (`addSimpleThreshold`, `addWeightedThreshold`, `addSpendingLimit`) build the typed parameters for you.

#### OZPolicyInstallParams (sealed)

```dart
sealed class OZPolicyInstallParams {
  const OZPolicyInstallParams();
  XdrSCVal toScVal();
}
```

#### OZSimpleThresholdPolicyParams

```dart
final class OZSimpleThresholdPolicyParams extends OZPolicyInstallParams {
  const OZSimpleThresholdPolicyParams({required int threshold});
  final int threshold;
}
```

#### OZWeightedThresholdPolicyParams

```dart
final class OZWeightedThresholdPolicyParams extends OZPolicyInstallParams {
  OZWeightedThresholdPolicyParams({
    required Map<OZSmartAccountSigner, int> signerWeights,
    required int threshold,
  });
  final Map<OZSmartAccountSigner, int> signerWeights;
  final int threshold;
}
```

#### OZSpendingLimitPolicyParams

```dart
final class OZSpendingLimitPolicyParams extends OZPolicyInstallParams {
  const OZSpendingLimitPolicyParams({
    required BigInt spendingLimit,
    required int periodLedgers,
  });
  final BigInt spendingLimit;
  final int periodLedgers;
}
```

`spendingLimit` is expressed in the token's base units. To construct from a decimal string, use the convenience helper `OZPolicyManager.addSpendingLimit`.

#### OZRawPolicyParams

```dart
final class OZRawPolicyParams extends OZPolicyInstallParams {
  const OZRawPolicyParams(XdrSCVal installParams);
  final XdrSCVal installParams;
}
```

Escape hatch for policy contracts whose install parameters are not modelled by a dedicated subclass. Wraps a pre-encoded `XdrSCVal`, which `toScVal()` returns unchanged.

---

## Events

> **Scope: SDK lifecycle events only.** `kit.events` emits **kit-level** events (wallet connected/disconnected, credential created/deleted, session expired, transaction signed/submitted). It does **not** emit on-chain smart-account contract events such as `SignerAdded`, `SignerRemoved`, `PolicyInstalled`, `PolicyRemoved`, `ContextRuleAdded`, or `ContextRuleRemoved`. Those are emitted by the OpenZeppelin smart-account contract and must be queried directly via Soroban RPC, filtering on the account's contract ID:
>
> ```dart
> final response = await kit.sorobanServer.getEvents(GetEventsRequest(
>   startLedger: fromLedger,
>   filters: [EventFilter(type: 'contract', contractIds: [contractId])],
> ));
> // Each event's topic and value are base64-XDR-encoded SCVal entries.
> ```

The kit emits lifecycle events through `kit.events`, an `OZSmartAccountEventEmitter`. Event subscription is callback-based, not `Stream`-based. Consumers wanting `Stream` semantics can wrap `addListener` into a `StreamController`.

### OZSmartAccountEventEmitter

```dart
class OZSmartAccountEventEmitter {
  OZSmartAccountEventEmitter();

  void setErrorHandler(OZSmartAccountEventErrorHandler? handler);
  void Function() addListener(OZSmartAccountEventListener listener);
  void Function() on<E extends OZSmartAccountEvent>(void Function(E event) listener);
  void Function() once<E extends OZSmartAccountEvent>(void Function(E event) listener);
  void removeAllListeners([String? eventType]);
  int listenerCount(String eventType);
  void emit(OZSmartAccountEvent event);
}
```

- `setErrorHandler`: Sets a handler invoked when a listener throws. Pass `null` to silently swallow listener errors.
- `addListener`: Subscribes a global listener that receives every event. Returns an idempotent unsubscribe function.
- `on<E>`: Subscribes a typed listener for events whose runtime type is `E`. Returns an idempotent unsubscribe function.
- `once<E>`: Subscribes a typed listener for the first matching event; auto-unsubscribes after firing.
- `removeAllListeners`: Removes typed listeners for `eventType` when supplied; removes both typed and global listeners when `null`.
- `listenerCount`: Number of listeners registered for `eventType` (typed plus global).
- `emit`: Dispatches `event` to matching listeners. Used by managers; not normally called by consumers.

### Typedefs

```dart
typedef OZSmartAccountEventListener = void Function(OZSmartAccountEvent event);
typedef OZSmartAccountEventErrorHandler = void Function(
  OZSmartAccountEvent event,
  Object error,
  StackTrace stackTrace,
);
```

### Event hierarchy

```dart
sealed class OZSmartAccountEvent {
  const OZSmartAccountEvent();
  String get eventTypeName;
}
```

All concrete event arms are `final class` subclasses.

#### OZSmartAccountEventWalletConnected

```dart
final class OZSmartAccountEventWalletConnected extends OZSmartAccountEvent {
  const OZSmartAccountEventWalletConnected({
    required String contractId,
    required String credentialId,
  });
  final String contractId;
  final String credentialId;
  // eventTypeName: 'WalletConnected'
}
```

Emitted by `connectWallet`, and by `createWallet` and `deployPendingCredential` with `autoSubmit: true` once the network confirms the wallet creation. The kit's connected state is set before the event, and the session is saved after it.

#### OZSmartAccountEventHeadlessConnected

```dart
final class OZSmartAccountEventHeadlessConnected extends OZSmartAccountEvent {
  const OZSmartAccountEventHeadlessConnected({required String contractId});
  final String contractId;
  // eventTypeName: 'HeadlessConnected'
}
```

Emitted by `connectToContract` after a headless connection is established. Carries only the contract address; a headless connection has no credential.

#### OZSmartAccountEventWalletDisconnected

```dart
final class OZSmartAccountEventWalletDisconnected extends OZSmartAccountEvent {
  const OZSmartAccountEventWalletDisconnected({required String contractId});
  final String contractId;
  // eventTypeName: 'WalletDisconnected'
}
```

Emitted by `kit.disconnect()` and `credentialManager.clearAll()` when the kit holds a wallet connection at the time of the call. Also emitted when a funded deployment or `connectToContract` refuses the code of the connected wallet, and when a connect with a prompt or a credential ID refuses the connected wallet with 2005, 2006 or 2007. A session restore emits it when it ends a connection ([`connectWallet`](#connectwallet)).

#### OZSmartAccountEventCredentialCreated

```dart
final class OZSmartAccountEventCredentialCreated extends OZSmartAccountEvent {
  const OZSmartAccountEventCredentialCreated({required OZStoredCredential credential});
  final OZStoredCredential credential;
  // eventTypeName: 'CredentialCreated'
}
```

Emitted by `createWallet` and `addNewPasskeySigner` after the pending credential is persisted.

#### OZSmartAccountEventCredentialDeleted

```dart
final class OZSmartAccountEventCredentialDeleted extends OZSmartAccountEvent {
  const OZSmartAccountEventCredentialDeleted({required String credentialId});
  final String credentialId;
  // eventTypeName: 'CredentialDeleted'
}
```

Emitted by `credentialManager.deleteCredential` on successful removal.

#### OZSmartAccountEventSessionExpired

```dart
final class OZSmartAccountEventSessionExpired extends OZSmartAccountEvent {
  const OZSmartAccountEventSessionExpired({
    required String contractId,
    required String credentialId,
  });
  final String contractId;
  final String credentialId;
  // eventTypeName: 'SessionExpired'
}
```

Emitted by a session restore of `connectWallet` that ends an expired session, before `OZSmartAccountEventWalletDisconnected` when the restore also ends a connection ([`connectWallet`](#connectwallet)). The event needs a storage adapter whose `getSession` returns expired sessions, as the built-in adapters do ([Storage Adapter](#storage-adapter)).

#### OZSmartAccountEventCredentialSyncFailed

```dart
final class OZSmartAccountEventCredentialSyncFailed extends OZSmartAccountEvent {
  const OZSmartAccountEventCredentialSyncFailed({
    required String credentialId,
    required Object error,
    StackTrace? stackTrace,
  });
  final String credentialId;
  final Object error;
  final StackTrace? stackTrace;
  // eventTypeName: 'CredentialSyncFailed'
}
```

Emitted by `credentialManager.sync` when it cannot finish the check of a credential, for example on a failed request. `sync` then throws `error` and leaves the stored credential unchanged. Programmer errors (`Error` subclasses such as `StateError`, `ArgumentError`) are not routed through this event and continue to propagate.

#### OZSmartAccountEventTransactionSigned

```dart
final class OZSmartAccountEventTransactionSigned extends OZSmartAccountEvent {
  const OZSmartAccountEventTransactionSigned({
    required String contractId,
    required String? credentialId,
  });
  final String contractId;
  final String? credentialId;
  // eventTypeName: 'TransactionSigned'
}
```

Emitted on the single-passkey signing path of `transactionOperations` (`transfer`, `contractCall`, `adminContractCall`, `executeAndSubmit`, `submit`, and a manager call with an empty `selectedSigners`) after every required signature has been collected. The event carries the connected credential ID when the simulation returns authorization entries, and `null` when it returns none.

#### OZSmartAccountEventTransactionSubmitted

```dart
final class OZSmartAccountEventTransactionSubmitted extends OZSmartAccountEvent {
  const OZSmartAccountEventTransactionSubmitted({
    required String hash,
    required bool success,
  });
  final String hash;
  final bool success;
  // eventTypeName: 'TransactionSubmitted'
}
```

Emitted after submission to Soroban RPC or the relayer. `success` indicates only that the submission was accepted, not on-chain inclusion.

### Subscription patterns

```dart
// Assuming `kit` is constructed as in Quick Start.
// Global subscription: receive every event.
final unsubscribeAll = kit.events.addListener((event) {
  if (event is OZSmartAccountEventWalletConnected) {
    print('Connected to ${event.contractId}');
  }
});

// Typed subscription: receive a single arm.
final unsubscribeTx = kit.events.on<OZSmartAccountEventTransactionSubmitted>(
  (event) => print('tx ${event.hash} submitted (success=${event.success})'),
);

// One-shot subscription.
kit.events.once<OZSmartAccountEventWalletDisconnected>(
  (event) => print('disconnected once: ${event.contractId}'),
);

// Always release subscriptions in a finally block.
unsubscribeAll();
unsubscribeTx();
```

---

## Errors

Every smart-account exception lives in `core/smart_account_errors.dart` and is sealed under `SmartAccountException`. Every exception carries a categorised `SmartAccountErrorCode`, a human-readable `message`, and an optional underlying `cause` preserved from the originating throwable.

### SmartAccountErrorCode

> **Two independent namespaces share the 3xxx range.** `SmartAccountErrorCode` (SDK, surfaced via `SmartAccountException.code`) and the on-chain OpenZeppelin smart-account contract enum (surfaced in simulation / result XDR, typically wrapped in `SmartAccountTransactionSimulationFailed`) both use 3xxx codes. They arrive through different channels and do not collide at runtime: check the exception type first to determine which namespace a code belongs to.
>
> | Numeric code | SDK meaning (`SmartAccountErrorCode`) | On-chain meaning (OZ contract) |
> |---|---|---|
> | 3002 | `credentialAlreadyExists` | `UnvalidatedContext` |
> | 3003 | `credentialInvalid` | `ExternalVerificationFailed` |
>
> The full catalog of these on-chain contract codes is declared in [`OZContractErrorCodes`](#oz-contract-error-codes). For a simulation failure, the SDK selects the reported code and carries it as `reportedContractError` on `SmartAccountTransactionSimulationFailed`. `OZContractErrorCodes.decodeFromSimulationException` maps it to the contract enum and variant name.


```dart
enum SmartAccountErrorCode {
  invalidConfig(1001),
  missingConfig(1002),
  walletNotConnected(2001),
  walletAlreadyExists(2002),
  walletNotFound(2003),
  walletCodeNotAccepted(2005),
  walletProvenanceUnverified(2006),
  walletOwnershipUnverified(2007),
  walletIndexerBehind(2008),
  credentialNotFound(3001),
  credentialAlreadyExists(3002),
  credentialInvalid(3003),
  credentialDeploymentFailed(3004),
  webauthnRegistrationFailed(4001),
  webauthnAuthenticationFailed(4002),
  webauthnNotSupported(4003),
  webauthnCancelled(4004),
  transactionSimulationFailed(5001),
  transactionSigningFailed(5002),
  transactionSubmissionFailed(5003),
  transactionTimeout(5004),
  signerNotFound(6001),
  signerInvalid(6002),
  invalidAddress(7001),
  invalidAmount(7002),
  invalidInput(7003),
  storageReadFailed(8001),
  storageWriteFailed(8002),
  sessionExpired(9001),
  sessionInvalid(9002),
  indexerRequestFailed(10001),
  indexerTimeout(10002);

  const SmartAccountErrorCode(this.code);
  final int code;
}
```

Codes are range-partitioned: `1xxx` configuration, `2xxx` wallet state, `3xxx` credential, `4xxx` WebAuthn, `5xxx` transaction, `6xxx` signer, `7xxx` validation, `8xxx` storage, `9xxx` session, `10xxx` indexer.

### Exception hierarchy

```dart
sealed class SmartAccountException implements Exception {
  const SmartAccountException(SmartAccountErrorCode code, String message, [Object? cause]);
  final SmartAccountErrorCode code;
  final String message;
  final Object? cause;

  static SmartAccountException wrapError(
    Object err, {
    SmartAccountErrorCode defaultCode = SmartAccountErrorCode.invalidInput,
  });
}
```

`wrapError` is the boundary helper that wraps any throwable into the corresponding subclass. If `err` is already a `SmartAccountException` it is returned unchanged; otherwise the message (or `toString()`) is wrapped in the `SmartAccountException` subclass corresponding to `defaultCode`, preserving the original throwable as `cause`.

Catch `SmartAccountException` for general handling and switch on concrete subtypes when fine-grained recovery is required.

### SmartAccountConfigurationException

```dart
sealed class SmartAccountConfigurationException extends SmartAccountException {
  static SmartAccountConfigurationException invalidConfig(String details, {Object? cause});
  static SmartAccountConfigurationException missingConfig(String param, {Object? cause});
}

final class SmartAccountInvalidConfig extends SmartAccountConfigurationException { }
final class SmartAccountMissingConfig extends SmartAccountConfigurationException { }
```

**Error Codes**: 1001 (invalidConfig), 1002 (missingConfig)

---

### SmartAccountWalletException

```dart
sealed class SmartAccountWalletException extends SmartAccountException {
  static SmartAccountWalletException notConnected({String? details, Object? cause});
  static SmartAccountWalletException alreadyExists(String identifier, {Object? cause});
  static SmartAccountWalletException notFound(String identifier, {Object? cause});
  static SmartAccountWalletCodeNotAccepted codeNotAccepted({
    required String contractId,
    required String? actualWasmHash,
    required List<String> acceptedWasmHashes,
  });
  static SmartAccountWalletProvenanceUnverified provenanceUnverified({
    required String contractId,
    required SmartAccountWalletProvenanceReason reason,
    required String details,
    Object? cause,
  });
  static SmartAccountWalletOwnershipUnverified ownershipUnverified({
    required String contractId,
    required String? credentialId,
    required String details,
    Object? cause,
  });
  static SmartAccountWalletIndexerBehind indexerBehind({
    required String contractId,
    required int indexedThroughLedger,
    required int latestLedger,
  });
}

final class SmartAccountWalletNotConnected extends SmartAccountWalletException { }
final class SmartAccountWalletAlreadyExists extends SmartAccountWalletException { }
final class SmartAccountWalletNotFound extends SmartAccountWalletException { }
final class SmartAccountWalletCodeNotAccepted extends SmartAccountWalletException {
  const SmartAccountWalletCodeNotAccepted(String message, [Object? cause]);
  final String? contractId;
  final String? actualWasmHash;
  final List<String> acceptedWasmHashes;
}
final class SmartAccountWalletProvenanceUnverified extends SmartAccountWalletException {
  const SmartAccountWalletProvenanceUnverified(String message, [Object? cause]);
  final String? contractId;
  final SmartAccountWalletProvenanceReason? reason;
}
final class SmartAccountWalletOwnershipUnverified extends SmartAccountWalletException {
  const SmartAccountWalletOwnershipUnverified(String message, [Object? cause]);
  final String? contractId;
  final String? credentialId;
}
final class SmartAccountWalletIndexerBehind extends SmartAccountWalletException {
  const SmartAccountWalletIndexerBehind(String message, [Object? cause]);
  final String? contractId;
  final int? indexedThroughLedger;
  final int? latestLedger;
}
```

**Error Codes**: 2001 (walletNotConnected), 2002 (walletAlreadyExists), 2003 (walletNotFound), 2005 (walletCodeNotAccepted), 2006 (walletProvenanceUnverified), 2007 (walletOwnershipUnverified), 2008 (walletIndexerBehind)

`SmartAccountWalletProvenanceUnverified` carries the refused wallet in `contractId` and the cause of the refusal in `reason`; `reason.isPermanent` tells whether a later attempt cannot verify the creation either. `SmartAccountWalletOwnershipUnverified` carries the wallet and the checked passkey's `credentialId`. `SmartAccountWalletIndexerBehind` carries the wallet, the last ledger the indexer had indexed, and the latest ledger at the lookup; connect again once the indexer has caught up.

`SmartAccountWalletCodeNotAccepted` reports a smart account whose code is not in `acceptedWasmHashes` ([Accepted account builds](README.md#accepted-account-builds)):

- `contractId`: The refused smart account.
- `actualWasmHash`: The WASM hash the account runs, in lowercase hex; `null` when it runs no WASM code.
- `acceptedWasmHashes`: The accepted hashes the check applied, in lowercase.

Its messages:

```
Smart account <contractId> runs code <actualWasmHash> that is not in acceptedWasmHashes. If the account was upgraded on purpose, add this hash to acceptedWasmHashes.
Smart account <contractId> runs no WASM code, so it cannot match acceptedWasmHashes.
```

A refusal on a connect or a funded deployment removes the stored session when it names the refused contract. It disconnects the kit and emits `OZSmartAccountEventWalletDisconnected` only when the kit holds a connection to that contract; a connection to another wallet and its session stay. A storage failure during this cleanup does not replace the error. An instance made by `wrapError` carries no contract ID, no hash, and an empty list.

---

### SmartAccountCredentialException

```dart
sealed class SmartAccountCredentialException extends SmartAccountException {
  static SmartAccountCredentialException notFound(String credentialId, {Object? cause});
  static SmartAccountCredentialException alreadyExists(String credentialId, {Object? cause});
  static SmartAccountCredentialException invalid(String details, {Object? cause});
  static SmartAccountCredentialException deploymentFailed(String details, {Object? cause});
}

final class SmartAccountCredentialNotFound extends SmartAccountCredentialException { }
final class SmartAccountCredentialAlreadyExists extends SmartAccountCredentialException { }
final class SmartAccountCredentialInvalid extends SmartAccountCredentialException { }
final class SmartAccountCredentialDeploymentFailed extends SmartAccountCredentialException { }
```

**Error Codes**: 3001-3004

---

### WebAuthnException

```dart
sealed class WebAuthnException extends SmartAccountException {
  static WebAuthnException registrationFailed(String details, {Object? cause});
  static WebAuthnException authenticationFailed(String details, {Object? cause});
  static WebAuthnException notSupported({String? details, Object? cause});
  static WebAuthnException cancelled({Object? cause});
}

final class WebAuthnRegistrationFailed extends WebAuthnException { }
final class WebAuthnAuthenticationFailed extends WebAuthnException { }
final class WebAuthnNotSupported extends WebAuthnException { }
final class WebAuthnCancelled extends WebAuthnException { }
```

**Error Codes**: 4001-4004

---

### SmartAccountTransactionException

```dart
sealed class SmartAccountTransactionException extends SmartAccountException {
  static SmartAccountTransactionException simulationFailed(String details, {Object? cause});
  static SmartAccountTransactionException signingFailed(String details, {Object? cause});
  static SmartAccountTransactionException submissionFailed(String details, {Object? cause});
  static SmartAccountTransactionException timeout({String? details, Object? cause});
}

final class SmartAccountTransactionSimulationFailed extends SmartAccountTransactionException { }
final class SmartAccountTransactionSigningFailed extends SmartAccountTransactionException { }
final class SmartAccountTransactionSubmissionFailed extends SmartAccountTransactionException { }
final class SmartAccountTransactionTimeout extends SmartAccountTransactionException { }
```

**Error Codes**: 5001-5004

---

### SmartAccountSignerException

```dart
sealed class SmartAccountSignerException extends SmartAccountException {
  static SmartAccountSignerException notFound(String identifier, {Object? cause});
  static SmartAccountSignerException invalid(String details, {Object? cause});
}

final class SmartAccountSignerNotFound extends SmartAccountSignerException { }
final class SmartAccountSignerInvalid extends SmartAccountSignerException { }
```

**Error Codes**: 6001 (signerNotFound), 6002 (signerInvalid)

---

### SmartAccountValidationException

```dart
sealed class SmartAccountValidationException extends SmartAccountException {
  static SmartAccountValidationException invalidAddress(String address, {Object? cause});
  static SmartAccountValidationException invalidAmount(String value, {String? reason, Object? cause});
  static SmartAccountValidationException invalidInput(String field, String reason, {Object? cause});
}

final class SmartAccountInvalidAddress extends SmartAccountValidationException { }
final class SmartAccountInvalidAmount extends SmartAccountValidationException { }
final class SmartAccountInvalidInput extends SmartAccountValidationException { }
```

**Error Codes**: 7001 (invalidAddress), 7002 (invalidAmount), 7003 (invalidInput)

---

### SmartAccountStorageException

```dart
sealed class SmartAccountStorageException extends SmartAccountException {
  static SmartAccountStorageException readFailed(String key, {Object? cause});
  static SmartAccountStorageException writeFailed(String key, {Object? cause});
}

final class SmartAccountStorageReadFailed extends SmartAccountStorageException { }
final class SmartAccountStorageWriteFailed extends SmartAccountStorageException { }
```

**Error Codes**: 8001-8002

---

### SmartAccountSessionException

```dart
sealed class SmartAccountSessionException extends SmartAccountException { }

final class SmartAccountSessionExpired extends SmartAccountSessionException { }
final class SmartAccountSessionInvalid extends SmartAccountSessionException { }
```

**Error Codes**: 9001 (sessionExpired), 9002 (sessionInvalid)

---

### SmartAccountIndexerException

```dart
sealed class SmartAccountIndexerException extends SmartAccountException { }

final class SmartAccountIndexerRequestFailed extends SmartAccountIndexerException { }
final class SmartAccountIndexerTimeout extends SmartAccountIndexerException { }
```

**Error Codes**: 10001-10002

### OZ contract error codes

```dart
class OZContractErrorCodes {
  // SmartAccountError (3000-3018; 3001 is unused)
  static const int contextRuleNotFound = 3000;
  static const int unvalidatedContext = 3002;
  static const int externalVerificationFailed = 3003;
  static const int noSignersAndPolicies = 3004;
  static const int pastValidUntil = 3005;
  static const int signerNotFound = 3006;
  static const int duplicateSigner = 3007;
  static const int policyNotFound = 3008;
  static const int duplicatePolicy = 3009;
  static const int tooManySigners = 3010;
  static const int tooManyPolicies = 3011;
  static const int mathOverflow = 3012;
  static const int keyDataTooLarge = 3013;
  static const int contextRuleIdsLengthMismatch = 3014;
  static const int nameTooLong = 3015;
  static const int unauthorizedSigner = 3016;
  static const int delegatedSignerIsContextContract = 3017;
  static const int selfDelegatedSigner = 3018;

  static OZContractError? decode(int code);
  static OZContractError? decodeFromSimulationException(SmartAccountTransactionSimulationFailed exception);
  static OZContractError? decodeFromMessage(String? message);
}
```

The full catalog of the numeric error codes the OpenZeppelin smart account, WebAuthn verifier, and policy contracts return for failed on-chain calls. The raw error is surfaced in the `error` field on `OZTransactionResult`. The named constants cover the smart account contract's own error enum (the codes a caller is most likely to branch on); `decode` resolves any known code from the table below. `decodeFromSimulationException` resolves the code a simulation failure reports, and `decodeFromMessage` the first known code in an error message.

| Contract enum | Codes | Variants |
|---|---|---|
| `SmartAccountError` | 3000, 3002-3018 | `ContextRuleNotFound`, `UnvalidatedContext`, `ExternalVerificationFailed`, `NoSignersAndPolicies`, `PastValidUntil`, `SignerNotFound`, `DuplicateSigner`, `PolicyNotFound`, `DuplicatePolicy`, `TooManySigners`, `TooManyPolicies`, `MathOverflow`, `KeyDataTooLarge`, `ContextRuleIdsLengthMismatch`, `NameTooLong`, `UnauthorizedSigner`, `DelegatedSignerIsContextContract`, `SelfDelegatedSigner` |
| `WebAuthnError` | 3110-3119 | `SignaturePayloadInvalid`, `ClientDataTooLong`, `JsonParseError`, `TypeFieldInvalid`, `ChallengeInvalid`, `AuthDataFormatInvalid`, `PresentBitNotSet`, `VerifiedBitNotSet`, `BackupEligibilityAndStateNotSet`, `KeyDataInvalid` |
| `SimpleThresholdError` | 3200-3203 | `SmartAccountNotInstalled`, `InvalidThreshold`, `NotAllowed`, `AlreadyInstalled` |
| `WeightedThresholdError` | 3210-3214 | `SmartAccountNotInstalled`, `InvalidThreshold`, `MathOverflow`, `NotAllowed`, `AlreadyInstalled` |
| `SpendingLimitError` | 3220-3227 | `SmartAccountNotInstalled`, `SpendingLimitExceeded`, `InvalidLimitOrPeriod`, `NotAllowed`, `HistoryCapacityExceeded`, `AlreadyInstalled`, `LessThanZero`, `OnlyCallContractAllowed` |

`decode(int code)` returns the `OZContractError` for a known code, or `null`. `decodeFromMessage(String? message)` scans a message for `Error(Contract, #NNNN)` markers (whitespace-tolerant) and returns the first marker whose code is known, or `null` when the message is null, carries no marker, or carries only unknown codes.

#### OZContractError

```dart
class OZContractError {
  const OZContractError(this.code, this.contract, this.name);
  final int code;       // e.g. 3016 (globally unique)
  final String contract; // e.g. 'SmartAccountError'
  final String name;     // e.g. 'UnauthorizedSigner'
}
```

The decoded result type returned by `decode`, `decodeFromSimulationException`, and `decodeFromMessage`. Variant names repeat across the policy enums (for example `NotAllowed`), so `contract` disambiguates; `code` is globally unique. Implements value equality.

### Cancellation semantics

Every cancellable async method accepts an optional `dio.CancelToken`. Cancellation surfaces as:

- `SmartAccountTransactionSubmissionFailed` (5003), with message `Transaction submission failed: Operation cancelled` and the token's `DioException` as `cause`, for `OZWalletOperations` and `OZTransactionOperations` methods taking a token. Cancellation before return replaces the result or another `Exception`; Dart `Error`s pass through unchanged. Once cancellation is observed, the call starts no passkey prompt, connection, session write or credential update/deletion. Work already started may complete, and submitted transactions stay submitted. A completed registration is saved as a pending credential even when cancellation occurs during the ceremony.
- `OZRelayerResponse(success: false, error: 'Request cancelled')` for the relayer client; the relayer never throws after construction.
- `SmartAccountIndexerException.requestFailed('Request cancelled')` for the indexer client.

---

## Constants

### SmartAccountConstants

```dart
class SmartAccountConstants {
  static const int ed25519PublicKeySize = 32;
  static const int secp256r1PublicKeySize = 65;
  static const int uncompressedPubkeyPrefix = 0x04;
}
```

Cryptographic and protocol-level constants for smart-account operations.

### OZConstants

```dart
class OZConstants {
  static const int defaultSessionExpiryMs = 604800000;          // 7 days
  static const int defaultIndexerTimeoutMs = 10000;             // 10 s
  static const int defaultRelayerTimeoutMs = 360000;            // 6 min
  static const int friendbotReserveXlm = 5;
  static const int defaultTimeoutSeconds = 30;
  static const int maxSigners = 15;                             // per context rule
  static const int maxPolicies = 5;                             // per context rule
  static const int maxNameSize = 20;                            // context rule name, UTF-8 bytes
  static const int maxExternalKeySize = 256;                    // external signer key data, bytes
  static const String clientNameHeader = 'X-Client-Name';
  static const String clientVersionHeader = 'X-Client-Version';
  static const String clientName = 'flutter-stellar-sdk';
  static const int maxIndexerResponseBytes = 1 * 1024 * 1024;   // 1 MiB
  static const int maxRelayerResponseBytes = 256 * 1024;        // 256 KiB
  static const int maxIndexerConnectTimeoutMs = 10000;
  static const int maxRelayerConnectTimeoutMs = 30000;
}
```

Tuning constants for HTTP timeouts, response-size caps, client identification headers, and on-chain limits.

### Default indexer URLs

`OZIndexerClient.defaultIndexerUrls` ships well-known indexer URLs for the two standard Stellar networks:

- Testnet (`Test SDF Network ; September 2015`): `https://testnet.mercurydata.app/rest/smart-account-indexer`
- Mainnet (`Public Global Stellar Network ; September 2015`): `https://mainnet.mercurydata.app/rest/smart-account-indexer`

No default relayer URL ships; the relayer is opt-in via `config.relayerUrl`.

### Platform channel names

The platform-bridge classes use the following Flutter method-channel names:

- WebAuthn: `com.soneso.stellar_flutter_sdk/smartaccount/webauthn`
- Storage: `com.soneso.stellar_flutter_sdk/smartaccount/storage`

These names are part of the public contract between the SDK and consumers who supply their own native overlays.

### OZLocalStorageAdapter and OZIndexedDBStorageAdapter defaults

The web storage facades expose the following static defaults:

- `OZLocalStorageAdapter.defaultKeyPrefix`: `'stellar_sa_'`
- `OZIndexedDBStorageAdapter.defaultDbName`: `'stellar_smart_account'`

---

## WebAuthn Provider

### WebAuthnProvider abstract class

```dart
abstract class WebAuthnProvider {
  const WebAuthnProvider();

  /// Default operation timeout in milliseconds (60 s), used by the shipped
  /// providers when no explicit timeout is supplied.
  static const int defaultTimeoutMs = 60000;

  Future<WebAuthnRegistrationResult> register({
    required Uint8List challenge,
    required Uint8List userId,
    required String userName,
  });

  Future<WebAuthnAuthenticationResult> authenticate({
    required Uint8List challenge,
    List<WebAuthnAllowCredential>? allowCredentials,
  });
}
```

Pluggable interface for WebAuthn ceremonies. The kit calls `register` during `createWallet` / `addNewPasskeySigner` and `authenticate` during `connectWallet(prompt: true)` / `authenticatePasskey` and the transaction signing pipeline.

**Conformance requirements:**

- The `challenge` parameter must be used as-is in the WebAuthn request. For registration it is a random challenge; for transaction signing it carries the auth digest in the wallet's scheme.
- Implementations should throw `WebAuthnException` subclasses (`WebAuthnRegistrationFailed`, `WebAuthnAuthenticationFailed`, `WebAuthnNotSupported`, `WebAuthnCancelled`) on failure, unsupported environment, or user cancellation.
- Implementations performing native platform calls (Apple AuthenticationServices, Android Credential Manager, browser WebAuthn) typically must run on the platform's UI thread. Such implementations should declare any isolate-affinity restrictions in their own dartdoc.

### Result types

#### WebAuthnAuthenticationResult

```dart
class WebAuthnAuthenticationResult {
  const WebAuthnAuthenticationResult({
    required Uint8List credentialId,
    required Uint8List authenticatorData,
    required Uint8List clientDataJSON,
    required Uint8List signature,
  });

  final Uint8List credentialId;
  final Uint8List authenticatorData;
  final Uint8List clientDataJSON;
  final Uint8List signature;
}
```

- `credentialId`: Raw WebAuthn credential ID bytes.
- `authenticatorData`: Raw authenticator data.
- `clientDataJSON`: Raw client data (UTF-8 bytes).
- `signature`: ECDSA signature in DER format. The SDK normalises this to a 64-byte compact `r || s` low-S form before submitting on-chain.

#### WebAuthnRegistrationResult

```dart
class WebAuthnRegistrationResult {
  const WebAuthnRegistrationResult({
    required Uint8List credentialId,
    required Uint8List publicKey,
    required Uint8List attestationObject,
    List<String>? transports,
    String? deviceType,
    bool? backedUp,
  });

  final Uint8List credentialId;
  final Uint8List publicKey;
  final Uint8List attestationObject;
  final List<String>? transports;
  final String? deviceType;
  final bool? backedUp;
}
```

- `credentialId`: Raw credential ID.
- `publicKey`: Uncompressed secp256r1 public key (65 bytes, starting with `0x04`). Primary extraction path; providers should populate this directly when possible.
- `attestationObject`: Raw attestation object. `SmartAccountUtils.extractPublicKeyFromRegistration` reads it only when `publicKey` is empty: it parses the COSE key of its `authData`.
- `transports`: Optional transport hints (`usb`, `nfc`, `ble`, `internal`, `hybrid`).
- `deviceType`: `singleDevice` for hardware keys, `multiDevice` for synced passkeys.
- `backedUp`: Whether the passkey is backed up or synced.

### WebAuthnAllowCredential

```dart
class WebAuthnAllowCredential {
  const WebAuthnAllowCredential({required Uint8List id, List<String>? transports});

  final Uint8List id;
  final List<String>? transports;

  static WebAuthnAllowCredential fromId(Uint8List id);
  static List<WebAuthnAllowCredential> fromIds(List<Uint8List> ids);
}
```

Credential descriptor pairing a raw credential ID with optional transport hints, used to constrain which passkeys the authenticator offers during `authenticate`. When `transports` is `null` the authenticator picks the transport.

### PlatformWebAuthnProvider (mobile)

```dart
class PlatformWebAuthnProvider implements WebAuthnProvider {
  PlatformWebAuthnProvider({
    required String rpId,
    required String rpName,
    int timeout = WebAuthnProvider.defaultTimeoutMs,
    String? authenticatorAttachment,
    MethodChannel? methodChannel,
  });

  final String rpId;
  final String rpName;
  final int timeout;
  final String? authenticatorAttachment;
}
```

Dispatches WebAuthn calls to the native platform's plugin via the `com.soneso.stellar_flutter_sdk/smartaccount/webauthn` method channel. The Android side uses the AndroidX Credential Manager API (Android 9+); the Apple side uses the `AuthenticationServices` framework on supported Apple platforms (Apple WebAuthn requires recent OS versions).

**Constructor parameters:**

- `rpId`: Relying-party identifier (domain name). Must match the domain declared in the platform's associated-domains configuration.
- `rpName`: Human-readable relying-party name shown in the system passkey prompt.
- `timeout`: WebAuthn ceremony timeout in milliseconds. Defaults to `WebAuthnProvider.defaultTimeoutMs` (60 s).
- `authenticatorAttachment`: Optional `"platform"` or `"cross-platform"` hint. `null` (the default) allows both. Currently ignored by the Apple-side implementation.
- `methodChannel`: Test-only override of the method channel.

**Platform requirements:**

- On Android targets, consumers must host a Digital Asset Links file at `https://<rpId>/.well-known/assetlinks.json` linking the relying-party domain to the consumer app's signing certificate.
- On Apple targets, consumers must declare the relying-party domain in their app's `.entitlements` under `com.apple.developer.associated-domains` with a `webcredentials:<rpId>` entry, and serve the matching Apple App Site Association file at `https://<rpId>/.well-known/apple-app-site-association`.

**Isolate affinity:** must be invoked from the root isolate. Background isolates do not have a foreground activity or window and any call from such an isolate fails with `WebAuthnRegistrationFailed` or `WebAuthnAuthenticationFailed`.

### BrowserWebAuthnProvider (web)

```dart
class BrowserWebAuthnProvider extends WebAuthnProvider {
  BrowserWebAuthnProvider({
    required String rpId,
    required String rpName,
    int timeoutMs = WebAuthnProvider.defaultTimeoutMs,
  });
}
```

Bridges through `navigator.credentials.create()` / `.get()` to the browser's WebAuthn API. Requests COSE algorithm `-7` (ES256, secp256r1) during registration. It reads the public key as the SubjectPublicKeyInfo of `getPublicKey()`, else as the COSE key of the attestation's authenticator data, and checks it on the P-256 curve. A key that fails throws `WebAuthnRegistrationFailed`.

The class facade is selected by conditional export: on web the real implementation is used; on non-web targets a stub is selected so cross-target code that holds a typed handle compiles. Every method on the stub throws `UnsupportedError` with guidance to use `PlatformWebAuthnProvider` on mobile.

---

## Storage Adapter

### OZStorageAdapter abstract class

```dart
abstract class OZStorageAdapter {
  Future<void> save(OZStoredCredential credential);
  Future<OZStoredCredential?> get(String credentialId);
  Future<List<OZStoredCredential>> getByContract(String contractId);
  Future<List<OZStoredCredential>> getAll();
  Future<void> delete(String credentialId);
  Future<void> update(String credentialId, OZStoredCredentialUpdate updates);
  Future<void> clear();
  Future<void> saveSession(OZStoredSession session);
  Future<OZStoredSession?> getSession();
  Future<void> clearSession();
}
```

Pluggable persistence layer for smart-account credentials and sessions. Implementations must be safe for concurrent calls from a single Dart isolate; cross-isolate or cross-process implementations are responsible for any additional synchronisation.

`save` has upsert semantics. `delete` is silently a no-op when no credential matches. `update` throws `SmartAccountCredentialException.notFound` when the target credential does not exist. `getSession` returns the stored session, an expired one included, and never clears it on read; a session restore ends an expired session ([`connectWallet`](#connectwallet)). An adapter that returns `null` for an expired session hides the expiry: the restore then ends no connection and emits no event.

An implementation persists every field of `OZStoredCredential`. Its `deploymentStatus`, `contextRuleId` and `birthWasmHash` record whether this device approved the wallet or added the passkey to it. A stored entry that cannot be decoded fails the read with `SmartAccountStorageReadFailed` (8001), in list reads too. The built-in adapters' `clear()` removes the credentials and the session without decoding them.

### Supporting types

#### OZStoredCredential

```dart
class OZStoredCredential {
  OZStoredCredential({
    required String credentialId,
    required Uint8List publicKey,
    String? contractId,
    OZCredentialDeploymentStatus deploymentStatus = OZCredentialDeploymentStatus.pending,
    String? deploymentError,
    String? deploymentTransactionHash,
    int? contextRuleId,
    String? birthWasmHash,
    int? createdAt,
    int? lastUsedAt,
    String? nickname,
    bool isPrimary = false,
    List<String>? transports,
    String? deviceType,
    bool? backedUp,
  });

  final String credentialId;
  final Uint8List publicKey;
  final String? contractId;
  final OZCredentialDeploymentStatus deploymentStatus;
  final String? deploymentError;
  final String? deploymentTransactionHash;
  final int? contextRuleId;
  final String? birthWasmHash;
  final int createdAt;
  final int? lastUsedAt;
  final String? nickname;
  final bool isPrimary;
  final List<String>? transports;
  final String? deviceType;
  final bool? backedUp;

  OZStoredCredential copyWith({...});
  OZStoredCredential applyUpdate(OZStoredCredentialUpdate updates);
}
```

Equality compares `publicKey` in constant time so credential lookups cannot leak partial-key match information through timing differences.

- `contextRuleId`: The context rule that holds a passkey added to an existing wallet; `null` for the passkey the wallet was created with.
- `birthWasmHash`: The WASM hash (lowercase hex) the wallet was created with, set once this device verified the wallet.

`copyWith` keeps a field for a `null` argument; its `set...` flags, among them `setContextRuleId`, `setBirthWasmHash` and `setDeploymentTransactionHash`, clear an optional field together with a `null` argument.

#### OZStoredCredentialUpdate

```dart
class OZStoredCredentialUpdate {
  const OZStoredCredentialUpdate({
    OZCredentialDeploymentStatus? deploymentStatus,
    String? deploymentError,
    String? deploymentTransactionHash,
    String? contractId,
    int? lastUsedAt,
    String? nickname,
    bool? isPrimary,
    List<String>? transports,
    String? deviceType,
    bool? backedUp,
  });
}
```

Partial update spec. Only non-null fields are applied; a `null` value means "no change" and does not clear the field. To clear a field, save a full replacement `OZStoredCredential` via `OZStorageAdapter.save`.

#### OZStoredSession

```dart
class OZStoredSession {
  const OZStoredSession({
    required String credentialId,
    required String contractId,
    required int connectedAt,
    required int expiresAt,
  });

  final String credentialId;
  final String contractId;
  final int connectedAt;
  final int expiresAt;

  bool get isExpired;
}
```

#### OZCredentialDeploymentStatus

```dart
enum OZCredentialDeploymentStatus {
  pending,
  failed,
  deployed,
  occupied,
}
```

- `pending`: The wallet creation or the passkey addition is not confirmed on this device yet, or the app saved the credential.
- `failed`: The wallet creation or the passkey addition failed; `deploymentError` holds the reason.
- `deployed`: This device verified the passkey's wallet; the credential holds `birthWasmHash`.
- `occupied`: A wallet exists at the passkey's address, but its creation does not fit the accepted deployers, builds or constructor, or names another passkey; a sync or connect checks it again.

Transitions: [credential state machine](#ozcredentialmanager).

### OZInMemoryStorageAdapter

```dart
class OZInMemoryStorageAdapter implements OZStorageAdapter {
  OZInMemoryStorageAdapter();
}
```

Default fallback when `config.storage` is omitted. Stores all data in a Dart-isolate-local map and does not persist across application restarts. Concurrent calls are serialised through an internal Future-based lock so interleaved reads and writes never observe a partially-applied update.

**Security:** this adapter stores credential public-key bytes and session metadata in plain process memory. Suitable only for testing and development. Production apps must supply a platform-backed secure storage adapter.

All `OZInMemoryStorageAdapter` instances compare equal because two freshly-created instances are functionally identical (both empty); this makes the adapter usable as the default value of an enclosing data class without breaking that data class's structural equality.

### OZPlatformStorageAdapter (mobile)

```dart
class OZPlatformStorageAdapter implements OZStorageAdapter {
  OZPlatformStorageAdapter({MethodChannel? methodChannel});
}
```

Dispatches to the native platform's secure-storage plugin via the `com.soneso.stellar_flutter_sdk/smartaccount/storage` method channel.

- The Android side is backed by `EncryptedSharedPreferences` over the Android Keystore (AES-256-GCM for values, AES-256-SIV for keys).
- The Apple side is backed by the platform Keychain via the Security framework's `SecItem*` primitives.

Method-channel calls are dispatched in arrival order. The native handlers serialise concurrent operations using a platform-specific mutex on each side. Callers do not need to wrap calls in a Dart-side lock.

**Corruption handling:** `get`, `getByContract`, `getAll` and `getSession` throw `SmartAccountStorageReadFailed` (8001) for an entry that cannot be decoded, and so does `update`. `clear` removes the entries without decoding them.

The optional `methodChannel` parameter exists for testing only; production code must omit it so the shared channel name is used.

### OZIndexedDBStorageAdapter (web)

```dart
class OZIndexedDBStorageAdapter implements OZStorageAdapter {
  OZIndexedDBStorageAdapter({String dbName = defaultDbName});

  static const String defaultDbName = 'stellar_smart_account';

  Future<void> close();
  Future<void> deleteDatabase({String? name});
}
```

Browser IndexedDB-backed storage adapter; the recommended option for production web. The database name defaults to `stellar_smart_account` and can be overridden for test isolation. Stores credentials in a `credentials` object store with indices on `contractId`, `createdAt`, and `isPrimary`; sessions live in a `sessions` store keyed by `'current'`.

In addition to the `OZStorageAdapter` interface, exposes `close()` to release the database connection and `deleteDatabase({String? name})` to remove the database (useful in tests and account-deletion flows).

The class is a conditional-export facade: on web the real `IDBDatabase`-backed implementation is used; on non-web targets a stub is selected so cross-target code compiles. Construction succeeds and `close()` is a no-op on non-web; every other operation throws `UnsupportedError`.

### OZLocalStorageAdapter (web)

```dart
class OZLocalStorageAdapter implements OZStorageAdapter {
  OZLocalStorageAdapter({String keyPrefix = defaultKeyPrefix});

  static const String defaultKeyPrefix = 'stellar_sa_';
}
```

Browser `localStorage`-backed storage adapter. Approximately 5 MB capacity per origin, unencrypted. Inferior to `OZIndexedDBStorageAdapter` for production: prefer `OZIndexedDBStorageAdapter` unless you have a specific reason to use `localStorage` (for example synchronous compatibility with another stack).

The class is a conditional-export facade: on web the real `Storage`-backed implementation is used; on non-web targets a stub is selected. Construction succeeds on non-web; every storage operation throws `UnsupportedError`.

### OZExternalWalletAdapter abstract class

```dart
abstract class OZExternalWalletAdapter {
  const OZExternalWalletAdapter();

  Future<OZConnectedWallet?> connect();
  Future<void> disconnect();
  Future<void> disconnectByAddress(String address) async {}

  Future<OZSignAuthEntryResult> signAuthEntry(
    String preimageXdr, {
    OZSignAuthEntryOptions? options,
  });

  List<OZConnectedWallet> getConnectedWallets();
  bool canSignFor(String address);
  OZConnectedWallet? getWalletForAddress(String address) => null;
}
```

Protocol for integrating external wallets (Freighter, LOBSTR, and so on) into the multi-signer pipeline. Concrete adapters extend this class so they inherit the no-op defaults for `disconnectByAddress` and `getWalletForAddress`.

**signAuthEntry contract:** the SDK supplies a base64-encoded `HashIDPreimage` XDR. The wallet must base64-decode the preimage bytes, SHA-256 hash them, Ed25519-sign the 32-byte hash, and return the 64-byte raw signature base64-encoded. The SDK handles auth-entry construction and signature framing. Adapters that omit the SHA-256 step, sign a different payload, or return a non-canonical encoding produce a signature that the Soroban host rejects at submission time, surfacing as `SmartAccountTransactionException.simulationFailed` during the post-sign re-simulation.

### Supporting types

#### OZConnectedWallet

```dart
class OZConnectedWallet {
  const OZConnectedWallet({
    required String address,
    required String walletId,
    required String walletName,
  });

  final String address;
  final String walletId;
  final String walletName;
}
```

- `address`: Stellar G-address of the connected wallet.
- `walletId`: Unique wallet identifier (for example `freighter`, `lobstr`).
- `walletName`: Human-readable display name.

#### OZSignAuthEntryOptions

```dart
class OZSignAuthEntryOptions {
  const OZSignAuthEntryOptions({String? networkPassphrase, String? address});

  final String? networkPassphrase;
  final String? address;
}
```

#### OZSignAuthEntryResult

```dart
class OZSignAuthEntryResult {
  const OZSignAuthEntryResult({
    required String signedAuthEntry,
    String? signerAddress,
  });

  final String signedAuthEntry;
  final String? signerAddress;
}
```

- `signedAuthEntry`: Base64-encoded raw Ed25519 signature (64 bytes).
- `signerAddress`: Stellar G-address that produced the signature. May be `null` if the wallet does not report the signer address; callers can then assume the signature came from the requested address.

---

## Indexer Client

The SDK includes an indexer client for reverse lookups from signer credentials to smart account contracts. The indexer is auto-configured for testnet and mainnet when no explicit URL is provided.

### Using via OZSmartAccountKit (Recommended)

```dart
final kit = OZSmartAccountKit.create(config: config);

// indexerClient is null when no indexer URL is configured
// (no explicit indexerUrl and no default for the network).

// Discover contracts by credential ID
final contracts = await kit.indexerClient?.lookupByCredentialId(credentialId);

// Discover contracts by signer address
final byAddress = await kit.indexerClient?.lookupByAddress('GABC...');

// Get full contract details (rules, signers, policies)
final details = await kit.indexerClient?.getContract('CABC...');

// Health and stats
final healthy = await kit.indexerClient?.isHealthy();
final stats = await kit.indexerClient?.getStats();
```

### Using OZIndexerClient Directly

```dart
// Create a client for a specific network (uses the default indexer URL).
// Returns null when no default URL is configured for the network.
final indexer =
    OZIndexerClient.forNetwork('Test SDF Network ; September 2015');

// Or with a custom URL
final custom = OZIndexerClient(
  'https://testnet.mercurydata.app/rest/smart-account-indexer',
  timeout: Duration(seconds: 10),
);
```

### Constructor

```dart
OZIndexerClient(String indexerUrl, {Duration? timeout});
```

| Parameter | Type | Description |
|-----------|------|-------------|
| `indexerUrl` | `String` | Indexer service URL. Must be HTTPS, or `http://localhost…` for local development. |
| `timeout` | `Duration?` | Per-request timeout (default: `OZConstants.defaultIndexerTimeoutMs`, 10 s). The connect timeout is capped at `OZConstants.maxIndexerConnectTimeoutMs`. |

**Throws**: `SmartAccountConfigurationException.invalidConfig` for blank, non-HTTPS, or host-less URLs.

The injected-Dio test-only constructor `OZIndexerClient.withDio` is `@visibleForTesting`; the injected client is not closed by `close`.

### Factory Methods

#### forNetwork

```dart
static OZIndexerClient? forNetwork(
  String networkPassphrase, {
  Duration? timeout,
});
```

Creates an `OZIndexerClient` using the default indexer URL for a known network. Returns `null` when no default URL is configured for the network. The optional `timeout` is forwarded to the constructor.

#### getDefaultUrl

```dart
static String? getDefaultUrl(String networkPassphrase);
```

Returns the default indexer URL for the given network passphrase, or `null` when unknown. The companion static getter `defaultIndexerUrls` exposes the full passphrase-to-URL map as an unmodifiable view.

### Methods

#### lookupByCredentialId

```dart
Future<OZCredentialLookupResponse> lookupByCredentialId(
  String credentialId, {
  dio.CancelToken? cancelToken,
});
```

Finds all smart account contracts where the given credential is registered as a signer. `credentialId` must be Base64URL-encoded (RFC 4648, no padding); it is decoded and re-encoded as lowercase hex for the indexer API. The optional `cancelToken` aborts the in-flight request.

**Returns**: `OZCredentialLookupResponse`

**Throws**: `SmartAccountValidationException.invalidInput` when `credentialId` is not valid base64url; `SmartAccountIndexerException.requestFailed` (10001) for network or non-2xx errors (cancellation surfaces here with a `Request cancelled` message), and for an answer that is no valid schema-2 answer or concerns another credential; `SmartAccountIndexerException.timeout` when the request exceeds the configured timeout.

---

#### lookupByAddress

```dart
Future<OZAddressLookupResponse> lookupByAddress(
  String address, {
  dio.CancelToken? cancelToken,
});
```

Finds all smart account contracts where the given address is registered as a signer. Accepts both G-addresses (Stellar accounts) and C-addresses (contracts). The optional `cancelToken` aborts the in-flight request.

**Returns**: `OZAddressLookupResponse`

**Throws**: `SmartAccountValidationException` when the address format is invalid; `SmartAccountIndexerException.requestFailed` for network or non-2xx errors; `SmartAccountIndexerException.timeout` on timeout.

---

#### getContract

```dart
Future<OZContractDetailsResponse> getContract(
  String contractId, {
  dio.CancelToken? cancelToken,
});
```

Retrieves full details for a smart account contract including all context rules, signers, and policies. `contractId` must be a `C...` contract address. The optional `cancelToken` aborts the in-flight request.

**Returns**: `OZContractDetailsResponse`

**Throws**: `SmartAccountValidationException` when the contract ID format is invalid; `SmartAccountIndexerException.requestFailed` for network or non-2xx errors; `SmartAccountIndexerException.timeout` on timeout.

---

#### getStats

```dart
Future<OZIndexerStatsResponse> getStats({dio.CancelToken? cancelToken});
```

Returns indexer service statistics (total events, unique contracts, unique credentials, ledger range, per-event-type breakdown). The optional `cancelToken` aborts the in-flight request.

**Returns**: `OZIndexerStatsResponse`

**Throws**: `SmartAccountIndexerException.requestFailed` for network or non-2xx errors; `SmartAccountIndexerException.timeout` on timeout.

---

#### isHealthy

```dart
Future<bool> isHealthy({dio.CancelToken? cancelToken});
```

Returns `true` only when the indexer responds with HTTP 2xx and a JSON body whose `status` field equals `ok`. Any network failure, timeout, non-2xx status, cancellation, or malformed body returns `false`. This method never throws.

---

#### close

```dart
Future<void> close();
```

Closes the underlying HTTP client and is idempotent. The client must not be used after calling this. When using via `kit.indexerClient`, the kit's `close()` handles this automatically. A client created via `withDio` does not close the injected Dio instance.

---

### Response Types

All response types carry `fromJson` / `toJson` for cross-process serialisation.

#### OZCredentialLookupResponse

```dart
class OZCredentialLookupResponse {
  final String credentialId;
  final List<OZIndexedContractSummary> contracts;
  final int count;
  final int schema;
  final bool complete;
  final int indexedThroughLedger;
  final List<String>? incompleteReasons;
}
```

Result of a credential-ID lookup: the queried credential as the indexer returns it (hex), the matching contracts, and their total count. `schema` is always 2. `complete` tells whether every fact of the answer is available and current, `indexedThroughLedger` is the last ledger the indexer has processed, and `incompleteReasons` names why an answer is incomplete (`reducer_errors`, `index_behind`).

#### OZAddressLookupResponse

```dart
class OZAddressLookupResponse {
  final String signerAddress;
  final List<OZIndexedContractSummary> contracts;
  final int count;
}
```

Result of a signer-address lookup: the queried address, the matching contracts, and their total count.

#### OZContractDetailsResponse

```dart
class OZContractDetailsResponse {
  final String contractId;
  final OZIndexedContractSummary summary;
  final List<OZIndexedContextRule> contextRules;
}
```

Full details for a single contract: its summary plus every context rule with the rule's signers and policies.

#### OZIndexedContractSummary

```dart
class OZIndexedContractSummary {
  final String contractId;
  final int contextRuleCount;
  final int externalSignerCount;
  final int delegatedSignerCount;
  final int nativeSignerCount;
  final int firstSeenLedger;
  final int lastSeenLedger;
  final List<int> contextRuleIds;
}
```

Aggregate counts and metadata for a contract, including per-signer-kind tallies and the ledger range over which it was observed.

#### OZIndexedContextRule

```dart
class OZIndexedContextRule {
  final int contextRuleId;
  final List<OZIndexedSigner> signers;
  final List<OZIndexedPolicy> policies;
}
```

A single context rule as reported by the indexer, with its registered signers and attached policies.

#### OZIndexedSigner

```dart
class OZIndexedSigner {
  final String signerType;      // "External", "Delegated", or "Native"
  final String? signerAddress;  // Stellar address (Delegated signers)
  final String? credentialId;   // Hex-encoded credential ID (External signers)
}
```

A signer within a context rule. `signerAddress` is populated for delegated signers; `credentialId` for external (WebAuthn) signers.

#### OZIndexedPolicy

```dart
class OZIndexedPolicy {
  final String policyAddress;
  final Object? installParams;  // Policy-specific parameters (untyped JSON)
}
```

A policy attached to a context rule. `installParams` preserves whatever JSON shape (object, array, primitive, or `null`) the indexer reports.

#### OZIndexerStatsResponse

```dart
class OZIndexerStatsResponse {
  final OZIndexerStats stats;
}
```

Wrapper around the indexer's `/api/stats` payload.

#### OZIndexerStats

```dart
class OZIndexerStats {
  final int totalEvents;
  final int uniqueContracts;
  final int uniqueCredentials;
  final int firstLedger;
  final int lastLedger;
  final List<OZEventTypeCount> eventTypes;
}
```

Aggregate indexer statistics: total events processed, unique contract and credential counts, the indexed ledger range, and a per-event-type breakdown.

#### OZEventTypeCount

```dart
class OZEventTypeCount {
  final String eventType;  // e.g. "signer_added"
  final int count;
}
```

Number of events observed for a single event type, embedded in `OZIndexerStats`.

#### OZIndexerHealthCheckResponse

```dart
class OZIndexerHealthCheckResponse {
  final String status;  // typically "ok"
}
```

Health-check payload returned by the indexer root endpoint and consumed internally by `isHealthy`.

---

## Relayer Client

The SDK includes a relayer client for fee-sponsored transaction submission. When configured, the SDK automatically routes wallet transactions through the relayer so users don't need XLM to pay fees.

### Using via OZSmartAccountKit (Recommended)

```dart
final config = OZSmartAccountConfig(
  // ... other config
  relayerUrl: 'https://my-relayer-proxy.example.com',
  // A funded account you control; the RPC route below needs it.
  deployerKeypair: deployerKeypair,
);
final kit = OZSmartAccountKit.create(config: config);
await kit.walletOperations.connectWallet(
  options: const OZConnectWalletOptions(prompt: true),
);

await kit.transactionOperations.transfer(
  tokenContract: tokenContract,
  recipient: recipient,
  amount: '10',
);

// Bypass the relayer for a specific operation.
await kit.transactionOperations.transfer(
  tokenContract: tokenContract,
  recipient: recipient,
  amount: '10',
  forceMethod: OZSubmissionMethod.rpc,
);

// Access the relayer client directly. relayerClient is null when no
// relayer URL is configured.
await kit.relayerClient?.sendXdr(transactionEnvelope);
```

### Constructor

```dart
OZRelayerClient(String relayerUrl, {Duration? timeout});
```

| Parameter | Type | Description |
|-----------|------|-------------|
| `relayerUrl` | `String` | Relayer endpoint URL. Must be HTTPS, or `http://localhost…` for local development. |
| `timeout` | `Duration?` | Default per-request timeout (default: `OZConstants.defaultRelayerTimeoutMs`, 6 min). The connect timeout is capped at `OZConstants.maxRelayerConnectTimeoutMs`. |

**Throws**: `SmartAccountConfigurationException.invalidConfig` if `relayerUrl` is blank or not HTTPS.

The injected-Dio test-only constructor `OZRelayerClient.withDio` is `@visibleForTesting`; the injected client is not closed by `close`.

Whether a relayer is in use is determined by `kit.relayerClient` being non-`null`, which the kit sets from the configured `relayerUrl`. A constructed `OZRelayerClient` is always configured, since the constructor rejects invalid URLs.

### Methods

#### send

```dart
Future<OZRelayerResponse> send(
  XdrHostFunction hostFunction,
  List<XdrSorobanAuthorizationEntry> authEntries, {
  int? perRequestTimeoutMs,
  dio.CancelToken? cancelToken,
});
```

Submits a host function with signed authorization entries for fee sponsoring. The relayer builds the transaction from its components, pays, and submits it. Used when no source-account auth entry exists. XDR-to-base64 encoding is handled internally. The optional `perRequestTimeoutMs` overrides the client-level timeout for this call; `cancelToken` aborts the in-flight request.

This method does not throw. All error conditions, including encoding failures, timeouts, and cancellation, are returned in the `OZRelayerResponse`.

**Returns**: `OZRelayerResponse`

---

#### sendXdr

```dart
Future<OZRelayerResponse> sendXdr(
  XdrTransactionEnvelope transactionEnvelope, {
  int? perRequestTimeoutMs,
  dio.CancelToken? cancelToken,
});
```

Submits a complete signed transaction envelope for fee-bumping, preserving the inner signature. Used when the transaction contains source-account auth entries that require the deployer signature, and for a wallet deployment by your own `deployerKeypair`. XDR-to-base64 encoding is handled internally. The optional `perRequestTimeoutMs` overrides the client-level timeout for this call; `cancelToken` aborts the in-flight request.

For the hash that a wallet deployment needs, see the **Throws** section of [`createWallet`](#createwallet).

This method does not throw. All error conditions are returned in the `OZRelayerResponse`.

**Returns**: `OZRelayerResponse`

---

#### close

```dart
Future<void> close();
```

Closes the underlying HTTP client and is idempotent. When using via `kit.relayerClient`, the kit's `close()` handles this automatically. A client created via `withDio` does not close the injected Dio instance.

---

### Response and Error Types

#### OZRelayerResponse

```dart
class OZRelayerResponse {
  const OZRelayerResponse({
    required bool success,
    String? transactionId,
    String? hash,
    String? status,
    String? error,
    String? errorCode,
    Object? details,
  });

  final bool success;
  final String? transactionId;
  final String? hash;
  final String? status;
  final String? error;
  final String? errorCode;
  final Object? details;
}
```

| Property | Type | Description |
|----------|------|-------------|
| `success` | `bool` | Whether the relayer reported the submission as successful. |
| `transactionId` | `String?` | Transaction ID assigned by the relayer, when reported. |
| `hash` | `String?` | Transaction hash on the Stellar network if submission succeeded. For the hash that a wallet deployment needs, see [`createWallet`](#createwallet). |
| `status` | `String?` | Transaction status (e.g. `PENDING`, `SUCCESS`, `ERROR`). |
| `error` | `String?` | Error message if the request failed. Not further truncated; the body is bounded by `maxRelayerResponseBytes`. |
| `errorCode` | `String?` | Error code for programmatic handling (see `OZRelayerErrorCodes`). Cancellation yields a `null` `errorCode`. |
| `details` | `Object?` | Additional error details (JSON object or value) from the relayer. |

#### OZRelayerErrorCodes

```dart
class OZRelayerErrorCodes {
  static const String invalidParams = 'INVALID_PARAMS';
  static const String invalidXdr = 'INVALID_XDR';
  static const String poolCapacity = 'POOL_CAPACITY';
  static const String simulationFailed = 'SIMULATION_FAILED';
  static const String onchainFailed = 'ONCHAIN_FAILED';
  static const String invalidTimeBounds = 'INVALID_TIME_BOUNDS';
  static const String feeLimitExceeded = 'FEE_LIMIT_EXCEEDED';
  static const String unauthorized = 'UNAUTHORIZED';
  static const String timeout = 'TIMEOUT';
}
```

String constants identifying known relayer failure conditions. The string value of each constant equals the constant name so it can be compared directly against the `errorCode` field of an `OZRelayerResponse`.

---

## Auth Helpers

### OZSmartAccountAuth

Static helpers for building authorisation payload hashes and attaching pre-computed signatures to authorisation entries. Used internally by the transaction pipeline; exposed for advanced flows that build and sign auth entries by hand.

```dart
enum OZAuthDigestScheme { legacyConcat, preimageV1 }

class OZEntryAuthDigest {
  final Uint8List signaturePayload;
  final Uint8List authDigest;
  final List<XdrSCVal> delegatedAuthArgs;
}

abstract class OZSmartAccountAuth {
  static Future<OZEntryAuthDigest> computeEntryAuthDigest(
    XdrSorobanAuthorizationEntry entry,
    int expirationLedger,
    String networkPassphrase,
    List<int> contextRuleIds,
    OZAuthDigestScheme scheme,
  );

  @Deprecated('Computes the stellar-accounts 0.7 digest only. Use computeEntryAuthDigest with the OZAuthDigestScheme of the code the wallet runs.')
  static Future<Uint8List> buildAuthDigest(
    Uint8List signaturePayload,
    List<int> contextRuleIds,
  );

  static Future<Uint8List> buildAuthPayloadHash(
    XdrSorobanAuthorizationEntry entry,
    int expirationLedger,
    String networkPassphrase,
  );

  static Future<Uint8List> buildSourceAccountAuthPayloadHash(
    XdrSorobanAuthorizationEntry entry,
    XdrSCAddress address,
    XdrInt64 nonce,
    int expirationLedger,
    String networkPassphrase, {
    bool useUpgradedAuth = true,
  });

  static Future<XdrSorobanAuthorizationEntry> signAuthEntry({
    required XdrSorobanAuthorizationEntry entry,
    required OZSmartAccountSigner signer,
    required OZSmartAccountSignature signature,
    required int expirationLedger,
    List<int> contextRuleIds = const <int>[],
  });

  static XdrSorobanAuthorizationEntry addRawSignatureMapEntry({
    required XdrSorobanAuthorizationEntry entry,
    required XdrSCVal signerKey,
    required XdrSCVal signatureValue,
    List<int> contextRuleIds = const <int>[],
  });
}
```

- `computeEntryAuthDigest`: Returns the entry's signature payload, the auth digest that External signers sign, and the `__check_auth` arguments that Delegated signers authorize. The digest is `SHA-256(signaturePayload || contextRuleIds.toXDR())` for `OZAuthDigestScheme.legacyConcat` (stellar-accounts 0.7) and `SHA-256(XDR(AuthDigestPreimage))` for `preimageV1` (0.8.0). Pass the scheme of the wallet's code; the contract rejects a signature over the other digest.
- `buildAuthDigest`: Deprecated. Computes the `legacyConcat` digest only; use `computeEntryAuthDigest` with the wallet's scheme.
- `buildAuthPayloadHash`: Builds the authorization payload hash for an entry with address credentials (legacy `ADDRESS` or `ADDRESS_V2`; the arm selects the preimage type, and an `ADDRESS_WITH_DELEGATES` entry throws). The hash is the signature payload that `computeEntryAuthDigest` binds into the auth digest, and that digest is the WebAuthn challenge.
- `buildSourceAccountAuthPayloadHash`: Variant for source-account credentials, typically used when converting them to address credentials for relayer fee sponsoring. `address`, `nonce`, and `expirationLedger` are the values the new credentials will carry; `useUpgradedAuth` selects the arm the hash is built for — `ADDRESS_V2` with its address-bound preimage by default, the legacy `ADDRESS` arm when `false`. The submitted credentials must match both the address and the arm.
- `signAuthEntry`: Attaches a pre-computed `signature` to an authorisation entry. Does not perform cryptographic signing. Returns a fresh entry; when `contextRuleIds` is non-empty it overrides any existing identifiers in the payload.
- `addRawSignatureMapEntry`: Adds a raw key/value entry to an auth entry's signature map. Used for delegated-signer placeholders where the value is `Bytes` rather than a signature.

Neither `signAuthEntry` nor `addRawSignatureMapEntry` checks whether the entry changes the smart account; the signing pipelines of the kit make that check.

### OZSmartAccountAuthPayload

```dart
class OZSmartAccountAuthPayload {
  OZSmartAccountAuthPayload({
    required Map<OZSmartAccountSigner, Uint8List> signers,
    required List<int> contextRuleIds,
  });

  final Map<OZSmartAccountSigner, Uint8List> signers;
  final List<int> contextRuleIds;
}
```

In-memory representation of the smart-account contract `AuthPayload` named struct: `context_rule_ids` (a `Vec<U32>`) and `signers` (a map from signer `ScVal` to `Bytes(sig)`). The `signers` map is mutable so the codec and signer pipeline can upsert in place.

### OZSmartAccountAuthPayloadCodec

```dart
abstract class OZSmartAccountAuthPayloadCodec {
  static OZSmartAccountAuthPayload read(XdrSCVal signatureScVal);
  static XdrSCVal write(OZSmartAccountAuthPayload payload);
  static void upsertSigner(
    OZSmartAccountAuthPayload payload,
    OZSmartAccountSigner signer,
    Uint8List signatureBytes,
  );
  static OZSmartAccountSigner signerFromScVal(XdrSCVal scVal);
}
```

Codec for reading and writing `OZSmartAccountAuthPayload` to and from `XdrSCVal`. Inner signer entries are sorted in the Soroban host's ScMap key order (semantic content order), matching how the contract materializes the signers map.

- `read`: Accepts `SCV_VOID` (returns an empty payload) and `SCV_MAP` (the full payload).
- `write`: Encodes the payload with alphabetically ordered outer keys and sorted inner signer entries.
- `upsertSigner`: Mutates `payload.signers` to add or replace the entry for `signer`.
- `signerFromScVal`: Decodes a signer-key `ScVal` back into the matching `OZSmartAccountSigner` value.

### Signature types

#### OZSmartAccountSignature (sealed)

```dart
sealed class OZSmartAccountSignature {
  const OZSmartAccountSignature();
  XdrSCVal toScVal();
  Uint8List toAuthPayloadBytes();
}
```

Base for the three concrete signature types.

**`toScVal()`** — converts the signature to its `XdrSCVal` representation. Keys are in alphabetical order where applicable.

**`toAuthPayloadBytes()`** — returns the raw bytes to embed in the on-wire signers map of `OZSmartAccountAuthPayload`. Content is verifier-dependent:

| Signature type | Content |
|---|---|
| `OZWebAuthnSignature` | XDR-encoded `XdrSCVal` (3-field Map) |
| `OZEd25519Signature` | Raw 64-byte signature (no XDR wrapper) |
| `OZPolicySignature` | XDR-encoded `XdrSCVal` (empty Map) |

For `OZEd25519Signature` the Ed25519 verifier contract expects `BytesN<64>` — exactly 64 raw bytes. XDR-wrapping inflates beyond 64 bytes and causes the contract to reject the signature.

#### OZWebAuthnSignature

```dart
final class OZWebAuthnSignature extends OZSmartAccountSignature {
  OZWebAuthnSignature({
    required Uint8List authenticatorData,
    required Uint8List clientData,
    required Uint8List signature,
  });

  final Uint8List authenticatorData;
  final Uint8List clientData;
  final Uint8List signature;
}
```

WebAuthn signature from a passkey authentication ceremony.

- `signature` must be in compact 64-byte format (`r || s`) with a normalised low-S value to prevent malleability. Constructor throws `SmartAccountValidationException.invalidInput` otherwise.
- The on-chain map field is named `client_data` (not `client_data_json`) and keys are emitted in alphabetical order: `authenticator_data`, `client_data`, `signature`.
- `toAuthPayloadBytes()` returns the XDR-encoded 3-field map.
- Equality uses constant-time byte comparison.

#### OZEd25519Signature

```dart
final class OZEd25519Signature extends OZSmartAccountSignature {
  OZEd25519Signature({
    required Uint8List publicKey,
    required Uint8List signature,
  });

  final Uint8List publicKey;
  final Uint8List signature;
}
```

Ed25519 signature with a 32-byte public key and a 64-byte signature. Constructor throws `SmartAccountValidationException.invalidInput` when either length is wrong.

`toScVal()` returns the raw 64-byte signature as `XdrSCVal.forBytes(...)`. `toAuthPayloadBytes()` also returns the raw 64-byte signature — no XDR wrapper — because the Ed25519 verifier contract expects `BytesN<64>` directly. The public key is supplied separately from the smart account's on-chain `External(verifier, key_data)` storage and is NOT transmitted in the auth payload. The `publicKey` field is retained on the struct for local Ed25519 signature verification before submission.

#### OZPolicySignature

```dart
final class OZPolicySignature extends OZSmartAccountSignature {
  static const OZPolicySignature instance;
}
```

Singleton policy-authorisation signature, encoded as an empty `ScMap`. Indicates the rule's policy stack determines authorisation (for example spending limits, threshold signatures, or time-based restrictions). Obtain the canonical value via `OZPolicySignature.instance`. `toAuthPayloadBytes()` returns the XDR-encoded empty map.

---

## Builder Helpers

### OZBuilders

Static helpers for `OZContextRuleType` and parsed-rule utilities.

```dart
class OZBuilders {
  static OZContextRuleType createDefaultContextType();
  static OZContextRuleType createCallContractContextType(String contractAddress);
  static OZContextRuleType createCreateContractContextTypeFromHex(String wasmHashHex);
  static OZContextRuleType createCreateContractContextTypeFromBytes(Uint8List wasmHash);
  static OZContextRuleType createCreateContractExternalRefContextType(String owner, String tag);

  static List<OZSmartAccountSigner> collectUniqueSignersFromRules(
    List<OZParsedContextRule> rules,
  );
}
```

- `createDefaultContextType`: Returns `OZContextRuleTypeDefault`. Matches any context.
- `createCallContractContextType`: Returns `OZContextRuleTypeCallContract` for the supplied contract address. Validates the address.
- `createCreateContractContextTypeFromHex`: Returns `OZContextRuleTypeCreateContract` from a hex-encoded WASM hash (optionally `0x`-prefixed); must decode to 32 bytes.
- `createCreateContractContextTypeFromBytes`: Returns `OZContextRuleTypeCreateContract` from raw WASM-hash bytes; must be exactly 32 bytes.
- `createCreateContractExternalRefContextType`: Returns `OZContextRuleTypeCreateContractExternalRef` for deployments from the executable reference that the `owner` contract stores under `tag` (CAP-85). Throws `SmartAccountInvalidAddress` when `owner` is not a contract address.
- `collectUniqueSignersFromRules`: Returns the unique signers from `rules`, removing duplicates across rules. First occurrence wins.

Automatic rule resolution matches a create-contract invocation whose executable is a CAP-85 external reference to an `OZContextRuleTypeCreateContractExternalRef` rule with the same owner and tag, or to a Default rule. For a Stellar Asset Contract executable, which carries neither a WASM hash nor a reference, it throws `SmartAccountValidationException.invalidInput` during signing.

### OZContextRuleType (sealed)

```dart
sealed class OZContextRuleType {
  const OZContextRuleType();
  XdrSCVal toScVal();
}

final class OZContextRuleTypeDefault extends OZContextRuleType {
  const OZContextRuleTypeDefault();
}

final class OZContextRuleTypeCallContract extends OZContextRuleType {
  const OZContextRuleTypeCallContract(String contractAddress);
  final String contractAddress;
}

final class OZContextRuleTypeCreateContract extends OZContextRuleType {
  OZContextRuleTypeCreateContract(Uint8List wasmHash);
  final Uint8List wasmHash;
}

final class OZContextRuleTypeCreateContractExternalRef extends OZContextRuleType {
  const OZContextRuleTypeCreateContractExternalRef(String owner, String tag);
  final String owner;
  final String tag;
}
```

`toScVal` produces:

- `OZContextRuleTypeDefault` → `Vec([Symbol("Default")])`
- `OZContextRuleTypeCallContract` → `Vec([Symbol("CallContract"), Address(contractAddress)])`
- `OZContextRuleTypeCreateContract` → `Vec([Symbol("CreateContract"), Bytes(wasmHash)])`
- `OZContextRuleTypeCreateContractExternalRef` → `Vec([Symbol("CreateContractExternalRef"), Address(owner), String(tag)])`

`toString` prints a value as `Default`, `CallContract:<contract address>`, `CreateContract:<WASM hash in lowercase hex>` or `CreateContractExternalRef:<owner>:<tag>`. The context rule resolution errors name the context in this form.

`OZContextRuleTypeCreateContract` defensively copies the supplied `wasmHash` and uses constant-time byte equality.

### OZParsedContextRule

```dart
class OZParsedContextRule {
  const OZParsedContextRule({
    required int id,
    required OZContextRuleType contextType,
    required String name,
    required List<OZSmartAccountSigner> signers,
    required List<int> signerIds,
    required List<String> policies,
    required List<int> policyIds,
    int? validUntil,
  });
}
```

Parsed representation of a context rule loaded from on-chain storage. `signers` and `signerIds` are positionally aligned, as are `policies` and `policyIds`.

### OZSmartAccountBuilders

Static helpers for OpenZeppelin smart-account signers and policy parameters.

```dart
abstract class OZSmartAccountBuilders {
  // Signer builders
  static OZDelegatedSigner createDelegatedSigner(String publicKey);
  static OZExternalSigner createExternalSigner(String verifierAddress, Uint8List keyData);
  static OZExternalSigner createWebAuthnSigner({
    required String webauthnVerifierAddress,
    required Uint8List publicKey,
    required Uint8List credentialId,
  });
  static OZExternalSigner createEd25519Signer({
    required String ed25519VerifierAddress,
    required Uint8List publicKey,
  });

  // Signer inspection
  static Uint8List? getCredentialIdFromSigner(OZSmartAccountSigner signer);
  static Uint8List? getPublicKeyFromSigner(OZSmartAccountSigner signer);
  static String? getCredentialIdStringFromSigner(OZSmartAccountSigner signer);
  static bool isDelegatedSigner(OZSmartAccountSigner signer);
  static bool isExternalSigner(OZSmartAccountSigner signer);

  // Signer matching
  static bool signerMatchesCredential(OZSmartAccountSigner signer, Uint8List credentialId);
  static bool signerMatchesCredentialId(OZSmartAccountSigner signer, String credentialId);
  static bool signerMatchesAddress(OZSmartAccountSigner signer, String address);

  // Signer comparison and deduplication
  static bool signersEqual(OZSmartAccountSigner a, OZSmartAccountSigner b);
  static String getSignerKey(OZSmartAccountSigner signer);
  static List<OZSmartAccountSigner> collectUniqueSigners(List<OZSmartAccountSigner> signers);
}
```

**Notes on individual helpers:**

- `getCredentialIdStringFromSigner` returns the Base64URL-encoded credential ID without trailing `=` padding, matching the canonical form produced by the connect path.
- `getPublicKeyFromSigner` returns the 65-byte uncompressed secp256r1 public key for WebAuthn signers, and `null` for delegated or Ed25519 signers.
- `signerMatchesCredentialId` ignores trailing `=` padding on either side so padded and unpadded forms compare interchangeably.
- `signersEqual` compares the address for delegated signers, and the verifier address plus byte-content of the key data for external signers.
- `collectUniqueSigners` preserves the first occurrence of each duplicate, keyed by `getSignerKey`.

---

## Utilities

### SmartAccountUtils

Static helpers for WebAuthn signature processing, public-key extraction, and contract-address derivation. Operates on raw byte material independently of any platform WebAuthn API.

```dart
abstract class SmartAccountUtils {
  static Uint8List normalizeSignature(Uint8List derSignature);

  static Uint8List extractPublicKeyFromRegistration({
    Uint8List? publicKey,
    Uint8List? authenticatorData,
    Uint8List? attestationObject,
  });

  static Uint8List getContractSalt(Uint8List credentialId);

  static String deriveContractAddress({
    required Uint8List credentialId,
    required String deployerPublicKey,
    required String networkPassphrase,
  });
}
```

- `normalizeSignature`: Converts a DER-encoded secp256r1 signature into the 64-byte compact `r || s` form with `s` normalised to the lower half of the curve order (low-S). Throws `SmartAccountValidationException.invalidInput` on malformed DER.
- `extractPublicKeyFromRegistration`: A non-empty `publicKey` decides alone: it must be a 65-byte uncompressed point or a P-256 SubjectPublicKeyInfo. Otherwise the COSE key of `authenticatorData` is read, and only without `authenticatorData` that of the `authData` in `attestationObject`. Every key is checked on the P-256 curve; a failed check throws `SmartAccountInvalidInput` (7003). `createWallet` and `addNewPasskeySigner` read registration keys this way.
- `getContractSalt`: Returns `SHA-256(credentialId)`, the salt used in contract-address derivation.
- `deriveContractAddress`: Computes the deterministic smart-account contract address from the credential ID, deployer public key, and network passphrase.

---

## Selected Signer

### OZSelectedSigner (sealed)

```dart
sealed class OZSelectedSigner {
  const OZSelectedSigner();
}
```

Selects a signer to participate in a multi-signature operation. There is no implicit connected passkey: to include it, supply an `OZSelectedSignerPasskey` entry referencing it.

### OZSelectedSignerPasskey

```dart
final class OZSelectedSignerPasskey extends OZSelectedSigner {
  const OZSelectedSignerPasskey({
    String? credentialId,
    Uint8List? credentialIdBytes,
    Uint8List? keyData,
    List<String>? transports,
  });

  final String? credentialId;
  final Uint8List? credentialIdBytes;
  final Uint8List? keyData;
  final List<String>? transports;
}
```

A WebAuthn passkey signer entry. Each instance triggers one OS WebAuthn authentication prompt.

- `credentialId`: Base64URL-encoded credential ID for display and lookup.
- `credentialIdBytes`: Raw credential ID bytes for the WebAuthn `allowCredentials` constraint. When `null`, the browser or OS may prompt for any credential.
- `keyData`: External-signer key data (uncompressed secp256r1 public key concatenated with the credential ID bytes, in that order). Every multi-signer method requires it.
- `transports`: Optional WebAuthn transport hints (`internal`, `hybrid`, `usb`, `nfc`, `ble`). When `credentialIdBytes` is `null` the transports are dropped and the multi-signer pipeline leaves `allowCredentials` unset entirely.

### OZSelectedSignerWallet

```dart
final class OZSelectedSignerWallet extends OZSelectedSigner {
  const OZSelectedSignerWallet(String address);

  final String address;
}
```

A delegated wallet signer identified by its Stellar G-address. The address must have been registered as a `Delegated` signer on the smart-account contract, and the external wallet adapter must be able to sign for it.

### OZSelectedSignerEd25519

```dart
final class OZSelectedSignerEd25519 extends OZSelectedSigner {
  const OZSelectedSignerEd25519({
    required String verifierAddress,
    required Uint8List publicKey,
  });

  final String verifierAddress;
  final Uint8List publicKey;
}
```

An Ed25519 external signer identified by its verifier contract address and 32-byte public key. The `(verifierAddress, publicKey)` pair identifies the on-chain `External(verifierAddress, publicKey)` signer slot.

- `verifierAddress` — C-strkey of the Ed25519 verifier contract registered as part of the on-chain `External(verifierAddress, publicKey)` signer entry. The smart-account contract calls this verifier during `__check_auth` to validate the Ed25519 signature.
- `publicKey` — 32-byte Ed25519 public key identifying the signer slot on the smart account. Must match the public key registered in the on-chain signer entry.

`OZSelectedSignerEd25519` carries no signing material. It is a pure identifier; the signing capability must be registered on `kit.externalSigners` before the multi-signer pipeline executes — either by calling [`kit.externalSigners.addEd25519FromRawKey`](#added25519fromrawkey) at runtime, or by supplying `config.externalEd25519Adapter` at kit construction. The kit resolves the signing source automatically when `OZSelectedSignerEd25519` appears in `selectedSigners`.

Value equality compares both fields. `publicKey` equality is byte-by-byte.

Construct the kit and register the Ed25519 signing source exactly as shown in
[`addEd25519FromRawKey`](#added25519fromrawkey). With `kit` and
`ed25519PublicKey` in hand, route a multi-signer call:

```dart
// Example: transfer authorized by three different signer kinds in one call.
// `kit`, `ed25519VerifierAddress`, and `ed25519PublicKey` come from the
// addEd25519FromRawKey snippet above.
final result = await kit.multiSignerManager.multiSignerTransfer(
  tokenContract:
      'CDLZFC3SYJYDZT7K67VZ75HPJVIEUVNIXF47ZG2FB2RMQQVU2HHGCYSC',
  recipient:
      'GA7QYNF7SOWQ3GLR2BGMZEHXAVIRZA4KVWLTJJFC7MGXUA74P7UJVSGZ',
  amount: '10',
  selectedSigners: <OZSelectedSigner>[
    OZSelectedSignerPasskey(credentialId: savedCredId, keyData: savedKeyData),
    OZSelectedSignerWallet('GA7QYNF7SOWQ3GLR2BGMZEHXAVIRZA4KVWLTJJFC7MGXUA74P7UJVSGZ'),
    OZSelectedSignerEd25519(
      verifierAddress: ed25519VerifierAddress,
      publicKey: ed25519PublicKey,
    ),
  ],
);
```

See also: [`OZExternalSignerManager.addEd25519FromRawKey`](#added25519fromrawkey), [`OZExternalSignerManager.signEd25519AuthDigest`](#signed25519authdigest).

---

## Error Handling Example

Every smart-account failure is a `SmartAccountException` subclass (see [Errors](#errors)). Catch concrete subtypes for fine-grained recovery and fall back to the sealed base for everything else.

```dart
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

Future<void> sendOrRecover(OZSmartAccountKit kit) async {
  try {
    final result = await kit.transactionOperations.transfer(
      tokenContract: 'CDLZFC3SYJYDZT7K67VZ75HPJVIEUVNIXF47ZG2FB2RMQQVU2HHGCYSC',
      recipient: 'GA7QYNF7SOWQ3GLR2BGMZEHXAVIRZA4KVWLTJJFC7MGXUA74P7UJVSGZ',
      amount: '10',
    );
    if (!result.success) {
      print('Transfer rejected: ${result.error}');
    }
  } on SmartAccountWalletNotConnected {
    print('Connect or create a wallet first.');
  } on SmartAccountWalletCodeNotAccepted catch (e) {
    print('Wallet code not accepted: ${e.actualWasmHash ?? 'no WASM code'}');
  } on WebAuthnCancelled {
    print('User cancelled the passkey prompt.');
  } on WebAuthnNotSupported {
    print('No WebAuthn provider configured for this platform.');
  } on SmartAccountInvalidAddress catch (e) {
    print('Bad address: ${e.message}');
  } on SmartAccountTransactionException catch (e) {
    print('Transaction failed (${e.code.code}): ${e.message}');
  } on SmartAccountException catch (e) {
    print('Smart-account error (${e.code.code}): ${e.message}');
  }
}
```

# Smart Accounts Reference

Passkey-authenticated smart accounts on Stellar using OpenZeppelin Soroban contracts. Core production API: kit setup, wallet creation, connection, transactions, credentials, external signers, events, and the indexer.

## Table of Contents

- [Overview](#overview)
- [Installation](#installation)
- [Configuration](#configuration)
- [Kit Lifecycle](#kit-lifecycle)
- [Creating a Wallet](#creating-a-wallet)
- [Connecting to a Wallet](#connecting-to-a-wallet)
- [Standalone Passkey Authentication](#standalone-passkey-authentication)
- [Signer Types](#signer-types)
- [Transactions](#transactions)
- [Credential Management](#credential-management)
- [External Signer Manager](#external-signer-manager)
- [Events](#events)
- [Indexer](#indexer)
- [Deterministic Address Derivation](#deterministic-address-derivation)
- [Deployer Details](#deployer-details)
- [Error Handling](#error-handling)
- [Constants](#constants)

All public smart-account symbols ship in the single SDK barrel; no separate package or import is required.

```dart
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';
```

Related references:

- [Soroban Contracts](./soroban_contracts.md) — Soroban RPC, host functions, contract invocation primitives.
- [XDR](./xdr.md) — building `XdrSCVal`, `XdrHostFunction`, auth-entry values.

---

## Overview

A smart account is a Soroban contract whose authorization logic lives on-chain. Instead of a classical Stellar account secured by an Ed25519 secret key, the smart account verifies signatures against configured signers and applies context rules and policies.

Supported signer types:

- WebAuthn passkey (secp256r1) via an on-chain verifier contract.
- Delegated Stellar account (G-address) using native `require_auth` (see [OZDelegatedSigner](#ozdelegatedsigner)).
- Ed25519 external signer via a verifier contract.

`OZSmartAccountKit.create(config: config)` is the single entry point. The kit exposes managers as properties: `walletOperations`, `transactionOperations`, `signerManager`, `contextRuleManager`, `policyManager`, `credentialManager`, `multiSignerManager`, plus `externalSigners` and `events`. Internally the kit owns a `SorobanServer` (RPC), an optional `OZRelayerClient` (fee sponsoring), and an optional `OZIndexerClient`, from which a connect reads a wallet's creation transaction. The indexer client is reachable as a public nullable accessor `kit.indexerClient` (guard with `?.`), so direct credential/contract lookups are supported API.

`externalSigners` is a non-null `OZExternalSignerManager` constructed by the kit from config. It is the single front door for all external (non-passkey) signers.

---

## Installation

Smart accounts are part of the main SDK package. Add the dependency:

```yaml
# pubspec.yaml
dependencies:
  stellar_flutter_sdk: ^3.14.0   # check pub.dev for the current version
```

---

## Configuration

`OZSmartAccountConfig` is a plain class with four required fields and several optional ones. The constructor validates inputs and throws `SmartAccountConfigurationException` on invalid values. Use the direct constructor as the primary path.

### Required fields

| Field | Type | Description |
|-------|------|-------------|
| `rpcUrl` | `String` | Soroban RPC endpoint URL |
| `networkPassphrase` | `String` | Stellar network passphrase (testnet or mainnet) |
| `accountWasmHash` | `String` | SHA-256 hash (hex, 64 chars) of the smart account WASM |
| `webauthnVerifierAddress` | `String` | C-address of the deployed WebAuthn verifier contract |

The constructor throws `SmartAccountConfigurationException` when `accountWasmHash` is not `[0-9a-fA-F]{64}` or has no digest scheme (see [Accepted account builds](#accepted-account-builds)), or when `webauthnVerifierAddress` is not a valid C-address (`StrKey.isValidContractId`).

### Optional fields

| Field | Type | Default | Notes |
|-------|------|---------|-------|
| `deployerKeypair` | `KeyPair?` | `null` | Null without `deployerSigner` means use the deterministic default deployer, which submits only through `relayerUrl` (see [Submission modes](#submission-modes)) |
| `deployerSigner` | `OZDeployerSigner?` | `null` | Signs the deployments of your own deployer account, for example on your backend, so that the app holds no secret of it; submissions then need `relayerUrl`. Throws `SmartAccountInvalidConfig` (1001) when set together with `deployerKeypair` or when its `address` is not a G-address (see [Deployer signer](#deployer-signer)) |
| `sessionExpiryMs` | `int` | `604800000` (7 days) | How long `connectWallet()` without `credentialId` can restore the session, in milliseconds, counted from the connect or restore that stored it |
| `signatureExpirationLedgers` | `int` | `720` (`Util.ledgersPerHour`, ~1 h) | Auth-entry expiration in ledgers (not seconds); replay window. Must be `>= 1`. No client-side upper bound; the network's `maxEntryTTL` (CAP-0046-11) is the real ceiling, enforced by the host at submission |
| `timeoutInSeconds` | `int` | `30` | Sets each transaction's `TimeBounds` max_time (min_time is always 0); `0` means no time bound (never expires). Must be `>= 0` |
| `relayerUrl` | `String?` | `null` | Enables fee-sponsoring relayer; required for submissions with the default deployer or a `deployerSigner` |
| `indexerUrl` | `String?` | `null` | Indexer from which a connect reads the wallet's creation transaction when this device has not verified the wallet before, has not added the passkey to it, and stored no creation hash. When omitted, a well-known default indexer URL is used on testnet/mainnet; set this to override the default. Without an indexer, such wallets are refused (2006, `creationHashUnknown`) |
| `webauthnProvider` | `WebAuthnProvider?` | `null` | Platform passkey implementation |
| `storage` | `OZStorageAdapter` | `OZInMemoryStorageAdapter()` | Credential/session persistence |
| `externalWallet` | `OZExternalWalletAdapter?` | `null` | Wallet adapter (Freighter/LOBSTR-style) injected into `kit.externalSigners` |
| `externalEd25519Adapter` | `OZExternalEd25519SignerAdapter?` | `null` | Ed25519 adapter (hardware wallet, HSM, remote signer) injected into `kit.externalSigners` |
| `maxContextRuleScanId` | `int` | `50` | Exclusive upper bound on the context-rule IDs scanned when listing |
| `defaultPolicies` | `Map<String, OZPolicyInstallParams>` | `{}` | Policies installed on a new wallet's default context rule at deploy time. A per-call `policies` map must equal it or an `acceptedPolicySets` entry, else `SmartAccountInvalidInput` (7003) before the prompt and any storage access. Validated at construction (`SmartAccountInvalidConfig`, 1001) |
| `sorobanServer` | `SorobanServer?` | `null` | Preconfigured RPC server (custom Dio httpClient, proxies); when omitted the kit builds one from `rpcUrl` |
| `useUpgradedAuth` | `bool` | `true` | Credential arm of the kit's simulations and the `fundWallet` source-account conversion: `ADDRESS_V2` by default; `false` keeps the authorization XDR within the pre-protocol-27 schema for relayers that cannot parse protocol 27 XDR |
| `useUpgradedAuthForWalletSigners` | `bool` | `true` | Credential arm of delegated external-wallet auth entries: `ADDRESS_V2` (address-bound preimage) by default; `false` builds the legacy `ADDRESS` arm for wallet software that cannot sign the address-bound preimage type |
| `authDigestSchemes` | `Map<String, OZAuthDigestScheme>` | `{}` | Account WASM hash (64 hex chars, any case) to the digest its `__check_auth` checks. An entry overrides the built-in table of three builds; every accepted hash needs a scheme from one of the two (see [Accepted account builds](#accepted-account-builds)). Throws `SmartAccountConfigurationException` for a key that is not 64 hex chars, or for two case variants of one key with different schemes |
| `acceptedWasmHashes` | `List<String>?` | `null` (`accountWasmHash` alone) | Account builds the kit connects to and signs for, as WASM hashes (64 hex chars, any case). The getter returns the applied list, lowercase without duplicates. Throws `SmartAccountInvalidConfig` for an empty list, an entry that is not 64 hex chars, a list without `accountWasmHash`, or an accepted hash without a digest scheme |
| `acceptedBirthWasmHashes` | `List<String>?` | `null` (`accountWasmHash` alone) | Account builds a wallet may have been created with; a connect refuses another birth build (2006, `birthBuildNotAccepted`). A list must contain `accountWasmHash` |
| `acceptedDeployers` | `List<String>` | `[]` | Deployer G-addresses accepted beside the configured deployer; a connect derives a passkey's addresses for each |
| `acceptedPolicySets` | `List<Map<String, OZPolicyInstallParams>>` | `[]` | Constructor policy sets accepted beside `defaultPolicies`; list earlier `defaultPolicies` and every per-call `policies` map |
| `horizonUrl` | `OZHorizonUrl` | `OZHorizonUrlNetworkDefault()` | Horizon for wallet creation transactions the RPC no longer holds: SDF's Horizon on testnet/mainnet, `OZHorizonUrlDisabled()` for none, `OZHorizonUrlCustom(url)` |

> DANGER: the default `OZInMemoryStorageAdapter` is non-persistent and tests-only. Omit `storage` in production and the stored credential metadata (credential id, cached contract id, session, and the approval: the record, per passkey and wallet, that this device verified that wallet's creation and that passkey) is lost when the process exits. The passkey stays on the device. The passkey a wallet was created with connects again through its derived addresses, after a new creation check and a passkey prompt. A passkey added to a wallet does not connect without its stored credential. Pending deployments and silent reconnects are lost. Always pass a platform-backed adapter. See [WebAuthn Setup](./smart_accounts_webauthn.md).

### Direct construction (primary path)

```dart
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

final config = OZSmartAccountConfig(
  rpcUrl: 'https://soroban-testnet.stellar.org',
  networkPassphrase: Network.TESTNET.networkPassphrase,
  accountWasmHash:
      'c514d35ea67eaea9bfc1fb3327854c0c06111bc1ddebd4fe217c504c1004b9e1',
  webauthnVerifierAddress:
      'CB26VN37RCVNTHJZDEPK6IRO2MMTS3Z2IEO5JD5BINY2OOJ5KKJG7NKY',
  relayerUrl: 'https://relayer.example.com',   // required for submissions with the default deployer
  indexerUrl: 'https://indexer.example.com',   // optional
  webauthnProvider: PlatformWebAuthnProvider(  // required for createWallet / signing
    rpId: 'app.example.com',
    rpName: 'My Stellar Wallet',
  ),
  storage: OZPlatformStorageAdapter(),         // Keychain on iOS, Keystore on Android
);
```

### copyWith and builder (alternatives)

A `copyWith(...)` method returns a modified copy (pass `setRelayerUrl: true` with `relayerUrl: null` to clear an optional field). A fluent `OZSmartAccountConfig.builder(...)...build()` is also available. Prefer the direct constructor; reach for these only when a derived or fluent shape helps. `copyWith` has no flag for `acceptedWasmHashes`: a copy keeps an explicit list, and keeps the default, which follows a changed `accountWasmHash`; an explicit list without the new `accountWasmHash` throws `SmartAccountInvalidConfig`.

### Accepted account builds

A smart account is a contract, and the WASM hash of its instance names the code it runs. The kit signs with the digest scheme of that code and trusts its `__check_auth`, so it accepts only the builds in `acceptedWasmHashes`, by default `accountWasmHash` alone. A connect to an existing wallet that runs other code is refused before the kit connects, and no signer is asked for such a wallet.

Every accepted hash needs a digest scheme, `accountWasmHash` included: from the built-in table or from `authDigestSchemes`. No hash signs with a default scheme. The built-in table:

| WASM hash | Build | Scheme |
|-----------|-------|--------|
| `1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a` | stellar-contracts 1e513890 | `OZAuthDigestScheme.legacyConcat` |
| `203e2970d9fed24fb5fca2e0aeebb3c1e4648b76dd6601567178e6474c9fec6f` | stellar-accounts 0.7.3 | `OZAuthDigestScheme.legacyConcat` |
| `c514d35ea67eaea9bfc1fb3327854c0c06111bc1ddebd4fe217c504c1004b9e1` | stellar-accounts 0.8.0 | `OZAuthDigestScheme.preimageV1` |

```dart
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

// WRONG: a build outside the built-in table without an authDigestSchemes entry.
// The constructor throws SmartAccountInvalidConfig: "Invalid configuration:
// acceptedWasmHashes entry <hash in lowercase> has no digest scheme; add it to authDigestSchemes"
//
// CORRECT: list every build the app's wallets run, accountWasmHash included,
// and map each build outside the built-in table to the digest its __check_auth checks.
final config = OZSmartAccountConfig(
  rpcUrl: 'https://soroban-testnet.stellar.org',
  networkPassphrase: Network.TESTNET.networkPassphrase,
  accountWasmHash:
      'c514d35ea67eaea9bfc1fb3327854c0c06111bc1ddebd4fe217c504c1004b9e1',
  webauthnVerifierAddress:
      'CB26VN37RCVNTHJZDEPK6IRO2MMTS3Z2IEO5JD5BINY2OOJ5KKJG7NKY',
  acceptedWasmHashes: const <String>[
    'c514d35ea67eaea9bfc1fb3327854c0c06111bc1ddebd4fe217c504c1004b9e1',
    '86b49fe03f7df0ad1c2a28bd8361b923ab57096e09f397f92f0c00ae3bd06d28',
  ],
  authDigestSchemes: const <String, OZAuthDigestScheme>{
    '86b49fe03f7df0ad1c2a28bd8361b923ab57096e09f397f92f0c00ae3bd06d28':
        OZAuthDigestScheme.legacyConcat,
  },
);
```

A wrong scheme passes construction; the signers sign, and the contract then rejects the authorization.

A refused wallet throws `SmartAccountWalletCodeNotAccepted` (code 2005). Do not retry: show the user that the wallet runs code the app does not know. After an intended upgrade of the wallets, add `actualWasmHash` to `acceptedWasmHashes` and map an own build in `authDigestSchemes`. A connect with the passkey prompt needs a `webauthnProvider` in the kit's config.

```dart
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

Future<void> connect(OZSmartAccountKit kit) async {
  try {
    await kit.walletOperations.connectWallet(
      options: const OZConnectWalletOptions(prompt: true),
    );
  } on SmartAccountWalletCodeNotAccepted catch (e) {
    // actualWasmHash is null when the account runs no WASM code.
    print('Wallet ${e.contractId} runs ${e.actualWasmHash ?? 'no WASM code'}, '
        'which this app does not accept.');
  }
}
```

### Default deployer

When `deployerKeypair` is null the deterministic default is used. Obtain it directly:

```dart
// Async — derives an Ed25519 keypair from SHA-256('openzeppelin-smart-account-kit').
final KeyPair defaultDeployer =
    await OZSmartAccountConfig.createDefaultDeployer();
print(defaultDeployer.accountId); // always the same G-address
```

See [Deployer Details](#deployer-details).

---

## Kit Lifecycle

Create the kit once and keep it alive for the app session. `create` is synchronous; it makes no network calls and loads no sessions.

```dart
// From the section Direct construction (primary path): config (OZSmartAccountConfig)
final OZSmartAccountKit kit = OZSmartAccountKit.create(config: config);
```

### Connection state

Read-only properties reflecting in-memory state only:

```dart
// From the section Kit Lifecycle: kit (OZSmartAccountKit)
final bool connected     = kit.isConnected;  // true once a contract is bound
final String? credId     = kit.credentialId; // Base64URL, no padding; null when headless
final String? contractId = kit.contractId;   // C-address
final bool headless      = kit.isHeadless;    // connected via connectToContract (no credential)
```

After an app restart `isConnected` is always `false`. Call `kit.walletOperations.connectWallet()` to restore the session from storage.

### disconnect — per-session teardown

Clears in-memory connection state and the stored session. Stored credentials remain so the user can reconnect later. The kit, its events, and `externalSigners` stay usable.

```dart
// From the section Kit Lifecycle: kit (OZSmartAccountKit)
await kit.disconnect();
// Emits OZSmartAccountEventWalletDisconnected with the previously-connected contractId.
```

### close — final shutdown

Releases the kit's HTTP resources (Soroban RPC transport, indexer, relayer) and removes every event listener. Idempotent. Does NOT touch the stored session — call `disconnect()` first if you want both. After `close()` the kit is no longer usable for new operations; manager calls that need RPC fail because the transport is closed.

```dart
// From the section Kit Lifecycle: kit (OZSmartAccountKit)
try {
  // use kit ...
} finally {
  await kit.close(); // call close() last
}
```

---

## Creating a Wallet

`walletOperations.createWallet(...)` runs a WebAuthn registration ceremony, derives a deterministic contract address, and optionally deploys (and funds on testnet) the smart account contract. Policies for the Default rule can be installed at deploy via the `policies` parameter or `OZSmartAccountConfig.defaultPolicies`; see [Context Rules, Policies, and Multi-Signer](./smart_accounts_policies.md).

> Account-loss risk: add a backup rule before funding. A freshly created wallet has exactly one signer: the passkey on the device that ran `createWallet`. If that device is lost and passkey sync is unavailable, the account and its funds become permanently inaccessible. Before funding a production wallet, create a second context rule of type Default that holds only a backup signer (second-device passkey, a recovery G-address, or an Ed25519 key). A backup signer added to the passkey's rule instead makes that rule need both signatures, because a rule without a policy requires all its signers. See [Backup rule](./smart_accounts_policies.md#backup-rule-for-recovery) in Context Rules, Policies, and Multi-Signer.

### Signature

```dart
import 'package:dio/dio.dart' as dio;

Future<OZCreateWalletResult> createWallet({
  String userName = 'Smart Account User',
  bool autoSubmit = false,
  bool autoFund = false,
  String? nativeTokenContract,
  OZSubmissionMethod? forceMethod,
  Map<String, OZPolicyInstallParams>? policies,
  dio.CancelToken? cancelToken,
});
```

### OZCreateWalletResult

```dart
import 'dart:typed_data';

class OZCreateWalletResult {
  final String credentialId;          // Base64URL, no padding
  final String contractId;            // deterministic C-address
  final Uint8List publicKey;          // 65 bytes uncompressed secp256r1
  final String? signedTransactionXdr;               // own deployerKeypair: signed deploy envelope
  final OZRelayerDeploymentPayload? relayerPayload; // default deployer or deployerSigner: base64 func + auth for the relayer's send
  final OZFundWalletResult? fundResult;             // set with autoSubmit + autoFund
  final String? transactionHash;      // null unless autoSubmit succeeded
  final String? nickname;
  final SmartAccountStorageException? sessionSaveError; // failed session save after autoSubmit; see Failures
}
```

Exactly one of `signedTransactionXdr` and `relayerPayload` is set, also when `autoSubmit = false`.

### autoSubmit vs autoFund

| Flag | Meaning |
|------|---------|
| `autoSubmit` | Submit the deployment immediately and connect the kit to the new wallet once the network confirms it. When `false`, `transactionHash` and `fundResult` are `null`. Submit the deployment with your own code (`relayerPayload` to the relayer's `send`, or `signedTransactionXdr`) and then connect, or call `deployPendingCredential` with the `credentialId` and the same `policies`; it builds a new deployment (see [Create now, deploy later](#create-now-deploy-later)). |
| `autoFund` | After deploy, fund the new smart account via Friendbot. Requires a `nativeTokenContract` C-address and runs only with `autoSubmit = true`. `nativeTokenContract` must be the native-asset (XLM) Stellar Asset Contract: funding transfers via the native SAC, not an arbitrary token. Testnet-only: off testnet, `fundResult` holds 5003. A funding failure does not throw: the wallet is created, the kit connected, and `fundResult` holds the error. Cancellation and `SmartAccountWalletCodeNotAccepted` still throw. |

Idiom: drive `autoFund` from `autoSubmit` (funding only makes sense when the deploy runs) and pass `nativeTokenContract` only when funding (`nativeTokenContract: autoFund ? nativeSac : null`).

### Create and deploy in one call

```dart
// From the section Kit Lifecycle: kit (OZSmartAccountKit)
final wallet = await kit.walletOperations.createWallet(
  userName: 'Alice',
  autoSubmit: true,
);
print('Contract:    ${wallet.contractId}');
print('Credential:  ${wallet.credentialId}');
print('Deploy hash: ${wallet.transactionHash}');
```

### Create now, deploy later

```dart
// From the section Kit Lifecycle: kit (OZSmartAccountKit)
// Step 1: create credential and build the deployment without submitting.
final wallet = await kit.walletOperations.createWallet(
  userName: 'Alice',
  autoSubmit: false,
);
// wallet.relayerPayload (default deployer or deployerSigner) or wallet.signedTransactionXdr is set; wallet.transactionHash is null.
// The credential is stored with deploymentStatus = OZCredentialDeploymentStatus.pending.

// Step 2: submit later via deployPendingCredential (uses the stored credential).
final OZDeployPendingResult deploy =
    await kit.walletOperations.deployPendingCredential(
  credentialId: wallet.credentialId,
  autoSubmit: true,
);
print('Deployed: ${deploy.contractId}, tx: ${deploy.transactionHash}');
```

To submit with your own code instead, connect by the new `credentialId` after the network confirms the transaction. Until then the kit keeps its previous connection and session:

```dart
// From the section Kit Lifecycle: kit (OZSmartAccountKit)
// From your app: submitAndConfirm (function that submits wallet.relayerPayload through the relayer's send, or wallet.signedTransactionXdr, and waits until the network confirms it)
final wallet = await kit.walletOperations.createWallet(
  userName: 'Alice',
  autoSubmit: false,
);
await submitAndConfirm(wallet);

// WRONG: kit.transactionOperations.fundWallet(...) here funds the wallet of the kit's
// previous connection, or throws SmartAccountWalletNotConnected when the kit has none.
// CORRECT: connect to the new wallet first.
await kit.walletOperations.connectWallet(
  options: OZConnectWalletOptions(credentialId: wallet.credentialId),
);
```

### Create, deploy, and fund on testnet

With the default deployer or a `deployerSigner`, the relayer submits the deployment and pays, so `relayerUrl` must be set. Every deployer must exist as an account on the network, and the weights of the keys that sign the deployment must together reach the account's medium threshold. The default deployer's account exists on testnet and mainnet; a deployer of your own needs its own account. Without `relayerUrl`, or with `forceMethod: OZSubmissionMethod.rpc`, `createWallet(autoSubmit: true)` throws `SmartAccountTransactionSubmissionFailed` (5003) before the passkey prompt. Your own `deployerKeypair` must have a funded account (Friendbot on testnet).

```dart
// From the section Kit Lifecycle: kit (OZSmartAccountKit), configured with relayerUrl
final wallet = await kit.walletOperations.createWallet(
  userName: 'Alice',
  autoSubmit: true,
  autoFund: true,
  nativeTokenContract:
      'CDLZFC3SYJYDZT7K67VZ75HPJVIEUVNIXF47ZG2FB2RMQQVU2HHGCYSC',
);
final fund = wallet.fundResult!; // set with autoSubmit + autoFund
if (!fund.success) {
  // The wallet exists and the kit is connected; fund again with fundWallet.
  print('Funding failed: ${fund.error}');
}
```

### OZDeployPendingResult and deployPendingCredential

```dart
import 'package:dio/dio.dart' as dio;

class OZDeployPendingResult {
  final String contractId;
  final String? signedTransactionXdr;               // as in OZCreateWalletResult
  final OZRelayerDeploymentPayload? relayerPayload; // as in OZCreateWalletResult
  final OZFundWalletResult? fundResult;             // set with autoSubmit + autoFund
  final String? transactionHash; // null when autoSubmit was false
  final SmartAccountStorageException? sessionSaveError; // as in OZCreateWalletResult
}

Future<OZDeployPendingResult> deployPendingCredential({
  required String credentialId,
  bool autoSubmit = true,
  bool autoFund = false,
  String? nativeTokenContract,
  OZSubmissionMethod? forceMethod,
  Map<String, OZPolicyInstallParams>? policies,
  dio.CancelToken? cancelToken,
});
```

The credential must already exist in storage, `pending` or `failed`, with a `publicKey` that is a P-256 point; another key throws `SmartAccountInvalidInput` (7003). The call builds a new deployment; pass the `policies` that `createWallet` received. The stored `contractId` must be empty, which deploys to the derived address, or equal the address the kit derives from the credential ID, the configured deployer, and the network passphrase. A credential this device approved for a wallet, one with a context rule ID, and one with another `contractId` throw `SmartAccountCredentialInvalid` (3003) before the call builds the transaction. For another `contractId`, configure the earlier `deployerKeypair` again, or delete the credential and create a new wallet. With `autoSubmit: false` the call returns the deployment, and the kit's connection and the credential's status stay as they were. Connect after your own submission as in [Create now, deploy later](#create-now-deploy-later). The credential stays in storage; the Lifecycle under [Credential Management](#credential-management) gives its status.

### Failures

Throws `WebAuthnException`, `SmartAccountValidationException`, `SmartAccountTransactionException`, `SmartAccountCredentialException`, or `SmartAccountStorageException` subtypes. A canceled `cancelToken` replaces any of these with `SmartAccountTransactionSubmissionFailed` (5003). See [Error Handling](#error-handling). With `autoSubmit: true`, the relayer or the RPC must return the hash of the transaction it submits. For a fee bump, that is the fee-bump hash, not the inner one. When the network does not confirm a transaction under the returned hash within the polling time, both methods throw `SmartAccountTransactionTimeout` (5004). The confirmed transaction must have the returned hash and contain the wallet creation the call built, exactly once. Otherwise both methods throw `SmartAccountTransactionSubmissionFailed` (5003), as they do at once for a missing or empty hash. The credential's status after these errors follows the Lifecycle under [Credential Management](#credential-management). With the default deployer or a `deployerSigner` and no relayer route, both methods throw 5003 before the passkey prompt or the build, as described under [Create, deploy, and fund on testnet](#create-deploy-and-fund-on-testnet).

With `autoSubmit: true`, both methods connect the kit to the new wallet once the network confirms the wallet creation, then emit `OZSmartAccountEventWalletConnected` and save the session. An error before the connect, including a failed confirmation check, leaves the kit's previous connection and session as they were. When the session save throws `SmartAccountStorageWriteFailed` (8002), the call still returns, funds with `autoFund`, and puts the error in `sessionSaveError`. The wallet is connected and usable in this process, but the next app start may not restore it. A failed funding keeps the kit connected to the new wallet. The exception is a wallet whose code is not in `acceptedWasmHashes`: automatic funding then throws `SmartAccountWalletCodeNotAccepted`, disconnects the kit from that wallet, and removes its stored session. When the app cancels the call before this code check, the check does not run and a connection the call has made stays.

A catch for `SmartAccountTransactionSubmissionFailed` receives it; `cancelToken.isCancelled` tells it apart from a failed submission.

See [WebAuthn Setup](./smart_accounts_webauthn.md) for platform providers.

---

## Connecting to a Wallet

`walletOperations.connectWallet(...)` restores a session, prompts WebAuthn, or connects directly with known credentials. It suits the two-phase app-launch pattern.

### Signature

```dart
import 'package:dio/dio.dart' as dio;

Future<OZConnectWalletResult?> connectWallet({
  OZConnectWalletOptions options = const OZConnectWalletOptions(),
  dio.CancelToken? cancelToken,
});
```

### OZConnectWalletOptions

```dart
class OZConnectWalletOptions {
  const OZConnectWalletOptions({
    this.credentialId,   // String?
    this.contractId,     // String? — must be paired with credentialId
    this.fresh = false,  // skip session, always WebAuthn
    this.prompt = false, // restore session, else WebAuthn
  });
}
```

### Decision matrix

| Options | Behavior | Returns |
|---------|----------|---------|
| (default) | Silent session restore | `OZConnectWalletConnected` or `null` |
| `prompt: true` | Restore session, else WebAuthn | Non-null on success |
| `fresh: true` | Skip session, always WebAuthn | Non-null on success |
| `credentialId` [+ `contractId`] | Direct connect, skip session; WebAuthn unless this device approved the wallet or added the passkey to it, and always when `fresh: true` is set. A `contractId` that is neither derived from the passkey nor the wallet of its stored credential throws `SmartAccountWalletProvenanceUnverified` (2006, `notDerivedAddress`) before any request | `OZConnectWalletConnected` on success with a `contractId` or a stored credential that names the wallet; with `credentialId` alone, `OZConnectWalletAmbiguous` when several derived addresses hold a wallet; throws `SmartAccountWalletNotFound` if no contract exists on-chain |

When `credentialId` (or `contractId`) is supplied the method takes the direct path; when neither is set and `fresh` is false it attempts silent restore, returning `null` when no session restores and `prompt` is false.

RPC lookup failures propagate unchanged, including JSON-RPC error responses; an RPC failure during session restore keeps the stored session for retry. A `contractId` that is not a contract address throws `SmartAccountInvalidAddress` (7001).

The instance entry that every connect reads for the on-chain verification also holds the WASM hash, so the code check adds no request. Code that is not in `acceptedWasmHashes` throws `SmartAccountWalletCodeNotAccepted` (2005). A wallet whose creation cannot be verified throws `SmartAccountWalletProvenanceUnverified` (2006), and a passkey that does not prove it is the wallet's signer `SmartAccountWalletOwnershipUnverified` (2007). An indexer that has not caught up with the wallet throws `SmartAccountWalletIndexerBehind` (2008), without the cleanup below. No stored credential is deleted. A failed request or storage read throws and keeps the session; a failed session write throws the storage error, keeps the previous connection and emits no `OZSmartAccountEventWalletConnected`. A connect refused with 2005, 2006 or 2007 removes the stored session when it names that wallet. It disconnects the kit only when the kit holds a connection to that wallet; a connection to another wallet and its session stay.

### Tri-state result

`OZConnectWalletResult` is a sealed type with two arms. `OZConnectWalletConnected` means a single contract resolved (kit state set, session saved). `OZConnectWalletAmbiguous` means two or more addresses derived from the passkey hold a contract; they are not verified, and kit state is NOT set. Let the user pick a contract and reconnect with the chosen `contractId`.

```dart
sealed class OZConnectWalletResult {
  String get credentialId;
}

final class OZConnectWalletConnected extends OZConnectWalletResult {
  final String credentialId;        // Base64URL, no padding
  final String contractId;          // C-address
  final bool restoredFromSession;
}

final class OZConnectWalletAmbiguous extends OZConnectWalletResult {
  final String credentialId;
  final List<String> candidates;    // derived addresses holding a contract, unverified
}
```

### Phase 1: silent restore at app launch

A restore connects only when this device approved the session's wallet or added the session's passkey to it; it still checks code and context rule. When neither holds, the session stays stored, even when it has expired, and the restore makes no network read. Otherwise it ends the session when it has expired, and when the wallet is refused with 2005, 2006 or 2007, or is gone (2003). Ending the session clears it; either way the restore ends a connection made with the session's credential and contract. It emits `OZSmartAccountEventSessionExpired` for an expired session it ends, then `OZSmartAccountEventWalletDisconnected` for an ended connection. Nothing is cleared or emitted when the connection changed after the restore began, or when the stored session was replaced before the restore read it a second time. Phase 1 then returns `null`, and Phase 2 goes on to WebAuthn. A failed clear throws the storage error, keeps the connection and emits no event; a failed request throws and keeps the session.

```dart
// From the section Direct construction (primary path): config (OZSmartAccountConfig)
final kit = OZSmartAccountKit.create(config: config);

final restored = await kit.walletOperations.connectWallet();
switch (restored) {
  case null:
    // Nothing restored: show a Connect button.
    break;
  case OZConnectWalletConnected(:final contractId):
    print('Reconnected to $contractId');
  case OZConnectWalletAmbiguous():
    break; // unreachable for silent restore
}
```

### Phase 2: user taps Connect

```dart
// From the section Kit Lifecycle: kit (OZSmartAccountKit)
// From your app: showPicker (function)
final result = await kit.walletOperations.connectWallet(
  options: const OZConnectWalletOptions(prompt: true),
);
switch (result) {
  case null:
    break; // unreachable when prompt: true
  case OZConnectWalletConnected(:final contractId):
    print('Connected: $contractId');
  case OZConnectWalletAmbiguous(:final credentialId, :final candidates):
    // Show a picker, then reconnect with credentialId + the chosen contractId.
    final chosen = await showPicker(candidates);
    await kit.walletOperations.connectWallet(
      options: OZConnectWalletOptions(
        credentialId: credentialId,
        contractId: chosen,
      ),
    );
}
```

### Force fresh authentication

Required for sensitive operations (for example changing signers):

```dart
// From the section Kit Lifecycle: kit (OZSmartAccountKit)
final fresh = await kit.walletOperations.connectWallet(
  options: const OZConnectWalletOptions(fresh: true),
);
```

### Direct connect with known credentials

Skips the session. The call prompts for the passkey unless this device approved the wallet or added the passkey to it, and always when `fresh: true` is set. The `contractId` must be an address derived from the passkey or the wallet of its stored credential. Any other contract, such as one from an indexer list, throws `SmartAccountWalletProvenanceUnverified` (2006, `notDerivedAddress`) before any request:

```dart
// From the section Kit Lifecycle: kit (OZSmartAccountKit)
// From your app: pickedContractId (String, C..., a candidate of OZConnectWalletAmbiguous the user chose), pickedCredentialId (String, Base64URL, the credentialId of that result)
final direct = await kit.walletOperations.connectWallet(
  options: OZConnectWalletOptions(
    credentialId: pickedCredentialId,
    contractId: pickedContractId,
  ),
);
// OZConnectWalletConnected on success; throws SmartAccountWalletNotFound if the contract
// does not exist on-chain.
```

### Wallet lookup and verification

When connecting via `credentialId` (or after WebAuthn), the SDK takes the wallet and checks it in this order:

1. Wallet: the explicit `contractId`, else the `contractId` of the stored credential. A stored credential whose wallet is not on-chain throws `SmartAccountWalletNotFound`; its message suggests `deployPendingCredential()` to retry or `deleteCredential()`.
2. Without either, the SDK reads the addresses derived from the passkey for the configured deployer and `acceptedDeployers` through the RPC. None on-chain throws `SmartAccountWalletNotFound` (2003), one connects, and two or more return `OZConnectWalletAmbiguous` with these unverified addresses; kit state is NOT set.
3. Checks: the wallet's code first. When this device approved the wallet or added the passkey to it, the SDK checks that the stored `birthWasmHash` is still in `acceptedBirthWasmHashes`. Otherwise the wallet's creation transaction must match the birth profile: an accepted deployer and birth build, the passkey as the one WebAuthn signer of the configured verifier, and accepted constructor policies. The SDK finds that transaction by the stored hash, else through the indexer, and reads it through the RPC or `horizonUrl`. Then the SDK reads the passkey's live context rule: the `contextRuleId` stored with the credential when one is stored (a passkey confirmed or added on this device), otherwise rule 0. It verifies a passkey assertion: the one from the prompt, or a new one when this device neither approved the wallet nor added the passkey, or when `fresh: true` is set.
4. The credential, now recording this device's approval, is saved before the session. When the passkey's credential holds this device's approval of another wallet, that credential stays, the stored session is cleared, and no session is saved.

### Connecting to a contract (headless)

`walletOperations.connectToContract(contractId)` connects by contract address alone — no WebAuthn, no saved session — for autonomous signers and backend services that drive the account through the multi-signer / external-signer path.

```dart
// From your app: contractId (String, C... address of the contract)
// From the section Kit Lifecycle: kit (OZSmartAccountKit)
final OZConnectToContractResult result =
    await kit.walletOperations.connectToContract(contractId);
// Emits OZSmartAccountEventHeadlessConnected; afterwards isHeadless == true, credentialId == null.
```

The connection holds no credential, so single-passkey operations (`submit`, `transfer`, `contractCall`, `adminContractCall`, `executeAndSubmit`, and any call left at the default empty `selectedSigners`) throw `SmartAccountValidationException`; pass an explicit signer instead. Throws `SmartAccountInvalidAddress` for a malformed `C…` address, `SmartAccountWalletNotFound` when no contract exists at `contractId`, and `SmartAccountWalletCodeNotAccepted` before the kit connects when the contract runs code that is not in `acceptedWasmHashes`.

---

## Standalone Passkey Authentication

`authenticatePasskey(...)` runs a WebAuthn ceremony without connecting the kit. Use it for multi-signer authorization that needs a signature before a wallet is selected. A connect takes no authentication result and runs its own ceremony.

```dart
import 'dart:typed_data';
import 'package:dio/dio.dart' as dio;

Future<OZAuthenticatePasskeyResult> authenticatePasskey({
  Uint8List? challenge,
  List<String>? credentialIds,
  dio.CancelToken? cancelToken,
});

class OZAuthenticatePasskeyResult {
  final String credentialId;           // Base64URL, no padding
  final OZWebAuthnSignature signature; // normalized compact (low-S) signature
  final Uint8List publicKey;           // 65 bytes if in local storage; empty otherwise
}
```

To connect with a passkey, call `connectWallet` with `prompt: true`. It prompts once when no session restores. It returns `OZConnectWalletAmbiguous` when no stored credential names the wallet and several wallets sit at the passkey's derived addresses ([Phase 2](#phase-2-user-taps-connect)):

```dart
// From the section Kit Lifecycle: kit (OZSmartAccountKit)
final result = await kit.walletOperations.connectWallet(
  options: const OZConnectWalletOptions(prompt: true),
);
```

---

## Signer Types

Smart-account signers are a sealed hierarchy:

```dart
sealed class OZSmartAccountSigner {
  XdrSCVal toScVal();
  String get uniqueKey;
}
```

### OZDelegatedSigner

A Stellar address that authorizes through native `require_auth`. No verifier contract. The type holds a G or C address, so a contract delegate already on a wallet is read as stored. The kit adds only G addresses: `addDelegated`, `addContextRule` and the signing pipelines refuse a contract, because a contract delegate can let anyone authorize the account (GHSA-jpg9-m7w4-c7wc).

```dart
final accountSigner =
    OZDelegatedSigner('GA7QYNF7SOWQ3GLR2BGMZEHXAVIRZA4KVWLTJJFC7MGXUA74P7UJVSGZ');
```

On-chain SCVal: `Vec([Symbol('Delegated'), Address(address)])`. The constructor throws `SmartAccountValidationException` (invalid address) when `address` is neither a valid Ed25519 account ID nor a valid contract address.

### OZExternalSigner

A verifier contract plus key-data bytes. Use the factories for passkeys and Ed25519 keys rather than the raw constructor.

```dart
import 'dart:typed_data';

// From your app: credentialIdBytes (Uint8List), ed25519PublicKey (Uint8List), ed25519Verifier (String, C... address of the deployed Ed25519 verifier contract), secp256r1PublicKey (Uint8List)
// WebAuthn signer — keyData = publicKey || credentialId.
final OZExternalSigner passkey = OZExternalSigner.webAuthn(
  verifierAddress: 'CB26VN37RCVNTHJZDEPK6IRO2MMTS3Z2IEO5JD5BINY2OOJ5KKJG7NKY',
  publicKey: secp256r1PublicKey, // 65 bytes, 0x04 prefix
  credentialId: credentialIdBytes, // raw bytes (NOT Base64URL-encoded here)
);

// Ed25519 signer.
final OZExternalSigner ed = OZExternalSigner.ed25519(
  verifierAddress: ed25519Verifier,
  publicKey: ed25519PublicKey, // 32 bytes
);
```

The `webAuthn` factory validates `SmartAccountConstants.secp256r1PublicKeySize` (65) and the `0x04` prefix; `ed25519` validates `SmartAccountConstants.ed25519PublicKeySize` (32). On-chain SCVal: `Vec([Symbol('External'), Address(verifier), Bytes(keyData)])`.

### OZSmartAccountBuilders

The same factories with descriptive names plus inspection and matching helpers. All entry points are pure static functions; use these so widget/UI code need not import signer types directly.

```dart
import 'dart:typed_data';

// From your app: credentialIdBytes (Uint8List), delegateAccountId (String, G... account that signs for the smart account), ed25519Verifier (String, C... address of the deployed Ed25519 verifier contract), other (OZSmartAccountSigner), publicKey32 (Uint8List), publicKey65 (Uint8List), signers (List<OZSmartAccountSigner>)
// From the section Kit Lifecycle: kit (OZSmartAccountKit)
final delegated =
    OZSmartAccountBuilders.createDelegatedSigner(delegateAccountId);
final passkey = OZSmartAccountBuilders.createWebAuthnSigner(
  webauthnVerifierAddress: kit.config.webauthnVerifierAddress,
  publicKey: publicKey65,
  credentialId: credentialIdBytes,
);
final edSigner = OZSmartAccountBuilders.createEd25519Signer(
  ed25519VerifierAddress: ed25519Verifier,
  publicKey: publicKey32,
);

// Inspection
final bool isPasskey = OZSmartAccountBuilders.isExternalSigner(passkey);
final Uint8List? credId =
    OZSmartAccountBuilders.getCredentialIdFromSigner(passkey);
final String? credIdStr =
    OZSmartAccountBuilders.getCredentialIdStringFromSigner(passkey); // Base64URL
final Uint8List? pubKey =
    OZSmartAccountBuilders.getPublicKeyFromSigner(passkey); // 65-byte secp256r1, null for non-passkey

// Matching and dedup
final bool matches =
    OZSmartAccountBuilders.signerMatchesCredentialId(passkey, 'base64url-id');
final bool same = OZSmartAccountBuilders.signersEqual(passkey, other);
final List<OZSmartAccountSigner> unique =
    OZSmartAccountBuilders.collectUniqueSigners(signers);
```

### Signer constants

```dart
SmartAccountConstants.ed25519PublicKeySize;     // 32
SmartAccountConstants.ed25519SecretSeedSize;    // 32
SmartAccountConstants.ed25519SignatureSize;     // 64
SmartAccountConstants.secp256r1PublicKeySize;   // 65
SmartAccountConstants.uncompressedPubkeyPrefix; // 0x04
```

---

## Transactions

`kit.transactionOperations` handles token transfers and arbitrary contract calls for the connected smart account. Each state-changing operation runs a WebAuthn ceremony to sign authorization entries.

### OZTransactionResult

```dart
class OZTransactionResult {
  final bool success;
  final String? hash;   // null when not submitted
  final int? ledger;    // null when not included in a ledger
  final String? error;  // null on success
}
```

On success `error` is `null` and `hash`/`ledger` are populated; on failure `hash` and `ledger` are `null` and `error` carries the message. Branch on `success`.

### transfer

SEP-41 compatible token transfer (XLM via SAC, or any Soroban token).

```dart
import 'package:dio/dio.dart' as dio;

Future<OZTransactionResult> transfer({
  required String tokenContract, // C-address of the token contract
  required String recipient,     // G-address or C-address
  required String amount,        // decimal string — converted to the token's base units
  int? decimals,                 // token decimal scale; null fetches decimals() on-chain
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
  dio.CancelToken? cancelToken,
});
```

```dart
// From the section Kit Lifecycle: kit (OZSmartAccountKit)
final result = await kit.transactionOperations.transfer(
  tokenContract: 'CDLZFC3SYJYDZT7K67VZ75HPJVIEUVNIXF47ZG2FB2RMQQVU2HHGCYSC',
  recipient: 'GA7QYNF7SOWQ3GLR2BGMZEHXAVIRZA4KVWLTJJFC7MGXUA74P7UJVSGZ',
  amount: '10.5',
);
if (result.success) {
  print('Hash: ${result.hash}, ledger: ${result.ledger}');
} else {
  print('Failed: ${result.error}');
}
```

`transfer` throws `SmartAccountWalletNotConnected` when no wallet is connected, `SmartAccountValidationException` for a bad recipient (`SmartAccountInvalidAddress`, or `SmartAccountInvalidInput` for the smart account itself) or a bad amount (`SmartAccountInvalidAmount`), `SmartAccountTransactionException` for simulation/submission failures, and `WebAuthnException` for biometric cancellation. It also throws `SmartAccountInvalidInput` (7003) when the simulated token call holds a wallet change; see [adminContractCall](#admincontractcall).

### contractCall

Calls an arbitrary function on an external contract, authorized by the smart account through a matching context rule (`CallContract(target)` or `Default`). It refuses every wallet change, including a nested one such as a wallet function that the target contract calls, with `SmartAccountInvalidInput` (7003) before the kit asks a signer. To change the wallet, submit the wallet function directly through [adminContractCall](#admincontractcall).

```dart
import 'package:dio/dio.dart' as dio;

Future<OZTransactionResult> contractCall({
  required String target,                       // C-address of target contract
  required String targetFn,                     // function name
  List<XdrSCVal> targetArgs = const <XdrSCVal>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
  dio.CancelToken? cancelToken,
});
```

Example — approve a token spender:

```dart
// From the section Kit Lifecycle: kit (OZSmartAccountKit)
// From your app: spenderContract (String), tokenContract (String)
final connected = kit.contractId!;

// expiration_ledger is an ABSOLUTE ledger sequence, not a relative offset:
// derive it from the current ledger + a window so it sits in the future.
final latest = await SorobanServer(kit.config.rpcUrl).getLatestLedger();
final expirationLedger = (latest.sequence ?? 0) + 17280; // ~1 day at 5s/ledger

final args = <XdrSCVal>[
  XdrSCVal.forAddressStrKey(connected),         // from
  XdrSCVal.forAddressStrKey(spenderContract),   // spender
  Util.bigIntToI128ScVal(
    OZTransactionOperations.amountToBaseUnits('100', decimals: 7),
  ), // amount as i128 (base units)
  XdrSCVal.forU32(expirationLedger),            // absolute expiration ledger
];

final result = await kit.transactionOperations.contractCall(
  target: tokenContract,
  targetFn: 'approve',
  targetArgs: args,
);
```

`OZResolveContextRuleIds` is `Future<List<int>> Function(XdrSorobanAuthorizationEntry entry, int index)`. Supply it to disambiguate which context rule authorizes an entry when multiple match — see [Context Rules, Policies, and Multi-Signer](./smart_accounts_policies.md).

### adminContractCall

Calls `targetFn` on `target` on the admin signing path, the path that signs a change of the smart account itself. Parameters and signing flow are those of `contractCall`.

```dart
import 'package:dio/dio.dart' as dio;

Future<OZTransactionResult> adminContractCall({
  required String target,
  required String targetFn,
  List<XdrSCVal> targetArgs = const <XdrSCVal>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
  dio.CancelToken? cancelToken,
});
```

A wallet change is a call to one of these functions on the connected smart account, at any depth of an authorization entry of that smart account:

- `execute` and `upgrade`
- `add_signer`, `remove_signer`, and `batch_add_signer`
- `add_policy` and `remove_policy`
- `add_context_rule`, `remove_context_rule`, `update_context_rule_name`, and `update_context_rule_valid_until`

The generic methods `transfer`, `contractCall`, `submit`, `fundWallet`, `multiSignerTransfer`, `multiSignerContractCall`, and `submitWithMultipleSigners` refuse every wallet change. That includes a wallet change in the simulation of the host function, such as a target contract that calls a wallet function. The check runs after the simulation and before the kit asks any signer, so the kit signs and submits nothing. The error is `SmartAccountInvalidInput` (code 7003) with this message:

```text
Refusing a smart-account mutation on a generic signing path. Use the dedicated admin signing method.
```

These methods sign on the admin path:

- the methods of `OZSignerManager`, `OZPolicyManager`, and `OZContextRuleManager` for signers, policies, and context rules, with or without `selectedSigners`;
- `executeAndSubmit` and `multiSignerExecuteAndSubmit` for `execute`;
- `adminContractCall` and [multiSignerAdminContractCall](./smart_accounts_policies.md#multisigneradmincontractcall) for a wallet function that no manager builds, such as `upgrade` or `batch_add_signer`.

Passing the connected wallet as `target` of `executeAndSubmit` or `multiSignerExecuteAndSubmit` fails the simulation with `SmartAccountTransactionSimulationFailed` (5001), because Soroban prohibits contract re-entry. To change the wallet, use the matching manager method, or submit the wallet function directly through `adminContractCall` or `multiSignerAdminContractCall`.

On the admin path, each authorization entry of the smart account holds at most one wallet change, at the root of its tree. That root equals the submitted call byte for byte. An entry without a wallet change passes. A second or nested wallet change in one tree, and a root wallet change that differs from the submitted call, throw `SmartAccountInvalidInput` (7003).

An `upgrade` root follows the contract signature `upgrade(new_wasm_hash: BytesN<32>, operator: Address)`. The first argument must be a 32-byte WASM hash listed in `acceptedWasmHashes` (see [Accepted account builds](#accepted-account-builds)), and the operator must be the smart account itself. After a successful simulation, the kit checks the `upgrade` root and throws `SmartAccountInvalidInput` (7003) when its hash or operator fails one of these requirements. An initial simulation failure, such as a malformed argument or a hash whose WASM is not uploaded, throws `SmartAccountTransactionSimulationFailed` (5001) before this check. For a hash outside the accepted list, the message reads:

```text
newWasmHash <hex> is not in `acceptedWasmHashes`, so the SDK would refuse to connect to the wallet after the upgrade
```

`OZExternalSignerManager.signAuthEntry` and `signEd25519AuthDigest` produce signatures; `OZSmartAccountAuth.signAuthEntry` and `addRawSignatureMapEntry` attach a supplied signature or map entry. None of the four checks whether the entry changes the smart account; the signing pipelines of the kit make that check.

```dart
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

// From the section Kit Lifecycle: kit (OZSmartAccountKit)
// From your app: newWasmHash (String, hex hash of a WASM uploaded on the configured network and listed in acceptedWasmHashes)
Future<OZTransactionResult> upgradeWallet(
  OZSmartAccountKit kit,
  String newWasmHash,
) {
  final wallet = kit.contractId!;
  final upgradeArgs = <XdrSCVal>[
    XdrSCVal.forBytes(Util.hexToBytes(newWasmHash)), // new_wasm_hash
    XdrSCVal.forAddressStrKey(wallet), // operator: the smart account itself
  ];

  // WRONG: contractCall signs on the generic path. After a successful
  // simulation it throws SmartAccountInvalidInput (7003) before the kit asks
  // any signer.
  // return kit.transactionOperations.contractCall(
  //   target: wallet,
  //   targetFn: 'upgrade',
  //   targetArgs: upgradeArgs,
  // );

  // CORRECT: adminContractCall signs the upgrade on the admin path.
  return kit.transactionOperations.adminContractCall(
    target: wallet,
    targetFn: 'upgrade',
    targetArgs: upgradeArgs,
  );
}
```

### executeAndSubmit

Like `contractCall`, but routes through the smart account contract's `execute(target, target_fn, target_args)` entry point. Use it when the target contract should see the smart account as invoker via `execute` rather than via `require_auth`. It signs on the admin path, with `execute` as the one wallet change of the authorization tree. The connected wallet as `target` fails the simulation; see [adminContractCall](#admincontractcall).

```dart
import 'package:dio/dio.dart' as dio;

Future<OZTransactionResult> executeAndSubmit({
  required String target,
  required String targetFn,
  List<XdrSCVal> targetArgs = const <XdrSCVal>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
  dio.CancelToken? cancelToken,
});
```

### submit (low-level escape hatch)

Submits an arbitrary host function on the generic signing path that `transfer` and `contractCall` use, so it refuses a host function whose simulation holds a wallet change; see [adminContractCall](#admincontractcall). Use it directly when the host function is not `InvokeContract` (for example `CreateContract`, `UploadContractWasm`) or to hand-craft auth entries.

```dart
import 'package:dio/dio.dart' as dio;

Future<OZTransactionResult> submit({
  required XdrHostFunction hostFunction,
  required List<XdrSorobanAuthorizationEntry> auth,
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
  dio.CancelToken? cancelToken,
});
```

```dart
// From the section Kit Lifecycle: kit (OZSmartAccountKit)
// From your app: myHostFunction (XdrHostFunction)
final result = await kit.transactionOperations.submit(
  hostFunction: myHostFunction, // build via XdrHostFunction / InvokeHostFunction helpers — see xdr.md
  auth: const <XdrSorobanAuthorizationEntry>[], // simulation produces the entries
);
```

The SDK simulates the host function, signs auth entries whose address matches the connected smart account, re-simulates, and submits. Pass an empty `auth` list in most cases. Supplied entries go into the first simulation. The SDK signs the entries of the connected smart account that the simulation returns and refuses entries for other addresses, as described under [Lifecycle](#lifecycle). See [XDR](./xdr.md) for constructing `XdrHostFunction` values.

### fundWallet

Post-deploy testnet top-up. Generates a throw-away keypair, funds it via Friendbot, and transfers the balance (minus `OZConstants.friendbotReserveXlm`, 5 XLM) to the connected smart account via the native SAC contract. Testnet-only.

```dart
import 'package:dio/dio.dart' as dio;

Future<String> fundWallet({
  required String nativeTokenContract, // XLM SAC C-address
  OZSubmissionMethod? forceMethod,
  dio.CancelToken? cancelToken,
}); // returns the funded amount as a decimal XLM string
```

```dart
// From the section Kit Lifecycle: kit (OZSmartAccountKit)
final amount = await kit.transactionOperations.fundWallet(
  nativeTokenContract: 'CDLZFC3SYJYDZT7K67VZ75HPJVIEUVNIXF47ZG2FB2RMQQVU2HHGCYSC',
);
print('Funded $amount XLM');
```

The transfer goes through the RPC with the throw-away account as source and fee payer, also when a relayer is configured; `forceMethod: OZSubmissionMethod.relayer` sends it through the relayer. Use it after `createWallet(autoSubmit: true, autoFund: false)` to defer funding, or to top up during development. Throws `SmartAccountTransactionSubmissionFailed` (5003) before any request off testnet, `SmartAccountWalletNotConnected`, `SmartAccountValidationException` (invalid SAC address), `SmartAccountInvalidInput` (7003) when the simulated transfer through `nativeTokenContract` holds a wallet change (see [adminContractCall](#admincontractcall)), or `SmartAccountTransactionException` (Friendbot/submission failures).

### Submission modes

```dart
enum OZSubmissionMethod { relayer, rpc }
```

The kit auto-selects: relayer when `relayerUrl` is configured, otherwise direct RPC. Reads, the first simulation, and a relayer submission of the host function with the signed auth entries need no deployer account. When an entry has source-account credentials, the relayer gets the transaction signed by the deployer instead. That envelope and the RPC route use the deployer as source; it pays the fee on the RPC route, the relayer for the envelope:

- The default deployer, a `deployerSigner` and a `deployerKeypair` without a secret never source a transaction. On those routes every submitting method throws `SmartAccountTransactionSubmissionFailed` (5003) with "The shared default deployer, whose key is public, G... cannot source or pay a transaction", "The `deployerSigner` deployer G... cannot source or pay a transaction" or "The deployer without a secret G... cannot source or pay a transaction", after its input checks and before any passkey or external signer is asked. Configure `relayerUrl`, or your own `deployerKeypair` with its secret.
- Your own `deployerKeypair` must exist on-chain; otherwise the call throws 5003 after signing, with "The transaction's source account G... must exist on-chain".

Override per call with `forceMethod`:

```dart
// From the section Kit Lifecycle: kit (OZSmartAccountKit), configured with your own funded deployerKeypair
// From your app: to (String), tokenId (String)
final result = await kit.transactionOperations.transfer(
  tokenContract: tokenId,
  recipient: to,
  amount: '10',
  forceMethod: OZSubmissionMethod.rpc, // force direct RPC even if a relayer is set
);
// Forcing OZSubmissionMethod.relayer with no relayer configured throws SmartAccountTransactionException.
```

Use a relayer you operate or trust on mainnet. For the hash that a wallet deployment needs, see [Failures](#failures).

### Lifecycle

Each `transfer` / `contractCall` / `executeAndSubmit` call simulates, prompts WebAuthn once per matching auth entry (usually one per transaction), re-simulates with real signatures, submits, then polls for confirmation. A call that signs with the connected passkey alone throws `SmartAccountInvalidInput` (7003) "The authorization entry is not for the connected smart account" before the passkey signs when the simulation returns an `ADDRESS` or `ADDRESS_V2` entry for another address. Before the first prompt, every signing operation with an auth entry of the smart account reads its instance entry once and checks the code. This includes the multi-signer operations. Code that is not in `acceptedWasmHashes` throws `SmartAccountWalletCodeNotAccepted`. A missing instance entry throws `SmartAccountTransactionSigningFailed` with "Transaction signing failed: Smart account <contractId> has no contract instance entry, so its code cannot be checked before signing". `transfer` takes a decimal `String` amount (parsed internally), so it has no 2^53 concern; the `BigInt`-end-to-end caveat applies only to hand-built i128 args passed through `contractCall` / `submit` (see [BigInt for large amounts](#bigint-for-large-amounts)).

---

## Credential Management

`kit.credentialManager` manages local credential storage. Credentials are WebAuthn passkeys with deployment-state and usage metadata.

### OZStoredCredential

```dart
import 'dart:typed_data';

class OZStoredCredential {
  final String credentialId;                  // Base64URL, no padding
  final Uint8List publicKey;                  // 65 bytes uncompressed secp256r1
  final String? contractId;
  final OZCredentialDeploymentStatus deploymentStatus; // default: pending
  final String? deploymentError;
  final String? deploymentTransactionHash;    // hash of the deployment, when known
  final int? contextRuleId;                   // rule of a passkey added to a wallet
  final String? birthWasmHash;                // set once this device verified the wallet
  final int createdAt;                        // ms since epoch
  final int? lastUsedAt;
  final String? nickname;
  final bool isPrimary;
  final List<String>? transports;             // free-form, e.g. 'usb', 'nfc', 'ble', 'internal', 'hybrid'
  final String? deviceType;                   // 'singleDevice' | 'multiDevice'
  final bool? backedUp;
}

// deployed: this device verified the wallet (holds birthWasmHash).
// occupied: a wallet at the passkey's address contradicts the birth profile.
enum OZCredentialDeploymentStatus { pending, failed, deployed, occupied }
```

`copyWith` clears an optional field with its `set...` flag and a `null` argument, among them `setContextRuleId`, `setBirthWasmHash` and `setDeploymentTransactionHash`.

### Lifecycle

```text
pending, failed           --[createWallet / deployPendingCredential(autoSubmit: true), creation confirmed]--> deployed (birthWasmHash set: this device's approval)
pending, failed           --[building or submitting the deployment fails, or it fails on chain]--> failed (deploymentError set; deploymentTransactionHash after an on-chain failure)
pending, failed           --[confirmation times out or its check fails]--> pending (deploymentError, deploymentTransactionHash set)
pending, failed, occupied --[verified connectWallet with this credentialId or its passkey]--> deployed (birthWasmHash set)
pending, failed, occupied --[sync, passkey the wallet was created with, not approved, creation outside the birth profile or naming another passkey]--> occupied
failed, occupied          --[sync, passkey the wallet was created with, creation verifies, rule 0 read does not throw]--> pending
pending, failed           --[sync, passkey added on this device, birthWasmHash stored, its rule holds the passkey]--> deployed
pending                   --[sync, passkey added on this device, wallet exists, signer absent, addition transaction failed]--> failed
any                       --[deleteCredential]--> runs sync first; deleted only when the sync allows it
```

A credential with this device's approval lets later connects on this device skip the creation check. A transaction you submit yourself and a successful `deployPendingCredential(autoSubmit: false)` call keep the credential and its status. A call canceled through `cancelToken` keeps them too, apart from a status update that had already started. In `createWallet` and `deployPendingCredential`, marking a credential `failed` or `pending` is best effort: a failed storage write leaves the stored entry as it was and does not change the result of the call. A canceled `createWallet` or `deployPendingCredential` call still ends with the cancellation error described under [Failures](#failures).

### Operations

```dart
import 'dart:typed_data';

// From your app: contractId (String, C... address of the smart account), credentialId (String, Base64URL, from the WebAuthn registration), publicKey65 (Uint8List, from the WebAuthn registration)
// From the section Kit Lifecycle: kit (OZSmartAccountKit)
// Save, replacing a record with this ID. Throws SmartAccountCredentialAlreadyExists
// (3002) for a record with status deployed and a birthWasmHash, and
// SmartAccountInvalidInput (7003) for a key off the curve or a non-Base64 ID.
final OZStoredCredential cred = await kit.credentialManager.saveCredential(
  credentialId: credentialId,
  publicKey: publicKey65,
  nickname: 'MacBook Touch ID',
  contractId: contractId,
);

// Lookup
final OZStoredCredential? found =
    await kit.credentialManager.getCredential(credentialId);
final List<OZStoredCredential> all =
    await kit.credentialManager.getAllCredentials();
final List<OZStoredCredential> byContract =
    await kit.credentialManager.getCredentialsByContract(contractId);
// Credentials of the connected wallet only. After createWallet or deployPendingCredential
// with autoSubmit: false the kit keeps its previous connection, so read the new credential
// with getCredential(credentialId) instead. A connect keeps it and approves it (Lifecycle).
final List<OZStoredCredential> forCurrent =
    await kit.credentialManager.getForConnectedWallet();
final List<OZStoredCredential> pending =
    await kit.credentialManager.getPendingCredentials();

// Update
await kit.credentialManager.updateNickname(credentialId, 'MacBook Pro Touch ID');

// Delete. Runs sync first: refuses with 3003 when sync returns true, and throws
// the error of a sync that throws, except 2006 with a permanent reason.
// Throws 8001 when the record cannot be read; its message names clearAll as the remedy.
await kit.credentialManager.deleteCredential(credentialId: credentialId);

// Bulk clear (irreversible): also clears the session and ends the connection,
// emitting OZSmartAccountEventWalletDisconnected when a wallet was connected.
// Clears both also when clearing the credentials fails, then throws.
await kit.credentialManager.clearAll();
```

### Syncing with on-chain state

`sync` and `syncAll` reconcile local storage against the chain — essential when the app may be killed mid-deployment.

```dart
// From your app: credentialId (String, Base64URL)
// From the section Kit Lifecycle: kit (OZSmartAccountKit)
final bool deployed = await kit.credentialManager.sync(credentialId);
// true  -> the passkey is a signer of its wallet, checked by the record's kind
// false -> not confirmed; the record stays either way
// A check that cannot finish emits OZSmartAccountEventCredentialSyncFailed,
// then throws (2006, 2008, request errors).

final OZSyncResult summary = await kit.credentialManager.syncAll();
print('Deployed: ${summary.deployed}, pending: ${summary.pending}, '
    'failed: ${summary.failed}, occupied: ${summary.occupied}, '
    'errors: ${summary.errors.length}');
```

```dart
class OZSyncResult {
  const OZSyncResult({
    required this.deployed,
    required this.pending,
    required this.failed,
    this.occupied = 0,
    this.signerAbsent = 0,
    this.notApplicable = 0,
    this.outcomes = const <String, OZCredentialSyncOutcome>{},
    this.errors = const <String, Object>{},
  });
  final int deployed;      // passkey is a signer of its wallet
  final int pending;
  final int failed;
  final int occupied;
  final int signerAbsent;  // status deployed, signer not found
  final int notApplicable; // records of neither kind, not checked
  final Map<String, OZCredentialSyncOutcome> outcomes; // per credential ID
  final Map<String, Object> errors;                    // syncs that threw
}

enum OZCredentialSyncOutcome {
  deployed,
  pending,
  failed,
  occupied,
  signerAbsent,
  notApplicable,
  error, // the sync threw; errors holds the error
}
```

`syncAll` continues past a credential whose sync throws. A record of the passkey a wallet was created with that names no contract is checked at the address derived for the configured deployer. A failed read emits `OZSmartAccountEventCredentialSyncFailed` (see [Events](#events)) and then throws. To check whether a contract exists at an address, read the contract instance with `SorobanServer(kit.config.rpcUrl).getContractData(contractId, XdrSCVal.forLedgerKeyContractInstance(), XdrContractDataDurability.PERSISTENT)`; a non-null result means the contract is deployed, an empty lookup returns `null`, and an RPC error response throws. A contract there proves no control of the wallet.

### Storage adapter

`config.storage` defaults to `OZInMemoryStorageAdapter` (non-persistent). Implement `OZStorageAdapter` for production using platform storage:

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

See [WebAuthn Setup](./smart_accounts_webauthn.md) for Keychain, EncryptedSharedPreferences, and IndexedDB-backed implementations.

---

## External Signer Manager

`kit.externalSigners` is the kit-owned front door for all external (non-passkey) signers. The multi-signer pipeline routes every G-address wallet and Ed25519 signing through it. It handles two signer kinds, each with two custody models.

| Signer kind | In-memory custody (SDK holds the key) | Adapter custody (SDK never sees the key) |
|---|---|---|
| Wallet / G-address | `kit.externalSigners.addFromSecret('S...')` at runtime | `config.externalWallet` (`OZExternalWalletAdapter`) at kit construction |
| Ed25519 external | `kit.externalSigners.addEd25519FromRawKey(...)` at runtime | `config.externalEd25519Adapter` (`OZExternalEd25519SignerAdapter`) at kit construction |

```dart
// From the section Kit Lifecycle: kit (OZSmartAccountKit)
final mgr = kit.externalSigners;
```

### Sync vs async

Most methods are `Future` (await). The synchronous exceptions:

| Method | Shape |
|--------|-------|
| `addEd25519FromRawKey({...})` | `Uint8List` — synchronous, no await |
| `canSignEd25519For({...})` | `bool` — synchronous, no await |
| `removeEd25519({...})` | `void` — synchronous, no await |

### Wallet (G-address) signers

```dart
// From your app: delegatedSecret (String)
// From the section Kit Lifecycle: kit (OZSmartAccountKit)
// In-memory custody: register a secret seed at runtime. Returns the derived G-address.
final String gAddress = await kit.externalSigners.addFromSecret(
  delegatedSecret, // S... seed read from the app's secure store at runtime
);

// Query
final bool can = await kit.externalSigners.canSignFor(gAddress);
final List<OZExternalSignerInfo> all = await kit.externalSigners.getAll();
```

`canSignFor` checks in-memory keypair signers first, then the wallet adapter. `getAll` returns keypair signers first, then wallet signers, deduplicated by address (keypair wins).

```dart
class OZExternalSignerInfo {
  final String address;            // G-address
  final OZExternalSignerType type;   // keypair | wallet
  final String? walletName;        // only for wallet
  final String? walletId;          // only for wallet
}

enum OZExternalSignerType { keypair, wallet }
```

### Two Ed25519 custody paths

Ed25519 external signers are keyed by the `(verifierAddress, publicKey)` tuple, matching the on-chain `External(verifier, keyData)` signer slot. Resolution is adapter-first: `config.externalEd25519Adapter` is consulted before the in-memory registry.

```dart
import 'dart:typed_data';

// From your app: ed25519Verifier (String, C... address of the deployed Ed25519 verifier contract), rawSeedBytes (Uint8List)
// From the section Kit Lifecycle: kit (OZSmartAccountKit)
// In-memory custody: register a raw 32-byte seed. Returns the derived 32-byte public key.
final Uint8List publicKey = kit.externalSigners.addEd25519FromRawKey(
  secretKeyBytes: rawSeedBytes,        // exactly 32 bytes — NOT an S-strkey
  verifierAddress: ed25519Verifier,
);

// Pure getter: true when the adapter OR the in-memory registry can sign for the slot.
final bool can = kit.externalSigners.canSignEd25519For(
  verifierAddress: ed25519Verifier,
  publicKey: publicKey,
);
```

Adapter custody (hardware wallet, HSM, remote signer) keeps the raw seed out of process memory:

```dart
import 'dart:typed_data';

abstract class OZExternalEd25519SignerAdapter {
  bool canSignFor(String verifierAddress, Uint8List publicKey);
  Future<Uint8List> signAuthDigest(Uint8List authDigest, Uint8List publicKey);
}
```

`addEd25519FromRawKey` throws `SmartAccountValidationException` (invalid input) when `secretKeyBytes` is not exactly 32 bytes.

### Multi-signer cleanup lifecycle

When you register in-memory signing material for a multi-signer submit (`addFromSecret` for a delegated/wallet G-address, `addEd25519FromRawKey` for an Ed25519 slot), you MUST clear it on BOTH success and failure so raw key material never persists across operations. Register inside the `try` and clear in `finally`, so a throw in a later registration still clears the earlier one.

The straightforward cleanup is `removeAll()` — `Future<void>`, await. It clears the in-memory delegated and Ed25519 keypair registries AND calls `walletAdapter?.disconnect()` (disconnecting connected wallets and clearing their persisted connections), covering everything you registered in one call. It is distinct from `kit.disconnect()`, which only clears the connection session and does NOT touch `externalSigners`.

```dart
import 'dart:typed_data';

// From your app: delegatedSecret (String), ed25519Verifier (String), rawEd25519Seed (Uint8List), to (String), tokenId (String)
// From the section Kit Lifecycle: kit (OZSmartAccountKit)
// Register, submit with both external signers, then clear on BOTH paths.
try {
  final String delegatedAddress =
      await kit.externalSigners.addFromSecret(delegatedSecret);
  final Uint8List ed25519PublicKey = kit.externalSigners.addEd25519FromRawKey(
    secretKeyBytes: rawEd25519Seed,
    verifierAddress: ed25519Verifier,
  );
  final result = await kit.multiSignerManager.multiSignerTransfer(
    tokenContract: tokenId,
    recipient: to,
    amount: '10',
    selectedSigners: <OZSelectedSigner>[
      OZSelectedSignerWallet(delegatedAddress),
      OZSelectedSignerEd25519(
        verifierAddress: ed25519Verifier,
        publicKey: ed25519PublicKey,
      ),
    ],
  );
  // ... handle result ...
} finally {
  await kit.externalSigners.removeAll(); // async: clears both registries, then disconnects wallets
}
```

> `removeAll()` does NOT clear an Ed25519 adapter supplied via `config.externalEd25519Adapter` — adapter custody is set at construction. If you used adapter custody, clear the adapter's own key state separately via its clear method.

When to prefer TARGETED removal instead — only when you must keep a live wallet-connector session connected across operations (since `removeAll()` disconnects every wallet). Track exactly what you registered and drop only those:

- `remove(address)` — `Future<void>`, await. Drops one G-address's in-memory keypair AND calls `walletAdapter?.disconnectByAddress(address)` for that address only.
- `removeEd25519(verifierAddress: ..., publicKey: ...)` — `void`, synchronous. Drops one in-memory Ed25519 slot.

```dart
import 'dart:typed_data';

// From your app: delegatedSecret (String), ed25519Verifier (String), rawEd25519Seed (Uint8List)
// From the section Kit Lifecycle: kit (OZSmartAccountKit)
// Targeted alternative: preserve a wallet connection you did not register here.
String? delegatedAddress;
Uint8List? ed25519PublicKey;
try {
  delegatedAddress = await kit.externalSigners.addFromSecret(delegatedSecret);
  ed25519PublicKey = kit.externalSigners.addEd25519FromRawKey(
    secretKeyBytes: rawEd25519Seed,
    verifierAddress: ed25519Verifier,
  );
  // ... multiSignerTransfer with both signers, as above ...
} finally {
  // Synchronous and local, so it runs first: a failing wallet adapter in
  // remove() cannot skip it.
  if (ed25519PublicKey != null) {
    kit.externalSigners.removeEd25519(
      verifierAddress: ed25519Verifier,
      publicKey: ed25519PublicKey,
    );
  }
  // remove() drops the in-memory keypair before it awaits the adapter's
  // disconnectByAddress, so an adapter error leaves no key material behind.
  if (delegatedAddress != null) {
    await kit.externalSigners.remove(delegatedAddress);
  }
}
```

### signAuthEntry

For lower-level multi-signer flows, sign an auth-entry preimage with the registered signer for an address. Keypair signers sign locally; wallet signers delegate to the adapter. The signature covers the preimage as given: its network, nonce, expiration ledger, and invocation tree. Build it with `buildPreimage` from an entry whose invocation you checked and whose expiration ledger you set; a preimage from another party needs the same checks after decoding.

```dart
// From your app: base64AuthEntry (String, base64 preimage your app built with buildPreimage from a checked entry)
// From the setup above: gAddress (String), kit (OZSmartAccountKit)
final OZSignAuthEntryResult signed = await kit.externalSigners.signAuthEntry(
  gAddress,
  base64AuthEntry, // Base64 HashIDPreimage::SorobanAuthorization XDR
);
```

```dart
class OZSignAuthEntryResult {
  const OZSignAuthEntryResult({required this.signedAuthEntry, this.signerAddress});
  final String signedAuthEntry; // Base64 raw 64-byte Ed25519 signature
  final String? signerAddress;
}
```

Throws `SmartAccountSignerNotFound` when no signer matches the address, `SmartAccountTransactionSigningFailed` on a signing error.

### Standalone construction (advanced)

The multi-signer pipeline always uses `kit.externalSigners`. Construct a manager directly only for advanced use outside a kit context.

```dart
OZExternalSignerManager({
  required String networkPassphrase,
  OZExternalWalletAdapter? walletAdapter,
  OZExternalEd25519SignerAdapter? ed25519Adapter,
});
```

---

## Events

`kit.events` is an `OZSmartAccountEventEmitter`. Subscribe before the first kit operation so no early lifecycle event is missed. `emit` dispatches synchronously on the calling isolate (no microtask hop), so a listener runs before the awaiting caller resumes.

### Event types

```dart
sealed class OZSmartAccountEvent {
  String get eventTypeName;
}

final class OZSmartAccountEventWalletConnected      // contractId, credentialId
final class OZSmartAccountEventHeadlessConnected    // contractId (connectToContract)
final class OZSmartAccountEventWalletDisconnected   // contractId
final class OZSmartAccountEventCredentialCreated    // credential (OZStoredCredential)
final class OZSmartAccountEventCredentialDeleted    // credentialId
final class OZSmartAccountEventSessionExpired       // contractId, credentialId
final class OZSmartAccountEventCredentialSyncFailed // credentialId, error, stackTrace?
final class OZSmartAccountEventTransactionSigned     // contractId, credentialId?
final class OZSmartAccountEventTransactionSubmitted  // hash, success
```

### Subscriptions

```dart
// From the section Kit Lifecycle: kit (OZSmartAccountKit)
// Typed — returns an unsubscribe function.
final void Function() unsub =
    kit.events.on<OZSmartAccountEventWalletConnected>((event) {
  print('Connected to ${event.contractId}');
});
unsub();

// One-shot — auto-unsubscribes after the first matching event.
kit.events.once<OZSmartAccountEventTransactionSubmitted>((event) {
  print('First tx: ${event.hash}, ok=${event.success}');
});

// Global — receives every event.
final unsubAll = kit.events.addListener((event) {
  if (event is OZSmartAccountEventWalletDisconnected) {
    print('Disconnected: ${event.contractId}');
  }
});
```

### Error handler and other API

Listener exceptions are swallowed by default to protect other listeners. Install a handler for debugging:

```dart
// From the section Kit Lifecycle: kit (OZSmartAccountKit)
kit.events.setErrorHandler((event, error, stackTrace) {
  print('Listener failed on ${event.eventTypeName}: $error');
});

kit.events.removeAllListeners('WalletConnected'); // by event type name (typed only)
kit.events.removeAllListeners();                  // typed + global
final int n = kit.events.listenerCount('WalletConnected');
```

`OZSmartAccountEventTransactionSubmitted.success = true` means the network accepted the transaction for inclusion, NOT that it confirmed in a ledger. Use `OZTransactionResult.success` for confirmed state.

---

## Indexer

`OZIndexerClient` queries an off-chain index of smart-account contracts keyed by credential ID and signer address. Use it for fetching on-chain state without iterating context rules by hand. Its results are unverified candidates: a credential lookup lists every wallet that holds the passkey as a signer, so it is no source for a wallet address.

`kit.indexerClient` is populated when `config.indexerUrl` is set, or when a network default exists for `config.networkPassphrase` (testnet and mainnet have defaults). It is `null` only for custom networks with no explicit `indexerUrl`, so guard access with `?.`.

### Methods

```dart
Future<OZCredentialLookupResponse> lookupByCredentialId(String credentialId);
Future<OZAddressLookupResponse> lookupByAddress(String address);
Future<OZContractDetailsResponse> getContract(String contractId);
Future<OZIndexerStatsResponse> getStats();
Future<bool> isHealthy(); // never throws; false on any error
```

The `cancelToken` parameter on transaction, auth, and indexer methods is `package:dio`'s `CancelToken` (requires `import 'package:dio/dio.dart';`); the SDK barrel does not re-export it under a bare `CancelToken` name.

```dart
// From the section Standalone Passkey Authentication: auth (OZAuthenticatePasskeyResult, the result of authenticatePasskey()), kit (OZSmartAccountKit)
// From your app: contractId (String, C... smart account address), signerAccountId (String, G... signer address)
final response = await kit.indexerClient?.lookupByCredentialId(auth.credentialId);
for (final c in response?.contracts ?? const []) {
  print('${c.contractId} (${c.contextRuleCount} rules)');
}

final contracts =
    (await kit.indexerClient?.lookupByAddress(signerAccountId))?.contracts ??
        const <OZIndexedContractSummary>[];

final details = await kit.indexerClient?.getContract(contractId);
for (final rule in details?.contextRules ?? const []) {
  print('Rule ${rule.contextRuleId}: ${rule.signers.length} signers, '
      '${rule.policies.length} policies');
}
```

`lookupByCredentialId` accepts the Base64URL credential ID (the SDK converts it to hex for the HTTP call). It throws `SmartAccountValidationException`, `SmartAccountIndexerRequestFailed`, or `SmartAccountIndexerTimeout`; address/contract lookups validate the address shape and throw `SmartAccountValidationException` on bad input.

### Direct construction (standalone use)

```dart
final indexer = OZIndexerClient.forNetwork(Network.TESTNET.networkPassphrase)
    ?? (throw StateError('No default indexer URL for this network'));
// or OZIndexerClient(indexerUrl, timeout: Duration(...))
// Close it yourself when used standalone; the kit closes kit.indexerClient automatically.
await indexer.close();
```

Static helpers: `OZIndexerClient.defaultIndexerUrls` (map), `OZIndexerClient.getDefaultUrl(passphrase)`, `OZIndexerClient.forNetwork(passphrase, {timeout})`.

### Response types

```dart
class OZCredentialLookupResponse {
  final String credentialId;                       // hex, as the indexer returns it
  final List<OZIndexedContractSummary> contracts;
  final int count;
  final int schema;                                // always 2
  final bool complete;                             // every fact available and current
  final int indexedThroughLedger;                  // last ledger the indexer processed
  final List<String>? incompleteReasons;           // 'reducer_errors', 'index_behind'
}

class OZAddressLookupResponse {
  final String signerAddress;
  final List<OZIndexedContractSummary> contracts;
  final int count;
}

class OZContractDetailsResponse {
  final String contractId;
  final OZIndexedContractSummary summary;
  final List<OZIndexedContextRule> contextRules;
}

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

class OZIndexedContextRule {
  final int contextRuleId;
  final List<OZIndexedSigner> signers;
  final List<OZIndexedPolicy> policies;
}

class OZIndexedSigner {
  final String signerType;     // 'External' | 'Delegated' | 'Native'
  final String? signerAddress; // populated for Delegated
  final String? credentialId;  // HEX, populated for External
}

class OZIndexedPolicy {
  final String policyAddress;
  final Object? installParams; // untyped JSON
}

class OZIndexerStatsResponse { final OZIndexerStats stats; }

class OZIndexerStats {
  final int totalEvents;
  final int uniqueContracts;
  final int uniqueCredentials;
  final int firstLedger;
  final int lastLedger;
  final List<OZEventTypeCount> eventTypes;
}

class OZEventTypeCount { final String eventType; final int count; }
```

```dart
// WRONG: treating OZIndexedSigner.credentialId as Base64URL — the indexer returns HEX here
// CORRECT: it is lowercase hex (no 0x prefix). Convert before matching the SDK's
//          internal Base64URL credential IDs:
//   final bytes = Util.hexToBytes(indexed.credentialId!);
//   final base64url = base64Url.encode(bytes).replaceAll('=', '');
```

---

## Deterministic Address Derivation

The contract address for a smart account is deterministic given the same credential ID, deployer, and network passphrase. `SmartAccountUtils.deriveContractAddress` is synchronous.

```dart
import 'dart:convert';

// From the section Kit Lifecycle: kit (OZSmartAccountKit)
// From your app: walletResult (OZCreateWalletResult)
final deployer = await kit.getDeployer();
final String derived = SmartAccountUtils.deriveContractAddress(
  credentialId: base64Url.decode(base64Url.normalize(walletResult.credentialId)), // raw credential-ID bytes
  deployerPublicKey: deployer.accountId,                     // G-address of deployer
  networkPassphrase: Network.TESTNET.networkPassphrase,
); // returns a C-address
```

Algorithm:

```text
salt          = SHA-256(credentialId)
deployerAddr  = SCAddress::Account(deployerPublicKey)
networkId     = SHA-256(networkPassphrase as UTF-8)
preimage      = HashIDPreimage::ContractID { networkId, FromAddress { deployerAddr, Uint256(salt) } }
contractBytes = SHA-256(XDR_encode(preimage))
contractId    = StrKey.encodeContractId(contractBytes)
```

A contract at a derived address is an unverified candidate; `connectWallet` verifies it by its creation and context rule.

### Also exposed

```dart
import 'dart:typed_data';

static Uint8List SmartAccountUtils.getContractSalt(Uint8List credentialId);
static Uint8List SmartAccountUtils.normalizeSignature(Uint8List derSignature);
static Uint8List SmartAccountUtils.extractPublicKeyFromRegistration({
  Uint8List? publicKey,
  Uint8List? authenticatorData,
  Uint8List? attestationObject,
});
```

`normalizeSignature` converts a DER-encoded secp256r1 signature to 64-byte compact `r || s` with low-S normalization, required for Soroban signature verification.

---

## Deployer Details

The deployer is the Stellar keypair that signs the deployment. Its public key participates in address derivation, so the contract address is deterministic per deployer + credential.

Anyone who knows the SDK can reconstruct the secret of the [default deployer](#default-deployer). The SDK therefore uses it only to sign the authorization of a wallet creation, never as a transaction source or fee payer. For the relayer it needs, see [Create, deploy, and fund on testnet](#create-deploy-and-fund-on-testnet) and [Submission modes](#submission-modes). After deployment, only the configured signers (passkeys, delegated, Ed25519) can authorize operations; the deployer is not a signer or admin and cannot move funds or change policies.

Every app using the default deployer shows the same deployer G-address on-chain; set `deployerKeypair` or `deployerSigner` to a deployer you control for mainnet attribution. Clients that do not know the deployer public key cannot derive addresses locally; they need an indexer.

### Deployer signer

`deployerSigner` (`OZDeployerSigner`) creates wallets with your own deployer account while its secret stays on your backend. Its `address` must be a `G...` address. `kit.getDeployer()` then returns a keypair of that address without a secret.

- The kit calls `signAuthEntry(entryXdr)` with the deployer's authorization entry as base64 `SorobanAuthorizationEntry` XDR, complete except for the signature, and deploys the returned entry as it is. The network accepts it when its signatures reach the account's medium threshold, so the account's own key or several signers may sign. If the signer throws or does not return a valid entry, the call throws `SmartAccountTransactionSigningFailed` (5002). `deployPendingCredential` tries the deployment again, also after the network refused the signatures.
- `autoSubmit: true` sends the host function and the signed entry to the relayer's `send`. Without `relayerUrl`, or with `forceMethod: OZSubmissionMethod.rpc`, `createWallet` throws 5003 before the passkey prompt and `deployPendingCredential` before the build. `autoSubmit: false` returns `relayerPayload` and needs no relayer.
- Wallet transactions go only through the relayer. The RPC route and a missing relayer throw 5003 before any prompt; a route that needs an envelope throws after the simulation, before any entry is signed ([Submission modes](#submission-modes)).
- A relayer that filters deployments must allow the deployer address and the account WASM hash.
- A wallet address derives from the deployer address, the credential ID, and the network, so a signer for the account of a former `deployerKeypair` keeps every wallet address. To move a released `deployerKeypair` of your own deployer account to a backend: add a signer whose weight reaches the account's medium threshold, and keep its key on your backend; release the app with `deployerSigner`; once users have updated, remove the old key with `setMasterKeyWeight(0)`. Before that, the remaining signers' weights must also reach the high threshold, or nobody can change the account's signers or thresholds again. Old app versions then can no longer create wallets or pay fees with the old key; they still connect.

```dart
import 'package:dio/dio.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

/// Asks the app's backend to sign the deployer's authorization entry.
class BackendDeployerSigner extends OZDeployerSigner {
  BackendDeployerSigner(this.address, this.signUrl);

  @override
  final String address;
  final String signUrl;
  final Dio _dio = Dio();

  @override
  Future<String> signAuthEntry(String entryXdr) async {
    // Send the user's session with the request, so that the backend can
    // authenticate the caller.
    final response = await _dio.post<Map<String, dynamic>>(
      signUrl,
      data: {'entryXdr': entryXdr},
    );
    return response.data!['entryXdr'] as String;
  }
}

final config = OZSmartAccountConfig(
  rpcUrl: 'https://soroban-testnet.stellar.org',
  networkPassphrase: Network.TESTNET.networkPassphrase,
  accountWasmHash:
      'c514d35ea67eaea9bfc1fb3327854c0c06111bc1ddebd4fe217c504c1004b9e1',
  webauthnVerifierAddress:
      'CB26VN37RCVNTHJZDEPK6IRO2MMTS3Z2IEO5JD5BINY2OOJ5KKJG7NKY',
  relayerUrl: 'https://relayer.example.com', // submits deployments and wallet transactions
  deployerSigner: BackendDeployerSigner(
    'GB6A7GGCAFT6JIGYAYKS75NPK7BAUZNH5MC4M7WCTT5UC7X3LCZXTV27',
    'https://api.example.com/deployer/sign',
  ),
);
```

The backend authenticates its user, then signs only an entry that creates one of your wallets. A signature on any other entry lets the caller deploy other code, or wallets with other signers, under your deployer. `sign` binds the signature to the network passed. With several keys, call `sign` once per key in ascending order of the raw public-key bytes, which can differ from the order of the `G...` addresses as text:

```dart
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

/// Returns [entryXdr] signed with [signingKey] when the entry authorizes
/// exactly the creation of one of your wallets by the deployer account
/// [deployerAddress], and null otherwise. [signingKey] is a signer of that
/// account, its master key or another one. Authenticate the user who asks
/// before you call it. [expectedPolicies] is
/// `OZPolicyManager.policiesToScVal({})` for wallets without deploy-time
/// policies.
String? signWalletDeployment(
  String entryXdr, {
  required String deployerAddress,
  required KeyPair signingKey, // with its secret, kept on the backend
  required Network network,
  required String accountWasmHash,
  required String webauthnVerifierAddress,
  required XdrSCVal expectedPolicies,
}) {
  // The entry is untrusted: any decoding error refuses it.
  try {
    final entry = SorobanAuthorizationEntry.fromBase64EncodedXdr(entryXdr);

    // Your deployer's entry for one creation of your account WASM from
    // your deployer address.
    final create = entry.rootInvocation.function.createContractV2HostFn;
    final from = create?.contractIDPreimage.fromAddress;
    final wasmHash = create?.executable.wasmHash;
    if (entry.credentials.addressCredentials?.address.accountId !=
            deployerAddress ||
        entry.rootInvocation.subInvocations.isNotEmpty ||
        create == null ||
        from == null ||
        Address.fromXdr(from.address).accountId != deployerAddress ||
        wasmHash == null ||
        Util.bytesToHex(wasmHash.hash) != accountWasmHash.toLowerCase() ||
        create.constructorArgs.length != 2) {
      return null;
    }

    // One External signer: the WebAuthn verifier and the passkey's 65-byte
    // public key followed by its credential ID.
    final signers = create.constructorArgs[0].vec;
    final signer = signers?.length == 1 ? signers!.single.vec : null;
    final verifier = signer?.length == 3
        ? signer![1].address?.contractId
        : null;
    final keyData = verifier != null ? signer![2].bytes?.sCBytes : null;
    if (keyData == null ||
        signer![0].sym != 'External' ||
        StrKey.encodeContractId(verifier!.hash) != webauthnVerifierAddress ||
        keyData.length <= 65 ||
        keyData.length > OZConstants.maxExternalKeySize ||
        create.constructorArgs[1].toBase64EncodedXdrString() !=
            expectedPolicies.toBase64EncodedXdrString()) {
      return null;
    }
    // Throws, and so refuses, unless the key is a P-256 point.
    SmartAccountUtils.extractPublicKeyFromRegistration(
      publicKey: keyData.sublist(0, 65),
    );

    // The salt binds the wallet address to that credential ID.
    final credentialId = keyData.sublist(65);
    if (Util.bytesToHex(from.salt.uint256) !=
        Util.bytesToHex(Util.hash(credentialId))) {
      return null;
    }
    entry.sign(signingKey, network);
    return entry.toBase64EncodedXdrString();
  } catch (_) {
    return null;
  }
}
```

### Going to mainnet

- Set `networkPassphrase` to the mainnet passphrase and point `rpcUrl` at a mainnet Soroban RPC.
- Stop using Friendbot. `FriendBot.fundTestAccount` targets testnet only — fund mainnet accounts with real XLM out-of-band.
- Set `autoFund: false` on `createWallet` and `deployPendingCredential`, and fund wallets out-of-band. `autoFund` funds through `fundWallet`, which draws on Friendbot and works on testnet only.
- Choose the deployer. Keep the shared default deployer with a relayer: addresses stay interoperable with the Stellar smart-account-kit, the relayer pays the fees, and no app funds the shared deployer account. Or use your own deployer account: a funded `deployerKeypair`, or a `deployerSigner` with a relayer when its secret stays on your backend. Your wallets get their own address namespace. A connect derives addresses for the configured deployer and `acceptedDeployers`, so list every earlier deployer there.
- Audit `storage`: `OZInMemoryStorageAdapter` loses the stored credential metadata on process exit, so pending deployments, this device's approvals and silent reconnects are lost. The passkey a wallet was created with connects again through its derived addresses, after a new creation check and a passkey prompt. A passkey added to a wallet does not connect without its stored credential. Only losing every signer loses the account.
- Replace any testnet-only contract addresses (WASM hash, WebAuthn verifier, policy contracts) with mainnet values; cross-check against the network passphrase.
- Consider shortening `signatureExpirationLedgers` from the default 720 for high-value flows.

---

## Error Handling

The sealed `SmartAccountException` carries a `code` (`SmartAccountErrorCode`) and a `message`. Each category is a sealed subclass with concrete leaf types. RPC lookup exceptions from `connectWallet` and `connectToContract` propagate unchanged.

Methods on `OZWalletOperations` and `OZTransactionOperations` that take `cancelToken` throw `SmartAccountTransactionSubmissionFailed` (5003) when it is canceled before return. The message is `Transaction submission failed: Operation cancelled`, with the token's `DioException` as `cause`. Cancellation replaces a result or another `Exception`; Dart `Error`s pass through unchanged. Once observed, cancellation prevents new passkey prompts, connections, session writes and credential updates/deletions. Work already started may complete, and submitted transactions stay submitted. A completed registration is saved as a pending credential even when cancellation occurs during the ceremony.

```dart
sealed class SmartAccountException implements Exception {
  final SmartAccountErrorCode code;
  final String message;
  final Object? cause;
}
```

### Hierarchy

| Category (sealed) | Concrete leaf types |
|-------------------|---------------------|
| `SmartAccountConfigurationException` | `SmartAccountInvalidConfig`, `SmartAccountMissingConfig` |
| `SmartAccountWalletException` | `SmartAccountWalletNotConnected`, `SmartAccountWalletAlreadyExists`, `SmartAccountWalletNotFound`, `SmartAccountWalletCodeNotAccepted`, `SmartAccountWalletProvenanceUnverified`, `SmartAccountWalletOwnershipUnverified`, `SmartAccountWalletIndexerBehind` |
| `SmartAccountCredentialException` | `SmartAccountCredentialNotFound`, `SmartAccountCredentialAlreadyExists`, `SmartAccountCredentialInvalid`, `SmartAccountCredentialDeploymentFailed` |
| `WebAuthnException` | `WebAuthnRegistrationFailed`, `WebAuthnAuthenticationFailed`, `WebAuthnNotSupported`, `WebAuthnCancelled` |
| `SmartAccountTransactionException` | `SmartAccountTransactionSimulationFailed`, `SmartAccountTransactionSigningFailed`, `SmartAccountTransactionSubmissionFailed`, `SmartAccountTransactionTimeout` |
| `SmartAccountSignerException` | `SmartAccountSignerNotFound`, `SmartAccountSignerInvalid` |
| `SmartAccountValidationException` | `SmartAccountInvalidAddress`, `SmartAccountInvalidAmount`, `SmartAccountInvalidInput` |
| `SmartAccountStorageException` | `SmartAccountStorageReadFailed`, `SmartAccountStorageWriteFailed` |
| `SmartAccountSessionException` | `SmartAccountSessionExpired`, `SmartAccountSessionInvalid` |
| `SmartAccountIndexerException` | `SmartAccountIndexerRequestFailed`, `SmartAccountIndexerTimeout` |

`SmartAccountWalletCodeNotAccepted` has code 2005 (`SmartAccountErrorCode.walletCodeNotAccepted`). It carries `contractId` (`String?`, the refused smart account), `actualWasmHash` (`String?`, lowercase hex, `null` when the account runs no WASM code) and `acceptedWasmHashes` (`List<String>`, the lowercase list the check applied). An instance made by `wrapError` carries no contract ID, no hash, and an empty list. Its messages:

```
Smart account <contractId> runs code <actualWasmHash> that is not in acceptedWasmHashes. If the account was upgraded on purpose, add this hash to acceptedWasmHashes.
Smart account <contractId> runs no WASM code, so it cannot match acceptedWasmHashes.
```

### Handling pattern

```dart
// From the section Kit Lifecycle: kit (OZSmartAccountKit)
try {
  final wallet = await kit.walletOperations.createWallet(
    userName: 'Alice',
    autoSubmit: true,
  );
  print('Created: ${wallet.contractId}');
} on WebAuthnCancelled {
  print('User cancelled the biometric prompt'); // neutral dismissal state
} on WebAuthnException catch (e) {
  print('WebAuthn failed: ${e.message}'); // no credential, rpId mismatch, etc.
} on SmartAccountTransactionException catch (e) {
  print('Transaction failed: ${e.message}');
} on SmartAccountWalletNotFound {
  print('Wallet not found on-chain');
} on SmartAccountException catch (e) {
  print('Error [${e.code.code}]: ${e.message}');
}
```

Catch the category base (`WebAuthnException`, `SmartAccountTransactionException`, ...) for coarse handling; catch a leaf type (`WebAuthnCancelled`, `SmartAccountWalletNotFound`, ...) for fine-grained recovery. Order leaf `on` clauses before their category base.

---

## Constants

```dart
OZConstants.maxSigners;             // 15 (per context rule)
OZConstants.maxPolicies;            // 5  (per context rule)
OZConstants.defaultSessionExpiryMs; // 604800000 (7 days)
OZConstants.defaultTimeoutSeconds;  // 30
OZConstants.defaultRelayerTimeoutMs;// 360000 (6 min)
OZConstants.defaultIndexerTimeoutMs;// 10000
WebAuthnProvider.defaultTimeoutMs;  // 60000
OZConstants.friendbotReserveXlm;    // 5
```

`OZConstants` does NOT bundle a testnet WASM hash or contract addresses — supply those via `OZSmartAccountConfig`.

---

## Pitfall recap

- BigInt for large amounts: `transfer` takes a decimal `String` amount; `contractCall` i128 args are `BigInt` via `Util.bigIntToI128ScVal(OZTransactionOperations.amountToBaseUnits(...))`. <a id="bigint-for-large-amounts"></a>
- C-address alphabet is base32 `A-Z` + `2-7` (RFC 4648) — never use digits `0`, `1`, `8`, `9`. Invalid C-addresses are rejected silently by `StrKey.isValidContractId` and surface as `SmartAccountConfigurationException` / `SmartAccountValidationException`.
- `await` is required for async external-signer methods, especially `canSignFor` and `removeAll`. `addEd25519FromRawKey`, `canSignEd25519For`, and `removeEd25519` are synchronous — do not `await` them.
- `autoFund` needs a `nativeTokenContract`, runs only with `autoSubmit: true`, and funds on testnet only; off testnet `fundResult` holds 5003.
- Call `close()` last; RPC-backed manager calls fail after `close()`.
- Clear in-memory external signing material on both success and failure (`try/finally`). See [Multi-signer cleanup lifecycle](#multi-signer-cleanup-lifecycle).

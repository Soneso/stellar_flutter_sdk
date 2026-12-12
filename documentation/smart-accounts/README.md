# Smart Account Kit

The Smart Account Kit provides passkey-authenticated smart accounts on
Stellar using OpenZeppelin's Soroban contracts. Users authenticate with
biometrics (Face ID, fingerprint, security keys) instead of managing
secret keys. The SDK handles wallet creation, contract deployment,
transaction signing, signer management, and policy enforcement across
Android, iOS, and Flutter web.

> [!CAUTION]
> This SDK's smart-account support, its smart-account demo app, and the relayer proxy that the demo app uses have not received an independent third-party security audit.
> Defects can cause unauthorized transactions, loss of access, or permanent asset loss.
> The OpenZeppelin Stellar contracts behind the smart accounts have a [separate audit](https://www.openzeppelin.com/news/stellar-contracts-rc-v0.7.0-audit) with a different scope.
> The contract builds in current use come from later source revisions than that audit covers.
> Do not store or control assets you cannot afford to lose.
> Limit balances, signer permissions, policy allowances, and relayer permissions.
> Monitor your wallets and keep a recovery path, such as a backup signer.
> Keep a signer that can authorize an upgrade of the wallet contract.
> You use this software and related services at your own risk.
> It comes without warranty under the [MIT License](../../LICENSE). See also [SECURITY.md](../../SECURITY.md).

New to smart accounts? Start with the [onboarding guide](onboarding.md)
for background on how smart accounts, passkeys, and the on-chain
contracts work.

For a runnable reference implementation, see the [demo app](https://github.com/Soneso/flutter-oz-smartaccount-demo).

## Overview

A smart account is a Soroban contract that replaces traditional Stellar
key management with programmable authorization. Each smart account
supports:

- **Passkey authentication**: Users sign transactions with WebAuthn
  (secp256r1) instead of Ed25519 secret keys
- **Multiple signers**: Combine passkeys, delegated Stellar accounts,
  and Ed25519 keys on a single account. All three signer types support
  full multi-signer signing through the `OZMultiSignerManager` pipeline.
- **Context rules**: Define different authorization requirements for
  different operation types
- **Policies**: Enforce authorization constraints such as spending
  limits and multi-signature thresholds, or add custom policy contracts
- **Fee sponsoring**: Submit transactions through a relayer so users
  never pay gas fees
- **Indexer lookup**: An indexer lists every wallet that holds a passkey
  as a signer, as unverified candidates; a connect uses it only to find
  the wallet's creation transaction
- **Session management**: Silent reconnection without re-authentication
  for 7 days (configurable)

The kit wraps the OpenZeppelin smart account contracts deployed on
Soroban. The on-chain contract stores signers and policies; the SDK
handles WebAuthn ceremonies, transaction assembly, authorization entry
signing, and submission.

## Architecture

The kit is split into two layers: a protocol-agnostic `core/` layer (signer types, signature wrappers, the `WebAuthnProvider` interface, and crypto helpers usable by any Soroban `CustomAccountInterface` contract) and an OpenZeppelin-specific `oz/` layer (the kit, managers, relayer/indexer clients, and storage adapters).

```
+-----------------------------------------------------------------------+
|                         Your Application                              |
+-----------------------------------------------------------------------+
        |
        v
+-----------------------------------------------------------------------+
|                       OZSmartAccountKit                               |
|  Entry point. Created via OZSmartAccountKit.create(config: ...).      |
|  Provides sub-managers as properties:                                 |
|                                                                       |
|  +-----------------------+  +------------------------------+          |
|  | walletOperations      |  | transactionOperations        |          |
|  | (OZWalletOperations)  |  | (OZTransactionOperations)    |          |
|  +-----------------------+  +------------------------------+          |
|  +-----------------------+  +------------------------------+          |
|  | signerManager         |  | contextRuleManager           |          |
|  | (OZSignerManager)     |  | (OZContextRuleManager)       |          |
|  +-----------------------+  +------------------------------+          |
|  +-----------------------+  +------------------------------+          |
|  | policyManager         |  | multiSignerManager           |          |
|  | (OZPolicyManager)     |  | (OZMultiSignerManager)       |          |
|  +-----------------------+  +------------------------------+          |
|  +-----------------------+  +------------------------------+          |
|  | credentialManager     |  | events                       |          |
|  | (OZCredentialManager) |  | (OZSmartAccountEventEmitter) |          |
|  +-----------------------+  +------------------------------+          |
+-----------------------------------------------------------------------+
           |                     |                        |
           v                     v                        v
+------------------+  +------------------+  +-------------------------+
| WebAuthnProvider |  | OZStorageAdapter |  | OZExternalWalletAdapter |
| (platform impl)  |  | (platform impl)  |  | (optional)              |
+------------------+  +------------------+  +-------------------------+

        OZSmartAccountKit also uses:

+----------------+  +------------------+  +---------------------+
| SorobanServer  |  | OZRelayerClient  |  | OZIndexerClient     |
| (Soroban RPC)  |  | (fee sponsoring) |  | (creation lookup)   |
+----------------+  +------------------+  +---------------------+
```

**OZSmartAccountKit** is the single entry point. It holds configuration,
connection state (`isConnected`, `credentialId`, `contractId`), and
exposes all operations through sub-managers. Each sub-manager receives a
reference to the kit and uses its Soroban server, relayer, indexer, and
storage internally.

**WebAuthnProvider** is a platform-specific interface you implement, or
use the provided implementation. It triggers the OS-level biometric
prompt and returns raw WebAuthn attestation/assertion data.

**OZStorageAdapter** persists credentials and sessions. The SDK includes an
in-memory adapter for testing and platform-storage adapters for
production (see the Configuration Reference).

**External signing** flows through one kit-owned
`OZExternalSignerManager`, exposed as `kit.externalSigners` — the single
front door for all external (non-passkey) signers. Supply adapters for
external wallet signers (e.g. Freighter or WalletConnect) and for raw
Ed25519 signers (e.g. an HSM or remote signing service) via
configuration, or register in-memory keypairs at runtime. See the
[demo app](https://github.com/Soneso/flutter-oz-smartaccount-demo) for
examples.

## Quick Start

This example configures the kit, creates a wallet, and sends a transfer.

```dart
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

// Step 1: Configure the kit
//
// Required fields come from the OpenZeppelin deployment:
// - rpcUrl: Soroban RPC endpoint
// - networkPassphrase: Stellar network identifier
// - accountWasmHash: SHA-256 hash of the smart account WASM (64-char hex)
// - webauthnVerifierAddress: deployed WebAuthn verifier contract (C-address)
//
// Optional fields configure platform adapters and services.

final webauthn = PlatformWebAuthnProvider(
  rpId: 'example.com',
  rpName: 'My Smart Wallet',
);

final config = OZSmartAccountConfig(
  rpcUrl: 'https://soroban-testnet.stellar.org',
  networkPassphrase: Network.TESTNET.networkPassphrase,
  accountWasmHash: '<64-char hex WASM hash>',
  webauthnVerifierAddress: '<C-address of the WebAuthn verifier>',
  webauthnProvider: webauthn,
  storage: OZPlatformStorageAdapter(),         // optional: defaults to OZInMemoryStorageAdapter
  relayerUrl: 'https://relayer.example.com', // required for submissions with the default deployer
  indexerUrl: 'https://indexer.example.com', // optional: a connect reads wallet creation transactions here
);

// Step 2: Create the kit

final kit = OZSmartAccountKit.create(config: config);

// Step 3: Create a new wallet
//
// Triggers a WebAuthn registration ceremony (biometric prompt), derives a
// deterministic contract address, deploys the smart account contract, and
// funds it via Friendbot (testnet).

final wallet = await kit.walletOperations.createWallet(
  userName: 'Alice',
  autoSubmit: true,
  autoFund: true,
  nativeTokenContract: '<C-address of native XLM SAC>',
);

// wallet.credentialId         -- Base64URL-encoded credential ID
// wallet.contractId           -- Stellar C-address of the deployed contract
// wallet.publicKey            -- 65-byte uncompressed secp256r1 public key
// wallet.relayerPayload       -- deployment sent to the relayer (default deployer)
// wallet.fundResult           -- funding outcome (set when autoFund = true)
// wallet.transactionHash      -- deployment tx hash (set when autoSubmit = true)

// Step 4: Transfer tokens
//
// Triggers a WebAuthn authentication ceremony (biometric prompt) to sign
// the authorization entry. The relayer submits the transaction and pays the
// fee.

final result = await kit.transactionOperations.transfer(
  tokenContract: '<C-address of token contract>',
  recipient: '<recipient G-address>',
  amount: '10', // decimal; the SDK converts to the token's base units
);

if (result.success) {
  print('Transfer succeeded. Hash: ${result.hash}');
} else {
  print('Transfer failed: ${result.error}');
}

// Step 5: Disconnect when done
//
// Clears in-memory state and stored session. Credentials remain in storage
// for reconnection.

await kit.disconnect();
```

The hash in `accountWasmHash` needs a digest scheme, from the built-in table or from `authDigestSchemes`: see [Accepted account builds](#accepted-account-builds).

A connect verifies the wallet's creation transaction unless this device approved the wallet or added the passkey to it. This device approved a wallet for a passkey when the passkey's stored credential records that this device verified that wallet's creation and the passkey. A passkey added on this device is one whose stored credential records that this device added it to the wallet. The connect finds the creation transaction by the hash this device stored when it created the wallet, else through the indexer: `indexerUrl`, or the default indexer on testnet and mainnet. Without an indexer and without a usable stored hash, it refuses the wallet with `SmartAccountWalletProvenanceUnverified` (2006, `creationHashUnknown`).

The example above wires the mobile adapters (`PlatformWebAuthnProvider` + `OZPlatformStorageAdapter`). On web, swap them for the browser equivalents (`BrowserWebAuthnProvider` + `OZIndexedDBStorageAdapter`); see [Sub-pages](#sub-pages) for per-platform setup.

### Reconnecting to an Existing Wallet

On app relaunch, use a two-phase connect pattern. Phase 1 silently
restores the session without prompting the user. If no session exists,
show a connect button and let the user trigger Phase 2.

```dart
final kit = OZSmartAccountKit.create(config: config);

// Phase 1: Silent restore at app launch (no biometric prompt)
final silent = await kit.walletOperations.connectWallet();
switch (silent) {
  case null:
    // No usable session: render a "Connect" button.
    break;
  case OZConnectWalletConnected(:final contractId):
    print('Reconnected to $contractId');
  case OZConnectWalletAmbiguous():
    // Unreachable on the silent restore path.
    break;
}

// Phase 2: User taps "Connect" -- triggers WebAuthn if no session
final result = await kit.walletOperations.connectWallet(
  options: const OZConnectWalletOptions(prompt: true),
);
switch (result) {
  case null:
    // Unreachable when prompt is true.
    break;
  case OZConnectWalletConnected(:final contractId):
    print('Connected to $contractId');
  case OZConnectWalletAmbiguous(:final candidates, :final credentialId):
    // Several addresses derived from this passkey hold a contract; none
    // is verified yet. Show a picker; reconnect with the chosen address.
    // The reconnect prompts again unless this device approved that wallet.
    final chosen = await showContractPicker(candidates);
    await kit.walletOperations.connectWallet(
      options: OZConnectWalletOptions(
        credentialId: credentialId,
        contractId: chosen,
      ),
    );
}
```

A connect refuses a wallet with `SmartAccountWalletCodeNotAccepted` (2005) when it runs code that is not in [`acceptedWasmHashes`](#accepted-account-builds). It throws `SmartAccountWalletProvenanceUnverified` (2006) when the wallet's creation cannot be verified; `reason.isPermanent` is true when a later attempt cannot verify the creation either. It throws `SmartAccountWalletOwnershipUnverified` (2007) when the passkey does not prove that it is the wallet's signer. These three end the kit's connection to that wallet and remove its stored session. `SmartAccountWalletIndexerBehind` (2008) is temporary: retry later. A session restore does not throw for 2005, 2006 or 2007, for a wallet that is gone, or for a session whose wallet this device neither approved nor added the passkey to. It clears the stored session and ends a connection made with that session ([`connectWallet`](api-reference.md#connectwallet)), so Phase 1 returns `null` and Phase 2 goes on to the WebAuthn prompt.

RPC lookup failures, including JSON-RPC error responses, propagate to the caller and keep the stored session for retry.

Force fresh authentication when needed (e.g., before sensitive
operations):

```dart
final fresh = await kit.walletOperations.connectWallet(
  options: const OZConnectWalletOptions(fresh: true),
);
```

Connect directly with a known credential ID, skipping the session. The
call prompts for the passkey unless this device approved the wallet or
added the passkey to it, and always when `fresh: true` is set. A `contractId` must be an address derived from the
passkey or the wallet of its stored credential; any other throws
`SmartAccountWalletProvenanceUnverified` (2006) before any request.
With a `contractId`, the result on success is `OZConnectWalletConnected`:

```dart
final direct = await kit.walletOperations.connectWallet(
  options: const OZConnectWalletOptions(
    credentialId: '<credential id>',
    contractId: '<C-address>',
  ),
);
```

### Connecting Headlessly

Connect to an existing smart account by contract address alone, with no
passkey credential -- for autonomous signers and backend services that
drive the account through the multi-signer / external-signer path. No
WebAuthn, no saved session; single-passkey operations are rejected, so
calls must pass an explicit signer.

```dart
final headless =
    await kit.walletOperations.connectToContract('<C-address>');
// Emits OZSmartAccountEventHeadlessConnected; afterwards
// kit.isHeadless == true and kit.credentialId == null.
```

`connectToContract` throws `SmartAccountWalletCodeNotAccepted` before the kit connects when the contract runs code that is not in [`acceptedWasmHashes`](#accepted-account-builds).

### Retrying Failed Deployments

When `createWallet(autoSubmit: false)` is used, or if a deployment fails
after the credential is created, use `deployPendingCredential`: it builds,
signs, and submits a new deployment. The credential must exist in local
storage, and the kit must use the same deployer as `createWallet` did
([`deployPendingCredential`](api-reference.md#deploypendingcredential)).
`OZCreateWalletResult` always carries the deployment, so it can also be
submitted externally: `relayerPayload` with the default deployer or a
`deployerSigner`, `signedTransactionXdr` with a `deployerKeypair`.

```dart
final result = await kit.walletOperations.deployPendingCredential(
  credentialId: pendingCredentialId,
  autoSubmit: true,
);
print('Deployed: ${result.contractId}, tx: ${result.transactionHash ?? "(deferred)"}');
```

While you submit the transaction externally, the kit keeps its previous
connection and session, if any: `fundWallet` and `connectWallet()`
without options act on that wallet. After the network confirms the
transaction, connect to the new wallet with its credential ID, here
`pendingCredentialId`:

```dart
await kit.walletOperations.connectWallet(
  options: OZConnectWalletOptions(credentialId: pendingCredentialId),
);
```

### Managing Signers

Add additional signers to a context rule so multiple parties can
authorize transactions.

```dart
// Add a delegated Stellar account as a signer on the Default
// context rule (ID 0)
final addResult = await kit.signerManager.addDelegated(
  contextRuleId: 0,
  address: '<delegated G-address>',
);

// Add a new passkey signer (handles WebAuthn registration,
// credential storage, and on-chain signer addition in one step)
final passkeyResult = await kit.signerManager.addNewPasskeySigner(
  contextRuleId: 0,
  userName: 'Alice backup device',
);
// passkeyResult.credentialId      -- Base64URL-encoded credential ID (no padding)
// passkeyResult.publicKey         -- 65-byte uncompressed secp256r1 public key
// passkeyResult.transactionResult -- on-chain submission result

// Low-level alternative: add a passkey signer with
// pre-extracted cryptographic materials
final lowLevelResult = await kit.signerManager.addPasskey(
  contextRuleId: 0,
  publicKey: otherPublicKey,       // 65-byte uncompressed secp256r1 key
  credentialId: otherCredentialId, // raw credential ID bytes
);

// Remove a signer by its on-chain signer ID
final removeResult = await kit.signerManager.removeSigner(
  contextRuleId: 0,
  signerId: 1,
);
```

### Adding Policies

Policies enforce constraints on context rules. Each context rule
supports up to 5 policies. Built-in helpers cover the three
OpenZeppelin policy contracts: `addSimpleThreshold`,
`addWeightedThreshold`, and `addSpendingLimit`.

```dart
// Require 2-of-3 signers to authorize
final thresholdResult = await kit.policyManager.addSimpleThreshold(
  contextRuleId: 0,
  policyAddress: '<C-address of the simple-threshold policy>',
  threshold: 2,
);

// Limit spending to 1000 XLM per day
final limitResult = await kit.policyManager.addSpendingLimit(
  contextRuleId: 0,
  policyAddress: '<C-address of the spending-limit policy>',
  spendingLimit: '1000',
  periodLedgers: Util.ledgersPerDay,
);
```

For custom policy contracts beyond the built-in types, use `addPolicy`
with an `OZRawPolicyParams` wrapping the policy-specific install parameters:

```dart
final result = await kit.policyManager.addPolicy(
  contextRuleId: 0,
  policyAddress: '<C-address of the custom policy>',
  installParams: OZRawPolicyParams(
    XdrSCVal.forMap([
      XdrSCMapEntry(
        XdrSCVal.forSymbol('my_param'),
        XdrSCVal.forU32(42),
      ),
    ]),
  ),
);
```

### Multi-Signer Operations

When a context rule requires multiple signers, use
`kit.multiSignerManager` to coordinate signatures. `multiSignerTransfer()`
handles token transfers; `multiSignerContractCall()` handles arbitrary
external contract calls (e.g., governance votes, multisig swaps),
authorized through the matching context rule; and
`multiSignerExecuteAndSubmit()` routes a call through the smart account's
`execute` entry point.

All three signer kinds — passkey (`OZSelectedSignerPasskey`), delegated
wallet (`OZSelectedSignerWallet`), and Ed25519 external
(`OZSelectedSignerEd25519`) — may be mixed in the same `selectedSigners`
list. Wallet and Ed25519 signers resolve through the kit-owned
`kit.externalSigners` manager: register an in-memory key at runtime
(`kit.externalSigners.addFromSecret(...)` /
`kit.externalSigners.addEd25519FromRawKey(...)`) or supply an adapter at
kit construction (`externalWallet` / `externalEd25519Adapter`).

See the [API Reference](api-reference.md#multi-signer-operations) for
`OZSelectedSigner` types, custody models, and registration examples.

### Error Handling

The kit's own errors are typed exceptions from the `SmartAccountException`
hierarchy:

```dart
try {
  final wallet = await kit.walletOperations.createWallet(
    userName: 'Alice',
    autoSubmit: true,
  );
} on WebAuthnCancelled {
  print('User cancelled the biometric prompt');
} on WebAuthnNotSupported catch (e) {
  print('WebAuthn not configured: ${e.message}');
} on SmartAccountTransactionSimulationFailed catch (e) {
  print('Contract simulation failed: ${e.message}');
} on SmartAccountTransactionSubmissionFailed catch (e) {
  print('Transaction submission failed: ${e.message}');
} on SmartAccountWalletNotFound {
  print('Wallet not found on-chain');
} on SmartAccountException catch (e) {
  print('Error [${e.code.code}]: ${e.message}');
}
```

## Configuration Reference

`OZSmartAccountConfig` holds all parameters. Four fields are required;
the rest have defaults. The constructor validates inputs and throws
`SmartAccountConfigurationException` on invalid values.

### Required Fields

| Field | Type | Description |
|---|---|---|
| `rpcUrl` | `String` | Soroban RPC endpoint URL (for example `https://soroban-testnet.stellar.org`). |
| `networkPassphrase` | `String` | Stellar network passphrase. Use `Network.TESTNET.networkPassphrase` for testnet or `Network.PUBLIC.networkPassphrase` for mainnet. |
| `accountWasmHash` | `String` | SHA-256 hash (64 hex characters) of the smart account contract WASM binary. Obtained after uploading the contract to the network. |
| `webauthnVerifierAddress` | `String` | Contract address (C-address, 56 characters) of the deployed WebAuthn signature verifier. Must start with `C`. |

### Optional Fields

| Field | Type | Default | Description |
|---|---|---|---|
| `deployerKeypair` | `KeyPair?` | `null` (uses default) | Keypair used for contract deployment. If neither it nor `deployerSigner` is set, derived from `SHA-256("openzeppelin-smart-account-kit")`, which submits only through a relayer. See [How wallet deployment works](#how-wallet-deployment-works). |
| `deployerSigner` | `OZDeployerSigner?` | `null` | Signs the deployments of your own deployer account, for example on your backend, so the app holds no secret of it. See [Keeping the deployer key on your backend](onboarding.md#keeping-the-deployer-key-on-your-backend). |
| `sessionExpiryMs` | `int` | `604800000` (7 days) | Session duration in milliseconds. Sessions enable reconnection without re-authentication. |
| `signatureExpirationLedgers` | `int` | `720` (~1 hour) | Auth entry expiration in ledgers (~5 seconds per ledger). Prevents replay attacks. Must be `>= 1`. |
| `timeoutInSeconds` | `int` | `30` | Sets each transaction's TimeBounds (`max_time = now + timeoutInSeconds`; `0` = no expiry), bounding how long a signed transaction stays valid for submission. Must be `>= 0`. |
| `relayerUrl` | `String?` | `null` | Relayer endpoint for fee-sponsored transactions. When set, users do not pay gas fees. Required for submissions with the default deployer or a `deployerSigner`. |
| `indexerUrl` | `String?` | `null` | Indexer endpoint from which a connect reads the wallet's creation transaction when this device neither approved the wallet nor added the passkey to it, and stored no creation hash. When `null`, falls back to the built-in per-network default (testnet/mainnet). Without an indexer, such wallets are refused (2006, `creationHashUnknown`). |
| `webauthnProvider` | `WebAuthnProvider?` | `null` | Platform-specific WebAuthn implementation. Required for `createWallet`, `connectWallet(prompt: true)`, `authenticatePasskey`, and any passkey-signing flow. |
| `storage` | `OZStorageAdapter?` | `OZInMemoryStorageAdapter()` | Credential and session persistence. Use a platform-specific adapter in production. Per-platform adapters and trade-offs are documented in the [Android](webauthn-android.md#storage-adapters), [iOS](webauthn-ios.md#storage-adapters), and [web](webauthn-web.md#storage-adapters) setup pages. |
| `externalWallet` | `OZExternalWalletAdapter?` | `null` | Wallet adapter (e.g., Freighter, Lobstr) backing the adapter custody model for `OZSelectedSignerWallet` signers. The kit injects it into `kit.externalSigners`. |
| `externalEd25519Adapter` | `OZExternalEd25519SignerAdapter?` | `null` | Ed25519 adapter (hardware wallet, HSM, remote signing service) backing the adapter custody model for `OZSelectedSignerEd25519` signers. The kit injects it into `kit.externalSigners`. |
| `maxContextRuleScanId` | `int` | `50` | Upper bound on the context-rule IDs scanned when listing rules without an explicit scan limit. Must be `>= 0`. |
| `authDigestSchemes` | `Map<String, OZAuthDigestScheme>` | `{}` | Account WASM hashes (64 hex characters) mapped to the digest their `__check_auth` checks. An entry here takes precedence over the built-in table, and every accepted hash needs a scheme from one of them: see [Accepted account builds](#accepted-account-builds). |
| `acceptedWasmHashes` | `List<String>?` | `null` (`accountWasmHash` alone) | The account builds the kit connects to, as WASM hashes (64 hex characters, any case). A list must contain `accountWasmHash`. See [Accepted account builds](#accepted-account-builds). |
| `acceptedBirthWasmHashes` | `List<String>?` | `null` (`accountWasmHash` alone) | The account builds a wallet may have been created with. A connect refuses a wallet whose creation deployed another build. A list must contain `accountWasmHash`. |
| `acceptedDeployers` | `List<String>` | `[]` | Deployer accounts (G-addresses) accepted beside the configured deployer. A connect looks for a passkey's wallet at the addresses derived for each of them. |
| `acceptedPolicySets` | `List<Map<String, OZPolicyInstallParams>>` | `[]` | Constructor policy sets accepted beside `defaultPolicies`. List the earlier set when you change `defaultPolicies`, and every per-call `policies` map your app passes. |
| `horizonUrl` | `OZHorizonUrl` | `OZHorizonUrlNetworkDefault()` | The Horizon server for wallet creation transactions the RPC no longer holds: SDF's Horizon on testnet and mainnet by default, none with `OZHorizonUrlDisabled()`, or `OZHorizonUrlCustom(url)`. |

### Builder Pattern

For configuration with many optional fields, use the builder:

```dart
final config = OZSmartAccountConfig.builder(
  rpcUrl: 'https://soroban-testnet.stellar.org',
  networkPassphrase: Network.TESTNET.networkPassphrase,
  accountWasmHash: '<64-char hex WASM hash>',
  webauthnVerifierAddress: '<C-address of the WebAuthn verifier>',
)
    .sessionExpiryMs(86400000) // 1 day
    .relayerUrl('https://relayer.example.com')
    .indexerUrl('https://indexer.example.com')
    .signatureExpirationLedgers(1440) // ~2 hours
    .storage(myStorageAdapter)
    .externalWallet(myExternalWallet)
    .build();
```

### Accepted account builds

A smart account is a contract, and the WASM hash of its instance names the code it runs. The kit signs with the digest scheme of that code and trusts its `__check_auth`, so an app pins the builds it knows. A connect to an existing wallet that runs other code is refused before the kit connects, and no signer is asked for such a wallet.

`acceptedWasmHashes` lists the accepted builds as WASM hashes (64 hex characters, any case). By default it holds `accountWasmHash` alone, the build the kit deploys. To connect to wallets of more builds, list every hash, `accountWasmHash` included. A wallet created with another build also needs that hash in `acceptedBirthWasmHashes`; otherwise a connect refuses it with `SmartAccountWalletProvenanceUnverified` (2006, `birthBuildNotAccepted`):

```dart
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

// Deploys stellar-accounts 0.8.0 wallets and connects to existing
// stellar-accounts 0.7.3 wallets, which were also created with 0.7.3.
final config = OZSmartAccountConfig(
  rpcUrl: 'https://soroban-testnet.stellar.org',
  networkPassphrase: Network.TESTNET.networkPassphrase,
  accountWasmHash:
      'c514d35ea67eaea9bfc1fb3327854c0c06111bc1ddebd4fe217c504c1004b9e1',
  webauthnVerifierAddress:
      'CB26VN37RCVNTHJZDEPK6IRO2MMTS3Z2IEO5JD5BINY2OOJ5KKJG7NKY',
  acceptedWasmHashes: const <String>[
    'c514d35ea67eaea9bfc1fb3327854c0c06111bc1ddebd4fe217c504c1004b9e1',
    '203e2970d9fed24fb5fca2e0aeebb3c1e4648b76dd6601567178e6474c9fec6f',
  ],
  acceptedBirthWasmHashes: const <String>[
    'c514d35ea67eaea9bfc1fb3327854c0c06111bc1ddebd4fe217c504c1004b9e1',
    '203e2970d9fed24fb5fca2e0aeebb3c1e4648b76dd6601567178e6474c9fec6f',
  ],
);
```

Every accepted hash needs a digest scheme, `accountWasmHash` included. The built-in table holds three builds:

| Build | WASM hash | Digest scheme |
|---|---|---|
| stellar-contracts 1e513890 | `1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a` | `OZAuthDigestScheme.legacyConcat` |
| stellar-accounts 0.7.3 | `203e2970d9fed24fb5fca2e0aeebb3c1e4648b76dd6601567178e6474c9fec6f` | `OZAuthDigestScheme.legacyConcat` |
| stellar-accounts 0.8.0 | `c514d35ea67eaea9bfc1fb3327854c0c06111bc1ddebd4fe217c504c1004b9e1` | `OZAuthDigestScheme.preimageV1` |

Map an own build in `authDigestSchemes` to the scheme its `__check_auth` checks. With a wrong scheme the signers sign, and then the contract rejects the authorization. No hash signs with a default scheme: the config throws `SmartAccountInvalidConfig` at construction for an accepted hash without one.

A refused wallet throws `SmartAccountWalletCodeNotAccepted` (code 2005). Do not retry it: show the user that the wallet runs code the app does not know. If you upgraded the wallets on purpose, add the hash from `actualWasmHash` to `acceptedWasmHashes`, and map an own build in `authDigestSchemes`. A connect with the passkey prompt needs a kit whose config also sets `webauthnProvider`. With such a kit, the connect handles the error like this:

```dart
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

Future<void> connect(OZSmartAccountKit kit) async {
  try {
    await kit.walletOperations.connectWallet(
      options: const OZConnectWalletOptions(prompt: true),
    );
  } on SmartAccountWalletCodeNotAccepted catch (e) {
    // A retry meets the same code, so tell the user.
    print('Wallet ${e.contractId} runs ${e.actualWasmHash ?? 'no WASM code'}, '
        'which this app does not accept.');
  }
}
```

## Testnet contract addresses

The SDK needs two values that depend on the network: a WASM hash
(`accountWasmHash`) for the uploaded smart account binary, and a verifier
contract address (`webauthnVerifierAddress`). Both can change when
contracts are upgraded, testnet is reset, or their TTL expires.

Current testnet values are in `demo_config.dart` in the [demo app](https://github.com/Soneso/flutter-oz-smartaccount-demo):

```
lib/config/demo_config.dart
```

### Uploading your own WASM

If the testnet hash has expired or you need a custom contract, clone the
[OpenZeppelin stellar-contracts](https://github.com/OpenZeppelin/stellar-contracts)
repository and build/upload:

```bash
# Build the smart-account WASM
stellar contract build --package multisig-account-example

# Upload to testnet and capture the returned hash
stellar contract upload \
  --network testnet \
  --source <deployer-secret> \
  --wasm target/wasm32v1-none/release/multisig_account_example.wasm
```

The command prints a hex string. Use it as `accountWasmHash` in your `OZSmartAccountConfig`. Unless the hash is in the built-in table, map it in `authDigestSchemes` to the digest scheme its build checks: see [Accepted account builds](#accepted-account-builds).

## How wallet deployment works

`createWallet` builds a deployment of a Soroban smart-account contract.
With `autoSubmit: true` the SDK submits it; otherwise your app submits it,
or calls `deployPendingCredential` ([Retrying Failed Deployments](#retrying-failed-deployments)).
The deployer fixes the wallet address and authorizes its creation, and has
no privileges over the contract afterward
([Developer Onboarding](onboarding.md#deployer)). Contents, routes and fees:
[`createWallet`](api-reference.md#createwallet).

## Deterministic address derivation

Contract address derivation is deterministic: given the same deployer
keypair, credential ID, and network passphrase, the SDK always produces
the same contract address. This is a correctness property, not a special
feature -- it follows from how Soroban computes contract addresses.

### Default deployer

With the default deployer ([Developer Onboarding](onboarding.md#deployer)),
submitting a deployment or a wallet transaction needs a relayer
([routes](api-reference.md#ozsubmissionmethod)): its seed is public, so it
never sources or pays a transaction.

```dart
final deployer = await OZSmartAccountConfig.createDefaultDeployer();
```

### Custom deployers

Production wallet applications will typically use a custom deployer for
attribution and traceability. The deployer authorizes every wallet
creation, so its public key is visible on-chain: a custom deployer
gives the wallet provider identity and allows distinguishing deployments
by different providers.

Set `deployerKeypair` in the config to use your own deployer:

```dart
final config = OZSmartAccountConfig(
  // ...required fields...
  deployerKeypair: myFundedKeypair,
);
```

To keep the deployer's secret key on your backend, use `deployerSigner`
([Keeping the deployer key on your backend](onboarding.md#keeping-the-deployer-key-on-your-backend)).

When using a custom deployer, address derivation still works the same
way: the same deployer + credential ID always produces the same contract
address. A connect derives a passkey's addresses for the configured
deployer and for `acceptedDeployers`. List in `acceptedDeployers` every
earlier deployer your app created wallets with.

### Deterministic Contract Addresses

Given the same credential ID and deployer,
`SmartAccountUtils.deriveContractAddress(...)` computes the same
C-address. This enables:

- Finding a passkey's wallet: a contract at a derived address is an
  unverified candidate, which `connectWallet` verifies by its creation
  and context rule
- Consistent address display across applications
- Correctness verification (same inputs produce the same outputs
  regardless of SDK implementation)

### Signer format compatibility

`OZDelegatedSigner` and `OZExternalSigner` encode to the standard SCVal
shape expected by the on-chain contract. The
`OZExternalSigner.webAuthn` factory packs the 65-byte SEC1 uncompressed
public key with the raw credential ID into the `keyData` field; the
`OZExternalSigner.ed25519` factory packs the 32-byte Ed25519 public key
alone. Signers added by any compatible smart-account SDK are recognised
on-chain.

## Contract limits

The OpenZeppelin smart-account contract enforces these limits:

| Limit | Value |
|---|---|
| Maximum signers per context rule | 15 |
| Maximum policies per context rule | 5 |

These limits are defined in `OZConstants` and validated client-side
before submitting transactions.

## Sub-pages

| Guide | Description |
|---|---|
| [Onboarding Guide](onboarding.md) | Smart account concepts, passkeys, on-chain contract interface, end-to-end lifecycle |
| [WebAuthn Setup: Android](webauthn-android.md) | Android Credential Manager integration, Digital Asset Links setup |
| [WebAuthn Setup: iOS](webauthn-ios.md) | iOS AuthenticationServices integration, apple-app-site-association setup |
| [WebAuthn Setup: Web](webauthn-web.md) | Browser WebAuthn API, localhost development setup |
| [API Reference](api-reference.md) | Full API reference for all public classes and methods |

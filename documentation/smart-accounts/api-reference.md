# Smart accounts API reference

This page lists the public smart-account types of the Flutter SDK with their members, parameters, return values, and errors. Read it to look up a call. The [guide](guide.md) shows the tasks end to end, the [concepts guide](onboarding.md) explains the terms, [Before mainnet](trust-and-deployment.md) covers the settings for production, and the platform pages cover the passkey setup ([Android](webauthn-android.md), [iOS](webauthn-ios.md), [web](webauthn-web.md)). [Support another smart-account contract](#support-another-smart-account-contract) names the types that an implementation for another contract builds on.

Every type comes from the package barrel. The optional `cancelToken` parameters take a Dio `CancelToken`:

```dart
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';
import 'package:dio/dio.dart' as dio;
```

## Contents

- [Conventions](#conventions)
- [OZSmartAccountKit](#ozsmartaccountkit)
- [OZSmartAccountConfig](#ozsmartaccountconfig)
- [Network values](#network-values)
- [Wallet operations](#wallet-operations)
- [Transaction operations](#transaction-operations)
- [Credential management](#credential-management)
- [Signer management](#signer-management)
- [Context rule management](#context-rule-management)
- [Policy management](#policy-management)
- [Multi-signer operations](#multi-signer-operations)
- [External signer management](#external-signer-management)
- [Events](#events)
- [Errors](#errors)
- [Constants](#constants)
- [WebAuthn providers](#webauthn-providers)
- [Storage and wallet adapters](#storage-and-wallet-adapters)
- [Indexer client](#indexer-client)
- [Relayer client](#relayer-client)
- [Auth helpers](#auth-helpers)
- [Builders](#builders)
- [Utilities](#utilities)
- [Signer and signature types](#signer-and-signature-types)
- [Support another smart-account contract](#support-another-smart-account-contract)

## Conventions

These rules hold for every method that takes the parameter or shows the behavior. The method entries do not repeat them.

### Signer selection

The signer, context rule, and policy managers take `List<OZSelectedSigner> selectedSigners`, default empty. The methods of `OZMultiSignerManager` require a list.

| `selectedSigners` | Who signs | Requirements |
|---|---|---|
| Empty | The connected passkey alone. `transfer`, `contractCall`, `adminContractCall`, `executeAndSubmit`, and `submit` always sign this way. | A wallet connected with a passkey. A connection from `connectToContract` throws `SmartAccountInvalidInput` (7003). Without a `webauthnProvider`, signing throws `SmartAccountInvalidInput` for the field `webauthnProvider`. |
| Not empty | Exactly the listed signers, through the pipeline of [`submitWithMultipleSigners`](#submitwithmultiplesigners). The connected passkey signs only when the list holds it. | Every signer has a signing source, as [OZSelectedSigner](#ozselectedsigner) describes. A wallet or Ed25519 signer without a signing source, or a passkey signer without `keyData`, throws `SmartAccountInvalidInput` before any request; a passkey signer without `webauthnProvider` throws it after the simulation, before any prompt. |

The single-passkey path signs only authorization entries of the connected smart account: an entry with address credentials of another address throws `SmartAccountInvalidInput`. Both paths throw `SmartAccountTransactionSigningFailed` (5002) for an entry with `ADDRESS_WITH_DELEGATES` credentials.

### Submission method

`OZSubmissionMethod? forceMethod` sets the route of one call. With `null`, the default, the kit uses the relayer when `kit.relayerClient` is set and the RPC otherwise. `OZSubmissionMethod.relayer` without `relayerUrl` throws `SmartAccountTransactionSubmissionFailed` (5003).

```dart
enum OZSubmissionMethod { relayer, rpc }
```

| Route | What the kit sends | Who sources and pays |
|---|---|---|
| Relayer, no source-account entry | The host function and the signed authorization entries, through [`send`](#send) | The relayer |
| Relayer, an entry with source-account credentials | The transaction signed by the deployer, through [`sendXdr`](#sendxdr) | The deployer is the source; the relayer pays |
| RPC | The transaction signed by the deployer | The deployer |

The shared default deployer, a `deployerSigner` deployer, and a `deployerKeypair` without its secret never source a transaction. A call that needs one of them as source throws `SmartAccountTransactionSubmissionFailed` (5003) after its input checks and before any signer is asked; for `sendXdr`, after the first simulation. `forceMethod: OZSubmissionMethod.relayer` without a configured relayer counts as the RPC route here. A `deployerKeypair` whose account does not exist throws 5003: for a deployment before the simulation, for a wallet transaction after signing. Reads and the first simulation use a placeholder source account and need no deployer account. [Submit transactions on mainnet](trust-and-deployment.md#submit-transactions-on-mainnet) explains the choice.

### Transaction results

Methods that submit a wallet transaction return `OZTransactionResult` or throw:

| Outcome | Result |
|---|---|
| The transaction succeeds on chain | `success: true`, `hash`, `ledger` |
| The transaction fails on chain | `success: false`, `hash`, `ledger`, `error` with the result XDR |
| The relayer reports a failure | `success: false`, `error`, and the hash when known |
| The RPC answers `ERROR` or `TRY_AGAIN_LATER` | `success: false`, `error`, and the hash the RPC returned, else the hash of the sent transaction |
| No confirmation after 30 polls, 3 seconds apart | `success: false`, `hash`, `error` |
| The RPC send fails, the send answer carries no hash, or every polling request fails | Throws `SmartAccountTransactionSubmissionFailed` (5003) |

### Context rule resolution

Every signature names the context rules it uses ([Context rules](onboarding.md#context-rules)). Methods that sign take `OZResolveContextRuleIds? resolveContextRuleIds` to supply the rule IDs yourself:

```dart
typedef OZResolveContextRuleIds = Future<List<int>> Function(
  XdrSorobanAuthorizationEntry entry,
  int index,
);
```

The kit calls the callback once for each authorization entry of the connected smart account, with the entry and its index in the simulated list. The returned IDs replace the automatic resolution for that entry. A rule ID of an expired rule fails in the contract with 3002 `UnvalidatedContext`.

Automatic resolution reads the rules with an ID below `maxContextRuleScanId` and leaves out every rule whose `validUntil` lies before the latest ledger. For each invocation context of the entry, it keeps the rules of that context type and the Default rules. For a deployment from an executable reference whose tag is not valid UTF-8, it keeps only the Default rules. When one rule remains, it takes that rule. Among several, three steps compare each rule with the signers that sign, the connected passkey or the `selectedSigners`:

1. A rule whose signers are exactly the signers that sign.
2. A rule without policies whose signers all sign.
3. When step 2 finds no rule and at least one signer signs: the rule with policies whose signers include every signer that signs. Its policies decide on chain.

The first step that leaves exactly one rule decides. Steps 1 and 2 prefer a rule for the specific context over a Default rule that qualifies in the same step.

Resolution throws `SmartAccountInvalidInput` before the submission, naming the context in the form of [`OZContextRuleType.toString`](#ozcontextruletype), with the owner and the tag bytes in hex for a tag that is not valid UTF-8:

- No rule for the context remains. Add an unexpired rule for the context or a Default rule, raise `maxContextRuleScanId` when the rule's ID lies above it, or pass the ID through the callback. The message lists the rules left out as expired.
- Several rules remain and no step decides. Pass the rule IDs through the callback. The message lists the matching rules.

This callback pins rule 0 for every entry:

```dart
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

Future<OZTransactionResult> pay(OZSmartAccountKit kit, String token) {
  return kit.transactionOperations.transfer(
    tokenContract: token,
    recipient: 'GA7QYNF7SOWQ3GLR2BGMZEHXAVIRZA4KVWLTJJFC7MGXUA74P7UJVSGZ',
    amount: '10',
    resolveContextRuleIds: (entry, index) async => <int>[0],
  );
}
```

### Wallet changes

A wallet change is a call of one of these functions on the connected smart account. It counts at any depth of an authorization entry of that account: `execute`, `upgrade`, `add_signer`, `remove_signer`, `batch_add_signer`, `add_policy`, `remove_policy`, `add_context_rule`, `remove_context_rule`, `update_context_rule_name`, and `update_context_rule_valid_until`. The kit checks the entries after the simulation and before it asks any signer:

| Path | Methods | A wallet change |
|---|---|---|
| Generic | `transfer`, `contractCall`, `submit`, `fundWallet`, `multiSignerTransfer`, `multiSignerContractCall`, `submitWithMultipleSigners` | Refused with `SmartAccountInvalidInput` (7003), also when the target contract makes the call. |
| Admin | The methods of the signer, context rule, and policy managers; `executeAndSubmit`, `multiSignerExecuteAndSubmit`, `adminContractCall`, `multiSignerAdminContractCall` | Signed when it is the only wallet change of the entry, at the root, and the root equals the submitted call. Otherwise `SmartAccountInvalidInput`. An entry without a wallet change passes. |

On the admin path the kit also checks:

- An `upgrade` root: the first argument is a 32-byte WASM hash listed in `acceptedWasmHashes`, the second is the smart account itself. Otherwise `SmartAccountInvalidInput`. [Upgrade a wallet](trust-and-deployment.md#upgrade-a-wallet) shows the call.
- The signers that `add_signer`, `batch_add_signer`, or `add_context_rule` adds: a Delegated signer that [`addDelegated`](#adddelegated) refuses, and a muxed contract address (`W...`) as a Delegated address or External verifier, throw `SmartAccountInvalidInput` or `SmartAccountInvalidAddress` (7001).

[`OZExternalSignerManager.signAuthEntry`](#signauthentry), [`signEd25519AuthDigest`](#signed25519authdigest), and the attach helpers of [`OZSmartAccountAuth`](#ozsmartaccountauth) make no wallet-change check.

### Account code check

Before the kit asks a signer for an authorization entry of the smart account, it reads the account's instance once. Code that `acceptedWasmHashes` does not list throws `SmartAccountWalletCodeNotAccepted` (2005), and a missing instance throws `SmartAccountTransactionSigningFailed`. [Accepted account builds](trust-and-deployment.md#accepted-account-builds) explains the lists.

### Cancellation

The methods of `OZWalletOperations` and the `OZTransactionOperations` methods with a `cancelToken` parameter end with `SmartAccountTransactionSubmissionFailed` (5003) when the app cancels the token before the call returns. The error replaces the result or any other `Exception`; its `cause` holds the token's `DioException`, and `cancelToken.isCancelled` tells it apart from a failed submission. Dart `Error`s pass through, except one thrown by the passkey provider, which the kit turns into a WebAuthn exception first.

After the cancellation, the call starts no passkey prompt. A connection change or credential write that directly follows a storage read or write in progress at the cancellation can still start. Work already started may finish, and a submitted transaction stays submitted. A registration that completed during the cancellation is saved as a pending credential.

The indexer and relayer clients report a canceled request in their own way: see [Indexer client](#indexer-client) and [Relayer client](#relayer-client).

### Deployment outcomes

`createWallet` and `deployPendingCredential` with `autoSubmit: true` send the deployment and poll for it. The outcome decides the result, the stored credential, and the connection:

| Outcome | Call | Stored credential | Kit connection |
|---|---|---|---|
| The network confirms a successful transaction that contains this wallet creation exactly once, under the returned hash or the hash of its inner transaction | Returns | `deployed` with `birthWasmHash`: this device approved the wallet | Connected to the new wallet, `OZSmartAccountEventWalletConnected` emitted, session saved; after a failed save, its error in `sessionSaveError` |
| The network confirms the creation, and the credential cannot be read again or saved | Throws `SmartAccountCredentialNotFound` (3001), `SmartAccountStorageReadFailed` (8001), or `SmartAccountStorageWriteFailed` (8002) | As before the confirmation | Unchanged |
| The confirmed transaction is unavailable, has another hash, or does not contain the creation exactly once | Throws `SmartAccountTransactionSubmissionFailed` (5003) | `pending` with the hash | Unchanged |
| No confirmation after 10 polls, 2 seconds apart | Throws `SmartAccountTransactionTimeout` (5004) | `pending` with the hash | Unchanged |
| The relayer or the RPC refuses the deployment, or it fails on chain | Throws 5003 | `failed`, unless the address already holds a contract | Unchanged |
| Building or signing the deployment fails, also with `autoSubmit: false` | Throws the error | `failed`, unless the address already holds a contract | Unchanged |
| The send fails in transport, or no hash comes back | Throws 5003 | `pending` with the hash of the transaction a `deployerKeypair` signed; `failed` without one | Unchanged |

On the failure rows the kit updates the credential on a best-effort basis: a failed write does not replace the error and keeps the stored entry. The exception is a record stored under its padded ID, whose unpadded copy may already be written. When the session save after the connection throws `SmartAccountStorageWriteFailed` (8002), the call still returns, funds with `autoFund`, and puts the error in `sessionSaveError`. The wallet is connected and usable in this process, but the next app start may not restore it. A canceled call keeps the credential and the connection as they are, apart from an update that had already started.

#### After a call that throws

A `SmartAccountTransactionException` or a `SmartAccountStorageException` can come after the network received the creation, so the wallet may exist or still appear. Offering the creation again then gives the user a second passkey and possibly a second wallet; funds the user holds stay in the first. To finish the open creation while your app keeps running:

1. Before `createWallet`, keep the credential IDs that `kit.credentialManager.getAllCredentials()` returns. After the call threw, the record with a new `credentialId` is this call's; that ID is `id`. This holds while your app writes no other credential during the call: it creates one wallet at a time and adds no passkey. Without a new record, the kit sent nothing; offer the creation again.
2. Call `kit.walletOperations.connectWallet(options: OZConnectWalletOptions(credentialId: id))`. The kit checks an existing wallet and connects, usually after one passkey prompt; without one, the call throws `SmartAccountWalletNotFound` without a prompt.
3. After `SmartAccountWalletNotFound`, call `deployPendingCredential(credentialId: id)` with the `policies` of the call that threw. After a `SmartAccountTransactionException`, or a `SmartAccountCredentialInvalid` for a creation the network already confirmed, repeat step 2 later.

### Common errors

The kit's own exceptions are [`SmartAccountException`](#errors)s with a numeric code. An error of the storage adapter or a request can also reach the caller unchanged. The method entries list only the errors specific to a method. Every method that signs and submits a wallet transaction can also throw:

- `SmartAccountWalletNotConnected` (2001): no wallet is connected.
- `SmartAccountWalletCodeNotAccepted` (2005): see [Account code check](#account-code-check).
- `SmartAccountCredentialInvalid` (3003), `SmartAccountCredentialNotFound` (3001), when the connected passkey signs. Its credential ID is invalid, the provider returned another credential, or the credential is not stored on this device and no rule holds an External signer with its credential ID.
- `SmartAccountInvalidAddress` (7001), `SmartAccountInvalidAmount` (7002), `SmartAccountInvalidInput` (7003): an invalid argument, a refused [wallet change](#wallet-changes), or a failed [rule resolution](#context-rule-resolution).
- `SmartAccountTransactionSimulationFailed` (5001), `SmartAccountTransactionSigningFailed` (5002), `SmartAccountTransactionSubmissionFailed` (5003).
- `WebAuthnException` (4001 to 4004): a passkey prompt failed or was dismissed.

### Data classes

The result, response, and event classes have a public constructor with one named parameter per field, so tests can build them. The data classes compare by value (`==` and `hashCode`), except `OZEntryAuthDigest`, `OZStoredCredentialUpdate`, and `OZSmartAccountAuthPayload`.

## OZSmartAccountKit

The entry point. It holds the configuration, the managers, the HTTP clients, and the connection state.

#### create

```dart
static OZSmartAccountKit create({required OZSmartAccountConfig config})
```

Creates a kit for the configuration. It sends no request and restores no session; call [`connectWallet`](#connectwallet) for that.

Throws:

- `SmartAccountInvalidConfig` (1001): `relayerUrl` or the indexer URL is blank, has no host, or uses neither `https://` nor `http://` on `localhost`, `127.0.0.1`, or `[::1]`.

### Properties

| Property | Type | Description |
|---|---|---|
| `config` | `OZSmartAccountConfig` | The configuration. |
| `events` | `OZSmartAccountEventEmitter` | The [event emitter](#events). |
| `isConnected` | `bool` | `true` while the kit is connected to a contract, with or without a passkey. |
| `isHeadless` | `bool` | `true` for a connection from `connectToContract`, which holds no passkey. |
| `credentialId` | `String?` | Base64URL credential ID of the connected passkey; `null` when not connected and for a headless connection. |
| `contractId` | `String?` | Address (`C...`) of the connected smart account; `null` when not connected. |
| `walletOperations` | `OZWalletOperations` | [Wallet operations](#wallet-operations). |
| `transactionOperations` | `OZTransactionOperations` | [Transaction operations](#transaction-operations). |
| `signerManager` | `OZSignerManager` | [Signer management](#signer-management). |
| `contextRuleManager` | `OZContextRuleManager` | [Context rule management](#context-rule-management). |
| `policyManager` | `OZPolicyManager` | [Policy management](#policy-management). |
| `credentialManager` | `OZCredentialManager` | [Credential management](#credential-management). |
| `multiSignerManager` | `OZMultiSignerManager` | [Multi-signer operations](#multi-signer-operations). |
| `externalSigners` | `OZExternalSignerManager` | [External signer management](#external-signer-management), built from `config.externalWallet` and `config.externalEd25519Adapter`. |
| `indexerClient` | `OZIndexerClient?` | [Indexer client](#indexer-client); `null` when `effectiveIndexerUrl()` returns `null`. |
| `relayerClient` | `OZRelayerClient?` | [Relayer client](#relayer-client); `null` without `relayerUrl`. |

#### requireConnected

```dart
Future<OZConnectedState> requireConnected()
```

Returns the connection as an `OZConnectedState` with `contractId`, `credentialId` (`null` for a headless connection), and `isHeadless`.

Throws:

- `SmartAccountWalletNotConnected` (2001): no wallet is connected.

#### disconnect

```dart
Future<void> disconnect()
```

Ends the connection, clears the stored session, and emits `OZSmartAccountEventWalletDisconnected` when a wallet was connected. When clearing the session throws, the kit is already disconnected and emits no event. Stored credentials stay. Safe to call without a connection.

Throws:

- The storage adapter's error when it cannot clear the session.

#### setConnectedState

```dart
Future<void> setConnectedState({
  required String credentialId,
  required String contractId,
})
Future<void> setHeadlessConnectedState({required String contractId})
```

`setConnectedState` binds the passkey `credentialId` to `contractId`; `setHeadlessConnectedState` binds `contractId` without a passkey, as `connectToContract` does. Both set the state without any check, request, session write, or event; the wallet operations call them after their checks. A wallet connected this way is unverified. Connect with [`connectWallet`](#connectwallet) or [`connectToContract`](#connecttocontract).

#### close

```dart
Future<void> close()
```

Releases the HTTP clients, removes every event listener, and clears the in-memory keys of `externalSigners`. Storage and the connection state stay; call `disconnect()` first to end a session. A second call does nothing. Do not use the kit afterward.

#### getDeployer

```dart
Future<KeyPair> getDeployer()
```

Returns the deployer keypair, as [`effectiveDeployer`](#effectivedeployer) does, and caches it.

## OZSmartAccountConfig

The kit's configuration. The constructor validates its values and throws `SmartAccountConfigurationException` for an invalid one. Four fields are required:

| Field | Type | Description |
|---|---|---|
| `rpcUrl` | `String` | Soroban RPC endpoint, for example `https://soroban-testnet.stellar.org`. |
| `networkPassphrase` | `String` | `Network.TESTNET.networkPassphrase` or `Network.PUBLIC.networkPassphrase`. |
| `accountWasmHash` | `String` | WASM hash (64 hex characters) of the smart-account contract the kit deploys. |
| `webauthnVerifierAddress` | `String` | C-address of the WebAuthn verifier contract. |

The optional fields:

| Field | Type | Default | Description |
|---|---|---|---|
| `relayerUrl` | `String?` | `null` | Relayer that submits transactions and pays their fees. Required with the default deployer and with `deployerSigner`. |
| `webauthnProvider` | `WebAuthnProvider?` | `null` | The platform's passkey provider. Required for `createWallet`, a connect that prompts, and every passkey signature. |
| `storage` | `OZStorageAdapter` | `OZInMemoryStorageAdapter()` | Stores credentials and the session. The platform pages describe the adapters. |
| `deployerKeypair` | `KeyPair?` | `null` | Your own deployer, with its secret. It pays deployments and wallet transactions sent through the RPC. See [Own deployer](trust-and-deployment.md#own-deployer). |
| `deployerSigner` | `OZDeployerSigner?` | `null` | Your own deployer, signed on your backend. Not together with `deployerKeypair`. See [Keep the deployer key on your backend](trust-and-deployment.md#keep-the-deployer-key-on-your-backend). |
| `indexerUrl` | `String?` | `null` | Indexer that finds a wallet's creation transaction. `null` uses the default indexer of testnet and mainnet. |
| `horizonUrl` | `OZHorizonUrl` | `OZHorizonUrlNetworkDefault()` | Horizon server that serves creation transactions beyond the RPC's history: SDF's Horizon on testnet and mainnet, `OZHorizonUrlCustom(url)`, or none with `OZHorizonUrlDisabled()`. |
| `sessionExpiryMs` | `int` | `604800000` (7 days) | How long a `connectWallet()` without `credentialId` can restore the stored session, counted from the connect or restore that stored it. |
| `signatureExpirationLedgers` | `int` | `720` (about 1 hour) | How many ledgers an authorization signed by a wallet signer stays valid: at least 1, and at most the network's `maxEntryTTL`, which the network applies when the kit sends the transaction. |
| `timeoutInSeconds` | `int` | `30` | How long a built transaction stays valid for submission. `0` means no time limit. |
| `defaultPolicies` | `Map<String, OZPolicyInstallParams>` | `{}` | Policies installed on rule 0 of a new wallet when `createWallet` or `deployPendingCredential` gets no `policies`, keyed by policy C-address. See [Policies](onboarding.md#policies). |
| `acceptedPolicySets` | `List<Map<String, OZPolicyInstallParams>>` | `[]` | Further policy sets that wallets may have been created with. See [Deployers, verifier, and policy sets](trust-and-deployment.md#deployers-verifier-and-policy-sets). |
| `acceptedWasmHashes` | `List<String>?` | `[accountWasmHash]` | Account builds the kit connects to. See [Accepted account builds](trust-and-deployment.md#accepted-account-builds). |
| `acceptedBirthWasmHashes` | `List<String>?` | `[accountWasmHash]` | Account builds that wallets may have been created with. |
| `authDigestSchemes` | `Map<String, OZAuthDigestScheme>` | `{}` | Digest scheme of each account build outside the built-in table. |
| `acceptedDeployers` | `List<String>` | `[]` | Earlier deployers (G-addresses) whose wallets the kit accepts. |
| `externalWallet` | `OZExternalWalletAdapter?` | `null` | Wallet app that signs for Stellar-account signers. |
| `externalEd25519Adapter` | `OZExternalEd25519SignerAdapter?` | `null` | Signing service or hardware wallet for Ed25519 signers. |
| `maxContextRuleScanId` | `int` | `50` | The kit reads context rules with an ID below this value. Raise it when a wallet has added and removed many rules. |
| `useUpgradedAuth` | `bool` | `true` | `false` for a relayer that cannot read protocol 27 authorization entries. See [Relayer compatibility flags](trust-and-deployment.md#relayer-compatibility-flags). |
| `useUpgradedAuthForWalletSigners` | `bool` | `true` | `false` for wallet software that cannot sign protocol 27 address-bound entries. |
| `sorobanServer` | `SorobanServer?` | `null` | A preconfigured RPC client, for example with a proxy. `null` creates one from `rpcUrl`. |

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

Every parameter is a field of the same name and type, with three differences. `storage` is a non-nullable `OZStorageAdapter`, an `OZInMemoryStorageAdapter` when omitted. `acceptedWasmHashes` and `acceptedBirthWasmHashes` are getters that return the applied list in lowercase and without duplicates, or `[accountWasmHash]` when the parameter is `null`.

Throws:

- `SmartAccountMissingConfig` (1002): `rpcUrl`, `networkPassphrase`, or `accountWasmHash` is blank.
- `SmartAccountInvalidConfig` (1001):
  - `accountWasmHash` is not 64 hex characters, or `webauthnVerifierAddress` is not a `C...` address.
  - `signatureExpirationLedgers` is below 1, `timeoutInSeconds` below 0, or `maxContextRuleScanId` below 0.
  - `deployerSigner` is set together with `deployerKeypair`, or its `address` is not a `G...` address.
  - An `authDigestSchemes` key is not 64 hex characters, or two keys that differ only in case map to different schemes.
  - `acceptedWasmHashes` or `acceptedBirthWasmHashes` is empty, holds an entry that is not 64 hex characters, or lacks `accountWasmHash`.
  - An `acceptedWasmHashes` entry, `accountWasmHash` included, has no digest scheme in `authDigestSchemes` or the [built-in table](trust-and-deployment.md#accepted-account-builds).
  - An `acceptedDeployers` entry is not a `G...` address.
  - `defaultPolicies` or an `acceptedPolicySets` entry holds more than 5 policies, a key that is not a `C...` address, or typed parameters that cannot be encoded; an `OZRawPolicyParams` value is not checked.
  - An `OZHorizonUrlCustom` URL has no host or uses neither `https://` nor `http://` on `localhost`, `127.0.0.1`, or `[::1]`.

#### builder

```dart
static OZSmartAccountConfigBuilder builder({
  required String rpcUrl,
  required String networkPassphrase,
  required String accountWasmHash,
  required String webauthnVerifierAddress,
})
```

Returns a builder with the four required fields. It has one chainable setter per optional field, named like the field and taking its type (`storage` takes a non-nullable `OZStorageAdapter`). `build()` returns the configuration and throws as the constructor does. The constructor `OZSmartAccountConfigBuilder` takes the same four parameters.

For a configuration with many optional fields:

```dart
OZSmartAccountConfig buildConfig(OZStorageAdapter storage) {
  return OZSmartAccountConfig.builder(
        rpcUrl: 'https://soroban-testnet.stellar.org',
        networkPassphrase: Network.TESTNET.networkPassphrase,
        accountWasmHash:
            'c514d35ea67eaea9bfc1fb3327854c0c06111bc1ddebd4fe217c504c1004b9e1',
        webauthnVerifierAddress:
            'CB26VN37RCVNTHJZDEPK6IRO2MMTS3Z2IEO5JD5BINY2OOJ5KKJG7NKY',
      )
      .sessionExpiryMs(86400000) // 1 day
      .relayerUrl('https://relayer.example.com')
      .signatureExpirationLedgers(1440) // about 2 hours
      .storage(storage)
      .build();
}
```

#### createDefaultDeployer

```dart
static Future<KeyPair> createDefaultDeployer()
```

Returns the shared default deployer, derived from `SHA-256("openzeppelin-smart-account-kit")`. Anyone can derive its secret, so it signs only the authorization of a wallet creation and never sources a transaction.

#### effectiveDeployer

```dart
Future<KeyPair> effectiveDeployer()
```

Returns `deployerKeypair`; else a keypair of `deployerSigner.address` without a secret; else the shared default deployer.

#### effectiveIndexerUrl

```dart
String? effectiveIndexerUrl()
```

Returns `indexerUrl`; else the [default indexer URL](#indexer-client) of the network; else `null`.

#### effectiveHorizonUrl

```dart
String? effectiveHorizonUrl()
```

Returns the Horizon URL that `horizonUrl` selects for the network, or `null` when it selects none.

#### copyWith

```dart
OZSmartAccountConfig copyWith({...})
```

Returns a copy with the given fields replaced; the copy is validated as the constructor validates. A `null` argument keeps the field. To clear a nullable field, pass `null` with its flag: `setDeployerKeypair`, `setDeployerSigner`, `setRelayerUrl`, `setIndexerUrl`, `setWebauthnProvider`, `setExternalWallet`, `setExternalEd25519Adapter`, or `setSorobanServer`. A copy keeps an explicit `acceptedWasmHashes` list; a copy of a configuration without one accepts its new `accountWasmHash`.

### OZHorizonUrl

```dart
sealed class OZHorizonUrl
final class OZHorizonUrlNetworkDefault extends OZHorizonUrl  // const OZHorizonUrlNetworkDefault()
final class OZHorizonUrlDisabled extends OZHorizonUrl        // const OZHorizonUrlDisabled()
final class OZHorizonUrlCustom extends OZHorizonUrl          // const OZHorizonUrlCustom(String url)
```

The Horizon server from which a connect reads a wallet's creation transaction when the RPC does not hold it ([Device approval](guide.md#device-approval)). `OZHorizonUrlNetworkDefault` selects SDF's Horizon on testnet and mainnet and none elsewhere, `OZHorizonUrlDisabled` selects none, and `OZHorizonUrlCustom` names a server.

### OZDeployerSigner

```dart
abstract class OZDeployerSigner {
  const OZDeployerSigner();
  String get address;
  Future<String> signAuthEntry(String entryXdr);
}
```

Signs the wallet deployments of your own deployer account `address` (`G...`), so that its secret stays on your backend. The kit passes the deployer's authorization entry of the creation as base64 `SorobanAuthorizationEntry` XDR, complete except for the signature, and deploys the entry the method returns as it is. If the signer throws or does not return a valid entry, the call throws `SmartAccountTransactionSigningFailed` (5002). `deployPendingCredential` tries the deployment again, also after the network refused the signatures. A call canceled through its `cancelToken`, or by a Dio cancellation the signer throws, throws `SmartAccountTransactionSubmissionFailed` (5003) with "Operation cancelled". Deployments and wallet transactions with a `deployerSigner` need a relayer. [Keep the deployer key on your backend](trust-and-deployment.md#keep-the-deployer-key-on-your-backend) shows the check a signing backend runs.

## Network values

Every wallet is an instance of an uploaded smart-account contract, named by its WASM hash. Passkey signatures are checked by a WebAuthn verifier contract. These values and the policy contracts depend on the network.

### Testnet

The demo app runs on testnet with these values. The kit has no defaults for them, so your app sets each one:

| Value | Testnet |
|---|---|
| `accountWasmHash` (stellar-accounts 0.8.0) | `c514d35ea67eaea9bfc1fb3327854c0c06111bc1ddebd4fe217c504c1004b9e1` |
| `webauthnVerifierAddress` | `CB26VN37RCVNTHJZDEPK6IRO2MMTS3Z2IEO5JD5BINY2OOJ5KKJG7NKY` |
| `rpcUrl` | `https://soroban-testnet.stellar.org` |
| `networkPassphrase` | `Network.TESTNET.networkPassphrase` |
| `relayerUrl`, our testnet proxy in front of OpenZeppelin's relayer | `https://smart-account-relayer-proxy-next.soneso.workers.dev` |
| Ed25519 verifier, for Ed25519 signers | `CAW2Z46INPO5VIJEILMYSSEOLBVJIIII5GOE3TN5EUURSRM2FJCF7AJ6` |
| Native XLM token contract | `Asset.NATIVE.contractId(Network.TESTNET)` |
| Simple threshold policy | `CAZ2WFUDXGX265LOEARFEOYYUL6F4BYWXZLGUAWZNJY3MRFPNLSZVS4S` |
| Weighted threshold policy | `CDBYLFLUNPAYGE3AHZSMB4TFWECFCCHX6CJFMFO6HRPKK2W5PFU2LCKE` |
| Spending limit policy | `CC3CEYQAP6NPNFIYSWL5MVZRCPJZGWX4XO7WDEJOUVGO2FZX5OONYPA5` |

### Mainnet

The mainnet account code, verifiers, and policies come from the deployment records of the reference smart-account-kit: [stellar-accounts 0.8](https://github.com/stellar/smart-account-kit/blob/main/docs/deployments-stellar-accounts-0.8-2026-10-25.md) for the account code and the policies, and [Protocol 27](https://github.com/stellar/smart-account-kit/blob/main/docs/deployments-protocol-27-2026-07-09.md) for the verifiers.

| Value | Mainnet |
|---|---|
| `accountWasmHash` (stellar-accounts 0.8.0) | `c514d35ea67eaea9bfc1fb3327854c0c06111bc1ddebd4fe217c504c1004b9e1` |
| `webauthnVerifierAddress` | `CB7HENHJ7NF34I5FFXQK7D5I3WWQRGB5O5XO77D3NXMT7LM7LOKRQ5YR` |
| `rpcUrl` | the mainnet URL of your RPC provider |
| `networkPassphrase` | `Network.PUBLIC.networkPassphrase` |
| `relayerUrl` | your app sets it; see [Submit transactions on mainnet](trust-and-deployment.md#submit-transactions-on-mainnet) |
| Ed25519 verifier, for Ed25519 signers | `CBOOZV2BK5OETGL4Q4KGEBESPRLJFN7DOFWDT7OZGLD7EQEZUVOWUEMC` |
| Native XLM token contract | `Asset.NATIVE.contractId(Network.PUBLIC)` |
| Simple threshold policy | `CA5YFFXY2ZKR3676EYNKEH6T7QEMWVGGPV7J2POZ27FNHCQGFKD6AIEN` |
| Weighted threshold policy | `CD4U2LCISSOJ4JL3OKQDD7F732D67BG3CGHIOSTPWKUNLCYKE4G4MFOT` |
| Spending limit policy | `CDB2CVES2QMAL73US4EEAM43B4V3MBEP4K6I2UM7XZ25O4GGQE5CY3UG` |

## Wallet operations

`kit.walletOperations` creates, deploys, and connects wallets. Every method takes a `cancelToken` ([Cancellation](#cancellation)).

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
})
```

Registers a new passkey, derives the wallet address from it and the deployer, stores a `pending` credential, emits `OZSmartAccountEventCredentialCreated`, and builds the deployment.

- `userName`: name shown in the passkey prompt and stored as the credential's nickname.
- `autoSubmit`: `true` sends the deployment and connects to the new wallet ([Deployment outcomes](#deployment-outcomes)). With `false`, the result carries the unsent deployment and the kit keeps its connection. After you submit it and the network confirms it, connect with `OZConnectWalletOptions(credentialId: result.credentialId)`.
- `autoFund`: with `autoSubmit`, funds the new wallet through Friendbot, as [`fundWallet`](#fundwallet) does. The kit first waits up to `OZConstants.rpcVisibilityTimeoutSeconds` for the RPC to return the wallet. The outcome goes into `fundResult`; a failed funding keeps the wallet connected.
- `nativeTokenContract`: the native XLM token contract (`C...`); required with `autoFund`.
- `policies`: policies installed on rule 0 of the new wallet, keyed by policy address (`C...`). `null` uses `config.defaultPolicies`. A map must equal `defaultPolicies` or an entry of `acceptedPolicySets`, because a connect checks the wallet's creation against them. Rule 0 is a Default rule with one signer, so a simple threshold above 1 and a spending limit do not install there. A weighted threshold installs when the weights in its map add up to at least the threshold, whichever signers they name. The creating passkey then authorizes alone only when its own weight reaches the threshold.

Returns an [`OZCreateWalletResult`](#ozcreatewalletresult).

Throws:

- `WebAuthnNotSupported` (4003): no `webauthnProvider`.
- `SmartAccountInvalidInput` (7003), before the prompt: `autoFund` without `nativeTokenContract`; `policies` with more than 5 entries, invalid parameters, or neither `defaultPolicies` nor an entry of `acceptedPolicySets`.
- `SmartAccountInvalidAddress` (7001), before the prompt: a policy key is not a `C...` address.
- `SmartAccountTransactionSubmissionFailed` (5003), before the prompt: `deployerKeypair` holds no secret; or `autoSubmit` with the shared default deployer or a `deployerSigner` and no relayer route.
- The provider's `WebAuthnException`, such as `WebAuthnCancelled` (4004); other registration failures as `WebAuthnRegistrationFailed` (4001).
- `SmartAccountInvalidInput`: the registered public key is no P-256 point.
- `SmartAccountCredentialAlreadyExists` (3002): a credential with this ID is stored.
- `SmartAccountStorageWriteFailed` (8002): the credential cannot be saved.
- The errors of [Deployment outcomes](#deployment-outcomes).
- `SmartAccountWalletCodeNotAccepted` (2005), with `autoFund`: the new wallet runs code outside `acceptedWasmHashes`. The kit disconnects from it and tries to remove its session.

#### connectWallet

```dart
Future<OZConnectWalletResult?> connectWallet({
  OZConnectWalletOptions options = const OZConnectWalletOptions(),
  dio.CancelToken? cancelToken,
})
```

Connects to a wallet of a passkey. [What a connect checks](guide.md#what-a-connect-checks) describes the checks: the code, the creation, the passkey's context rule, and the passkey's signature.

| `OZConnectWalletOptions` | Behavior |
|---|---|
| Default | Restores the stored session. Returns `null` when none restores. |
| `prompt: true` | Restores the stored session; when none restores, prompts for a passkey. |
| `fresh: true` | Skips the session and prompts for a passkey. |
| `credentialId` | Connects this passkey. It prompts unless this device approved the passkey's wallet or added the passkey to it; with `fresh: true` it always prompts. |
| `credentialId` and `contractId` | Connects this passkey to the named contract, which must be an address derived from the passkey or the wallet of its stored credential. |

The wallet is the named contract, else the wallet of the passkey's stored credential, else the one address derived from the passkey for the configured deployer or an `acceptedDeployers` entry that holds a contract. Several such addresses return `OZConnectWalletAmbiguous` without connecting.

A session restore connects only when this device approved the session's wallet or added the session's passkey to it. A session with neither approval stays stored, even when it has expired, and the restore makes no network request. Otherwise it ends a session that expired, and one whose wallet is gone or refused with 2005, 2006, or 2007. Ending a session clears it; either way the restore ends a connection made with it. The restore then emits `OZSmartAccountEventSessionExpired` for an expired session it ends and `OZSmartAccountEventWalletDisconnected` for an ended connection, and returns `null`, or prompts with `prompt: true`.

A successful connect stores this device's approval in the passkey's credential, saves the session, then connects and emits `OZSmartAccountEventWalletConnected`. When the passkey's credential holds the approval of another wallet, the kit keeps that credential, clears the stored session, then connects, and saves none; when the clearing fails, it does not connect.

Returns `null`, an [`OZConnectWalletConnected`](#ozconnectwalletresult), or an [`OZConnectWalletAmbiguous`](#ozconnectwalletresult).

Throws:

- `SmartAccountInvalidInput` (7003): `contractId` without `credentialId`, or an invalid `credentialId`.
- `SmartAccountInvalidAddress` (7001): `contractId` is not a `C...` address.
- `WebAuthnNotSupported` (4003) when a prompt is needed and no provider is configured; the provider's `WebAuthnException` for a failed prompt.
- `SmartAccountWalletNotFound` (2003): no wallet is on chain at the addresses or for the stored credential. A passkey added to the wallet on another device gives this error too; [`confirmPasskeySigner`](#confirmpasskeysigner) admits it.
- `SmartAccountWalletCodeNotAccepted` (2005), `SmartAccountWalletProvenanceUnverified` (2006), `SmartAccountWalletOwnershipUnverified` (2007): the wallet is refused. The kit ends a connection to that wallet and tries to remove its session; when the removal fails, the session can stay. A named `contractId` that is neither derived from the passkey nor the wallet of its stored credential gives 2006 with `notDerivedAddress`.
- `SmartAccountWalletIndexerBehind` (2008): the indexer has not caught up with the wallet. Nothing is cleared.
- `SmartAccountTransactionSubmissionFailed` (5003): the contract's instance entry cannot be decoded, or an RPC lookup answers with an error.
- `SmartAccountTransactionSimulationFailed` (5001): a verification simulation fails or returns no usable result.
- A failed request or storage read: the error as thrown; the session stays. A failed session write, or a failed clear of an invalid session during restore: the storage error; the kit keeps its connection.

[When a connect fails](guide.md#when-a-connect-fails) says what to do with each refusal.

The example lets the user choose among several wallets of one passkey:

```dart
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

Future<String?> connect(
  OZSmartAccountKit kit,
  Future<String> Function(List<String> candidates) choose,
) async {
  final result = await kit.walletOperations.connectWallet(
    options: const OZConnectWalletOptions(prompt: true),
  );
  switch (result) {
    case OZConnectWalletConnected(:final contractId):
      return contractId;
    case OZConnectWalletAmbiguous(:final credentialId, :final candidates):
      final chosen = await choose(candidates);
      final retry = await kit.walletOperations.connectWallet(
        options: OZConnectWalletOptions(
          credentialId: credentialId,
          contractId: chosen,
        ),
      );
      return retry is OZConnectWalletConnected ? retry.contractId : null;
    case null:
      return null;
  }
}
```

#### connectToContract

```dart
Future<OZConnectToContractResult> connectToContract(
  String contractId, {
  dio.CancelToken? cancelToken,
})
```

Connects to a smart account by its address alone, without a passkey, a prompt, or a stored session, and emits `OZSmartAccountEventHeadlessConnected`. It clears a stored session and connects also when the clearing fails. It checks only the address, the contract, and its code, so show such a wallet to users as unverified. The connection signs only with a non-empty `selectedSigners`; [`addNewPasskeySigner`](#addnewpasskeysigner) and [`confirmPasskeySigner`](#confirmpasskeysigner) refuse it. [Connect by address without a passkey](guide.md#connect-by-address-without-a-passkey) describes the use.

Throws:

- `SmartAccountInvalidAddress` (7001): `contractId` is not a `C...` address.
- `SmartAccountWalletNotFound` (2003): no contract exists at the address.
- `SmartAccountWalletCodeNotAccepted` (2005): the contract runs code outside `acceptedWasmHashes`, or no WASM code. The kit ends a connection to it and removes its session.
- `SmartAccountTransactionSubmissionFailed` (5003): the instance entry cannot be decoded.

#### authenticatePasskey

```dart
Future<OZAuthenticatePasskeyResult> authenticatePasskey({
  Uint8List? challenge,
  List<String>? credentialIds,
  dio.CancelToken? cancelToken,
})
```

Runs a passkey authentication without changing the connection, for a signature outside the kit's pipelines. The result is no proof for a connect, which prompts on its own.

- `challenge`: the challenge to sign; default 32 random bytes.
- `credentialIds`: Base64URL IDs, padded or not, that the prompt offers; the kit adds stored transport hints.

Returns an [`OZAuthenticatePasskeyResult`](#ozauthenticatepasskeyresult).

Throws:

- `WebAuthnNotSupported` (4003): no `webauthnProvider`.
- The provider's `WebAuthnException`; other failures as `WebAuthnAuthenticationFailed` (4002).
- `SmartAccountCredentialInvalid` (3003): the provider returned a credential outside a non-empty `credentialIds`.
- `SmartAccountInvalidInput` (7003): the signature cannot be normalized.
- `SmartAccountStorageReadFailed` (8001): the stored hints or public key cannot be read.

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
})
```

Builds a new deployment for a stored credential: to retry a failed deployment, or to send one created with `autoSubmit: false`. The credential must not hold this device's approval of a wallet or a context rule ID, and its stored `contractId` must be empty or the address derived for the configured deployer. Pass the `policies` that `createWallet` received. The parameters and the outcome are those of [`createWallet`](#createwallet). With `autoSubmit: false` the credential keeps its status.

Throws, besides the errors of `createWallet` that concern the deployment:

- `SmartAccountCredentialNotFound` (3001): no credential is stored under `credentialId`.
- `SmartAccountCredentialInvalid` (3003), before the build: the credential holds an approval or a context rule ID, or its `contractId` is another address. After a change of `deployerKeypair`, configure the earlier deployer again, or delete the credential and create a new wallet.
- `SmartAccountInvalidInput` (7003): the stored public key is no P-256 point.

### Wallet result types

#### OZCreateWalletResult

```dart
class OZCreateWalletResult {
  final String credentialId;
  final String contractId;
  final Uint8List publicKey;
  final String? signedTransactionXdr;
  final OZRelayerDeploymentPayload? relayerPayload;
  final OZFundWalletResult? fundResult;
  final String? transactionHash;
  final String? nickname;
  final SmartAccountStorageException? sessionSaveError;
}
```

| Field | Description |
|---|---|
| `credentialId` | Base64URL credential ID, without padding. |
| `contractId` | Address of the new wallet. |
| `publicKey` | The passkey's 65-byte uncompressed P-256 key. |
| `signedTransactionXdr` | The deployment signed by your own `deployerKeypair`, as base64 envelope XDR; `null` otherwise. |
| `relayerPayload` | The deployment for the relayer's `send` with the shared default deployer or a `deployerSigner`; `null` otherwise. Exactly one of the two is set. |
| `fundResult` | The funding outcome with `autoSubmit` and `autoFund`; `null` otherwise. |
| `transactionHash` | The deployment's hash with `autoSubmit`; `null` otherwise. |
| `nickname` | The stored nickname. |
| `sessionSaveError` | With `autoSubmit`, the `SmartAccountStorageWriteFailed` that the session save after the confirmed creation threw, unless the call was canceled. A non-null value means the wallet is connected in this process but its session was not confirmed as saved, so the next app start may not restore it by itself. `null` when the session was saved and without `autoSubmit`. |

#### OZDeployPendingResult

```dart
class OZDeployPendingResult {
  final String contractId;
  final String? signedTransactionXdr;
  final OZRelayerDeploymentPayload? relayerPayload;
  final OZFundWalletResult? fundResult;
  final String? transactionHash;
  final SmartAccountStorageException? sessionSaveError;
}
```

The fields of [`OZCreateWalletResult`](#ozcreatewalletresult) with the same names.

#### OZRelayerDeploymentPayload

```dart
class OZRelayerDeploymentPayload {
  final String func;
  final List<String> auth;
}
```

A wallet creation for the relayer, as base64 XDR: `func` is the host function, `auth` holds the authorization entry the deployer signed. Decode both and pass them to [`send`](#send).

#### OZFundWalletResult

```dart
class OZFundWalletResult {
  final bool success;
  final String? amount;
  final String? transactionHash;
  final SmartAccountException? error;
}
```

The funding outcome of `autoFund`: the funded XLM as a decimal string on success, the funding transaction's hash when known, and the error on failure. After a failure, fund again with [`fundWallet`](#fundwallet).

#### OZConnectWalletOptions

```dart
class OZConnectWalletOptions {
  const OZConnectWalletOptions({
    String? credentialId,
    String? contractId,
    bool fresh = false,
    bool prompt = false,
  });
}
```

The fields of the same names. [`connectWallet`](#connectwallet) describes them.

#### OZConnectWalletResult

```dart
sealed class OZConnectWalletResult {
  String get credentialId;
}
final class OZConnectWalletConnected extends OZConnectWalletResult {
  final String credentialId;
  final String contractId;
  final bool restoredFromSession;
  OZConnectWalletConnected copyWith({
    String? credentialId,
    String? contractId,
    bool? restoredFromSession,
  });
}
final class OZConnectWalletAmbiguous extends OZConnectWalletResult {
  final String credentialId;
  final List<String> candidates;
}
```

`OZConnectWalletConnected` reports the connected wallet; `restoredFromSession` is `true` for a session restore. `OZConnectWalletAmbiguous` lists the derived addresses that hold a contract, unverified; connect again with `credentialId` and the chosen `contractId`.

#### OZConnectToContractResult

```dart
class OZConnectToContractResult {
  final String contractId;
}
```

The address of the headless connection.

#### OZAuthenticatePasskeyResult

```dart
class OZAuthenticatePasskeyResult {
  final String credentialId;
  final OZWebAuthnSignature signature;
  final Uint8List publicKey;
}
```

The Base64URL credential ID, the signature in 64-byte low-S form, and the passkey's public key when a credential for it is stored; otherwise `publicKey` is empty.

#### OZConnectedState

```dart
class OZConnectedState {
  final String? credentialId;
  final String contractId;
  bool get isHeadless;
}
```

The connection that [`requireConnected`](#requireconnected) returns.

## Transaction operations

`kit.transactionOperations` sends transfers and contract calls signed by the connected passkey ([Signer selection](#signer-selection)). The submitting methods except `fundWallet` return an [`OZTransactionResult`](#oztransactionresult) and take `forceMethod`, `resolveContextRuleIds`, and `cancelToken` ([Conventions](#conventions)).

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
})
```

Sends a SEP-41 `transfer` from the connected wallet.

- `tokenContract`: the token contract (`C...`), for XLM the native asset's contract.
- `recipient`: a `G...` or `C...` address other than the wallet.
- `amount`: a positive decimal string, such as `"10.5"`.
- `decimals`: the token's decimal places; `null` reads them with [`fetchTokenDecimals`](#fetchtokendecimals).

Throws, besides the [common errors](#common-errors):

- `SmartAccountInvalidAddress` (7001): `tokenContract` or `recipient` is invalid.
- `SmartAccountInvalidInput` (7003): `recipient` is the wallet itself.
- `SmartAccountInvalidAmount` (7002): `amount` is not a positive decimal with at most `decimals` places.

#### fetchTokenDecimals

```dart
Future<int> fetchTokenDecimals(String tokenContract)
```

Simulates the token's `decimals()` and returns the value.

Throws:

- `SmartAccountInvalidAddress` (7001): `tokenContract` is not a `C...` address.
- `SmartAccountTransactionException`: the simulation fails or returns no `u32`.

#### amountToBaseUnits

```dart
static BigInt amountToBaseUnits(String amount, {required int decimals})
static const int maxTokenDecimals = 38
```

Converts a positive decimal string to base units. `decimals` lies in `0..maxTokenDecimals`.

Throws:

- `SmartAccountInvalidAmount` (7002): `amount` is empty, not a plain decimal, not positive, or has more fractional digits than `decimals`; or `decimals` is out of range.

#### contractCall

```dart
Future<OZTransactionResult> contractCall({
  required String target,
  required String targetFn,
  List<XdrSCVal> targetArgs = const <XdrSCVal>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
  dio.CancelToken? cancelToken,
})
```

Calls `targetFn` on the contract `target` with the wallet as the authorizing address, on the generic path: a [wallet change](#wallet-changes) throws `SmartAccountInvalidInput`. `targetArgs` holds the encoded arguments, such as `XdrSCVal.forAddress` or `Util.bigIntToI128ScVal` values.

Throws, besides the [common errors](#common-errors):

- `SmartAccountInvalidAddress` (7001): `target` is not a `C...` address.
- `SmartAccountInvalidInput` (7003): `targetFn` is blank or longer than 32 UTF-8 bytes, the limit of a contract function name.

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

Calls a wallet function that no manager builds, such as `upgrade` or `batch_add_signer`, on the [admin path](#wallet-changes). Parameters and errors are those of `contractCall`. [Upgrade a wallet](trust-and-deployment.md#upgrade-a-wallet) shows an `upgrade` call.

#### executeAndSubmit

```dart
Future<OZTransactionResult> executeAndSubmit({
  required String target,
  required String targetFn,
  List<XdrSCVal> targetArgs = const <XdrSCVal>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
  dio.CancelToken? cancelToken,
})
```

Calls `target.targetFn(targetArgs)` through the wallet's `execute` function, so that the wallet is the direct caller of the target, for contracts that check their caller. The authorization context is a call of the wallet itself, which a Default rule or a rule for the wallet's address matches; for rules of the target contract, use `contractCall`. It signs on the admin path with `execute` as the wallet change. A `target` equal to the wallet fails the simulation with 5001, because Soroban refuses re-entry. Errors are those of `contractCall`.

#### submit

```dart
Future<OZTransactionResult> submit({
  required XdrHostFunction hostFunction,
  required List<XdrSorobanAuthorizationEntry> auth,
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
  dio.CancelToken? cancelToken,
})
```

Simulates a host function you built, signs the wallet's authorization entries with the connected passkey, and submits. `auth` goes into the first simulation. It signs on the generic path.

#### fundWallet

```dart
Future<String> fundWallet({
  required String nativeTokenContract,
  OZSubmissionMethod? forceMethod,
  dio.CancelToken? cancelToken,
})
```

Funds the connected wallet on testnet: funds a temporary account through Friendbot and transfers its balance, less the estimated fee of the transfer and `OZConstants.friendbotReserveXlm`, through the native token contract. Returns the amount as a decimal XLM string. The transfer goes through the RPC with the temporary account as source and fee payer, also with a relayer; `forceMethod` overrides the route.

Throws:

- `SmartAccountTransactionSubmissionFailed` (5003), before any request: the network is not testnet.
- `SmartAccountInvalidAddress` (7001): `nativeTokenContract` is not a `C...` address.
- `SmartAccountTransactionException`: Friendbot, the balance read, or the transfer fails.

### OZTransactionResult

```dart
class OZTransactionResult {
  final bool success;
  final String? hash;
  final int? ledger;
  final String? error;
}
```

The outcome of a submission; [Transaction results](#transaction-results) lists when each field is set.

## Credential management

`kit.credentialManager` reads and checks the stored passkey credentials. A credential records whether this device approved its passkey's wallet ([Device approval](guide.md#device-approval)). Its status is an `OZCredentialDeploymentStatus`:

| Status | Meaning | Set by |
|---|---|---|
| `pending` | The creation or the addition is not confirmed on this device, or the app saved the credential. | `createWallet`, `addNewPasskeySigner`, `createPendingCredential`, `saveCredential`; an uncertain deployment; a `sync` that verifies the creation of a `failed` or `occupied` credential and reads its rule 0 without throwing |
| `failed` | The creation or the addition failed; `deploymentError` holds the reason. | A refused or failed deployment or addition |
| `deployed` | This device approved the wallet; `birthWasmHash` holds the build the wallet was created with. | A confirmed `createWallet` or `deployPendingCredential`; a verified connect; `confirmPasskeySigner`; a `sync` that finds an added passkey in its rule |
| `occupied` | A wallet at the passkey's address fails the creation check: another deployer, build, constructor, or passkey. | `sync` |

#### sync

```dart
Future<bool> sync(String credentialId)
```

Returns whether the credential's passkey is a signer of its wallet, and updates the status as the table shows:

- The passkey that created the wallet: whether rule 0 is unexpired and holds it once. Without this device's approval, the wallet's creation must verify with this passkey first, and `sync` approves nothing. A creation that fails the check marks the credential `occupied`.
- A passkey added to a wallet: whether its stored rule is unexpired and holds it once. When it does not and the stored addition transaction failed, an unapproved credential becomes `failed`.
- Any other credential: `false`.

An exception after the credential is read emits `OZSmartAccountEventCredentialSyncFailed`, keeps the credential, and is thrown on.

Throws:

- `SmartAccountCredentialNotFound` (3001): no credential is stored under `credentialId`.
- `SmartAccountStorageReadFailed` (8001): the read fails.
- `SmartAccountStorageWriteFailed` (8002): the changed status cannot be saved.
- `SmartAccountWalletProvenanceUnverified` (2006): the wallet's creation cannot be verified.
- `SmartAccountWalletIndexerBehind` (2008): the indexer has not caught up.
- The error of a failed request.

#### syncAll

```dart
Future<OZSyncResult> syncAll()
```

Runs `sync` once for every stored credential, counting a padded and an unpadded record of one credential as one, and continues past a credential whose sync throws an exception. `outcomes` and `errors` are keyed by the unpadded ID.

Throws:

- `SmartAccountStorageReadFailed` (8001): the credentials cannot be read.

#### deleteCredential

```dart
Future<void> deleteCredential({required String credentialId})
```

Deletes a stored credential when `sync` returns `false`, and emits `OZSmartAccountEventCredentialDeleted`. When `sync` throws `SmartAccountWalletProvenanceUnverified` with `reason.isPermanent`, it deletes the credential too. A `false` result permits deletion; it does not prove that the passkey has no authority over the wallet.

Throws:

- `SmartAccountCredentialNotFound` (3001): no credential is stored.
- `SmartAccountCredentialInvalid` (3003): the passkey is a signer of its wallet.
- The error of a `sync` that throws.
- `SmartAccountStorageReadFailed` (8001): the credential cannot be read; [`clearAll`](#clearall) removes it.
- `SmartAccountStorageWriteFailed` (8002): the deletion fails.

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
})
```

Stores a new `pending` credential under the unpadded ID.

Throws:

- `SmartAccountInvalidInput` (7003): `credentialId` is not Base64URL, or `publicKey` is no 65-byte uncompressed P-256 point.
- `SmartAccountCredentialAlreadyExists` (3002): a credential with this ID is stored, padded or not.
- `SmartAccountStorageReadFailed` (8001), `SmartAccountStorageWriteFailed` (8002): the read or the write fails.

#### saveCredential

```dart
Future<OZStoredCredential> saveCredential({
  required String credentialId,
  required Uint8List publicKey,
  String? nickname,
  String? contractId,
})
```

Stores a `pending` credential and replaces one with the same ID, without transport hints, device type, or backup flag. A `null` `contractId` is stored as an empty string.

Throws:

- `SmartAccountInvalidInput` (7003): as for `createPendingCredential`.
- `SmartAccountCredentialAlreadyExists` (3002): the stored credential holds this device's approval of a wallet.
- `SmartAccountStorageReadFailed` (8001), `SmartAccountStorageWriteFailed` (8002): the read or the write fails.

#### Credential read methods

| Method | Returns |
|---|---|
| `Future<OZStoredCredential?> getCredential(String credentialId)` | The credential stored under the ID, padded or not, or `null`. Throws `SmartAccountInvalidInput` for an ID that is not Base64URL. |
| `Future<List<OZStoredCredential>> getCredentialsByContract(String contractId)` | The credentials of a wallet. |
| `Future<List<OZStoredCredential>> getAllCredentials()` | Every stored credential. |
| `Future<List<OZStoredCredential>> getForConnectedWallet()` | The credentials of the connected wallet; empty without a connection. |
| `Future<List<OZStoredCredential>> getPendingCredentials()` | The credentials with status `pending`, `failed`, or `occupied`. |

They throw `SmartAccountStorageReadFailed` (8001) when the read fails.

#### updateNickname

```dart
Future<void> updateNickname(String credentialId, String? nickname)
```

Sets the nickname; `null` keeps it.

Throws:

- `SmartAccountCredentialNotFound` (3001): no credential is stored.
- `SmartAccountStorageReadFailed` (8001), `SmartAccountStorageWriteFailed` (8002): the read or the write fails.

#### clearAll

```dart
Future<void> clearAll()
```

Removes every credential and the session without any check, ends the connection, and emits `OZSmartAccountEventWalletDisconnected` when one ended. The session and the connection end also when removing the credentials fails. For account deletion and reset flows.

Throws:

- `SmartAccountStorageWriteFailed` (8002): removing the credentials or the session fails.

### OZSyncResult

```dart
class OZSyncResult {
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
  deployed, pending, failed, occupied, signerAbsent, notApplicable, error,
}
```

The counts per outcome, the outcome per credential ID, and the error per credential ID whose sync threw.

| Outcome | Meaning |
|---|---|
| `deployed` | `sync` returned `true`. |
| `pending`, `failed`, `occupied` | The credential has this status after the sync. |
| `signerAbsent` | The credential is `deployed`, but its passkey is not a signer of the wallet. |
| `notApplicable` | The credential has no context rule ID and a wallet that does not derive from it; `sync` does not check it. |
| `error` | The sync threw; `errors` holds the error. |

## Signer management

`kit.signerManager` adds and removes signers of a context rule. Every method that sends a transaction signs on the [admin path](#wallet-changes) and takes `selectedSigners`, `forceMethod`, and `resolveContextRuleIds` ([Conventions](#conventions)). A rule holds at most `OZConstants.maxSigners` (15) signers, and an External signer's key data at most `OZConstants.maxExternalKeySize` (256) bytes. A signer added to a rule without policies must sign every later call through that rule, so pass it in `selectedSigners`. [Add signers](guide.md#add-signers) shows the tasks.

These methods change the wallet on chain. To drop a signing source from this app only, use [`kit.externalSigners`](#external-signer-management) `remove` or `removeEd25519`, or [`deleteCredential`](#deletecredential) for a stored passkey.

#### addNewPasskeySigner

```dart
Future<OZAddPasskeySignerResult> addNewPasskeySigner({
  required int contextRuleId,
  required String userName,
  List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
})
```

Registers a new passkey on this device and adds it to rule `contextRuleId`. It needs a wallet connected with a passkey whose credential holds this device's approval of that wallet, and an existing rule; both are checked before the prompt. The new credential is stored as `pending` with the rule ID, which marks the passkey as added by this device, and `OZSmartAccountEventCredentialCreated` is emitted.

| Transaction outcome | New credential |
|---|---|
| Succeeded or failed, and the rule holds the passkey | `deployed`, also after a failed transaction |
| Successful, and the rule does not hold the passkey | `pending` |
| Failed, refused, or not sent | `failed`; retry with [`addPasskey`](#addpasskey) |
| Unknown: a polling timeout or a relayer send that fails in transport returns `success: false`, with a hash when the kit knows one; a failed RPC send or poll throws | `pending`; [`sync`](#sync) or a connect approves it once the rule holds the passkey |

Throws:

- `SmartAccountInvalidInput` (7003): a connection without a passkey, such as one from `connectToContract`; a rule that does not exist.
- `SmartAccountWalletOwnershipUnverified` (2007): this device holds no approval of the connected passkey for the wallet.
- `WebAuthnNotSupported` (4003): no `webauthnProvider`.
- The provider's `WebAuthnException`, such as `WebAuthnCancelled`; other registration failures as `WebAuthnRegistrationFailed` (4001).
- `SmartAccountCredentialAlreadyExists` (3002): the new passkey has a stored approved credential.
- With a deployer that never sources a transaction, the refusal of [Submission method](#submission-method): before the prompt on the RPC route, after it for `sendXdr`.

#### confirmPasskeySigner

```dart
Future<OZStoredCredential> confirmPasskeySigner({
  required String credentialId,
  int? contextRuleId,
})
```

Approves on this device a passkey that is already a signer of the connected wallet, such as one added on another device, so that [`connectWallet`](#connectwallet) accepts it. It reads rule `contextRuleId`, or every rule below `maxContextRuleScanId`, prompts for the passkey, verifies its signature, and stores its credential as `deployed` with the lowest unexpired rule that holds it. This replaces a stored record of the passkey, also one for another wallet. It sends no transaction. It needs a wallet connected with an approved passkey.

Throws:

- `SmartAccountWalletNotConnected` (2001): no wallet is connected.
- `SmartAccountInvalidInput` (7003): an invalid `credentialId`; a connection without a passkey; the passkey that created the wallet; several signers with this credential ID; a signer of another verifier; an assertion of another credential.
- `SmartAccountWalletOwnershipUnverified` (2007): this device holds no approval of the connected passkey, or the verifier refuses the signature.
- `WebAuthnNotSupported` (4003): no `webauthnProvider`.
- The provider's `WebAuthnException`, such as `WebAuthnCancelled`; other prompt failures as `WebAuthnAuthenticationFailed` (4002).
- `SmartAccountSignerNotFound` (6001): no unexpired rule holds the passkey exactly once.
- `SmartAccountTransactionSimulationFailed` (5001): the simulation of a rule read or of the signature check fails.
- `SmartAccountStorageReadFailed` (8001), `SmartAccountStorageWriteFailed` (8002): the credential cannot be read or saved.

#### addPasskey

```dart
Future<OZTransactionResult> addPasskey({
  required int contextRuleId,
  required Uint8List publicKey,
  required Uint8List credentialId,
  List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
})
```

Adds a registered passkey, given by its 65-byte public key and raw credential ID, as a signer of the configured WebAuthn verifier. It stores no credential.

Throws:

- `SmartAccountInvalidInput` (7003): `publicKey` is not 65 bytes starting with `0x04`, or `credentialId` is empty.

#### addDelegated

```dart
Future<OZTransactionResult> addDelegated({
  required int contextRuleId,
  required String address,
  List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
})
```

Adds a Stellar account (`G...`) as a Delegated signer. A contract address is refused, because a contract delegate can let anyone authorize the account (GHSA-jpg9-m7w4-c7wc). The account signs as an [`OZSelectedSignerWallet`](#ozselectedsigner), with a source in [`kit.externalSigners`](#external-signer-management).

Throws:

- `SmartAccountInvalidInput` (7003): `address` is the wallet itself or the shared default deployer.
- `SmartAccountInvalidAddress` (7001): any other address that is not a `G...` address.

#### addEd25519

```dart
Future<OZTransactionResult> addEd25519({
  required int contextRuleId,
  required String verifierAddress,
  required Uint8List publicKey,
  List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
})
```

Adds an Ed25519 key as a signer of the Ed25519 verifier contract `verifierAddress`.

Throws:

- `SmartAccountInvalidAddress` (7001): `verifierAddress` is not a `C...` address.
- `SmartAccountInvalidInput` (7003): `publicKey` is not 32 bytes.

#### removeSigner

```dart
Future<OZTransactionResult> removeSigner({
  required int contextRuleId,
  required int signerId,
  List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
})
```

Removes the signer with the on-chain ID `signerId` from the rule. The contract refuses to remove the last signer of a rule without policies.

#### removeSignerBySigner

```dart
Future<OZTransactionResult> removeSignerBySigner({
  required int contextRuleId,
  required OZSmartAccountSigner signer,
  List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
})
```

Reads the rule, finds `signer` by value, and removes it by its ID.

Throws:

- `SmartAccountInvalidInput` (7003): the rule does not hold the signer.

### OZAddPasskeySignerResult

```dart
class OZAddPasskeySignerResult {
  final String credentialId;
  final Uint8List publicKey;
  final OZTransactionResult transactionResult;
}
```

The new passkey's Base64URL credential ID, its 65-byte public key, and the transaction's outcome.

## Context rule management

`kit.contextRuleManager` adds, reads, changes, and removes context rules ([Context rules](onboarding.md#context-rules)). The methods that send a transaction sign on the [admin path](#wallet-changes) and take `selectedSigners`, `forceMethod`, and `resolveContextRuleIds` ([Conventions](#conventions)).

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
})
```

Adds a rule.

- `contextType`: the operations the rule covers; see [OZContextRuleType](#ozcontextruletype).
- `name`: 1 to `OZConstants.maxNameSize` (20) UTF-8 bytes.
- `validUntil`: the last ledger at which the rule applies; `null` for no expiration.
- `signers`: at most 15. A rule without policies needs every signer to sign.
- `policies`: at most `OZConstants.maxPolicies` (5), keyed by policy address (`C...`). `signers` and `policies` must not both be empty.

Throws:

- `SmartAccountInvalidInput` (7003): `name` is empty or too long; `signers` and `policies` are both empty; a limit is exceeded; a Delegated signer is the wallet itself or the shared default deployer.
- `SmartAccountInvalidAddress` (7001): another Delegated signer is not a `G...` address, or a policy key is not a `C...` address.

#### Context rule read methods

| Method | Returns |
|---|---|
| `Future<XdrSCVal> getContextRule(int id)` | The rule as the contract returns it. |
| `Future<int> getContextRulesCount()` | The number of stored rules, expired rules included. |
| `Future<List<XdrSCVal>> getAllContextRules({int? maxScanId})` | Every stored rule with an ID below `maxScanId`, default `config.maxContextRuleScanId`, expired rules included. |
| `Future<List<OZParsedContextRule>> listContextRules({int? maxScanId})` | The rules of `getAllContextRules`, parsed into [OZParsedContextRule](#ozparsedcontextrule). |

The reads throw `SmartAccountWalletNotConnected` (2001) without a connected wallet. They simulate calls and throw `SmartAccountTransactionSimulationFailed` (5001) when a simulation fails. `listContextRules` throws `SmartAccountInvalidInput` (7003) for a rule whose text is not valid UTF-8. The scan skips removed rules.

#### updateName

```dart
Future<OZTransactionResult> updateName({
  required int id,
  required String name,
  List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
})
```

Renames rule `id`.

Throws:

- `SmartAccountInvalidInput` (7003): `name` is empty or longer than 20 UTF-8 bytes.

#### updateValidUntil

```dart
Future<OZTransactionResult> updateValidUntil({
  required int id,
  int? validUntil,
  List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
})
```

Sets the last ledger at which rule `id` applies; `null` removes the expiration.

#### removeContextRule

```dart
Future<OZTransactionResult> removeContextRule({
  required int id,
  List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
})
```

Removes rule `id`. Keep rule 0: a connect with the passkey that created the wallet reads it.

## Policy management

`kit.policyManager` installs and removes policies on a context rule ([Policies](onboarding.md#policies)). Every installed policy must pass for the rule to authorize. A policy limits only the operations its rule covers: [What a policy limits](guide.md#what-a-policy-limits). The methods sign on the [admin path](#wallet-changes) and take `selectedSigners`, `forceMethod`, and `resolveContextRuleIds` ([Conventions](#conventions)).

#### addSimpleThreshold

```dart
Future<OZTransactionResult> addSimpleThreshold({
  required int contextRuleId,
  required String policyAddress,
  required int threshold,
  List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
})
```

Installs the simple threshold policy at `policyAddress`: any `threshold` of the rule's signers authorize. The contract refuses a threshold above the rule's signer count.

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
})
```

Installs the weighted threshold policy: the weights of the signing signers must add up to at least `threshold`. A weight counts only for a signer of the rule. The contract refuses a threshold above the sum of the weights in `signerWeights`.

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
})
```

Installs the spending limit policy: at most `spendingLimit` within the last `periodLedgers` ledgers. `spendingLimit` is a decimal string, converted with `decimals`, which the method does not read from the token. The contract installs it only on a rule for a contract call (3227 `OnlyCallContractAllowed`), such as a rule for the token contract.

Throws:

- `SmartAccountInvalidInput` (7003): `spendingLimit` is not a positive decimal with at most `decimals` places, its value in base units is above the i128 maximum, or `periodLedgers` is not positive.

#### addPolicy

```dart
Future<OZTransactionResult> addPolicy({
  required int contextRuleId,
  required String policyAddress,
  required OZPolicyInstallParams installParams,
  List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
})
```

Installs any policy with its install parameters; `addSimpleThreshold`, `addWeightedThreshold`, and `addSpendingLimit` call it. For a custom policy, pass [`OZRawPolicyParams`](#policy-parameters).

Throws, for this and the helpers:

- `SmartAccountInvalidAddress` (7001): `policyAddress` is not a `C...` address.
- `SmartAccountInvalidInput` (7003): the parameters are invalid, such as a threshold that is not positive or an empty `signerWeights`.

#### removePolicy

```dart
Future<OZTransactionResult> removePolicy({
  required int contextRuleId,
  required int policyId,
  List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
})
```

Removes the policy with the on-chain ID `policyId` from the rule.

#### removePolicyByAddress

```dart
Future<OZTransactionResult> removePolicyByAddress({
  required int contextRuleId,
  required String policyAddress,
  List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
})
```

Reads the rule, finds the policy by address, and removes it by its ID.

Throws:

- `SmartAccountInvalidInput` (7003): the rule does not hold the policy.

#### Encoding helpers

```dart
static List<XdrSCMapEntry> sortMapByKeyXdr(List<XdrSCMapEntry> entries)
static XdrSCVal policiesToScVal(Map<String, XdrSCVal> policies)
static List<int> scValToXdrBytes(XdrSCVal scVal)
```

`sortMapByKeyXdr` sorts map entries into the key order the Soroban host requires for a map argument. `policiesToScVal` encodes a map of policy address to encoded install parameters as that map argument. `scValToXdrBytes` returns the XDR bytes of a value.

### Policy parameters

```dart
sealed class OZPolicyInstallParams {
  XdrSCVal toScVal();
}
final class OZSimpleThresholdPolicyParams extends OZPolicyInstallParams {
  const OZSimpleThresholdPolicyParams({required int threshold});
}
final class OZWeightedThresholdPolicyParams extends OZPolicyInstallParams {
  OZWeightedThresholdPolicyParams({
    required Map<OZSmartAccountSigner, int> signerWeights,
    required int threshold,
  });
}
final class OZSpendingLimitPolicyParams extends OZPolicyInstallParams {
  const OZSpendingLimitPolicyParams({
    required BigInt spendingLimit,
    required int periodLedgers,
  });
}
final class OZRawPolicyParams extends OZPolicyInstallParams {
  const OZRawPolicyParams(XdrSCVal installParams);
}
```

The install parameters of a policy, for `addPolicy`, `addContextRule`, `defaultPolicies`, and the `policies` of `createWallet`. Each constructor parameter is a field of the same name. `OZSpendingLimitPolicyParams.spendingLimit` is in the token's base units; a value that is not positive or is above the i128 maximum throws `SmartAccountInvalidInput` (7003) when the parameters are encoded. `OZRawPolicyParams` passes a value you encoded for a custom policy. `toScVal()` throws `SmartAccountInvalidInput` for a threshold, limit, or period that is not positive, or an empty `signerWeights`.

## Multi-signer operations

`kit.multiSignerManager` sends calls signed by the signers in `selectedSigners` ([Sign with several signers](guide.md#sign-with-several-signers)). The connected passkey signs only when the list holds it. For each authorization entry of the wallet, the passkeys sign first, one prompt each, then the Stellar accounts, then the Ed25519 keys, each kind in list order. A dismissed prompt throws `WebAuthnCancelled` and asks no further signer. The methods take `forceMethod` and `resolveContextRuleIds` ([Conventions](#conventions)) and return an [`OZTransactionResult`](#oztransactionresult).

Before any prompt or request, the kit checks the list and throws `SmartAccountInvalidInput` (7003) for:

- an empty list, in every method except `submitWithMultipleSigners`;
- an `OZSelectedSignerPasskey` without `keyData`;
- an `OZSelectedSignerWallet` without a signing source;
- an `OZSelectedSignerEd25519` with an invalid verifier address or key, or without a signing source.

When an adapter's `canSignFor` throws during this check, the kit throws `SmartAccountTransactionSigningFailed` (5002) with the adapter's error as `cause`.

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
})
```

[`transfer`](#transfer) with the listed signers, on the generic path.

#### multiSignerContractCall

```dart
Future<OZTransactionResult> multiSignerContractCall({
  required String target,
  required String targetFn,
  List<XdrSCVal> targetArgs = const <XdrSCVal>[],
  required List<OZSelectedSigner> selectedSigners,
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
})
```

[`contractCall`](#contractcall) with the listed signers, on the generic path.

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

[`adminContractCall`](#admincontractcall) with the listed signers, on the admin path.

#### multiSignerExecuteAndSubmit

```dart
Future<OZTransactionResult> multiSignerExecuteAndSubmit({
  required String target,
  required String targetFn,
  List<XdrSCVal> targetArgs = const <XdrSCVal>[],
  required List<OZSelectedSigner> selectedSigners,
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
})
```

[`executeAndSubmit`](#executeandsubmit) with the listed signers, on the admin path.

#### submitWithMultipleSigners

```dart
Future<OZTransactionResult> submitWithMultipleSigners({
  required XdrHostFunction hostFunction,
  required List<OZSelectedSigner> selectedSigners,
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
})
```

Simulates the host function, signs every authorization entry of the wallet with every listed signer, and submits. It throws `SmartAccountTransactionSimulationFailed` (5001) when the simulation returns no authorization entry. The other methods of this manager and the managers' calls with `selectedSigners` use it. It signs on the generic path.

For a Stellar-account signer, the kit adds an empty placeholder to the wallet's signature map and builds a separate authorization entry that the account signs; `config.useUpgradedAuthForWalletSigners` selects its credential type. The kit checks each Ed25519 signature against its public key and throws `SmartAccountTransactionSigningFailed` (5002) for a wrong one.

## External signer management

`kit.externalSigners` holds the signing sources of the Stellar-account and Ed25519 signers of `selectedSigners`. The kit builds it from `config.externalWallet` and `config.externalEd25519Adapter`.

| Signer | Sources, in the order the kit asks them |
|---|---|
| `OZSelectedSignerWallet(address)` | 1. A keypair registered with `addFromSecret`. 2. The `externalWallet` adapter. |
| `OZSelectedSignerEd25519(verifierAddress:, publicKey:)` | 1. The `externalEd25519Adapter`, when its `canSignFor` returns `true`. 2. A key registered with `addEd25519FromRawKey`. |

Registered keys live in memory only; `kit.close()` clears them.

```dart
OZExternalSignerManager({
  required String networkPassphrase,
  OZExternalWalletAdapter? walletAdapter,
  OZExternalEd25519SignerAdapter? ed25519Adapter,
})
```

The constructor builds a manager outside a kit.

#### Stellar-account signers

| Member | Description |
|---|---|
| `bool get hasWalletAdapter` | `true` when an external wallet adapter is set. |
| `Future<String> addFromSecret(String secretKey)` | Registers the keypair of a secret seed (`S...`) and returns its `G...` address. Throws `SmartAccountSignerInvalid` (6002) for an invalid seed. |
| `Future<bool> canSignFor(String address)` | Whether a keypair or the wallet adapter signs for `address`. Throws `SmartAccountTransactionSigningFailed` (5002), with the adapter's error as `cause`, when the adapter's `canSignFor` throws. |
| `Future<OZExternalSignerInfo?> get(String address)` | The signer for `address`, a keypair before a wallet. |
| `Future<List<OZExternalSignerInfo>> getAll()` | Every signer; keypairs first, wallets with the address of a keypair left out. |
| `Future<bool> hasSigners()` | Whether a keypair is registered or the wallet adapter has a connected wallet. |
| `Future<void> remove(String address)` | Removes the keypair and calls the adapter's `disconnectByAddress`. |
| `Future<void> removeAll()` | Removes every keypair and Ed25519 key and calls the adapter's `disconnect`. |

#### signAuthEntry

```dart
Future<OZSignAuthEntryResult> signAuthEntry(String address, String authEntry)
```

Signs a base64 `HashIDPreimage` for `address`: a keypair signs SHA-256 of the decoded bytes, otherwise the wallet adapter signs. It makes no wallet-change check.

Throws:

- `SmartAccountSignerNotFound` (6001): no source signs for `address`.
- `SmartAccountTransactionSigningFailed` (5002): signing fails, or a call of the wallet adapter throws; the adapter's error is the `cause`.

#### Ed25519 signers

| Member | Description |
|---|---|
| `Uint8List addEd25519FromRawKey({required Uint8List secretKeyBytes, required String verifierAddress})` | Registers the key of a raw 32-byte Ed25519 seed (not an `S...` string) under `verifierAddress` and returns its 32-byte public key, which `OZSelectedSignerEd25519` takes. Replaces a key registered for the same pair. Throws `SmartAccountInvalidInput` for a seed that is not 32 bytes. |
| `bool canSignEd25519For({required String verifierAddress, required Uint8List publicKey})` | Whether the adapter or a registered key signs for the pair. Throws `SmartAccountTransactionSigningFailed` (5002), with the adapter's error as `cause`, when the adapter's `canSignFor` throws. |
| `void removeEd25519({required String verifierAddress, required Uint8List publicKey})` | Removes the registered key of the pair. |

#### signEd25519AuthDigest

```dart
Future<Uint8List> signEd25519AuthDigest({
  required String verifierAddress,
  required Uint8List publicKey,
  required Uint8List authDigest,
})
```

Signs the 32-byte `authDigest` with the first source of the table and returns the 64-byte Ed25519 signature. It does not verify the adapter's signature against the public key; the kit's pipelines do. It makes no wallet-change check.

Throws:

- `SmartAccountInvalidInput` (7003): `authDigest` is not 32 bytes, before the adapter is asked; no source signs for the pair.
- `SmartAccountTransactionSigningFailed` (5002): an adapter call throws, with the adapter's error as `cause`; the adapter returns a signature of other than 64 bytes; or the registered key cannot sign.

### OZExternalEd25519SignerAdapter

```dart
abstract class OZExternalEd25519SignerAdapter {
  const OZExternalEd25519SignerAdapter();
  bool canSignFor(String verifierAddress, Uint8List publicKey);
  Future<Uint8List> signAuthDigest(Uint8List authDigest, Uint8List publicKey);
}
```

A signing source outside the app's memory, such as a hardware wallet or a signing service. Set it as `config.externalEd25519Adapter`. Return `true` from `canSignFor` only when `signAuthDigest` signs for that key; the kit trusts the answer and calls `canSignFor` before every signature. `signAuthDigest` returns the 64-byte signature of the 32-byte digest in the wallet's [digest scheme](#auth-helpers), and throws when it cannot sign.

```dart
import 'dart:typed_data';

import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

/// The client library of your hardware wallet.
abstract class HardwareWallet {
  bool holds(Uint8List publicKey);
  Future<Uint8List> sign(Uint8List message, Uint8List publicKey);
}

class HardwareWalletAdapter extends OZExternalEd25519SignerAdapter {
  const HardwareWalletAdapter(this.wallet);

  final HardwareWallet wallet;

  @override
  bool canSignFor(String verifierAddress, Uint8List publicKey) =>
      wallet.holds(publicKey);

  @override
  Future<Uint8List> signAuthDigest(Uint8List authDigest, Uint8List publicKey) =>
      wallet.sign(authDigest, publicKey);
}
```

### OZExternalSignerInfo

```dart
class OZExternalSignerInfo {
  final String address;
  final OZExternalSignerType type;
  final String? walletName;
  final String? walletId;
}

enum OZExternalSignerType { keypair, wallet }
```

A registered Stellar-account signer. `walletName` and `walletId` are set for a wallet.

## Events

`kit.events` reports what the kit does: connections, credentials, and transactions. Listeners are callbacks. It does not report the contract events of the wallet, such as an added signer or policy. Read those from the RPC with a `SorobanServer` of your own:

```dart
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

Future<GetEventsResponse> walletEvents(
  OZSmartAccountKit kit,
  String rpcUrl,
  int fromLedger,
) {
  final server = SorobanServer(rpcUrl);
  return server.getEvents(
    GetEventsRequest(
      startLedger: fromLedger,
      filters: [
        EventFilter(type: 'contract', contractIds: [kit.contractId!]),
      ],
    ),
  );
}
```

The wallet contract emits these events. The first topic is the event name as a `Symbol`, the second a `u32` ID; the data is a map from field name to value.

| Event | ID topic | Data fields |
|---|---|---|
| `context_rule_added` | Rule ID | `name`, `context_type`, `valid_until` (only with an expiry), `signer_ids`, `policy_ids` |
| `context_rule_meta_updated` | Rule ID | `name`, `valid_until` (only with an expiry) |
| `context_rule_removed` | Rule ID | None |
| `signer_added`, `signer_removed` | Rule ID | `signer_id` |
| `policy_added`, `policy_removed` | Rule ID | `policy_id` |
| `signer_registered` | Signer ID | `signer` |
| `signer_deregistered` | Signer ID | None |
| `policy_registered` | Policy ID | `policy` (contract address) |
| `policy_deregistered` | Policy ID | None |

```dart
class OZSmartAccountEventEmitter {
  OZSmartAccountEventEmitter();
  void Function() addListener(OZSmartAccountEventListener listener);
  void Function() on<E extends OZSmartAccountEvent>(void Function(E event) listener);
  void Function() once<E extends OZSmartAccountEvent>(void Function(E event) listener);
  void removeAllListeners([String? eventType]);
  int listenerCount(String eventType);
  void setErrorHandler(OZSmartAccountEventErrorHandler? handler);
}

typedef OZSmartAccountEventListener = void Function(OZSmartAccountEvent event);
typedef OZSmartAccountEventErrorHandler = void Function(
  OZSmartAccountEvent event,
  Object error,
  StackTrace stackTrace,
);
```

| Member | Description |
|---|---|
| `addListener` | Receives every event. Returns a function that unsubscribes; calling it twice is safe. |
| `on<E>` | Receives the events of the concrete event class `E`; for every event, use `addListener`. Returns an unsubscribe function. |
| `once<E>` | Receives the next event of type `E`, then unsubscribes. |
| `removeAllListeners` | With an `eventType` name, removes the typed listeners for it; without, removes every listener. |
| `listenerCount` | The typed listeners for `eventType` plus the global ones. |
| `setErrorHandler` | Receives the errors that listeners throw; without a handler, the errors are dropped. A failing listener does not stop the others. An error the handler throws is dropped too: the later listeners still receive the event, and the kit call that emitted it completes. |

Every event extends `sealed class OZSmartAccountEvent` and has `String get eventTypeName`, the class name without the `OZSmartAccountEvent` prefix, such as `'WalletConnected'`.

| Event | Fields | Emitted when |
|---|---|---|
| `OZSmartAccountEventWalletConnected` | `contractId`, `credentialId` | A passkey connect, or a confirmed deployment with `autoSubmit`, connects the kit. |
| `OZSmartAccountEventHeadlessConnected` | `contractId` | `connectToContract` connects the kit. |
| `OZSmartAccountEventWalletDisconnected` | `contractId` | `disconnect`, `clearAll`, a refusal with 2005, 2006, or 2007, or a session restore ends a connection. |
| `OZSmartAccountEventCredentialCreated` | `credential` | `createWallet` or `addNewPasskeySigner` stores a new credential. |
| `OZSmartAccountEventCredentialDeleted` | `credentialId` | `deleteCredential` deletes a credential. |
| `OZSmartAccountEventSessionExpired` | `contractId`, `credentialId` | A session restore ends the expired session of an approved wallet. It needs a storage adapter that returns expired sessions, as the built-in ones do. |
| `OZSmartAccountEventCredentialSyncFailed` | `credentialId`, `error`, `stackTrace` | `sync` fails after reading the credential; `sync` then throws `error`. |
| `OZSmartAccountEventTransactionSigned` | `contractId`, `credentialId` | A single-passkey call has processed the authorization entries of its simulation. `credentialId` is `null` when there were none. |
| `OZSmartAccountEventTransactionSubmitted` | `hash`, `success` | The RPC accepted a wallet transaction, or the relayer answered with a hash; `success` is the relayer's answer, and `true` on the RPC route. It says nothing about the on-chain result. |

```dart
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

void Function() watchConnection(OZSmartAccountKit kit) {
  return kit.events.on<OZSmartAccountEventWalletDisconnected>(
    (event) => print('Disconnected from ${event.contractId}'),
  );
}
```

## Errors

The kit's own exceptions extend the sealed class `SmartAccountException`:

```dart
sealed class SmartAccountException implements Exception {
  final SmartAccountErrorCode code;
  final String message;
  final Object? cause;
  static SmartAccountException wrapError(
    Object err, {
    SmartAccountErrorCode defaultCode = SmartAccountErrorCode.invalidInput,
  });
}

enum SmartAccountErrorCode {
  // invalidConfig(1001), missingConfig(1002), ..., indexerTimeout(10002)
  const SmartAccountErrorCode(this.code);
  final int code;
}
```

`code.code` is the number of the table. `wrapError` returns a `SmartAccountException` unchanged and wraps any other error in the class of `defaultCode`, with the error as `cause`. Catch a family class, such as `SmartAccountWalletException`, or a concrete class. The family classes have static factories with the name of each code, such as `SmartAccountWalletException.notFound(identifier)`. These factories fill the fields of the wallet exceptions in [Exceptions with fields](#exceptions-with-fields), and `invalidInput` takes the field name and the reason:

```dart
static SmartAccountWalletCodeNotAccepted codeNotAccepted({required String contractId, required String? actualWasmHash, required List<String> acceptedWasmHashes})
static SmartAccountWalletProvenanceUnverified provenanceUnverified({required String contractId, required SmartAccountWalletProvenanceReason reason, required String details, Object? cause})
static SmartAccountWalletOwnershipUnverified ownershipUnverified({required String contractId, required String? credentialId, required String details, Object? cause})
static SmartAccountWalletIndexerBehind indexerBehind({required String contractId, required int indexedThroughLedger, required int latestLedger})
static SmartAccountInvalidInput invalidInput(String field, String reason, {Object? cause})
```

Each concrete class has the constructor `(String message, [Object? cause])`; `SmartAccountWalletNotConnected`, `WebAuthnNotSupported`, `WebAuthnCancelled`, `SmartAccountTransactionTimeout`, and `SmartAccountSessionExpired` take `{String message, Object? cause}` with a default message.

| Code | `SmartAccountErrorCode` | Exception | Family |
|---|---|---|---|
| 1001 | `invalidConfig` | `SmartAccountInvalidConfig` | `SmartAccountConfigurationException` |
| 1002 | `missingConfig` | `SmartAccountMissingConfig` | `SmartAccountConfigurationException` |
| 2001 | `walletNotConnected` | `SmartAccountWalletNotConnected` | `SmartAccountWalletException` |
| 2002 | `walletAlreadyExists` | `SmartAccountWalletAlreadyExists` | `SmartAccountWalletException` |
| 2003 | `walletNotFound` | `SmartAccountWalletNotFound` | `SmartAccountWalletException` |
| 2005 | `walletCodeNotAccepted` | `SmartAccountWalletCodeNotAccepted` | `SmartAccountWalletException` |
| 2006 | `walletProvenanceUnverified` | `SmartAccountWalletProvenanceUnverified` | `SmartAccountWalletException` |
| 2007 | `walletOwnershipUnverified` | `SmartAccountWalletOwnershipUnverified` | `SmartAccountWalletException` |
| 2008 | `walletIndexerBehind` | `SmartAccountWalletIndexerBehind` | `SmartAccountWalletException` |
| 3001 | `credentialNotFound` | `SmartAccountCredentialNotFound` | `SmartAccountCredentialException` |
| 3002 | `credentialAlreadyExists` | `SmartAccountCredentialAlreadyExists` | `SmartAccountCredentialException` |
| 3003 | `credentialInvalid` | `SmartAccountCredentialInvalid` | `SmartAccountCredentialException` |
| 3004 | `credentialDeploymentFailed` | `SmartAccountCredentialDeploymentFailed` | `SmartAccountCredentialException` |
| 4001 | `webauthnRegistrationFailed` | `WebAuthnRegistrationFailed` | `WebAuthnException` |
| 4002 | `webauthnAuthenticationFailed` | `WebAuthnAuthenticationFailed` | `WebAuthnException` |
| 4003 | `webauthnNotSupported` | `WebAuthnNotSupported` | `WebAuthnException` |
| 4004 | `webauthnCancelled` | `WebAuthnCancelled` | `WebAuthnException` |
| 5001 | `transactionSimulationFailed` | `SmartAccountTransactionSimulationFailed` | `SmartAccountTransactionException` |
| 5002 | `transactionSigningFailed` | `SmartAccountTransactionSigningFailed` | `SmartAccountTransactionException` |
| 5003 | `transactionSubmissionFailed` | `SmartAccountTransactionSubmissionFailed` | `SmartAccountTransactionException` |
| 5004 | `transactionTimeout` | `SmartAccountTransactionTimeout` | `SmartAccountTransactionException` |
| 6001 | `signerNotFound` | `SmartAccountSignerNotFound` | `SmartAccountSignerException` |
| 6002 | `signerInvalid` | `SmartAccountSignerInvalid` | `SmartAccountSignerException` |
| 7001 | `invalidAddress` | `SmartAccountInvalidAddress` | `SmartAccountValidationException` |
| 7002 | `invalidAmount` | `SmartAccountInvalidAmount` | `SmartAccountValidationException` |
| 7003 | `invalidInput` | `SmartAccountInvalidInput` | `SmartAccountValidationException` |
| 8001 | `storageReadFailed` | `SmartAccountStorageReadFailed` | `SmartAccountStorageException` |
| 8002 | `storageWriteFailed` | `SmartAccountStorageWriteFailed` | `SmartAccountStorageException` |
| 9001 | `sessionExpired` | `SmartAccountSessionExpired` | `SmartAccountSessionException` |
| 9002 | `sessionInvalid` | `SmartAccountSessionInvalid` | `SmartAccountSessionException` |
| 10001 | `indexerRequestFailed` | `SmartAccountIndexerRequestFailed` | `SmartAccountIndexerException` |
| 10002 | `indexerTimeout` | `SmartAccountIndexerTimeout` | `SmartAccountIndexerException` |

No kit method throws 2002, 3004, 9001, or 9002; an app builds them with `wrapError`, a factory, or a constructor. The kit's passkey prompts wrap a provider error that is no `WebAuthnException` in `WebAuthnRegistrationFailed` or `WebAuthnAuthenticationFailed`, with the error as `cause`. Examples are the `MissingPluginException` of `PlatformWebAuthnProvider` without its plugin and the `UnsupportedError` of `BrowserWebAuthnProvider` outside the web.

The codes 3002 and 3003 also name contract errors (`UnvalidatedContext`, `ExternalVerificationFailed`). Those arrive inside a `SmartAccountTransactionSimulationFailed` or the `error` of an `OZTransactionResult`, never as `code` of an exception; see [Contract error codes](#contract-error-codes).

### Exceptions with fields

| Exception | Fields |
|---|---|
| `SmartAccountWalletCodeNotAccepted` | `String? contractId`; `String? actualWasmHash`, the code the account runs, lowercase, `null` for no WASM code; `List<String> acceptedWasmHashes`, the list the check applied |
| `SmartAccountWalletProvenanceUnverified` | `String? contractId`; `SmartAccountWalletProvenanceReason? reason` |
| `SmartAccountWalletOwnershipUnverified` | `String? contractId`; `String? credentialId`, the checked passkey |
| `SmartAccountWalletIndexerBehind` | `String? contractId`; `int? indexedThroughLedger`; `int? latestLedger` |
| `SmartAccountTransactionSimulationFailed` | `List<String> diagnosticEventsXdr`, the base64 diagnostic events in emission order; `ReportedContractError? reportedContractError`, the contract error the SDK selects from the simulation, a heuristic choice with `code`, `provenance`, and `contractId` |

An instance from the plain constructor, as `wrapError` and `simulationFailed` build it, carries `null` fields and an empty list. This constructor sets the fields of a simulation failure:

```dart
SmartAccountTransactionSimulationFailed.withSimulationData(
  String message, {
  required List<String> diagnosticEventsXdr,
  required ReportedContractError? reportedContractError,
  Object? cause,
})
```

### SmartAccountWalletProvenanceReason

Why a connect could not verify a wallet's creation (2006). Log it: most causes lie in your configuration or in a server, and the user cannot remove them.

| Reason | Meaning | What to do |
|---|---|---|
| `notDerivedAddress` | The named contract is neither derived from the passkey for an accepted deployer nor the wallet of its credential. The passkey was added later, or a deployer is missing in `acceptedDeployers`. | List the deployer ([Deployers, verifier, and policy sets](trust-and-deployment.md#deployers-verifier-and-policy-sets)). For an added passkey, see [Connect an added passkey on another device](guide.md#connect-an-added-passkey-on-another-device). |
| `birthBuildNotAccepted` | The wallet was created with a build outside `acceptedBirthWasmHashes`. | If your app created wallets with this build, list it ([Accepted account builds](trust-and-deployment.md#accepted-account-builds)). |
| `birthProfileMismatch` | The creation used another deployer, salt, or constructor, or a `CreateContract` (v1) operation. | List the deployer in `acceptedDeployers` or the policy set in `acceptedPolicySets`. A wallet created in another way opens only [by its address](guide.md#connect-by-address-without-a-passkey). |
| `creationHashUnknown` | No stored creation hash leads to a creation of the wallet, and no indexer is configured. | Set `indexerUrl`. |
| `creationHistoryUnavailable` | Neither the RPC nor Horizon holds the creation transaction. | Set `horizonUrl` to a server with the full history. |
| `notTopLevelCreation` | The creation transaction that the indexer names succeeded but holds no top-level operation that creates the wallet, for example because a contract call created it. | Open the wallet [by its address](guide.md#connect-by-address-without-a-passkey). |
| `indexerMalformed` | The indexer answer is no valid schema-2 answer. | Use an indexer that answers in the schema the kit reads, or report it to the indexer's operator. |
| `indexerReducerErrors` | The indexer reports reducer errors and does not list the wallet, without being behind. | Report it to the operator of that server, or use another server. |
| `indexerTargetIncomplete` | The indexer's entry for the wallet lacks a creation fact or is not marked complete, or the wallet lies beyond the indexed ledgers. | As above. |
| `indexerTargetDuplicate` | The indexer lists the wallet more than once. | As above. |
| `indexerTargetMissing` | A current indexer answer does not list the wallet. | As above. |
| `claimMismatch` | The claimed creation transaction, the one that the stored hash or the indexer names, has another hash, failed, or holds another ledger, build, or number of creations. | As above. |
| `historyUndecodable` | The creation transaction cannot be decoded. | As above. |

`bool isPermanent` is `true` for `notTopLevelCreation`, `creationHashUnknown`, `creationHistoryUnavailable`, and `indexerTargetMissing`: with this device's records and the configured sources, another try gives the same result, and [`deleteCredential`](#deletecredential) then deletes the credential. A changed configuration, such as a full-history `horizonUrl` for `creationHistoryUnavailable`, can change it. For the other reasons, another try can succeed once the cause in the table is removed.

### Contract error codes

```dart
class OZContractErrorCodes {
  static const int contextRuleNotFound = 3000;
  // ... one constant per SmartAccountError code, through selfDelegatedSigner = 3018
  static OZContractError? decode(int code);
  static OZContractError? decodeFromSimulationException(
    SmartAccountTransactionSimulationFailed exception,
  );
  static OZContractError? decodeFromMessage(String? message);
}

class OZContractError {
  const OZContractError(int code, String contract, String name);
  final int code;
  final String contract;
  final String name;
}
```

The error codes of the smart account, WebAuthn verifier, and policy contracts. `decode` names a known code; `decodeFromSimulationException` names the `reportedContractError` of a simulation failure; `decodeFromMessage` names the first known `Error(Contract, #N)` in a message, such as the `error` of an `OZTransactionResult`. Each returns `null` for an unknown code. `contract` names the contract's error enum, because variant names repeat across the policies.

| Contract enum | Codes | Variants |
|---|---|---|
| `SmartAccountError` | 3000, 3002 to 3018 | `ContextRuleNotFound`, `UnvalidatedContext`, `ExternalVerificationFailed`, `NoSignersAndPolicies`, `PastValidUntil`, `SignerNotFound`, `DuplicateSigner`, `PolicyNotFound`, `DuplicatePolicy`, `TooManySigners`, `TooManyPolicies`, `MathOverflow`, `KeyDataTooLarge`, `ContextRuleIdsLengthMismatch`, `NameTooLong`, `UnauthorizedSigner`, `DelegatedSignerIsContextContract`, `SelfDelegatedSigner` |
| `WebAuthnError` | 3110 to 3119 | `SignaturePayloadInvalid`, `ClientDataTooLong`, `JsonParseError`, `TypeFieldInvalid`, `ChallengeInvalid`, `AuthDataFormatInvalid`, `PresentBitNotSet`, `VerifiedBitNotSet`, `BackupEligibilityAndStateNotSet`, `KeyDataInvalid` |
| `SimpleThresholdError` | 3200 to 3203 | `SmartAccountNotInstalled`, `InvalidThreshold`, `NotAllowed`, `AlreadyInstalled` |
| `WeightedThresholdError` | 3210 to 3214 | `SmartAccountNotInstalled`, `InvalidThreshold`, `MathOverflow`, `NotAllowed`, `AlreadyInstalled` |
| `SpendingLimitError` | 3220 to 3227 | `SmartAccountNotInstalled`, `SpendingLimitExceeded`, `InvalidLimitOrPeriod`, `NotAllowed`, `HistoryCapacityExceeded`, `AlreadyInstalled`, `LessThanZero`, `OnlyCallContractAllowed` |

The constants of `OZContractErrorCodes` cover `SmartAccountError`, named in lower camel case, such as `unauthorizedSigner` (3016).

## Constants

| Constant | Value | Meaning |
|---|---|---|
| `SmartAccountConstants.ed25519PublicKeySize` | 32 | Bytes of an Ed25519 public key |
| `SmartAccountConstants.ed25519SecretSeedSize` | 32 | Bytes of an Ed25519 seed |
| `SmartAccountConstants.ed25519SignatureSize` | 64 | Bytes of an Ed25519 signature |
| `SmartAccountConstants.secp256r1PublicKeySize` | 65 | Bytes of an uncompressed P-256 public key |
| `SmartAccountConstants.uncompressedPubkeyPrefix` | `0x04` | First byte of an uncompressed public key |
| `OZConstants.defaultSessionExpiryMs` | 604800000 | Default `sessionExpiryMs` (7 days) |
| `OZConstants.defaultTimeoutSeconds` | 30 | Default `timeoutInSeconds` |
| `OZConstants.defaultIndexerTimeoutMs` | 10000 | Request timeout of the kit's indexer client |
| `OZConstants.defaultRelayerTimeoutMs` | 360000 | Request timeout of the kit's relayer client (6 minutes) |
| `OZConstants.maxIndexerConnectTimeoutMs` | 10000 | Upper bound of the indexer connect timeout |
| `OZConstants.maxRelayerConnectTimeoutMs` | 30000 | Upper bound of the relayer connect timeout |
| `OZConstants.maxIndexerResponseBytes` | 1048576 | Longest indexer response body, in UTF-16 code units (`String.length`), that the client accepts after the download |
| `OZConstants.maxRelayerResponseBytes` | 262144 | Longest relayer response body, in UTF-16 code units (`String.length`), that the client accepts after the download |
| `OZConstants.friendbotReserveXlm` | 5 | XLM that `fundWallet` holds back from the transfer in addition to its estimated fee |
| `OZConstants.rpcVisibilityPollIntervalMs` | 1500 | Poll interval while `autoFund` waits for the new wallet |
| `OZConstants.rpcVisibilityTimeoutSeconds` | 45 | How long `autoFund` waits for the new wallet |
| `OZConstants.maxSigners` | 15 | Signers per context rule |
| `OZConstants.maxPolicies` | 5 | Policies per context rule |
| `OZConstants.maxNameSize` | 20 | UTF-8 bytes of a context rule name |
| `OZConstants.maxExternalKeySize` | 256 | Bytes of an External signer's key data |
| `OZConstants.clientNameHeader`, `clientVersionHeader`, `clientName` | `'X-Client-Name'`, `'X-Client-Version'`, `'flutter-stellar-sdk'` | Headers the relayer client sends |

## WebAuthn providers

The kit runs passkey prompts through a `WebAuthnProvider`, set as `config.webauthnProvider`. The platform pages show the setup for [Android](webauthn-android.md), [iOS](webauthn-ios.md), and [the web](webauthn-web.md).

### WebAuthnProvider

```dart
abstract class WebAuthnProvider {
  const WebAuthnProvider();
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

To write your own provider, pass `challenge` to the platform unchanged; for a signature it carries the auth digest. Throw a `WebAuthnException` on failure and `WebAuthnCancelled` when the user dismisses the prompt; the kit passes them through ([Errors](#errors)).

### PlatformWebAuthnProvider

```dart
PlatformWebAuthnProvider({
  required String rpId,
  required String rpName,
  int timeout = WebAuthnProvider.defaultTimeoutMs,
  String? authenticatorAttachment,
  MethodChannel? methodChannel,
})
```

The provider for Android and iOS, through the SDK's platform plugin: Credential Manager on Android, AuthenticationServices on iOS. `rpId` is the passkeys' relying party domain, `rpName` the relying party name that Android sends with a registration and iOS does not send, `timeout` in milliseconds. `authenticatorAttachment` (`'platform'` or `'cross-platform'`) applies on Android. `methodChannel` replaces the plugin channel `com.soneso.stellar_flutter_sdk/smartaccount/webauthn`, for tests or your own native code. Call it from the root isolate.

### BrowserWebAuthnProvider

```dart
BrowserWebAuthnProvider({
  required String rpId,
  required String rpName,
  int timeoutMs = WebAuthnProvider.defaultTimeoutMs,
})
```

The provider for Flutter web, through `navigator.credentials`. It requests ES256 keys and checks the registered key on the P-256 curve; a key that fails throws `WebAuthnRegistrationFailed`. A `NotAllowedError` of the browser, which a canceled prompt raises, becomes `WebAuthnCancelled`. On other platforms the class compiles, and its methods throw `UnsupportedError`.

### WebAuthn types

```dart
class WebAuthnRegistrationResult {
  final Uint8List credentialId;
  final Uint8List publicKey;
  final Uint8List attestationObject;
  final List<String>? transports;
  final String? deviceType;
  final bool? backedUp;
}

class WebAuthnAuthenticationResult {
  final Uint8List credentialId;
  final Uint8List authenticatorData;
  final Uint8List clientDataJSON;
  final Uint8List signature;
}

class WebAuthnAllowCredential {
  const WebAuthnAllowCredential({required Uint8List id, List<String>? transports});
  final Uint8List id;
  final List<String>? transports;
  static WebAuthnAllowCredential fromId(Uint8List id);
  static List<WebAuthnAllowCredential> fromIds(List<Uint8List> ids);
}
```

`WebAuthnRegistrationResult.publicKey` is the 65-byte uncompressed key; when it is empty, the kit reads the key from `attestationObject` ([`extractPublicKeyFromRegistration`](#smartaccountutils)). `deviceType` is `singleDevice` or `multiDevice`. `WebAuthnAuthenticationResult.signature` is the DER signature; the kit converts it to 64-byte low-S form. `WebAuthnAllowCredential` limits a prompt to a credential, with optional transport hints.

## Storage and wallet adapters

### OZStorageAdapter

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

Stores the credentials and the one session. A custom adapter follows these rules:

- `save` inserts or replaces; `delete` removes one credential and leaves the session, while `clear` of the built-in adapters also removes the session; `delete` of a missing credential does nothing; `update` of a missing credential throws `SmartAccountCredentialNotFound`.
- Store and return every field of `OZStoredCredential` unchanged. `deploymentStatus`, `contextRuleId`, and `birthWasmHash` record the approvals of this device, which let a connect skip the creation check; only your app may write them ([Storage holds the approvals](trust-and-deployment.md#storage-holds-the-approvals)).
- `getSession` returns an expired session too; the restore handles it as [`connectWallet`](#connectwallet) describes.
- A stored entry that cannot be decoded throws `SmartAccountStorageReadFailed` (8001) from the reads.
- Calls from one isolate may overlap; serialize them where the store needs it.

| Adapter | Platform | Storage |
|---|---|---|
| `OZInMemoryStorageAdapter()` | All | Memory of the isolate, lost on restart. The default; for tests and development. All instances compare equal. |
| `OZPlatformStorageAdapter({MethodChannel? methodChannel})` | Android, iOS | The platform's secure storage through the SDK plugin; see the [Android](webauthn-android.md#storage) and [iOS](webauthn-ios.md#storage) pages. `methodChannel` replaces the plugin channel `com.soneso.stellar_flutter_sdk/smartaccount/storage`, for tests or your own native code. |
| `OZIndexedDBStorageAdapter({String dbName = defaultDbName})` | Web | IndexedDB, unencrypted. `Future<void> close()` closes the connection, and the next operation reopens it; `Future<void> deleteDatabase({String? name})` closes it and deletes the database `name`, by default `dbName`. Constants `defaultDbName` (`'stellar_smart_account'`) and `dbVersion` (1). |
| `OZLocalStorageAdapter({String keyPrefix = defaultKeyPrefix})` | Web | `localStorage`, unencrypted, about 5 MB per origin. Constant `defaultKeyPrefix` (`'stellar_sa_'`). |

The web adapters compile on every platform; elsewhere their storage operations throw `UnsupportedError`. [Storage on the web](webauthn-web.md#storage) compares them.

### OZStoredCredential

```dart
class OZStoredCredential {
  OZStoredCredential({
    required String credentialId,
    required Uint8List publicKey,
    String? contractId,
    OZCredentialDeploymentStatus deploymentStatus =
        OZCredentialDeploymentStatus.pending,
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
  OZStoredCredential copyWith({...});
  OZStoredCredential applyUpdate(OZStoredCredentialUpdate updates);
}
```

A stored passkey credential; each parameter is a field of the same name, and `createdAt` defaults to the current time in milliseconds.

| Field | Description |
|---|---|
| `credentialId` | Base64URL credential ID. |
| `publicKey` | The 65-byte uncompressed P-256 key. |
| `contractId` | The passkey's wallet. |
| `deploymentStatus` | `pending`, `failed`, `deployed`, or `occupied`; see [Credential management](#credential-management). |
| `deploymentError` | Why the status is `failed`, `pending` after an error, or `occupied`. |
| `deploymentTransactionHash` | The hash of the creation or addition transaction. |
| `contextRuleId` | The rule that holds a passkey added to the wallet; `null` for the passkey that created it. |
| `birthWasmHash` | The build the wallet was created with, set when this device approved the wallet. |
| `nickname`, `isPrimary`, `createdAt`, `lastUsedAt`, `transports`, `deviceType`, `backedUp` | Metadata for the app and the passkey prompt. |

`copyWith` takes every field as an optional parameter and keeps a field for a `null` argument. Each nullable field has a flag named `set` plus the field name, such as `setContextRuleId`, that clears the field together with `null`.

### OZStoredCredentialUpdate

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

A partial update for `OZStorageAdapter.update`: each non-null field replaces the stored one. To clear a field, `save` a whole credential.

### OZStoredSession

```dart
class OZStoredSession {
  const OZStoredSession({
    required String credentialId,
    required String contractId,
    required int connectedAt,
    required int expiresAt,
  });
  bool get isExpired;
}
```

The session a restore reads. Times are milliseconds since the epoch; `isExpired` compares `expiresAt` with the current time.

### OZExternalWalletAdapter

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

Connects a wallet app that signs for Stellar-account signers; set it as `config.externalWallet`. `signAuthEntry` receives a base64 `HashIDPreimage` and returns the base64 Ed25519 signature of 64 bytes over SHA-256 of the decoded bytes. A signature over other bytes fails the simulation after signing.

```dart
class OZConnectedWallet {
  final String address;     // G...
  final String walletId;
  final String walletName;
}

class OZSignAuthEntryOptions {
  const OZSignAuthEntryOptions({String? networkPassphrase, String? address});
}

class OZSignAuthEntryResult {
  const OZSignAuthEntryResult({required String signedAuthEntry, String? signerAddress});
  final String signedAuthEntry;
  final String? signerAddress;
}
```

`OZSignAuthEntryResult.signedAuthEntry` is the base64 signature; `signerAddress` is the signing address, or `null` when the wallet does not report it.

## Indexer client

The indexer maps a passkey's credential ID or a signer address to the smart accounts that hold it. A connect uses it to find a wallet's creation transaction. The addresses it returns are unverified until a connect to one succeeds. `kit.indexerClient` is the kit's client.

```dart
OZIndexerClient(String indexerUrl, {Duration? timeout})
static OZIndexerClient? forNetwork(String networkPassphrase, {Duration? timeout})
static String? getDefaultUrl(String networkPassphrase)
static Map<String, String> get defaultIndexerUrls
```

The constructor takes an `https://` URL, or `http://` on `localhost`, `127.0.0.1`, or `[::1]`, and throws `SmartAccountInvalidConfig` (1001) for any other. `timeout` defaults to 10 seconds. `forNetwork` and `getDefaultUrl` use the default URL of the network, and return `null` for a network without one. The defaults:

| Network | URL |
|---|---|
| Testnet | `https://testnet.mercurydata.app/rest/smart-account-indexer` |
| Mainnet | `https://mainnet.mercurydata.app/rest/smart-account-indexer` |

### Methods

Every method except `close` takes `dio.CancelToken? cancelToken`. The lookups throw `SmartAccountIndexerRequestFailed` (10001) for a network error, a non-2xx status, an answer they cannot decode, or a cancellation (`Request cancelled`), and `SmartAccountIndexerTimeout` (10002) after the timeout.

| Method | Description |
|---|---|
| `Future<OZCredentialLookupResponse> lookupByCredentialId(String credentialId, {...})` | The contracts that hold the passkey, for an ID in Base64URL or standard Base64, padded or not. Throws `SmartAccountInvalidInput` before any request for an empty or undecodable ID, and 10001 for an answer that is no valid schema-2 answer for the credential. |
| `Future<OZAddressLookupResponse> lookupByAddress(String address, {...})` | The contracts that hold the `G...` or `C...` address as a signer. Throws `SmartAccountInvalidAddress` for another address. |
| `Future<OZContractDetailsResponse> getContract(String contractId, {...})` | A contract's summary and context rules. Throws `SmartAccountInvalidAddress` for an address that is not `C...`. |
| `Future<OZIndexerStatsResponse> getStats({...})` | The indexer's statistics. |
| `Future<bool> isHealthy({...})` | `true` when the indexer answers with status `ok`; `false` for every failure. Never throws. |
| `Future<void> close()` | Closes the HTTP client; `kit.close()` calls it. |

### Response types

Every type has `fromJson` and `toJson`.

| Type | Fields |
|---|---|
| `OZCredentialLookupResponse` | `String credentialId` (hex), `List<OZIndexedContractSummary> contracts`, `int count`, `int schema` (2), `bool complete`, `int indexedThroughLedger`, `List<String>? incompleteReasons` (`reducer_errors`, `index_behind`) |
| `OZAddressLookupResponse` | `String signerAddress`, `List<OZIndexedContractSummary> contracts`, `int count` |
| `OZContractDetailsResponse` | `String contractId`, `OZIndexedContractSummary summary`, `List<OZIndexedContextRule> contextRules` |
| `OZIndexedContextRule` | `int contextRuleId`, `List<OZIndexedSigner> signers`, `List<OZIndexedPolicy> policies` |
| `OZIndexedSigner` | `String signerType` (`External`, `Delegated`, or `Native`), `String? signerAddress` for a Delegated signer, `String? credentialId` (hex) for an External one |
| `OZIndexedPolicy` | `String policyAddress`, `Object? installParams` as the indexer reports it |
| `OZIndexerStatsResponse` | `OZIndexerStats stats` |
| `OZIndexerStats` | `int totalEvents`, `int uniqueContracts`, `int uniqueCredentials`, `int firstLedger`, `int lastLedger`, `List<OZEventTypeCount> eventTypes` |
| `OZEventTypeCount` | `String eventType`, `int count` |
| `OZIndexerHealthCheckResponse` | `String status` |

`OZIndexedContractSummary` describes one contract:

| Field | Description |
|---|---|
| `String contractId` | The contract. |
| `int contextRuleCount`, `externalSignerCount`, `delegatedSignerCount`, `nativeSignerCount` | Counts of rules and signers by kind. |
| `int firstSeenLedger`, `lastSeenLedger` | The ledgers of the first and the latest activity the indexer saw. |
| `List<int> contextRuleIds` | The rule IDs, expired rules included. |
| `String? birthWasmHash` | The build the contract was created with. |
| `String? creationTransactionHash`, `int? creationLedger` | The creation transaction and its ledger. |
| `String? currentWasmHash` | The build the contract runs, as the indexer read it. |
| `bool? derivedAddress` | Whether the address derives from the indexer's deployer and the credential. |
| `bool? collision` | Whether derived and other candidates appear in the same answer. |
| `bool? incomplete`, `List<String>? incompleteReasons` | Whether a fact about the contract is missing, and why. |

The fields after `contextRuleIds` are `null` when the indexer does not report them.

## Relayer client

The relayer submits wallet transactions and pays their fees. The kit sends through it when `relayerUrl` is set ([Submission method](#submission-method)); `kit.relayerClient` is the kit's client.

```dart
OZRelayerClient(String relayerUrl, {Duration? timeout})
```

The constructor takes an `https://` URL, or `http://` on `localhost`, `127.0.0.1`, or `[::1]`, and throws `SmartAccountInvalidConfig` (1001) for any other. `timeout` is the default request timeout; the kit's client uses 6 minutes.

`send` and `sendXdr` return every failure of the request, a cancellation included, in the response. Both take `int? perRequestTimeoutMs` and `dio.CancelToken? cancelToken`.

#### send

```dart
Future<OZRelayerResponse> send(
  XdrHostFunction hostFunction,
  List<XdrSorobanAuthorizationEntry> authEntries, {
  int? perRequestTimeoutMs,
  dio.CancelToken? cancelToken,
})
```

Sends a host function and its signed authorization entries; the relayer builds, pays, and submits the transaction.

#### sendXdr

```dart
Future<OZRelayerResponse> sendXdr(
  XdrTransactionEnvelope transactionEnvelope, {
  int? perRequestTimeoutMs,
  dio.CancelToken? cancelToken,
})
```

Sends a signed transaction, which the relayer wraps in a fee bump.

#### close

```dart
Future<void> close()
```

Closes the HTTP client; `kit.close()` calls it.

### OZRelayerResponse

| Field | Description |
|---|---|
| `bool success` | Whether the relayer reports success. |
| `String? transactionId` | The relayer's ID for the transaction. |
| `String? hash` | The transaction hash. |
| `String? status` | The relayer's status, such as `PENDING` or `SUCCESS`. |
| `String? error` | The error message; `'Request cancelled'` for a cancellation. |
| `String? errorCode` | The code the relayer reports, such as a value of `OZRelayerErrorCodes`; `OZRelayerErrorCodes.timeout` for a client timeout, `null` for a cancellation. |
| `Object? details` | Further error details from the relayer. |

`OZRelayerErrorCodes` holds the codes as string constants whose values equal their names in upper snake case: `invalidParams`, `invalidXdr`, `poolCapacity`, `simulationFailed`, `onchainFailed`, `invalidTimeBounds`, `feeLimitExceeded`, `unauthorized`, and `timeout`.

## Auth helpers

The kit signs authorization entries itself. These helpers serve apps that build or sign entries by hand.

```dart
enum OZAuthDigestScheme { legacyConcat, preimageV1 }

class OZEntryAuthDigest {
  final Uint8List signaturePayload;
  final Uint8List authDigest;
  final List<XdrSCVal> delegatedAuthArgs;
}
```

`OZAuthDigestScheme` is the digest that a build's `__check_auth` checks, selected per build through `authDigestSchemes` ([Accepted account builds](trust-and-deployment.md#accepted-account-builds)):

| Scheme | Builds | Digest |
|---|---|---|
| `legacyConcat` | stellar-accounts 0.7 | `SHA-256(signaturePayload || XDR(Vec<U32> contextRuleIds))` |
| `preimageV1` | stellar-accounts 0.8.0 | `SHA-256(XDR(AuthDigestPreimage))`, a map of `account`, `context_rule_ids`, and `signature_payload` |

### OZSmartAccountAuth

| Member | Description |
|---|---|
| `static Future<OZEntryAuthDigest> computeEntryAuthDigest(XdrSorobanAuthorizationEntry entry, int expirationLedger, String networkPassphrase, List<int> contextRuleIds, OZAuthDigestScheme scheme)` | The entry's signature payload, the digest that passkeys and Ed25519 keys sign, and the `__check_auth` arguments that Delegated signers authorize. A signature over the digest of the wrong scheme fails in the contract. |
| `static Future<Uint8List> buildAuthPayloadHash(XdrSorobanAuthorizationEntry entry, int expirationLedger, String networkPassphrase)` | The signature payload of an entry with `ADDRESS` or `ADDRESS_V2` credentials; the arm selects the preimage type. Other arms throw. |
| `static Future<Uint8List> buildSourceAccountAuthPayloadHash(XdrSorobanAuthorizationEntry entry, XdrSCAddress address, XdrInt64 nonce, int expirationLedger, String networkPassphrase, {bool useUpgradedAuth = true})` | The signature payload for an entry with source-account credentials that you convert to address credentials with these values; `useUpgradedAuth` selects `ADDRESS_V2` or `ADDRESS`. |
| `static Future<XdrSorobanAuthorizationEntry> signAuthEntry({required XdrSorobanAuthorizationEntry entry, required OZSmartAccountSigner signer, required OZSmartAccountSignature signature, required int expirationLedger, List<int> contextRuleIds = const <int>[]})` | Returns a copy of the entry with `signature` added to its signature map and the signature expiration set to `expirationLedger`. A non-empty `contextRuleIds` replaces the IDs in the payload. It signs nothing. |
| `static XdrSorobanAuthorizationEntry addRawSignatureMapEntry({required XdrSorobanAuthorizationEntry entry, required XdrSCVal signerKey, required XdrSCVal signatureValue, List<int> contextRuleIds = const <int>[]})` | Adds a raw key and value to the signature map, such as the empty placeholder of a Delegated signer. The key must be a Delegated or External signer key. |
| `static Future<Uint8List> buildAuthDigest(Uint8List signaturePayload, List<int> contextRuleIds)` | Deprecated: the `legacyConcat` digest only. Use `computeEntryAuthDigest`. |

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

The `AuthPayload` that an entry of the smart account carries as its signature: the rule IDs and a map from signer to signature bytes. `read` accepts a void value (an empty payload) or a map; `write` encodes the map in the key order of the Soroban host; `upsertSigner` adds or replaces a signature in `signers` in place; `signerFromScVal` decodes a signer key.

## Builders

### OZContextRuleType

```dart
sealed class OZContextRuleType {
  XdrSCVal toScVal();
}
final class OZContextRuleTypeDefault extends OZContextRuleType {
  const OZContextRuleTypeDefault();
}
final class OZContextRuleTypeCallContract extends OZContextRuleType {
  const OZContextRuleTypeCallContract(String contractAddress);
}
final class OZContextRuleTypeCreateContract extends OZContextRuleType {
  OZContextRuleTypeCreateContract(Uint8List wasmHash);
}
final class OZContextRuleTypeCreateContractExternalRef extends OZContextRuleType {
  const OZContextRuleTypeCreateContractExternalRef(String owner, String tag);
}
```

The operations a context rule covers. Each constructor parameter is a field of the same name.

| Type | Covers | `toString()` |
|---|---|---|
| `OZContextRuleTypeDefault` | Every operation | `Default` |
| `OZContextRuleTypeCallContract` | Calls of the contract `contractAddress` | `CallContract:<address>` |
| `OZContextRuleTypeCreateContract` | Deployments of the 32-byte WASM hash `wasmHash` | `CreateContract:<hash in lowercase hex>` |
| `OZContextRuleTypeCreateContractExternalRef` | Deployments from the executable that the contract `owner` stores under `tag` (CAP-85) | `CreateContractExternalRef:<owner>:<tag>` |

Rule resolution throws `SmartAccountInvalidInput` during signing for the deployment of a Stellar Asset Contract, which no rule type covers.

### OZBuilders

| Member | Description |
|---|---|
| `static OZContextRuleType createDefaultContextType()` | `OZContextRuleTypeDefault`. |
| `static OZContextRuleType createCallContractContextType(String contractAddress)` | `OZContextRuleTypeCallContract`; throws `SmartAccountInvalidAddress` for an address that is not `C...`. |
| `static OZContextRuleType createCreateContractContextTypeFromHex(String wasmHashHex)` | `OZContextRuleTypeCreateContract` from 64 hex characters, optionally with `0x`. |
| `static OZContextRuleType createCreateContractContextTypeFromBytes(Uint8List wasmHash)` | `OZContextRuleTypeCreateContract` from 32 bytes. |
| `static OZContextRuleType createCreateContractExternalRefContextType(String owner, String tag)` | `OZContextRuleTypeCreateContractExternalRef`; throws `SmartAccountInvalidAddress` for an `owner` that is not `C...`. |
| `static List<OZSmartAccountSigner> collectUniqueSignersFromRules(List<OZParsedContextRule> rules)` | The signers of all rules, each once, in first-seen order. |

The hash builders throw `SmartAccountInvalidInput` for a hash that is not 32 bytes.

### OZParsedContextRule

```dart
class OZParsedContextRule {
  final int id;
  final OZContextRuleType contextType;
  final String name;
  final List<OZSmartAccountSigner> signers;
  final List<int> signerIds;
  final List<String> policies;
  final List<int> policyIds;
  final int? validUntil;
}
```

A rule as [`listContextRules`](#context-rule-read-methods) returns it. `signerIds` holds the on-chain ID of each signer at the same position, `policyIds` that of each policy address. `validUntil` is the last ledger at which the rule applies, `null` for a rule without expiration.

### OZSmartAccountBuilders

| Member | Description |
|---|---|
| `static OZDelegatedSigner createDelegatedSigner(String publicKey)` | A Delegated signer for a `G...` or `C...` address. |
| `static OZExternalSigner createExternalSigner(String verifierAddress, Uint8List keyData)` | An External signer. |
| `static OZExternalSigner createWebAuthnSigner({required String webauthnVerifierAddress, required Uint8List publicKey, required Uint8List credentialId})` | A passkey signer: `keyData` is the public key followed by the credential ID. |
| `static OZExternalSigner createEd25519Signer({required String ed25519VerifierAddress, required Uint8List publicKey})` | An Ed25519 signer. |
| `static Uint8List? getCredentialIdFromSigner(OZSmartAccountSigner signer)` | The key data after its first 65 bytes, the credential ID of a passkey signer; `null` for a Delegated signer and for key data of at most 65 bytes. |
| `static String? getCredentialIdStringFromSigner(OZSmartAccountSigner signer)` | The same as Base64URL without padding. |
| `static Uint8List? getPublicKeyFromSigner(OZSmartAccountSigner signer)` | The first 65 bytes of key data longer than 65 bytes, the public key of a passkey signer; otherwise `null`. |
| `static bool isDelegatedSigner(OZSmartAccountSigner signer)`, `isExternalSigner(...)` | The signer's kind. |
| `static bool signerMatchesCredential(OZSmartAccountSigner signer, Uint8List credentialId)` | Whether a passkey signer has this credential ID. |
| `static bool signerMatchesCredentialId(OZSmartAccountSigner signer, String credentialId)` | The same for an ID in Base64URL or standard Base64, padded or not. `false` for an empty ID, wrong padding, or an ID that does not decode. |
| `static bool signerMatchesAddress(OZSmartAccountSigner signer, String address)` | Whether a Delegated signer has this address. |
| `static bool signersEqual(OZSmartAccountSigner a, OZSmartAccountSigner b)` | Whether both are the same signer. |
| `static String getSignerKey(OZSmartAccountSigner signer)` | The signer's `uniqueKey`. |
| `static List<OZSmartAccountSigner> collectUniqueSigners(List<OZSmartAccountSigner> signers)` | The signers, each once, in first-seen order. |

The credential and public key helpers read this layout from any External signer without checking the verifier. Compare `verifierAddress` with your WebAuthn verifier to tell a passkey from another External signer. The signer builders throw as the constructors of [OZDelegatedSigner and OZExternalSigner](#ozsmartaccountsigner) do.

## Utilities

### SmartAccountUtils

| Member | Description |
|---|---|
| `static Uint8List normalizeSignature(Uint8List derSignature)` | Converts a DER P-256 signature to 64 bytes `r || s` with low S. Throws `SmartAccountInvalidInput` for malformed DER. |
| `static Uint8List extractPublicKeyFromRegistration({Uint8List? publicKey, Uint8List? authenticatorData, Uint8List? attestationObject})` | The 65-byte key of a registration: a non-empty `publicKey` (65 bytes or a P-256 SubjectPublicKeyInfo), else the COSE key in `authenticatorData`, else in the `authData` of `attestationObject`. The first source that is given decides; without any source, or for a key that is no P-256 point, it throws `SmartAccountInvalidInput`. |
| `static Uint8List getContractSalt(Uint8List credentialId)` | `SHA-256(credentialId)`, the salt of the wallet address. |
| `static String deriveContractAddress({required Uint8List credentialId, required String deployerPublicKey, required String networkPassphrase})` | The wallet address that a deployer (`G...`) creates for a credential on a network. Use it to show a wallet's address before the deployment; a derived address has passed no connect check. |

## Signer and signature types

### OZSmartAccountSigner

```dart
sealed class OZSmartAccountSigner {
  XdrSCVal toScVal();
  String get uniqueKey;
}

final class OZDelegatedSigner extends OZSmartAccountSigner {
  OZDelegatedSigner(String address);
  final String address;
}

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

A signer of a context rule ([Signers](onboarding.md#signers)). Both classes compare by value and serve as map keys, as in `signerWeights`.

| Class | On chain | `uniqueKey` | Constructor throws |
|---|---|---|---|
| `OZDelegatedSigner` | `Delegated(address)`: a Stellar account that authorizes with `require_auth` | `delegated:<address>` | `SmartAccountInvalidAddress` for an address that is neither `G...` nor `C...` |
| `OZExternalSigner` | `External(verifierAddress, keyData)`: a key that the verifier contract checks | `external:<verifier>:<keyData in lowercase hex>` | `SmartAccountInvalidAddress` for a verifier that is not `C...`; `SmartAccountInvalidInput` for empty `keyData` |

`OZExternalSigner.webAuthn` builds `keyData` from a 65-byte public key starting with `0x04` and a non-empty credential ID; `OZExternalSigner.ed25519` from a 32-byte public key. They throw `SmartAccountInvalidInput` for other lengths.

### OZSelectedSigner

```dart
sealed class OZSelectedSigner
final class OZSelectedSignerPasskey extends OZSelectedSigner {
  const OZSelectedSignerPasskey({
    String? credentialId,
    Uint8List? credentialIdBytes,
    Uint8List? keyData,
    List<String>? transports,
  });
}
final class OZSelectedSignerWallet extends OZSelectedSigner {
  const OZSelectedSignerWallet(String address);
}
final class OZSelectedSignerEd25519 extends OZSelectedSigner {
  const OZSelectedSignerEd25519({
    required String verifierAddress,
    required Uint8List publicKey,
  });
}
```

A signer of a [`selectedSigners`](#signer-selection) list. Each parameter is a field of the same name.

| Class | Identifies | Signing source |
|---|---|---|
| `OZSelectedSignerPasskey` | A passkey. `keyData`, required, is its public key followed by its credential ID. `credentialIdBytes` limits the prompt to this passkey; without it the prompt offers any passkey and ignores `transports`. `credentialId`, the Base64URL form, names the stored credential whose `lastUsedAt` the kit updates after signing. | One prompt of `config.webauthnProvider` for each authorization entry of the wallet |
| `OZSelectedSignerWallet` | A Delegated signer with this `G...` address | [`kit.externalSigners`](#external-signer-management) |
| `OZSelectedSignerEd25519` | The External signer of this Ed25519 verifier and 32-byte public key | [`kit.externalSigners`](#external-signer-management) |

### Signatures

```dart
sealed class OZSmartAccountSignature {
  XdrSCVal toScVal();
  Uint8List toAuthPayloadBytes();
}
final class OZWebAuthnSignature extends OZSmartAccountSignature {
  OZWebAuthnSignature({
    required Uint8List authenticatorData,
    required Uint8List clientData,
    required Uint8List signature,
  });
}
final class OZEd25519Signature extends OZSmartAccountSignature {
  OZEd25519Signature({required Uint8List publicKey, required Uint8List signature});
}
final class OZPolicySignature extends OZSmartAccountSignature {
  static const OZPolicySignature instance;
}
```

A signature for [`OZSmartAccountAuth.signAuthEntry`](#ozsmartaccountauth). Each constructor parameter is a field of the same name. `toAuthPayloadBytes()` returns the bytes the signature map of the payload holds.

| Class | Content | `toAuthPayloadBytes()` |
|---|---|---|
| `OZWebAuthnSignature` | A passkey signature; `signature` is 64 bytes `r || s`, else the constructor throws `SmartAccountInvalidInput`. Pass it in the low-S form that `normalizeSignature` returns. | The XDR of the map `authenticator_data`, `client_data`, `signature` |
| `OZEd25519Signature` | A 32-byte public key and a 64-byte signature, else `SmartAccountInvalidInput` | The 64 signature bytes alone; the public key stays local |
| `OZPolicySignature.instance` | No signature: the rule's policies decide | The XDR of an empty map |

## Support another smart-account contract

To support a smart-account contract other than OpenZeppelin's, build on the `core` layer. The package holds two layers, `core` and `oz`, and `import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart'` imports both. `core` (`lib/src/smartaccount/core/`) holds the parts that depend on no contract:

- The passkey prompt: `WebAuthnProvider` with `WebAuthnRegistrationResult` and `WebAuthnAuthenticationResult`, the providers `PlatformWebAuthnProvider` and `BrowserWebAuthnProvider`, and `WebAuthnAllowCredential`.
- `SmartAccountUtils`: signature normalization, public key extraction from a registration, and the derivation of a contract salt and address.
- The error catalog: `SmartAccountException` and its codes in `SmartAccountErrorCode`. [Errors](#errors) lists the classes.
- `SmartAccountConstants`: the sizes of keys and signatures.

The `oz` layer implements the OpenZeppelin smart account on `core`: `OZSmartAccountKit` and the `OZ` types.

Report errors with the catalog's classes or with exception types of your own. The hierarchy cannot be extended outside the SDK: the base and family classes are `sealed`, the concrete classes `final`. Throw a concrete class through its public constructor or a static factory of its family, such as `SmartAccountValidationException.invalidInput(field, reason)`. `SmartAccountException.wrapError` wraps a foreign error in the class of a code, with the error as `cause`.

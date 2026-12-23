# Build a wallet with the Smart Account Kit

This guide shows the tasks of a wallet app in the order in which an app grows. The [concepts guide](onboarding.md) explains the terms, and the [API reference](api-reference.md) documents every call.

The examples need `import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';`.

## Set up the kit

Your app works with one object, the kit. You supply the platform parts below it (passkey provider, storage, and optionally an adapter for external wallets), and the kit talks to the Soroban RPC, the relayer, and the indexer:

```text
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
|  +---------------------------+                                        |
|  | externalSigners           |                                        |
|  | (OZExternalSignerManager) |                                        |
|  +---------------------------+                                        |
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

`OZSmartAccountKit` is the single entry point. It holds the configuration and the connection state (`isConnected`, `isHeadless`, `credentialId`, `contractId`) and exposes all operations through its managers.

`WebAuthnProvider` is the interface behind the passkey prompt: it shows the system prompt and returns the passkey's data. Use `PlatformWebAuthnProvider` on Android and iOS and `BrowserWebAuthnProvider` on the web, or implement the interface yourself.

`OZStorageAdapter` persists the passkey records and the session. The SDK brings `OZPlatformStorageAdapter` for Android and iOS, `OZIndexedDBStorageAdapter` and `OZLocalStorageAdapter` for the web, and `OZInMemoryStorageAdapter` for tests.

`kit.externalSigners` is the one place for signers that are not passkeys. Set an adapter for external wallets, such as Freighter or WalletConnect, or for Ed25519 signers, such as a hardware key or a signing service, in the configuration, or register keys at runtime. The [demo app](https://github.com/Soneso/flutter-oz-smartaccount-demo) has examples.

The kit exposes its operations through these properties:

| Property | Use it to |
|---|---|
| `walletOperations` | create, connect, and deploy wallets |
| `transactionOperations` | transfer tokens, call contracts, fund on testnet |
| `signerManager` | add, confirm, and remove signers |
| `contextRuleManager` | add, list, change, and remove context rules |
| `policyManager` | add and remove policies |
| `multiSignerManager` | send calls signed by several signers |
| `externalSigners` | register keys for Stellar-account and Ed25519 signers |
| `credentialManager` | read and sync the stored passkey credentials |
| `events` | listen to connection, credential, and transaction events |

The page of your platform ([Android](webauthn-android.md), [iOS](webauthn-ios.md), [web](webauthn-web.md)) sets up the passkey domain and ends with a kit for that platform. An app for several platforms picks the provider and the storage per platform. This kit works on testnet:

```dart
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

OZSmartAccountKit createKit() {
  const rpId = 'wallet.example.com'; // the domain of your association files
  const rpName = 'My Wallet';

  final config = OZSmartAccountConfig(
    rpcUrl: 'https://soroban-testnet.stellar.org',
    networkPassphrase: Network.TESTNET.networkPassphrase,
    accountWasmHash:
        'c514d35ea67eaea9bfc1fb3327854c0c06111bc1ddebd4fe217c504c1004b9e1',
    webauthnVerifierAddress:
        'CB26VN37RCVNTHJZDEPK6IRO2MMTS3Z2IEO5JD5BINY2OOJ5KKJG7NKY',
    relayerUrl: 'https://smart-account-relayer-proxy-next.soneso.workers.dev',
    webauthnProvider: kIsWeb
        ? BrowserWebAuthnProvider(rpId: rpId, rpName: rpName)
        : PlatformWebAuthnProvider(rpId: rpId, rpName: rpName),
    storage: kIsWeb ? OZIndexedDBStorageAdapter() : OZPlatformStorageAdapter(),
  );
  return OZSmartAccountKit.create(config: config);
}
```

The first four arguments are required: `rpcUrl` and `networkPassphrase` name the network, `accountWasmHash` the account build that new wallets run, and `webauthnVerifierAddress` the contract that verifies passkey signatures. `relayerUrl` names the server that submits the wallet's transactions and pays their fees; with the default deployer, the kit submits only through it ([Submit transactions on mainnet](trust-and-deployment.md#submit-transactions-on-mainnet) describes the route without a relayer). The URL above is our testnet proxy in front of OpenZeppelin's relayer. Without a `storage`, the kit keeps credentials in memory only, and they are lost when the app ends. [Network values](api-reference.md#network-values) lists the testnet and mainnet values, and [OZSmartAccountConfig](api-reference.md#ozsmartaccountconfig) every field with its default.

`kit.disconnect()` ends the connection and clears the stored session; the credentials stay for the next connect. `kit.close()` releases the kit's HTTP clients and event listeners when your app no longer needs the kit.

## Create a wallet and send a transfer

This example creates a wallet on testnet, funds it, and sends 10 XLM:

```dart
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

Future<void> createAndSend(OZSmartAccountKit kit, String recipient) async {
  final xlm = Asset.NATIVE.contractId(Network.TESTNET); // native XLM token contract

  // Shows the passkey prompt, deploys the wallet, connects the kit to it,
  // and funds it with testnet XLM from Friendbot.
  final wallet = await kit.walletOperations.createWallet(
    userName: 'Alice',
    autoSubmit: true,
    autoFund: true,
    nativeTokenContract: xlm,
  );
  print('Wallet ${wallet.contractId}'); // the wallet's C-address

  // The transfer needs the funds from Friendbot.
  final funding = wallet.fundResult;
  if (funding == null || !funding.success) {
    print('Funding failed: ${funding?.error?.message}');
    return;
  }

  // Shows the passkey prompt to sign the transfer.
  // recipient: an existing testnet account (G...) or a contract (C...).
  final result = await kit.transactionOperations.transfer(
    tokenContract: xlm,
    recipient: recipient,
    amount: '10', // decimal; the kit converts it to the token's base units
  );
  if (result.success) {
    print('Sent in transaction ${result.hash}');
  } else {
    print('Transfer failed: ${result.error}');
  }
}
```

`createWallet` asks the user to create a passkey, derives the wallet address from the passkey, and deploys the wallet contract with the passkey as its only signer. With `autoSubmit: true`, it waits until the network confirms the deployment, connects the kit to the new wallet, and stores a session. `autoFund` works only on testnet; a failed funding shows in `fundResult` and leaves the wallet in place and connected, and `kit.transactionOperations.fundWallet(nativeTokenContract: ...)` funds it later. [`OZCreateWalletResult`](api-reference.md#ozcreatewalletresult) lists every field of the result.

`transfer` sends tokens from the connected wallet to any account or contract except the wallet itself. The user approves with the passkey, and the relayer submits the transaction. [`contractCall`](api-reference.md#contractcall) sends a call to another contract the same way. A call that changes the wallet itself, such as `upgrade`, goes through `adminContractCall` or the managers. [The lifecycle chapter](onboarding.md#5-end-to-end-lifecycle) of the concepts guide shows what happens behind these two calls.

## Handle errors

The kit throws typed exceptions from the `SmartAccountException` hierarchy. A call that returns an `OZTransactionResult`, such as a transfer or a manager call, does not throw when the network refuses its transaction. The result's `success` is false and its `error` holds the reason, so check the result before a step that depends on it. A refused wallet deployment throws. Each exception carries a `code` with its number:

```dart
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

Future<void> createWithErrorHandling(OZSmartAccountKit kit) async {
  try {
    await kit.walletOperations.createWallet(userName: 'Alice', autoSubmit: true);
  } on WebAuthnCancelled {
    print('The user dismissed the passkey prompt.');
  } on WebAuthnNotSupported catch (e) {
    print('Passkeys are not available: ${e.message}');
  } on SmartAccountTransactionSimulationFailed catch (e) {
    print('The contract rejected the call: ${e.message}');
  } on SmartAccountTransactionSubmissionFailed catch (e) {
    print('Submitting the transaction failed: ${e.message}');
  } on SmartAccountException catch (e) {
    print('Error ${e.code.code}: ${e.message}');
  }
}
```

The platform pages list the passkey errors of each platform, and [When a connect fails](#when-a-connect-fails) the errors of a connect. The [API reference](api-reference.md#errors) lists every error code.

## Reconnect at app start

A passkey connect stores a session, so the next app start can restore the connection without a passkey prompt. Sessions last 7 days by default (`sessionExpiryMs`) from the connect or restore that stored them, so each restore starts the 7 days again.

Reconnect in two phases. At app start, restore the session silently. When nothing restores, show a Connect button that asks for the passkey:

```dart
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

/// Phase 1, at app start: restores the session without a prompt.
/// Returns false when the app must show a Connect button.
Future<bool> restore(OZSmartAccountKit kit) async {
  final result = await kit.walletOperations.connectWallet();
  return result is OZConnectWalletConnected;
}

/// Phase 2, when the user taps Connect: asks for the passkey.
/// [pickWallet] lets the user choose among several wallets of the passkey.
Future<String> connect(
  OZSmartAccountKit kit,
  Future<String> Function(List<String> candidates) pickWallet,
) async {
  final result = await kit.walletOperations.connectWallet(
    options: const OZConnectWalletOptions(prompt: true),
  );
  switch (result) {
    case OZConnectWalletConnected(:final contractId):
      return contractId;
    case OZConnectWalletAmbiguous(:final credentialId, :final candidates):
      // Several addresses derived from this passkey hold a contract.
      final chosen = await pickWallet(candidates);
      await kit.walletOperations.connectWallet(
        options: OZConnectWalletOptions(
          credentialId: credentialId,
          contractId: chosen,
        ),
      );
      return chosen;
    case null:
      throw StateError('connectWallet returns a result when prompt is true');
  }
}
```

The silent restore returns `null` when no valid session exists, when this device has not [approved](#device-approval) the session's wallet, or when that wallet fails a check. When this device has not approved the wallet, the session stays stored. Phase 2 throws when the wallet fails a check; [When a connect fails](#when-a-connect-fails) explains each error. A failed RPC or indexer request throws in both phases and keeps the session, so the app can try again.

To ask for the passkey even when a session exists, for example before a sensitive operation, pass `OZConnectWalletOptions(fresh: true)`. [`connectWallet`](api-reference.md#connectwallet) lists every option and outcome.

## Add signers

A signer is a key that may authorize the wallet's transactions: another passkey, a Stellar account, or an Ed25519 key. A signer belongs to a context rule, the wallet's authorization setting for a kind of call. A wallet starts with one signer, the passkey that created it, on rule 0, a Default rule, which matches every call. The [concepts guide](onboarding.md#signers) explains the signer kinds and rules.

### Add a second passkey

A rule without policies needs a signature from every one of its signers, so a second passkey that can sign on its own needs a threshold of 1 on the rule. The threshold is a [policy](onboarding.md#policies), a contract that adds a condition to a rule. Install the threshold first, then add the passkey. The connected passkey authorizes both steps:

```dart
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

// The simple threshold policy on testnet.
const thresholdPolicy =
    'CAZ2WFUDXGX265LOEARFEOYYUL6F4BYWXZLGUAWZNJY3MRFPNLSZVS4S';

/// Returns the credential ID of the new passkey.
Future<String> addSecondPasskey(OZSmartAccountKit kit) async {
  // 1. One signer of rule 0 is enough from now on.
  final policy = await kit.policyManager.addSimpleThreshold(
    contextRuleId: 0,
    policyAddress: thresholdPolicy,
    threshold: 1,
  );
  if (!policy.success) {
    throw StateError('Adding the threshold failed: ${policy.error}');
  }

  // 2. Creates the second passkey (one prompt) and adds it to rule 0
  //    (one prompt of the connected passkey).
  final added = await kit.signerManager.addNewPasskeySigner(
    contextRuleId: 0,
    userName: 'Alice, security key',
  );
  if (!added.transactionResult.success) {
    throw StateError('Adding the passkey failed: ${added.transactionResult.error}');
  }
  return added.credentialId;
}
```

From now on, each of the two passkeys signs alone. On this device, the new passkey connects with the credential ID the function returns, through `connectWallet(options: OZConnectWalletOptions(credentialId: ...))`. On another device, it needs one more step, which [Connect an added passkey on another device](#connect-an-added-passkey-on-another-device) shows.

Keep this order: once a rule 0 without policies holds a second signer, every transaction through rule 0 needs both signers, also the one that installs the threshold. [Sign with several signers](#sign-with-several-signers) shows how a call names its signers.

### Add other signers

Signers that should act without the passkey get a rule of their own. This example creates a rule for a Stellar account and adds an Ed25519 key to it; [Network values](api-reference.md#network-values) holds the address of the Ed25519 verifier:

```dart
import 'dart:typed_data';

import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

Future<void> addSigners(
  OZSmartAccountKit kit, {
  required String accountId, // a Stellar account, G-address
  required String ed25519Verifier, // C-address of the Ed25519 verifier
  required Uint8List ed25519PublicKey, // 32 bytes
}) async {
  // A rule of its own: this Stellar account alone authorizes any call.
  final added = await kit.contextRuleManager.addContextRule(
    contextType: const OZContextRuleTypeDefault(),
    name: 'second-account',
    signers: <OZSmartAccountSigner>[OZDelegatedSigner(accountId)],
  );
  if (!added.success) {
    throw StateError('Adding the rule failed: ${added.error}');
  }

  // Adds an Ed25519 key to that rule. The rule has no policies, so from
  // now on it needs both signers.
  final rules = await kit.contextRuleManager.listContextRules();
  final ruleId = rules.lastWhere((rule) => rule.name == 'second-account').id;
  await kit.signerManager.addEd25519(
    contextRuleId: ruleId,
    verifierAddress: ed25519Verifier,
    publicKey: ed25519PublicKey,
  );
}
```

`addPasskey` adds a passkey that was registered elsewhere, from its public key and credential ID. `addDelegated` adds a Stellar account to an existing rule. `removeSigner` and `removeSignerBySigner` remove a signer. A rule holds up to 15 signers. To give a signer less than the whole wallet, put it on a rule with a policy, as [Limit what a signer can do](#limit-what-a-signer-can-do) shows.

## Connect on another device

### What a connect checks

A smart account is a contract at an address. Before the kit connects to a wallet, it makes sure that the contract belongs to the user's passkey and runs code your app knows. A connect with a passkey checks four things:

1. **Code**: the contract runs a build listed in `acceptedWasmHashes`. See [Accepted account builds](trust-and-deployment.md#accepted-account-builds).
2. **Creation**: the transaction that created the wallet fits your configuration. It created the wallet from a build in `acceptedBirthWasmHashes`, through the configured deployer or one in `acceptedDeployers`, with the salt of this passkey's credential ID. Its constructor installed exactly one signer, this passkey with the configured `webauthnVerifierAddress`, and the policies of `defaultPolicies` or of an entry in `acceptedPolicySets`.
3. **Rule**: the passkey is still a signer of its context rule. For the passkey that created the wallet, this is rule 0, so keep that passkey on rule 0.
4. **Passkey**: the passkey signs a fresh challenge, and the verifier contract accepts the signature.

### Device approval

The creation check needs the transaction that created the wallet. Once a connect has checked it, the kit records in the passkey's stored credential that this device approved the wallet. Later connects on this device skip the creation check. They check that the build stored with the approval is still in `acceptedBirthWasmHashes`, else they throw 2006 (`birthBuildNotAccepted`). A connect that names the credential ID of an approved passkey also skips the passkey prompt, unless it sets `fresh: true`. A connect with a passkey that this device approved for another wallet stores no session.

How a connect treats a passkey depends on where the wallet and the passkey come from:

| Situation | What happens |
|---|---|
| The wallet was created on this device. | `createWallet` stores the approval when the network confirms the creation. |
| The passkey that created the wallet is used on another device, for example synced through iCloud Keychain or Google Password Manager. | The first connect on that device checks the creation, then stores the approval. |
| The passkey was added on this device with `addNewPasskeySigner`. | The stored credential marks it as added by this device. It connects without the creation check. |
| The passkey was added to the wallet on another device. | `connectWallet` refuses it, because the wallet's address does not derive from this passkey: with the wallet's contract ID, it throws `SmartAccountWalletProvenanceUnverified` (2006, `notDerivedAddress`); without it, the connect searches only the addresses derived from this passkey and never reaches this wallet. See [Connect an added passkey on another device](#connect-an-added-passkey-on-another-device). |
| Neither the passkey that created the wallet nor an approved passkey is available on this device. | Only `connectToContract` reaches the wallet; see [Connect by address without a passkey](#connect-by-address-without-a-passkey). |

The kit finds the creation transaction by the hash this device stored when it created the wallet, else through the indexer. Testnet and mainnet have a default indexer; set `indexerUrl` for another network or service. Without an indexer and a stored hash, the connect throws `SmartAccountWalletProvenanceUnverified` (2006, `creationHashUnknown`).

The kit reads the creation transaction from the RPC, which keeps a short history, and then from the Horizon server of `horizonUrl`. The default is SDF's Horizon on testnet and mainnet, which keeps about one year of history. For older wallets, set `horizonUrl` to `OZHorizonUrlCustom(url)` with a full-history Horizon server. When neither server holds the transaction, the connect throws 2006 with `creationHistoryUnavailable`.

The kit trusts the approvals it reads from the storage; [Storage holds the approvals](trust-and-deployment.md#storage-holds-the-approvals) says what that asks of your storage.

### Connect an added passkey on another device

Only the passkey that created a wallet leads to the wallet's address. On a device other than the one that added it, a passkey added later connects only after `confirmPasskeySigner`, called while the kit is connected with a passkey this device approved. The device therefore needs another passkey of the wallet, such as the one that created it; with the added passkey alone, it cannot connect by passkey.

```dart
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

/// On the other device. The first connect restores a stored session, or the
/// user picks a passkey this device can approve, such as the one that created
/// the wallet. Then the added passkey prompts.
/// [addedCredentialId] is the added passkey's Base64URL credential ID.
Future<void> connectAdded(OZSmartAccountKit kit, String addedCredentialId) async {
  final result = await kit.walletOperations.connectWallet(
    options: const OZConnectWalletOptions(prompt: true),
  );
  if (result is! OZConnectWalletConnected) {
    // Several wallets: let the user pick, as in "Reconnect at app start".
    throw StateError('The passkey has several wallets');
  }

  // Asks for the added passkey and stores this device's approval of it.
  await kit.signerManager.confirmPasskeySigner(credentialId: addedCredentialId);
  await kit.walletOperations.connectWallet(
    options: OZConnectWalletOptions(
      credentialId: addedCredentialId,
      contractId: result.contractId,
    ),
  );
}
```

The user sees several passkey prompts, so tell them which passkey to pick in each: first one this device approved, then the added one. Take `addedCredentialId` from your own records, such as your backend, or read it with `OZSmartAccountBuilders.getCredentialIdStringFromSigner` from the signers that `listContextRules` returns.

### Connect by address without a passkey

`connectToContract` connects the kit to a wallet by its contract address alone. Backends and agents that sign with their own keys use it. It checks that the contract exists and runs an accepted build. It verifies neither the wallet's creation nor that any passkey controls the wallet. Do not show such a wallet to a user as a verified deposit address.

On this connection, the kit signs only with signers passed in `selectedSigners`, and a transfer or a contract call goes through `kit.multiSignerManager`, also with one signer. The connection clears a stored session and saves none, and `addNewPasskeySigner` and `confirmPasskeySigner` refuse it.

### When a connect fails

| Error | Code | Meaning | What to do |
|---|---|---|---|
| `SmartAccountWalletNotFound` | 2003 | No wallet is on chain at the passkey's derived addresses, the named `contractId`, or the address of its stored credential. | Offer to create a wallet. For a stored credential whose deployment failed, call `deployPendingCredential`. A passkey added on another device needs `confirmPasskeySigner` first. |
| `SmartAccountWalletCodeNotAccepted` | 2005 | The wallet runs code outside `acceptedWasmHashes`. `actualWasmHash` holds the code it runs. | Do not retry. Tell the user that the wallet runs code the app does not know. |
| `SmartAccountWalletProvenanceUnverified` | 2006 | The wallet's creation cannot be verified. `reason` says why. | Depends on the `reason`; [`SmartAccountWalletProvenanceReason`](api-reference.md#smartaccountwalletprovenancereason) lists each with what to do. |
| `SmartAccountWalletOwnershipUnverified` | 2007 | The passkey does not prove that it is a signer of the wallet. | Connect with another passkey of the wallet, or confirm this one with `confirmPasskeySigner`. |
| `SmartAccountWalletIndexerBehind` | 2008 | The indexer lags behind the RPC and does not hold the wallet yet. | Retry later. |

Errors 2005, 2006, and 2007 end the kit's connection to that wallet and remove its stored session. A session restore, `connectWallet()` without options, throws none of them and no 2003: it clears the session and returns `null`. Log the `reason` of 2006: most causes lie in your configuration or in the indexer or history server, and the user cannot remove them.

A connect refused with 2005 can look like this:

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

## Limit what a signer can do

A policy is a contract that adds a condition to a context rule, such as a spending limit or a signature threshold. Policy contracts are deployed once per network and shared by all wallets; [Network values](api-reference.md#network-values) lists their addresses. A rule holds up to 5 policies.

### Limit spending for one token

A spending limit belongs on a rule for one token contract. Rule 0 matches every call, and the spending limit policy refuses to install on it. This rule lets a second key, for example one held by an automated agent, spend up to 100 XLM per day:

```dart
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

Future<void> addDailyAllowance(
  OZSmartAccountKit kit, {
  required String agentAccountId, // G-address of the key with the allowance
  required String spendingLimitPolicy, // C-address of the policy contract
}) async {
  await kit.contextRuleManager.addContextRule(
    contextType: OZContextRuleTypeCallContract(
      Asset.NATIVE.contractId(Network.TESTNET),
    ),
    name: 'agent-xlm-daily',
    signers: <OZSmartAccountSigner>[OZDelegatedSigner(agentAccountId)],
    policies: <String, OZPolicyInstallParams>{
      spendingLimitPolicy: OZSpendingLimitPolicyParams(
        spendingLimit: BigInt.from(100 * 10000000), // 100 XLM in stroops
        periodLedgers: Util.ledgersPerDay, // a rolling window of about 24 hours
      ),
    },
  );
}
```

The agent has no passkey. Its own kit connects by the wallet's contract ID and signs with the agent's key as a selected signer:

```dart
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

Future<OZTransactionResult> agentTransfer(
  OZSmartAccountKit agentKit, {
  required String walletId, // the wallet's C-address
  required String agentSecret, // the agent account's secret seed
  required String recipient,
}) async {
  await agentKit.walletOperations.connectToContract(walletId);
  final agentAccountId = await agentKit.externalSigners.addFromSecret(agentSecret);
  return agentKit.multiSignerManager.multiSignerTransfer(
    tokenContract: Asset.NATIVE.contractId(Network.TESTNET),
    recipient: recipient,
    amount: '25',
    selectedSigners: <OZSelectedSigner>[OZSelectedSignerWallet(agentAccountId)],
  );
}
```

The agent connects by address; [Connect by address without a passkey](#connect-by-address-without-a-passkey) says what such a connection checks. To add a spending limit to an existing token rule, call `kit.policyManager.addSpendingLimit` with a decimal amount, and with `decimals` for a token that does not use 7.

### What a policy limits

A policy limits only the rule it belongs to. A call can go through any rule that matches it and whose signers sign. In the example, the passkey still moves any amount of XLM through rule 0, because rule 0 has no spending limit. The allowance limits the agent, because the agent signs no other rule. To limit a signer, put it only on rules whose policies hold the limit.

### Require several signatures

A threshold policy lets a subset of a rule's signers authorize. This rule accepts any two of three signers:

```dart
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

Future<void> addTwoOfThree(
  OZSmartAccountKit kit,
  List<OZSmartAccountSigner> threeSigners,
  String thresholdPolicy, // C-address of the simple threshold policy
) async {
  await kit.contextRuleManager.addContextRule(
    contextType: const OZContextRuleTypeDefault(),
    name: 'two-of-three',
    signers: threeSigners,
    policies: <String, OZPolicyInstallParams>{
      thresholdPolicy: const OZSimpleThresholdPolicyParams(threshold: 2),
    },
  );
}
```

`addSimpleThreshold`, `addWeightedThreshold`, and `addSpendingLimit` add the three OpenZeppelin policies to an existing rule. `addPolicy` with `OZRawPolicyParams` installs any other policy contract, with the install parameters that contract defines. The [concepts guide](onboarding.md#policies) explains each policy.

## Sign with several signers

A call that needs more than the connected passkey names its signers in `selectedSigners`. A non-empty list signs with exactly the listed signers, so list the connected passkey too when it must sign. Every method of the signer, context rule, and policy managers that changes the wallet accepts the list; `kit.multiSignerManager` adds transfers, contract calls, and `execute` calls with several signers. The list mixes three kinds:

- `OZSelectedSignerPasskey` for a passkey. It needs the passkey's `keyData`, its public key followed by its credential ID.
- `OZSelectedSignerWallet` for a Stellar account. The kit signs with a key registered through `kit.externalSigners.addFromSecret`, else through the `externalWallet` adapter of the configuration.
- `OZSelectedSignerEd25519` for an Ed25519 key. The kit asks the `externalEd25519Adapter` of the configuration first, then a key registered through `kit.externalSigners.addEd25519FromRawKey`.

This transfer is signed by two Stellar accounts, for example two signers of the two-of-three rule in [Require several signatures](#require-several-signatures):

```dart
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

Future<OZTransactionResult> sendWithTwo(
  OZSmartAccountKit kit, {
  required String firstSecret, // secret seeds of two signer accounts
  required String secondSecret,
  required String recipient,
}) async {
  final first = await kit.externalSigners.addFromSecret(firstSecret);
  final second = await kit.externalSigners.addFromSecret(secondSecret);
  return kit.multiSignerManager.multiSignerTransfer(
    tokenContract: Asset.NATIVE.contractId(Network.TESTNET),
    recipient: recipient,
    amount: '10',
    selectedSigners: <OZSelectedSigner>[
      OZSelectedSignerWallet(first),
      OZSelectedSignerWallet(second),
    ],
  );
}
```

For a passkey of this device, this helper builds the entry from its stored credential:

```dart
import 'dart:convert';
import 'dart:typed_data';

import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

Future<OZSelectedSigner> selectedPasskey(
  OZSmartAccountKit kit,
  String credentialId,
) async {
  final record = await kit.credentialManager.getCredential(credentialId);
  if (record == null) {
    throw StateError('No stored credential for $credentialId');
  }
  final idBytes = base64Url.decode(base64Url.normalize(record.credentialId));
  return OZSelectedSignerPasskey(
    credentialId: record.credentialId,
    credentialIdBytes: idBytes,
    keyData: Uint8List.fromList(<int>[...record.publicKey, ...idBytes]),
    transports: record.transports,
  );
}
```

The kit chooses the context rule for each call from the signers that sign. When it cannot choose exactly one rule, the call throws `SmartAccountInvalidInput`; pass the rule IDs through `resolveContextRuleIds`. The [concepts guide](onboarding.md#context-rules) explains the choice, and the [API reference](api-reference.md#multi-signer-operations) describes each method.

## Deploy a wallet later

`createWallet(autoSubmit: false)` creates the passkey and builds the deployment without sending it. The result carries the deployment: `relayerPayload` for the default deployer and a `deployerSigner`, `signedTransactionXdr` for a `deployerKeypair` of your own. Submit it yourself, or let the kit build and send a new deployment with `deployPendingCredential`. The same call retries a deployment that failed:

```dart
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

Future<void> createNowDeployLater(OZSmartAccountKit kit) async {
  final wallet = await kit.walletOperations.createWallet(
    userName: 'Alice',
    autoSubmit: false,
  );
  // Later, for example when the user has finished your sign-up:
  final result = await kit.walletOperations.deployPendingCredential(
    credentialId: wallet.credentialId,
  );
  print('Deployed ${result.contractId} in ${result.transactionHash}');
}
```

Use the same deployer as for `createWallet`, and pass the same `policies`. `deployPendingCredential` connects the kit after the network confirms the deployment. When you submit the deployment yourself, connect afterward with `OZConnectWalletOptions(credentialId: credentialId)`. Until then, the kit keeps its previous connection and session. After an app restart, `kit.credentialManager.getPendingCredentials()` returns the stored credentials whose status is pending, failed, or occupied.

## Go to mainnet

On mainnet, your app needs a submission route of its own, and we recommend a deployer of your own. [Before mainnet](trust-and-deployment.md) has the checklist and each of these settings.

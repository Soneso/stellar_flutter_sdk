# Smart accounts

The Smart Account Kit lets your Flutter app create and use Stellar smart accounts: wallets that are OpenZeppelin Soroban contracts, controlled by passkeys instead of secret keys. Users approve transactions with Face ID, a fingerprint, or a security key. The kit runs on Android, iOS, and Flutter web.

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

New to smart accounts? The [concepts guide](onboarding.md) explains accounts, passkeys, signers, context rules, and policies. Before you ship to production, read [Trust and deployment](trust-and-deployment.md). The [demo app](https://github.com/Soneso/flutter-oz-smartaccount-demo) is a runnable reference implementation.

## Before you start

You need four things:

- **A supported platform.** Dart 3.8 and Flutter 3.32 or later. On Android, API 24 or later, and API 28 for passkeys; on iOS, iOS 15 or later, and iOS 16 for passkeys; or Flutter web.
- **Passkey setup for each platform.** A passkey belongs to a domain that you control, its relying party. On Android and iOS, an association file on that domain names your app; on the web, the page's origin must match the domain. Follow the setup page for each platform you target: [Android](webauthn-android.md), [iOS](webauthn-ios.md), [web](webauthn-web.md).
- **Contract values for the network.** Every wallet is an instance of an uploaded smart-account contract, named by its WASM hash. Passkey signatures are checked by a WebAuthn verifier contract. Both values depend on the network.
- **A submission route.** A wallet is a contract and holds no fee account, so someone else submits its transactions and pays their fees. A relayer is a service that does this. With the shared default deployer, which the kit uses unless you configure your own, every transaction of the wallet goes through a relayer.

### Testnet values

The demo app runs on testnet with these values. The kit has no defaults for them, so your app sets each one:

| Value | Testnet |
|---|---|
| `accountWasmHash` (stellar-accounts 0.8.0) | `c514d35ea67eaea9bfc1fb3327854c0c06111bc1ddebd4fe217c504c1004b9e1` |
| `webauthnVerifierAddress` | `CB26VN37RCVNTHJZDEPK6IRO2MMTS3Z2IEO5JD5BINY2OOJ5KKJG7NKY` |
| `relayerUrl`, the relayer of the demo apps | `https://smart-account-relayer-proxy-next.soneso.workers.dev` |
| Ed25519 verifier, for Ed25519 signers | `CAW2Z46INPO5VIJEILMYSSEOLBVJIIII5GOE3TN5EUURSRM2FJCF7AJ6` |
| Native XLM token contract | `Asset.NATIVE.contractId(Network.TESTNET)` |
| Simple threshold policy | `CAZ2WFUDXGX265LOEARFEOYYUL6F4BYWXZLGUAWZNJY3MRFPNLSZVS4S` |
| Weighted threshold policy | `CDBYLFLUNPAYGE3AHZSMB4TFWECFCCHX6CJFMFO6HRPKK2W5PFU2LCKE` |
| Spending limit policy | `CC3CEYQAP6NPNFIYSWL5MVZRCPJZGWX4XO7WDEJOUVGO2FZX5OONYPA5` |

### Mainnet values

The mainnet account code, verifiers, and policies come from the deployment records of the reference smart-account-kit: [stellar-accounts 0.8](https://github.com/stellar/smart-account-kit/blob/main/docs/deployments-stellar-accounts-0.8-2026-10-25.md) for the account code and the policies, and [Protocol 27](https://github.com/stellar/smart-account-kit/blob/main/docs/deployments-protocol-27-2026-07-09.md) for the verifiers.

| Value | Mainnet |
|---|---|
| `accountWasmHash` (stellar-accounts 0.8.0) | `c514d35ea67eaea9bfc1fb3327854c0c06111bc1ddebd4fe217c504c1004b9e1` |
| `webauthnVerifierAddress` | `CB7HENHJ7NF34I5FFXQK7D5I3WWQRGB5O5XO77D3NXMT7LM7LOKRQ5YR` |
| `relayerUrl` | your app sets it; see [Submit transactions on mainnet](trust-and-deployment.md#submit-transactions-on-mainnet) |
| Ed25519 verifier, for Ed25519 signers | `CBOOZV2BK5OETGL4Q4KGEBESPRLJFN7DOFWDT7OZGLD7EQEZUVOWUEMC` |
| Native XLM token contract | `Asset.NATIVE.contractId(Network.PUBLIC)` |
| Simple threshold policy | `CA5YFFXY2ZKR3676EYNKEH6T7QEMWVGGPV7J2POZ27FNHCQGFKD6AIEN` |
| Weighted threshold policy | `CD4U2LCISSOJ4JL3OKQDD7F732D67BG3CGHIOSTPWKUNLCYKE4G4MFOT` |
| Spending limit policy | `CDB2CVES2QMAL73US4EEAM43B4V3MBEP4K6I2UM7XZ25O4GGQE5CY3UG` |

## Quick start

### Configure the kit

The configuration names the network, the contract values, the relayer, and the platform's passkey provider and storage:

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

`PlatformWebAuthnProvider` and `OZPlatformStorageAdapter` serve Android and iOS. `BrowserWebAuthnProvider` and `OZIndexedDBStorageAdapter` serve the web; on other targets they throw `UnsupportedError`. Without a `storage`, the kit keeps credentials in memory only, and they are lost when the app ends.

Without a relayer, set `deployerKeypair` to a funded account you control. That account then pays the fees of the deployment and of every wallet transaction: see [Own deployer](trust-and-deployment.md#own-deployer).

### Create and fund a wallet

`createWallet` asks the user to create a passkey, derives the wallet address, and deploys the wallet contract. With `autoSubmit: true`, it waits until the network confirms the deployment and then connects the kit to the new wallet. On testnet, `autoFund: true` then funds the wallet with XLM from Friendbot:

```dart
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

Future<String> createAndFund(OZSmartAccountKit kit) async {
  final wallet = await kit.walletOperations.createWallet(
    userName: 'Alice',
    autoSubmit: true,
    autoFund: true,
    nativeTokenContract: Asset.NATIVE.contractId(Network.TESTNET),
  );
  final funding = wallet.fundResult;
  if (funding != null && !funding.success) {
    // The wallet exists and the kit is connected; only the funding failed.
    print('Funding failed: ${funding.error?.message}');
  }
  return wallet.contractId; // the wallet's C-address
}
```

A new wallet has one signer: the passkey on this device. Before it holds real funds, add a [backup signer](#add-a-backup-signer).

### Send a transfer

`transfer` sends tokens from the connected wallet. The user approves with the passkey, and the relayer submits the transaction:

```dart
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

Future<void> sendXlm(OZSmartAccountKit kit, String recipient) async {
  final result = await kit.transactionOperations.transfer(
    tokenContract: Asset.NATIVE.contractId(Network.TESTNET),
    recipient: recipient, // G-address or C-address
    amount: '10', // decimal; the kit converts it to the token's base units
  );
  if (result.success) {
    print('Sent in transaction ${result.hash}');
  } else {
    print('Transfer failed: ${result.error}');
  }
}
```

`contractCall` sends a call to another contract the same way; see the [API reference](api-reference.md#contractcall). A call that changes the wallet itself, such as `upgrade`, goes through `adminContractCall` or the managers below.

### Reconnect when the app starts

A passkey connect stores a session, so the next app start can restore the connection without a passkey prompt. A connect with a passkey that this device approved for another wallet stores none. Sessions last 7 days by default (`sessionExpiryMs`) from the connect or restore that stored them, so each restore starts the 7 days again. Reconnect in two phases. At app start, restore the session silently. When nothing restores, show a Connect button that asks for the passkey:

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

The silent restore returns `null` when no valid session exists, when this device has not approved the session's wallet, or when that wallet fails a check. When this device has not approved the wallet, the session stays stored. Phase 2 throws when the wallet fails a check; [Connect errors](trust-and-deployment.md#connect-errors) explains each error. To ask for the passkey even when a session exists, for example before a sensitive operation, pass `OZConnectWalletOptions(fresh: true)`. The session expiry does not limit a connect with a `credentialId`: to a wallet this device approved, it asks for the passkey only with `fresh: true`.

`kit.disconnect()` ends the connection and clears the stored session; the credentials stay for the next connect.

### Handle errors

The kit throws typed exceptions from the `SmartAccountException` hierarchy. Each carries a `code` with its number:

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

The platform pages list the passkey errors of each platform. The [API reference](api-reference.md#errors) lists every error code.

## Add signers

A signer is a key that may authorize the wallet's transactions: another passkey, a Stellar account, or an Ed25519 key. A signer belongs to a context rule, the wallet's authorization setting for a kind of call. Rule 0 holds the passkey that created the wallet. The [concepts guide](onboarding.md#signers) explains the signer kinds and rules.

A rule without policies needs every one of its signers. So a signer added to rule 0 makes every later transaction need both the passkey and the new signer. A signer that should act alone gets a rule of its own:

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
  await kit.contextRuleManager.addContextRule(
    contextType: const OZContextRuleTypeDefault(),
    name: 'second-account',
    signers: <OZSmartAccountSigner>[OZDelegatedSigner(accountId)],
  );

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

`addNewPasskeySigner` creates a passkey on this device and adds it to a rule in one step. `addPasskey` adds a passkey that was registered elsewhere, from its public key and credential ID. `removeSigner` and `removeSignerBySigner` remove a signer. A rule holds up to 15 signers. While rule 0 holds only the passkey, the passkey authorizes these calls with a prompt. When a rule needs more than one signer, pass them in `selectedSigners`: see [Sign with several signers](#sign-with-several-signers).

## Back up and recover a wallet

If the only passkey of a wallet is lost and no other signer exists, the wallet and its funds are lost. Passkeys synced through iCloud Keychain or Google Password Manager survive the loss of one device. A backup signer also covers the loss of the passkey itself.

### Add a backup signer

A backup signer gets its own rule of type Default without policies, so it alone authorizes any call. Add it right after the wallet is created, before the wallet holds funds:

```dart
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

Future<void> addBackupRule(OZSmartAccountKit kit, String backupAccountId) async {
  final result = await kit.contextRuleManager.addContextRule(
    contextType: const OZContextRuleTypeDefault(),
    name: 'backup',
    signers: <OZSmartAccountSigner>[OZDelegatedSigner(backupAccountId)],
  );
  if (!result.success) {
    throw StateError('Adding the backup rule failed: ${result.error}');
  }
}
```

Here the backup is a Stellar account that the user controls, for example through a recovery key or a wallet app. Another passkey (`OZExternalSigner.webAuthn`), such as one on a security key, or an Ed25519 key (`OZExternalSigner.ed25519`) works the same way in `signers`. The backup signer can do anything the passkey can, removing the passkey included, so protect it as well as the passkey. Keep the wallet's contract ID and the passkey's credential ID (`kit.credentialId` while connected) with the backup: a recovery needs both.

Keep the passkey that created the wallet on rule 0. A connect with that passkey checks that rule 0 still holds it.

### Use the wallet on another device

The passkey that created the wallet connects on any device where it is available, for example through passkey sync. The first connect on a new device checks how the wallet was created; [Device approval](trust-and-deployment.md#device-approval) describes the check.

A passkey that was added to the wallet on another device first needs a connect with an approved passkey. Then confirm the added passkey on this device:

```dart
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

/// The kit is connected with an approved passkey of the wallet.
/// [credentialId] is the added passkey's Base64URL credential ID, for example
/// read with OZSmartAccountBuilders.getCredentialIdStringFromSigner from the
/// signers that listContextRules returns.
Future<void> confirmAddedPasskey(OZSmartAccountKit kit, String credentialId) async {
  // Asks for the added passkey and stores this device's approval of it.
  await kit.signerManager.confirmPasskeySigner(credentialId: credentialId);
}
```

From then on, `connectWallet` accepts the added passkey on this device.

### Recover after losing the passkey

With the backup rule, the backup signer adds a new passkey and removes the lost one. The kit connects with `connectToContract`, by the wallet's contract ID alone, because no passkey of this device can connect to the wallet:

```dart
import 'dart:math';
import 'dart:typed_data';

import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

Future<void> recover(
  OZSmartAccountKit kit, {
  required String walletId, // the wallet's C-address, kept with the backup
  required String backupSecret, // the backup account's secret seed
  required String lostCredentialId, // Base64URL credential ID of the lost passkey
}) async {
  // 1. Create a new passkey on this device.
  final random = Random.secure();
  Uint8List random32() =>
      Uint8List.fromList(List<int>.generate(32, (_) => random.nextInt(256)));
  final registration = await kit.config.webauthnProvider!.register(
    challenge: random32(),
    userId: random32(),
    userName: 'Recovered passkey',
  );
  final publicKey = SmartAccountUtils.extractPublicKeyFromRegistration(
    publicKey: registration.publicKey,
    attestationObject: registration.attestationObject,
  );

  // 2. Connect without a passkey, and let the kit sign for the backup account.
  await kit.walletOperations.connectToContract(walletId);
  final backupAccountId = await kit.externalSigners.addFromSecret(backupSecret);
  final backup = <OZSelectedSigner>[OZSelectedSignerWallet(backupAccountId)];

  // 3. The backup rule authorizes adding the new passkey to rule 0.
  final added = await kit.signerManager.addPasskey(
    contextRuleId: 0,
    publicKey: publicKey,
    credentialId: registration.credentialId,
    selectedSigners: backup,
  );
  if (!added.success) {
    throw StateError('Adding the new passkey failed: ${added.error}');
  }

  // 4. Remove the lost passkey from rule 0.
  final rule0 = (await kit.contextRuleManager.listContextRules())
      .firstWhere((rule) => rule.id == 0);
  final index = rule0.signers.indexWhere((signer) =>
      OZSmartAccountBuilders.getCredentialIdStringFromSigner(signer) ==
      lostCredentialId);
  if (index >= 0) {
    await kit.signerManager.removeSigner(
      contextRuleId: 0,
      signerId: rule0.signerIds[index],
      selectedSigners: backup,
    );
  }
}
```

Instead of `addFromSecret`, the backup account can sign through a wallet app connected as `externalWallet` in the configuration.

After this recovery, `connectWallet` refuses the new passkey. The wallet's address does not derive from it, and no device holds an approved passkey of the wallet that could confirm it. The app keeps working with the wallet through `connectToContract` and `selectedSigners`. Store the wallet's contract ID, and the new passkey's public key and credential ID: an `OZSelectedSignerPasskey` for the new passkey takes both as its `keyData`. [Connect without a passkey](trust-and-deployment.md#connect-without-a-passkey) explains what this connection checks.

### Replace a passkey

To move the wallet to a new passkey while the old one still works, add the new passkey, connect with it, and remove the old one. Rule 0 holds both passkeys after the first step and then needs both, so the backup signer authorizes the removal:

```dart
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

/// The kit is connected with the old passkey; the backup rule exists.
Future<void> replacePasskey(OZSmartAccountKit kit, String backupSecret) async {
  final oldCredentialId = kit.credentialId!;

  // 1. The old passkey adds a new passkey of this device to rule 0.
  final added = await kit.signerManager.addNewPasskeySigner(
    contextRuleId: 0,
    userName: 'New passkey',
  );
  if (!added.transactionResult.success) {
    throw StateError('Adding the passkey failed: ${added.transactionResult.error}');
  }

  // 2. Connect with the new passkey.
  await kit.walletOperations.connectWallet(
    options: OZConnectWalletOptions(credentialId: added.credentialId),
  );

  // 3. The backup signer removes the old passkey.
  final backupAccountId = await kit.externalSigners.addFromSecret(backupSecret);
  final rule0 = (await kit.contextRuleManager.listContextRules())
      .firstWhere((rule) => rule.id == 0);
  final index = rule0.signers.indexWhere((signer) =>
      OZSmartAccountBuilders.getCredentialIdStringFromSigner(signer) ==
      oldCredentialId);
  await kit.signerManager.removeSigner(
    contextRuleId: 0,
    signerId: rule0.signerIds[index],
    selectedSigners: <OZSelectedSigner>[OZSelectedSignerWallet(backupAccountId)],
  );
}
```

Add the new signer before you remove the old one, so that a failure between the two steps leaves a signer that works.

The passkey that created the wallet is the only one that connects on a device without an approval. After the replacement, `connectWallet` works with the new passkey on this device only. Another device reaches the wallet through `connectToContract`.

## Add policies

A policy is a contract that adds a condition to a context rule, such as a spending limit or a signature threshold. Policy contracts are deployed once per network and shared by all wallets; the testnet addresses are in [Testnet values](#testnet-values). A rule holds up to 5 policies.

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

To add a spending limit to an existing token rule, call `kit.policyManager.addSpendingLimit` with a decimal amount.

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

The kit chooses the context rule for each call from the signers that sign. When it cannot choose exactly one rule, the call throws `SmartAccountInvalidInput`; pass the rule IDs through `resolveContextRuleIds`. The [concepts guide](onboarding.md#context-rules) explains the choice, and the [API reference](api-reference.md#multi-signer-operations) describes each method.

## Deploy a wallet later

`createWallet(autoSubmit: false)` creates the passkey and builds the deployment without sending it. The result carries the deployment: `relayerPayload` for the default deployer and a `deployerSigner`, `signedTransactionXdr` for a `deployerKeypair` of your own. Submit it yourself, or let the kit build and send a new deployment with `deployPendingCredential`. The same call retries a deployment that failed:

```dart
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

Future<void> deployLater(OZSmartAccountKit kit, String credentialId) async {
  final result = await kit.walletOperations.deployPendingCredential(
    credentialId: credentialId, // from OZCreateWalletResult.credentialId
  );
  print('Deployed ${result.contractId} in ${result.transactionHash}');
}
```

Use the same deployer as for `createWallet`, and pass the same `policies`. `deployPendingCredential` connects the kit after the network confirms the deployment. When you submit the deployment yourself, connect afterward with `OZConnectWalletOptions(credentialId: credentialId)`. Until then, the kit keeps its previous connection and session.

## Configuration reference

`OZSmartAccountConfig` validates its values in the constructor and throws `SmartAccountConfigurationException` for an invalid one. Four fields are required:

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
| `webauthnProvider` | `WebAuthnProvider?` | `null` | The platform's passkey provider. Required for `createWallet`, a passkey connect, and every passkey signature. |
| `storage` | `OZStorageAdapter` | `OZInMemoryStorageAdapter()` | Stores credentials and the session. The platform pages describe the adapters. |
| `deployerKeypair` | `KeyPair?` | `null` | Your own deployer, with its secret. It pays deployments and wallet transactions sent through the RPC. See [Own deployer](trust-and-deployment.md#own-deployer). |
| `deployerSigner` | `OZDeployerSigner?` | `null` | Your own deployer, signed on your backend. Not together with `deployerKeypair`. See [Keep the deployer key on your backend](trust-and-deployment.md#keep-the-deployer-key-on-your-backend). |
| `indexerUrl` | `String?` | `null` | Indexer that finds a wallet's creation transaction. `null` uses the default indexer of testnet and mainnet. |
| `horizonUrl` | `OZHorizonUrl` | `OZHorizonUrlNetworkDefault()` | Horizon server that serves creation transactions beyond the RPC's history: SDF's Horizon on testnet and mainnet, `OZHorizonUrlCustom(url)`, or none with `OZHorizonUrlDisabled()`. |
| `sessionExpiryMs` | `int` | `604800000` (7 days) | How long a `connectWallet()` without `credentialId` can restore the stored session, counted from the connect or restore that stored it. |
| `signatureExpirationLedgers` | `int` | `720` (about 1 hour) | How many ledgers a signed authorization stays valid: at least 1, and at most the network's `maxEntryTTL`, which the network applies when the kit sends the transaction. |
| `timeoutInSeconds` | `int` | `30` | How long a built transaction stays valid for submission. `0` means no time limit. |
| `defaultPolicies` | `Map<String, OZPolicyInstallParams>` | `{}` | Policies installed on rule 0 of a new wallet when `createWallet` or `deployPendingCredential` gets no `policies`, keyed by policy C-address. See [Policies](onboarding.md#policies). |
| `acceptedPolicySets` | `List<Map<String, OZPolicyInstallParams>>` | `[]` | Further policy sets that wallets may have been created with. See [Trust and deployment](trust-and-deployment.md#deployers-verifier-and-policy-sets). |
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

`OZSmartAccountConfig.builder(...)` takes the four required fields and sets optional ones by chained calls before `build()`.

## Kit managers

`OZSmartAccountKit.create(config: config)` returns the kit. Its properties group the operations:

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

## Support another smart-account contract

To support a smart-account contract other than OpenZeppelin's, build on the `core` layer. The package holds two layers, `core` and `oz`, and `import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart'` imports both. `core` (`lib/src/smartaccount/core/`) holds the parts that depend on no contract:

- The passkey prompt: `WebAuthnProvider` with `WebAuthnRegistrationResult` and `WebAuthnAuthenticationResult`, the providers `PlatformWebAuthnProvider` and `BrowserWebAuthnProvider`, and `WebAuthnAllowCredential`.
- `SmartAccountUtils`: signature normalization, public key extraction from a registration, and the derivation of a contract salt and address.
- The error catalog: `SmartAccountException` and its codes in `SmartAccountErrorCode`. The [API reference](api-reference.md#errors) lists the classes.
- `SmartAccountConstants`: the sizes of keys and signatures.

The `oz` layer implements the OpenZeppelin smart account on `core`: `OZSmartAccountKit` and the `OZ` types.

Report errors with the catalog's classes or with exception types of your own. The hierarchy cannot be extended outside the SDK: the base and family classes are `sealed`, the concrete classes `final`. Throw a concrete class through its public constructor or a static factory of its family, such as `SmartAccountValidationException.invalidInput(field, reason)`. `SmartAccountException.wrapError` wraps a foreign error in the class of a code, with the error as `cause`.

## More documentation

| Page | Content |
|---|---|
| [Concepts](onboarding.md) | Smart accounts, passkeys, signers, context rules, policies, deployer, relayer, verifier, indexer |
| [Trust and deployment](trust-and-deployment.md) | What a connect checks, account builds and upgrades, deployers, mainnet relayers, backend deployer signing |
| [Passkeys on Android](webauthn-android.md) | Digital Asset Links, Credential Manager, storage |
| [Passkeys on iOS](webauthn-ios.md) | Associated Domains, apple-app-site-association, Keychain storage |
| [Passkeys on the web](webauthn-web.md) | Relying party ID, HTTPS, IndexedDB storage |
| [API reference](api-reference.md) | Every public class and method |

# Context Rules, Policies, and Multi-Signer Operations

Signer management, context rules, policies, and multi-signer operations for an existing OpenZeppelin smart account — the dynamic authorization layer on top of the kit and transaction API in [smart_accounts.md](./smart_accounts.md). WebAuthn setup is covered in [smart_accounts_webauthn.md](./smart_accounts_webauthn.md).

Every public symbol referenced here is exported from `package:stellar_flutter_sdk/stellar_flutter_sdk.dart`.

```dart
import 'dart:convert';   // base64Url
import 'dart:math';      // Random.secure (recovery flow)
import 'dart:typed_data';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';
```

All operations are `async` and return a `Future`. The examples assume `final OZSmartAccountKit kit` is created and `kit.walletOperations.connectWallet(...)` has returned a connected session — see [smart_accounts.md](./smart_accounts.md#connecting-to-a-wallet). When connected, `kit.contractId` is the smart account's C-address and `kit.credentialId` is the active credential (Base64URL, unpadded).

## Table of Contents

- [Overview](#overview)
- [Signer Management](#signer-management)
- [Context Rules](#context-rules)
- [Policies](#policies)
- [Multi-Signer Operations](#multi-signer-operations)
- [Common Scenarios](#common-scenarios)
- [Events](#events)
- [Contract Error Codes](#contract-error-codes)

## Overview

On-chain authorization for an OZ smart account is arranged in three layers:

```
Smart Account (C-address)
  |
  +-- Context Rule #0 (Default, created at deploy)
  |     +-- Signers:  [Passkey (user's initial credential)]
  |     +-- Policies: []
  |
  +-- Context Rule #1 (CallContract("Cxxx...") e.g. a token)
  |     +-- Signers:  [Passkey A, Passkey B, Wallet G...]
  |     +-- Policies: [SpendingLimit("100 XLM / day")]
  |
  +-- Context Rule #2 (CallContract("Cyyy...") e.g. a DAO)
        +-- Signers:  [Wallet G..., Wallet G...]
        +-- Policies: [WeightedThreshold(weights, 80)]
```

When a transaction runs, each auth context names the one rule that authorizes it. The SDK resolves the rule id from the selected signers and the rules whose type matches the context (a rule of type `Default` matches any context), or your `resolveContextRuleIds` callback supplies it. The contract checks only that rule. A rule without policies passes when every one of its signers has signed; on a rule with policies, each policy enforces its condition and panics when it is not met. An expired rule that your callback names fails the call (3002 `UnvalidatedContext`) with no fallback to another rule. Automatic resolution leaves expired rules out (see [OZResolveContextRuleIds](#ozresolvecontextruleids-advanced)).

**Single-passkey vs multi-signer.** Every state-changing method on the signer / context-rule / policy managers takes an optional `selectedSigners` list:

- `selectedSigners` empty (the default) -> single-passkey fast path: only the connected passkey signs (one biometric prompt for each auth entry of the smart account), and the context rule decides whether that signature authorizes the operation.
- `selectedSigners` non-empty -> routes through the multi-signer pipeline of `OZMultiSignerManager`: every signer in the list signs. Every passkey entry needs `keyData`, so a bare `OZSelectedSignerPasskey()` fails, while one complete selector for the connected passkey is valid. See [Single-passkey collapse rule](#single-passkey-collapse-rule).

With either list, the managers sign these calls on the admin signing path; see [adminContractCall](./smart_accounts.md#admincontractcall).

Kit sub-managers covered here (all accessed as properties, never called):

| Manager | Property | Purpose |
|---------|----------|---------|
| `OZSignerManager` | `kit.signerManager` | Add/remove signers on a context rule |
| `OZContextRuleManager` | `kit.contextRuleManager` | Add/remove/query/update context rules |
| `OZPolicyManager` | `kit.policyManager` | Install/remove policies on a context rule |
| `OZMultiSignerManager` | `kit.multiSignerManager` | Multi-party transfers and arbitrary contract calls |
| `OZExternalSignerManager` | `kit.externalSigners` | Custody of wallet (G-address) and Ed25519 signing keys |

Rule limits: `OZConstants.maxSigners` = 15, `OZConstants.maxPolicies` = 5, and `OZConstants.maxNameSize` = 20 UTF-8 bytes for a rule name. The SDK validates the name before submission and throws `SmartAccountInvalidInput` for an empty or longer name; the contract enforces the same name limit (error 3015 `NameTooLong`).

Context-rule IDs and on-chain signer/policy IDs are plain Dart `int` (the contract's `u32`).

---

## Signer Management

`kit.signerManager` (type `OZSignerManager`) adds or removes signers on a specific context rule. Three signer kinds exist: WebAuthn passkeys, delegated Stellar accounts, and Ed25519 external signers.

### addNewPasskeySigner — register and add in one step

Runs a WebAuthn registration ceremony, stores the new passkey's credential, emits a `CredentialCreated` event, then submits the on-chain `add_signer` call. Requires `webauthnProvider` in config (throws `WebAuthnNotSupported` otherwise).

It needs a wallet connected with a passkey for which this device approved the wallet: its stored credential records that this device verified the wallet's creation and the passkey. It also needs a `contextRuleId` that exists; both are checked before the registration prompt. A connection made with `connectToContract` throws `SmartAccountInvalidInput` (7003), so use `addPasskey` there. A connected passkey without that approval throws `SmartAccountWalletOwnershipUnverified` (2007), and a missing rule `SmartAccountInvalidInput` (7003). The registered key is read as `createWallet` reads it.

The credential is saved `pending` with the rule ID and the wallet's birth WASM hash, then the transaction hash once known. After a known outcome the kit reads the rule, because a repeated addition of a signer that is already in the rule fails on chain. A rule that holds the passkey approves the credential, also after a failed transaction. Otherwise a failed transaction marks it `failed` and a successful one leaves it `pending`. A refused or unsent transaction marks it `failed`. An unknown outcome leaves it `pending`: a polling timeout returns `success: false` with the hash, and a thrown send or failed polling throws. `sync` or a connect approves it once the rule holds the passkey.

A passkey added on another device connects here only after `confirmPasskeySigner(credentialId: ...)` from a connection made with a passkey this device approved; until then its connect throws `SmartAccountWalletNotFound` (2003), whose message names that method.

Provider `WebAuthnException`s pass through unchanged, including `WebAuthnCancelled` when the user dismisses the registration prompt. Other registration failures throw `WebAuthnRegistrationFailed`.

```dart
import 'dart:typed_data';

Future<OZAddPasskeySignerResult> addNewPasskeySigner({
  required int contextRuleId,
  required String userName,
  List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
});

class OZAddPasskeySignerResult {
  final String credentialId;          // Base64URL, no padding
  final Uint8List publicKey;          // 65 bytes uncompressed secp256r1
  final OZTransactionResult transactionResult;
}
```

```dart
// From your app: kit (OZSmartAccountKit, connected with a passkey this device approved)
final result = await kit.signerManager.addNewPasskeySigner(
  contextRuleId: 0, // Default rule
  userName: 'Alice second device',
);
print('Credential: ${result.credentialId}');
print('Submitted:  ${result.transactionResult.success}, hash=${result.transactionResult.hash}');
```

The user sees two prompts: one to register the new passkey, one for the currently-connected passkey to authorize the on-chain call.

### addPasskey — add a pre-registered passkey

Use when you already hold the public key and raw credential ID (e.g. imported from another device). Performs the on-chain `add_signer` call only; no local credential is stored.

> **Transport authenticity.** The `publicKey` and `credentialId` must arrive over a channel authenticated to the user. An attacker who controls the import channel (unsigned QR code, clipboard, unauthenticated WebSocket, URL query parameter) can substitute their own public key and become a signer on your smart account. Show the user a short hex fingerprint of the credential on both devices and require explicit confirmation. The SDK provides no canonical fingerprint helper — any stable hash-and-truncate both sides reproduce works (e.g. the first 16 bytes of `SHA-256(publicKey)`; do not use the raw `publicKey[0..15]` because byte 0 is always the constant `0x04` SEC-1 prefix).

```dart
import 'dart:typed_data';

Future<OZTransactionResult> addPasskey({
  required int contextRuleId,
  required Uint8List publicKey,    // 65 bytes, 0x04 prefix
  required Uint8List credentialId, // raw bytes, NOT Base64URL
  List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
});
```

```dart
import 'dart:typed_data';

// From your app: kit (OZSmartAccountKit), otherDeviceCredentialId (Uint8List), otherDevicePublicKey65 (Uint8List)
// PRECONDITION: publicKey and credentialId were verified with the user on both devices.
final result = await kit.signerManager.addPasskey(
  contextRuleId: 0,
  publicKey: otherDevicePublicKey65,    // Uint8List, 65 bytes
  credentialId: otherDeviceCredentialId, // Uint8List, raw
);
if (!result.success) print('Failed: ${result.error}');
```

### addDelegated: add a Stellar account signer

```dart
Future<OZTransactionResult> addDelegated({
  required int contextRuleId,
  required String address, // G-address of an account; a C-address is refused
  List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
});
```

```dart
// From your app: kit (OZSmartAccountKit)
// Add a Stellar account as a signer
await kit.signerManager.addDelegated(
  contextRuleId: 0,
  address: 'GA7QYNF7SOWQ3GLR2BGMZEHXAVIRZA4KVWLTJJFC7MGXUA74P7UJVSGZ',
);
```

`addDelegated` refuses a contract address, because a contract delegate can let anyone authorize the account (GHSA-jpg9-m7w4-c7wc). It throws `SmartAccountInvalidInput` for the wallet itself and the shared default deployer, and `SmartAccountInvalidAddress` for any other address that is not a G-address.

### addEd25519 — add an Ed25519 external signer

Requires a deployed Ed25519 verifier contract. `publicKey` is the raw 32-byte Ed25519 key.

```dart
import 'dart:typed_data';

Future<OZTransactionResult> addEd25519({
  required int contextRuleId,
  required String verifierAddress, // C-address of the Ed25519 verifier
  required Uint8List publicKey,    // 32 bytes
  List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
});
```

```dart
import 'dart:typed_data';

// From your app: ed25519PublicKey (Uint8List), kit (OZSmartAccountKit)
await kit.signerManager.addEd25519(
  contextRuleId: 0,
  verifierAddress: 'CB26VN37RCVNTHJZDEPK6IRO2MMTS3Z2IEO5JD5BINY2OOJ5KKJG7NKY',
  publicKey: ed25519PublicKey, // 32 bytes
);
```

### removeSigner — by on-chain ID

Signer IDs are assigned by the contract on insertion and are returned from `OZParsedContextRule.signerIds`, positionally aligned with `OZParsedContextRule.signers`.

```dart
Future<OZTransactionResult> removeSigner({
  required int contextRuleId,
  required int signerId,
  List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
});
```

```dart
// From your app: kit (OZSmartAccountKit)
final rules = await kit.contextRuleManager.listContextRules();
final rule = rules.firstWhere((r) => r.id == 0);

// signers and signerIds are positionally aligned
final idx = rule.signers.indexWhere((s) =>
    s is OZDelegatedSigner &&
    s.address == 'GA7QYNF7SOWQ3GLR2BGMZEHXAVIRZA4KVWLTJJFC7MGXUA74P7UJVSGZ');
if (idx >= 0) {
  await kit.signerManager.removeSigner(
    contextRuleId: 0,
    signerId: rule.signerIds[idx],
  );
}
```

### removeSignerBySigner — by signer value

Convenience overload that resolves the on-chain ID internally. Fetches the rule, finds the matching signer via `OZSmartAccountBuilders.signersEqual`, and delegates to the ID-based `removeSigner`.

```dart
Future<OZTransactionResult> removeSignerBySigner({
  required int contextRuleId,
  required OZSmartAccountSigner signer,
  List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
});
```

```dart
// From your app: kit (OZSmartAccountKit)
await kit.signerManager.removeSignerBySigner(
  contextRuleId: 0,
  signer: OZDelegatedSigner('GA7QYNF7SOWQ3GLR2BGMZEHXAVIRZA4KVWLTJJFC7MGXUA74P7UJVSGZ'),
);
```

Throws `SmartAccountInvalidInput` if the signer is not on the rule.

### Removing the last signer

The contract rejects removing the final signer when the rule has no policies — see error 3004 (`NoSignersAndPolicies`) in [Contract Error Codes](#contract-error-codes). Either add a replacement signer or a policy first, or remove the entire rule with `removeContextRule`.

### Signer type recap

`OZSmartAccountSigner` is a sealed class with two concrete variants:

```dart
import 'dart:typed_data';

// From your app: ed25519PublicKey32 (Uint8List), kit (OZSmartAccountKit), secp256r1PublicKey65 (Uint8List), webAuthnCredentialId (Uint8List)
// Delegated: a Stellar account (G) or contract (C) using native require_auth
final delegated = OZDelegatedSigner('GA7QYNF7SOWQ3GLR2BGMZEHXAVIRZA4KVWLTJJFC7MGXUA74P7UJVSGZ');

// External: a verifier contract + key data, for WebAuthn (secp256r1) or Ed25519
final passkey = OZExternalSigner.webAuthn(
  verifierAddress: kit.config.webauthnVerifierAddress, // C-address
  publicKey: secp256r1PublicKey65,                     // 65 bytes, 0x04 prefix
  credentialId: webAuthnCredentialId,                  // raw bytes
);
final ed = OZExternalSigner.ed25519(
  verifierAddress: 'CB26VN37RCVNTHJZDEPK6IRO2MMTS3Z2IEO5JD5BINY2OOJ5KKJG7NKY',
  publicKey: ed25519PublicKey32, // 32 bytes
);
```

`OZExternalSigner.webAuthn` packs `keyData = publicKey || credentialId`. `OZExternalSigner.ed25519` sets `keyData = publicKey` (exactly 32 bytes). This length difference is how parsed signers are discriminated (see [Inbound OZSelectedSigner mapping](#inbound-mapping-on-chain-signer-to-ozselectedsigner)).

### Deduplicating signers across rules

The same signer can be attached to several context rules. To render "all signers on this account" without repeats, dedup by `OZSmartAccountBuilders.getSignerKey(signer)` (a stable per-signer `String`) — never by object identity or `==`. A plain Dart map literal already preserves insertion order across rules; accumulate each rule the signer appears on.

```dart
// From your app: kit (OZSmartAccountKit)
final rules = await kit.contextRuleManager.listContextRules();
final bySigner = <String, ({OZSmartAccountSigner signer, List<int> ruleIds})>{};
for (final rule in rules) {
  for (final signer in rule.signers) {
    final key = OZSmartAccountBuilders.getSignerKey(signer); // stable String key
    final existing = bySigner[key];
    if (existing != null) {
      existing.ruleIds.add(rule.id);
    } else {
      bySigner[key] = (signer: signer, ruleIds: <int>[rule.id]);
    }
  }
}
// bySigner.values -> one entry per unique signer + the rule IDs it sits on.
```

`OZSmartAccountBuilders.collectUniqueSigners(List<OZSmartAccountSigner>)` is the ready-made shortcut when you only need the unique signers and not their rule memberships. Pairwise comparison is `OZSmartAccountBuilders.signersEqual(a, b)`.

---

## Context Rules

`kit.contextRuleManager` (type `OZContextRuleManager`) creates, lists, updates, and removes context rules.

### The Default rule

Every smart account is deployed with one rule at `id = 0`: context type `OZContextRuleTypeDefault`, name `"multisig"` (assigned by the account contract's constructor), signers `[initial passkey]`, policies `[]` unless constructor policies were supplied (see [Installing policies at deploy](#installing-policies-at-deploy)). A rule of type Default matches any operation, and an account may hold several rules of type Default (the [backup rule](#backup-rule-for-recovery) is one). Add signers/policies to rule 0 freely, but do not remove it unless you have added a rule of equivalent or greater coverage; otherwise the account becomes unusable.

### OZContextRuleType

A sealed hierarchy with four variants that determine which invocations a rule applies to:

```dart
import 'dart:typed_data';

sealed class OZContextRuleType { const OZContextRuleType(); /* ... */ }

final class OZContextRuleTypeDefault extends OZContextRuleType {
  const OZContextRuleTypeDefault();
}
final class OZContextRuleTypeCallContract extends OZContextRuleType {
  const OZContextRuleTypeCallContract(this.contractAddress); // C-address String
  final String contractAddress;
}
final class OZContextRuleTypeCreateContract extends OZContextRuleType {
  OZContextRuleTypeCreateContract(Uint8List wasmHash); // copies; 32 bytes
  final Uint8List wasmHash;
}
final class OZContextRuleTypeCreateContractExternalRef extends OZContextRuleType {
  const OZContextRuleTypeCreateContractExternalRef(this.owner, this.tag); // owner C-address, tag String
  final String owner;
  final String tag;
}
```

On-chain encoding:

```
Default         ->  Vec([Symbol("Default")])
CallContract    ->  Vec([Symbol("CallContract"), Address(contractAddress)])
CreateContract  ->  Vec([Symbol("CreateContract"), Bytes(wasmHash)])
CreateContractExternalRef  ->  Vec([Symbol("CreateContractExternalRef"), Address(owner), String(tag)])
```

Automatic rule resolution matches a create-contract invocation whose executable
is a CAP-85 external reference to an `OZContextRuleTypeCreateContractExternalRef`
rule with the same owner and tag, or to a Default rule. For a Stellar Asset
Contract executable, which carries neither a wasm hash nor a reference, it
throws `SmartAccountInvalidInput` during signing.

The `OZBuilders` static helpers wrap construction with validation:

```dart
import 'dart:typed_data';

// From your app: factoryContractId (String, C-address), factoryTag (String), wasmHash32Bytes (Uint8List), wasmHashHex (String)
final defaultCtx = OZBuilders.createDefaultContextType();
final callCtx    = OZBuilders.createCallContractContextType('CB26VN37RCVNTHJZDEPK6IRO2MMTS3Z2IEO5JD5BINY2OOJ5KKJG7NKY'); // validates C-address
final createCtx1 = OZBuilders.createCreateContractContextTypeFromHex(wasmHashHex); // 64 hex chars, 0x prefix ok
final createCtx2 = OZBuilders.createCreateContractContextTypeFromBytes(wasmHash32Bytes); // 32 bytes
final refCtx     = OZBuilders.createCreateContractExternalRefContextType(factoryContractId, factoryTag); // owner C-address, tag of its executable reference
```

### addContextRule

```dart
Future<OZTransactionResult> addContextRule({
  required OZContextRuleType contextType,
  required String name,                              // max 20 UTF-8 bytes
  int? validUntil,                                   // ledger sequence, null = no expiration
  required List<OZSmartAccountSigner> signers,
  Map<String, OZPolicyInstallParams> policies = const <String, OZPolicyInstallParams>{}, // C-address -> install params
  List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
});
```

Create a rule that applies to a specific token contract, signed by two delegated signers:

```dart
// From your app: kit (OZSmartAccountKit)
final signerA = OZDelegatedSigner('GA7QYNF7SOWQ3GLR2BGMZEHXAVIRZA4KVWLTJJFC7MGXUA74P7UJVSGZ');
final signerB = OZDelegatedSigner('GD7LROI3D5VBYDOIQXRAJTAFFZM7DLJERBY47EEFD4BT4LRU5EML5J53');

final result = await kit.contextRuleManager.addContextRule(
  contextType: OZContextRuleTypeCallContract(
    'CDLZFC3SYJYDZT7K67VZ75HPJVIEUVNIXF47ZG2FB2RMQQVU2HHGCYSC',
  ),
  name: 'TokenTransfers', // <= 20 bytes
  signers: <OZSmartAccountSigner>[signerA, signerB],
);
if (result.success) print('Rule added, tx ${result.hash}');
```

To create a rule **with a policy already attached in one step**, populate the `policies` map — each value is an `OZPolicyInstallParams` (a typed subclass such as `OZSimpleThresholdPolicyParams`, or `OZRawPolicyParams` to wrap a pre-encoded `XdrSCVal` for a custom policy). The manager encodes it internally (see [Policies](#policies) for the install-param shapes):

```dart
// From your app: kit (OZSmartAccountKit)
// From the setup above: signerA (OZDelegatedSigner), signerB (OZDelegatedSigner)
await kit.contextRuleManager.addContextRule(
  contextType: OZContextRuleTypeCallContract(
    'CDLZFC3SYJYDZT7K67VZ75HPJVIEUVNIXF47ZG2FB2RMQQVU2HHGCYSC',
  ),
  name: 'Guarded',
  signers: <OZSmartAccountSigner>[signerA, signerB],
  policies: <String, OZPolicyInstallParams>{
    'CAZJ3UVRY3R3S5C5BH32GMYBRSN23N75ZEEXEOLXOUUAHDFIMVP4AXUC':
        OZSimpleThresholdPolicyParams(threshold: 2),
  },
);
```

```dart
// WRONG: signers empty AND policies empty -> SmartAccountInvalidInput (a rule needs at least one signer or one policy)
// CORRECT: supply at least one signer or one policy
```

The convenience methods on `kit.policyManager` (next section) cannot create a rule; they only install onto an existing one. To create a rule with a policy in a single transaction, use the `policies` map here.

### OZParsedContextRule

```dart
class OZParsedContextRule {
  final int id;
  final OZContextRuleType contextType;
  final String name;
  final List<OZSmartAccountSigner> signers; // aligned with signerIds
  final List<int> signerIds;
  final List<String> policies;              // C-addresses, aligned with policyIds
  final List<int> policyIds;
  final int? validUntil;
}
```

### Listing and reading rules

```dart
Future<List<OZParsedContextRule>> listContextRules({int? maxScanId});
Future<List<XdrSCVal>> getAllContextRules({int? maxScanId});
Future<XdrSCVal> getContextRule(int id);          // raw rule struct
Future<int> getContextRulesCount();
```

```dart
// From your app: kit (OZSmartAccountKit)
final rules = await kit.contextRuleManager.listContextRules();
for (final rule in rules) {
  print('Rule #${rule.id}: ${rule.name} (${rule.contextType})');
  print('  signers: ${rule.signers.length}  policies: ${rule.policies.length}');
  if (rule.validUntil != null) print('  valid until ledger ${rule.validUntil}');
}
```

IDs are monotonically increasing and never reused, so removed rules leave gaps. `listContextRules` scans IDs `0` up to `maxScanId` (default `config.maxContextRuleScanId`, which is `50`) and skips only a rule the contract reports missing; every other simulation failure throws `SmartAccountTransactionSimulationFailed` (5001). Raise the cap if the account has accumulated more than 50 rules over its lifetime.

`getContextRule(id)` returns the **raw** rule `XdrSCVal` (the contract's `get_context_rule` struct). You need this raw form for the `set_threshold` fast-path below.

### updateName

```dart
Future<OZTransactionResult> updateName({
  required int id,
  required String name,
  List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
});
```

```dart
// From your app: kit (OZSmartAccountKit)
await kit.contextRuleManager.updateName(id: 1, name: 'TokenTransfers');
```

Names do not affect matching or enforcement.

### updateValidUntil

Set or clear a rule's expiration ledger. Pass `null` to remove expiration.

```dart
Future<OZTransactionResult> updateValidUntil({
  required int id,
  int? validUntil,
  List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
});
```

```dart
// From your app: kit (OZSmartAccountKit)
// Expire a rule roughly one week out. Read the current ledger from the kit's
// RPC endpoint.
final latest = (await SorobanServer(kit.config.rpcUrl).getLatestLedger()).sequence!;
final inAWeek = latest + 7 * Util.ledgersPerDay;
await kit.contextRuleManager.updateValidUntil(id: 1, validUntil: inAWeek);

// Remove expiration
await kit.contextRuleManager.updateValidUntil(id: 1, validUntil: null);
```

`validUntil` is the last ledger at which the rule applies. After that ledger, a call that names the rule fails with 3002 `UnvalidatedContext`; the contract does not fall back to another rule. Expired rules remain on-chain until `removeContextRule`, and `listContextRules` still returns them; automatic resolution leaves out every rule whose `validUntil` lies before the latest ledger.

### removeContextRule

```dart
Future<OZTransactionResult> removeContextRule({
  required int id,
  List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
});
```

```dart
// From your app: kit (OZSmartAccountKit)
await kit.contextRuleManager.removeContextRule(id: 3);
```

Do not remove rule `0` (Default) unless you have added equivalent coverage.

### A multi-field rule edit is NOT atomic

Adding a signer, installing a policy, and changing the expiry are each a separate on-chain submission; there is no batched rule-edit call. The non-obvious consequence an agent cannot infer from the signatures:

**Add-signer changes the rule's auth context: HALT and reload.** The contract re-evaluates the rule's signer set on each call. A rule without policies needs every one of its signers, so a policy install or expiry update issued after an add-signer in the **same logical edit** is rejected by the new context. Ordering hint: apply policy/expiry changes first; then, if a signer was added and any policy/expiry work still remains, HALT: re-fetch the rule from chain and resubmit the leftover changes against the fresh state. The signers you read into local state before the add are now stale.

---

## Policies

`kit.policyManager` (type `OZPolicyManager`) installs and removes policies on a context rule. A policy is a separate, already-deployed Soroban contract. Policy contracts are shared network-wide (one deployment serves all smart accounts); you supply the C-address and per-account install parameters.

### Policy address discovery

You need a deployed policy contract C-address before installing it. Sources: published OpenZeppelin addresses for the network you target, or deploy your own policy contract and use its address. A testnet policy address fails on mainnet (and vice-versa) with contract-not-found during simulation. `policyAddress` must be a valid C-address; an invalid strkey throws `SmartAccountInvalidAddress` at input validation.

### Installing policies at deploy

Policies can be installed on the Default rule when the wallet is created, via the
contract constructor: pass `policies` to `createWallet` or
`deployPendingCredential`, or set `OZSmartAccountConfig.defaultPolicies` as a
kit-wide default. A per-call `policies` map must equal `defaultPolicies` or an
entry of `OZSmartAccountConfig.acceptedPolicySets`, because every device checks
a wallet's constructor policies against these sets; other maps throw
`SmartAccountInvalidInput` (7003). The map is validated before the passkey
ceremony starts, so an invalid configuration never orphans a fresh credential.

```dart
// From your app: kit (OZSmartAccountKit, whose config lists this policies map in acceptedPolicySets), thresholdPolicyAddress (String)
final result = await kit.walletOperations.createWallet(
  policies: {
    thresholdPolicyAddress: OZSimpleThresholdPolicyParams(threshold: 1),
  },
);
```

Constraints at deploy time: a spending-limit policy installs only on
call-contract rules, so it can never be a constructor policy (the Default rule
is not a call-contract rule; on-chain error 3227). A threshold must not exceed
the rule's signer count, and the freshly created rule has exactly one signer
(the creating passkey), so only `threshold: 1` is valid (error 3201 otherwise).
Threshold 1 stays meaningful as signers are added later: the rule remains
1-of-N, the backup-passkey pattern, instead of the no-policy default of
N-of-N.

### Installing a policy — addPolicy

`addPolicy` is the generic entry point for every policy contract. It takes an `OZPolicyInstallParams`; the manager encodes it internally. Use the same value on both surfaces: `addContextRule(policies: {policyAddr: params})` to attach a policy when the rule is created, and `addPolicy(installParams: params)` to attach it to an existing rule later. For the three built-in policy types use the typed subclasses; for any other policy contract wrap a pre-encoded `XdrSCVal` in `OZRawPolicyParams`. The convenience methods below are shortcuts for the built-in types on an already-existing rule.

```dart
Future<OZTransactionResult> addPolicy({
  required int contextRuleId,
  required String policyAddress,
  required OZPolicyInstallParams installParams,
  List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
});
```

The install-param map shape each policy encodes. Map keys are `Symbol`s. The built-in typed subclasses emit each map in the contract's expected key order (WeightedThreshold's nested `signer_weights` map is XDR-byte sorted by the SDK). If you hand-build an `XdrSCVal` for a custom policy and wrap it in `OZRawPolicyParams`, you are responsible for nested-map ordering.

```
SimpleThreshold    -> map{ Symbol("threshold"): U32 }
SpendingLimit      -> map{ Symbol("period_ledgers"): U32, Symbol("spending_limit"): I128 }
WeightedThreshold  -> map{ Symbol("signer_weights"): map{ <signerScVal>: U32, ... },
                           Symbol("threshold"): U32 }
```

The `OZPolicyInstallParams` sealed hierarchy — `OZSimpleThresholdPolicyParams`, `OZWeightedThresholdPolicyParams`, `OZSpendingLimitPolicyParams`, and `OZRawPolicyParams` — is public. Pass an instance directly; the manager calls `toScVal()` internally. `OZRawPolicyParams` wraps a pre-encoded `XdrSCVal` for policy contracts not modelled by a dedicated subclass.

Compact SimpleThreshold example via the generic path:

```dart
// From your app: kit (OZSmartAccountKit)
await kit.policyManager.addPolicy(
  contextRuleId: 0,
  policyAddress: 'CAZJ3UVRY3R3S5C5BH32GMYBRSN23N75ZEEXEOLXOUUAHDFIMVP4AXUC',
  installParams: OZSimpleThresholdPolicyParams(threshold: 2),
);
```

Custom policy example. The keys (`allowed_contracts`, `max_per_tx`) and the address inside are illustrative of a hypothetical custom policy — only SimpleThreshold, WeightedThreshold, and SpendingLimit are built in, with the install-param shapes shown above. Wrap the hand-built `XdrSCVal` in `OZRawPolicyParams`:

```dart
// From your app: kit (OZSmartAccountKit)
final installParams = OZRawPolicyParams(
  XdrSCVal.forMap(<XdrSCMapEntry>[
    XdrSCMapEntry(
      XdrSCVal.forSymbol('allowed_contracts'),
      XdrSCVal.forVec(<XdrSCVal>[
        XdrSCVal.forContractAddress('CDLZFC3SYJYDZT7K67VZ75HPJVIEUVNIXF47ZG2FB2RMQQVU2HHGCYSC'),
      ]),
    ),
    XdrSCMapEntry(XdrSCVal.forSymbol('max_per_tx'), XdrSCVal.forU32(10)),
  ]),
);
await kit.policyManager.addPolicy(
  contextRuleId: 0,
  policyAddress: 'CAZJ3UVRY3R3S5C5BH32GMYBRSN23N75ZEEXEOLXOUUAHDFIMVP4AXUC', // replace with your deployed custom-policy C-address
  installParams: installParams,
);
```

### Convenience shortcuts — for an already-existing rule only

These three methods build the typed params for you and call `addPolicy` internally. They install onto an **existing** context rule; they cannot create the rule. To create a rule and attach a policy in one transaction, use `addContextRule(policies: ...)` with an `OZPolicyInstallParams`.

#### addSimpleThreshold — M-of-N

```dart
Future<OZTransactionResult> addSimpleThreshold({
  required int contextRuleId,
  required String policyAddress,
  required int threshold, // >= 1
  List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
});
```

```dart
// From your app: kit (OZSmartAccountKit)
// 2-of-3 on the Default rule
await kit.policyManager.addSimpleThreshold(
  contextRuleId: 0,
  policyAddress: 'CAZJ3UVRY3R3S5C5BH32GMYBRSN23N75ZEEXEOLXOUUAHDFIMVP4AXUC',
  threshold: 2,
);
```

threshold must satisfy `1 <= threshold <= rule.signers.length`; 0 is rejected client-side (`SmartAccountInvalidInput`); `> signers.length` yields contract error 3201 InvalidThreshold.

#### addWeightedThreshold — weighted voting

Each signer carries a weight; the sum of approving weights must reach `threshold`. Weight-map keys are `OZSmartAccountSigner` values that must match exactly what is stored on the rule.

```dart
Future<OZTransactionResult> addWeightedThreshold({
  required int contextRuleId,
  required String policyAddress,
  required Map<OZSmartAccountSigner, int> signerWeights,
  required int threshold,
  List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
});
```

```dart
// From your app: kit (OZSmartAccountKit)
final admin = OZDelegatedSigner('GA7QYNF7SOWQ3GLR2BGMZEHXAVIRZA4KVWLTJJFC7MGXUA74P7UJVSGZ');
final lead  = OZDelegatedSigner('GD7LROI3D5VBYDOIQXRAJTAFFZM7DLJERBY47EEFD4BT4LRU5EML5J53');
final dev   = OZDelegatedSigner('GDQP2KPQGKIHYJGXNUIYOMHARUARCA7DJT5FO2FFOOKY3B2WSQHG4W37');

await kit.policyManager.addWeightedThreshold(
  contextRuleId: 1,
  policyAddress: 'CAF4OCRIB73T5777UWAQS7KGOG6WVIZ3EFXNNUYSPFSBKW2Q5XEIOSPW',
  signerWeights: <OZSmartAccountSigner, int>{admin: 50, lead: 30, dev: 20},
  threshold: 80, // admin+lead passes; lead+dev (50) does not
);
```

A weighted signer that is not also on the rule's signer list can never sign, so it can never contribute to the threshold — add it to the rule first.

#### addSpendingLimit — rolling rate limit

Caps the total amount transferred by the rule's context within a rolling window measured in ledgers. The policy intercepts a `transfer` invocation (argument 2 read as `i128`), so it applies to any SEP-41 token.

```dart
Future<OZTransactionResult> addSpendingLimit({
  required int contextRuleId,
  required String policyAddress,
  required String spendingLimit, // decimal string, e.g. "1000" or "10.5"
  required int periodLedgers,    // window in ledgers (~5 s each)
  int decimals = 7,             // scale used to convert spendingLimit to base units
  List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
});
```

Period constants from `Util`: `Util.ledgersPerHour` (720), `Util.ledgersPerDay` (17280). There is no week constant — compute `7 * Util.ledgersPerDay`.

```dart
// From your app: kit (OZSmartAccountKit)
// Limit the account to 1000 XLM per day when calling the native XLM SAC
const nativeSac = 'CDLZFC3SYJYDZT7K67VZ75HPJVIEUVNIXF47ZG2FB2RMQQVU2HHGCYSC';

// 1. Create a CallContract rule scoping the policy to the native SAC.
await kit.contextRuleManager.addContextRule(
  contextType: OZContextRuleTypeCallContract(nativeSac),
  name: 'XlmDailyLimit',
  signers: <OZSmartAccountSigner>[OZDelegatedSigner('GA7QYNF7SOWQ3GLR2BGMZEHXAVIRZA4KVWLTJJFC7MGXUA74P7UJVSGZ')],
);

// 2. Install the policy on that rule.
final rules = await kit.contextRuleManager.listContextRules();
final ruleId = rules.lastWhere((r) => r.contextType == OZContextRuleTypeCallContract(nativeSac)).id;
await kit.policyManager.addSpendingLimit(
  contextRuleId: ruleId,
  policyAddress: 'CBQE7L3UNP5IR4I7IBKLS7NV256WHR5TTH26HTMUIK7WXJC6J64RSE2L',
  spendingLimit: '1000', // decimal string; SDK converts to base units (decimals defaults to 7)
  periodLedgers: Util.ledgersPerDay,
);
```

```dart
// WRONG: installing SpendingLimit on a Default rule -> contract error 3227 OnlyCallContractAllowed
// CORRECT: install on a CallContract(target-token) rule
```

Internally, `addSpendingLimit` and the underlying `OZSpendingLimitPolicyParams` carry the limit as a `BigInt` in base units. See [BigInt for i128 amounts](#bigint-for-i128) — never clamp these to a Dart `int`/JS `Number`.

### Editing an installed policy's params

There is **no in-place policy-update call**. To change a non-threshold policy's install params (e.g. a SpendingLimit's amount or period, a WeightedThreshold's weight map) you MUST `removePolicy` (or `removePolicyByAddress`) then `addPolicy` with the new `OZPolicyInstallParams`. The lone exception is a threshold-only change on SimpleThreshold/WeightedThreshold, which uses the `set_threshold` fast-path below.

```dart
// From your app: kit (OZSmartAccountKit), policyC (String)
// Remove, then re-add with the new install params.
await kit.policyManager.removePolicyByAddress(contextRuleId: 1, policyAddress: policyC);
await kit.policyManager.addPolicy(
  contextRuleId: 1,
  policyAddress: policyC,
  installParams: OZSpendingLimitPolicyParams(
    spendingLimit: BigInt.from(5000000000), // base units (500 at 7 decimals)
    periodLedgers: Util.ledgersPerDay,
  ),
);
```

### set_threshold fast-path — change a threshold without remove + re-add

A threshold-only change does NOT require removing and re-installing the policy. Both the SimpleThreshold and WeightedThreshold policy contracts export a `set_threshold(threshold, context_rule, smart_account)` function. Call it directly through the smart account.

Contract signature: `set_threshold(threshold: u32, context_rule: ContextRule, smart_account: Address)`. The `context_rule` argument is the **full rule struct**, not its id — so you must re-fetch the raw rule via `getContextRule(...)` immediately before the call and pass it as-is. Re-fetch right before to avoid acting on a stale rule (signer/policy edits change the struct).

```dart
// From your app: kit (OZSmartAccountKit)
final policyAddress = 'CAZJ3UVRY3R3S5C5BH32GMYBRSN23N75ZEEXEOLXOUUAHDFIMVP4AXUC';
const contextRuleId = 1;

// Re-fetch the raw rule struct immediately before the call (stale-rule caveat).
final rawRule = await kit.contextRuleManager.getContextRule(contextRuleId);

// Single-passkey fast path. set_threshold calls smart_account.require_auth().
// A direct contractCall on the policy works only under a matching rule whose
// authorization does not call back into this policy: the smart account enforces
// the rule's policies, and the host refuses to re-enter a running contract.
// executeAndSubmit (used here) needs a rule that covers the smart account's own
// execute call; it checks authorization before it calls the policy.
final result = await kit.transactionOperations.executeAndSubmit(
  target: policyAddress,
  targetFn: 'set_threshold',
  targetArgs: <XdrSCVal>[
    XdrSCVal.forU32(3),                                                  // new threshold
    rawRule,                                                             // full ContextRule struct
    XdrSCVal.forAddress(Address.forContractId(kit.contractId!).toXdr()), // smart account
  ],
);
if (result.success) print('threshold updated: ${result.hash}');
```

Multi-signer variant — same args, routed through the multi-signer pipeline:

```dart
// From your app: kit (OZSmartAccountKit), selectedSigners (List<OZSelectedSigner>, the signers that approve the change)
// From the setup above: policyAddress (String), rawRule (XdrSCVal)
await kit.multiSignerManager.multiSignerExecuteAndSubmit(
  target: policyAddress,
  targetFn: 'set_threshold',
  targetArgs: <XdrSCVal>[
    XdrSCVal.forU32(3),
    rawRule,
    XdrSCVal.forAddress(Address.forContractId(kit.contractId!).toXdr()),
  ],
  selectedSigners: selectedSigners, // non-empty
);
```

### removePolicy — by ID

Policy IDs align positionally with `OZParsedContextRule.policies` via `OZParsedContextRule.policyIds`.

```dart
Future<OZTransactionResult> removePolicy({
  required int contextRuleId,
  required int policyId,
  List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
});
```

```dart
// From your app: kit (OZSmartAccountKit)
final rule = (await kit.contextRuleManager.listContextRules()).firstWhere((r) => r.id == 0);
if (rule.policyIds.isNotEmpty) {
  await kit.policyManager.removePolicy(contextRuleId: 0, policyId: rule.policyIds.first);
}
```

### removePolicyByAddress — by address

Convenience overload that resolves the on-chain ID internally by matching the policy contract address.

```dart
Future<OZTransactionResult> removePolicyByAddress({
  required int contextRuleId,
  required String policyAddress,
  List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
});
```

```dart
// From your app: kit (OZSmartAccountKit)
await kit.policyManager.removePolicyByAddress(
  contextRuleId: 0,
  policyAddress: 'CAZJ3UVRY3R3S5C5BH32GMYBRSN23N75ZEEXEOLXOUUAHDFIMVP4AXUC',
);
```

Throws `SmartAccountInvalidInput` if the policy is not on the rule.

---

## Multi-Signer Operations

`kit.multiSignerManager` (type `OZMultiSignerManager`) coordinates a transaction across more than one signer — multiple passkeys, one or more external wallets, Ed25519 keys, or a mix. Use it when a rule requires a threshold `> 1`, or to collect signatures from separate devices/users.

### Entry points

- **Any state-changing manager method with `selectedSigners` non-empty** — signer/policy/context-rule edits, threshold changes.
- **`multiSignerTransfer`** — SEP-41 `transfer` on a token contract.
- **`multiSignerContractCall`**: arbitrary contract call authorized under a matching context rule (`CallContract(target)` or `Default`).
- **`multiSignerAdminContractCall`**: a wallet change that no manager builds, such as `upgrade` on the smart account, signed on the admin signing path.
- **`multiSignerExecuteAndSubmit`** — arbitrary call routed through the smart account's own `execute(target, target_fn, target_args)` entry point; the target sees the smart account as the invoker.

### Single-passkey collapse rule

The routing condition is exactly `selectedSigners.isEmpty`. The connected passkey is never added implicitly: a non-empty list routes to the multi-signer pipeline, where every passkey selector needs `keyData`. One complete selector is valid; the multi-signer entry points reject an empty list.

```dart
// From your app: kit (OZSmartAccountKit), r (String, the recipient), tokenC (String)
// WRONG: a bare passkey selector without keyData -> the multi-signer pipeline
//        throws SmartAccountInvalidInput before any prompt.
await kit.multiSignerManager.multiSignerTransfer(
  tokenContract: tokenC, recipient: r, amount: '1',
  selectedSigners: <OZSelectedSigner>[OZSelectedSignerPasskey()],
);
// CORRECT: for connected-passkey-only, use the single-signer transfer (no selectedSigners).
await kit.transactionOperations.transfer(tokenContract: tokenC, recipient: r, amount: '1');
```

When you genuinely need more than one signer, list every signer that will sign (including the connected passkey if it participates) and populate each selector fully.

### OZSelectedSigner

A sealed hierarchy with three variants:

```dart
import 'dart:typed_data';

sealed class OZSelectedSigner { const OZSelectedSigner(); }

final class OZSelectedSignerPasskey extends OZSelectedSigner {
  const OZSelectedSignerPasskey({
    this.credentialId,        // String? Base64URL, for tracking/lastUsed
    this.credentialIdBytes,   // Uint8List? raw -> WebAuthn allowCredentials hint
    this.keyData,             // Uint8List? 65-byte pubkey || credentialId
    this.transports,          // List<String>? e.g. ['internal', 'hybrid']
  });
  final String? credentialId;
  final Uint8List? credentialIdBytes;
  final Uint8List? keyData;
  final List<String>? transports;
}

final class OZSelectedSignerEd25519 extends OZSelectedSigner {
  const OZSelectedSignerEd25519({required this.verifierAddress, required this.publicKey});
  final String verifierAddress; // C-address of the Ed25519 verifier
  final Uint8List publicKey;    // 32-byte Ed25519 public key
}

final class OZSelectedSignerWallet extends OZSelectedSigner {
  const OZSelectedSignerWallet(this.address); // G-address of the delegated signer
  final String address;
}
```

Each `OZSelectedSignerPasskey` triggers one OS WebAuthn prompt. `OZSelectedSignerWallet` and `OZSelectedSignerEd25519` sign through `kit.externalSigners`.

#### keyData-null rule (passkey selectors)

In a multi-signer ceremony, every `OZSelectedSignerPasskey` MUST carry non-null `keyData`. Signer reconstruction is hoisted **outside** the per-entry loop; a `keyData: null` passkey selector throws `SmartAccountInvalidInput` ("keyData is required for passkey signers for rule resolution") before any prompt.

```dart
import 'dart:convert';

// From your app: cred (OZStoredCredential), onChainSigner (OZExternalSigner)
// WRONG: a passkey selector in a multi-signer list with keyData null
final p = OZSelectedSignerPasskey(credentialId: cred.credentialId); // keyData null -> throws

// CORRECT: supply keyData (and credentialIdBytes for allowCredentials routing)
final passkeySigner = OZSelectedSignerPasskey(
  credentialId: cred.credentialId,                  // Base64URL
  credentialIdBytes: base64Url.decode(base64Url.normalize(cred.credentialId)),
  keyData: onChainSigner.keyData,                   // pubkey || credId from the parsed rule
  transports: cred.transports,                      // null is fine
);
```

### Inbound mapping: on-chain signer to OZSelectedSigner

Build an `OZSelectedSigner` from a signer read off a parsed rule. Discriminate by `OZExternalSigner.keyData` length using the constants in `SmartAccountConstants`: `> secp256r1PublicKeySize` (65) is a WebAuthn passkey (65-byte pubkey followed by the credential id); `== ed25519PublicKeySize` (32) is an Ed25519 signer.

```dart
// From your app: contextRuleId (int), kit (OZSmartAccountKit)
final rule = (await kit.contextRuleManager.listContextRules())
    .firstWhere((r) => r.id == contextRuleId);

final available = <OZSelectedSigner>[];
for (final signer in rule.signers) {
  if (signer is OZExternalSigner &&
      signer.keyData.length == SmartAccountConstants.ed25519PublicKeySize) {
    // Ed25519 external signer
    if (kit.externalSigners.canSignEd25519For(
          verifierAddress: signer.verifierAddress, publicKey: signer.keyData)) {
      available.add(OZSelectedSignerEd25519(
        verifierAddress: signer.verifierAddress,
        publicKey: signer.keyData,
      ));
    }
  } else if (signer is OZExternalSigner &&
      signer.keyData.length > SmartAccountConstants.secp256r1PublicKeySize) {
    // WebAuthn passkey: keyData = 65-byte pubkey || credentialId
    final credIdStr = OZSmartAccountBuilders.getCredentialIdStringFromSigner(signer);
    if (credIdStr == null) continue;
    final credIdBytes = OZSmartAccountBuilders.getCredentialIdFromSigner(signer);
    final stored = await kit.credentialManager.getCredential(credIdStr);
    available.add(OZSelectedSignerPasskey(
      credentialId: credIdStr,
      credentialIdBytes: credIdBytes,        // raw credential id bytes
      keyData: signer.keyData,               // MUST be non-null (keyData-null rule)
      transports: stored?.transports,        // look up via the credential manager
    ));
  } else if (signer is OZDelegatedSigner) {
    if (await kit.externalSigners.canSignFor(signer.address)) {
      available.add(OZSelectedSignerWallet(signer.address));
    }
  }
}
```

`kit.externalSigners.canSignFor(String)` is `async` (returns `Future<bool>`); `canSignEd25519For({verifierAddress, publicKey})` is synchronous (returns `bool`).

### multiSignerTransfer

```dart
Future<OZTransactionResult> multiSignerTransfer({
  required String tokenContract,
  required String recipient,
  required String amount,                 // decimal string, converted to base units
  int? decimals,                          // token decimal scale; null fetches decimals() on-chain
  required List<OZSelectedSigner> selectedSigners,
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
});
```

A 2-of-2 transfer with the connected passkey plus an external wallet:

```dart
import 'dart:convert';

// From your app: kit (OZSmartAccountKit), onChainPasskeySigner (OZExternalSigner)
final passkey = OZSelectedSignerPasskey(
  credentialId: kit.credentialId,
  credentialIdBytes: kit.credentialId == null
      ? null
      : base64Url.decode(base64Url.normalize(kit.credentialId!)),
  keyData: onChainPasskeySigner.keyData, // from the parsed rule
);
final wallet = OZSelectedSignerWallet('GA7QYNF7SOWQ3GLR2BGMZEHXAVIRZA4KVWLTJJFC7MGXUA74P7UJVSGZ');

final result = await kit.multiSignerManager.multiSignerTransfer(
  tokenContract: 'CDLZFC3SYJYDZT7K67VZ75HPJVIEUVNIXF47ZG2FB2RMQQVU2HHGCYSC',
  recipient: 'GD7LROI3D5VBYDOIQXRAJTAFFZM7DLJERBY47EEFD4BT4LRU5EML5J53',
  amount: '100',
  selectedSigners: <OZSelectedSigner>[passkey, wallet],
);
if (result.success) print('Multi-sig transfer ok: ${result.hash}');
```

### multiSignerContractCall

Direct call to an external contract, authorized under a matching context rule: a `CallContract` rule on the target or a `Default` rule. It refuses every wallet change, including a nested one such as a wallet function that the target contract calls, with `SmartAccountInvalidInput` (7003) before the kit asks a signer. To change the wallet, submit the wallet function directly through [multiSignerAdminContractCall](#multisigneradmincontractcall).

```dart
Future<OZTransactionResult> multiSignerContractCall({
  required String target,                 // C-address
  required String targetFn,
  List<XdrSCVal> targetArgs = const <XdrSCVal>[],
  required List<OZSelectedSigner> selectedSigners,
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
});
```

```dart
// From your app: kit (OZSmartAccountKit)
// From the section multiSignerTransfer: passkey (OZSelectedSignerPasskey), wallet (OZSelectedSignerWallet)
// expiration_ledger is an ABSOLUTE ledger sequence: current + window.
final current = (await SorobanServer(kit.config.rpcUrl).getLatestLedger()).sequence!;
final expirationLedger = current + Util.ledgersPerHour; // absolute future ledger
final args = <XdrSCVal>[
  XdrSCVal.forAddress(Address.forContractId(kit.contractId!).toXdr()),
  XdrSCVal.forAddress(Address.forContractId('CDLZFC3SYJYDZT7K67VZ75HPJVIEUVNIXF47ZG2FB2RMQQVU2HHGCYSC').toXdr()),
  Util.bigIntToI128ScVal(
    OZTransactionOperations.amountToBaseUnits('100', decimals: 7),
  ),
  XdrSCVal.forU32(expirationLedger),
];
await kit.multiSignerManager.multiSignerContractCall(
  target: 'CDLZFC3SYJYDZT7K67VZ75HPJVIEUVNIXF47ZG2FB2RMQQVU2HHGCYSC',
  targetFn: 'approve',
  targetArgs: args,
  selectedSigners: <OZSelectedSigner>[passkey, wallet],
);
```

### multiSignerAdminContractCall

```dart
Future<OZTransactionResult> multiSignerAdminContractCall({
  required String target,
  required String targetFn,
  List<XdrSCVal> targetArgs = const <XdrSCVal>[],
  required List<OZSelectedSigner> selectedSigners,
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
});
```

The multi-signer form of `adminContractCall`: it signs a wallet change, such as `upgrade` on the smart account, on the admin signing path under the rules of [adminContractCall](./smart_accounts.md#admincontractcall). `selectedSigners` names the signers as for `multiSignerContractCall`.

### multiSignerExecuteAndSubmit

Routes through the smart account's `execute(target, target_fn, target_args)` entry point; the target sees the smart account contract as the `require_auth` caller. It signs on the admin path, with `execute` as the one wallet change of the authorization tree. The connected wallet as `target` fails the simulation; see [adminContractCall](./smart_accounts.md#admincontractcall).

```dart
Future<OZTransactionResult> multiSignerExecuteAndSubmit({
  required String target,
  required String targetFn,
  List<XdrSCVal> targetArgs = const <XdrSCVal>[],
  required List<OZSelectedSigner> selectedSigners,
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds,
});
```

```dart
// From your app: kit (OZSmartAccountKit)
// Governance vote authorized by two wallet signers
await kit.multiSignerManager.multiSignerExecuteAndSubmit(
  target: 'CDLZFC3SYJYDZT7K67VZ75HPJVIEUVNIXF47ZG2FB2RMQQVU2HHGCYSC',
  targetFn: 'vote',
  targetArgs: <XdrSCVal>[XdrSCVal.forU32(42), XdrSCVal.forBool(true)],
  selectedSigners: <OZSelectedSigner>[
    OZSelectedSignerWallet('GA7QYNF7SOWQ3GLR2BGMZEHXAVIRZA4KVWLTJJFC7MGXUA74P7UJVSGZ'),
    OZSelectedSignerWallet('GD7LROI3D5VBYDOIQXRAJTAFFZM7DLJERBY47EEFD4BT4LRU5EML5J53'),
  ],
);
```

### OZResolveContextRuleIds (advanced)

```dart
typedef OZResolveContextRuleIds = Future<List<int>> Function(
  XdrSorobanAuthorizationEntry entry,
  int index,
);
```

Without the callback, the SDK resolves one rule ID for each invocation context of an auth entry. It reads the rules through `listContextRules`, which scans the rule IDs lower than `maxContextRuleScanId`. It considers the rules whose type matches the context and leaves out every rule whose `validUntil` lies before the latest ledger. `listContextRules` still returns such rules. The signers that sign are the `selectedSigners` of a multi-signer call, or the connected passkey on the single-passkey path.

- Exactly one rule remains: the SDK uses it, whatever its signers.
- Several rules remain: three steps compare them with the signers that sign. First, a rule whose signers are exactly those signers; second, a rule without policies whose signers are all among those signers. The first of these two steps that leaves exactly one rule decides. Third, when the second step finds no rule and at least one signer signs, the SDK looks at the rules with policies, a Default rule included. It takes the one whose signers include every signer that signs. Its policies decide on chain whether those signers suffice.
- In the first two steps, a rule for the specific context (a contract call, a contract creation) is preferred over a Default rule. A Default rule matches any operation.

Provide a callback when automatic resolution cannot choose one rule or to bypass auto-resolution. A call that names an expired rule through the callback fails in the contract with 3002 `UnvalidatedContext`.

```dart
// From your app: kit (OZSmartAccountKit), recipient (String), signers (List<OZSelectedSigner>), tokenSac (String)
// Force all auth entries to use rule 2
Future<List<int>> forceRule2(XdrSorobanAuthorizationEntry e, int i) async => <int>[2];
await kit.multiSignerManager.multiSignerTransfer(
  tokenContract: tokenSac,
  recipient: recipient,
  amount: '10',
  selectedSigners: signers,
  resolveContextRuleIds: forceRule2,
);
```

When automatic resolution cannot choose, signing throws `SmartAccountInvalidInput` before the SDK submits the transaction. `<context>` in the message is the printed form of `OZContextRuleType`: `Default`, `CallContract:<contract address>`, `CreateContract:<WASM hash in lowercase hex>` or `CreateContractExternalRef:<owner>:<tag>`.

When no rule for the context remains, the account needs a rule for the context or a Default rule that has not expired. When such a rule has an ID the scan does not reach, raise `maxContextRuleScanId` or pass the ID through the callback. The message reads:

```text
Invalid input for contextRuleIds: No context rule matches <context>. Add a rule for this context type or a Default rule.
```

When automatic resolution left out expired rules for the context, the message continues with `Automatic resolution left out the rules that expired before ledger <ledger>: <ids>.`

When several rules remain and no step leaves exactly one, pass the intended rule IDs through `resolveContextRuleIds`, as the `forceRule2` example does. The message reads:

```text
Invalid input for contextRuleIds: Unable to resolve a unique context rule for <context>. Pass the rule IDs through resolveContextRuleIds. Matched <n> rules: <ids>.
```

### Custody requirements

An `OZSelectedSignerWallet` (G-address) resolves through `kit.externalSigners`. Register a signing source by either model:

- **In-memory custody (runtime):** `kit.externalSigners.addFromSecret('S...')` for a wallet keypair, or `kit.externalSigners.addEd25519FromRawKey(secretKeyBytes: seed32, verifierAddress: 'C...')` for an Ed25519 external signer. Both are memory-only and never persisted.
- **Adapter custody (kit construction):** supply `config.externalWallet` (an `OZExternalWalletAdapter`) and/or `config.externalEd25519Adapter` (an `OZExternalEd25519SignerAdapter`). The two paths resolve in opposite order: for the wallet adapter the in-memory keypair takes precedence and the adapter is the fallback; for the Ed25519 adapter the adapter is consulted first, then the in-memory key.

```dart
import 'dart:typed_data';

// From your app: ed25519Seed32 (Uint8List), kit (OZSmartAccountKit), walletSecret (String)
// In-memory wallet keypair
await kit.externalSigners.addFromSecret(
  walletSecret, // S... seed read from the app's secure store at runtime
);

// In-memory Ed25519 signer
kit.externalSigners.addEd25519FromRawKey(
  secretKeyBytes: ed25519Seed32, // raw 32-byte seed, NOT an S-strkey
  verifierAddress: 'CB26VN37RCVNTHJZDEPK6IRO2MMTS3Z2IEO5JD5BINY2OOJ5KKJG7NKY',
);
```

### Signing order and prompts

For each auth entry, every `OZSelectedSignerPasskey` signs first, then every `OZSelectedSignerWallet`, then every `OZSelectedSignerEd25519`, each kind in list order. Each `OZSelectedSignerPasskey` triggers one WebAuthn prompt; the SDK passes its `credentialIdBytes` + `transports` as `allowCredentials` so the OS routes to the correct passkey. If a passkey prompt is cancelled, the call fails fast with `WebAuthnCancelled` and remaining signers are not prompted.

### Add-before-remove (signer set safety)

When changing the signer set, add the new signer and confirm success before removing the old one. Never drop the rule below its minimum viable signer set in between — a policy-free rule reduced to zero signers fails with 3004 `NoSignersAndPolicies`, and a failure between two transactions can leave the account unusable. The [Common Scenarios](#common-scenarios) rotation flow shows the pattern.

---

## Common Scenarios

Each flow assumes `final OZSmartAccountKit kit` exists and `connectWallet(...)` succeeded with the stated preconditions. Without a policy, every signer of a rule must sign. A backup signer on rule 0 makes rule 0 need both the passkey and the backup, so the backup gets a rule of its own.

### Backup rule for recovery

Create the backup rule right after the deploy, before the wallet is funded. It is a second rule of type Default that holds only the backup signer and no policy, so the backup alone authorizes any call. The connected passkey authorizes its creation.

```dart
// From your app: kit (OZSmartAccountKit)
// Emergency config 1-of-1: a Default rule with the backup signer only, no policy.
// The backup G-address is an account the user controls through config.externalWallet.
final backupResult = await kit.contextRuleManager.addContextRule(
  contextType: const OZContextRuleTypeDefault(),
  name: 'backup',
  signers: <OZSmartAccountSigner>[
    OZDelegatedSigner('GA7QYNF7SOWQ3GLR2BGMZEHXAVIRZA4KVWLTJJFC7MGXUA74P7UJVSGZ'),
  ],
);
if (!backupResult.success) {
  throw StateError('add_context_rule failed: ${backupResult.error}');
}
```

A second-device passkey or an Ed25519 key works as the backup signer the same way (`OZExternalSigner.webAuthn` or `OZExternalSigner.ed25519` in `signers`).

### Passkey recovery via backup signer (lost device)

**Preconditions.** The [backup rule](#backup-rule-for-recovery) holds a backup `OZDelegatedSigner(G-address)`, and the user still controls that Stellar account through an `OZExternalWalletAdapter` configured on `config.externalWallet`. The original passkey is gone. The smart account's contract ID is known (server-side record or backup); indexer results are unverified candidates.

**Flow.** Register a fresh passkey, connect to the known contract ID with `connectToContract`, then add the new passkey on-chain authorized by the backup signer, and finally remove the old passkey. On such a connection the new passkey signs only through `selectedSigners`. `connectWallet` refuses it, and `confirmPasskeySigner` needs a connection made with a passkey this device approved.

```dart
import 'dart:math';
import 'dart:typed_data';

// From your app: kit (OZSmartAccountKit)
final oldPasskeyCredentialIdBase64Url = /* fetched from your backup */ '';
final knownContractId = /* verified via two independent channels */ '';

// 1. Register a fresh passkey on the new device. 32 cryptographically random
//    bytes each for the challenge and the user id.
final rng = Random.secure();
Uint8List random32() =>
    Uint8List.fromList(List<int>.generate(32, (_) => rng.nextInt(256)));
final webauthn = kit.config.webauthnProvider!;
final reg = await webauthn.register(
  challenge: random32(),
  userId: random32(),
  userName: 'Recovery Device',
);
final newCredBytes = reg.credentialId;

// 2. Connect to the known wallet without a passkey. connectWallet with the new
//    passkey throws SmartAccountWalletProvenanceUnverified (2006,
//    notDerivedAddress): the wallet is at no address derived from it.
await kit.walletOperations.connectToContract(knownContractId);

// 3. The backup signer; it alone satisfies the backup rule.
final backup = OZSelectedSignerWallet('GA7QYNF7SOWQ3GLR2BGMZEHXAVIRZA4KVWLTJJFC7MGXUA74P7UJVSGZ');

// 4. Add the new passkey on-chain, authorized by the backup signer. The
//    selectedSigners list must not be empty: the connection holds no
//    passkey, so an empty list throws SmartAccountValidationException.
final addResult = await kit.signerManager.addPasskey(
  contextRuleId: 0,
  publicKey: reg.publicKey,
  credentialId: newCredBytes,
  selectedSigners: <OZSelectedSigner>[backup],
);
if (!addResult.success) throw StateError('add_signer failed: ${addResult.error}');

// 5. Remove the old passkey, also authorized by the backup signer.
final rule = (await kit.contextRuleManager.listContextRules()).firstWhere((r) => r.id == 0);
final oldIdx = rule.signers.indexWhere((s) =>
    OZSmartAccountBuilders.getCredentialIdStringFromSigner(s) ==
    oldPasskeyCredentialIdBase64Url);
if (oldIdx >= 0) {
  await kit.signerManager.removeSigner(
    contextRuleId: 0,
    signerId: rule.signerIds[oldIdx],
    selectedSigners: <OZSelectedSigner>[backup],
  );
}
```

A raw-Ed25519 backup (an `OZExternalSigner.ed25519` on the backup rule) uses the Ed25519 pipeline and is expressed as `OZSelectedSignerEd25519`, not `OZSelectedSignerWallet`; the verifier address and the in-memory/adapter Ed25519 key must be registered.

### Signer rotation (add new, then remove old)

**Preconditions.** Connected with the current passkey; rule 0 holds that passkey and no policies; the [backup rule](#backup-rule-for-recovery) exists and its signer is registered as in the recovery flow.

**Flow.** The old passkey adds the new one. Rule 0 then holds two passkeys and no policy, so it needs both signatures; the backup authorizes the removal of the old passkey. Add first, never remove first.

```dart
// From your app: kit (OZSmartAccountKit)
// 1. Register the new passkey and add it on-chain; the old passkey authorizes
//    because selectedSigners is empty (single-passkey fast path).
final added = await kit.signerManager.addNewPasskeySigner(
  contextRuleId: 0,
  userName: 'New device',
);
if (!added.transactionResult.success) {
  throw StateError('add_signer failed: ${added.transactionResult.error}');
}
final newCredentialId = added.credentialId;

// 2. Remember the old credential ID BEFORE reconnecting.
final oldCredentialId = kit.credentialId!;

// 3. Reconnect using the new passkey (addNewPasskeySigner already persisted it).
//    connectWallet is tri-state; the connected arm is expected here, so assert it.
final reconn = await kit.walletOperations.connectWallet(
  options: OZConnectWalletOptions(credentialId: newCredentialId),
);
if (reconn is! OZConnectWalletConnected) {
  throw StateError('Failed to reconnect with new passkey');
}

// 4. Remove the old passkey, authorized by the backup signer: rule 0 now needs
//    both passkeys, the backup rule needs only the backup.
final backup = OZSelectedSignerWallet('GA7QYNF7SOWQ3GLR2BGMZEHXAVIRZA4KVWLTJJFC7MGXUA74P7UJVSGZ');
final rule = (await kit.contextRuleManager.listContextRules()).firstWhere((r) => r.id == 0);
final oldIdx = rule.signers.indexWhere((s) =>
    OZSmartAccountBuilders.getCredentialIdStringFromSigner(s) == oldCredentialId);
if (oldIdx < 0) throw StateError('Old passkey not found on rule 0');
await kit.signerManager.removeSigner(
  contextRuleId: 0,
  signerId: rule.signerIds[oldIdx],
  selectedSigners: <OZSelectedSigner>[backup],
);
```

### Debugging failed `__check_auth` via contract error codes

**Preconditions.** A call such as `kit.transactionOperations.transfer(...)`, `kit.signerManager.removeSigner(...)`, or a policy install throws `SmartAccountTransactionSimulationFailed`. The contract rejected the auth check or a policy enforcement hook.

**Flow.** The exception carries the reported contract error in `reportedContractError`, a `ReportedContractError` with an `int code`, or `null`. On stellar-rpc 30.0.1, the error of a failed `__check_auth` reads `HostError: Error(Auth, InvalidAction)`. The code then comes from the diagnostic events, and the message ends with `(contract error in diagnostic events: Error(Contract, #NNNN), contract C...)`. The `, contract C...` part appears only when the event carries a contract ID. Without diagnostic events in the response, only an `Error(Contract, #NNNN)` host error supplies a code. Selection is heuristic, so read the code as a diagnostic hint: an earlier caught error or a foreign contract's colliding code can be the one reported. Map the code to an action, or resolve it with `OZContractErrorCodes.decodeFromSimulationException(e)` to its contract enum and variant name.

```dart
// From your app: kit (OZSmartAccountKit)
try {
  await kit.transactionOperations.transfer(
    tokenContract: 'CDLZFC3SYJYDZT7K67VZ75HPJVIEUVNIXF47ZG2FB2RMQQVU2HHGCYSC',
    recipient: 'GD7LROI3D5VBYDOIQXRAJTAFFZM7DLJERBY47EEFD4BT4LRU5EML5J53',
    amount: '10',
  );
} on SmartAccountTransactionSimulationFailed catch (e) {
  final code = e.reportedContractError?.code;
  final hint = switch (code) {
    3004 => 'NoSignersAndPolicies — rule would have 0 signers and 0 policies; add one first',
    3016 => 'UnauthorizedSigner — signer not on the resolved rule; adjust selectedSigners or pass resolveContextRuleIds',
    3221 => 'SpendingLimit exceeded for the current window; only reachable if a SpendingLimit policy is installed on the active rule — wait for reset or raise the limit',
    null => 'No contract code reported: $e',
    _ => '${OZContractErrorCodes.decodeFromSimulationException(e)?.name ?? 'Contract error $code'}: see Contract Error Codes below',
  };
  print('transfer rejected: $hint');
  if (code == OZContractErrorCodes.unauthorizedSigner) { // 3016
    // Recovery: re-resolve rule IDs or adjust the selected-signer set.
  }
}
```

`OZContractErrorCodes` carries named constants for the smart-account
contract's own error enum (3000, 3002-3018) and a decode table covering all
known codes of the five contract error enums (account, WebAuthn verification,
simple threshold, weighted threshold, spending limit). Each helper returns an
`OZContractError` with the defining contract enum and variant name, or `null`
when it finds no known code. `decode(code)` reads a numeric code,
`decodeFromSimulationException(exception)` the exception's
`reportedContractError`, and `decodeFromMessage(message)` the first known
`Error(Contract, #NNNN)` marker in a message.

---

## Events

Signer, policy, and context-rule changes do not emit dedicated kit events; they surface as a transaction-submitted kit event. The kit-level event catalogue and subscription mechanics are in [smart_accounts.md — Events](./smart_accounts.md#events). For on-chain contract-emitted events (`signer_added`, `policy_added`, `simple_threshold_changed`, etc.), query `SorobanServer(kit.config.rpcUrl).getEvents(...)` filtered by the smart account's contract ID — see [rpc.md](./rpc.md).

---

## Contract Error Codes

When the smart account contract rejects a call in simulation, `SmartAccountTransactionSimulationFailed` carries the code on `reportedContractError`, as in the [Debugging](#debugging-failed-__check_auth-via-contract-error-codes) section. A `SmartAccountTransactionSubmissionFailed` has no field for a reported contract error. Its message carries the transport error, the relayer's error text, or the base64 result XDR as received, and the SDK adds no code to it. The message of a failed deployment confirmation carries the kit's own reason, such as a missing transaction hash or a confirmed transaction without the wallet creation ([Failures](./smart_accounts.md#failures)). `OZContractErrorCodes.decodeFromMessage(e.message)` finds a code there only when that text contains `Error(Contract, #NNNN)`. The numeric value matches the contract's error enum.

### Smart account errors (3000 range)

| Code | Symbol | Meaning | Fix |
|------|--------|---------|-----|
| 3000 | ContextRuleNotFound | `contextRuleId` does not exist | Pass a valid ID from `listContextRules()`; IDs are never reused. |
| 3002 | UnvalidatedContext | The named rule has expired, its type does not match the context, or it has no policies and one of its signers did not sign | Name a rule that matches the context and has not expired; on a rule without policies, every signer signs. When no rule matches, automatic resolution throws `SmartAccountInvalidInput` during signing, before submission. |
| 3003 | ExternalVerificationFailed | Verifier contract rejected the signature | Signature or key data is wrong, or the verifier was upgraded. |
| 3004 | NoSignersAndPolicies | Rule would have 0 signers and 0 policies | Supply at least one signer or one policy. |
| 3005 | PastValidUntil | `validUntil` is before the current ledger | Compute `validUntil` from a future ledger sequence: `(await SorobanServer(kit.config.rpcUrl).getLatestLedger()).sequence` plus a window. |
| 3006 | SignerNotFound | `signerId` not present on the rule | Use `OZParsedContextRule.signerIds`. |
| 3007 | DuplicateSigner | Signer already on the rule | Each signer can appear at most once per rule. |
| 3008 | PolicyNotFound | `policyId` not present on the rule | Use `OZParsedContextRule.policyIds`. |
| 3009 | DuplicatePolicy | Policy contract already installed on the rule | Remove the existing installation first, or target a different rule. |
| 3010 | TooManySigners | > 15 signers on a rule | Limit to `OZConstants.maxSigners` = 15. |
| 3011 | TooManyPolicies | > 5 policies on a rule | Limit to `OZConstants.maxPolicies` = 5. |
| 3012 | MathOverflow | Internal ID counter hit `u32::MAX` | Extremely rare; create a new account. |
| 3013 | KeyDataTooLarge | External signer `keyData` exceeds the max size | secp256r1 pubkey (65) + credentialId must fit. |
| 3014 | ContextRuleIdsLengthMismatch | `context_rule_ids` length mismatch | Normally resolved by the auto-resolver; seeing it means a manual `resolveContextRuleIds` output was malformed. |
| 3015 | NameTooLong | Rule name > 20 UTF-8 bytes | Shorten the name. |
| 3016 | UnauthorizedSigner | A signer in the auth payload is not on the selected rule | Adjust `selectedSigners`, or pass `resolveContextRuleIds`. |
| 3017 | DelegatedSignerIsContextContract | A Delegated signer's address is the contract of a context being authorized | Remove that signer (`removeSigner`). |
| 3018 | SelfDelegatedSigner | A Delegated signer's address is the smart account itself | Delegate to a G-address; the kit refuses the wallet as its own delegate before signing. |

### SimpleThreshold policy errors (3200 range)

| Code | Symbol | Meaning |
|------|--------|---------|
| 3200 | SmartAccountNotInstalled | Policy was uninstalled or never installed on this smart account |
| 3201 | InvalidThreshold | `threshold == 0` or `threshold > signer_count` |
| 3202 | NotAllowed | Signer count below threshold at enforcement time |
| 3203 | AlreadyInstalled | Policy already installed on this rule (remove first) |

### WeightedThreshold policy errors (3210 range)

| Code | Symbol | Meaning |
|------|--------|---------|
| 3210 | SmartAccountNotInstalled | Policy was uninstalled or never installed |
| 3211 | InvalidThreshold | Threshold is 0 or > sum of weights |
| 3212 | MathOverflow | Weight sum would overflow `u32` |
| 3213 | NotAllowed | Sum of signing signers' weights below threshold |
| 3214 | AlreadyInstalled | Policy already installed on this rule |

### SpendingLimit policy errors (3220 range)

| Code | Symbol | Meaning |
|------|--------|---------|
| 3220 | SmartAccountNotInstalled | Policy was uninstalled or never installed |
| 3221 | SpendingLimitExceeded | Transfer would exceed the limit for the current window |
| 3222 | InvalidLimitOrPeriod | `spendingLimit <= 0` or `periodLedgers == 0` |
| 3223 | NotAllowed | Generic policy rejection at enforcement time |
| 3224 | HistoryCapacityExceeded | Transfer history exceeds the per-account/rule cap |
| 3225 | AlreadyInstalled | Policy already installed on this rule |
| 3226 | LessThanZero | `transfer` amount argument is negative |
| 3227 | OnlyCallContractAllowed | Policy installed on a `Default`, `CreateContract` or `CreateContractExternalRef` rule; only `CallContract` rules are supported |

### Handling pattern

```dart
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

Future<void> addThreshold(OZSmartAccountKit kit) async {
  try {
    final res = await kit.policyManager.addSimpleThreshold(
      contextRuleId: 0,
      policyAddress: 'CAZJ3UVRY3R3S5C5BH32GMYBRSN23N75ZEEXEOLXOUUAHDFIMVP4AXUC',
      threshold: 2,
    );
    if (!res.success) print('submit failed: ${res.error}');
  } on SmartAccountTransactionSimulationFailed catch (e) {
    print('simulation failed: $e'); // message carries the contract error code when one is reported
  } on SmartAccountInvalidInput catch (e) {
    print('client-side validation: ${e.message}');
  } on SmartAccountWalletNotConnected {
    print('call connectWallet() first');
  } on SmartAccountWalletCodeNotAccepted catch (e) {
    print('wallet runs code ${e.actualWasmHash ?? 'none'} that the app does not accept');
  }
}
```

`SmartAccountTransactionSimulationFailed`, `SmartAccountTransactionSubmissionFailed`, `SmartAccountInvalidInput`, `SmartAccountInvalidAddress`, `SmartAccountInvalidAmount`, `SmartAccountWalletNotConnected`, and `SmartAccountWalletCodeNotAccepted` are concrete exception subtypes (not factory methods). The signing step throws `SmartAccountWalletCodeNotAccepted` when the wallet runs code that is not in `acceptedWasmHashes`: see [Accepted account builds](./smart_accounts.md#accepted-account-builds). Catch the sealed bases `SmartAccountTransactionException` / `SmartAccountValidationException` / `SmartAccountWalletException` for broader handling.

### BigInt for i128

i128 amounts (transfer amounts, spending limits) and the base units they convert to are `BigInt` end-to-end. `OZTransactionOperations.amountToBaseUnits(String, {required int decimals})` returns a `BigInt`; `Util.bigIntToI128ScVal(BigInt)` consumes one; `OZSpendingLimitPolicyParams.spendingLimit` is a `BigInt`. On web, a base-units value above 2^53 exceeds JS `Number` range. Never lower a limit or clamp an amount to fit `Number` — keep `BigInt` throughout.

See also [smart_accounts.md — Error Handling](./smart_accounts.md#error-handling) for the full SDK exception hierarchy.

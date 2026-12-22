# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added
- `OZTransactionOperations.transfer` and the methods of `OZSignerManager`, `OZPolicyManager` and `OZContextRuleManager` that submit a transaction take the optional `resolveContextRuleIds` callback that `contractCall` takes. The callback supplies the context rule IDs for each auth entry of the smart account and replaces the automatic resolution. A class that extends or implements one of these classes and overrides such a method adds the parameter.
- `OZSmartAccountConfig.acceptedWasmHashes` lists the account builds a kit connects to, as WASM hashes. The default is `accountWasmHash` alone. A list that is empty or lacks `accountWasmHash` throws `SmartAccountInvalidConfig`. The built-in digest scheme table also maps the builds `1b5f4534...` (stellar-contracts 1e513890) and `203e2970...` (stellar-accounts 0.7.3) to the legacy digest.
- `OZTransactionOperations.adminContractCall` and `OZMultiSignerManager.multiSignerAdminContractCall` sign a wallet-changing call: a call to `execute`, `upgrade` or a function that adds or removes a signer or policy or adds, removes or updates a context rule on the connected smart account. Apart from that they work as `contractCall` and `multiSignerContractCall` do. An `upgrade` call needs a target hash from `acceptedWasmHashes` and the smart account as operator.
- `OZSmartAccountConfig.deployerSigner` (`OZDeployerSigner`) lets an app create wallets with its own deployer account without holding its secret in the app. The SDK hands the deployer's unsigned authorization entry to the signer, for example a call to the app's backend, and sends the signed entry it returns through the relayer. The deployer account may sign with its own key or with several signers that together reach its medium threshold. `getDeployer()` then returns a keypair without a secret.
- `OZSmartAccountConfig` takes `acceptedBirthWasmHashes`, the account builds a wallet may have been created with (default `accountWasmHash`); `acceptedDeployers`, deployer accounts (G...) accepted beside the configured deployer; `acceptedPolicySets`, constructor policy sets accepted beside `defaultPolicies`; and `horizonUrl`, the Horizon server for wallet creation transactions (`OZHorizonUrlNetworkDefault`, `OZHorizonUrlDisabled` or `OZHorizonUrlCustom`), whose URL `effectiveHorizonUrl()` returns. The builder and `copyWith` set them. The configuration throws `SmartAccountInvalidConfig` for an empty hash list, a list without `accountWasmHash`, a malformed hash, and a deployer that is not a G-address. It also throws for a policy set that fails validation and for a custom Horizon URL without HTTPS or a host.
- `OZStoredCredential.contextRuleId` and `birthWasmHash`, and the `copyWith` flags `setContextRuleId`, `setBirthWasmHash` and `setDeploymentTransactionHash`.
- `OZSignerManager.confirmPasskeySigner` confirms on this device a passkey that is already a signer of the connected wallet, such as one added on another device, and saves its approved credential, so that passkey connects there. It reads the named context rule or every rule below `maxContextRuleScanId`, needs one signer of the configured WebAuthn verifier with the passkey's credential ID, held once by an unexpired rule, and verifies a fresh assertion of the passkey. It needs a wallet connected with a passkey that this device approved, and sends no transaction.

### Changed
- Breaking: `createWallet` and `deployPendingCredential` with `autoSubmit: true` send the deployment through a relayer when they use the shared default deployer or a `deployerSigner`. The kit uses the shared default when neither option is set, or when `deployerKeypair` holds that same keypair. Anyone can derive its secret key, so it only signs the authorization of the wallet creation, and the relayer submits and pays. Without a configured `relayerUrl`, or with `forceMethod: OZSubmissionMethod.rpc`, both methods throw `SmartAccountTransactionSubmissionFailed` (code 5003): `createWallet` before the passkey prompt, `deployPendingCredential` before it builds the transaction and without changing the stored credential. Such code must configure `relayerUrl`, or set its own funded `deployerKeypair`. With an own deployer, new wallets get other contract addresses, because a wallet's address derives from the deployer and the passkey credential. In 3.14.0, without a relayer both methods sent the deployment through the RPC with the shared deployer as source account and fee payer.
- Breaking: with the shared default deployer or a `deployerSigner`, `transfer`, `contractCall`, `adminContractCall`, `executeAndSubmit`, `submit`, their multi-signer forms in `OZMultiSignerManager` and the submitting methods of `OZSignerManager`, `OZPolicyManager` and `OZContextRuleManager` send their transactions only through a relayer. Without a configured `relayerUrl`, whatever `forceMethod` says, or with `forceMethod: OZSubmissionMethod.rpc`, they throw `SmartAccountTransactionSubmissionFailed` (code 5003) after their local input checks, before any passkey or external signer is asked and before any request. Such code must configure `relayerUrl`, or set its own funded `deployerKeypair`. In 3.14.0, the RPC route sent these transactions with the shared deployer, whose secret key anyone can derive, as source account and fee payer.
- Breaking: `OZCreateWalletResult.signedTransactionXdr` and `OZDeployPendingResult.signedTransactionXdr` are nullable, and both results have the new `relayerPayload` (`OZRelayerDeploymentPayload`). With the shared default deployer or a `deployerSigner`, `signedTransactionXdr` is null. `relayerPayload` then holds, as base64 XDR in `func` and `auth`, the host function and the signed authorization entry that the relayer's `send` call takes. With an own `deployerKeypair`, `signedTransactionXdr` holds the signed transaction and `relayerPayload` is null. Code that reads `signedTransactionXdr` must handle null, and code that submits the deployment itself after `autoSubmit: false` must send `relayerPayload` to a relayer for these deployers. In 3.14.0, `signedTransactionXdr` always held the transaction signed by the deployer.
- Breaking: when `createWallet` or `deployPendingCredential` throws after the wallet creation may have reached the network, for example `SmartAccountTransactionTimeout` (code 5004), the call leaves the stored credential `pending`, because the network may still create the wallet. The credential holds the transaction hash in the new `OZStoredCredential.deploymentTransactionHash` from the moment the SDK knows it. A creation that cannot have landed, or that fails on chain, marks the credential `failed`, unless its address already holds a contract: then the credential stays unchanged, and a connect or sync verifies that wallet. Code that handles only `failed` credentials after a deployment error must handle these `pending` ones too. `connectWallet` with the credential ID connects when the wallet exists on chain; otherwise `deployPendingCredential` retries the deployment. In 3.14.0, a timeout marked the credential `failed` and stored no hash.
- Breaking: `createWallet` and `deployPendingCredential` with `autoFund: true` return the created wallet also when its funding fails, including when the new wallet does not become visible to the RPC in time. `OZCreateWalletResult.fundResult` and `OZDeployPendingResult.fundResult` (`OZFundWalletResult`) hold `success`, the funded `amount`, the funding `transactionHash` when the submission returned one, and the `error`. The kit stays connected to the new wallet, and the stored credential stays, approved for it. A cancellation and `SmartAccountWalletCodeNotAccepted` end the call with an exception. Code that catches a funding error from these methods must check `fundResult.success` and can fund again with `fundWallet`. In 3.14.0, both methods threw the funding error after they created and connected the wallet, and kept the stored credential.
- Breaking: a passkey prompt that the user dismisses throws `WebAuthnCancelled` (4004) also in the registration of `OZSignerManager.addNewPasskeySigner` and in the passkey signing of `OZMultiSignerManager`. Code that caught `WebAuthnRegistrationFailed` or `WebAuthnAuthenticationFailed` there for a dismissed prompt must catch `WebAuthnCancelled`.
- Breaking: automatic context rule resolution throws `SmartAccountInvalidInput` when its second tier leaves two or more rules for one context. Among several rules for one context, the first tier takes the rule whose signers are exactly the selected signers, and the second the rules without policies whose signers are all selected. The second tier leaves two or more rules when the selected signers hold all signers of several rules without policies for the exact context or, without such a rule, of several such Default rules. Code that signs for such an account without `resolveContextRuleIds` must pass the rule IDs through it. When the second tier leaves none and at least one signer is selected, the third takes the one rule with at least one policy whose signers include every selected signer. In 3.14.0, the third tier also ran after a tie in the second and could pick a rule without policies, which the contract accepts only with all its signers. The error reads "Unable to resolve a unique context rule" and lists the rules for the context, where 3.14.0 threw "Selected signers match multiple context rules" or "No context rule contains all selected signers".
- The `OZContextRuleType` classes override `toString` and print as `Default`, `CallContract:<contract address>`, `CreateContract:<WASM hash in lowercase hex>` and `CreateContractExternalRef:<owner>:<tag>`. The context rule resolution errors name the context in this form.
- Breaking: a kit connects only to a smart account whose code is listed in `acceptedWasmHashes`. Every connect to an existing wallet reads the WASM hash the account runs, and so does every signing operation with an authorization entry of the smart account. The kit throws `SmartAccountWalletCodeNotAccepted` (code 2005) for a hash that is not listed and for an account without WASM code. A refused connect also removes the stored session of that wallet. A session restore does not throw in that case: it clears the stored session and returns null or, with `prompt`, shows the passkey prompt. An app whose wallets run other builds lists their hashes. `SmartAccountWalletException` is a sealed class and `SmartAccountErrorCode` an enum: an exhaustive `switch` over either needs the new case.
- Breaking: signing does not fall back to the legacy digest. A smart account whose instance entry the RPC does not return fails with `SmartAccountTransactionSigningFailed` before a signer is asked.
- Breaking: `OZSmartAccountConfig` requires a digest scheme for every hash in `acceptedWasmHashes`, `accountWasmHash` included, and throws `SmartAccountInvalidConfig` that names a hash without one. Map an own build in `authDigestSchemes`.
- Breaking, only for callers who send a wallet-changing call through the low-level call methods `contractCall`, `submit` or their multi-signer forms: these methods, `transfer`, `multiSignerTransfer` and `fundWallet` refuse an authorization entry of the smart account that holds such a call, even nested, with `SmartAccountInvalidInput` (code 7003) before a signer is asked. The refusal applies to entries with ADDRESS or ADDRESS_V2 credentials. Send the call directly with `adminContractCall` or `multiSignerAdminContractCall`. Code that uses `OZSignerManager`, `OZPolicyManager`, `OZContextRuleManager`, `executeAndSubmit` or `multiSignerExecuteAndSubmit` is not affected by this refusal.
- `executeAndSubmit`, `multiSignerExecuteAndSubmit` and the submitting methods of `OZSignerManager`, `OZPolicyManager` and `OZContextRuleManager` check the simulated authorization entry of the smart account before signing. They refuse an entry that nests or repeats a wallet-changing call, or whose root wallet-changing call differs from the submitted call, with error code 7003.
- Breaking: the submitting methods of the smart account and `fundWallet` refuse an authorization entry with ADDRESS or ADDRESS_V2 credentials whose credential address is neither an account nor a contract address, with `SmartAccountInvalidInput` (code 7003). An entry of the smart account whose contract call targets such an address is refused too. The network accepts no other address type in these positions.
- Breaking: `createWallet` and `deployPendingCredential` called with `autoSubmit: false`, the default of `createWallet`, return the signed transaction, or the relayer payload for the shared default deployer or a `deployerSigner`, without connecting the kit to the new wallet. The kit keeps its previous connection and session. This affects code that submits the deployment itself and then calls `fundWallet` or `connectWallet()` without options, or waits for the `OZSmartAccountEventWalletConnected` event. Once the network confirms the transaction, that code must call `connectWallet(options: OZConnectWalletOptions(credentialId: credentialId))` with the new wallet's credential ID. In 3.14.0, both methods connected the kit to the new wallet, emitted `OZSmartAccountEventWalletConnected`, and saved its session before they built the transaction.
- Breaking: `credentialManager.getForConnectedWallet()` called after `createWallet` or `deployPendingCredential` with `autoSubmit: false` returns the stored credentials of the wallet the kit stays connected to, if any. Code that reads the new wallet's credential this way must call `credentialManager.getCredential(credentialId)` instead. In 3.14.0, `getForConnectedWallet()` returned the new wallet's credential after these calls.
- Breaking: `createWallet` and `deployPendingCredential` with `autoSubmit: true`, the default of `deployPendingCredential`, connect the kit, emit `OZSmartAccountEventWalletConnected` and save the session once the network confirms the creation; a call that ends with an error before that keeps the previous connection and session. When the session save then throws `SmartAccountStorageWriteFailed`, the call still returns its result, with the error in the new `sessionSaveError` field of `OZCreateWalletResult` and `OZDeployPendingResult`. Code that catches the storage exception from these methods to detect a failed session save checks that field instead. In 3.14.0, both methods connected the kit, emitted the event and saved the session before they built the transaction, and a failed save threw with nothing sent.
- Breaking: before they connect, `createWallet` and `deployPendingCredential` check the transaction that the network confirmed under the hash the relayer or the RPC returned. Its hash, or for a fee bump the hash of its inner transaction, must be that hash, it must name a ledger, and it must contain the wallet creation the call built, exactly once. Otherwise the call marks the credential `pending` with the hash in `deploymentTransactionHash` and throws `SmartAccountTransactionSubmissionFailed` (code 5003). In 3.14.0, a successful transaction under the returned hash counted as the confirmation.
- `connectWallet` connects to the wallet of a stored credential whose deployment failed when that wallet exists on chain. As for a pending credential, it verifies the wallet's creation and a passkey assertion, and the credential becomes approved. An app that retries a failed deployment with `deployPendingCredential(autoSubmit: false)` and submits the transaction itself connects this way after the confirmation. A connect through the passkey prompt or with a credential ID alone throws `SmartAccountWalletNotFound` when the wallet is not on chain; with a stored credential, its message suggests retrying the deployment or deleting the credential. In 3.14.0, every connect threw this exception for a failed credential, except the session restore, which cleared the stored session.
- A `deployerKeypair` without a secret and without `deployerSigner` makes `createWallet` and `deployPendingCredential` throw `SmartAccountTransactionSubmissionFailed` (code 5003) before the passkey prompt, and the wallet transaction methods refuse it on every route that sends an envelope.
- Operations that need a connected wallet throw `SmartAccountWalletNotConnected` with the message "No wallet connected. Call connectWallet() first." In 3.14.0, the message read "No wallet connected. Call createWallet() or connectWallet() first."
- Breaking: `OZCredentialDeploymentStatus` has the values `deployed` and `occupied`, and `getPendingCredentials` returns `occupied` credentials beside `pending` and `failed` ones. An exhaustive `switch` over the enum needs the new cases. In 3.14.0, the enum had `pending` and `failed` only.
- Breaking: `SmartAccountErrorCode` has `walletProvenanceUnverified` (2006), `walletOwnershipUnverified` (2007) and `walletIndexerBehind` (2008), and the sealed `SmartAccountWalletException` has the subtypes `SmartAccountWalletProvenanceUnverified` (with `contractId` and a `SmartAccountWalletProvenanceReason`), `SmartAccountWalletOwnershipUnverified` (with `contractId` and `credentialId`) and `SmartAccountWalletIndexerBehind` (with `contractId`, `indexedThroughLedger` and `latestLedger`). An exhaustive `switch` over either needs the new cases. In 3.14.0, neither had them.
- Breaking: `getSession` of the built-in storage adapters (`OZInMemoryStorageAdapter`, `OZPlatformStorageAdapter`, `OZLocalStorageAdapter`, `OZIndexedDBStorageAdapter`) returns an expired session, so that `connectWallet` clears it and emits `OZSmartAccountEventSessionExpired` when the session's credential has this device's approval or the marker of a passkey it added. Code that reads the session from an adapter itself checks `OZStoredSession.isExpired`. In 3.14.0, these adapters removed an expired session and returned null, and the event never fired.
- Breaking: a custom `OZStorageAdapter` persists every field of `OZStoredCredential`, the new `contextRuleId` and `birthWasmHash` and the statuses `deployed` and `occupied` included, because the kit reads from them whether a device verified a wallet. `OZStoredCredentialUpdate` has the new field `deploymentTransactionHash`, which the adapter's `update` must store too. A storage written by this release cannot be read by 3.14.0 once it holds a credential with a new status: 3.14.0 throws on the unknown status in single reads and, depending on the adapter, throws or skips the credential in list reads.
- `OZSmartAccountConfig` validates and encodes `defaultPolicies` at construction and throws `SmartAccountInvalidConfig` (1001) that names it. In 3.14.0, an invalid map passed the configuration and failed in `createWallet` or `deployPendingCredential`.
- A registration public key is a 65-byte uncompressed P-256 point or a P-256 SubjectPublicKeyInfo. Only without one does `SmartAccountUtils.extractPublicKeyFromRegistration` read the COSE key of the authenticator data, as a CBOR map. `createWallet`, the built-in WebAuthn providers and `PasskeyUtils.getPublicKey` check every key on the curve, and `getPublicKey` returns null for a refused key. `saveCredential` and `createPendingCredential` throw `SmartAccountInvalidInput` (7003) for a key off the curve. In 3.14.0, the SDK cut a longer key to its last 65 bytes and searched the attestation object for a key pattern, and the two credential writers checked only the length.
- `SmartAccountUtils.normalizeSignature` and the passkey signing parse a DER signature strictly: each integer is non-negative and minimally encoded, and r and s lie in [1, n). A superfluous leading zero byte throws `SmartAccountInvalidInput` (7003). In 3.14.0, the parser stripped leading zero bytes.
- The built-in storage adapters throw `SmartAccountStorageReadFailed` (8001) when a stored credential, the credential index or the session cannot be decoded, in list reads too. Their `clear()` removes the entries by key without decoding them, and `OZInMemoryStorageAdapter.clear()` removes the session as the other built-in adapters do. In 3.14.0, depending on the adapter, a corrupt entry read as absent or a list read skipped it.
- `OZCredentialManager` stores and looks up a credential ID as unpadded Base64URL. A padded ID or one in the standard Base64 alphabet finds the same credential, and a credential stored under the padded spelling moves to the unpadded key at its next write. An ID that is not Base64 throws `SmartAccountInvalidInput` (7003). In 3.14.0, the manager used the given string as key.
- `OZCredentialManager.saveCredential` throws `SmartAccountCredentialAlreadyExists` (3002) for a credential whose stored record has the status `deployed` with a `birthWasmHash`, so it keeps this device's approval of the wallet. It replaces other records as before.
- Breaking: `connectWallet` verifies the wallet of every passkey connect, a session restore included. It reads the passkey's context rule on chain: rule 0 for the wallet's birth signer, the stored rule for a passkey added on this device. The rule must be unexpired and hold the passkey exactly once. Without this device's approval of the wallet, it also verifies the wallet's creation transaction, by its stored hash or by the indexer, read through the RPC or the `horizonUrl` server, against the birth profile. That profile is a deployer in `acceptedDeployers` or the configured one, a WASM in `acceptedBirthWasmHashes`, one WebAuthn signer of the configured verifier, and `defaultPolicies` or one of `acceptedPolicySets`. Such a connect also verifies a fresh passkey assertion through `verify` of the configured WebAuthn verifier. Refusals throw `SmartAccountWalletProvenanceUnverified` (2006), `SmartAccountWalletOwnershipUnverified` (2007) or `SmartAccountWalletIndexerBehind` (2008). Apps handle these errors where they call `connectWallet`. In 3.14.0, a connect checked only that a contract with accepted code was on chain.
- Breaking: the first connect after the update needs the network on every device. 3.14.0 deleted the credential after a creation and a connect and stored no creation hash, and credentials it stored read as unapproved, so no device holds an approval yet. `connectWallet()` returns null and keeps the session, and the first passkey connect of a wallet reads the indexer and the creation transaction from the RPC or Horizon, then prompts for the passkey. Later connects on that device use the approval it stores.
- Breaking: the update refuses wallets that connected with 3.14.0 in these cases. A wallet whose current build is not in `acceptedWasmHashes`, whose birth build is not in `acceptedBirthWasmHashes`, or whose constructor policies are neither `defaultPolicies` nor in `acceptedPolicySets` is refused. Wallets created with the builds `1b5f4534...` and `203e2970...` need these hashes in `acceptedBirthWasmHashes`, and in `acceptedWasmHashes` while they run that code. A wallet of a deployer the app no longer configures is refused unless `acceptedDeployers` lists that deployer. A wallet created outside the birth profile, with several constructor signers, another signer type or verifier, or by a contract call, is refused. So is a wallet whose rule 0 no longer holds its birth passkey or has expired, and every existing wallet on a network without an indexer, since no creation hash is known. These wallets connect only through `connectToContract`, which needs the wallet address. The silent restore keeps the session and with it that address; a passkey connect refused for the wallet removes the session, and the exception carries the address as `contractId`. `lookupByCredentialId` lists every wallet that holds a passkey as signer, so its results are unverified candidates and no source for that address.
- Breaking: a passkey used on two networks with one storage connects without a named contract only on the network whose wallet its credential names, since a connect stores that wallet in the credential. Use a passkey per network, or name the contract. In 3.14.0, the connect deleted the credential.
- Breaking: `connectWallet` with a `credentialId` option prompts for that passkey unless this device holds its approval of the wallet or the marker of a passkey it added there, and with `fresh: true` always. It refuses a passkey that another device added to the wallet with `SmartAccountWalletOwnershipUnverified`. Code that connects by credential ID without a user present must expect the prompt. In 3.14.0, a connect by credential ID never prompted and ignored `fresh`.
- Breaking: the session restore of `connectWallet()` connects only with this device's approval of the session's wallet or the marker of a passkey it added there. Otherwise it keeps the session and returns null before any network read, or with `prompt: true` shows the passkey prompt. When clearing the session fails for an expired session or for a restore refused with `SmartAccountWalletProvenanceUnverified`, `SmartAccountWalletOwnershipUnverified`, `SmartAccountWalletCodeNotAccepted` or `SmartAccountWalletNotFound`, the call throws the storage error; an app that expects null from such a restore handles that error. In 3.14.0, a restore did not require this device's approval and ignored a failed session clear after an expired session or `SmartAccountWalletNotFound`.
- Breaking: `createWallet` and `deployPendingCredential` refuse per-call `policies` that are neither `defaultPolicies` nor one of `OZSmartAccountConfig.acceptedPolicySets` with `SmartAccountInvalidInput` (7003), before the passkey prompt and any storage access, because every device verifies a wallet's constructor against these sets. Apps that pass other per-call policies list them in `acceptedPolicySets`. In 3.14.0, any valid policy map was installed.
- Breaking: `OZIndexerClient.lookupByCredentialId` validates the answer as the indexer's schema 2, as smart-account-kit does, and throws `SmartAccountIndexerRequestFailed` (10001) for any other answer, a schema-1 answer included, and for an answer about another credential. `OZCredentialLookupResponse` has the required `schema`, `complete` and `indexedThroughLedger` and the optional `incompleteReasons`. `OZIndexedContractSummary` has the optional creation facts `birthWasmHash`, `creationTransactionHash`, `creationLedger`, `currentWasmHash`, `derivedAddress`, `collision`, `incomplete` and `incompleteReasons`. Code that constructs an `OZCredentialLookupResponse` passes the new fields. In 3.14.0, the method decoded any answer with `credentialId`, `contracts` and `count`.
- `createWallet`, `deployPendingCredential` and a verified `connectWallet` keep the credential in storage and approve it: status `deployed` with the wallet's birth WASM hash in `birthWasmHash`. A connect saves the credential before the session and keeps the app's metadata. A credential that holds this device's approval of another wallet stays, and that connect saves no session. `createWallet` writes the credential as primary in one write. In 3.14.0, a confirmed creation and every connect deleted the credential.
- `connectWallet` finds the wallet of a passkey without a stored contract at the addresses derived from the passkey for the configured deployer and `acceptedDeployers`, read through the RPC. None throws `SmartAccountWalletNotFound`, one connects, and several return `OZConnectWalletAmbiguous` with these unverified addresses. The indexer supplies only the creation a connect verifies. In 3.14.0, the indexer's contracts were the candidates when the derived address held none.
- A connect with a prompt or a credential ID that ends with `SmartAccountWalletProvenanceUnverified`, `SmartAccountWalletOwnershipUnverified` or `SmartAccountWalletCodeNotAccepted` ends the kit's connection to that wallet and removes its stored session. A session restore refused this way, or whose wallet is gone, clears the stored session and then returns null or prompts; a failed clear is thrown. In 3.14.0, only `SmartAccountWalletCodeNotAccepted` ended the connection.
- `listContextRules` and every connect decode a context rule as smart-account-kit decodes it by contract spec. A rule without `valid_until`, `signers` or `policies`, or with another key, throws `SmartAccountInvalidInput` (7003); only `signer_ids` and `policy_ids`, which builds before `1b5f4534...` lack, read as empty. In 3.14.0, a missing `valid_until` read as unlimited, missing vectors as empty, and other keys were skipped.
- `authenticatePasskey` throws `SmartAccountStorageReadFailed` (8001) when reading the stored transport hints or public key fails. In 3.14.0, it went on without hints or with an empty public key.
- Breaking: `OZCredentialManager.sync` keeps the credential and checks it by its kind. For the wallet's birth signer it reads rule 0, after verifying the wallet's creation when this device has not approved the wallet; for a passkey added to a wallet it reads the stored context rule; any other credential gives `false`. A creation that contradicts the birth profile or the accepted lists marks the credential `occupied`, and a failed addition transaction marks it `failed`. When the check cannot finish, for example on a failed request, an indexer that is behind or a creation that cannot be verified, `sync` emits `OZSmartAccountEventCredentialSyncFailed` and then throws; code that calls `sync` handles these errors. `syncAll` continues past such a credential and reports its error in the new `OZSyncResult.errors`. `OZSyncResult.outcomes` holds an `OZCredentialSyncOutcome` per credential, and the new counts `occupied`, `signerAbsent` and `notApplicable` sit beside `deployed`, `pending` and `failed`. In 3.14.0, `sync` deleted the credential when its contract existed on chain and returned `false` on every error, and `syncAll` counted by the stored status.
- Breaking: `OZCredentialManager.deleteCredential` refuses a credential whose `sync` returns `true` or throws, and in the second case throws the error of the sync. It deletes the credential when the sync throws `SmartAccountWalletProvenanceUnverified` with a permanent reason (`SmartAccountWalletProvenanceReason.isPermanent`), because that wallet's creation can never be verified. A credential that cannot be read throws `SmartAccountStorageReadFailed` (8001) naming `clearAll`. Code that deletes a credential after a failed request retries later. In 3.14.0, `deleteCredential` refused only a credential whose contract existed on chain, and deleted it on any error.
- Breaking: `OZSignerManager.addNewPasskeySigner` needs a wallet connected with a passkey whose credential holds this device's approval of that wallet, and checks this, and that the context rule exists, before the registration prompt. On a connection made with `connectToContract` it throws `SmartAccountInvalidInput` (7003); `addPasskey` adds a passkey there without a credential. Without the approval it throws `SmartAccountWalletOwnershipUnverified` (2007); `confirmPasskeySigner` on a connection of another approved passkey approves the connected one. The registered key is validated as `createWallet` validates it. The new passkey's credential stores the rule ID and the wallet's birth WASM hash, then the transaction hash; when the rule holds the passkey after the transaction, the credential is approved and that passkey connects on this device without a prompt. A transaction whose outcome stays unknown, a polling timeout included, leaves the credential `pending`, and `sync` approves it once the signer shows. In 3.14.0, the method added through `selectedSigners` on a connection without passkey and stored the new passkey `pending` without a rule ID.
- Breaking: `OZContextRuleManager.getAllContextRules` and `listContextRules` skip only a removed rule, which the contract reports as a missing context rule, and throw `SmartAccountTransactionSimulationFailed` (5001) for every other simulation failure, also when signing looks up a passkey's key in the rules. Code that lists rules handles this error. In 3.14.0, they skipped every simulation failure.
- Breaking: a passkey added to a wallet with 3.14.0 usually has no credential on any device, since 3.14.0 deleted it at a connect or a sync, and its connect throws `SmartAccountWalletNotFound`; a credential that remains is refused with `SmartAccountWalletOwnershipUnverified`. Such a passkey connects after `confirmPasskeySigner` on each device. A user whose only passkey of the wallet is such a passkey cannot confirm it, because confirming needs an approved connected passkey, and connects only through `connectToContract` with the wallet address the app kept.
- `OZCredentialManager.clearAll` also clears the stored session and ends the kit's connection, and emits `OZSmartAccountEventWalletDisconnected` when a wallet was connected. It clears the session and ends the connection also when clearing the credentials fails, then throws. In 3.14.0, it called only the storage adapter's `clear()` and left the kit connected.
- When `connectWallet` saves a session, it saves it before it connects the kit and emits `OZSmartAccountEventWalletConnected`. When the session write fails, the call throws the storage error, and the kit keeps its previous connection and emits no `OZSmartAccountEventWalletConnected`. In 3.14.0, the kit was already connected and had emitted the event when the write failed.
- `contractCall`, `adminContractCall`, `executeAndSubmit` and their multi-signer forms in `OZMultiSignerManager` throw `SmartAccountInvalidInput` (7003) for a `targetFn` longer than 32 UTF-8 bytes, the limit of a contract function name, before any network request. In 3.14.0, such a name failed in the simulation step, with `SmartAccountTransactionSubmissionFailed` (5003) from `contractCall` and `executeAndSubmit` and `SmartAccountTransactionSimulationFailed` (5001) from `multiSignerContractCall` and `multiSignerExecuteAndSubmit`.
- `OZSpendingLimitPolicyParams.toScVal` throws `SmartAccountInvalidInput` (7003) for a `spendingLimit` above the i128 maximum, and so do `addSpendingLimit`, `addPolicy`, `addContextRule`, and `createWallet` and `deployPendingCredential` with such a limit in their `policies`. In 3.14.0, these methods threw the `ArgumentError` of the i128 encoding.

### Fixed
- Breaking: `SorobanServer.getContractData` throws an `Exception` that names the contract, the RPC error code, and the message when the RPC server answers with an error. In 3.14.0, it returned null, the same as for a missing entry. Code that calls it directly and reads null as "no entry" handles this exception for the error case. `SorobanClient.forClientOptions` passes the exception on. `getExternalRefWasmHash` returns null as before.
- Smart account error messages show `a secret seed (S...)` in place of a secret seed that was passed where an address, an account id, a contract id or a verifier address is expected. A value that starts with S or s and is no valid seed, such as a mistyped seed, is replaced as well. Every other value appears in the message as before.
- The message of `SmartAccountCredentialNotFound` shows `a secret seed (S...)` in place of a credential ID that is a secret seed, and describes any other ID that starts with S or s without showing it. Other IDs appear as before. In 3.14.0, the message showed every ID as passed.
- `connectWallet` keeps the stored session when the RPC server answers the wallet lookup with an error, for example an internal error. It throws `SmartAccountTransactionSubmissionFailed` (code 5003) with the RPC's message, and the app can retry later. In 3.14.0, `connectWallet` threw `SmartAccountWalletNotFound` in this case, and a session restore deleted the stored session.
- `connectWallet` throws `SmartAccountInvalidAddress` (code 7001) for a `contractId` option that is no contract address, such as a muxed contract (W...) address, and treats a stored credential with an empty contract id as one without a wallet. In 3.14.0, such an id ended as a `FormatException`.
- Automatic context rule resolution prefers a rule for the invoked contract or the deployed code over a Default rule that matches equally in its first or second tier. The specific rule's policies, such as a spending limit, then apply. In 3.14.0, a match of both passed the choice to the next tier, which selected another rule or threw.
- Automatic context rule resolution leaves out a context rule whose `validUntil` lies before the latest ledger, so a signature does not name a rule that has already expired. `listContextRules` returns expired rules as before. When every rule for a context is left out this way, the error names their IDs.
- `OZMultiSignerManager.multiSignerTransfer` rejects an empty `selectedSigners` list before it looks up the token decimals, so the call fails with `SmartAccountInvalidInput` without a request.
- A smart account submission carries the authorization list the SDK checked and signed, and the simulation before submission no longer changes it. Before this change, that simulation could replace the list in a transaction sent through the RPC or as a signed envelope to the relayer.
- `createWallet` and `deployPendingCredential` throw `SmartAccountTransactionSubmissionFailed` at once when the relayer or the RPC returns no transaction hash or an empty one. For the authorization payload of the shared default deployer or a `deployerSigner`, they mark the credential failed; for a signed transaction, whose hash the SDK knows, they leave it pending with that hash. In 3.14.0, a missing hash left the deployment status of the credential unchanged. An empty hash was polled until the call threw `SmartAccountTransactionTimeout`.
- `deployPendingCredential` throws `SmartAccountCredentialInvalid` (code 3003) before it builds the transaction for some credentials. These are a credential that this device approved for a wallet, one with a context rule ID, and one whose stored `contractId` is neither empty nor the address the kit derives. The kit derives it from the credential ID, the configured deployer, and the network passphrase, so the two differ when `deployerKeypair` changed after `createWallet`. In that case, configure the earlier deployer again, or delete the credential and create a new wallet. A credential without `contractId` deploys to the derived address, and a stored public key that is no P-256 point throws `SmartAccountInvalidInput` (code 7003). In 3.14.0, the call connected the kit to the stored address and, with `autoSubmit: true`, deployed the wallet at the derived one.
- A smart account call stops when the app cancels its `cancelToken`. `createWallet`, `deployPendingCredential`, `connectWallet`, `connectToContract`, `authenticatePasskey`, `transfer`, `contractCall`, `adminContractCall`, `executeAndSubmit`, `submit` and `fundWallet` end with `SmartAccountTransactionSubmissionFailed` (5003) and the token's `DioException` as cause, in place of a result or another `Exception`. They check the token before a passkey prompt, before they connect the kit, before they write or remove the session, and before they mark or delete a stored credential. A transaction that was already submitted stays submitted. In 3.14.0 a cancelled call could continue with these steps or return its result.
- `fundWallet`, and `createWallet` and `deployPendingCredential` with `autoFund: true`, send the funding transfer through the RPC also with a configured relayer, and the temporary account that Friendbot funds pays the fee. A relayer that sponsors only calls from smart account wallets refuses this transfer. `forceMethod: OZSubmissionMethod.relayer` still sends it through the relayer. In 3.14.0, funding went through a configured relayer, and such a relayer refused it, for example with "Token transfer source must be a contract".
- `fundWallet`, and `createWallet` and `deployPendingCredential` with `autoFund: true`, keep the estimated fee of the funding transfer in the temporary account, in addition to 5 XLM, so the transfer can pay its fee also while testnet fees are high. The wallet receives the rest, which is the returned `amount`. In 3.14.0, the wallet received the whole balance less 5 XLM, and the transfer failed when those 5 XLM did not cover its fee and no relayer paid it.
- `fundWallet` throws `SmartAccountTransactionSubmissionFailed` (code 5003) with "Transaction submission failed: fundWallet only works on testnet" before any request when the kit's network is not testnet, futurenet included. `createWallet` and `deployPendingCredential` with `autoFund: true` return the created wallet with this error in `fundResult`. In 3.14.0, the call funded a temporary account through the testnet Friendbot on every network. It then threw `SmartAccountTransactionTimeout` after waiting 45 seconds for that account, which never appears on another network.
- Smart account reads (token decimals, context rules) and relayer submissions that send `func` and `auth` run without the deployer account. They work where it does not exist, for example the shared default deployer on mainnet. A transaction sent through the RPC or as a signed envelope still needs a funded own `deployerKeypair`. In 3.14.0, each of these calls fetched the deployer account first and failed when it was missing.
- A transaction sent through the RPC or as a signed envelope with a `deployerKeypair` whose account does not exist throws `SmartAccountTransactionSubmissionFailed` (code 5003) after signing, with "Transaction submission failed: The transaction's source account G... must exist on-chain", followed by the remedy. In 3.14.0, the call threw before the passkey prompt, with "Account not found: G...", and "Failed to fetch deployer account G..." in the multi-signer methods.
- Smart account methods that sign with the connected passkey alone throw `SmartAccountInvalidInput` (code 7003) with "The authorization entry is not for the connected smart account" when the simulation returns an authorization entry for another address. These are `transfer`, `contractCall`, `adminContractCall`, `executeAndSubmit`, `submit` and the submitting methods of `OZSignerManager`, `OZPolicyManager` and `OZContextRuleManager` without selected signers. They throw before the passkey signs and before the SDK submits the transaction. An entry with delegates for another address keeps its signing error (code 5002). In 3.14.0, these methods signed only the smart account's entry and left the other entry unsigned.
- When `connectWallet()` returns null for a stored session that has expired or lacks this device's approval, the kit ends a connection made with that session and emits `OZSmartAccountEventWalletDisconnected`. The connection can stay when it or the stored session changed while the restore ran. An already disconnected kit returns null without `OZSmartAccountEventWalletDisconnected`. A restore refused with `SmartAccountWalletProvenanceUnverified`, `SmartAccountWalletOwnershipUnverified`, `SmartAccountWalletCodeNotAccepted` or `SmartAccountWalletNotFound` ends the connection under the same condition. In 3.14.0, a restore of an expired session left the kit connected.
- `OZInMemoryStorageAdapter`, the default storage, copies a credential record with its `publicKey` and `transports` on `save`, on `update` and on every read. A change an app makes to a record it passed or received leaves the stored record unchanged. In 3.14.0, the adapter stored and returned the app's objects.
- `OZBuilders.createCreateContractContextTypeFromHex` throws `SmartAccountInvalidInput` (code 7003) for a 64-character hash with a character outside 0-9, a-f and A-F. In 3.14.0, it threw `FormatException`.
- On iOS, `PlatformWebAuthnProvider` dismisses the system passkey sheet when registration or authentication reaches its configured timeout, and throws `WebAuthnRegistrationFailed` or `WebAuthnAuthenticationFailed` with a timeout message.
- When a listener throws and the error handler set with `OZSmartAccountEventEmitter.setErrorHandler` throws too, the emitter drops the handler's error. The later listeners still receive the event, and the kit call that emitted it completes. In 3.14.0, the handler's error stopped the later listeners and ended that kit call.
- `OZExternalSignerManager.signEd25519AuthDigest` throws `SmartAccountInvalidInput` (code 7003) for an `authDigest` of other than 32 bytes before it calls the adapter, and `SmartAccountTransactionSigningFailed` (code 5002) for an adapter signature of other than 64 bytes. An error from an adapter's `canSignFor` in `signEd25519AuthDigest`, `canSignEd25519For`, `signAuthEntry` and `canSignFor`, and so in the signer checks of `OZMultiSignerManager`, becomes `SmartAccountTransactionSigningFailed` with the adapter's error as cause. In 3.14.0, `signEd25519AuthDigest` checked neither length, the `canSignFor` error left these methods as thrown, and the signer checks reported a throwing wallet adapter as `SmartAccountInvalidInput` without a signing source.
- Smart account methods that sign with the connected passkey alone throw `WebAuthnAuthenticationFailed` (code 4002) with the provider's error as cause when the WebAuthn provider throws an error that is not a `WebAuthnException`, as the multi-signer passkey signing does. These are `transfer`, `contractCall`, `adminContractCall`, `executeAndSubmit`, `submit` and the submitting methods of `OZSignerManager`, `OZPolicyManager` and `OZContextRuleManager` without selected signers. In 3.14.0, these methods passed that error on as thrown.
- When the RPC rejects a smart account transaction (`ERROR` or `TRY_AGAIN_LATER`) and returns no hash, `OZTransactionResult.hash` holds the hash of the signed transaction. In 3.14.0, it held an empty string.
- Automatic context rule resolution compares the tag of a deployment from an executable reference with a `CreateContractExternalRef` rule by its bytes, as the contract does. A tag that is not valid UTF-8 matches only a Default rule, and the error without one names the owner and the tag bytes in hex. A tag that starts with a byte order mark matches only a rule whose tag starts with one. In 3.14.0, each invalid byte sequence read as U+FFFD and a leading byte order mark was dropped, so such a deployment could select a rule that the contract then refused.
- `OZContextRuleManager.listContextRules` throws `SmartAccountInvalidInput` (code 7003) for a stored context rule whose field name, name, context type, external-reference tag or signer type is not valid UTF-8. The calls that read such a rule, such as `removeSignerBySigner`, `removePolicyByAddress` and signing with automatic rule resolution, throw it as well. Passkey signing with a credential that is not stored on the device skips such a rule field or signer while it looks for the passkey in the wallet's context rules. In 3.14.0, all of these threw `FormatException`.
- `OZSmartAccountAuthPayloadCodec.read` ignores a signature map key that is not valid UTF-8, as it ignores an unknown key, and `OZSmartAccountAuthPayloadCodec.signerFromScVal` throws `SmartAccountTransactionSigningFailed` (code 5002) for a signer type that is not valid UTF-8. `OZSmartAccountAuth.signAuthEntry` and `addRawSignatureMapEntry`, which read the signature map an entry already holds, behave the same. A smart account call whose simulated authorization adds a signer with a type that is not valid UTF-8 throws `SmartAccountTransactionSigningFailed` before any signer is asked, as for an unknown signer type. In 3.14.0, all of these threw `FormatException`.
- `OZSmartAccountBuilders.signerMatchesCredentialId` compares the bytes the credential ID encodes, in Base64URL or standard Base64, padded or unpadded. The standard Base64 spelling of a signer's ID, such as `+///` for `-___`, matches the signer, and a spelling with wrong padding, such as `-___=`, matches none. An empty or undecodable ID gives `false`. In 3.14.0, the method compared Base64URL text without its trailing `=`.
- `OZIndexerClient.lookupByCredentialId` throws `SmartAccountInvalidInput` (code 7003) for an empty credential ID before it sends a request. In 3.14.0, it requested `/api/lookup/` without an ID.
- On the web, `BrowserWebAuthnProvider.register` handles an attestation object with a map key before `authData` that is not valid UTF-8. With the public key from the browser's `getPublicKey()`, it returns the registration with `deviceType` and `backedUp` null; without it, it throws `WebAuthnRegistrationFailed`. In 3.14.0, it threw `FormatException` once it had read the public key.
- `OZLocalStorageAdapter` throws `SmartAccountStorageReadFailed` when the browser's `localStorage` fails to read a credential in `get`, `getAll`, `getByContract` or `update`, or the session in `getSession`. The same holds for the credential index in `getAll`, `getByContract` and `delete`. It throws `SmartAccountStorageWriteFailed` when `localStorage` fails to remove the credential or write the index in `delete`, or to remove entries in `clear` or `clearSession`. Each has the browser's error as cause. In 3.14.0, these reads, removals and index writes passed the browser's error on as thrown.
- `OZIndexerClient.lookupByAddress`, `getContract` and `getStats` throw `SmartAccountIndexerRequestFailed` with the decoding error as cause when a field of the indexer's answer has a JSON type the method cannot read, such as a string for `contracts`. In 3.14.0, they threw the decoding error, such as a `TypeError`.
- `OZRelayerClient.send` and `sendXdr` read a relayer answer with several `Content-Type` values: they parse the body when one value is a JSON type and return the `Unexpected Content-Type` failure otherwise. An error while they read an answer comes back as a failed `OZRelayerResponse`. In 3.14.0, an answer with several `Content-Type` values made both methods throw an `Exception`.
- The unsubscribe function that `OZSmartAccountEventEmitter.addListener` returns removes only the registration of its own call, also when the same listener was added twice. In 3.14.0, calling one unsubscribe function twice removed both registrations.

## [3.14.0] - 2026-12-10

### Added
- `SubmitTransactionResponse.type`, `title`, `status`, and `detail`, and `SubmitTransactionResponseExtras.invalidField`, `reason`, and `diagnosticEvents` tell why Horizon rejected a submission. `ExtrasResultCodes.innerTransactionResultCode` gives the inner result code of a failed fee bump.
- `SubmitAsyncTransactionResponse.errorResultXdr` holds the result XDR of an `ERROR` submission when Horizon sends it.
- `AccountDataResponse.sponsor` names the sponsor of a sponsored data entry.
- `ClaimableBalanceResponse.pagingToken` holds the balance's cursor; `ClaimableBalanceResponseLinks.transactions` and `operations` link to its transactions and operations.
- `ClaimantPredicateResponse.beforeAbsoluteTimeEpoch` holds an absolute-time deadline in Unix seconds.
- `LiquidityPoolResponse.lastModifiedLedger` and `lastModifiedTime` tell when a pool last changed; the time is null when Horizon's history lacks that ledger.
- A security policy (`SECURITY.md`) tells developers how to report a vulnerability: through GitHub's private vulnerability reporting.

### Changed
- Breaking: `SubmitTransactionResponse.extras.envelopeXdr` and `resultXdr` are nullable, because Horizon omits them for some rejected submissions, such as a malformed envelope. In 3.13.0 the submit call threw a `TypeError` for such a response; check both for null.
- Breaking: `Balance.asset` in `AccountResponse.balances` is `Asset?`, null for a liquidity pool share balance; 3.13.0 threw a `TypeError` when it was read for one. Check for null, and tell a pool share balance apart by its `assetType`, never by a null `asset`.
- Breaking: `OfferResponse.lastModifiedTime` is `String?`, null when Horizon's history lacks the ledger of the offer's last change. In 3.13.0 loading such an offer threw a `TypeError`; check for null.
- Breaking: `LedgerResponse.failedTransactionCount` and `txSetOperationCount` are `int?`, null when Horizon has not stored these counts. In 3.13.0 loading such a ledger threw a `TypeError`; check for null.
- Members that Horizon always sends, nullable in 3.13.0, are non-nullable in `TransactionResponse`, `TransactionResponseLinks`, `PreconditionsTimeBoundsResponse`, `PageLinks`, `ExtrasResultCodes`, `Signer`, and the claimable balance classes. The same holds for the home domain, trustline authorization, and trustline flags effects and the allow trust, clawback, manage data, path payment, and set trustline flags operations. Reading code needs no change; the analyzer may report null checks that are no longer needed. Code that constructs these classes, or decodes hand-written JSON into them, supplies these values, plus the new required `pagingToken`, `transactions`, and `operations` of the claimable balance classes and `lastModifiedLedger` of `LiquidityPoolResponse`.
- Agent skill 1.13.0 shows the Horizon response members with their nullability in 3.14.0. The skill's API reference lists the public API of 3.14.0.

### Fixed
- `TradeResponse.baseAsset` and `counterAsset` return the native asset for the XLM side of a trade; in 3.13.0 they threw a `TypeError` for it.
- `TransactionResponse.sourceAccountMuxed` and `sourceAccountMuxedId` hold the muxed source account of a transaction sent from an `M...` address. In 3.13.0 they were null for every Horizon response, because the SDK read keys Horizon does not send.

## [3.13.0] - 2026-11-27

Migration guide: [documentation/migration/3.13.0.md](documentation/migration/3.13.0.md)

### Added
- `SACClient` opens a Stellar Asset Contract from an `Asset` or a contract id without an RPC request. It has typed `balance`, `transfer`, `transferAndSend`, `decimals`, `name`, and `symbol`, `toBaseUnits()` for decimal amounts, and a read-only mode without a keypair.
- `Asset.contractId(network)` derives the id of the asset's Stellar Asset Contract.
- `SACSpec` embeds the Stellar Asset Contract spec at upstream commit 4f08d14.
- `SorobanClient.forSpecEntries()` builds a client from spec entries without an RPC request. With `readOnly: true`, its transactions simulate without loading the source account and refuse to sign, send, or restore.
- `DeploySACWithAssetHostFunction` takes optional constructor arguments; with an argument list, including an empty one, it writes `HOST_FUNCTION_TYPE_CREATE_CONTRACT_V2`.
- `TimeBounds.fromBigInt()`, `TimeBounds.minTimeBigInt`, `TimeBounds.maxTimeBigInt` and `TransactionPreconditions.minSeqAgeBigInt` take and return time bounds and the minimum sequence age as exact unsigned 64-bit values.

### Changed
- Breaking: XDR-JSON and TxRep write and read an offer id as a signed 64-bit integer, as the XDR schema defines it. Offer id -16 is written as `"-16"`. The `offerID` field of `XdrManageSellOfferOp`, `XdrManageBuyOfferOp`, `XdrOfferEntry`, `XdrLedgerKeyOfferBase`, `XdrLedgerKeyOffer`, `XdrClaimOfferAtom` and `XdrClaimOfferAtomV0` is an `XdrInt64`, where it was an `XdrUint64`; read its value with `.int64`. `ManageSellOfferOperation` and `ManageBuyOfferOperation` throw a `FormatException` from `toXdr()` for offer id text that is not plain decimal, such as `"+16"`, `"016"` or `"0x10"`, which gave offer id 16 before this change. An offer id outside the int64 range is refused when read. Before this change, a negative offer id was written as a number above 2^63-1, and reading its signed form failed.
- Breaking: SEP-7 `signAndSubmitTransaction()` posts to a `url:` callback only over `https` with a host, or over `http` to `localhost`, `127.0.0.1`, or `[::1]` without userinfo. It throws an `ArgumentError` for any other callback URL, such as an `http` URL of a host in the local network. Before this change, it accepted every callback URL that parsed, and a URL that did not parse threw a `FormatException`.
- `SorobanClient.forClientOptions` opens Stellar Asset Contracts with the embedded spec.
- `TimeBounds.minTime`, `TimeBounds.maxTime` and `TransactionPreconditions.minSeqAge` throw a `StateError` for a value that the platform `int` cannot hold, and `minSeqAge` refuses a negative value. Before this change, they returned a clamped or rounded number, and a negative age wrapped modulo 2^64 when another field selected V2 and was dropped otherwise.
- `Network` compares by `networkPassphrase`, with a matching `hashCode`.
- The SEP-38 compatibility matrix targets SEP-38 2.5.1, which corrects the `buy_amount` description to `total_price * buy_amount = sell_amount`.
- The documentation and agent skill 1.12.0 cover the Stellar Asset Contract client and the SEP-7 submission rules. They describe memo text, contract strings, symbols, and function names as the bytes the XDR holds. The skill's API reference lists the public API of 3.13.0.

### Fixed
- A transaction read from a V0 envelope with `AbstractTransaction.fromEnvelopeXdr()`, `fromEnvelopeXdrString()` or `Transaction.fromV0EnvelopeXdr()` writes a V0 envelope from `toEnvelopeXdr()` and `toEnvelopeXdrBase64()`. An unchanged transaction gives the bytes of the input. It writes a V1 envelope while it holds Soroban data or a precondition other than time bounds. The hash, `toXdr()` and the inner transaction of a fee bump keep the V1 form. Before this change, such a transaction was written as a V1 envelope.
- `AbstractTransaction.fromEnvelopeXdr()`, `fromEnvelopeXdrString()` and `Operation.fromXdr()` read an inflation operation as the new `InflationOperation`, which encodes it unchanged. Before this change, they threw an exception, so a transaction with inflation could not be read or hashed.
- `AbstractTransaction.fromEnvelopeXdr()`, `fromEnvelopeXdrString()` and `Operation.fromXdr()` keep the price of a manage sell offer, manage buy offer, create passive sell offer or liquidity pool deposit operation exactly as the XDR holds it. Before this change, a price not in lowest terms was reduced, so the transaction got a hash that does not exist on the network.
- `AbstractTransaction.fromEnvelopeXdr()`, `fromEnvelopeXdrString()` and `FeeBumpTransaction.fromFeeBumpTransactionEnvelope()` keep the signatures of a fee bump envelope. Before this change, they were dropped, so a parsed fee bump was written back without its fee-account signatures, and SEP-7 `signAndSubmitTransaction()` kept only its own.
- `DeploySACWithAssetHostFunction` keeps a `HOST_FUNCTION_TYPE_CREATE_CONTRACT_V2` host function with its constructor arguments when it reads one. Before this change, it wrote it back as `HOST_FUNCTION_TYPE_CREATE_CONTRACT`, so an imported transaction that deploys a Stellar Asset Contract this way got another hash.
- Binary XDR decoding and encoding throw a `RangeError` for an array, string, or variable-length opaque value longer than the maximum its XDR definition declares, such as a 29-byte memo text or 101 operations. TxRep reading refuses such values, and XDR-JSON reading and writing refuse a symbol over 32 bytes. Before this change, the SDK read and wrote such values, which the network rejects.
- `TransactionBuilder.build()` throws for more than 100 operations and leaves the source account's sequence number unchanged. Before this change, it built the transaction.
- Binary XDR decoding throws for input that ends inside the padding of a string or opaque value and for a presence flag other than 0 or 1. `fromBase64EncodedXdrString()`, `AbstractTransaction.fromEnvelopeXdrString()`, and the other decoders of a complete value throw when bytes follow the value. Before this change, such input decoded, so different bytes read as the same transaction.
- `TxRep.transactionEnvelopeXdrBase64FromTxRep()` throws for a signature hint that is not 4 bytes. Before this change, it wrote the hint to XDR with its wrong length.
- `AbstractTransaction.fromEnvelopeXdr()`, `fromEnvelopeXdrString()` and `TransactionPreconditions.fromXdr()` keep a `PRECOND_V2` precondition as V2, and `TransactionPreconditions` with a minimum sequence number of 0 or less write `PRECOND_V2`. Before this change, a V2 precondition without ledger bounds, extra signers, or a positive sequence condition was written back as `PRECOND_TIME` or `PRECOND_NONE`, and such a minimum sequence number was dropped. The transaction then had a different hash.
- Reading a transaction keeps large time bounds and minimum sequence ages exactly, so its hash and its envelope match the input. This covers values over 2^63-1 on the Dart VM and over 2^53 in the browser. Before this change, the values were clamped or rounded, and in the browser a value of 2^64-1 made `hash()` throw.
- `TimeBounds` has a `hashCode` that agrees with `==`, so equal time bounds match in sets and maps.
- `ManageSellOfferOperation` and `ManageBuyOfferOperation` throw a `FormatException` from `toXdr()` for an offer id outside the int64 range, also when a transaction that holds the operation is written to XDR. Before this change, such a value encoded a different offer id or failed in the encoder.
- `XdrLedgerKey.getOfferOfferId()` and `SubmitTransactionResponse.getOfferIdFromResult()` read the offer id as a signed value and return a negative offer id as a negative number. Before this change, they read it as unsigned and returned a positive number for it.
- Parsing contract byte code reads the spec, environment meta and meta sections by their wasm section bounds. `SorobanContractParser.parseContractByteCode()` throws `SorobanContractParserFailed` with the byte offset for an entry that does not decode, an unknown entry kind or a malformed section. Entries from every `contractmetav0` section are read, in module order. Before this change, parsing stopped at the first entry it could not decode and returned the entries before it without an error.
- `SorobanClient.deploy()` and `SorobanClient.deployFromExternalRef()` throw `SorobanContractParserFailed` before the deployment transaction is submitted when the contract code cannot be parsed. This applies when the RPC returns the code entry before the deployment. Without the entry, the contract is deployed, and the error is thrown when the contract is loaded by its id. Before this change, code that did not parse was deployed before the call threw. A spec entry that did not decode gave a client with only the spec entries before it.
- A contract with more than one `sep` meta entry lists the SEPs of all of them in `SorobanContractInfo.supportedSeps`, and `metaEntries['sep']` holds their values joined with a comma, as SEP-47 defines. Before this change, only the last `sep` entry of the first `contractmetav0` section counted.
- A memo text, an `SCV_STRING` or `SCV_SYMBOL` value, and a contract function name keep their bytes when they are not valid UTF-8 or start with a byte order mark. Binary XDR, XDR-JSON, and TxRep read and write them unchanged. `XdrMemo.textBytes`, `XdrSCVal.strBytes`, `XdrSCVal.symBytes`, `XdrSCVal.forStringBytes()`, `XdrSCVal.forSymbolBytes()`, `XdrInvokeContractArgs.functionNameBytes`, and `XdrInvokeContractArgs.withFunctionNameBytes()` hold them. Before this change, decoding such bytes threw a `FormatException`, and the decoder dropped a leading byte order mark, so the SDK wrote the value back with other bytes.
- Every other XDR string read as text, such as a contract spec doc or a contract meta value, keeps a leading byte order mark. The text views `MemoText.text`, `XdrMemo.text`, `XdrSCVal.str`, `XdrSCVal.sym`, `XdrInvokeContractArgs.functionName`, `InvokeContractHostFunction.functionName`, `executableTagString`, and `tagString` keep it too, and throw a `FormatException` for bytes that are not valid UTF-8. `XdrUtf8` reads and writes text this way. Before this change, the decoder dropped a leading byte order mark, so the text did not match the bytes on the network.
- Transactions, fee bumps, and Soroban authorization entries keep a text memo, a string or symbol argument, or a function name that is not valid UTF-8. `AbstractTransaction.fromEnvelopeXdrString()`, TxRep, and SEP-7 `signAndSubmitTransaction()` read, hash, sign, and write them back unchanged. `MemoText.fromBytes()`, `MemoText.bytes`, and `InvokeContractHostFunction.functionNameBytes` hold such bytes. `MemoText` equality and hash code compare the bytes. `TransactionResponse.memo` reads a text memo from Horizon's `memo_bytes`. SEP-10 challenge validation refuses such a memo with `ChallengeValidationErrorInvalidMemoType`, and SEP-45 refuses such a function name with `ContractChallengeValidationErrorInvalidFunctionName`. `XdrSCVal.toNative()` returns such a string or symbol, or a map with such a key, as the value itself. Before this change, these paths threw, `isValidSep7Url()` refused such a transaction, and a text memo from Horizon held replacement characters or threw a `MemoTooLongException`.
- Without a callback, SEP-7 `signAndSubmitTransaction()` submits to the Horizon of the network, public, testnet, or futurenet, matched by passphrase, and throws an `ArgumentError` for any other network. Before this change, futurenet, a custom network, and a `Network` built from the public passphrase went to testnet.
- SEP-7 `signAndSubmitTransaction()` throws an `ArgumentError` for a `callback` that does not start with `url:`, including an empty one, and sends nothing. Before this change, it submitted the transaction to Horizon.
- Binary XDR encoding throws a `RangeError` and TxRep writing an `Exception` for a fixed-length opaque value whose length differs from its XDR definition, such as a 31-byte `XdrHash`. XDR-JSON writing throws a `FormatException` for such a value written as hexadecimal. Writers treat an asset code of up to 4 or 12 bytes as padded with zero bytes to that width, and a longer code throws, also in TxRep reading. `XdrDataOutputStream.writeFixedOpaque()` and `writeAssetCode()` are new, and `XdrJsonHelper.hex()` takes an `expectedLength`. Before this change, binary encoding wrote such a value, or a 3-byte code of an `XdrAssetAlphaNum12`, as another value or shifted the fields after it. The SDK also wrote XDR-JSON and TxRep that it could not read back, and the TxRep readers of asset code fields took a code of any length.
- `AbstractTransaction.fromEnvelopeXdr()`, `fromEnvelopeXdrString()`, and `Operation.fromXdr()` keep a set options signer weight above 255 as read. `SetOptionsOperationBuilder.setSigner()` throws a `RangeError` for a weight outside 0 to 2^32-1, as does `SetOptionsOperation.toOperationBody()` when the operation has a signer. Before this change, the weight was reduced modulo 256, so a weight of 256 was written back as 0, which removes the signer.
- `AbstractTransaction.fromEnvelopeXdr()`, `fromEnvelopeXdrString()`, `Operation.fromXdr()`, and `Asset.fromXdrChangeTrustAsset()` throw a `FormatException` for a liquidity pool share whose fee is not 30. Before this change, the pool share was written back with the fee 30.
- `AbstractTransaction.fromEnvelopeXdr()`, `fromEnvelopeXdrString()`, and `Operation.fromXdr()` throw a `FormatException` for an allow trust `authorize` value other than 0, 1, or 2, and the `AllowTrustOperationBuilder` constructor throws a `RangeError` for it. Before this change, such a value was written back as 0.
- `AbstractTransaction.fromEnvelopeXdr()`, `fromEnvelopeXdrString()`, and `Operation.fromXdr()` throw a `FormatException` for an allow trust asset of the 12-character code type whose code is shorter than 5 characters. Before this change, the code was written back with the 4-character type.
- `AbstractTransaction.fromEnvelopeXdr()`, `fromEnvelopeXdrString()`, `Operation.fromXdr()`, `Asset.fromXdr()`, and `Asset.fromXdrChangeTrustAsset()` throw a `FormatException` for an asset code that is read as text and has a byte above 0x7F anywhere in the code field. Before this change, such a byte before the first zero byte was written back as UTF-8 where the longer code fit, so the code bytes E9 00 00 00 became C3 A9 00 00.

## [3.12.0] - 2026-11-16

Migration guide: [documentation/migration/3.12.0.md](documentation/migration/3.12.0.md)

### Added
- Smart accounts on OpenZeppelin stellar-accounts 0.8. Before it asks the first signer of an operation, the kit reads the WASM hash the wallet runs, with one `getLedgerEntries` request that also sets the signature expiration in place of `getLatestLedger`. It signs the 0.8 digest, `sha256` of the `AuthDigestPreimage` XDR that binds the account address, for the 0.8.0 build `c514d35e...` and for every hash that `OZSmartAccountConfig.authDigestSchemes` maps to `OZAuthDigestScheme.preimageV1`; the map can also map `c514d35e...` to `OZAuthDigestScheme.legacyConcat`. Every other wallet signs the 0.7 digest as before. On 0.8 wallets a Delegated signer authorizes the preimage. Map each own build that implements `preimageV1`: without the entry the contract rejects the authorization after the signers have signed, and nothing executes.
- `OZSmartAccountAuth.computeEntryAuthDigest` returns the signature payload, the digest and the delegated `__check_auth` arguments of an auth entry for an `OZAuthDigestScheme`, as `OZEntryAuthDigest`.
- `OZBuilders.createCreateContractExternalRefContextType(owner, tag)` builds a rule for contracts deployed from an executable reference (CAP-0085).
- Automatic context rule resolution in `OZTransactionOperations.submit` and `OZMultiSignerManager.submitWithMultipleSigners` covers an auth entry that deploys a contract from an executable reference. It matches an `OZContextRuleTypeCreateContractExternalRef` rule with the same owner and tag, or a Default rule. A Stellar Asset Contract deploy throws `SmartAccountInvalidInput`.
- `OZContractErrorCodes` decodes 3017 `DelegatedSignerIsContextContract` and 3018 `SelfDelegatedSigner`.

### Changed
- Breaking: `OZContextRuleType` has the subclass `OZContextRuleTypeCreateContractExternalRef(owner, tag)`. `listContextRules` returns such rules, where it threw "Unknown context_type discriminant", and the kit signs for wallets that hold one. A `switch` over `OZContextRuleType` that lists its subclasses needs a case for it.
- Breaking: `OZSignerManager.addDelegated` and `OZContextRuleManager.addContextRule` refuse a Delegated signer with a contract (`C...`) address, the wallet included, because a contract delegate can let anyone authorize the account (GHSA-jpg9-m7w4-c7wc). `OZTransactionOperations.submit` and `OZMultiSignerManager.submitWithMultipleSigners` refuse the same signers, and a muxed contract address (`W...`) as a Delegated address or an External verifier, in `add_signer`, `batch_add_signer` and `add_context_rule` calls on the wallet before they ask any signer. Contract delegates already on a wallet are read as before; to close the gap, remove such a signer, or upgrade the wallet and every smart account it delegates to.
- The SEP-51 compatibility matrix targets SEP-51 2.1.0, which adds the W strkey of muxed contract addresses.
- The documentation and agent skill 1.11.0 cover stellar-accounts 0.8 and SEP-51 2.1.0. The skill's API reference lists the public API of 3.12.0.

### Deprecated
- `OZSmartAccountAuth.buildAuthDigest` computes the 0.7 digest only; use `computeEntryAuthDigest` with the wallet's scheme.

### Fixed
- Apps on Android Gradle Plugin 8.13 and later pass the AAR metadata check of the SDK's Android plugin, which compiles against API level 35.

### Security
- `addDelegated`, `addContextRule` and the signing pipelines refuse the shared default deployer as a Delegated signer. Its secret derives from a public string, so anyone could authorize the account through it.

## [3.11.0] - 2026-11-14

### Added
- `SimulateTransactionResponse.reportedContractError()` returns an immutable code, provenance and optional emitting contract ID selected from the host header or diagnostic events.
- `SmartAccountTransactionSimulationFailed.withSimulationData` and `SorobanSimulationException` carry immutable diagnostic-event snapshots and reported contract errors; `AssembledTransaction.getSimulationData` and `SorobanClient.deploy`, `deployFromExternalRef`, `install`, and `invokeMethod` throw `SorobanSimulationException` for a failed simulation.
- `OZContractErrorCodes.decodeFromSimulationException` maps the reported code without searching later events or message text.

### Changed
- The Horizon compatibility matrix targets Horizon v30.0.1 and the Soroban RPC matrix targets stellar-rpc v30.0.1; both retain their reported coverage.
- The documentation and agent skill 1.10.0 describe the contract error a failed simulation reports: the typed `reportedContractError` of `SmartAccountTransactionSimulationFailed`, the message suffix for a code from the diagnostic events, and `OZContractErrorCodes.decodeFromSimulationException`. The skill quotes the TxRep error messages as the SDK throws them, and its API reference lists the public API of 3.11.0.

### Fixed
- Soroban and smart-account simulation failures include reported contract errors hidden by constructor or authorization failures in their messages when diagnostic events provide them.
- Soroban client JSON-RPC simulation failures name the RPC code and message and retain the original RPC error.
- TxRep rejects malformed and out-of-range integers with a `FormatException` naming the field and token.
- `ContractSpec.nativeToXdrSCVal` accepts a `BigInt` or a decimal string for u64, i64, timepoint, duration and the 128 and 256-bit types, including the values `XdrSCVal.toNative` returns, and throws `ContractSpecException` for a value outside the type's range. An integral `double` beyond the int64 range converts exactly, and a `BigInt` for a `Val` parameter is checked against the i128 range.
- `ContractSpecException` messages replace a secret seed in the echoed input with `a secret seed (S...)`.
- `ContractSpec.nativeToXdrSCVal` and `funcArgsToXdrSCValues` convert a struct, union or enum value when an earlier function, event or error enum has the same name, instead of throwing `ContractSpecException` "Unsupported UDT type".
- `StellarToml`, `StellarToml.fromDomain` and `StellarToml.currencyFromUrl` throw a `FormatException` naming the field and the type found for a field, section or list element of the wrong type.
- Errors for an invalid strkey address, id, offer id, memo id or hex string name a value that starts with `S` or `s` as `a secret seed (S...)` or a value starting with S and leave the value out. Errors that show an amount, price, federation address, memo hash, Soroban method name, duplicate ScMap key, TxRep integer or `ContractSpecException` input replace each run of 40 or more letters and digits that starts with `S` or `s`. This also covers a seed with a changed, missing or added character.
- `StellarSDK.submitTransactionEnvelopeXdrBase64` and `submitAsyncTransactionEnvelopeXdrBase64` run the SEP-29 memo-required check on an envelope string with line breaks (`\r`, `\n`) and post the string as passed.

### Security
- The XDR generator resolves activesupport to 8.1.4.1, which fixes GHSA-8474-xrp6-wh69. Build tooling only, generated output is unchanged.
- Horizon request builders throw `ArgumentError` before any request when an account id, asset issuer or transaction hash starts with `S` or `s`, so a secret seed passed by mistake is not sent to Horizon.

## [3.10.0] - 2026-10-25

### Added
- `ContractCreditedEffectResponse` carries `contractMuxed` and `contractMuxedId` when Horizon reports a transfer or mint to a muxed contract address.
- `LedgerEntry.ledgerKeyXdr` decodes the entry key as an `XdrLedgerKey`.

### Changed
- The `InvokeContractHostFunction` constructor and its `contractID` setter accept only a contract (`C...`) address or the 64-character hex of a contract id as the contract to invoke and throw `ArgumentError` for any other input: "The contract to invoke must be a contract (C...) address, got <kind> address: <address>", where the kind is an account (G...), a muxed account (M...), a muxed contract (W...), a claimable balance (B...) or a liquidity pool (L...), followed by "; use its base contract (C...) address" for a muxed contract, "The contract to invoke must be a contract (C...) address, got a secret seed (S...) instead of an address" for a secret seed, which the message never repeats, or "The contract to invoke must be a contract (C...) address: <address>" for any other input that is no address. `AssembledTransaction.build` and `AssembledTransaction.buildWithOp` throw it before any request. A host function decoded from XDR keeps a target of any address kind, and `toXdr` re-encodes it unchanged.
- `SorobanClient.forClientOptions`, `SorobanServer.loadContractCodeForContractId` and `SorobanServer.loadContractInfoForContractId` reject any other contract id the same way before any request, with the subject "The contract to load".
- `SorobanServer.getContractData` rejects any other contract id the same way before any request, with the subject "The contract data owner", and throws `ArgumentError` "Contract data keys cannot contain muxed account (M...) or muxed contract (W...) addresses" for a key that holds such an address, also inside a `Vec` element or a `Map` key or value.
- `Address` and `MuxedContract` compare by value: two instances are equal when they encode to the same XDR address, and they serve as map keys and set members.
- The Horizon compatibility matrix targets Horizon v30.0.0 and the Soroban RPC matrix targets stellar-rpc v30.0.0; both retain their reported coverage.
- The documentation and the agent skill describe where a muxed contract (`W...`) address throws `ArgumentError` before any request. It throws as the contract to invoke or load, as a contract data owner, and inside a contract data key. They also describe the bound of 500 levels on binary XDR decoding and the deadline rule of transaction status polling. The examples of the getting-started and SDK usage pages declare each variable once per fence. The skill's examples declare the names they use, and none prints a secret seed or token. The skill describes SEP-30 recovery with two servers, a smart account backup signer in its own Default context rule, and the 48-byte SEP-10 challenge nonce. Its remote signer checks the authorization invocation and sets the signature expiration ledger before signing. Its Horizon examples use the SDK's request builders, and its security example takes a mainnet RPC URL the developer supplies. Agent skill 1.9.0 carries the API reference generated from the public API of 3.10.0.

### Deprecated
- `EventInfo.inSuccessfulContractCall`: Stellar RPC 30 and later omit the field; the SDK still reads it from older servers.
- `LedgerEntry.keyValue` decodes the `LedgerKey` as an `XdrSCVal`, which does not yield the key; use `ledgerKeyXdr`.

### Fixed
- Binary XDR decoding bounds the nesting of recursive types such as `XdrSCVal`, `XdrClaimPredicate` and `XdrSCSpecTypeDef` at 500 levels and throws an `Exception` past it, so hostile input cannot exhaust the stack.
- `EventInfo` reads `operationIndex` and `transactionIndex` from `getEvents` responses, so `opIndex` and `txIndex` carry the indexes the server sends.
- Horizon list queries parse in minified web release builds.
- `MemoId` accepts the id 0, so envelopes and Horizon transaction records with that memo decode and SEP-7 links with `memo=0` pass validation.
- `URIScheme.isValidSep7Url` returns an invalid result for a `tx` link whose `xdr` fails to decode with a `RangeError`, such as a truncated envelope or a negative array count.
- `URIScheme.addSignature` refuses a link whose first query parameter is `signature`.
- `AssembledTransaction.send` and `signAndSend` end status polling when `timeoutInSeconds` has elapsed, including the time of each status request, and make a last status request at the deadline. They retry failed status requests and name the last request error in the timeout exception.
- `LedgerEntry.ext` reads the extension from the RPC `extXdr` response key.
- The agent skill's generated API reference keeps the type parameters of generic classes in their section headers and omits members annotated `@internal`.

## [3.9.0] - 2026-10-15

Migration guide: [documentation/migration/3.9.0.md](documentation/migration/3.9.0.md)

### Added
- XDR definitions updated to stellar-xdr commit `579a90b` (CAP-0084 muxed contract addresses, CAP-0087 ML-DSA cost types). `XdrSCAddressType` gains `SC_ADDRESS_TYPE_MUXED_CONTRACT` (5), and `XdrSCAddress` the arm `muxedContract`, an `XdrMuxedContract` (`id`, an `XdrUint64`; `contractId`, an `XdrHash`). `XdrContractCostType` gains nine members, `MlDsa44DecodeVerifyingKey` (86) through `VerifyMlDsa87Sig` (94). The muxed contract strkey `W...` (SEP-0023, base value `22 << 3`) carries the 32-byte contract id followed by the 8-byte big-endian id. `StrKey` gains `encodeMuxedContractId`, `decodeMuxedContractId`, and `isValidMuxedContractId`, `VersionByte` gains `MUXED_CONTRACT`, and `StellarProtocolConstants` gains `VERSION_BYTE_MUXED_CONTRACT`, `STRKEY_MUXED_CONTRACT_LENGTH`, and `MUXED_CONTRACT_DECODED_LENGTH`. The immutable `MuxedContract` pairs a contract with an id: `contractId` (the `C...` strkey), `id`, and `muxedContractId` (the `W...` strkey), with `fromMuxedContractId`, `toXdr`, `fromXdr`, and `toAddress`. Its constructor takes the contract id as a `C...` strkey or as hex and throws `ArgumentError` for any other contract id or for an id outside the unsigned 64-bit range. `Address` gains `TYPE_MUXED_CONTRACT` (`W...`, CAP-0084), `muxedContractId`, `forMuxedContractId`, and `forMuxedContract`, which builds through `MuxedContract` and follows the same rule. `XdrSCAddress.forMuxedContractId` builds the arm and `toStrKey` returns its `W...` strkey; `XdrMuxedContract.forMuxedContractId` and `muxedContractId` convert between the struct and the strkey; `XdrSCVal.forMuxedContractAddress` builds the value and `XdrSCVal.forAddressStrKey` accepts a `W...` strkey. `addressFromId` resolves a `W...` strkey to a `TYPE_MUXED_CONTRACT` address. `SorobanAuthorizationEntry.sign` rejects a `W...` `forAddress`, and `SorobanAuthorizationEntry.withDelegates` a `W...` delegate, as they reject an `M...` address, with messages naming both kinds. `SorobanClient.deployFromExternalRef` refuses a muxed contract owner with its non-contract owner error. XDR-JSON renders a muxed contract address as its `W...` strkey; the cost type keys run from `ml_dsa44_decode_verifying_key` to `verify_ml_dsa87_sig`. `Address.fromXdr` returns a `TYPE_MUXED_CONTRACT` address for the new arm where it threw, and `XdrSCVal.toNative` returns that `Address`. `XdrSCAddressType` and `XdrContractCostType` are classes of constants, not Dart enums, so a `switch` statement that omits the new members gets no analyzer diagnostic and runs no case for them. Existing members, arms, and XDR-JSON keys keep their values. Before this change, decoding `SC_ADDRESS_TYPE_MUXED_CONTRACT` or a cost type from 86 to 94 threw for an unknown enum value.
- SEP-23 compatibility matrix: [compatibility/sep/SEP-0023_COMPATIBILITY_MATRIX.md](compatibility/sep/SEP-0023_COMPATIBILITY_MATRIX.md).

### Changed
- Breaking: the XDR-JSON parser rejects a twelve-byte asset code (the `asset_code` of `XdrAssetAlphaNum12` and every other `AssetCode12` field) whose string unescapes to fewer than five bytes, as the reference implementation does since 30.0.0; a short code is written with escaped NUL bytes, `"ABC\\0\\0"` for a three-character code. Before this change, `"ABC"` was accepted and produced an asset code that the network rejects as invalid.
- Breaking: `SorobanAuthorizationEntry.sign` rejects an entry whose credential address is a muxed account (`M...`) or muxed contract (`W...`) address, as it rejects such a `forAddress` target. The `Exception` names the address: "Muxed account (M...) and muxed contract (W...) addresses are not valid Soroban auth credential addresses: <address>; use the underlying G... or C... address instead". Before this change, `sign` checked only its `forAddress` target; an entry with a muxed credential address came back signed, and the host rejected it later.
- Breaking: `ContractSpec.nativeToXdrSCVal` and `funcArgsToXdrSCValues` accept a `G...` or `C...` strkey, the 64-character hex of a contract's 32-byte hash, or an `Address` of type account or contract for an `Address` parameter. A `MuxedAddress` parameter also accepts an `M...` or `W...` strkey or an `Address` of type muxed account or muxed contract. Converting a strkey, a hex contract id, or an `Address` throws `ContractSpecException` for a claimable balance or liquidity pool address and for a muxed address given to an `Address` parameter. A malformed strkey, hex of another length, and a value of any other runtime type throw it as well. The exception names the parameter type, the kinds it takes, and the address or runtime type given, so `123` reports `got int`. For both parameter types `null` converts to void and a prebuilt `XdrSCVal` passes through unchanged. Before this change a `MuxedAddress` parameter threw as an unsupported type and the conversion refused an `Address` instance. It accepted a hex contract id only when the hex began with `C`. A malformed `G...` or `C...` strkey threw the strkey decoder's `FormatException`.
- XDR definitions updated to stellar-xdr commit `c2612cf` (CAP-0088 millisecond close time). `XdrStellarValueType` gains `STELLAR_VALUE_SIGNED_MS` (3) and `STELLAR_VALUE_EMPTY_TX_SET_MS` (4), and `XdrStellarValueExt` the arms `signedMsValue` (`XdrStellarValueSignedMsValue`: `closeTimeMs`, `lcValueSignature`) and `proposedMsValue` (`XdrStellarValueProposedMsValue`: the `XdrStellarValueProposedValue` fields plus `closeTimeMs`). `closeTimeMs` is the ledger close time in milliseconds, the new `uint64` typedef `TimePointMs`, carried as `XdrUint64` like `TimePoint` and `Duration`. XDR-JSON keys: `signed_ms`, `empty_tx_set_ms`, `close_time_ms`; existing members, arms, and renderings keep their values and keys. `XdrStellarValueType` is a class of constants, not a Dart enum, so a `switch` statement that omits the new members gets no analyzer diagnostic and runs no case for them; a `switch` expression over it already needs a wildcard. Existing code compiles unchanged. Before this change, decoding `STELLAR_VALUE_SIGNED_MS` or `STELLAR_VALUE_EMPTY_TX_SET_MS` threw for an unknown enum value.
- The Horizon compatibility matrix targets Horizon v29.0.0 and the Soroban RPC matrix targets stellar-rpc v29.0.1; both retain their reported coverage.
- The repository documents its build, test, generation and contribution rules in `AGENTS.md` and `CONTRIBUTING.md`; CI checks that every path `AGENTS.md` names exists.
- The documentation and the agent skill describe the muxed contract strkey (`W...`, CAP-0084), the `ContractSpec` address rules, the muxed-address guards of the signing functions and the unsigned placeholder rule. They also state the expiration rule of `signAuthEntries`, the host key order of map arguments, the pool share asset order, the `AssetCode12` input floor, the top-level diagnostic events and the server logger. The documentation index lists the migration guides, newest first. The skill and its plugin manifests declare the MIT license of the repository. Before this change, they named Apache 2.0.
- The `toml` dependency constraint is `>=0.17.0 <0.19.0`, so an app that depends on the SDK can resolve `toml` 0.17 or 0.18. Before this change, `^0.17.0` excluded 0.18.

### Deprecated
- `TransactionEvents.diagnosticEventsXdr` is deprecated because stellar-rpc supplies diagnostic events at the transaction's top level. Read `GetTransactionResponse.diagnosticEventsXdr` for a single transaction or `TransactionInfo.diagnosticEventsXdr` for a transaction list. The deprecated property continues decoding the nested field in older response data.

### Fixed
- Breaking: `AssembledTransaction.signAuthEntries` keeps an auth entry's stored `signatureExpirationLedger` when any node of the entry, top-level or CAP-71 delegate, already carries a signature, so the signatures already on the entry stay valid. This includes the signer's own node, where new signatures are appended, as in a multisig account signed through `authorizeEntryDelegate`. Otherwise it sets `validUntilLedgerSeq`, or the latest ledger plus 100; the latest ledger is fetched at most once per call and only when an entry needs that default. A `validUntilLedgerSeq` that differs from the stored expiration of such an entry throws `ArgumentError` naming both values. Matching entries are signed on copies and the transaction's auth entries are replaced only after every matching entry is signed, so a failure leaves them unchanged. Before this change, `signAuthEntries` passed a fresh expiration ledger on every call. A second signer whose call computed a later default or passed another explicit value therefore signed a different payload than the first, and the host rejected the entry. A signature value of void or an empty vector counts as unsigned; `SorobanAuthorizationEntry.carriesSignature` exposes the check.
- Breaking: `ContractSpec` emits every map it builds with the keys in the Soroban host's order, whether the map comes from a `Map` argument, a map-encoded struct, or a `Map` inferred for an `SC_SPEC_TYPE_VAL` value. It throws `ArgumentError` naming the key when two keys are equal in that order. The comparator `compareScValHostOrder` and the builder `sortedScMap` are public; `compareScValHostOrder` compares `I32`, `I64`, `I128`, `I256` and `LedgerKeyNonce` values as signed integers. Decoded XDR keeps its map order. Before this change, a map kept its insertion order, and the host rejected a call whose map keys were out of its order.
- Breaking: `AssetTypePoolShare` orders two credit assets of the same type and code by the issuers' raw 32-byte public keys, compared as unsigned bytes, as stellar-core does; the `G...` strkey text sorts some issuer pairs the other way. The constructor and `Asset.fromXdrChangeTrustAsset` accept the asset pairs in that order and reject the reversed pair with an `Exception` naming both assets. Before this change, the SDK used that text order, so for such a pair it rejected the order stellar-core accepts and accepted the reversed one.
- `GetTransactionResponse` reads the top-level `diagnosticEventsXdr` list returned by `SorobanServer.getTransaction`. Before this change, events that stellar-rpc supplied outside the nested events object went unread. The documentation of the transaction-list response names `TransactionInfo.diagnosticEventsXdr` as the place of a transaction's diagnostic events.
- `AssembledTransaction.sign` stops on an unsigned account at the top level of a `SOROBAN_CREDENTIALS_ADDRESS_WITH_DELEGATES` entry whatever its delegate nodes carry, and never stops on a contract address at either level. The blocking list holds every unsigned account `needsNonInvokerSigningBy` reports. Before this change, `sign` accepted such an entry when every delegate node was signed or the delegate list was empty. The host rejected the envelope, because an account authenticates with its own signatures (CAP-71).

## [3.8.0] - 28.Sep.2026.
- SEP-29: `StellarSDK.submitTransaction`, `submitFeeBumpTransaction`, `submitAsyncTransaction`, `submitAsyncFeeBumpTransaction`, `submitTransactionEnvelopeXdrBase64` and `submitAsyncTransactionEnvelopeXdrBase64` run the SEP-29 memo-required check before submitting. A transaction without a memo that pays into, path-pays into or merges into an account whose `config.memo_required` data entry is `1` throws the new `AccountRequiresMemoException`, carrying the account id (`accountId`) and the zero-based index of the operation that names it (`operationIndex`), and nothing is submitted. The check performs up to one Horizon account lookup per distinct non-muxed destination, in operation order, stopping at the first account that requires a memo, and only when the transaction has no memo; multiplexed (`M...`) destinations are not looked up, and a destination Horizon does not know (404) is skipped, so the network decides about it. Fee bump transactions are checked through their inner transaction. The envelope-string methods decode the envelope to check it and submit an envelope they cannot decode unchecked. Other lookup failures surface from the submit call as `ErrorResponse` or `TooManyRequestsException`, or as `http.ClientException` for a transport failure, and nothing is submitted. Each method takes the named parameter `skipMemoRequiredCheck`; `skipMemoRequiredCheck: true` submits without the check. SEP-7's `URIScheme.signAndSubmitTransaction()` runs the check when it submits directly to the network, not when it posts to a callback URL, and therefore also throws `AccountRequiresMemoException` for such a transaction; it has no opt-out parameter.
- `StellarSDK.checkMemoRequired(transaction)` runs the same check without submitting: it completes when the transaction may be submitted, throws `AccountRequiresMemoException` otherwise, and surfaces the same lookup failures as the submit methods.
- Subclasses that override one of the six submit methods must add the `skipMemoRequiredCheck` parameter, and classes that implement `StellarSDK` must also implement `checkMemoRequired`.
- `NetworkConstants.HTTP_NOT_FOUND` (404) joins the HTTP status constants.
- SEP-29 compatibility matrix: [compatibility/sep/SEP-0029_COMPATIBILITY_MATRIX.md](compatibility/sep/SEP-0029_COMPATIBILITY_MATRIX.md).
- Operations read from XDR render their `price` string exactly: `ManageBuyOfferOperation`, `ManageSellOfferOperation` and `CreatePassiveSellOfferOperation` built through `builder(...)`, and the `minPrice` and `maxPrice` of `LiquidityPoolDepositOperation`. The string is the decimal expansion of the XDR fraction, up to 20 decimal places and never in exponent notation. A price below 1e-6, such as 1/10000000, was rendered as `"1e-7"`, which `Price.fromString` refused when the operation was encoded again; it now reads `"0.0000001"`.
- `Price.fromString` parses a decimal exactly, as an integer over a power of ten, and expands it with integer arithmetic instead of through a `double`. Every nonzero price whose fraction in lowest terms, with a positive denominator, fits int32 round-trips through the operations above to that fraction: `"0.000000004096"` parses to 1/244140625 and `"0.99999999"` to 99999999/100000000, where the `double` expansion gave 1/244140627 and 1799999971/1799999989. A decimal that no int32 fraction carries exactly yields its closest int32 convergent. At the int32 boundaries the result follows the exact value, so a decimal just above 1/2147483648 parses to 1/2147483647 and a value below -2147483648 is refused. The accepted syntax, the int32 bounds and the exceptions are unchanged.
- `Price` gains `toDecimalString()`, the exact decimal rendering of the fraction described above. A zero denominator throws `ArgumentError`, including when the operation builders above render a price from XDR.
- `removeTailZero` returns a string without a decimal point unchanged. It previously removed trailing zeros from an integer as well, so `removeTailZero("100")` returned `"1"`.
- XDR decoding refuses a negative `string` or variable-length `opaque` length, or one longer than the remaining input, with a `RangeError` naming the length (`XDR byte count cannot be negative, got -1`, `XDR byte count 9 exceeds the 8 remaining bytes`), before any byte of the value is read. A fixed-length field (`XdrHash`, keys, signatures) that runs past the input reports the same count message, and a fixed-width read (`readByte`, `readInt`, `readBigInt64`, `readDouble` and the other 1-, 2-, 4- and 8-byte readers) that runs past the input reports `XDR read of 4 bytes exceeds the 0 remaining bytes`, on every platform, with the read position unchanged. A negative length previously moved the read position backwards and surfaced as a `RangeError` from the underlying list or as a `non-zero padding` `Exception`; an over-long or truncated one surfaced as `RangeError("Reached end of file")` or, for a scalar, as the platform's own out-of-bounds error. `RangeError` is an `Error`, so an `on Exception catch` does not catch it.
- XDR array counts are checked against the remaining input before any element is decoded, with the new `XdrDataInputStream.readArrayLength()`: a negative count throws `RangeError('XDR array count cannot be negative, got <n>')`, and one that the remaining bytes cannot hold throws `RangeError('XDR array count <n> exceeds the maximum of <m> for the <r> remaining bytes')`. A negative count previously decoded as an empty list in the generated decoders. `readIntArray`, `readFloatArray` and `readDoubleArray` already rejected a negative count when sizing the result list; they now report it with the same `RangeError` message and reject an over-long count before allocating.
- XDR union decoders throw `Exception('Unknown <Type> discriminant: <value>')` for a discriminant that has no arm, where they returned a partially decoded object. This covers every union with an `int` discriminant (the `...Ext` unions, `XdrTransactionMeta`, `XdrLedgerCloseMeta`, `XdrTransactionPhase`, `XdrGeneralizedTransactionSet` and others) and `XdrAsset`, `XdrAllowTrustOpAsset`, `XdrMuxedAccount`, `XdrTransactionEnvelope`, `XdrFeeBumpTransactionInnerTx`, `XdrInnerTransactionResultResult`, `XdrHashIDPreimage` and `XdrTransactionSignaturePayloadTaggedTransaction` for enum values without an arm. `URIScheme.isValidSep7Url` reports an envelope with an unknown union arm as invalid. For an envelope with a negative array count it throws `RangeError`, because it catches `Exception` only; it previously returned a result.
- SEP-45: `WebAuthForContracts.decodeAuthorizationEntries` rejects a negative or over-long entry count with `ContractChallengeValidationException`; a negative count previously yielded no entries.
- `XdrDataInputStream` and `DataInput` read a `Uint8List` that is a view on a larger buffer from the view's own offset. Integer and floating-point reads previously started at the beginning of the underlying buffer.
- `StellarProtocolConstants.XDR_ALIGNMENT_BYTES` (4) names the XDR item alignment used for string, opaque and signed payload padding.
- `RequestBuilder.liquidityPoolIdHorizonHex(String)` resolves a liquidity pool id, given as an `L...` strkey or as hex in either letter case, to the 64 lowercase hex characters Horizon serves, and throws `ArgumentError` naming the id and the reason for anything else. `AccountsRequestBuilder.forLiquidityPool`, `EffectsRequestBuilder.forLiquidityPool`, `LiquidityPoolsRequestBuilder.forPoolId`, `LiquidityPoolTradesRequestBuilder.forPoolId`, `OperationsRequestBuilder.forLiquidityPool`, `TradesRequestBuilder.liquidityPoolId` and `TransactionsRequestBuilder.forLiquidityPool` resolve their id through it: a hex id must be exactly 64 hex characters and is sent lowercase, and any other hex id throws `ArgumentError` before a request is made. These methods previously sent a hex id as given. A malformed `L...` id still throws `ArgumentError`; its message now ends with the reason in parentheses.
- `Network.networkId` returns `Uint8List` instead of `Uint8List?`; it never returned null. Callers compile unchanged, though the analyzer now reports `networkId!` as an unnecessary non-null assertion. A subclass overriding the getter or a class implementing `Network` must return `Uint8List`.
- Concrete classes implementing `Price`, `XdrDataInputStream` or `SorobanServer` must add `toDecimalString()`, `readArrayLength()`, or the nullable `logger` getter and setter.
- `SorobanClient.deployFromExternalRef` reports an `executableOwner` that is not a contract address with its own `Exception` message, naming the owner and stating that the executable owner of an external reference must be a contract. Such an owner previously received the `external reference does not resolve: owner ... holds no 32-byte wasm hash entry under tag ...` message, which now covers only a contract owner whose reference does not resolve. With the SDK's default server, a non-contract owner causes no RPC request in either 3.7.0 or 3.8.0; resolving a contract owner's reference still performs a lookup.
- Removed `NetworkConstants.TRANSACTION_TIME_BUFFER_SECONDS` (deprecated since 3.5.0).
- `SorobanServer` no longer writes to stdout. The new `logger` constructor parameter and settable field, a `void Function(String message)?`, receive each RPC response line while `enableLogging` is set and the TLS warning when `httpOverrides` is enabled. Without a logger, both go to `dart:developer` `log` under the name `stellar_flutter_sdk.SorobanServer` (`SorobanServer.logName`). The warning text is `SorobanServer.tlsOverridesWarning`.
- Migration notes: [documentation/migration/3.8.0.md](documentation/migration/3.8.0.md).

## [3.7.0] - 15.Sep.2026.
- `Util.decimalStringToStroops` refuses an amount outside the int64 stroop range, throwing an `Exception` naming the value and the allowed range of -922337203685.4775808 to 922337203685.4775807. An amount past either bound previously encoded with only its low 64 bits kept, so `"922337203685.4775808"` (one stroop past the maximum) went out on the wire as `-922337203685.4775808`. The refusal reaches every operation that builds a stroop amount from a string in `toXdr()`: payments, path payments, offers, create account, change trust, clawback, claimable balances, and liquidity pool deposit and withdraw.
- `XdrDataOutputStream.writeBigInt64` throws `ArgumentError` for a value outside the union of the signed and unsigned 64-bit ranges, -2^63 to 2^64 - 1, instead of keeping only its low 64 bits. Both `XdrInt64` and `XdrUint64` encode through it, so the accepted range is their union; the exact signed bound for amounts is enforced in `Util.decimalStringToStroops`. `ArgumentError` is an `Error`, not an `Exception`, so an `on Exception catch` does not catch it.
- `Price.fromString` refuses a positive value whose fraction carries 308 to 322 leading zeros with the documented `Exception` ("Not a price an int32 fraction can carry") instead of leaking an `ArgumentError` from the fraction's reciprocal overflowing a double. A value with a non-zero whole part ahead of such a fraction now yields the whole part as the closest int32 fraction instead of throwing that `ArgumentError`.
- XDR definitions updated to stellar-xdr commit `c40231c`. The contract spec name limit is raised from 60 to 1024 bytes (the new `SC_SPEC_TYPE_NAME_LIMIT` constant in the XDR definitions) in `XdrSCSpecTypeUDT`, `XdrSCSpecUDTStructV0`, `XdrSCSpecUDTUnionV0`, `XdrSCSpecUDTEnumV0` and `XdrSCSpecUDTErrorEnumV0`, and `XdrSCSpecEventV0.name` is an XDR string under the same 1024-byte limit instead of an `SCSymbol`. All six `name` fields are `String` in Dart and their binary encoding is unchanged, so no API changes. The XDR-JSON readers and writers of the five UDT types accept names up to 1024 bytes where they previously refused more than 60, the event name is now capped at 1024 bytes, and the JSON keys and value shapes are unchanged.
- `XdrSCVal` gains `toNative()`, converting a smart contract value to native Dart values on a best-effort basis: `BigInt` for every 64-bit-and-wider integer, `Address` for address values, and `List`/`Map` for vecs and maps. A value with no faithful native representation, or a map with an unrepresentable or colliding key, converts to the `XdrSCVal` itself so a caller can detect the fallback with `is XdrSCVal`. The method is opt-in and never throws; no existing API changes behavior.
- Compatibility matrices are generated against Horizon v28.0.1 and Soroban RPC v28.0.1. Coverage is unchanged at 100%; neither release adds an endpoint or method the SDK does not cover.

## [3.6.0] - 25.Aug.2026.
- Migration guide for existing code: [documentation/migration/3.6.0.md](documentation/migration/3.6.0.md).
- Breaking change: strkey decoding and keypair construction reject a number of inputs they used to accept. Every case is listed below; code that decodes addresses coming from users or from the network is worth checking against it.
- `StrKey.decodeCheck`, and every `decode*` method built on it, measures the encoded string before decoding it and the decoded payload after the checksum, and throws a `FormatException` when either falls outside the widths its type admits. A strkey with a valid checksum but the wrong number of characters or bytes previously decoded cleanly and reached the caller. `documentation/sep/sep-23.md` lists the encoded length and payload width of every type, together with the framing rules below.
- An empty or one-character input to a `decode*` method throws `FormatException` instead of `RangeError`, because the length check runs ahead of the base32 step. Code catching `RangeError` around a decode call has to catch `FormatException`.
- `StrKey.decodeCheck` throws a `FormatException` for a `VersionByte` value it does not recognize, rather than decoding against it.
- `StrKey.decodeSignedPayload` and `StrKey.decodeXdrSignedPayload` enforce the SEP-23 framing of a `P...` address: a declared payload length of 1 to 64 bytes, a total width of exactly 32 + 4 + the payload padded to a multiple of four, and NUL padding.
- `StrKey.decodeClaimableBalanceId` rejects a `B...` id whose discriminant is not `CLAIMABLE_BALANCE_ID_TYPE_V0`. `StrKey.encodeClaimableBalanceId` rejects a 33-byte input whose first byte is not zero, and an input of any width other than 32, 33 or 36. A wrong-width input previously passed straight through. Both encode-side rejections raise a plain `Exception`, not a `FormatException`.
- `StrKey.encodeClaimableBalanceId` reads the 36-byte XDR encoding of a balance id, the shape Horizon reports as 72 hex characters, verifying its four-byte union discriminant and stripping it down to the strkey body. It previously ran that form through unchanged and emitted a 63-character string, which the decoder also read back; the same input now yields the 58-character strkey, and a stored 63-character string no longer decodes.
- `StrKey.encodeCheck` verifies that the payload is a width its version byte admits, so every encoder rejects a wrong-width payload with a plain `Exception`. A wrong-width payload previously encoded to a strkey the decoder in this release refuses.
- `StrKey.encodeCheck` also applies the structural checks `StrKey.decodeCheck` applies: the SEP-23 framing of a `P...` payload, and the `CLAIMABLE_BALANCE_ID_TYPE_V0` discriminant of a `B...` payload. Both raise a `FormatException`, unlike the width check beside them. Either input previously encoded to an address the decoder in this release refuses.
- `OperationsRequestBuilder.forClaimableBalance`, `TransactionsRequestBuilder.forClaimableBalance` and `ClaimableBalancesRequestBuilder.forBalanceId` accept every spelling of a balance id (`B...`, the bare hash, or the hash behind the one- or four-byte discriminant) and send the 72-character hex of its XDR encoding, the form Horizon accepts; an id matching no spelling throws `ArgumentError`, naming the reason, before any request. All three previously sent a `B...` id as a 66-character form Horizon rejects, and passed hex spellings through unvalidated. The conversion is available directly as the new `RequestBuilder.claimableBalanceIdHorizonHex(String)`.
- `XdrClaimableBalanceID.forId` rejects a discriminant other than V0 instead of rewriting it to V0, and reports a failed `B...` decode instead of swallowing it and reading the string as hex. A hex id of a width matching none of the accepted shapes is refused instead of being zero-padded or truncated to 32 bytes. This rejection reaches every API that reads an id through `forId`: `ClaimClaimableBalanceOperation`, `ClawbackClaimableBalanceOperation`, `RevokeSponsorshipOperation`, `XdrLedgerKey.forClaimableBalance`, `XdrSCAddress.forClaimableBalanceId`, `Address.forClaimableBalanceId` and `XdrSCVal.forClaimableBalanceAddress`.
- `XdrClaimableBalanceID` gains `paddedBalanceIdHex`, the id in the spelling Horizon reports: the four-byte discriminant ahead of the hash.
- `ClaimClaimableBalanceOperation.balanceId` and `ClawbackClaimableBalanceOperation.balanceId` report the 72-character form Horizon serves when the operation is read from XDR; both previously reported the bare 64-character hash. The spellings the two operations accept as input are unchanged.
- `SubmitTransactionResponse.getClaimableBalanceIdIdFromResult(position)` returns the balance id created by the operation at `position`. It previously answered position 0's id whenever both positions held a CreateClaimableBalance, and raised a `TypeError` when position 0 held another operation type. A fee-bumped transaction's inner operations are now read (previously a `TypeError`), and an out-of-range position answers null.
- `SubmitTransactionResponse.getOfferIdFromResult(position)` likewise reads a fee-bumped transaction's inner operations (previously a `TypeError`) and answers null for an out-of-range position or an operation result its position does not carry.
- `SubmitTransactionResponse.success` answers false for a result XDR it cannot read. It previously let the decode failure reach the caller, as a `FormatException` for malformed base64 or a `RangeError` for a body too short to hold a transaction result. A `RangeError` is an `Error`, not an `Exception`, so an `on Exception catch` around the call did not catch it. The getters that branch on `success` follow: `envelopeXdr`, `resultXdr`, `resultMetaXdr` and `feeMetaXdr` answer from `extras`, and `getOfferIdFromResult` and `getClaimableBalanceIdIdFromResult` answer null.
- `SignedPayloadSigner` rejects an empty payload. Its upper-bound message reads "must be at most 64"; the guard accepts 64 bytes, which the old "less than 64" wording contradicted.
- Breaking change: `SignedPayloadSigner.fromAccountId` throws `ArgumentError` for a muxed account id (`M...`). It previously read the muxed id as the ed25519 key it multiplexes, so the signer silently named a key the caller did not pass. `KeyPair.fromAccountId` is unchanged and still accepts both spellings. `ArgumentError` is an `Error`, not an `Exception`, so an `on Exception catch` around that call does not catch it.
- Breaking change: `KeyPair.fromPublicKey` and `KeyPair.fromSecretSeedList` throw `ArgumentError` for a key that is not 32 bytes. For `fromPublicKey` this replaces silent acceptance of a mis-sized key. For `fromSecretSeedList` it replaces an `Exception` raised by the crypto library ("SigningKey must be created from a 32 byte seed"). `ArgumentError` is an `Error`, not an `Exception`, so an `on Exception catch` around that call stops catching it.
- `XdrSCAddress.forLiquidityPoolId` and `XdrLedgerKey.forLiquidityPool` report why an `L...` id failed to decode. The exception type is unchanged; the message names the strkey failure instead of a hexadecimal parse error.
- `XdrSCAddress.forContractId`, `XdrSCAddress.forLiquidityPoolId` and `XdrLedgerKey.forLiquidityPool` refuse a hex id that does not render exactly 32 bytes, with a `FormatException` naming the id kind and the byte count given. A hex id of another width previously built an address or key over a hash of whatever width it spelled, so `'00ff'` produced a 2-byte hash where the protocol fixes 32. `XdrSCAddress.forContractId` also reads a 64-character hex contract id that begins with an uppercase `C` as hex: `'C'` is a hexadecimal digit, and the strkey branch is now gated on the exact strkey length, where such an id previously went into the strkey decoder and was refused. Lowercase hex was never affected.
- `LiquidityPoolDepositOperation` and `LiquidityPoolWithdrawOperation` refuse a `liquidityPoolId` that is neither an `L...` strkey nor the hex of a 32-byte hash, throwing `ArgumentError` and naming the reason. A hex id of another width was zero-padded or truncated to 32 bytes before, so the operation was built against a pool the caller never named.
- Breaking change: `Util.stringIdToXdrHash` is removed. A wrong-width input was padded or truncated to 32 bytes, so it answered for an id other than the one it was given. `Util.hexIdToXdrHash(String hexId, String idKind)` replaces it and rejects any width other than 32; `Util.liquidityPoolIdToXdrHash(String)` takes a pool id in either the `L...` or the hex spelling.
- `Address.fromXdr` reports a claimable balance address's id in the 72-character form Horizon serves, the four-byte discriminant ahead of the hash; it previously reported the 66-character form carrying a single discriminant byte. `XdrClaimableBalanceID.claimableBalanceIdString` still renders that 66-character form, and `Address` accepts every spelling `XdrClaimableBalanceID.forId` accepts.
- `XdrClaimableBalanceID.forId` names the case rule when it refuses a 58-character id that is not a strkey, so a lower-case `b...` id is refused with a message that says why.
- SEP-51 (XDR-JSON): a `B...` strkey carrying a non-zero discriminant is reported by the strkey codec and restated by the reader as `... holds a malformed strkey: "B..." (Decoded claimable balance id carries the discriminant N, which names no claimable balance id type)`. The exception type and the `XDR-JSON <type>` framing are unchanged.
- SEP-51 (XDR-JSON): a `P...` strkey with broken framing is likewise reported by the strkey codec and restated by the reader, so `XdrSignedPayload is 72 bytes, but a 32-byte payload occupies 68` now reads `XdrSignedPayload holds a malformed strkey: "P..." (Decoded signed payload is 72 bytes, but a 32-byte payload occupies 68)`. A `P...` declaring an empty payload is shorter than the encoded length its type admits, so it is now reported as `Encoded string must be 69 to 165 characters, got 63` rather than as an empty payload. The exception type and the `XDR-JSON <type>` framing are unchanged.
- `XdrJsonHelper.readStrKey` no longer converts an `ArgumentError` raised by the strkey codec it is given into an `XDR-JSON ...` failure; it propagates. Only a `FormatException` is restated under the XDR-JSON contract. Every codec the SDK itself passes reports through `FormatException`, so this is visible only to a caller supplying its own.
- `StrKey.isValidContractIdHex` delegates to `StrKey.isValidContractId`, so it now refuses the widths the decoder refuses. It carried no width check of its own, and returned true for a `C...` strkey of any length that passed the checksum. Its input has always been a `C...` strkey rather than hex, and its parameter is renamed from `contractIdHex` to `strKeyContractId` to say so. The parameter is positional, so existing calls compile unchanged.
- `StrKey` gains `signedPayloadLengthViolation(int)` and `signedPayloadFramingViolation(Uint8List)`, which describe how a signed payload breaks the rules above or return `null` when it does not. `StellarProtocolConstants` gains `SIGNED_PAYLOAD_MIN_LENGTH_BYTES`, `SIGNED_PAYLOAD_MIN_PADDED_LENGTH_BYTES`, `SIGNED_PAYLOAD_LENGTH_PREFIX_BYTES`, `CLAIMABLE_BALANCE_DISCRIMINANT_BYTES` and `XDR_UNION_DISCRIMINANT_BYTES`. `VersionByte`'s constructor parameter and `VersionByte.getValue()` are now declared `int` rather than `dynamic`.
- TxRep parsing holds a fixed-width opaque value to the width its type declares. `XdrHash.fromTxRep`, `XdrUint256.fromTxRep` and `XdrSignatureHint.fromTxRep` throw an `Exception` naming the key, the declared byte width and the width given. A line spelling too few or too many hex digits, `...v0: 00` for instance, previously decoded to a value of that literal width and encoded back to XDR of the wrong length. `XdrHash` carries every `Hash` field, so this covers a claimable balance id's `.v0` as well as transaction and wasm hashes.
- `SorobanServer.loadContractCodeForContractId` and `loadContractInfoForContractId` resolve a contract created from a CAP-85 external reference (Protocol 28): the instance names an owner contract and a tag, and the loader reads the wasm hash from the owner's persistent tag entry before loading the code. `SorobanClient.forClientOptions` inherits the resolution. A Stellar Asset Contract instance still yields null.
- The new `SorobanServer.getExternalRefWasmHash` resolves an external reference to its 32-byte wasm hash directly. It returns null when the owner is not a contract address, when no entry exists under the tag, or when the entry does not hold a 32-byte `SCV_BYTES` value; the owner contract is read, never invoked.
- Create-contract host functions carry the external reference executable arm through the new `CreateContractFromExternalRefHostFunction` and `CreateContractFromExternalRefWithConstructorHostFunction` classes and the `XdrHostFunction.forCreatingContractWithExternalRef` and `forCreatingContractV2WithExternalRef` factories. `HostFunction.fromXdr` previously threw `UnimplementedError` for either external-reference create form; parsing an invoke-host-function operation through `InvokeHostFunctionOperation.builder`, including normal envelope parsing, now produces the corresponding host-function class.
- The new `SorobanClient.deployFromExternalRef` deploys a contract instance from a CAP-85 external reference; the new `DeployFromExternalRefRequest` names the owner contract and the tag instead of a wasm hash. The reference is resolved before the transaction is built, so an unresolvable reference throws an `Exception` naming the owner and the tag rather than failing on-chain; one message covers every miss, because `getExternalRefWasmHash` reports each of them as null. The contract spec is loaded from the resolved wasm before submission and the returned client is ready to invoke, the same flow `deploy` uses. Nothing is installed as part of the deployment. The operation always carries the `CREATE_CONTRACT_V2` arm with the constructor arguments, an empty vector when none are given, as `deploy` does; the plain `CREATE_CONTRACT` form stays available through `CreateContractFromExternalRefHostFunction`.
- Breaking change: the CAP-85 executable tag is carried as raw bytes. `XdrContractExecutableExternalRef.tag` is `Uint8List` and `XdrSCVal.executableTag` is `Uint8List?`, and `XdrContractExecutableExternalRef`'s positional constructor takes the tag as `Uint8List`. The new getters `tagString` and `executableTagString` read those bytes as UTF-8 and throw a `FormatException` when they spell no text. An executable tag is an XDR `string`, which carries arbitrary bytes, so a tag whose bytes are not valid UTF-8 is legal on the ledger; such a tag previously failed the whole ledger-entry decode, and there was no way to build one. `XdrSCVal.forExecutableTag(String)` and `XdrContractExecutable.forExternalRef(XdrSCAddress, String)` keep their signatures and encode the text as UTF-8; `XdrSCVal.forExecutableTagBytes` and `XdrContractExecutable.forExternalRefBytes` take the bytes. The wire, SEP-0051 and TxRep renderings of a tag that spells text are unchanged byte for byte.
- `CreateContractFromExternalRefHostFunction.tag` and `CreateContractFromExternalRefWithConstructorHostFunction.tag` are `Uint8List` and both classes gain a `tagString` getter and a `forTagString` constructor that takes the tag as text. `XdrHostFunction.forCreatingContractWithExternalRef` and `forCreatingContractV2WithExternalRef` take the tag as `Uint8List`. `DeployFromExternalRefRequest.tag` is likewise `Uint8List`, with the same `tagString` getter and a `forTagString` constructor that takes the tag as text and encodes it as UTF-8 exactly once. A tag decoded from the ledger reaches `SorobanServer.getExternalRefWasmHash` and the resolution inside `SorobanClient.deployFromExternalRef` as bytes, so the entry it resolves is the entry the reference names; an error naming a tag renders its bytes escaped.
- `XdrDataOutputStream.writeString` no longer refuses a string longer than 65535 bytes. An XDR `string` declares its length in four bytes and the reader has never applied a limit, so a legal value that decoded could not be encoded again. `XdrDataOutputStream.writeStringBytes` and `XdrDataInputStream.readStringBytes` write and read an XDR `string` as raw bytes. `DataOutput.writeUTF` keeps its limit; its two-byte length prefix cannot declare more.
- The new `Address.deriveContractId` returns the contract id ("C...") a deployment by a given deployer with a given salt creates on a given network. The id derives from the deployer, the salt and the network only; the executable does not enter the derivation. A salt that is not exactly 32 bytes throws `ArgumentError`; `ArgumentError` is an `Error`, not an `Exception`, so an `on Exception catch` around the call does not catch it.
- `Util.decimalStringToStroops`, which builds the stroop amount for the operations that take one, trims the value and validates its shape: after at most one leading sign, digits, then optionally a decimal point and any further digits; anything else throws an `Exception` naming the value. Whitespace around the value was not removed, so some padded amounts built a different amount than the caller wrote instead of being refused.
- `Price.fromString` validates the price string the same way: after the trim, at most one leading sign, digits, then optionally a decimal point and any further digits; anything else throws an `Exception` naming the value. `BigInt.parse` reads more than a decimal price, so `"0x10"` became the price 16/1, and a fraction is read only from a value in exactly two parts, so `"1.2.3"` became 1/1 with the remaining digits dropped — valid prices built from malformed input, so the operation went out at a price the caller did not ask for.
- `Price.fromString` approximates a negative price carrying a fraction to the right value: `-1.5` became `-1/2`, and a negative price smaller than one came out positive. The expansion now starts from the floor of the value instead of the part truncated towards zero, and its numerators are bounded to int32 from below (the new `BitConstants.INT32_MIN_VALUE`) as well as above, so the corrected fractions cannot wrap on the wire.
- `Price.fromString` refuses a value no int32 fraction can carry, throwing an `Exception` naming the value. A value beyond the int32 boundaries left the expansion at the invalid fraction 1/0, and zero or a value too small for any int32 fraction left it at 0/1; both encoded and were refused by the network instead of locally. A literal price of `"0"` therefore now throws during transaction building: `ManageSellOfferOperation`, `ManageBuyOfferOperation`, `CreatePassiveSellOfferOperation` and `LiquidityPoolDepositOperation` read their price strings through `Price.fromString` in `toXdr()`. Offer deletion is unaffected, since it carries amount zero with a valid price.
- SEP-6 and SEP-24 fee requests send the amount as a plain decimal. `SEP24FeeRequest` and `FeeRequest` carry the amount as a double that reached the query string through `toString`, which spells values below 1e-6 exponentially: one stroop went out as `amount=1e-7`. Amounts of everyday size came out right. The new `SepRequestAmount.format` renders from the shortest decimal representation that reads back to the same double, rounded to at most seven decimal places without an exponent, with a fraction ending exactly halfway rounding away from zero; the public double type is unchanged.
- `CreateContractFromExternalRefHostFunction` and `CreateContractFromExternalRefWithConstructorHostFunction` throw `ArgumentError` for an `executableOwner` that is not a contract address, at construction and on the setter. Only a contract can hold the executable tag entry, so such an operation can never execute; it previously encoded and failed on-chain. A transaction envelope carrying one is likewise refused when its operations are parsed into these classes; the raw XDR layer still parses it. `ArgumentError` is an `Error`, not an `Exception`, so an `on Exception catch` around construction does not catch it.
- Breaking change: CAP-71 upgraded authorization is the default. `SimulateTransactionRequest.useUpgradedAuth` and `MethodOptions.useUpgradedAuth` default to true, and the `useUpgradedAuth` key is always sent in the simulate request with the current value, so an explicit false reaches the server as the legacy opt-out; the key was previously omitted when false. `SorobanCredentials.forAddress` and `SorobanCredentials.forAddressCredentials` build the `ADDRESS_V2` arm; the new `forAddressLegacy` and `forAddressCredentialsLegacy` factories build the legacy `ADDRESS` arm, which the `SorobanCredentials(addressCredentials: ...)` constructor also still builds. RPC servers without protocol 27 support silently ignore the flag and return legacy entries, which stay valid. Set the flag to false on a network below protocol 27, where `ADDRESS_V2` entries invalidate the transaction. Auth entries returned by simulation against a protocol 27+ server carry the `ADDRESS_V2` arm under the default flag, and `SorobanCredentials.addressCredentials` is null on them; read the inner credentials of any address arm through `SorobanCredentials.innerAddressCredentials`, which the signing APIs already use.
- Breaking change: OpenZeppelin smart-account delegated external-wallet auth entries carry `ADDRESS_V2` credentials, so the preimage the wallet signs is `ENVELOPE_TYPE_SOROBAN_AUTHORIZATION_WITH_ADDRESS` and binds the wallet address; they previously carried the legacy `ADDRESS` arm. Setting the new `OZSmartAccountConfig.useUpgradedAuthForWalletSigners` (true by default) to false builds that legacy arm instead, for wallet software that cannot sign the address-bound preimage type. `fundWallet`'s source-account conversion likewise builds `ADDRESS_V2` credentials, carrying the temporary account's own address rather than the placeholder the legacy preimage allowed, and `OZSmartAccountAuth.buildSourceAccountAuthPayloadHash` takes that address as its second argument, because the address a signature covers has to be the address the credentials carry; it also gains a trailing named `useUpgradedAuth` parameter (default true) selecting the arm the hash is built for.
- `OZSmartAccountConfig.useUpgradedAuth` (true by default) governs the credential arm of the kit's internal simulations and of the `fundWallet` source-account conversion. Setting it to false makes every simulation the kit runs request legacy `ADDRESS` entries and the conversion write legacy `ADDRESS` credentials signed over `ENVELOPE_TYPE_SOROBAN_AUTHORIZATION`, so the submitted authorization XDR stays within the pre-protocol-27 schema, for relayer services that cannot parse protocol 27 XDR. It is separate from `OZSmartAccountConfig.useUpgradedAuthForWalletSigners`, which governs only the entries a delegated external wallet signs. Both flags carry a setter on `OZSmartAccountConfigBuilder` and participate in `OZSmartAccountConfig.copyWith`, `==` and `hashCode`.
- Compatibility matrices are generated against Horizon v28.0.0 and Soroban RPC v28.0.0 (Protocol 28). Coverage is unchanged at 100%; neither release adds an endpoint or method the SDK does not cover.

## [3.5.0] - 11.Aug.2026.
- Add SEP-0051 (XDR-JSON) support. Every generated XDR type gains `toXdrJson()` and `toXdrJsonValue()` for writing and the statics `fromXdrJson(String)` and `fromXdrJsonValue(Object?)` for reading, so the whole XDR type system converts to the canonical JSON rendering and back. Output is compact and ordered by XDR field declaration, malformed input is reported as a `FormatException` naming the type and the offending key, and the four members are additions that remove nothing. Documented in `documentation/sep/sep-51.md`.
- Breaking change: `XdrAccountEntryV2.signerSponsoringIDs` is now `List<XdrAccountID?>` instead of `List<XdrAccountID>`. `SponsorshipDescriptor` is declared `AccountID*`, so every element of the array carries its own four-byte presence flag on the wire; the binary codec now writes and reads that flag, and an absent element keeps its position in the list rather than being dropped. Code reading the list has to accept `null` elements. In XDR-JSON an absent element renders as `null` inside `signer_sponsoring_i_ds`.
- XDR definitions updated to stellar-xdr commit `911c935`, adding the CAP-0085 external contract executable references (`XdrContractExecutableExternalRef`, the `CONTRACT_EXECUTABLE_EXTERNAL_REF` executable arm, the `SCV_EXECUTABLE_TAG` SCVal arm with `XdrSCVal.forExecutableTag` and `XdrContractExecutable.forExternalRef` factories) and the CAP-0083 `STELLAR_VALUE_EMPTY_TX_SET` consensus value arm (`XdrStellarValueProposedValue`). Smart-account ScMap key ordering compares `SCV_EXECUTABLE_TAG` values content-wise like strings and symbols.
- Soroban transaction submission: `AssembledTransaction.send()` and the smart account wallet deployment now poll `PENDING` and `DUPLICATE` submissions to their true outcome and fail fast on any other status, with the error result XDR and diagnostic events in the failure message. A `DUPLICATE` answer names a transaction already in the network's queue (for example a byte-identical deploy retry still in flight), so polling reports its actual result; a `TRY_AGAIN_LATER` submission was never queued, so the previous poll on its hash could only end in a misleading timeout.
- `SorobanClient.deploy()` loads the returned client's contract spec from the wasm code entry before submitting the deployment, so a successful deployment no longer surfaces as a load failure when the RPC's ledger-entry ingestion runs behind transaction status. Loading by contract id remains the fallback for code without a parseable spec.
- Soroban transactions set no lower time bound. The previous lower bound, backdated 10 seconds from the client clock, is rejected with `tx_too_early` by a submission node whose clock or ledger state lags the client by more than the buffer. `NetworkConstants.TRANSACTION_TIME_BUFFER_SECONDS` is now unused and deprecated.
- `SorobanClient.forClientOptions` now honors `ClientOptions.enableServerLogging` when it constructs its own `SorobanServer` from `rpcUrl`; an injected server is used as configured.
- Integration tests: account funding polls until every endpoint a test reads from (Soroban RPC and/or Horizon) serves the account in three consecutive rounds, replacing the single-lookup wait that raced load-balanced testnet replicas.

## [3.4.0] - 20.Jul.2026.
- OpenZeppelin smart accounts: policies can now be installed on the default context rule at wallet creation, through `OZSmartAccountConfig.defaultPolicies` and a new per-call `policies` parameter on `createWallet` and `deployPendingCredential`, where the per-call value overrides the config default. It takes the same typed `Map<String, OZPolicyInstallParams>` that `addContextRule` uses, and is validated and encoded before the passkey ceremony starts, so an invalid configuration fails without creating an orphaned credential. Constructor arguments are not part of the contract-address preimage, so the derived wallet address is unchanged by the policies. Note that constructor policies land on the default rule, and a spending-limit policy, which the contract installs only on call-contract rules, therefore cannot be installed at deploy time.
- OpenZeppelin smart accounts: fix map-key ordering. Map keys in auth payloads and policy install parameters are now sorted in the Soroban host's content-wise key order. The previous length-major sort over XDR-encoded bytes produced orderings the host rejects, which failed authentication, rule creation, and policy installation for affected key sets. `OZPolicyManager.sortMapByKeyXdr` returns entries in the corrected order, so consumer-built install-param maps sorted with it pick it up automatically.
- OpenZeppelin smart accounts: indexer requests no longer send client-identification headers (the relayer still sends them). Custom headers force a CORS preflight in browsers, and indexer providers only allowlist standard headers, which blocked every indexer request from the web target.
- OpenZeppelin smart accounts: context-rule names (20 UTF-8 bytes) and external-signer key data (256 bytes) are now validated client-side before submission, and the per-rule policy limit (5) is enforced for constructor policies as well, so violations fail fast instead of on-chain. `addContextRule`'s policy validation now shares the constructor-policy path's error surface: the over-limit message text changed, and the invalid-address error reports field `policyAddress` instead of `contractAddress`.
- OpenZeppelin smart accounts: `OZContractErrorCodes` now decodes all five error enums of the OpenZeppelin smart-account contracts (account, WebAuthn verification, simple threshold, weighted threshold, spending limit), and exposes named constants for the smart-account contract's own 16 codes. `decode` resolves a raw code, and `decodeFromMessage` the first known code inside a failure message, to an `OZContractError` carrying the defining contract name and variant name.
- OpenZeppelin smart accounts: the default indexer endpoints for testnet and mainnet now point at the Mercury smart-account indexer, previously the SDF ecosystem workers endpoints. Consumers that set a custom indexer URL are unaffected.
- Soroban: `SorobanServer` accepts a preconfigured Dio instance through the new `httpClient` constructor parameter, matching the Horizon `StellarSDK` pattern, for proxies, interceptors, timeouts and certificate pinning. A preconfigured `SorobanServer` can also be supplied to `OZSmartAccountConfig` and to SEP-45 `WebAuthForContracts`. The `@visibleForTesting` `SorobanServer.withDio` constructor is removed, superseded by it, and `SorobanServer.httpOverrides` now configures the Dio instance in use instead of replacing it.
- Soroban: `SimulateTransactionResponse.diagnosticEvents` decodes the base64 `events` of simulateTransaction into `XdrDiagnosticEvent`, aligning it with `SendTransactionResponse`.
- Invalid `B...` and `L...` strkey ids passed to request-builder methods or to the liquidity pool deposit and withdraw operations now throw `ArgumentError` instead of being silently sent to Horizon. `LiquidityPoolTradesRequestBuilder.forPoolId` builds the URL from the decoded hex id rather than the raw strkey.
- `ContractSpec` integer conversion rejects non-integral and non-finite doubles instead of silently truncating them.
- `TimeBounds` accepts `minTime == maxTime` and `LedgerBounds` accepts `minLedger == maxLedger`, a valid single-point window, and the inverted error messages are corrected. This also fixes `TimeBounds.fromXdr` throwing on valid on-chain transactions with a single-point window.
- `setSourceAccount` with an invalid account id now throws in `SetOptionsOperationBuilder`, `SetTrustLineFlagsOperationBuilder` and `RevokeSponsorshipOperationBuilder`, matching the other 23 builders. Previously these three silently dropped the source account.
- Internal deduplication with additive public API and no removals: the Horizon request builders share the new `RequestBuilder.requestExecute` and `streamEvents`, the 26 operation builders share a new `OperationBuilder` base class, and `soroban_server.dart` is split into cohesive request and response files with the 12 RPC method bodies sharing a helper. All existing import paths and response types are unchanged. The dead SSE encoder is removed, and with it the `archive` dependency.
- Update XDR definitions to upstream `df0c200`: declaration reordering in `Stellar-contract.x`, with the regenerated Dart XDR types identical.
- Consume the XDR generator from the Soneso xdrgen fork so concurrent-ruby resolves to 1.3.7. The upstream gemspec caps it at 1.3.4, which is affected by GHSA-h8w8-99g7-qmvj, GHSA-wv3x-4vxv-whpp and GHSA-6wx8-w4f5-wwcr. Build tooling only, generated output is unchanged.
- Compatibility matrices: repair and complete the Soroban RPC matrix's response field coverage.

## [3.3.0] - 13.Jul.2026.
- Soroban: add the optional `useUpgradedAuth` flag to transaction simulation, on `SimulateTransactionRequest` and on the contract-client path via `MethodOptions`. When set, recording-mode simulation on a supporting RPC (stellar-rpc v27.1.0+) returns `ADDRESS_V2` credential entries (Protocol 27, CAP-71) instead of legacy `ADDRESS` entries. The key is omitted from the JSON-RPC params when `false` (the default); servers without support silently ignore it — detect support by inspecting the credential arm of the returned entries.
- Soroban: `GetHealthResponse` gains `latestLedgerCloseTime` and `oldestLedgerCloseTime`, the unix timestamps (seconds, as strings) at which the latest and oldest ledgers closed, returned by stellar-rpc v27.1.0+. On older servers the fields are `null`.
- SEP-10: `validateChallenge` now verifies the first operation's data value as required by the spec: it must be present, 64 bytes long, and base64-decode to a 48-byte nonce. A missing value on the first operation or on a `web_auth_domain` operation now fails with a `ChallengeValidationError` or `ChallengeValidationErrorInvalidWebAuthDomain` respectively, instead of an unhandled `TypeError`.
- Fix `FeeBumpTransactionBuilder.setBaseFee` for Soroban transactions: the inner transaction's resource fee is now excluded from the per-operation fee rate check and added once to the total fee (`baseFee * (operations + 1) + resourceFee`). Previously the base fee had to cover the entire resource fee and the resource fee was effectively doubled. The minimum base fee for inner fees not divisible by the operation count is now rounded up instead of to the nearest integer, equivalent to the JS SDK's exact comparison and matching the Python SDK.
- Fix automatic state restore in `AssembledTransaction.simulate` (`restore: true`): a successful restore no longer throws "Automatic restore failed". The transaction is now rebuilt with the bumped sequence number and actually re-simulated, keeping its original operation (relevant for `buildWithOp`) and configured fee. The restore transaction's own simulation is now awaited before signing and sending.
- Add an optional `server` parameter to `ClientOptions`, `InstallRequest` and `DeployRequest` to supply a preconfigured `SorobanServer` instead of constructing one from `rpcUrl`. This allows reusing a single RPC connection across operations and injecting custom HTTP client configurations.
- Fix XDR decoding of `unsigned int` (uint32) values: values of 2^31 or greater decoded as negative numbers. Decoding now uses an unsigned 32-bit read, correct across native and web (dart2js) platforms.
- Regenerate the contract-bindings test fixtures (hello, auth, token, atomic swap) with the updated community bindings generator: convenience methods now forward their options into MethodOptions and 64-bit types map to BigInt. The convenience methods no longer accept signer or submitTimeout parameters, and restore defaults to false.
- Add a full-surface fixture (BindingsSpecTestContract) and a gated testnet integration test covering u64, i64, i32, u128, i128, u256, i256, timepoint, duration, bytes, string, map, vec, tuple, option, struct, union (including a payload arm and the RoyalCard integer-discriminant enum), and address round-trips.
- Add an option-shapes fixture (OptionShapesContract) and a gated testnet integration test covering Option nested as a tuple element, a struct field, map values, and a union payload, plus the Dart-keyword-escaped `default` method.
- Give the atomic swap integration tests the same two-minute timeout as their contract-binding variant.
- Compatibility matrices: refresh the Soroban RPC baseline to v27.1.1.

## [3.2.1] - 28.Jun.2026.
- OpenZeppelin smart accounts: add headless `connectToContract` to connect by contract address alone, with no passkey credential. Adds `OZConnectToContractResult`, the `OZSmartAccountEventHeadlessConnected` event, and `isHeadless` on `OZSmartAccountKit` and `OZConnectedState`.
- OpenZeppelin smart accounts: `OZConnectedState.credentialId` is now nullable (`String?`); `null` indicates a headless connection. Minor breaking change for code that reads it as a non-null `String`.
- OpenZeppelin smart accounts: poll the Soroban RPC for account and contract visibility during wallet creation and connection, instead of a fixed delay, for more reliable setup.
- SEP-10: reject challenge transactions with no time bounds or an infinite maximum time, as required by the spec.

## [3.2.0] - 19.Jun.2026.
- Add Protocol 27 (CAP-71) Soroban authorization support: the ADDRESS_V2 and ADDRESS_WITH_DELEGATES credential arms with delegated account authorization
- Update compatibility matrices to Horizon v27.0.0 and Soroban RPC v27.0.0 (coverage unchanged at 100%)

## [3.1.0] - 10.Jun.2026.
- Add OpenZeppelin smart account support
- Package the SDK as a Flutter plugin with native iOS code, distributed for both CocoaPods and Swift Package Manager; minimum iOS deployment target 15.0 (passkey features require iOS 16 at runtime)
- Declare web as a supported plugin platform
- Add Util.constantTimeEquals, Util.bigIntToI128ScVal, Util.decimalStringToStroops, and Util.stroopsToDecimalString
- toXdrInt64Amount and fromXdrInt64Amount now also handle negative amounts; both are deprecated in favor of the new decimal/stroops helpers
- Add SorobanServer.close for resource cleanup
- Deprecate the pre-OZ PasskeyUtils and AuthenticatorAttestationResponse in favor of the smart account API

## [3.0.5] - 28.Mar.2026.
- Rewrite SEP-0011 TxRep to use generated XDR-based toTxRep/fromTxRep methods
- Improve TxRep input validation and test coverage
- Fix TxRep bool interpolation bug
- Restrict TxRep generation to transaction-reachable types
- Update XDR definitions to upstream stellar-xdr cff714a (Protocol 26)
- Update XDR definitions to upstream stellar-xdr 61657d9
- Fix xdr-update Makefile target to re-download .x files when XDR_COMMIT changes
- Fix CI issue template to reference the correct update procedure
- Update Horizon compatibility matrix for Horizon v25.1.0
- Update RPC compatibility matrix for RPC v25.1.1
- Add workflow to auto-detect upstream XDR definition changes
- Add Claude Code automated PR review workflow
- Pin all GitHub Actions to commit SHAs to prevent tag reassignment attacks
- Add least-privilege permissions to all workflows
- Add Dependabot config for monthly GitHub Actions update checks
- Skip web-incompatible mock server test on Chrome platform

## [3.0.4] - 10.Mar.2026.
- Fix published package referencing test/wasm/ asset directory that was excluded via .pubignore

## [3.0.3] - 10.Mar.2026.
- Auto-generate XDR types from canonical Stellar `.x` definition files using a Ruby-based code generator
- New comprehensive documentation with tested code examples covering the full SDK surface
- Add agent skill for AI coding agents (agentskills.io)
- Add SBOM submission workflow for PG Atlas
- See [PR #131](https://github.com/Soneso/stellar_flutter_sdk/pull/131) for breaking changes and migration details

## [3.0.2] - 21.Feb.2026.
- Fix SEP-08 constructor network resolution and fromDomain parameter forwarding
- Fix SEP-10 fromDomain not forwarding httpRequestHeaders; add clientDomain validation
- Fix SEP-09 date fields serialized as full ISO 8601 instead of date-only format
- Fix SEP-24 moreInfoUrl not nullable
- Fix SEP-30 identity role not nullable
- Fix Soroban needsNonInvokerSigningBy for non-invoke operations
- Remove DeploySACWithSourceAccountHostFunction (invalid XDR combination)
- Fix AccountResponse swapped num_sponsoring/num_sponsored, contract_spec type inference, TxRep memo.retHash, offer ID precision loss on web, removeTailZero for "0" on web
- Fix XDR enum operator==/hashCode for web compatibility
- Fix KYC GET request builders not passing custom headers
- Fix incorrect API references and test paths in documentation
- Update RPC compatibility matrix for RPC v25.0.1

## [3.0.1] - 03.Feb.2026.
- SEP-53: message signing and verification support

## [3.0.0] - 14.Jan.2026.

### Added
- Full Flutter web platform support

### Breaking Changes
- 64-bit integer types migrated from `int` to `BigInt` for web compatibility
- See [v3_migration_guide.md](v3_migration_guide.md) for detailed migration instructions

### Fixed
- Web: All 64-bit values now encode/decode correctly
- Web: Soroban I128/U128/I256/U256 work for all values including negatives
- Web: No more silent data corruption for large values exceeding 2^53

## [2.2.2] - 07.Jan.2026.
- RPC: add RPC v25.0.0 response fields to getLatestLedger: closeTime, headerXdr, metadataXdr

## [2.2.1] - 18.Dec.2025.
- SEP-45: add client-side web authentication for contract accounts (C... addresses)

## [2.2.0] - 21.Nov.2025.
- Update Dart SDK requirement from >=3.0.0 to >=3.8.0 (requires Flutter 3.32+)
- Update toml dependency to ^0.17.0 to resolve petitparser version conflicts with melos >=7.2.0
- Update compatibility matrices for version 2.2.0

## [2.1.8] - 16.Nov.2025.
- Replace magic numbers with named constants for improved code maintainability
- Update Dart SDK constraint from >=2.17.0 to >=3.0.0
- Add documentation for 510 classes (100% coverage)
- Add documentation for constructors, methods, and properties (95%+ coverage)
- Add 100+ code examples across SDK features
- Fix signed payload strkey validation (minimum length corrected from 56 to 69 characters)
- Fix SEP-7 URI message parameter mapping (message was incorrectly assigned to publicKey parameter)
- Fix SEP-6 transaction query language parameter (lang was incorrectly using kind value)
- Fix TrustLine effect field name typo in authorizedToMaintainLiabilities
- Fix Address utility claimable balance type handling (was returning forContractId instead of forClaimableBalanceId)
- Fix Soroban address XDR muxed account serialization (was using accountId instead of muxedAccountId)

## [2.1.7] - 16.Oct.2025.
- SEP-01: add `WEB_AUTH_FOR_CONTRACTS_ENDPOINT` and `WEB_AUTH_CONTRACT_ID` fields.
- SEP-47: expose the supported SEPs of soroban contracts (parsed from the meta entries)
- SEP-48: extend the soroban contract parser and related classes for full SEP-48 support (including events)

## [2.1.6] - 09.Oct.2025.
- Horizon: add support for health check endpoint
- Horizon: add support for the /accounts/{account_id}/data/{key} endpoint
- Horizon: add account query parameter for the liquidity_pools endpoint that lists all available liquidity pools.
- RPC: add support for getLedgers endpoint

## [2.1.5] - 29.Sep.2025.
- Soroban: add endLedger param to getEvents RPC method

## [2.1.4] - 12.Sep.2025.
- SEP-6: fix fee details parsing in history transactions

## [2.1.3] - 30.Aug.2025.
- Official support for contract bindings
- Update dependencies

## [2.1.2] - 11.Aug.2025.
- BigInt support in ContractSpec
- Eix StrKey encoding for claimable balances
- Extend InvokeHostFunction to accept any kind of address
- Prepare for contract bindings

## [2.1.1] - 04.Aug.2025.
- add ContractSpec class for easy preparation of XdrSCVal args for invoking contract functions
- update and improve soroban doc

## [2.1.0] - 19.Jul.2025.
- protocol 23 support

## [2.0.1-beta] - 07.Jul.2025.
- first release candidate for protocol 23 support

## [2.0.0] - 15.May.2025.
- improve soroban usability by adding SorobanClient and AssembledTransaction

## [1.9.4] - 08.May.2025.
- update eventsource implementation for newer Dart/Flutter environments

## [1.9.3] - 04.Mar.2025.
- extend SEP-09 support by adding multiple new kyc fields
- link passkey kit for working with soroban smart wallets

## [1.9.2] - 04.Dec.2024.
- support for the SEP-12 endpoints get and post customer files
- experimental soroban passkey support 

## [1.9.1] - 25.Nov.2024.
- include the changes from 1.9.1-beta
- fix contractID setter in XdrHashIDPreimage

## [1.9.1-beta] - 31.Oct.2024.
- Improved Protocol 22 support backwards compatibility:
- revert createdAt to int in soroban TransactionInfo (getTransactions)
- make pagingToken in soroban EventInfo not nullable so it can still be used.
- Improve ErrorResponse object to contain the http response

## [1.9.0-beta] - 24.Oct.2024.
- Protocol 22 support

## [1.8.9] - 21.Oct.2024.
- allow null values in account response for lastModifiedTime

## [1.8.8] - 05.Oct.2024.
- Improve and extend SEP-07 (UriScheme) support
- Updated toml to ^0.16.0
- Forwarded http client to EventSource
- minor fixes

## [1.8.7] - 05.Sep.2024.
- Add Soroban Contract Parser
- contract spec xdr fixes

## [1.8.6] - 19.Aug.2024.
- SEP-06: allow extra fields in deposit and withdraw request
- SEP-06: add userActionRequired by field in transaction response
- SEP-12: null safety improvements
- SEP-24: add userActionRequired by field in transaction response

## [1.8.5] - 09.Aug.2024.
- Update for Horizon API historical data changes

## [1.8.4] - 25.Jul.2024.
- add: submit async transactions (Horizon v2.31.0)
- soroban: add getTransactions, getFeeStats, getVersionInfo (RPC v21.4.0)
- sep12: add transaction_id to get and put customer
- sep: allow custom request headers
- improve submit tx timeout response handling

## [1.8.3] - 16.Jul.2024.
- improve request headers handling
- change sequence number from int to BigInt (web issue)

## [1.8.2] - 1.Jul.2024.
- null safety improvements
- add support for large amounts on web

## [1.8.1] - 6.Jun.2024.
- soroban improvements
- add soroban support to txRep (sep-11)

## [1.8.0] - 13.May.2024.
- add protocol 21 support

## [1.7.8] - 29.Apr.2024.
- update Soroban RPC args for sendTransaction and getTransaction
- add optional httpClient Parameter for StellarSDK 

## [1.7.7] - 24.Apr.2024.
- add SEP-08 support
- improve SEP-06 support

## [1.7.6] - 08.Apr.2024.
- update SEP-01 currency fields: add contract field
- improve streams in the request builders
- update the request builder to maintain the original path and query

## [1.7.5] - 23.Feb.2024.
- update SEP-12 financial account fields
- update SEP-06 to reflect current SEP doc version

## [1.7.4] - 01.Feb.2024.
- add SEP-38 support

## [1.7.3] - 18.Jan.2024.
- update and extend SEP-09 KYC fields

## [1.7.2] - 18.Jan.2024.
- extend soroban send transaction response
- improve SEP-006 support

## [1.7.1] - 18.Dec.2023.
- update for new soroban version 20.0.2

## [1.7.0] - 23.Nov.2023.
- improve status code 429 handling
- fix soroban simulate tx response parsing
- fix a soroban test case

## [1.6.9] - 30.Oct.2023.
- improve sep-24 support

## [1.6.8] - 26.Oct.2023.
- add sep-30 support
- rename expirationLedgerSeq from rpc response

## [1.6.7] - 26.Oct.2023.
- add sep-30 support
- rename expirationLedgerSeq from rpc response

## [1.6.6] - 24.Oct.2023.
- update stable version of p20

## [1.6.5] - 03.Oct.2023.
- update horizon responses for p20
- remove soroban experimental flag

## [1.6.4] - 18.Sep.2023.
- multisigning for soroban prev 11.

## [1.6.3] - 17.Sep.2023.
- support for soroban prev 11

## [1.6.2] - 24.Aug.2023.
- anchor handling improvements
- preparations for web support
- 
## [1.6.1] - 27.Jul.2023.
- xdr fixes: XdrSCNoceKey, data_io
- soroban contract source code loading
- 18 words mnemonic added

## [1.6.0] - 19.Jul.2023.
- add soroban prev. 10 support

## [1.5.8] - 11.Jul.2023.
- add SEP-24 support
- 
## [1.5.7] - 10.Jul.2023.
- make streaming indefinite
- fix names in XdrSCSpec classes
- 
## [1.5.6] - 22.Jun.2023.
- fix soroban events request
- extend soroban server (latest ledger, nonce for address)
- SEP 0006 improvements
- extend test cases

## [1.5.5] - 31.Mai.2023.
- add support for soroban prev 9
- improve soroban tests & docs
- add contract_id - strkey encoding
- add httpOverrides
- add SEP 0006 improvements

## [1.5.4] - 03.Mai.2023.
- update txrep for soroban prev 8

## [1.5.3] - 08.Apr.2023.
- add support for soroban prev 8
- improve soroban tests & docs
- add missing proof_of_liveness kyc field

## [1.5.2] - 03.Mar.2023.
- add support for soroban prev 7
- add support for soroban auth next
- extend txrep for soroban

## [1.5.1] - 30.Jan.2023.
- improve submit transaction response
- add fee meta xdr
- improve tx result xdr
- improve and bugfix tx result meta

## [1.5.0] - 22.Jan.2023.
- add soroban support

## [1.4.1] - 20.Dec.2022.
- add client domain signing delegate to webauth (sep-0010)
- extend and improve webauth test
- extend an improve webauth documentation
- 
## [1.4.0] - 11.Dec.2022.
- improve null safety 
- update api doc
- performance, test and docs improvements
- 
## [1.3.7] - 01.Oct.2022.
- update dependency packages to newest versions
- update sdk to work with the newest packages
- fix example app build

## [1.3.6] - 30.Sep.2022.
- update sep-005 - add support for malay language
- update sep-001 - add new fields

## [1.3.5] - 02.Aug.2022.
- extend txrep to support protocol 19

## [1.3.4] - 28.July.2022.
- add SEP-0007 implementation

## [1.3.3] - 09.Mai.2022.
- protocol 19 support

## [1.3.2] - 26.Apr.2022.
- bugfix stack overflow error

## [1.3.1] - 06.Apr.2022.
- extend example app - add Stellar Quest Series 1 & 2
- bugfixes xdr transaction result parsing

## [1.3.0] - 03.Feb.2022.
- update end extend sep-011 support
- bugfixes in xdr parsing

## [1.2.9] - 25.Jan.2022.
- Muxed accounts are now supported by default
- fix sep-0012 headers
- improve documentation

## [1.2.8] - 11.Jan.2022.
- fix sep-10 transaction post
- fix revoke sponsorship operation
- improve documentation

## [1.2.7] - 27.Nov.2021.
- fix sep-10 transaction post

## [1.2.6] - 27.Nov.2021.
- fix sep-10 timebounds validation

## [1.2.5] - 25.Nov.2021.
- fix xdr parsing - claim predicate error

## [1.2.4] - 07.Nov.2021.
- P18: Fix for Unknown Enum Value in XdrClaimAtomType
- P18: Improve AMM Test Cases

## [1.2.3] - 27.Sep.2021.
- muxed accounts and memo support for SEP-10
- grace period for timebounds validation in SEP-10

## [1.2.2] - 26.Sep.2021.
- protocol 18 support

## [1.2.1] - 01.Sep.2021.
- null-safety support

## [1.2.0] - 22.Aug.2021.
- update http package version
- update eventsource package version

## [1.1.9] - 27.July.2021.
- extend sep-0010 support: add client attribution support 
- extend sep-0010 support: accept multiple signers

## [1.1.8] - 23.July.2021.
- add sep-0006 support 
- add sep-0009 support
- add sep-0012 support

## [1.1.7] - 29.Jun.2021.
- update support for horizon > 2.5.1 (representation of "..._muxed_id" field values changed to string)

## [1.1.6] - 06.Jun.2021.
- extend asset response for horizon 2.2.0
- add new endpont to fetch operations for claimable balances
- add new endpont to fetch transactions for claimable balances
- add 3 missing operations responses 
- add access to _muxed and _muxed_id optional fields from horizon 2.4.0

## [1.1.5] - 05.May.2021.
- Add OPT-IN support for SEP0023 (Muxed Accounts M-strkeys)
- look-a-like G and M addresses
- add docs

## [1.1.4] - 01.May.2021.
- Add OPT-IN support for SEP0023 (Muxed Accounts M-strkeys)
- look-a-like G and M addresses

## [1.1.3] - 01.May.2021.
- add protocol 17 support
- bugfix claim claimable balance

## [1.1.2] - 03.Mar.2021.
- add support for sep-0010
- bugfixes & improvements

## [1.1.1] - 03.Mar.2021.
- add support for sep-0010

## [1.1.0] - 09.Oct.2020.
- add protocol 14 support

## [1.0.7] - 23.Aug.2020.
- make sep-0005 functions async
- minor improvements

## [1.0.6] - 06.Aug.2020.
- add fee bump support for TxRep
- add muxed accounts support for TxRep
- TxRep bugfixes and more tests

## [1.0.5] - 31.Jul.2020.
- add SEP-0011 implementation (txrep)
- add SEP-0011 examples and test

## [1.0.4] - 28.Jul.2020.
- refactor transaction, move network passphrase to signing
- improve examples
- add SEP-0011 MVP (experimental)

## [1.0.3] - 16.Jul.2020.
- SEP-0005 implementation:
- Key Derivation Methods for Stellar Keys
- Update documentation
- Add tests and examples

## [1.0.2] - 14.Jul.2020.
- SEP-0002 implementation - Federation
- update documentation
- add tests and examples

## [1.0.1] - 12.Jul.2020.
- SEP-0001 implementation
- loading and parsing stellar.toml data
- update documentation
- improve tests and examples

## [1.0.0] - 06.Jul.2020.
- update documentation
- improve tests and examples
- add tx_set_operation_count to ledger response
- finish beta testing phase

## [0.8.6] - 04.Jul.2020.
- improve path finding
- improve trades query
- fix and improve order book query
- change offer ids from int to String
- imporve tests and examples

## [0.8.5] - 02.Jul.2020.
- Handle muxed accounts on fee bump transactions (feeSource)
- Handle muxed accounts as transaction source
- Add fee bump example
- Add muxed account example

## [0.8.4] - 02.Jul.2020.
- Add support for muxed accounts
- Use XdrMuxedAccount in all supported operations

## [0.8.3] - 01.Jul.2020.
- Add fee stats implementation
- Add max operation fee
- Fix fee bump transaction

## [0.8.2] - 28.Jun.2020.
- Add query tests for accounts, efffects, ledgers.
- Fix ledger response parsing.
- Extend EffectsRequestBuilder for order, limit, cursor.
- remove many warnings/hints

## [0.8.1] - 27.Jun.2020.
- Add examples, app and more documentation.
- Restructuring of the project.
- Improve tests.

## [0.8.0] - 26.Jun.2020.
- Extend documentation and tests, extend orders result.

## [0.7.9] - 25.Jun.2020.
- Added examples, documentation, tests and bugfixes.

## [0.7.8] - 24.Jun.2020.
- Added tests and bugfixes.

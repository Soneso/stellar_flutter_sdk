# Smart accounts: trust and deployment

This guide is for developers who ship a smart-account app to production. Read the [SDK guide](README.md) first; the [concepts guide](onboarding.md) defines the terms used here.

Before the first release, decide:

- The relying party ID of your passkeys. It cannot change later; see the page of each platform ([Android](webauthn-android.md), [iOS](webauthn-ios.md), [web](webauthn-web.md)).
- How transactions reach mainnet: through a relayer, or paid by a deployer account of your own. See [Submit transactions on mainnet](#submit-transactions-on-mainnet).
- The deployer: the shared default, a [deployer of your own](#own-deployer), or one whose key [stays on your backend](#keep-the-deployer-key-on-your-backend).
- The account builds your app accepts. See [Accepted account builds](#accepted-account-builds).
- A storage that only your app can write. See [Storage holds the approvals](#storage-holds-the-approvals).

After the release, every change of the account build, the deployer, or the policies keeps the earlier value accepted. See [Deployers, verifier, and policy sets](#deployers-verifier-and-policy-sets).

## What a connect checks

A smart account is a contract at an address. Before the kit connects to a wallet, it makes sure that the contract belongs to the user's passkey and runs code your app knows. A connect with a passkey checks four things:

1. **Code**: the contract runs a build listed in `acceptedWasmHashes`. See [Accepted account builds](#accepted-account-builds).
2. **Creation**: the transaction that created the wallet fits your configuration. It created the wallet from a build in `acceptedBirthWasmHashes`, through the configured deployer or one in `acceptedDeployers`, with the salt of this passkey's credential ID. Its constructor installed exactly one signer, this passkey with the configured `webauthnVerifierAddress`, and the policies of `defaultPolicies` or of an entry in `acceptedPolicySets`.
3. **Rule**: the passkey is still a signer of its context rule. For the passkey that created the wallet, this is rule 0, so keep that passkey on rule 0.
4. **Passkey**: the passkey signs a fresh challenge, and the verifier contract accepts the signature.

### Device approval

The creation check needs the transaction that created the wallet. Once a connect has checked it, the kit records in the passkey's stored credential that this device approved the wallet. Later connects on this device skip the creation check. They check that the build stored with the approval is still in `acceptedBirthWasmHashes`, else they throw 2006 (`birthBuildNotAccepted`). A connect that names the credential ID of an approved passkey also skips the passkey prompt, unless it sets `fresh: true`.

How a connect treats a passkey depends on where the wallet and the passkey come from:

| Situation | What happens |
|---|---|
| The wallet was created on this device. | `createWallet` stores the approval when the network confirms the creation. |
| The passkey that created the wallet is used on another device, for example synced through iCloud Keychain or Google Password Manager. | The first connect on that device checks the creation, then stores the approval. |
| The passkey was added on this device with `addNewPasskeySigner`. | The stored credential marks it as added by this device. It connects without the creation check. |
| The passkey was added to the wallet on another device. | `connectWallet` refuses it, because the wallet's address does not derive from this passkey: with the wallet's contract ID, it throws `SmartAccountWalletProvenanceUnverified` (2006, `notDerivedAddress`); without it, the connect searches only the addresses derived from this passkey and never reaches this wallet. Connect with an approved passkey first, then call [`confirmPasskeySigner`](api-reference.md#confirmpasskeysigner) for the added passkey. From then on it connects. |
| Neither the passkey that created the wallet nor an approved passkey is available, for example after the only passkey was lost. | Only [`connectToContract`](#connect-without-a-passkey) reaches the wallet. |

The kit finds the creation transaction by the hash this device stored when it created the wallet, else through the indexer. Testnet and mainnet have a default indexer; set `indexerUrl` for another network or service. Without an indexer and a stored hash, the connect throws `SmartAccountWalletProvenanceUnverified` (2006, `creationHashUnknown`).

The kit reads the creation transaction from the RPC, which keeps a short history, and then from the Horizon server of `horizonUrl`. The default is SDF's Horizon on testnet and mainnet, which keeps about one year of history. For older wallets, set `horizonUrl` to `OZHorizonUrlCustom(url)` with a full-history Horizon server. When neither server holds the transaction, the connect throws 2006 with `creationHistoryUnavailable`.

### Storage holds the approvals

The approvals live in the credential records of the `OZStorageAdapter`. A record that says "approved" lets a connect skip the creation check, so only your app may be able to write the storage. A custom adapter must store and return every field of `OZStoredCredential` unchanged.

Losing the storage does not lose the wallet. The next connect with the passkey that created the wallet checks the creation again. A passkey added later needs `confirmPasskeySigner` again.

### Connect errors

| Error | Code | Meaning | What to do |
|---|---|---|---|
| `SmartAccountWalletNotFound` | 2003 | No wallet is on chain at the passkey's derived addresses, the named `contractId`, or the address of its stored credential. | Offer to create a wallet. For a stored credential whose deployment failed, call `deployPendingCredential`. A passkey added on another device needs `confirmPasskeySigner` first. |
| `SmartAccountWalletCodeNotAccepted` | 2005 | The wallet runs code outside `acceptedWasmHashes`. `actualWasmHash` holds the code it runs. | Do not retry. Tell the user that the wallet runs code the app does not know. |
| `SmartAccountWalletProvenanceUnverified` | 2006 | The wallet's creation cannot be verified. `reason` says why. | When `reason.isPermanent` is true, a later attempt fails too. Otherwise retry later. |
| `SmartAccountWalletOwnershipUnverified` | 2007 | The passkey does not prove that it is a signer of the wallet. | Connect with another passkey of the wallet. |
| `SmartAccountWalletIndexerBehind` | 2008 | The indexer lags behind the RPC and does not hold the wallet yet. | Retry later. |

Errors 2005, 2006, and 2007 end the kit's connection to that wallet and remove its stored session. A session restore, `connectWallet()` without options, throws none of them and no 2003: it clears the session and returns `null`. A failed RPC request propagates and keeps the session for a retry. [`connectWallet`](api-reference.md#connectwallet) lists every outcome.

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

## Accepted account builds

The WASM hash of a smart account names the code it runs. The kit signs with the digest scheme of that code and trusts its `__check_auth`, so your app pins the builds it knows.

`acceptedWasmHashes` lists the builds the kit connects to and signs for, as WASM hashes (64 hex characters, any case). By default it holds `accountWasmHash` alone, the build the kit deploys. To accept more builds, list every hash, `accountWasmHash` included. A wallet created with another build also needs that hash in `acceptedBirthWasmHashes`, else a connect refuses it with 2006 (`birthBuildNotAccepted`):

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

Every hash in `acceptedWasmHashes` needs a digest scheme, `accountWasmHash` included. The built-in table holds three builds:

| Build | WASM hash | Digest scheme |
|---|---|---|
| stellar-contracts 1e513890 | `1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a` | `OZAuthDigestScheme.legacyConcat` |
| stellar-accounts 0.7.3 | `203e2970d9fed24fb5fca2e0aeebb3c1e4648b76dd6601567178e6474c9fec6f` | `OZAuthDigestScheme.legacyConcat` |
| stellar-accounts 0.8.0 | `c514d35ea67eaea9bfc1fb3327854c0c06111bc1ddebd4fe217c504c1004b9e1` | `OZAuthDigestScheme.preimageV1` |

For any other build, map its hash in `authDigestSchemes` to the scheme its `__check_auth` checks. An entry there takes precedence over the built-in table. The constructor throws `SmartAccountInvalidConfig` for an accepted hash without a scheme. With a wrong scheme, the signers sign, and then the contract rejects the authorization.

### Use your own build

To deploy your own build of the account contract, clone [OpenZeppelin stellar-contracts](https://github.com/OpenZeppelin/stellar-contracts), then build and upload it:

```bash
# Build the smart-account WASM
stellar contract build --package multisig-account-example

# Upload to testnet and print the WASM hash
stellar contract upload \
  --network testnet \
  --source <deployer-secret> \
  --wasm target/wasm32v1-none/release/multisig_account_example.wasm
```

Use the printed hash as `accountWasmHash`, and map it in `authDigestSchemes` unless the built-in table holds it. An uploaded WASM can expire on the network when its time to live runs out; it can then be restored.

### Upgrade a wallet

A wallet changes its code through its own `upgrade` function, which a signer of the wallet authorizes. Call it with `adminContractCall`. Upload the new WASM first, else the simulation fails with `SmartAccountTransactionSimulationFailed` (5001). Its hash must be in `acceptedWasmHashes`, and the operator must be the wallet itself:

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
      XdrSCVal.forBytes(Util.hexToBytes(newWasmHash)),
      XdrSCVal.forAddress(Address.forContractId(wallet).toXdr()),
    ],
  );
}
```

Before you upgrade wallets, ship the new hash in `acceptedWasmHashes` of every app version that connects to them. Keep the earlier hash in `acceptedBirthWasmHashes`, because the wallets were created with it.

## Deployers, verifier, and policy sets

A connect checks a wallet's creation against your configuration. When you change one of these values, keep the earlier one accepted, or the wallets created with it stop connecting:

| You change | Keep the earlier value in |
|---|---|
| `accountWasmHash` | `acceptedWasmHashes` while wallets run it, and `acceptedBirthWasmHashes` |
| the deployer (`deployerKeypair` or `deployerSigner`) | `acceptedDeployers` |
| `defaultPolicies`, or a per-call `policies` map of `createWallet` | `acceptedPolicySets` |
| `webauthnVerifierAddress` | no list; keep the verifier of existing wallets |

A connect looks for a passkey's wallet at the addresses derived for the configured deployer and for every entry of `acceptedDeployers`. `createWallet` and `deployPendingCredential` refuse a `policies` map that is neither `defaultPolicies` nor an entry of `acceptedPolicySets`. They throw `SmartAccountInvalidInput` (7003) before any passkey prompt or network request.

### Own deployer

The shared default deployer derives from a public seed. A deployer of your own gives your wallets an identity on chain, because the deployer's public key is part of each creation. Set `deployerKeypair` to a funded account you control. It then pays the fees of deployments and of every wallet transaction sent through the RPC. Like every deployer, its account must exist on the network ([Deployer](onboarding.md#deployer)). To keep its secret off the device, use [`deployerSigner`](#keep-the-deployer-key-on-your-backend).

## Submit transactions on mainnet

The kit submits through the relayer when `relayerUrl` is set, and through the RPC otherwise. The default deployer and a `deployerSigner` never pay a transaction, so with them every deployment and wallet transaction needs a relayer. Only a `deployerKeypair` of your own with its secret can pay through the RPC. Routes and their errors: [`OZSubmissionMethod`](api-reference.md#submission-method).

The smart-account demo app and the relayer proxy it uses work only with testnet. On mainnet, your app needs its own relayer, or a `deployerKeypair` that pays. One relayer option is your own proxy in front of `https://channels.openzeppelin.com`, the mainnet endpoint of OpenZeppelin's managed [Channels service](https://docs.openzeppelin.com/relayer/1.10.x/guides/stellar-channels-guide); the service pays the fees. The proxy keeps the Channels API key on your server and applies your own allowlists and rate limits; the kit's [reference proxy](https://github.com/stellar/smart-account-kit/tree/main/relayer-proxy) shows this pattern on testnet. Another option is a self-hosted OpenZeppelin Relayer with the [Channels plugin](https://docs.openzeppelin.com/relayer/plugins/channels), where a funded account of yours pays the fees.

A relayer that filters deployments must allow your deployer address and your account WASM hash. Relayer authentication and rate limits are the relayer operator's task.

### Relayer compatibility flags

The kit's simulations and the `fundWallet` source-account conversion use `ADDRESS_V2` credentials (protocol 27). For a relayer that cannot parse protocol 27 authorization XDR, set `useUpgradedAuth: false`. The separate `useUpgradedAuthForWalletSigners` flag covers only the entries that a delegated external wallet signs. Set it to `false` for wallet software that cannot sign the address-bound `ADDRESS_V2` preimage.

## Keep the deployer key on your backend

Set `deployerSigner` to create wallets with your own deployer account while its secret key stays on your backend. An `OZDeployerSigner` gives the deployer's `address` (a `G...` address) and a `signAuthEntry` method. Do not set it together with `deployerKeypair`.

When the kit builds a deployment, it calls `signAuthEntry` with the deployer's authorization entry as base64 `SorobanAuthorizationEntry` XDR, complete except for the signature. Your backend returns the entry signed, and the kit deploys it as returned. The network accepts it when its signatures reach the medium threshold of the deployer account, so the account may sign with its own key or with several signers. If the signer throws or does not return a valid entry, the call throws `SmartAccountTransactionSigningFailed` (5002). `deployPendingCredential` tries the deployment again, also after the network refused the signatures.

The signer forwards the entry to your backend:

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

The backend signs only an entry that creates one of your wallets. Any other signature lets the caller deploy other code, or wallets with other signers, under your deployer. `sign` binds the signature to the network you pass, so the signed entry is valid only on your network:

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

An account with several signers calls `sign` once per key. `sign` appends the signatures in call order. The network accepts them only in ascending order of the raw public-key bytes, which can differ from the order of the `G...` addresses as text.

### Move a released deployer key to your backend

A wallet address derives from the deployer address, the credential ID, and the network, so a `deployerSigner` for the account of your former `deployerKeypair` keeps every wallet address. If app versions with that keypair are released:

1. Add a signer whose weight reaches the account's medium threshold, and keep its key on your backend.
2. Release the app with `deployerSigner` for the same address.
3. Once your users have updated, remove the old key from the account with `setMasterKeyWeight(0)`. Before that, the remaining signers' weights must also reach the high threshold, or nobody can change the account's signers or thresholds again.

The old app versions then can no longer create wallets or pay fees with the old key. They still connect to existing wallets.

## Connect without a passkey

`connectToContract` connects the kit to a wallet by its contract address alone. It checks that the contract exists and runs an accepted build. It verifies neither the wallet's creation nor that any passkey controls the wallet. Do not show such a wallet to a user as a verified deposit address.

On this connection, the kit signs only with signers passed in `selectedSigners`. It saves no session, and `addNewPasskeySigner` and `confirmPasskeySigner` refuse it. It is the only access to a wallet without an available creating or approved passkey, such as after the [recovery with a backup signer](README.md#recover-after-losing-the-passkey).

## Security references

- The kit adds only Stellar accounts (`G...` addresses) as delegated signers. A contract as delegated signer can let anyone authorize the account ([GHSA-jpg9-m7w4-c7wc](https://github.com/OpenZeppelin/stellar-contracts/security/advisories/GHSA-jpg9-m7w4-c7wc)).
- The audit of the OpenZeppelin contracts and the scope of this SDK are in the security note of the [SDK guide](README.md).

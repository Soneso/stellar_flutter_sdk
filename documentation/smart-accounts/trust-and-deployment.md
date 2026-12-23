# Before mainnet

This page is for developers who take a smart-account app to mainnet, and for those who change an app that users already hold wallets with. It covers which account builds, deployers, and policy sets your configuration must list so that the kit accepts your wallets, and how deployments and transactions reach the network. The [guide](guide.md) covers building the app; the [concepts guide](onboarding.md) explains the terms.

## Before you ship

1. Choose a mainnet [submission route](#submit-transactions-on-mainnet): a relayer of your own, or a funded deployer.
2. Choose your [deployer](#own-deployer) and keep it: wallet addresses depend on it. The shared default works with a relayer; we recommend a deployer of your own.
3. Set `networkPassphrase` to `Network.PUBLIC.networkPassphrase` and the mainnet contract values from [Network values](api-reference.md#network-values). Use your production domain as the `rpId` of the passkey provider on your platform page ([Android](webauthn-android.md), [iOS](webauthn-ios.md), [web](webauthn-web.md)): passkeys created for another `rpId` do not work with it.
4. List every build your wallets run, as [Accepted account builds](#accepted-account-builds) describes. When you later change the build, the deployer, or the policies, keep the earlier value accepted; see [Deployers, verifier, and policy sets](#deployers-verifier-and-policy-sets).
5. Give every wallet a second signer before it holds real value ([guide](guide.md#add-signers)). Know which passkey connects on which device ([Device approval](guide.md#device-approval)).
6. Use persistent storage that only your app can write, from your platform page; the passkey records it holds let a device reconnect without verifying the wallet's creation again ([Storage holds the approvals](#storage-holds-the-approvals)).
7. If your wallets can be older than a year, set a Horizon server with the full history, as [Device approval](guide.md#device-approval) describes.
8. Limit balances, signer permissions, policy allowances, and relayer permissions, and monitor your wallets. Keep a signer that can authorize an upgrade of the wallet contract, such as the signer of a Default rule: an [upgrade](#upgrade-a-wallet) is how a wallet gets corrected account code.

## Storage holds the approvals

Once a connect has checked a wallet's creation, the kit records in the passkey's stored credential that this device approved the wallet ([Device approval](guide.md#device-approval)). The approvals live in the credential records of the `OZStorageAdapter`. A record that says "approved" lets a connect skip the creation check, so the storage must be writable by your app alone. A custom adapter must store and return every field of `OZStoredCredential` unchanged.

Losing the storage does not lose the wallet. The next connect with the passkey that created the wallet checks the creation again. A passkey added later needs `confirmPasskeySigner` again.

## Accepted account builds

The WASM hash of a smart account names the code it runs. A digest scheme is the way a build computes the value its signers sign. The kit signs with the digest scheme of that code and trusts its `__check_auth`, so your app pins the builds it knows.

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

To deploy your own build of the account contract, clone [OpenZeppelin stellar-contracts](https://github.com/OpenZeppelin/stellar-contracts), then build the WASM and upload it with an identity of `stellar keys`:

```bash
# Build the smart-account WASM
stellar contract build --package multisig-account-example

# Upload to testnet and print the WASM hash
stellar contract upload \
  --network testnet \
  --source <identity> \
  --wasm target/wasm32v1-none/release/multisig_account_example.wasm
```

Use the printed hash as `accountWasmHash`, and map it in `authDigestSchemes` unless the built-in table holds it. An uploaded WASM can expire on the network when its time to live runs out; it can then be restored. A testnet reset removes it. For local development, deploy the verifier and policy contracts from the same repository yourself.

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

The shared default deployer derives from a public seed. A deployer of your own gives your wallets an identity on chain, because the deployer's public key is part of each creation. Like every deployer, its account must exist on the network ([Deployer](onboarding.md#deployer)). Use [`deployerSigner`](#keep-the-deployer-key-on-your-backend) together with a relayer: the deployer's secret key then stays on your backend. A `deployerKeypair` with its secret also pays the fees of deployments and of wallet transactions sent through the RPC, but its secret key ships in your app, where it can be extracted.

## Submit transactions on mainnet

Every deployment and wallet transaction reaches the network through a relayer or through the Soroban RPC. The kit submits through the relayer when `relayerUrl` is set, and through the RPC otherwise. The default deployer and a `deployerSigner` never pay a transaction, so with them every deployment and wallet transaction needs a relayer. Routes and their errors: [`OZSubmissionMethod`](api-reference.md#submission-method).

The testnet proxy of the examples works only with testnet. On mainnet, your app needs a route of its own. We recommend a relayer: it pays the fees, so your users need no XLM for them, and no key that pays has to be in your app. The three routes, starting with the one that needs the least to run:

- Your own proxy in front of `https://channels.openzeppelin.com`, the mainnet endpoint of OpenZeppelin's managed [Channels service](https://docs.openzeppelin.com/relayer/1.10.x/guides/stellar-channels-guide), which pays the fees. The proxy keeps the Channels API key on your server and applies your own allowlists and rate limits; a [reference proxy](https://github.com/stellar/smart-account-kit/tree/main/relayer-proxy) shows this pattern on testnet.
- A self-hosted OpenZeppelin Relayer with the [Channels plugin](https://docs.openzeppelin.com/relayer/plugins/channels), where a funded account of yours pays the fees.
- No relayer: your own funded `deployerKeypair`, which sources and pays every deployment and wallet transaction. Its secret key ships in your app, where it can be extracted.

Set `relayerUrl` to your proxy on the first route, and to your relayer on the second. The kit posts each transaction there as JSON and sends no API key, so a service that needs a key sits behind a proxy of yours. A relayer must return the hash of the transaction it submits for a deployment; without it, the creation throws 5003. A relayer that filters deployments must allow your deployer address and your account WASM hash. Relayer authentication and rate limits are the relayer operator's task.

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

## Security references

- The kit adds only Stellar accounts (`G...` addresses) as delegated signers. A contract as delegated signer can let anyone authorize the account ([GHSA-jpg9-m7w4-c7wc](https://github.com/OpenZeppelin/stellar-contracts/security/advisories/GHSA-jpg9-m7w4-c7wc)). `addDelegated`, `addContextRule`, and the signing methods also refuse the wallet itself and the shared default deployer, whose secret key derives from a public string.
- The audit of the OpenZeppelin contracts and the scope of this SDK are in the security note of the [README](README.md).

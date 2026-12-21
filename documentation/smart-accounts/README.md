# Smart Account Kit

The Smart Account Kit lets your Flutter app create and use Stellar smart accounts: wallets that are OpenZeppelin Soroban contracts, controlled by passkeys instead of secret keys. Users approve transactions with Face ID, a fingerprint, or a security key. The kit runs on Android, iOS, and Flutter web.

New to smart accounts? Start with the [concepts guide](onboarding.md): it explains accounts, passkeys, signers, context rules, and policies.

With the kit, your app can:

- [create a wallet](guide.md#create-a-wallet-and-send-a-transfer) that the user opens with a passkey
- send transfers and contract calls through a relayer that pays the fees, so that the user needs no XLM for fees
- [bring the user back](guide.md#reconnect-at-app-start) at the next app start without a prompt, for 7 days by default
- [add more signers](guide.md#add-signers): passkeys, Stellar accounts, and Ed25519 keys
- [limit a signer](guide.md#limit-what-a-signer-can-do), for example to 100 XLM a day
- [sign with several signers](guide.md#sign-with-several-signers)

## What the code looks like

Creating a wallet and sending a transfer takes two calls. The user confirms each with the passkey prompt of the device or browser.

```dart
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

Future<void> firstSteps(OZSmartAccountKit kit, String recipient) async {
  final xlm = Asset.NATIVE.contractId(Network.TESTNET); // native XLM token contract

  // Creates the passkey, deploys the wallet, and funds it on testnet.
  final wallet = await kit.walletOperations.createWallet(
    userName: 'Alice',
    autoSubmit: true,
    autoFund: true,
    nativeTokenContract: xlm,
  );
  if (wallet.fundResult?.success != true) return;

  // Signs with the passkey. A relayer pays the fee.
  final result = await kit.transactionOperations.transfer(
    tokenContract: xlm,
    recipient: recipient, // an existing account or a contract
    amount: '10',
  );
  print('Wallet ${wallet.contractId}, transfer confirmed: ${result.success}');
}
```

The [demo app](https://github.com/Soneso/flutter-oz-smartaccount-demo) is a runnable reference implementation.

> [!CAUTION]
> This SDK's smart-account support, its smart-account demo app, and the relayer proxy that the demo app uses have not received an independent third-party security audit.
> Defects can cause unauthorized transactions, loss of access, or permanent asset loss.
> The OpenZeppelin Stellar contracts behind the smart accounts have a [separate audit](https://www.openzeppelin.com/news/stellar-contracts-rc-v0.7.0-audit) with a different scope, of an earlier source revision than the builds in current use.
> Do not store or control assets you cannot afford to lose. [Before mainnet](trust-and-deployment.md#before-you-ship) lists how to limit the risk.
> You use this software and related services at your own risk.
> It comes without warranty under the [MIT License](../../LICENSE). See also [SECURITY.md](../../SECURITY.md).

## Get started

You need Dart 3.8 and Flutter 3.32 or later, and for Android and iOS a domain you control. The page of your platform sets up passkeys and storage and builds the kit:

- [Passkeys on Android](webauthn-android.md): Android 9 (API 28) or later for passkeys; the SDK builds from API 24
- [Passkeys on iOS](webauthn-ios.md): iOS 16 or later for passkeys; the SDK builds from iOS 15
- [Passkeys on the web](webauthn-web.md): runs on `localhost` without a domain

Then go on with the [guide](guide.md).

## The other pages

| Page | Read it when |
|---|---|
| [Guide](guide.md) | you build your app: wallets, transfers, reconnecting, more signers, more devices, limits |
| [Concepts](onboarding.md) | you are new to smart accounts, passkeys, or Soroban and want the concepts first |
| [Before mainnet](trust-and-deployment.md) | you prepare a release: relayer, deployer, and the settings that keep released wallets reachable |
| [API reference](api-reference.md) | you look up a call, a configuration field, a network value, or an error, or support another smart-account contract |

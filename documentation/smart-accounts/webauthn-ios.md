# Passkeys on iOS

This page sets up passkeys for the Smart Account Kit in a Flutter iOS app. Apple's AuthenticationServices framework creates and uses the passkeys. It accepts them only for a domain that is linked to your app in two places: the Associated Domains entitlement of the app, and an apple-app-site-association file on the domain.

## Requirements

- iOS 16 or later. On iOS 15, the provider throws `WebAuthnNotSupported`.
- An Apple Developer account with the Associated Domains capability enabled for the App ID.
- A domain you control, served over HTTPS. It becomes the relying party ID (`rpId`) of your passkeys.
- The SDK as a dependency of your app: `flutter pub add stellar_flutter_sdk`.
- A physical device with Face ID or Touch ID for end-to-end tests. The Simulator can also create passkeys.

## Step 1: Add the associated-domains entitlement

In Xcode, open `ios/Runner.xcworkspace`, select the Runner target, and add the **Associated Domains** capability under **Signing & Capabilities**. Add the entry `webcredentials:wallet.example.com` with your domain. Xcode writes the entry to the entitlements file, `ios/Runner/Runner.entitlements`, and references that file in the target's `CODE_SIGN_ENTITLEMENTS` build setting. The file then holds:

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"
  "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>com.apple.developer.associated-domains</key>
  <array>
    <string>webcredentials:wallet.example.com</string>
  </array>
</dict>
</plist>
```

When you create the entitlements file by hand, declare `CODE_SIGN_ENTITLEMENTS = Runner/Runner.entitlements` in both `ios/Flutter/Debug.xcconfig` and `ios/Flutter/Release.xcconfig`.

During development, append `?mode=developer` to the entry. A development-signed build then fetches the association file from your domain directly, without Apple's cache, on a device where **Associated Domains Development** is turned on in the developer settings:

```xml
<string>webcredentials:wallet.example.com?mode=developer</string>
```

Remove `?mode=developer` before you submit to TestFlight or the App Store.

## Step 2: Host the apple-app-site-association file

Serve this JSON file at `https://<rpId>/.well-known/apple-app-site-association`, for example `https://wallet.example.com/.well-known/apple-app-site-association`:

```json
{
  "webcredentials": {
    "apps": [
      "<TEAM_ID>.com.example.yourapp"
    ]
  }
}
```

- `<TEAM_ID>` is your Apple Developer Team ID, listed under Membership in the Apple Developer portal.
- `com.example.yourapp` is the app's bundle identifier, exactly as in Xcode and the App ID.

Serve the file over HTTPS with a valid certificate and the content type `application/json`. The URL has no `.json` extension. Apple's CDN caches the file for hours, so a production build sees a change only after the cache refreshes.

## Step 3: Initialize the kit

`PlatformWebAuthnProvider` connects the kit to AuthenticationServices, and `OZPlatformStorageAdapter` stores the credentials and the session:

```dart
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

OZSmartAccountKit createKit() {
  final config = OZSmartAccountConfig(
    rpcUrl: 'https://soroban-testnet.stellar.org',
    networkPassphrase: Network.TESTNET.networkPassphrase,
    accountWasmHash:
        'c514d35ea67eaea9bfc1fb3327854c0c06111bc1ddebd4fe217c504c1004b9e1',
    webauthnVerifierAddress:
        'CB26VN37RCVNTHJZDEPK6IRO2MMTS3Z2IEO5JD5BINY2OOJ5KKJG7NKY',
    relayerUrl: 'https://smart-account-relayer-proxy-next.soneso.workers.dev',
    webauthnProvider: PlatformWebAuthnProvider(
      rpId: 'wallet.example.com', // the domain of the webcredentials entry
      rpName: 'My Wallet',
    ),
    storage: OZPlatformStorageAdapter(),
  );
  return OZSmartAccountKit.create(config: config);
}
```

These are the testnet values; `relayerUrl` is our testnet proxy in front of OpenZeppelin's relayer. [Set up the kit](guide.md#set-up-the-kit) explains each argument, and [Network values](api-reference.md#network-values) lists the values of both networks.

`PlatformWebAuthnProvider` takes these parameters:

| Parameter | Type | Default | Description |
|---|---|---|---|
| `rpId` | `String` | required | The domain in the `webcredentials:` entry and the one that serves the association file. |
| `rpName` | `String` | required | Must not be empty. iOS does not show it; the prompt names the passkey by the `userName` of the call. |
| `timeout` | `int` | `60000` | Time limit of a passkey prompt in milliseconds. At the limit, the plugin closes the prompt, and the call throws `WebAuthnRegistrationFailed` or `WebAuthnAuthenticationFailed`. |
| `authenticatorAttachment` | `String?` | `null` | Has no effect on iOS. |

The prompt appears over the app's key window, so call the provider while the app is in the foreground.

Run the app on a device with `flutter run -d <device-id>`; `flutter devices` lists the device IDs.

## Storage

`OZPlatformStorageAdapter` keeps the credential records and the session in the iOS Keychain of this device, readable after the first unlock following a restart. The native side runs the adapter's read-modify-write sequences one at a time. The records hold public keys and this device's approvals of wallets, no private key. Only your app can write them, which the kit relies on: see [Storage holds the approvals](trust-and-deployment.md#storage-holds-the-approvals).

`OZInMemoryStorageAdapter` keeps everything in memory until the app ends. Use it only for tests.

## Troubleshooting

### `WebAuthnCancelled`

The user closed the prompt, or no passkey exists for `rpId` on this device. iOS reports both the same way.

### `WebAuthnRegistrationFailed` or `WebAuthnAuthenticationFailed` with "Authenticator operation failed"

AuthenticationServices reported error 1004 (`ASAuthorizationError.failed`), a general failure; the exception's `cause` holds the plugin's `PlatformException`. The most common reason for the failure is that the app and the domain are not linked. Check that:

- `rpId` matches an entry in `com.apple.developer.associated-domains`.
- The association file is reachable over HTTPS with at most one redirect and has the content type `application/json`.
- The Team ID and bundle identifier in the file match the signed app.
- During development, the entry carries `?mode=developer`, or Apple's CDN already holds the current file.

The device console shows the reason: in Console.app, filter for the process `swcd` or `pkd`. An entry `Application is not associated with domain` means the device could not verify the association file, often because the URL is unreachable or the certificate chain is invalid.

### `WebAuthnRegistrationFailed` or `WebAuthnAuthenticationFailed` with "timed out"

The prompt stayed open longer than `timeout`.

### Provisioning profile does not include the entitlement

Enabling Associated Domains for the App ID invalidates the existing provisioning profile. Automatic signing in Xcode creates a new one at the next build; with manual signing, download a new profile from the Apple Developer portal.

## The relying party ID is permanent

A passkey belongs to the `rpId` it was created for. A passkey created for `wallet.example.com` never works with another `rpId`, so choose the domain before your first release. With iCloud Keychain on, the passkey syncs to the user's other Apple devices with the same Apple Account; without it, the passkey stays on this device.

## Create your first wallet

The kit is ready. Go on with [Create a wallet and send a transfer](guide.md#create-a-wallet-and-send-a-transfer) in the guide.

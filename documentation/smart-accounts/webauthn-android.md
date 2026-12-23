# Passkeys on Android

This page sets up passkeys for the Smart Account Kit in a Flutter Android app. Android's Credential Manager creates and uses the passkeys. It accepts them only for a domain that confirms your app in a Digital Asset Links file.

## Requirements

- Android 9 (API level 28) or later. Below API 28, the provider throws `WebAuthnNotSupported`.
- A device or emulator with a passkey provider. Google Password Manager needs Google Play services and a signed-in Google account; Android 14 and later also accept other credential providers.
- A domain you control, served over HTTPS. It becomes the relying party ID (`rpId`) of your passkeys.
- The SHA-256 fingerprint of every certificate that signs your app.
- The SDK as a dependency of your app: `flutter pub add stellar_flutter_sdk`.

The SDK's Android plugin brings Credential Manager, the Play services passkey module, and encrypted storage; your app's Gradle files need no further dependencies.

## Step 1: Host the asset links file

Serve this JSON file at `https://<rpId>/.well-known/assetlinks.json`, for example `https://wallet.example.com/.well-known/assetlinks.json`:

```json
[
  {
    "relation": [
      "delegate_permission/common.get_login_creds",
      "delegate_permission/common.handle_all_urls"
    ],
    "target": {
      "namespace": "android_app",
      "package_name": "com.example.yourapp",
      "sha256_cert_fingerprints": [
        "AA:BB:CC:DD:EE:FF:00:11:22:33:44:55:66:77:88:99:AA:BB:CC:DD:EE:FF:00:11:22:33:44:55:66:77:88:99"
      ]
    }
  }
]
```

- `package_name` is the `applicationId` in `android/app/build.gradle.kts`.
- `sha256_cert_fingerprints` lists the fingerprint of each certificate that may sign the app, with colons.
- Credential Manager checks the `get_login_creds` relation for passkeys. `handle_all_urls` serves App Links and may stay in the same statement.

Serve the file over HTTPS with the content type `application/json`, without authentication or cookies.

### Find the certificate fingerprint

For the debug keystore:

```bash
keytool -list -v \
  -keystore ~/.android/debug.keystore \
  -alias androiddebugkey \
  -storepass android \
  -keypass android
```

For a release keystore:

```bash
keytool -list -v \
  -keystore /path/to/your-release.keystore \
  -alias <your-alias>
```

Copy the line labeled `SHA256:`. With Play App Signing, Google signs the installs from Google Play with its own certificate. Add that certificate's fingerprint as well, from the Play Console under **Setup > App integrity > App signing key certificate**.

### Check the file

Open this URL in a browser, with your domain:

```
https://digitalassetlinks.googleapis.com/v1/statements:list?source.web.site=https://wallet.example.com&relation=delegate_permission/common.get_login_creds
```

The response lists your app in its `statements` array. Credential Manager caches the result on the device. After you change the file, clear the storage of Google Play services, or wait until the cached result expires.

## Step 2: Set the minimum SDK version

Passkeys need API level 28. To install the app only where they work, set `minSdk` in `android/app/build.gradle.kts`:

```kotlin
android {
    defaultConfig {
        minSdk = 28
    }
}
```

With a lower `minSdk`, catch `WebAuthnNotSupported` and offer the user another path.

## Step 3: Initialize the kit

`PlatformWebAuthnProvider` connects the kit to Credential Manager, and `OZPlatformStorageAdapter` stores the credentials and the session:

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
      rpId: 'wallet.example.com', // the host of assetlinks.json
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
| `rpId` | `String` | required | The domain that serves `assetlinks.json`. |
| `rpName` | `String` | required | The name shown when the user creates a passkey. |
| `timeout` | `int` | `60000` | Time limit of a passkey prompt in milliseconds, passed to Credential Manager. |
| `authenticatorAttachment` | `String?` | `null` | Applies when a passkey is created: `'platform'` asks for the device's own authenticator, `'cross-platform'` for a roaming one such as a security key or another phone, `null` lets the user choose. |

Credential Manager shows its prompt over the app's activity. Without an attached activity, the call throws `WebAuthnRegistrationFailed` or `WebAuthnAuthenticationFailed`.

## Storage

`OZPlatformStorageAdapter` keeps the credential records and the session in `EncryptedSharedPreferences`. The Android Keystore holds the encryption key; values are encrypted with AES-256-GCM, entry names with AES-256-SIV. The native side runs the adapter's read-modify-write sequences one at a time. The records hold public keys and this device's approvals of wallets, no private key. Only your app can write them, which the kit relies on: see [Storage holds the approvals](trust-and-deployment.md#storage-holds-the-approvals).

`OZInMemoryStorageAdapter` keeps everything in memory until the app ends. Use it only for tests.

## Emulator

- Use a system image labeled **Google APIs** or **Google Play**. Images without Google Play services have no Google Password Manager to create passkeys.
- Sign in with a Google account in the emulator.
- Asset link verification needs a public HTTPS domain, also on the emulator. For local tests, serve `assetlinks.json` through a tunnel to a public domain and use that domain as `rpId`.
- On older images, enroll a fingerprint in the emulator settings before the passkey prompt appears.

## Troubleshooting

### `WebAuthnAuthenticationFailed`: no matching credential

Credential Manager found no passkey for `rpId`. Either the user has none on this device or Google account, or the asset link is not verified yet; Credential Manager offers passkeys only for a verified domain.

On Android, a missing passkey and a dismissed prompt differ: the dismissed prompt throws `WebAuthnCancelled`. On iOS and the web, both throw `WebAuthnCancelled`.

### `WebAuthnRegistrationFailed` or `WebAuthnAuthenticationFailed` naming a provider configuration

Credential Manager found no usable passkey provider. Possible causes: Google Play services is missing or outdated, or no credential provider is enabled or correctly set up on the device. On an emulator, check that the image has Google Play services.

### The prompt fails with a domain or security error

The `rpId`, the app, and `assetlinks.json` do not match. Check that:

- `rpId` equals the host that serves `assetlinks.json`.
- The fingerprint of the certificate that signed the installed app is in `sha256_cert_fingerprints`. Print it with `apksigner verify --print-certs <apk-path>` or `keytool -printcert -jarfile <apk-path>`.

### `MissingPluginException`

The SDK's Android plugin is not registered. After you add the SDK, stop the app and build it again; a hot restart does not register plugins. The plugin also fails to register when the Android Keystore cannot create its encrypted storage, as on some rooted devices and custom ROMs. Flutter then logs `Error registering plugin` at app start.

## The relying party ID is permanent

A passkey belongs to the `rpId` it was created for. A passkey created for `wallet.example.com` never works with another `rpId`, so choose the domain before your first release. A passkey in Google Password Manager syncs to the user's other Android devices with the same Google account; another provider syncs by its own rules. The user deletes passkeys in the provider that stores them, for Google Password Manager also at `passwords.google.com`.

## Create your first wallet

The kit is ready. Go on with [Create a wallet and send a transfer](guide.md#create-a-wallet-and-send-a-transfer) in the guide.

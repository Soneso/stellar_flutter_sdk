# Passkeys on the web

This page sets up passkeys for the Smart Account Kit in a Flutter web app. The browser's WebAuthn API creates and uses the passkeys. The browser binds each passkey to a relying party ID (`rpId`) and checks it against the origin of the page, so the web needs no association file.

## Requirements

- A browser with WebAuthn: Chrome 67, Firefox 60, Safari 14, Edge 79, or later.
- HTTPS for every page that asks for a passkey. For local development, `http://localhost` also works.

Add the SDK to your app with `flutter pub add stellar_flutter_sdk`; it needs no further package for the web.

## Step 1: Choose the relying party ID

The `rpId` is a domain, and the browser accepts it only when it matches the page's origin:

- The `rpId` may be the host of the page, for example `app.example.com`.
- The `rpId` may be a registrable parent domain of the host, for example `example.com` for a page on `app.example.com`. Passkeys for `example.com` then work on every subdomain.
- The `rpId` may not be a public suffix such as `com` or `co.uk`, and never contains a port.
- For local development, use `localhost` and open the app at `http://localhost:<port>`. The browser refuses passkeys on `http://127.0.0.1`, because an IP address cannot be an `rpId`.

For a local custom domain, put a TLS proxy in front of the development server, for example with certificates from `mkcert`, so that the browser sees an HTTPS origin.

## Step 2: Initialize the kit

`BrowserWebAuthnProvider` connects the kit to the browser's WebAuthn API, and `OZIndexedDBStorageAdapter` stores the credentials and the session. Reading the `rpId` from a build-time value lets one source tree build for `localhost` and for production:

```dart
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

const rpId = String.fromEnvironment('RP_ID', defaultValue: 'localhost');
const rpName = String.fromEnvironment('RP_NAME', defaultValue: 'My Wallet (dev)');

OZSmartAccountKit createKit() {
  final config = OZSmartAccountConfig(
    rpcUrl: 'https://soroban-testnet.stellar.org',
    networkPassphrase: Network.TESTNET.networkPassphrase,
    accountWasmHash:
        'c514d35ea67eaea9bfc1fb3327854c0c06111bc1ddebd4fe217c504c1004b9e1',
    webauthnVerifierAddress:
        'CB26VN37RCVNTHJZDEPK6IRO2MMTS3Z2IEO5JD5BINY2OOJ5KKJG7NKY',
    relayerUrl: 'https://smart-account-relayer-proxy-next.soneso.workers.dev',
    webauthnProvider: BrowserWebAuthnProvider(rpId: rpId, rpName: rpName),
    storage: OZIndexedDBStorageAdapter(),
  );
  return OZSmartAccountKit.create(config: config);
}
```

These are the testnet values; `relayerUrl` is our testnet proxy in front of OpenZeppelin's relayer. [Set up the kit](guide.md#set-up-the-kit) explains each argument, and [Network values](api-reference.md#network-values) lists the values of both networks.

Run it locally. The testnet proxy of this example answers browser requests only from `http://localhost:9003` and `http://localhost:5173`, so serve the page on one of these ports:

```bash
flutter run -d chrome --web-hostname=localhost --web-port=9003
```

Build it for the production domain:

```bash
flutter build web \
  --dart-define=RP_ID=app.example.com \
  --dart-define=RP_NAME='My Wallet'
```

`BrowserWebAuthnProvider` takes these parameters:

| Parameter | Type | Default | Description |
|---|---|---|---|
| `rpId` | `String` | required | The host of the page or a registrable parent domain of it. |
| `rpName` | `String` | required | The name shown when the user creates a passkey. |
| `timeoutMs` | `int` | `60000` | Time limit of a passkey prompt in milliseconds, passed to the browser. |

`BrowserWebAuthnProvider` works only in Flutter web builds. On other targets, its `register` and `authenticate` throw `UnsupportedError`; [Set up the kit](guide.md#set-up-the-kit) shows how one app picks the provider per platform.

## Storage

`OZIndexedDBStorageAdapter` keeps the credential records and the session in the browser's IndexedDB for the page's origin. We recommend it for production: it has a larger quota than local storage. `OZLocalStorageAdapter` uses `window.localStorage` instead, which holds about 5 MB per origin; use it only for small data. Both store the data unencrypted. The records hold public keys and this device's approvals of wallets, no private key. Any script that runs on your origin can change them, which matters because the kit relies on them: see [Storage holds the approvals](trust-and-deployment.md#storage-holds-the-approvals).

Where IndexedDB is unavailable, for example in some private browsing modes, the adapter throws `SmartAccountStorageReadFailed`. Fall back to local storage:

```dart
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

Future<OZStorageAdapter> webStorage() async {
  final indexedDb = OZIndexedDBStorageAdapter();
  try {
    await indexedDb.getAll();
    return indexedDb;
  } on SmartAccountStorageReadFailed {
    return OZLocalStorageAdapter();
  }
}
```

Pass the result as `storage` of the configuration in `createKit`.

## Troubleshooting

### `WebAuthnCancelled`

The browser reported `NotAllowedError`. The user closed the prompt, the prompt timed out, the tab lost focus, or a browser extension blocked the prompt. Browsers also report a missing passkey for `rpId` this way.

### `WebAuthnRegistrationFailed` or `WebAuthnAuthenticationFailed` with "Security error"

The browser reported `SecurityError`, and the exception message contains `Security error:`. The `rpId` does not match the page's origin, or the page is not a secure context. For a page on `https://app.example.com`:

| `rpId` | Result |
|---|---|
| `app.example.com` | valid |
| `example.com` | valid (registrable parent domain) |
| `co.uk` | refused (public suffix) |
| `other-app.example.com` | refused (another host) |
| `app.example.com:443` | refused (contains a port) |

### `WebAuthnNotSupported`

The environment has no `navigator.credentials`, for example a test runner outside a browser, or the browser reported `NotSupportedError`.

### Passkeys inside an iframe

Browsers block WebAuthn in a cross-origin iframe by default. The browser then reports `NotAllowedError`, which the provider throws as `WebAuthnCancelled`. To allow it, the parent page sends the header `Permissions-Policy: publickey-credentials-create=(self "<origin>"), publickey-credentials-get=(self "<origin>")`. The iframe element also needs `allow="publickey-credentials-create; publickey-credentials-get"`. To create a passkey in a cross-origin iframe, call the provider right after a user action in the iframe, such as a tap.

### Network requests blocked

A Content Security Policy must allow, in `connect-src`, the RPC, the relayer, the indexer, and the Horizon server of your configuration, and on testnet Friendbot. The passkey prompt itself is not subject to `connect-src`. A relayer of your own must answer the browser's CORS preflight for your origin and allow the `Content-Type`, `X-Client-Name`, and `X-Client-Version` request headers.

## The relying party ID is permanent

A passkey belongs to the `rpId` it was created for. A passkey created for `localhost` works only on `localhost`, and one created for `app.example.com` never works with another `rpId`. Moving the app to another domain, or from `app.example.com` to `example.com`, therefore needs new passkeys. Whether a passkey syncs depends on where the browser stores it, for example in iCloud Keychain or Google Password Manager.

## Create your first wallet

The kit is ready. Go on with [Create a wallet and send a transfer](guide.md#create-a-wallet-and-send-a-transfer) in the guide.

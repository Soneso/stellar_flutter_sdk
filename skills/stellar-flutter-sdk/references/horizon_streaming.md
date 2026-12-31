# Horizon API - Streaming

Complete guide to Horizon streaming (Server-Sent Events) with the Stellar Flutter SDK.

All code examples assume `import 'dart:async';` and `import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';`.

## Overview

Horizon supports real-time updates via Server-Sent Events (SSE). The SDK wraps SSE connections as Dart `Stream` objects that reconnect by themselves ([Reconnection Behavior](#reconnection-behavior)).

## Basic Streaming Pattern

Every streaming-capable request builder exposes a `stream()` method that returns a typed Dart `Stream`. Use `cursor("now")` to receive only new events. Always store the `StreamSubscription` to cancel later.

```dart
import 'dart:async';

// From your app: accountId (String)
final sdk = StellarSDK.TESTNET;

StreamSubscription<OperationResponse> subscription = sdk.payments
    .forAccount(accountId)
    .cursor('now')
    .stream()
    .listen((OperationResponse response) {
  if (response is PaymentOperationResponse) {
    print('Payment: ${response.amount} ${response.assetCode ?? 'XLM'} from ${response.from}');
  }
}, onError: (error) {
  print('Stream error: $error');
});

// Cancel when done to release resources
// subscription.cancel();
```

The `stream()` method returns a broadcast stream. When you cancel the last subscription, the SDK closes the connection.

## Streamable Resources

All resources except offers and the order book follow the same pattern: `sdk.<resource>[.forAccount(id)].cursor('now').stream().listen(...)`. Leave `cursor('now')` out for these two. The order book stream sends the book itself, not a list of events. `sdk.offers.forAccount(id).stream()` starts with the open offers, then delivers each new one; it does not report changes or removals.

| Builder | Response Type | Supports `forAccount()` |
|---------|--------------|------------------------|
| `sdk.ledgers` | `LedgerResponse` | No |
| `sdk.transactions` | `TransactionResponse` | Yes |
| `sdk.operations` | `OperationResponse` | Yes |
| `sdk.payments` | `OperationResponse` (type-check subclasses) | Yes |
| `sdk.effects` | `EffectResponse` | Yes |
| `sdk.offers` | `OfferResponse` | Yes (required) |
| `sdk.trades` | `TradeResponse` | Yes |
| `sdk.orderBook` | `OrderBookResponse` | No (requires `sellingAsset`/`buyingAsset`) |

### Stream Transactions (network-wide and per-account)

```dart
import 'dart:async';

// From your app: accountId (String)
final sdk = StellarSDK.TESTNET;

// All new transactions on the network
StreamSubscription<TransactionResponse> sub = sdk.transactions
    .cursor('now')
    .stream()
    .listen((TransactionResponse tx) {
  print('TX ${tx.hash}: ${tx.operationCount} ops');
}, onError: (error) {
  print('Stream error: $error');
});

// Transactions for a specific account
StreamSubscription<TransactionResponse> accountSub = sdk.transactions
    .forAccount(accountId)
    .cursor('now')
    .stream()
    .listen((TransactionResponse tx) {
  print('Account TX: ${tx.hash}');
}, onError: (error) {
  print('Stream error: $error');
});
```

### Stream Order Book

```dart
import 'dart:async';

// From your app: issuerId (String)
final sdk = StellarSDK.TESTNET;
final Asset selling = AssetTypeNative();
final Asset buying = Asset.createNonNativeAsset('USDC', issuerId);

StreamSubscription<OrderBookResponse> sub = sdk.orderBook
    .sellingAsset(selling)
    .buyingAsset(buying)
    .stream()
    .listen((OrderBookResponse book) {
  print('Bids: ${book.bids.length}, Asks: ${book.asks.length}');
}, onError: (error) {
  print('Stream error: $error');
});
```

## Cursor Management

Use `cursor("now")` for real-time events, or a saved paging token to resume from a known position:

```dart
import 'dart:async';

// From your app: accountId (String)
final sdk = StellarSDK.TESTNET;
String lastCursor = 'now'; // or load from persistent storage

StreamSubscription<OperationResponse>? subscription;

void startPaymentStream() {
  subscription = sdk.payments
      .forAccount(accountId)
      .cursor(lastCursor)
      .stream()
      .listen((OperationResponse response) {
    lastCursor = response.pagingToken;
    // Persist lastCursor to storage for crash recovery
    if (response is PaymentOperationResponse) {
      print('Payment: ${response.amount}');
    }
  }, onError: (error) {
    print('Stream error: $error');
  });
}

void stopPaymentStream() {
  subscription?.cancel();
  subscription = null;
}
```

## Reconnection Behavior

The stream never ends by itself:

1. After a dropped connection it reconnects and continues after the last event it delivered.
2. If the connection drops before the first event, it starts at your cursor again. With `cursor('now')`, it misses the events in between.
3. After a failed connection it waits 3 seconds, after repeated failures up to 30 seconds, and connects again. A 429 answer (rate limit) can ask for a longer wait, its `retryAfter`; the stream then waits that long.

Save the `pagingToken` of the last event to resume after a restart of the app, as in [Cursor Management](#cursor-management). Cancel the old subscription before you open a new stream; otherwise both deliver.

## Error Handling

`onError` receives each failed connection and each event that the SDK cannot read. The stream goes on after both. Without `onError` they surface as uncaught asynchronous errors. `error` is a `TooManyRequestsException` at the rate limit and an `ErrorResponse` with the status in `code` for other HTTP errors.

## Resource Cleanup

Always cancel stream subscriptions when no longer needed. In Flutter widgets, cancel in `dispose()`:

```dart
import 'dart:async';
import 'package:flutter/widgets.dart';

// From your app: PaymentScreen (class, a StatefulWidget with an accountId field)
class _PaymentScreenState extends State<PaymentScreen> {
  StreamSubscription<OperationResponse>? _subscription;
  final StellarSDK _sdk = StellarSDK.TESTNET;

  @override
  void initState() {
    super.initState();
    _subscription = _sdk.payments
        .forAccount(widget.accountId)
        .cursor('now')
        .stream()
        .listen(_handlePayment, onError: (error) => print('Stream error: $error'));
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink(); // the payment list UI

  void _handlePayment(OperationResponse response) {
    if (response is PaymentOperationResponse) {
      setState(() { /* update UI */ });
    }
  }

  @override
  void dispose() {
    _subscription?.cancel();
    super.dispose();
  }
}
```

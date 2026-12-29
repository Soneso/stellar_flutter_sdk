// Copyright 2020 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';
import 'package:stellar_flutter_sdk/src/asset_type_credit_alphanum.dart';
import 'package:stellar_flutter_sdk/src/asset_type_native.dart';
import 'package:stellar_flutter_sdk/src/constants/network_constants.dart';
import 'package:stellar_flutter_sdk/src/stellar_sdk.dart';
import 'package:stellar_flutter_sdk/src/util.dart';
import 'package:stellar_flutter_sdk/src/xdr/xdr_claimable_balance_id.dart';

import '../assets.dart';
import '../eventsource/decoder.dart';
import '../eventsource/event.dart';
import '../eventsource/eventsource.dart';
import '../responses/response.dart';
import '../soroban/contract_address_guard.dart';

/// Exception thrown when a request returns a non-success HTTP code.
///
/// This exception is raised when the Horizon server responds with an HTTP status
/// code indicating an error (300+). The exception contains the full HTTP response
/// for detailed error analysis.
///
/// Example:
/// ```dart
/// try {
///   var account = await sdk.accounts.account('INVALID_ID');
/// } catch (e) {
///   if (e is ErrorResponse) {
///     print('Error code: ${e.code}');
///     print('Error body: ${e.body}');
///   }
/// }
/// ```
///
/// See also:
/// - [TooManyRequestsException] for rate limit errors
class ErrorResponse implements Exception {
  http.Response response;

  /// Creates an error response exception from an HTTP response.
  ErrorResponse(this.response);

  String toString() {
    return "Error response from the server. Code: $code - Body: $body";
  }

  int get code => response.statusCode;
  String get body => response.body;
}

/// Exception thrown when the rate limit for requests to the Horizon server is exceeded.
///
/// Horizon enforces rate limits to prevent abuse. When the limit is exceeded,
/// this exception is thrown with a suggested retry-after delay in seconds.
///
/// Parameters:
/// - retryAfter: Number of seconds to wait before retrying the request, null
///   when the server names no number of seconds
///
/// Example:
/// ```dart
/// try {
///   var accounts = await sdk.accounts.forSigner(signerKey).execute();
/// } catch (e) {
///   if (e is TooManyRequestsException) {
///     print('Rate limited. Retry after: ${e.retryAfter} seconds');
///     await Future.delayed(Duration(seconds: e.retryAfter ?? 60));
///     // Retry the request
///   }
/// }
/// ```
///
/// See also:
/// - [ErrorResponse] for other HTTP errors
class TooManyRequestsException implements Exception {
  int? _retryAfter;

  /// Creates a rate limit exception with an optional retry-after delay in seconds.
  TooManyRequestsException(this._retryAfter);

  /// Returns a string representation of this instance for debugging.
  @override
  String toString() {
    return "The rate limit for the requesting IP address is over its allotted limit.";
  }

  int? get retryAfter => _retryAfter;
}

/// Interface for streaming events from Horizon server-sent events (SSE).
///
/// This interface is used in RequestBuilder stream methods to receive real-time
/// updates from the Horizon server as new records are created.
///
/// Example:
/// ```dart
/// class MyPaymentListener implements EventListener<OperationResponse> {
///   @override
///   void onEvent(OperationResponse payment) {
///     print('New payment: ${payment.id}');
///   }
/// }
///
/// sdk.payments.forAccount(accountId).stream().listen(MyPaymentListener().onEvent);
/// ```
///
/// See also:
/// - RequestBuilder stream methods for SSE connections
abstract class EventListener<T> {
  /// Called when a new event is received from the stream.
  ///
  /// Parameters:
  /// - object: The response object representing the new event
  void onEvent(T object);
}

/// Represents sorting order options for query results.
///
/// Horizon API endpoints support ordering results in ascending or descending
/// order based on the natural ordering of the resource.
///
/// Example:
/// ```dart
/// // Get transactions in descending order (newest first)
/// var transactions = await sdk.transactions
///     .order(RequestBuilderOrder.DESC)
///     .limit(10)
///     .execute();
///
/// // Get payments in ascending order (oldest first)
/// var payments = await sdk.payments
///     .order(RequestBuilderOrder.ASC)
///     .execute();
/// ```
class RequestBuilderOrder {
  final _value;
  const RequestBuilderOrder._internal(this._value);

  /// Returns a string representation of this instance for debugging.
  @override
  toString() => 'RequestBuilderOrder.$_value';

  /// Creates a request builder order with the specified sort direction value.
  RequestBuilderOrder(this._value);
  get value => this._value;

  /// Ascending order (oldest to newest).
  static const ASC = const RequestBuilderOrder._internal("asc");

  /// Descending order (newest to oldest).
  static const DESC = const RequestBuilderOrder._internal("desc");
}

/// Base class for all Horizon API request builders.
///
/// RequestBuilder provides common functionality for building and executing
/// HTTP requests to the Horizon server. It supports method chaining for
/// setting query parameters like cursor, limit, and order.
///
/// Subclasses implement specific endpoint functionality (accounts, transactions,
/// payments, etc.) while inheriting common query capabilities.
///
/// A method that puts an account id, an asset issuer, a transaction hash, or
/// a claimable balance or liquidity pool id into the request URL throws an
/// [ArgumentError] for a value that starts with `S` or `s`, the first letter
/// of a secret seed, before any request is sent, so a seed passed by mistake
/// never reaches the server. No valid value of these parameters starts with
/// that letter. Other values, such as data entry names, asset codes and
/// cursors, go to the server as given.
///
/// Example:
/// ```dart
/// // Request builders support method chaining
/// var payments = await sdk.payments
///     .forAccount(accountId)
///     .order(RequestBuilderOrder.DESC)
///     .limit(20)
///     .cursor('cursor_value')
///     .execute();
/// ```
///
/// ## Streams
///
/// A builder with a `stream()` method also delivers records as Horizon takes
/// them in. Horizon ends each connection after some records or about a minute,
/// so the stream reconnects by itself and goes on after the last record. It
/// never ends on its own. Until the first record it starts at the cursor of the
/// request again, so with the cursor `now` it can miss a record between two
/// connections. An order book has no position, so each connection delivers it
/// again.
///
/// - Each failed connection reports through `onError` of the listener: a
///   [TooManyRequestsException] for the status 429, an [ErrorResponse] for
///   another status, otherwise an exception of the HTTP client. The stream then
///   waits 3 seconds, after repeated failures up to 30, or longer when the
///   server asks for it, and connects again. An app without `onError` gets an
///   uncaught error.
/// - A record that the SDK cannot read reports through `onError` too, and the
///   next record follows.
/// - The app cancels its subscription to end the stream. An app that opens a
///   new stream cancels the old one first, otherwise both deliver.
///
/// ```dart
/// final subscription = sdk.payments
///     .forAccount(accountId)
///     .cursor('now')
///     .stream()
///     .listen(
///       (payment) => print('Payment: ${payment.id}'),
///       onError: (error) => print('The stream reconnects after: $error'),
///     );
///
/// // When the app no longer needs the payments
/// await subscription.cancel();
/// ```
///
/// See also:
/// - `AccountsRequestBuilder` for account queries
/// - `TransactionsRequestBuilder` for transaction queries
/// - `PaymentsRequestBuilder` for payment queries
abstract class RequestBuilder {
  late Uri uriBuilder;
  late http.Client httpClient;
  late List<String> _segments;
  bool _segmentsAdded = false;
  late Map<String, String> queryParameters;
  static final Map<String, String> headers = Map<String, String>.unmodifiable({
    "X-Client-Name": "stellar_flutter_sdk",
    "X-Client-Version": StellarSDK.versionNumber,
  });

  /// Creates a new RequestBuilder for Horizon API queries.
  ///
  /// Parameters:
  /// - [httpClient] HTTP client for making requests
  /// - [serverURI] Horizon server base URI
  /// - [defaultSegment] Optional default URL path segments
  ///
  /// This is a base class constructor. Subclasses implement specific
  /// endpoint builders (accounts, transactions, payments, etc.).
  RequestBuilder(
    http.Client httpClient,
    Uri serverURI,
    List<String>? defaultSegment,
  ) {
    this.httpClient = httpClient;
    uriBuilder = serverURI;
    _segments = [];
    if (defaultSegment != null) {
      this.setSegments(defaultSegment);
    }
    _segmentsAdded = false; // Allow overwriting segments
    queryParameters = {};
  }

  /// Resolves [claimableBalanceId], in any accepted spelling, to the hex of
  /// its XDR encoding: the four byte type discriminant ahead of the hash,
  /// which is the id Horizon serves.
  ///
  /// Throws [ArgumentError], naming the reason, when the id holds none of the
  /// accepted spellings.
  static String claimableBalanceIdHorizonHex(String claimableBalanceId) {
    try {
      return XdrClaimableBalanceID.forId(claimableBalanceId).paddedBalanceIdHex;
    } on FormatException catch (e) {
      throw ArgumentError(
        "invalid claimable balance id: ${keyForMessage(claimableBalanceId)} "
        "(${e.message})",
      );
    }
  }

  /// Resolves [liquidityPoolId], given as a liquidity pool strkey (L...) or as
  /// the hex of the 32 byte pool hash in either letter case, to the 64
  /// lowercase hex characters of the hash, which is the id Horizon serves.
  ///
  /// Throws [ArgumentError], naming the id and the reason, when the id holds
  /// neither spelling.
  static String liquidityPoolIdHorizonHex(String liquidityPoolId) {
    try {
      return Util.bytesToHex(
        Util.liquidityPoolIdToXdrHash(liquidityPoolId).hash,
      );
    } on FormatException catch (e) {
      throw ArgumentError(
        "invalid liquidity pool id: ${keyForMessage(liquidityPoolId)} "
        "(${e.message})",
      );
    }
  }

  /// Sets the URL path segments for this request.
  ///
  /// Replaces the default URL segments with the provided segments. Can only be
  /// called once per request builder instance.
  ///
  /// Returns this builder for method chaining.
  RequestBuilder setSegments(List<String> segments) {
    if (_segmentsAdded) {
      throw new Exception("URL segments have been already added.");
    }

    _segmentsAdded = true;
    // Remove default segments
    this._segments.clear();
    for (String segment in segments) {
      this._segments.add(segment);
    }

    return this;
  }

  /// Sets the cursor parameter for pagination.
  ///
  /// A cursor points to a specific location in a collection of resources and is
  /// used for efficient pagination. Cursors are opaque values that should not be
  /// parsed or constructed manually.
  ///
  /// Parameters:
  /// - cursor: Opaque cursor value from a previous response
  ///
  /// Returns: This builder instance for method chaining
  ///
  /// Example:
  /// ```dart
  /// // Get first page
  /// var page1 = await sdk.payments.limit(10).execute();
  ///
  /// // Get next page using cursor from previous response
  /// var page2 = await sdk.payments
  ///     .cursor(page1.records.last.pagingToken)
  ///     .limit(10)
  ///     .execute();
  /// ```
  RequestBuilder cursor(String cursor) {
    queryParameters.addAll({"cursor": cursor});
    return this;
  }

  /// Sets the maximum number of records to return.
  ///
  /// Limits the number of records returned in a single response. Different
  /// endpoints may have different default and maximum values.
  ///
  /// Parameters:
  /// - number: Maximum number of records (typically 1-200)
  ///
  /// Returns: This builder instance for method chaining
  ///
  /// Example:
  /// ```dart
  /// // Get last 50 transactions
  /// var transactions = await sdk.transactions
  ///     .order(RequestBuilderOrder.DESC)
  ///     .limit(50)
  ///     .execute();
  /// ```
  RequestBuilder limit(int number) {
    queryParameters.addAll({"limit": number.toString()});
    return this;
  }

  /// Sets the sort order for results.
  ///
  /// Controls whether results are returned in ascending (oldest first) or
  /// descending (newest first) order.
  ///
  /// Parameters:
  /// - direction: Sort order (RequestBuilderOrder.ASC or RequestBuilderOrder.DESC)
  ///
  /// Returns: This builder instance for method chaining
  ///
  /// Example:
  /// ```dart
  /// // Get newest payments first
  /// var payments = await sdk.payments
  ///     .order(RequestBuilderOrder.DESC)
  ///     .execute();
  /// ```
  ///
  /// See also:
  /// - [RequestBuilderOrder] for available sort directions
  RequestBuilder order(RequestBuilderOrder direction) {
    queryParameters.addAll({"order": direction.value});
    return this;
  }

  /// Constructs the complete URI for the API request.
  ///
  /// Combines the base server URI with path segments and query parameters.
  /// The segments go below the path of the server URI, whose encoding stays as
  /// it is. A slash at the end of that path makes no empty segment.
  /// Returns the fully constructed URI ready for HTTP execution.
  Uri buildUri() {
    Uri build = uriBuilder;

    if (_segments.length > 0) {
      // As text, because pathSegments decodes. One slash at each end goes, which
      // at the start also drops the extra slash of a path like //v1.
      final serverPath = build.path.replaceAll(RegExp(r'^/|/$'), '');
      final endpointPath = Uri(pathSegments: _segments).path;
      build = build.replace(
        path: serverPath.isEmpty ? endpointPath : '$serverPath/$endpointPath',
      );
    }
    if (queryParameters.length > 0) {
      build = build.replace(
        queryParameters: {...build.queryParameters, ...queryParameters},
      );
    }

    return build;
  }

  /// Encodes an asset to its string representation for API requests.
  ///
  /// Returns "native" for XLM or "CODE:ISSUER_ID" for credit assets.
  String encodeAsset(Asset asset) {
    checkAssetIssuerNotSecretSeed(asset, 'asset');
    if (asset is AssetTypeNative) {
      return Asset.TYPE_NATIVE;
    } else if (asset is AssetTypeCreditAlphaNum) {
      AssetTypeCreditAlphaNum creditAsset = asset;
      return creditAsset.code + ":" + creditAsset.issuerId;
    } else {
      throw Exception("unsupported asset " + asset.type);
    }
  }

  /// Encodes a list of assets to comma-separated string for API requests.
  ///
  /// Returns a comma-separated string of encoded assets.
  String encodeAssets(List<Asset> assets) {
    List<String> encodedAssets = [];
    for (Asset next in assets) {
      encodedAssets.add(encodeAsset(next));
    }
    return encodedAssets.join(",");
  }

  /// Executes a GET request to [uri] and converts the JSON response to [T].
  ///
  /// [T] must be a response type known to [ResponseConverter], either a
  /// single response object (e.g. `TransactionResponse`) or a page of
  /// records (e.g. `Page<TransactionResponse>`).
  ///
  /// Throws:
  /// - [TooManyRequestsException] When HTTP status is 429
  /// - [ErrorResponse] When HTTP status is 300 or higher
  static Future<T> requestExecute<T>(http.Client httpClient, Uri uri) async {
    ResponseHandler<T> responseHandler = ResponseHandler<T>(TypeToken<T>());

    return await httpClient.get(uri, headers: headers).then((response) {
      return responseHandler.handleResponse(response);
    });
  }

  /// Opens a stream of Server-Sent Events on the URI built by this builder
  /// and emits one [T] per received record, parsed with [fromJson].
  ///
  /// The class comment of [RequestBuilder] describes the stream. All its
  /// listeners share one connection. The first listener after a cancel of the
  /// last one starts again at the cursor of this builder.
  @protected
  Stream<T> streamEvents<T>(T Function(dynamic json) fromJson) {
    late _StreamSession<T> session;
    late final StreamController<T> records;
    records = StreamController.broadcast(
      onListen: () {
        session = _StreamSession(httpClient, buildUri(), fromJson, records);
        session.connect();
      },
      onCancel: () => session.end(),
    );
    return records.stream;
  }
}

/// The work of [RequestBuilder.streamEvents] between the first listener and the
/// cancel of the last one. It holds one connection at a time.
class _StreamSession<T> {
  static const _firstRetrySeconds = 3;
  static const _longestRetrySeconds = 30;

  final http.Client _client;
  final Uri _url;
  final T Function(dynamic json) _fromJson;
  final EventSink<T> _records;

  String? _lastEventId;
  int _retrySeconds = _firstRetrySeconds;
  StreamSubscription<Object>? _response;
  Timer? _retry;
  bool _ended = false;

  _StreamSession(this._client, this._url, this._fromJson, this._records);

  /// Opens the next connection, which goes on after the last record.
  Future<void> connect() async {
    final http.StreamedResponse response;
    try {
      response = await requestEvents(_client, _url, lastEventId: _lastEventId);
    } catch (error, stackTrace) {
      if (!_ended) {
        _handleFailure(error, stackTrace);
      }
      return;
    }

    if (_ended) {
      // Only a subscription can cancel a response.
      _response = response.stream.listen(null);
      _cancelResponse();
    } else if (response.statusCode == 200) {
      _response = response.stream
          .transform(const EventSourceDecoder())
          .listen(
            _handleEvent,
            onError: _handleFailure,
            onDone: () => _handleFailure(
              http.ClientException(
                'The stream ended without a "close" event',
                _url,
              ),
            ),
          );
    } else {
      _readRefusal(response);
    }
  }

  /// Ends the session. The answer to a request under way is canceled when it
  /// arrives.
  void end() {
    _ended = true;
    _retry?.cancel();
    _cancelResponse();
  }

  void _handleEvent(Event event) {
    switch (event.event) {
      case "open":
        // Horizon sends it on every connection, so the delay stays as it is.
        break;
      case "close":
        _retrySeconds = _firstRetrySeconds;
        _cancelResponse();
        connect();
      case "error":
        _handleFailure(http.ClientException(event.data, _url));
      default:
        _retrySeconds = _firstRetrySeconds;
        // Before the conversion, because a record that fails there would fail
        // again on the next connection.
        _lastEventId = event.id ?? _lastEventId;
        try {
          _records.add(_fromJson(json.decode(event.data)));
        } catch (error, stackTrace) {
          _records.addError(error, stackTrace);
        }
    }
  }

  /// Reads the body of a [response] with an error status. The status has
  /// already decided the attempt, so a body that breaks off is reported with
  /// what has arrived of it.
  void _readRefusal(http.StreamedResponse response) {
    final body = <int>[];
    void report() => _handleFailure(
      _exceptionFor(
        http.Response.bytes(
          body,
          response.statusCode,
          request: response.request,
          headers: response.headers,
          isRedirect: response.isRedirect,
          persistentConnection: response.persistentConnection,
          reasonPhrase: response.reasonPhrase,
        ),
      ),
    );
    _response = response.stream.listen(
      body.addAll,
      onError: (_) => report(),
      onDone: report,
    );
  }

  /// Reports the [error] that ended an attempt and plans the next one.
  void _handleFailure(Object error, [StackTrace? stackTrace]) {
    _cancelResponse();
    _records.addError(error, stackTrace);
    final requestedSeconds = error is TooManyRequestsException
        ? error.retryAfter ?? 0
        : 0;
    _retry = Timer(
      Duration(seconds: max(_retrySeconds, requestedSeconds)),
      connect,
    );
    _retrySeconds = min(_retrySeconds * 2, _longestRetrySeconds);
  }

  /// Cancels the response, and through it the connection. A failure of that
  /// concerns no listener.
  void _cancelResponse() => _response?.cancel().ignore();
}

/// The exception for a [response] with an error status.
Exception _exceptionFor(http.Response response) {
  if (response.statusCode != NetworkConstants.HTTP_TOO_MANY_REQUESTS) {
    return ErrorResponse(response);
  }
  // The header can hold a date in place of the seconds.
  return TooManyRequestsException(
    int.tryParse(response.headers["retry-after"] ?? ""),
  );
}

/// Handles HTTP responses from Horizon and converts them to typed objects.
///
/// This class processes HTTP responses, checks for errors, and deserializes
/// JSON data into strongly-typed response objects. It handles rate limiting,
/// error responses, and type conversion.
///
/// Type Parameters:
/// - T: The expected response type
///
/// Throws:
/// - [TooManyRequestsException] When rate limit is exceeded (HTTP 429)
/// - [ErrorResponse] When server returns an error status (HTTP 300+)
///
/// Example usage is typically internal to request builders:
/// ```dart
/// ResponseHandler<AccountResponse> handler =
///     ResponseHandler<AccountResponse>(TypeToken<AccountResponse>());
/// var account = handler.handleResponse(httpResponse);
/// ```
class ResponseHandler<T> {
  late TypeToken<T> _type;

  /// Creates a response handler for converting HTTP responses to typed objects.
  ResponseHandler(TypeToken<T> type) {
    this._type = type;
  }

  /// Processes an HTTP response and converts it to the expected type.
  ///
  /// Parameters:
  /// - response: The HTTP response from the Horizon server
  ///
  /// Returns: Typed response object
  ///
  /// Throws:
  /// - [TooManyRequestsException] When HTTP status is 429
  /// - [ErrorResponse] When HTTP status is 300 or higher
  T handleResponse(final http.Response response) {
    if (response.statusCode >= NetworkConstants.HTTP_ERROR_STATUS_THRESHOLD) {
      throw _exceptionFor(response);
    }

    T object = ResponseConverter.fromJson<T>(json.decode(response.body));
    if (object is Response) {
      object.setHeaders(response.headers);
    }
    if (object is TypedResponse) {
      object.setType(_type);
    }
    return object;
  }
}

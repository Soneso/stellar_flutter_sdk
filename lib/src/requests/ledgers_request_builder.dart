// Copyright 2020 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:http/http.dart' as http;

import '../responses/ledger_response.dart';
import '../responses/response.dart';
import 'request_builder.dart';

/// Builds requests to query ledgers from Horizon.
///
/// Ledgers represent the state of the Stellar network at a specific point in time.
/// Each ledger contains all transactions, operations, and effects that occurred
/// during that ledger's close time. Ledgers close approximately every 5 seconds.
///
/// This builder supports retrieving individual ledgers by sequence number,
/// querying all ledgers with pagination, and streaming new ledgers as they close
/// via Server-Sent Events.
///
/// Example:
/// ```dart
/// // Get a specific ledger by sequence number
/// final ledger = await sdk.ledgers.ledger(12345);
/// print('Ledger hash: ${ledger.hash}');
///
/// // Get recent ledgers
/// final ledgers = await sdk.ledgers
///     .order(RequestBuilderOrder.DESC)
///     .limit(10)
///     .execute();
///
/// // Stream new ledgers as they close
/// sdk.ledgers
///     .cursor('now')
///     .stream()
///     .listen((ledger) {
///       print('New ledger: ${ledger.sequence}');
///     });
/// ```
///
/// See also:
/// - [Stellar developer docs](https://developers.stellar.org)
/// - [LedgerResponse] for response structure
class LedgersRequestBuilder extends RequestBuilder {
  /// Creates a LedgersRequestBuilder for querying ledger information from Horizon.
  ///
  /// This constructor is typically called internally by the SDK. Use [StellarSDK.ledgers]
  /// to access ledger query functionality.
  ///
  /// Parameters:
  /// - [httpClient] HTTP client for making requests to Horizon
  /// - [serverURI] Base URI of the Horizon server
  LedgersRequestBuilder(http.Client httpClient, Uri serverURI)
    : super(httpClient, serverURI, ["ledgers"]);

  /// Requests specific uri and returns LedgerResponse.
  /// This method is helpful for getting the links.
  Future<LedgerResponse> ledgerURI(Uri uri) async {
    return RequestBuilder.requestExecute<LedgerResponse>(httpClient, uri);
  }

  /// Provides information on a specific ledger given by [ledgerSeq].
  /// See: [Stellar developer docs](https://developers.stellar.org)
  Future<LedgerResponse> ledger(int ledgerSeq) {
    this.setSegments(["ledgers", ledgerSeq.toString()]);
    return this.ledgerURI(this.buildUri());
  }

  /// Requests specific uri and returns Page of LedgerResponse.
  /// This method is helpful for getting the next set of results.
  static Future<Page<LedgerResponse>> requestExecute(
    http.Client httpClient,
    Uri uri,
  ) async {
    return RequestBuilder.requestExecute<Page<LedgerResponse>>(httpClient, uri);
  }

  /// Allows to stream SSE events from horizon.
  /// Certain endpoints in Horizon can be called in streaming mode using Server-Sent Events.
  /// Delivers new records as they arrive.
  ///
  /// See also:
  /// - [RequestBuilder] for how a stream reconnects and reports errors
  /// - [Stellar developer docs](https://developers.stellar.org)
  Stream<LedgerResponse> stream() {
    return streamEvents<LedgerResponse>(
      (json) => LedgerResponse.fromJson(json),
    );
  }

  /// Build and execute the request.
  ///
  /// Returns a [Page] of [LedgerResponse] objects containing the requested ledgers
  /// and pagination links for navigating through result sets.
  ///
  /// Example:
  /// ```dart
  /// final page = await sdk.ledgers.order(RequestBuilderOrder.DESC).limit(20).execute();
  /// for (var ledger in page.records) {
  ///   print('Ledger ${ledger.sequence}: ${ledger.transactionCount} transactions');
  /// }
  /// ```
  Future<Page<LedgerResponse>> execute() {
    return LedgersRequestBuilder.requestExecute(
      this.httpClient,
      this.buildUri(),
    );
  }

  /// Sets the cursor for pagination to start returning records from a specific point.
  /// Returns this builder for method chaining.
  @override
  LedgersRequestBuilder cursor(String token) {
    super.cursor(token);
    return this;
  }

  /// Sets the maximum number of records to return in a single page.
  /// Returns this builder for method chaining.
  @override
  LedgersRequestBuilder limit(int number) {
    super.limit(number);
    return this;
  }

  /// Sets the sort order for returned records (ascending or descending).
  /// Returns this builder for method chaining.
  @override
  LedgersRequestBuilder order(RequestBuilderOrder direction) {
    super.order(direction);
    return this;
  }
}

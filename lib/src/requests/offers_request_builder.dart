// Copyright 2020 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:http/http.dart' as http;

import '../asset_type_credit_alphanum.dart';
import '../assets.dart';
import '../responses/offer_response.dart';
import '../responses/response.dart';
import '../soroban/contract_address_guard.dart';
import 'request_builder.dart';
import 'trades_request_builder.dart';

/// Builds requests to query offers from Horizon.
///
/// Offers represent orders placed on the Stellar Decentralized Exchange (DEX).
/// Each offer specifies an amount of an asset to buy or sell at a specific price.
/// Offers remain open until they are filled, canceled, or the account no longer
/// has sufficient funds.
///
/// This builder supports filtering offers by account, seller, buying/selling assets,
/// and sponsor. It also supports streaming the offers of an account via
/// Server-Sent Events and pagination through result sets.
///
/// Example:
/// ```dart
/// // Get all offers for an account
/// final offers = await sdk.offers
///     .forAccount('GCDNJUBQSX7AJWLJACMJ7I4BC3Z47BQUTMHEICZLE6MU4KQBRYG5JY6B')
///     .execute();
///
/// // Get offers buying a specific asset
/// final buyOffers = await sdk.offers
///     .forBuyingAsset(Asset.createNonNativeAsset('USD', issuerId))
///     .limit(20)
///     .execute();
///
/// // Stream the open offers of an account, then its new ones
/// sdk.offers
///     .forAccount('GCDNJUBQSX7AJWLJACMJ7I4BC3Z47BQUTMHEICZLE6MU4KQBRYG5JY6B')
///     .stream()
///     .listen((offer) {
///       print('Offer: ${offer.amount} @ ${offer.price}');
///     });
/// ```
///
/// See also:
/// - [Stellar developer docs](https://developers.stellar.org)
/// - [OfferResponse] for response structure
class OffersRequestBuilder extends RequestBuilder {
  /// Creates an OffersRequestBuilder for querying offers from Horizon.
  ///
  /// This constructor is typically called internally by the SDK. Use [StellarSDK.offers]
  /// to access offer query functionality.
  ///
  /// Parameters:
  /// - [httpClient] HTTP client for making requests to Horizon
  /// - [serverURI] Base URI of the Horizon server
  OffersRequestBuilder(http.Client httpClient, Uri serverURI)
    : super(httpClient, serverURI, ["offers"]);

  /// Requests specific [uri] and returns OfferResponse.
  /// This method is helpful for getting the links.
  Future<OfferResponse> offersURI(Uri uri) async {
    return RequestBuilder.requestExecute<OfferResponse>(httpClient, uri);
  }

  /// The offer details endpoint provides information on a single offer given by [offerId].
  /// See: [Stellar developer docs](https://developers.stellar.org)
  Future<OfferResponse> offer(String offerId) {
    this.setSegments(["offers", offerId]);
    return this.offersURI(this.buildUri());
  }

  /// Returns all offers a given account has currently open.
  /// See: [Stellar developer docs](https://developers.stellar.org)
  OffersRequestBuilder forAccount(String accountId) {
    checkNotSecretSeed(accountId, 'accountId');
    this.setSegments(["accounts", accountId, "offers"]);
    return this;
  }

  /// Returns all offers where the given account is the seller.
  /// See [Stellar developer docs](https://developers.stellar.org)
  OffersRequestBuilder forSeller(String seller) {
    checkNotSecretSeed(seller, 'seller');
    queryParameters.addAll({"seller": seller});
    return this;
  }

  /// Returns all offers buying an [asset].
  /// See [Stellar developer docs](https://developers.stellar.org)
  OffersRequestBuilder forBuyingAsset(Asset asset) {
    checkAssetIssuerNotSecretSeed(asset, 'asset');
    queryParameters.addAll({"buying_asset_type": asset.type});
    if (asset is AssetTypeCreditAlphaNum) {
      AssetTypeCreditAlphaNum creditAlphaNumAsset = asset;
      queryParameters.addAll({"buying_asset_code": creditAlphaNumAsset.code});
      queryParameters.addAll({
        "buying_asset_issuer": creditAlphaNumAsset.issuerId,
      });
    }
    return this;
  }

  /// Returns all selling buying an [asset].
  /// See [Stellar developer docs](https://developers.stellar.org)
  OffersRequestBuilder forSellingAsset(Asset asset) {
    checkAssetIssuerNotSecretSeed(asset, 'asset');
    queryParameters.addAll({"selling_asset_type": asset.type});
    if (asset is AssetTypeCreditAlphaNum) {
      AssetTypeCreditAlphaNum creditAlphaNumAsset = asset;
      queryParameters.addAll({"selling_asset_code": creditAlphaNumAsset.code});
      queryParameters.addAll({
        "selling_asset_issuer": creditAlphaNumAsset.issuerId,
      });
    }
    return this;
  }

  /// Returns all offers sponsored by a given sponsor.
  /// See [Stellar developer docs](https://developers.stellar.org)
  OffersRequestBuilder forSponsor(String sponsorAccountId) {
    checkNotSecretSeed(sponsorAccountId, 'sponsorAccountId');
    queryParameters.addAll({"sponsor": sponsorAccountId});
    return this;
  }

  /// Returns all trades for a specific offer by [offerId].
  /// This method returns a TradesRequestBuilder instance configured to fetch trades
  /// for the specified offer using the /offers/{offer_id}/trades endpoint.
  /// See [Stellar developer docs](https://developers.stellar.org)
  TradesRequestBuilder trades(String offerId) {
    TradesRequestBuilder builder = TradesRequestBuilder(httpClient, uriBuilder);
    builder.setSegments(["offers", offerId, "trades"]);
    return builder;
  }

  /// Requests specific uri and returns Page of OfferResponse.
  /// This method is helpful for getting the next set of results.
  static Future<Page<OfferResponse>> requestExecute(
    http.Client httpClient,
    Uri uri,
  ) async {
    return RequestBuilder.requestExecute<Page<OfferResponse>>(httpClient, uri);
  }

  /// Streams the open offers of an account, then its new ones.
  ///
  /// Only `offers.forAccount(accountId).stream()` works. Horizon does not
  /// stream the list of all offers, so it refuses every other selection of this
  /// builder with the status 406, which the listener gets as an
  /// [ErrorResponse].
  ///
  /// The stream does not tell when an offer it has delivered changes or goes
  /// away; an app asks for the offers again to learn that. With the cursor
  /// `now` it usually delivers nothing, because the position in this stream is
  /// the offer ID and `now` stands for a position among the transactions.
  ///
  /// See also:
  /// - [RequestBuilder] for how a stream reconnects and reports errors
  /// - [Stellar developer docs](https://developers.stellar.org)
  Stream<OfferResponse> stream() {
    return streamEvents<OfferResponse>((json) => OfferResponse.fromJson(json));
  }

  /// Build and execute the request.
  ///
  /// Returns a [Page] of [OfferResponse] objects containing the requested offers
  /// and pagination links for navigating through result sets.
  ///
  /// Example:
  /// ```dart
  /// final page = await sdk.offers.forAccount('account_id').execute();
  /// for (var offer in page.records) {
  ///   print('Offer ${offer.id}: Selling ${offer.selling.assetCode} for ${offer.buying.assetCode}');
  ///   print('Price: ${offer.price}, Amount: ${offer.amount}');
  /// }
  /// ```
  Future<Page<OfferResponse>> execute() {
    return OffersRequestBuilder.requestExecute(
      this.httpClient,
      this.buildUri(),
    );
  }

  /// Sets the cursor for pagination to start returning records from a specific point.
  /// Returns this builder for method chaining.
  @override
  OffersRequestBuilder cursor(String token) {
    super.cursor(token);
    return this;
  }

  /// Sets the maximum number of records to return in a single page.
  /// Returns this builder for method chaining.
  @override
  OffersRequestBuilder limit(int number) {
    super.limit(number);
    return this;
  }

  /// Sets the sort order for returned records (ascending or descending).
  /// Returns this builder for method chaining.
  @override
  OffersRequestBuilder order(RequestBuilderOrder direction) {
    super.order(direction);
    return this;
  }
}

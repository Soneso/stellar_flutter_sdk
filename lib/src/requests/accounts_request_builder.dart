// Copyright 2020 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:http/http.dart' as http;

import '../assets.dart';
import '../responses/account_response.dart';
import '../responses/account_data_response.dart';
import '../responses/response.dart';
import '../soroban/contract_address_guard.dart';
import 'request_builder.dart';

/// Builder for requests to the accounts endpoint.
///
/// AccountsRequestBuilder provides methods for querying account information
/// from the Horizon server. It supports filtering by signer, asset, sponsor,
/// and liquidity pool, as well as retrieving individual account details and
/// account data entries.
///
/// Example:
/// ```dart
/// // Get a specific account
/// var account = await sdk.accounts.account(accountId);
///
/// // Get accounts that trust a specific asset
/// var accounts = await sdk.accounts
///     .forAsset(asset)
///     .limit(20)
///     .execute();
///
/// // Get accounts with a specific signer
/// var signerAccounts = await sdk.accounts
///     .forSigner(signerAccountId)
///     .execute();
/// ```
///
/// Horizon does not stream lists of accounts. An app follows an account with
/// `sdk.payments.forAccount(accountId).stream()` or
/// `sdk.effects.forAccount(accountId).stream()`.
///
/// See also:
/// - [Stellar developer docs](https://developers.stellar.org)
class AccountsRequestBuilder extends RequestBuilder {
  static const String ASSET_PARAMETER_NAME = "asset";
  static const String SIGNER_PARAMETER_NAME = "signer";
  static const String SPONSOR_PARAMETER_NAME = "sponsor";
  static const String LIQUIDITY_POOL_PARAMETER_NAME = "liquidity_pool";

  /// Creates an AccountsRequestBuilder for querying account information from Horizon.
  ///
  /// This constructor is typically called internally by the SDK. Use [StellarSDK.accounts]
  /// to access account query functionality.
  ///
  /// Parameters:
  /// - [httpClient] HTTP client for making requests to Horizon
  /// - [serverURI] Base URI of the Horizon server
  AccountsRequestBuilder(http.Client httpClient, Uri serverURI)
    : super(httpClient, serverURI, ["accounts"]);

  /// Requests specific [uri] and returns AccountResponse.
  /// This method is helpful for getting the links.
  Future<AccountResponse> accountURI(Uri uri) async {
    return RequestBuilder.requestExecute<AccountResponse>(httpClient, uri);
  }

  /// Retrieves detailed information about a specific account.
  ///
  /// Parameters:
  /// - accountId: The public key of the account to retrieve
  ///
  /// Returns: AccountResponse containing account details
  ///
  /// Example:
  /// ```dart
  /// var account = await sdk.accounts.account(
  ///   'GCDNJUBQSX7AJWLJACMJ7I4BC3Z47BQUTMHEICZLE6MU4KQBRYG5JY6B'
  /// );
  /// print('Sequence number: ${account.sequenceNumber}');
  /// print('Native balance: ${account.balances[0].balance}');
  /// ```
  ///
  /// See also:
  /// - [AccountResponse] for response structure
  /// - [Stellar developer docs](https://developers.stellar.org)
  Future<AccountResponse> account(String accountId) {
    checkNotSecretSeed(accountId, 'accountId');
    this.setSegments(["accounts", accountId]);
    return this.accountURI(this.buildUri());
  }

  /// Retrieves a specific data entry for an account.
  ///
  /// Accounts can store arbitrary key-value data. This method retrieves
  /// the value for a specific key.
  ///
  /// Parameters:
  /// - accountId: The public key of the account
  /// - key: The data entry key to retrieve
  ///
  /// Returns: AccountDataResponse containing the data value
  ///
  /// Example:
  /// ```dart
  /// var data = await sdk.accounts.accountData(accountId, 'my_key');
  /// print('Data value: ${data.valueDecoded}');
  /// ```
  ///
  /// See also:
  /// - [AccountDataResponse] for response structure
  /// - [Stellar developer docs](https://developers.stellar.org)
  Future<AccountDataResponse> accountData(String accountId, String key) async {
    checkNotSecretSeed(accountId, 'accountId');
    this.setSegments(["accounts", accountId, "data", key]);
    return RequestBuilder.requestExecute<AccountDataResponse>(
      httpClient,
      this.buildUri(),
    );
  }

  /// Filters accounts by signer.
  ///
  /// Returns all accounts that have the specified account as a signer.
  ///
  /// Parameters:
  /// - signerAccountId: Public key of the signer to filter by
  ///
  /// Returns: This builder instance for method chaining
  ///
  /// Throws:
  /// - Exception: If forAsset was already called (cannot combine filters)
  ///
  /// Example:
  /// ```dart
  /// var accounts = await sdk.accounts
  ///     .forSigner('GCDNJUBQSX7AJWLJACMJ7I4BC3Z47BQUTMHEICZLE6MU4KQBRYG5JY6B')
  ///     .execute();
  /// ```
  ///
  /// See also:
  /// - [Stellar developer docs](https://developers.stellar.org)
  AccountsRequestBuilder forSigner(String signerAccountId) {
    checkNotSecretSeed(signerAccountId, 'signerAccountId');
    if (queryParameters.containsKey(ASSET_PARAMETER_NAME)) {
      throw new Exception("cannot set both signer and asset");
    }
    queryParameters.addAll({SIGNER_PARAMETER_NAME: signerAccountId});
    return this;
  }

  /// Filters accounts by sponsor.
  ///
  /// Returns all accounts sponsored by the specified account. This includes
  /// accounts whose creation was sponsored and accounts with sponsored reserves.
  ///
  /// Parameters:
  /// - sponsorAccountId: Public key of the sponsor to filter by
  ///
  /// Returns: This builder instance for method chaining
  ///
  /// Example:
  /// ```dart
  /// var accounts = await sdk.accounts
  ///     .forSponsor('GCDNJUBQSX7AJWLJACMJ7I4BC3Z47BQUTMHEICZLE6MU4KQBRYG5JY6B')
  ///     .execute();
  /// ```
  ///
  /// See also:
  /// - [Stellar developer docs](https://developers.stellar.org)
  AccountsRequestBuilder forSponsor(String sponsorAccountId) {
    checkNotSecretSeed(sponsorAccountId, 'sponsorAccountId');
    queryParameters.addAll({SPONSOR_PARAMETER_NAME: sponsorAccountId});
    return this;
  }

  /// Filters accounts by asset trustline.
  ///
  /// Returns all accounts that hold a trustline for the specified asset.
  ///
  /// Parameters:
  /// - asset: The asset to filter by
  ///
  /// Returns: This builder instance for method chaining
  ///
  /// Throws:
  /// - Exception: If forSigner was already called (cannot combine filters)
  ///
  /// Example:
  /// ```dart
  /// var asset = AssetTypeCreditAlphaNum4('USD', issuerId);
  /// var accounts = await sdk.accounts
  ///     .forAsset(asset)
  ///     .limit(50)
  ///     .execute();
  /// ```
  ///
  /// See also:
  /// - [Stellar developer docs](https://developers.stellar.org)
  AccountsRequestBuilder forAsset(Asset asset) {
    if (queryParameters.containsKey(SIGNER_PARAMETER_NAME)) {
      throw new Exception("cannot set both signer and asset");
    }
    queryParameters.addAll({ASSET_PARAMETER_NAME: encodeAsset(asset)});
    return this;
  }

  /// Filters accounts by liquidity pool participation.
  ///
  /// Returns all accounts that have a balance in the specified liquidity pool.
  ///
  /// Parameters:
  /// - poolId: Liquidity pool ID (hex string or L-prefixed)
  ///
  /// Returns: This builder instance for method chaining
  ///
  /// Example:
  /// ```dart
  /// var accounts = await sdk.accounts
  ///     .forLiquidityPool(liquidityPoolId)
  ///     .execute();
  /// ```
  ///
  /// Throws [ArgumentError] if the id is neither a liquidity pool strkey (L...)
  /// nor the hex of a 32 byte pool hash.
  AccountsRequestBuilder forLiquidityPool(String poolId) {
    final id = RequestBuilder.liquidityPoolIdHorizonHex(poolId);
    queryParameters.addAll({LIQUIDITY_POOL_PARAMETER_NAME: id});
    return this;
  }

  /// Requests specific uri and returns Page of AccountResponse.
  /// This method is helpful for getting the next set of results.
  static Future<Page<AccountResponse>> requestExecute(
    http.Client httpClient,
    Uri uri,
  ) async {
    return RequestBuilder.requestExecute<Page<AccountResponse>>(
      httpClient,
      uri,
    );
  }

  /// Opens a stream on the accounts this builder selects.
  ///
  /// Horizon does not stream lists of accounts, and no filter of this builder
  /// reaches an endpoint that it streams. It refuses each connection with the
  /// status 406, which the listener gets as an [ErrorResponse].
  ///
  /// To follow an account, stream its payments or its effects:
  /// ```dart
  /// sdk.payments.forAccount(accountId).stream().listen((payment) {
  ///   print('Payment: ${payment.id}');
  /// });
  ///
  /// sdk.effects.forAccount(accountId).stream().listen((effect) {
  ///   print('Effect: ${effect.type}');
  /// });
  /// ```
  ///
  /// See also:
  /// - [RequestBuilder] for how a stream reconnects and reports errors
  /// - [Stellar developer docs](https://developers.stellar.org)
  Stream<AccountResponse> stream() {
    return streamEvents<AccountResponse>(
      (json) => AccountResponse.fromJson(json),
    );
  }

  /// Builds and executes the request.
  ///
  /// Returns: Page of AccountResponse objects
  ///
  /// Example:
  /// ```dart
  /// var page = await sdk.accounts
  ///     .forAsset(asset)
  ///     .limit(20)
  ///     .execute();
  ///
  /// for (var account in page.records) {
  ///   print('Account: ${account.id}');
  /// }
  /// ```
  Future<Page<AccountResponse>> execute() {
    return AccountsRequestBuilder.requestExecute(
      this.httpClient,
      this.buildUri(),
    );
  }

  /// Sets the cursor for pagination.
  ///
  /// Returns this builder for method chaining.
  @override
  AccountsRequestBuilder cursor(String token) {
    super.cursor(token);
    return this;
  }

  /// Sets the maximum number of accounts to return.
  ///
  /// Returns this builder for method chaining.
  @override
  AccountsRequestBuilder limit(int number) {
    super.limit(number);
    return this;
  }

  /// Sets the order of returned accounts.
  ///
  /// Returns this builder for method chaining.
  @override
  AccountsRequestBuilder order(RequestBuilderOrder direction) {
    super.order(direction);
    return this;
  }
}

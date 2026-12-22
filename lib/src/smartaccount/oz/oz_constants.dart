// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

/// Configuration defaults and contract limits for OpenZeppelin smart-account
/// operations.
///
/// These constants tune timeouts, identification headers, and on-chain
/// contract limits used by the OpenZeppelin smart-account managers.
class OZConstants {
  OZConstants._(); // coverage:ignore-line

  /// Default session expiry in milliseconds (7 days).
  static const int defaultSessionExpiryMs = 604800000;

  /// Default HTTP timeout for indexer requests in milliseconds (10 seconds).
  static const int defaultIndexerTimeoutMs = 10000;

  /// Default HTTP timeout for relayer requests in milliseconds (6 minutes).
  static const int defaultRelayerTimeoutMs = 360000;

  /// XLM amount kept back in the temporary funding account, in addition to the
  /// simulated fee of the transfer, when transferring Friendbot funds to a
  /// smart-account wallet. It covers the account's minimum balance of 1 XLM and
  /// a higher fee in the second simulation.
  static const int friendbotReserveXlm = 5;

  /// Interval in milliseconds between successive Soroban RPC visibility polls.
  /// The RPC simulation endpoint can lag the rest of the network by one or
  /// more ledger closes, so the SDK polls until a target ledger entry is
  /// visible to the RPC before simulating against it. Shared by the
  /// post-Friendbot account-entry wait and the post-deploy contract-instance
  /// wait.
  static const int rpcVisibilityPollIntervalMs = 1500;

  /// Overall timeout in seconds for a Soroban RPC visibility poll. When the
  /// target ledger entry (a freshly funded account or a freshly deployed
  /// contract instance) does not become visible to the RPC within this budget
  /// the flow fails with a clear error rather than the opaque "entry is
  /// missing" contract error from simulation.
  static const int rpcVisibilityTimeoutSeconds = 45;

  /// Default timeout for transaction submission and polling in seconds.
  static const int defaultTimeoutSeconds = 30;

  /// Maximum signers per context rule (OpenZeppelin contract limit).
  static const int maxSigners = 15;

  /// Maximum policies per context rule (OpenZeppelin contract limit).
  static const int maxPolicies = 5;

  /// Maximum context rule name length in UTF-8 bytes (OpenZeppelin contract
  /// limit).
  static const int maxNameSize = 20;

  /// Maximum external signer key data length in bytes (OpenZeppelin contract
  /// limit).
  static const int maxExternalKeySize = 256;

  /// HTTP header identifying the SDK name sent with relayer requests. Not
  /// sent to the indexer: custom headers force a CORS preflight in browsers,
  /// and indexer providers only allowlist standard headers.
  static const String clientNameHeader = 'X-Client-Name';

  /// HTTP header identifying the SDK version sent with relayer requests.
  static const String clientVersionHeader = 'X-Client-Version';

  /// SDK name sent in client-identification headers. Identifies this SDK to
  /// the relayer service.
  static const String clientName = 'flutter-stellar-sdk';

  /// Maximum size in bytes of an indexer HTTP response body. Responses
  /// larger than this are rejected to protect the host process from
  /// memory-exhaustion by a hostile or misbehaving server. The cap is
  /// generous enough to fit any realistic contract-details payload (1 MiB).
  static const int maxIndexerResponseBytes = 1 * 1024 * 1024;

  /// Maximum size in bytes of a relayer HTTP response body. The relayer
  /// only ever returns a short JSON envelope so a tighter cap is
  /// appropriate (256 KiB).
  static const int maxRelayerResponseBytes = 256 * 1024;

  /// Maximum connect-timeout enforced on indexer requests, in milliseconds.
  ///
  /// Connect timeouts are capped independently of the overall request
  /// timeout so a long polling default cannot translate into a
  /// pathologically long TCP/TLS handshake wait.
  static const int maxIndexerConnectTimeoutMs = 10000;

  /// Maximum connect-timeout enforced on relayer requests, in milliseconds.
  ///
  /// Connect timeouts are capped independently of the overall request
  /// timeout so a long submission default cannot translate into a
  /// pathologically long TCP/TLS handshake wait.
  static const int maxRelayerConnectTimeoutMs = 30000;
}

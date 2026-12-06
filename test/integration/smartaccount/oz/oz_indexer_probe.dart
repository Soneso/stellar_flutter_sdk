// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:io';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

/// Identifies this probe's deadline so unrelated timeouts still fail the test.
class IndexerProbeDeadline implements Exception {
  const IndexerProbeDeadline();
}

/// Returns an unreachable cause, null for any HTTP status, or throws unchanged.
String? classifyIndexerProbeOutcome(Object outcome, [StackTrace? stack]) {
  if (outcome is int) return null;
  if (outcome is IndexerProbeDeadline) return 'no response headers after 5 s';
  if (outcome is SocketException) return outcome.toString();
  Error.throwWithStackTrace(outcome, stack ?? StackTrace.current);
}

/// Probes the SDK's default testnet indexer once and returns a skip reason.
Future<String?> probeTestnetIndexer() async {
  final uri = Uri.parse(
    OZIndexerClient.getDefaultUrl(Network.TESTNET.networkPassphrase)!,
  );
  final client = HttpClient();
  try {
    Object outcome;
    try {
      outcome = await client
          .getUrl(uri)
          .then((request) async {
            request.followRedirects = false;
            return (await request.close()).statusCode;
          })
          .timeout(
            const Duration(seconds: 5),
            onTimeout: () => throw const IndexerProbeDeadline(),
          );
    } on IndexerProbeDeadline catch (error) {
      outcome = error;
    } on SocketException catch (error) {
      outcome = error;
    }
    final cause = classifyIndexerProbeOutcome(outcome);
    return cause == null
        ? null
        : 'Mercury testnet indexer unreachable (${uri.host}: $cause); '
              'live indexer test skipped';
  } finally {
    client.close(force: true); // Only headers are needed; never read the body.
  }
}

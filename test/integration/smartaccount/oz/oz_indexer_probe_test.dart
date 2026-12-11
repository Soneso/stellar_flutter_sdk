// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'oz_indexer_probe.dart';

void main() {
  test('HTTP error status proves the indexer is reachable', () {
    expect(classifyIndexerProbeOutcome(500), isNull);
  });

  test('any SocketException permits a skip', () {
    const error = SocketException('connection failed');
    expect(classifyIndexerProbeOutcome(error), error.toString());
  });

  test('the probe deadline permits a skip', () {
    expect(
      classifyIndexerProbeOutcome(const IndexerProbeDeadline()),
      'no response headers after 5 s',
    );
  });

  for (final error in [
    HandshakeException('certificate verification failed'),
    TlsException('TLS failure'),
    StateError('unexpected'),
  ]) {
    test('${error.runtimeType} preserves the error and stack trace', () {
      final stack = StackTrace.fromString('original probe stack');
      try {
        classifyIndexerProbeOutcome(error, stack);
        fail('must throw');
      } catch (caught, trace) {
        expect(caught, same(error));
        expect(trace.toString(), stack.toString());
      }
    });
  }
}

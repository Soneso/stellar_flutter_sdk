import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

// The frames Horizon sends on every connection, at its start and at its end.
const _open = 'retry: 1000\nevent: open\ndata: "hello"\n\n';
const _close = 'retry: 10\nevent: close\ndata: "byebye"\n\n';

/// The frame of the ledger with the paging token [token].
String _ledger(int token) => 'id: $token\n${_ledgerWithoutId(token)}';

String _ledgerWithoutId(int token) {
  final record = json.encode({
    'id': 'id$token',
    'paging_token': '$token',
    'hash': 'hash$token',
    'sequence': token,
    'successful_transaction_count': 0,
    'failed_transaction_count': 0,
    'operation_count': 0,
    'tx_set_operation_count': 0,
    'closed_at': '2026-12-29T00:00:00Z',
    'total_coins': '1.0000000',
    'fee_pool': '1.0000000',
    'base_fee_in_stroops': 100,
    'base_reserve_in_stroops': 5000000,
    'max_tx_set_size': 100,
    'protocol_version': 25,
    'header_xdr': 'AAAA',
    '_links': {
      for (final link in [
        'self',
        'transactions',
        'operations',
        'payments',
        'effects',
      ])
        link: {'href': 'https://horizon.example.com/$link'},
    },
  });
  return 'data: $record\n\n';
}

/// One request of the SDK and the answer to it.
class _Connection {
  final Uri url;
  final String? lastEventId;

  /// The seconds between the start of the test and the request.
  final int second;

  final _response = Completer<http.StreamedResponse>();
  late final _body = StreamController<List<int>>(
    onCancel: () {
      canceled = true;
      if (cancelError case final error?) throw error;
    },
  );

  /// Whether the SDK has canceled the body of the response, or has received
  /// all of it.
  bool canceled = false;

  /// The error that canceling the body gives.
  Object? cancelError;

  _Connection(this.url, this.lastEventId, this.second);

  void accept([String frames = _open]) {
    answer(200);
    send(frames);
  }

  void answer(int status, {Map<String, String> headers = const {}}) => _response
      .complete(http.StreamedResponse(_body.stream, status, headers: headers));

  void refuse(int status, {Map<String, String> headers = const {}}) {
    answer(status, headers: headers);
    send('refused with $status');
    end();
  }

  /// Fails like a request that does not reach the server.
  void fail(Object error, StackTrace stackTrace) =>
      _response.completeError(error, stackTrace);

  void send(String text) => _body.add(utf8.encode(text));

  /// Breaks the open connection.
  void breakOff(Object error, StackTrace stackTrace) =>
      _body.addError(error, stackTrace);

  void end() => _body.close();
}

/// A Horizon that answers the first requests with [answers] and leaves every
/// later one without an answer.
class _Horizon {
  final WidgetTester _tester;
  final List<void Function(_Connection connection)> answers;
  final DateTime _start;
  final connections = <_Connection>[];

  _Horizon(this._tester, this.answers) : _start = _tester.binding.clock.now();

  late final client = MockClient.streaming((request, _) {
    final connection = _Connection(
      request.url,
      request.headers['Last-Event-ID'],
      _tester.binding.clock.now().difference(_start).inSeconds,
    );
    connections.add(connection);
    if (connections.length <= answers.length) {
      answers[connections.length - 1](connection);
    }
    return connection._response.future;
  });

  LedgersRequestBuilder get ledgers =>
      LedgersRequestBuilder(client, Uri.parse('https://horizon.example.com'));

  /// The second and the `Last-Event-ID` of every request.
  List<(int, String?)> get requests => [
    for (final connection in connections)
      (connection.second, connection.lastEventId),
  ];
}

/// A listener of a stream.
class _App {
  /// The paging tokens of the records, the errors, and "done" when the stream
  /// ends, in the order of arrival.
  final arrived = <Object>[];
  final stackTraces = <StackTrace>[];
  late final StreamSubscription<LedgerResponse> _subscription;

  _App(Stream<LedgerResponse> stream) {
    _subscription = stream.listen(
      (ledger) => arrived.add(ledger.pagingToken),
      onError: (Object error, StackTrace stackTrace) {
        arrived.add(error);
        stackTraces.add(stackTrace);
      },
      onDone: () => arrived.add('done'),
    );
  }

  // The future of a cancel does not complete in fake time.
  void cancel() => unawaited(_subscription.cancel());
}

/// Longer than every delay of the SDK.
const _longTime = Duration(minutes: 5);

Matcher _clientException(String message, Uri url) => isA<http.ClientException>()
    .having((error) => error.message, 'message', message)
    .having((error) => error.uri, 'uri', url);

Matcher _errorResponse(int status) => isA<ErrorResponse>()
    .having((error) => error.code, 'code', status)
    .having((error) => error.body, 'body', 'refused with $status');

Matcher _tooManyRequests(int? retryAfter) => isA<TooManyRequestsException>()
    .having((error) => error.retryAfter, 'retryAfter', retryAfter);

// testWidgets runs a test in fake time. It fails a test that leaves an error
// uncaught or a timer running.
void main() {
  group('resume', () {
    testWidgets('goes on after the last record of a connection', (
      tester,
    ) async {
      const newest = 125;
      const limit = 10;
      void serve(_Connection connection) {
        final position =
            connection.lastEventId ?? connection.url.queryParameters['cursor']!;
        final first = int.parse(position) + 1;
        connection.accept();
        for (var i = first; i < first + limit && i <= newest; i++) {
          connection.send(_ledger(i));
        }
        if (first + limit <= newest) {
          connection.send(_close);
        }
      }

      final horizon = _Horizon(tester, [serve, serve, serve]);
      final app = _App(horizon.ledgers.cursor('100').stream());
      await tester.pump(_longTime);

      expect(app.arrived, [for (var i = 101; i <= newest; i++) '$i']);
      expect(horizon.requests, [(0, null), (0, '110'), (0, '120')]);
      expect(horizon.connections.map((connection) => connection.canceled), [
        true,
        true,
        false,
      ]);
      app.cancel();
    });

    testWidgets('"open", "close" and a record without an ID keep the ID', (
      tester,
    ) async {
      final horizon = _Horizon(tester, [
        (connection) => connection.accept(
          _open + _ledger(1) + _ledgerWithoutId(2) + _close,
        ),
        (connection) => connection.accept(_open + _close),
      ]);
      final app = _App(horizon.ledgers.cursor('0').stream());
      await tester.pump(_longTime);

      expect(app.arrived, ['1', '2']);
      expect(horizon.requests, [(0, null), (0, '1'), (0, '1')]);
      app.cancel();
    });

    testWidgets('starts at "now" again until the first record', (tester) async {
      final horizon = _Horizon(tester, [
        (connection) => connection.accept(_open + _close),
        (connection) => connection.accept(_open + _ledger(1) + _close),
      ]);
      final app = _App(horizon.ledgers.cursor('now').stream());
      await tester.pump(_longTime);

      expect(app.arrived, ['1']);
      expect(horizon.requests, [(0, null), (0, null), (0, '1')]);
      app.cancel();
    });

    testWidgets('keeps its URL when the builder changes', (tester) async {
      final horizon = _Horizon(tester, [(_) {}]);
      final builder = horizon.ledgers.cursor('7');
      final app = _App(builder.stream());
      builder.cursor('500').limit(3);
      await tester.pump();
      horizon.connections.single.accept(_open + _ledger(8) + _close);
      await tester.pump(_longTime);

      expect(app.arrived, ['8']);
      expect(horizon.requests, [(0, null), (0, '8')]);
      expect(horizon.connections.map((connection) => '${connection.url}'), [
        'https://horizon.example.com/ledgers?cursor=7',
        'https://horizon.example.com/ledgers?cursor=7',
      ]);
      app.cancel();
    });

    testWidgets('stays below the path of the Horizon URL', (tester) async {
      final horizon = _Horizon(tester, [
        (connection) => connection.accept(_open + _ledger(1) + _close),
        (connection) => connection
          ..accept(_open + _ledger(2))
          ..end(),
        (connection) => connection.accept(_open + _ledger(3)),
      ]);
      final builder = LedgersRequestBuilder(
        horizon.client,
        Uri.parse('https://horizon.example.com/v1/k%40y/?apikey=1'),
      );
      final app = _App(builder.cursor('0').stream());
      await tester.pump(_longTime);

      expect(app.arrived, ['1', '2', isA<http.ClientException>(), '3']);
      expect(horizon.requests, [(0, null), (0, '1'), (3, '2')]);
      expect(
        horizon.connections.map((connection) => '${connection.url}').toSet(),
        {'https://horizon.example.com/v1/k%40y/ledgers?apikey=1&cursor=0'},
      );
      app.cancel();
    });

    testWidgets('asks again for a record that arrived in part', (tester) async {
      final secondLedger = _ledger(2);
      final horizon = _Horizon(tester, [
        (connection) => connection
          ..accept(
            _open +
                _ledger(1) +
                secondLedger.substring(0, secondLedger.length - 1),
          )
          ..end(),
        (connection) => connection.accept(_open + secondLedger),
      ]);
      final app = _App(horizon.ledgers.cursor('0').stream());
      await tester.pump(_longTime);

      expect(app.arrived, ['1', isA<http.ClientException>(), '2']);
      expect(horizon.requests, [(0, null), (3, '1')]);
      app.cancel();
    });
  });

  group('a record the SDK cannot read', () {
    for (final (name, data, error) in [
      ('broken JSON', '{"id":', isA<FormatException>()),
      ('JSON of another type', '{"id":[]}', isA<TypeError>()),
    ]) {
      testWidgets('gives an error and the next one arrives: $name', (
        tester,
      ) async {
        final horizon = _Horizon(tester, [
          (connection) =>
              connection.accept('${_open}id: 1\ndata: $data\n\n${_ledger(2)}'),
        ]);
        final app = _App(horizon.ledgers.cursor('0').stream());
        await tester.pump(_longTime);

        expect(app.arrived, [error, '2']);
        expect(horizon.requests, [(0, null)]);
        app.cancel();
      });
    }

    testWidgets('counts as the last record', (tester) async {
      final horizon = _Horizon(tester, [
        (connection) =>
            connection.accept('${_open}id: 1\ndata: no JSON\n\n$_close'),
        (connection) => connection.accept(_open + _ledger(2)),
      ]);
      final app = _App(horizon.ledgers.cursor('0').stream());
      await tester.pump(_longTime);

      expect(app.arrived, [isA<FormatException>(), '2']);
      expect(horizon.requests, [(0, null), (0, '1')]);
      app.cancel();
    });
  });

  group('a failed attempt gives one error and a new request:', () {
    const date = 'Tue, 29 Dec 2026 12:00:00 GMT';
    final url = Uri.parse('https://horizon.example.com/ledgers?cursor=0');
    final networkFailure = http.ClientException('Connection refused', url);
    final origin = StackTrace.fromString('where the HTTP client failed');

    for (final (name, answer, arrived, retry) in [
      (
        'status 429 with Retry-After',
        (_Connection connection) =>
            connection.refuse(429, headers: {'retry-after': '10'}),
        [_tooManyRequests(10)],
        (10, null),
      ),
      (
        'status 429 with a Retry-After below the delay',
        (_Connection connection) =>
            connection.refuse(429, headers: {'retry-after': '1'}),
        [_tooManyRequests(1)],
        (3, null),
      ),
      (
        'status 429 without Retry-After',
        (_Connection connection) => connection.refuse(429),
        [_tooManyRequests(null)],
        (3, null),
      ),
      (
        'status 429 with a date as Retry-After',
        (_Connection connection) =>
            connection.refuse(429, headers: {'retry-after': date}),
        [_tooManyRequests(null)],
        (3, null),
      ),
      for (final status in [204, 404, 503])
        (
          'status $status',
          (_Connection connection) => connection.refuse(status),
          [_errorResponse(status)],
          (3, null),
        ),
      (
        'status 503 with a body that breaks off',
        (_Connection connection) => connection
          ..answer(503)
          ..send('refused with 503')
          ..breakOff(networkFailure, origin)
          ..end(),
        [_errorResponse(503)],
        (3, null),
      ),
      (
        'connection refused',
        (_Connection connection) => connection.fail(networkFailure, origin),
        [same(networkFailure)],
        (3, null),
      ),
      (
        'connection broken after a record',
        (_Connection connection) => connection
          ..accept(_open + _ledger(1))
          ..breakOff(networkFailure, origin)
          ..end(),
        ['1', same(networkFailure)],
        (3, '1'),
      ),
      (
        'end without "close"',
        (_Connection connection) => connection
          ..accept(_open + _ledger(1))
          ..end(),
        [
          '1',
          _clientException('The stream ended without a "close" event', url),
        ],
        (3, '1'),
      ),
      (
        '"error" event',
        (_Connection connection) => connection
          ..accept(
            '$_open${_ledger(1)}event: error\ndata: Rate limit exceeded\n\n'
            '${_ledger(2)}$_close',
          )
          ..breakOff(networkFailure, origin)
          ..end(),
        ['1', _clientException('Rate limit exceeded', url)],
        (3, '1'),
      ),
    ]) {
      testWidgets(name, (tester) async {
        final horizon = _Horizon(tester, [
          answer,
          (connection) => connection.accept(_open + _ledger(9)),
        ]);
        final app = _App(horizon.ledgers.cursor('0').stream());
        await tester.pump(_longTime);

        expect(app.arrived, [...arrived, '9']);
        expect(horizon.requests, [(0, null), retry]);
        expect(horizon.connections.last.url, url);
        if (app.arrived.contains(networkFailure)) {
          expect('${app.stackTraces.single}', '$origin');
        }
        app.cancel();
      });
    }
  });

  group('delay', () {
    void refuse(_Connection connection) => connection.refuse(503);

    for (final (name, fail) in [
      ('without a connection', refuse),
      (
        'with connections that only open',
        (_Connection connection) => connection
          ..accept()
          ..end(),
      ),
    ]) {
      testWidgets('grows to 30 seconds $name', (tester) async {
        final horizon = _Horizon(tester, List.filled(6, fail));
        final app = _App(horizon.ledgers.cursor('0').stream());
        await tester.pump(_longTime);

        // The pauses are 3, 6, 12, 24, 30 and 30 seconds.
        expect(horizon.requests, [
          for (final second in [0, 3, 9, 21, 45, 75, 105]) (second, null),
        ]);
        expect(app.arrived, hasLength(6));
        app.cancel();
      });
    }

    for (final (name, frames, seconds, lastEventId) in [
      ('a record', _open + _ledger(1), [0, 3, 9, 12], '1'),
      (
        'a record the SDK cannot read',
        '${_open}id: 1\ndata: no JSON\n\n',
        [0, 3, 9, 12],
        '1',
      ),
      // The SDK connects at once after a "close", and the failure of that
      // connection starts the first delay.
      ('a "close"', _open + _close, [0, 3, 9, 9, 12], null),
    ]) {
      testWidgets('starts again after $name', (tester) async {
        final horizon = _Horizon(tester, [
          refuse,
          refuse,
          (connection) => connection
            ..accept(frames)
            ..end(),
          if (seconds.length > 4) refuse,
        ]);
        final app = _App(horizon.ledgers.cursor('0').stream());
        await tester.pump(_longTime);

        expect(horizon.requests, [
          for (final second in seconds)
            (second, second == seconds.last ? lastEventId : null),
        ]);
        app.cancel();
      });
    }

    testWidgets('goes on growing after a longer Retry-After', (tester) async {
      final horizon = _Horizon(tester, [
        (connection) => connection.refuse(429, headers: {'retry-after': '60'}),
        refuse,
        refuse,
      ]);
      final app = _App(horizon.ledgers.cursor('0').stream());
      await tester.pump(_longTime);

      expect(app.arrived, [
        _tooManyRequests(60),
        _errorResponse(503),
        _errorResponse(503),
      ]);
      expect(horizon.requests, [
        for (final second in [0, 60, 66, 78]) (second, null),
      ]);
      app.cancel();
    });
  });

  group('cancel', () {
    final failure = http.ClientException('Connection refused');

    testWidgets('while the connection is open', (tester) async {
      final horizon = _Horizon(tester, [
        (connection) => connection.accept(_open + _ledger(1)),
      ]);
      final app = _App(horizon.ledgers.cursor('0').stream());
      await tester.pump();
      final connection = horizon.connections.single;
      expect(connection.canceled, isFalse);

      connection.send(_ledger(2));
      app.cancel();
      expect(connection.canceled, isTrue);
      connection
        ..send(_ledger(3))
        ..breakOff(failure, StackTrace.empty)
        ..end();
      await tester.pump(_longTime);

      expect(app.arrived, ['1']);
      expect(horizon.requests, [(0, null)]);
    });

    testWidgets('of a response whose cancel fails', (tester) async {
      final horizon = _Horizon(tester, [
        (connection) => connection
          ..cancelError = failure
          ..accept(),
      ]);
      final app = _App(horizon.ledgers.cursor('0').stream());
      await tester.pump();
      app.cancel();
      await tester.pump(_longTime);

      expect(horizon.connections.single.canceled, isTrue);
      expect(app.arrived, isEmpty);
    });

    testWidgets('while the body of an error arrives', (tester) async {
      final horizon = _Horizon(tester, [
        (connection) => connection
          ..answer(503)
          ..send('refused'),
      ]);
      final app = _App(horizon.ledgers.cursor('0').stream());
      await tester.pump();
      app.cancel();
      expect(horizon.connections.single.canceled, isTrue);
      await tester.pump(_longTime);

      expect(app.arrived, isEmpty);
      expect(horizon.requests, [(0, null)]);
    });

    testWidgets('while the SDK waits for the next attempt', (tester) async {
      final horizon = _Horizon(tester, [
        (connection) => connection.refuse(503),
      ]);
      final app = _App(horizon.ledgers.cursor('0').stream());
      await tester.pump(const Duration(seconds: 2));
      app.cancel();
      await tester.pump(_longTime);

      expect(app.arrived, [_errorResponse(503)]);
      expect(horizon.requests, [(0, null)]);
    });

    for (final (name, answerLate, isOpened) in [
      (
        'a success',
        (_Connection connection) => connection.accept(_open + _ledger(1)),
        true,
      ),
      (
        'an error status',
        (_Connection connection) => connection.refuse(429),
        true,
      ),
      (
        'a failure',
        (_Connection connection) => connection.fail(failure, StackTrace.empty),
        false,
      ),
    ]) {
      testWidgets('while the SDK connects, before $name', (tester) async {
        final horizon = _Horizon(tester, []);
        final app = _App(horizon.ledgers.cursor('0').stream());
        await tester.pump();
        app.cancel();
        answerLate(horizon.connections.single);
        await tester.pump(_longTime);

        expect(app.arrived, isEmpty);
        expect(horizon.requests, [(0, null)]);
        expect(horizon.connections.single.canceled, isOpened);
      });

      testWidgets('and a new listener, before $name of the old request', (
        tester,
      ) async {
        final horizon = _Horizon(tester, [
          (connection) => connection.accept(_open + _ledger(1) + _close),
        ]);
        final stream = horizon.ledgers.cursor('0').stream();
        final oldApp = _App(stream);
        await tester.pump();
        oldApp.cancel();
        final newApp = _App(stream);
        await tester.pump();

        final [_, oldConnection, newConnection] = horizon.connections;
        answerLate(oldConnection);
        await tester.pump();
        newConnection.accept(_open + _ledger(1) + _ledger(2));
        await tester.pump(_longTime);

        expect(oldApp.arrived, ['1']);
        expect(newApp.arrived, ['1', '2']);
        expect(horizon.requests, [(0, null), (0, '1'), (0, null)]);
        expect(oldConnection.canceled, isOpened);
        expect(newConnection.canceled, isFalse);
        newApp.cancel();
        expect(newConnection.canceled, isTrue);
      });
    }

    testWidgets('of one listener leaves the stream to the other', (
      tester,
    ) async {
      final horizon = _Horizon(tester, [
        (connection) => connection
          ..accept(_open + _ledger(1))
          ..end(),
        (connection) => connection.accept(_open + _ledger(2)),
      ]);
      final stream = horizon.ledgers.cursor('0').stream();
      final first = _App(stream);
      final second = _App(stream);
      await tester.pump(const Duration(seconds: 3));
      first.cancel();
      final connection = horizon.connections.last;
      expect(connection.canceled, isFalse);
      connection.send(_ledger(3));
      await tester.pump(_longTime);

      expect(first.arrived, ['1', isA<http.ClientException>(), '2']);
      expect(second.arrived, ['1', isA<http.ClientException>(), '2', '3']);
      expect(horizon.requests, [(0, null), (3, '1')]);
      second.cancel();
      expect(connection.canceled, isTrue);
    });
  });
}

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/src/eventsource/decoder.dart';

/// The events in [chunks] as their ID, their type and their data.
Future<List<(String?, String?, String)>> _decode(
  Iterable<List<int>> chunks,
) async {
  final events = await Stream.fromIterable(
    chunks,
  ).transform(const EventSourceDecoder()).toList();
  return [for (final event in events) (event.id, event.event, event.data)];
}

void main() {
  group('EventSourceDecoder', () {
    test('reads the fields of each event', () async {
      const text =
          'retry: 1000\nevent: open\ndata: "hello"\n\n'
          'id: 7\ndata: {"a":\ndata: "b: c"}\n\n'
          'data:no space\n\n'
          'data\n\n';

      expect(await _decode([utf8.encode(text)]), [
        (null, 'open', '"hello"'),
        ('7', null, '{"a":\n"b: c"}'),
        (null, null, 'no space'),
        (null, null, ''),
      ]);
    });

    test('gives nothing for an event without data', () async {
      const text = ': a comment\n\nid: 1\nevent: ping\n\ndata: next\n\n';

      expect(await _decode([utf8.encode(text)]), [(null, null, 'next')]);
    });

    test('joins chunks that split characters and line ends', () async {
      final bytes = utf8.encode('id: 1\r\ndata: Zürich €\r\n\r\n');

      expect(await _decode(bytes.map((byte) => [byte])), [
        ('1', null, 'Zürich €'),
      ]);
    });

    test('drops an event that the end cuts off inside a character', () async {
      final whole = utf8.encode('data: 1\n\n');
      final cutOff = utf8.encode('data: ü').sublist(0, 7);

      expect(await _decode([whole, cutOff]), [(null, null, '1')]);
    });

    test('passes on an error with its stack trace and goes on', () async {
      final error = StateError('broken');
      final origin = StackTrace.fromString('where it broke');
      final bytes = StreamController<List<int>>()
        ..addError(error, origin)
        ..add(utf8.encode('data: 1\n\n'));
      unawaited(bytes.close());

      final arrived = <Object>[];
      await bytes.stream
          .transform(const EventSourceDecoder())
          .handleError((Object error, StackTrace stackTrace) {
            arrived.addAll([error, '$stackTrace']);
          })
          .forEach((event) => arrived.add(event.data));

      expect(arrived, [same(error), '$origin', '1']);
    });

    test('passes a cancel on', () async {
      var canceled = false;
      final bytes = StreamController<List<int>>(
        onCancel: () => canceled = true,
      );

      final subscription = bytes.stream
          .transform(const EventSourceDecoder())
          .listen(null);
      await subscription.cancel();

      expect(canceled, isTrue);
    });
  });
}

import "dart:async";
import "dart:convert";

import "event.dart";

/// Decodes the bytes of a Server-Sent Events stream into its [Event]s.
///
/// An empty line completes an event. An event without data, and one the end of
/// the stream cuts off, gives nothing. Errors and the end of the bytes pass
/// through, and canceling the events cancels the bytes.
class EventSourceDecoder extends StreamTransformerBase<List<int>, Event> {
  const EventSourceDecoder();

  @override
  Stream<Event> bind(Stream<List<int>> stream) {
    String? id;
    String? type;
    String? data;

    void decodeLine(String line, EventSink<Event> events) {
      if (line.isEmpty) {
        if (data case final data?) {
          events.add(Event(id: id, event: type, data: data));
        }
        id = type = data = null;
        return;
      }

      final colon = line.indexOf(":");
      final field = colon < 0 ? line : line.substring(0, colon);
      var value = colon < 0 ? "" : line.substring(colon + 1);
      if (value.startsWith(" ")) {
        value = value.substring(1);
      }
      switch (field) {
        case "id":
          id = value;
        case "event":
          type = value;
        case "data":
          data = data == null ? value : "$data\n$value";
      }
    }

    // A connection can end inside a character, which is no error of its own.
    return stream
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .transform(StreamTransformer.fromHandlers(handleData: decodeLine));
  }
}

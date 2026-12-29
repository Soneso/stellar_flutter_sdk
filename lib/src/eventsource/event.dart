/// One event of a Server-Sent Events stream.
class Event {
  /// The position of the event in the stream, null when the server sends none.
  final String? id;

  /// The type of the event, null when the server names none.
  final String? event;

  /// The payload, with a line feed between the lines of a payload of several.
  final String data;

  Event({this.id, this.event, required this.data});
}

import 'package:http/http.dart' as http;

/// Requests the Server-Sent Events of [url], from the first one after the
/// event with the ID [lastEventId] if there is one.
Future<http.StreamedResponse> requestEvents(
  http.Client client,
  Uri url, {
  String? lastEventId,
}) {
  final request = http.Request("GET", url);
  request.headers["Cache-Control"] = "no-cache";
  request.headers["Accept"] = "text/event-stream";
  if (lastEventId != null) {
    request.headers["Last-Event-ID"] = lastEventId;
  }
  return client.send(request);
}

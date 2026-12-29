import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:http_parser/http_parser.dart';

/// An HTTP client that answers the requests to known endpoints and records
/// each of them.
///
/// An endpoint is the method and the URL without its query, for example
/// `GET https://anchor.example.com/sep38/info`. A request to an endpoint
/// without an answer fails the test.
class RecordingClient extends http.BaseClient {
  final _handlers = <String, MockClientHandler>{};
  late final _client = MockClient(_handle);

  /// The answered requests in the order of arrival.
  final requests = <http.Request>[];

  /// The endpoints of [requests].
  List<String> get endpoints => [
    for (final request in requests) _endpointOf(request),
  ];

  /// Answers every request to [endpoint] with [body] and [status], in place of
  /// an earlier answer for it.
  void answer(String endpoint, String body, {int status = 200}) =>
      answerWith(endpoint, (_) async => http.Response(body, status));

  /// Answers every request to [endpoint] with what [handler] returns, for an
  /// answer that depends on the request. [requests] already holds the request.
  void answerWith(String endpoint, MockClientHandler handler) =>
      _handlers[endpoint] = handler;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      _client.send(request);

  Future<http.Response> _handle(http.Request request) {
    final handler = _handlers[_endpointOf(request)];
    if (handler == null) {
      final failure = TestFailure(
        'Request without an answer: ${request.method} ${request.url}',
      );
      // The SDK can turn an exception of the client into one the test expects,
      // so the failure also goes to the test directly.
      Zone.current.handleUncaughtError(failure, StackTrace.current);
      throw failure;
    }
    requests.add(request);
    return handler(request);
  }

  static String _endpointOf(http.Request request) =>
      '${request.method} ${request.url.origin}${request.url.path}';
}

extension MultipartBody on http.Request {
  /// The parts of a `multipart/form-data` body by name: a field as [String], a
  /// file as its bytes.
  Map<String, Object> get multipartFields {
    final contentType = MediaType.parse(headers['content-type']!);
    final boundary = contentType.parameters['boundary']!;
    // Latin-1 maps every byte to one character, so file bytes survive the split.
    final pieces = '\r\n${latin1.decode(bodyBytes)}'.split('\r\n--$boundary');
    // The first piece precedes the first part, the last one closes the body.
    final parts = pieces.sublist(1, pieces.length - 1);
    return {for (final part in parts) _nameOf(part): _contentOf(part)};
  }

  static String _nameOf(String part) =>
      RegExp('name="([^"]*)"').firstMatch(part)!.group(1)!;

  static Object _contentOf(String part) {
    final headerEnd = part.indexOf('\r\n\r\n');
    final bytes = latin1.encode(part.substring(headerEnd + 4));
    final isFile = part
        .substring(0, headerEnd)
        .contains('content-type: application/octet-stream');
    return isFile ? bytes : utf8.decode(bytes);
  }
}

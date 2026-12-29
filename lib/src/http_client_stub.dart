// Copyright 2025 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:js_interop';

import 'package:http/browser_client.dart';
import 'package:http/http.dart' as http;
import 'package:web/web.dart' as web;

/// Creates an HTTP client for web platform.
///
/// On web, HTTP requests are handled by the browser's built-in fetch API
/// or XMLHttpRequest. The dart:io HttpClient is not available because
/// browsers do not provide low-level socket access for security reasons.
///
/// Returns: A standard [http.Client] that uses browser APIs internally.
///
/// Throws [UnsupportedError] if [httpClient] is provided, since custom
/// HttpClient configuration (connection pooling, proxies, etc.) is not
/// available on web platforms.
http.Client createHttpClient(Object? httpClient) {
  if (httpClient != null) {
    throw UnsupportedError(
      'Custom HttpClient not supported on web. '
      'Web browsers handle HTTP internally via fetch/XMLHttpRequest. '
      'Pass null to use the default browser HTTP implementation.',
    );
  }
  return http.Client();
}

/// The global `fetch`, which exists in a page and in a web worker.
@JS('fetch')
external JSPromise<web.Response> _fetch(String url, web.RequestInit init);

/// Requests [url] and makes the browser ask the server whether its cached copy
/// is still current.
///
/// [BrowserClient] cannot set the cache mode of a request, so a `fetch` takes
/// its place. The response holds the status and the body. Another client, set
/// with [http.runWithClient], sends the request itself.
///
/// Throws [http.ClientException] with [url] when the request fails, as
/// [BrowserClient] does.
Future<http.Response> getRevalidated(
  Uri url, {
  Map<String, String>? headers,
}) async {
  final client = http.Client();
  if (client.runtimeType != BrowserClient) {
    return client.get(url, headers: headers);
  }
  // The header map of a request treats names that differ in letter case as one.
  final request = http.Request('GET', url)..headers.addAll(headers ?? const {});
  try {
    final response = await _fetch(
      url.toString(),
      web.RequestInit(
        // A Cache-Control request header would need a CORS preflight.
        cache: 'no-cache',
        credentials: 'same-origin',
        headers: request.headers.jsify()! as web.HeadersInit,
      ),
    ).toDart;
    final body = await response.arrayBuffer().toDart;
    return http.Response.bytes(body.toDart.asUint8List(), response.status);
  } catch (e, stackTrace) {
    final message = e.toString().replaceFirst(RegExp('^TypeError: '), '');
    Error.throwWithStackTrace(http.ClientException(message, url), stackTrace);
  }
}

/// HTTP overrides are not supported on web platform.
///
/// On iOS/Android, [HttpOverrides] allows customizing HTTP behavior
/// globally (e.g., for testing or proxy configuration). This is not
/// available on web because browsers manage HTTP connections internally
/// and do not expose low-level control to JavaScript/Dart code.
///
/// Throws [UnsupportedError] always on web platform.
void setGlobalHttpOverrides(Object overrides) {
  throw UnsupportedError(
    'HttpOverrides not supported on web. '
    'Browsers manage HTTP connections internally.',
  );
}

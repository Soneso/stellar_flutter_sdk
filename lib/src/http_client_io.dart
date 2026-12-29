// Copyright 2025 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:io';
import 'package:http/io_client.dart';
import 'package:http/http.dart' as http;

/// Creates an HTTP client for native platforms.
http.Client createHttpClient(Object? httpClient) {
  if (httpClient != null) {
    return IOClient(httpClient as HttpClient);
  }
  return http.Client();
}

/// Requests [url] with a new [http.Client].
///
/// The client of `dart:io` keeps no cache, so its answers come from the server.
Future<http.Response> getRevalidated(Uri url, {Map<String, String>? headers}) =>
    http.Client().get(url, headers: headers);

/// Sets global HTTP overrides for native platforms.
void setGlobalHttpOverrides(Object overrides) {
  HttpOverrides.global = overrides as HttpOverrides;
}

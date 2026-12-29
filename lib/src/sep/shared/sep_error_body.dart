// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:convert';

/// Reads the body of an error answer of a SEP service.
///
/// The SEPs define it as a JSON object, but a proxy in front of the service can
/// answer in its place, for example with an HTML page.
class SepErrorBody {
  /// Returns the JSON object in [body], or null if [body] holds none.
  ///
  /// The JSON value `null` counts as an object without members, so that a service
  /// reports it like an answer without `error`.
  static Map<String, dynamic>? decode(String body) {
    final Object? decoded;
    try {
      decoded = json.decode(body);
    } on FormatException {
      return null;
    }
    if (decoded == null) {
      return {};
    }
    return decoded is Map<String, dynamic> ? decoded : null;
  }
}

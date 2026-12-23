// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'package:meta/meta.dart';

import '../../xdr/xdr.dart';

/// Internal helpers for translating Soroban [XdrSCAddress] values into the
/// StrKey strings the OZ smart-account managers compare with plain string
/// equality: `G…` for an account, `M…` for a muxed account and `C…` for a
/// contract.
@internal
abstract final class OZAddressStrKey {
  /// Returns the StrKey of [addressXdr] for an account, muxed account or
  /// contract address, or `null` for every other address type and for an
  /// address whose payload is missing.
  static String? fromXdr(XdrSCAddress addressXdr) {
    try {
      return switch (addressXdr.discriminant) {
        XdrSCAddressType.SC_ADDRESS_TYPE_ACCOUNT ||
        XdrSCAddressType.SC_ADDRESS_TYPE_CONTRACT ||
        XdrSCAddressType.SC_ADDRESS_TYPE_MUXED_ACCOUNT => addressXdr.toStrKey(),
        _ => null,
      };
    } catch (_) {
      return null;
    }
  }

  /// Like [fromXdr] but returns the empty string in place of `null`.
  static String fromXdrOrEmpty(XdrSCAddress addressXdr) {
    return fromXdr(addressXdr) ?? '';
  }
}

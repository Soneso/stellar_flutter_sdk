// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'package:flutter/services.dart';

import '../../soroban/contract_address_guard.dart';
import '../core/smart_account_errors.dart';
import 'oz_storage_adapter.dart';
import 'oz_storage_serialization.dart';

/// Method-channel name used by the platform storage bridge.
///
/// The native iOS/Android storage handler registered on this channel.
const String _storageChannelName =
    'com.soneso.stellar_flutter_sdk/smartaccount/storage';

/// `PlatformException.code` strings emitted by the native storage handler.
const String _codeReadFailed = 'STORAGE_READ_FAILED';
const String _codeWriteFailed = 'STORAGE_WRITE_FAILED';
const String _codeNotFound = 'CREDENTIAL_NOT_FOUND';

/// `OZStorageAdapter` implementation that dispatches to the native platform's
/// secure-storage plugin via a Flutter method channel.
///
/// On Android the underlying storage is `EncryptedSharedPreferences` backed
/// by the Android Keystore (AES-256-GCM for values, AES-256-SIV for keys).
/// On iOS and macOS the underlying storage is the platform Keychain via the
/// Security framework's `SecItem*` primitives.
///
/// ### Thread safety
///
/// Method-channel calls are dispatched on the platform thread in arrival
/// order. The native handlers serialise concurrent operations using a
/// platform-specific mutex (Kotlin coroutines `Mutex` on Android, Swift
/// `actor` isolation on iOS / macOS). Callers do NOT need to wrap calls on
/// this adapter in a Dart-side lock; the native side provides actual mutual
/// exclusion of read-modify-write sequences.
///
/// ### Corrupt entries
///
/// Every read of an entry that cannot be decoded, on the native side or in
/// Dart, throws [SmartAccountStorageReadFailed]: [get], [getByContract],
/// [getAll], [update] and [getSession]. [clear] removes the entries without
/// decoding them.
class OZPlatformStorageAdapter implements OZStorageAdapter {
  /// Constructs a platform storage adapter.
  ///
  /// The optional [methodChannel] parameter exists so unit tests can
  /// substitute a mock channel via
  /// `TestDefaultBinaryMessengerBinding.defaultBinaryMessenger.setMockMethodCallHandler`.
  /// Production code MUST omit this argument so the shared channel name is
  /// used and consumers' native overlays continue to receive calls.
  OZPlatformStorageAdapter({MethodChannel? methodChannel})
    : _channel = methodChannel ?? const MethodChannel(_storageChannelName);

  final MethodChannel _channel;

  // OZStorageAdapter — Credential operations

  @override
  Future<void> save(OZStoredCredential credential) async {
    final args = <String, Object?>{
      'credential': credential.toSerializable().toJson(),
    };
    try {
      await _channel.invokeMethod<void>('storage.save', args);
    } on PlatformException catch (e) {
      throw _mapStorageException(e, 'credential:${credential.credentialId}');
    }
  }

  @override
  Future<OZStoredCredential?> get(String credentialId) async {
    try {
      final raw = await _channel.invokeMapMethod<Object?, Object?>(
        'storage.get',
        <String, Object?>{'credentialId': credentialId},
      );
      if (raw == null) return null;
      return _decodeCredential(raw, 'credential:$credentialId');
    } on PlatformException catch (e) {
      throw _mapStorageException(e, 'credential:$credentialId');
    }
  }

  @override
  Future<List<OZStoredCredential>> getByContract(String contractId) async {
    final key = 'credentials:contract:${keyForMessage(contractId)}';
    try {
      final raw = await _channel.invokeListMethod<Object?>(
        'storage.getByContract',
        <String, Object?>{'contractId': contractId},
      );
      return _decodeCredentialList(raw, key);
    } on PlatformException catch (e) {
      throw _mapStorageException(e, key);
    }
  }

  @override
  Future<List<OZStoredCredential>> getAll() async {
    try {
      final raw = await _channel.invokeListMethod<Object?>(
        'storage.getAll',
        null,
      );
      return _decodeCredentialList(raw, 'credentials:all');
    } on PlatformException catch (e) {
      throw _mapStorageException(e, 'credentials:all');
    }
  }

  @override
  Future<void> delete(String credentialId) async {
    try {
      await _channel.invokeMethod<void>('storage.delete', <String, Object?>{
        'credentialId': credentialId,
      });
    } on PlatformException catch (e) {
      throw _mapStorageException(e, 'credential:$credentialId');
    }
  }

  @override
  Future<void> update(
    String credentialId,
    OZStoredCredentialUpdate updates,
  ) async {
    final args = <String, Object?>{
      'credentialId': credentialId,
      'updates': _encodeUpdates(updates),
    };
    try {
      await _channel.invokeMethod<void>('storage.update', args);
    } on PlatformException catch (e) {
      if (e.code == _codeNotFound) {
        throw SmartAccountCredentialException.notFound(credentialId, cause: e);
      }
      throw _mapStorageException(e, 'credential:$credentialId');
    }
  }

  @override
  Future<void> clear() async {
    try {
      await _channel.invokeMethod<void>('storage.clear', null);
    } on PlatformException catch (e) {
      throw _mapStorageException(e, 'credentials:all');
    }
  }

  // OZStorageAdapter — Session operations

  @override
  Future<void> saveSession(OZStoredSession session) async {
    final args = <String, Object?>{
      'session': session.toSerializable().toJson(),
    };
    try {
      await _channel.invokeMethod<void>('storage.saveSession', args);
    } on PlatformException catch (e) {
      throw _mapStorageException(e, 'session');
    }
  }

  @override
  Future<OZStoredSession?> getSession() async {
    try {
      final raw = await _channel.invokeMapMethod<Object?, Object?>(
        'storage.getSession',
        null,
      );
      if (raw == null) return null;
      return _decodeSession(raw);
    } on PlatformException catch (e) {
      throw _mapStorageException(e, 'session');
    }
  }

  @override
  Future<void> clearSession() async {
    try {
      await _channel.invokeMethod<void>('storage.clearSession', null);
    } on PlatformException catch (e) {
      throw _mapStorageException(e, 'session');
    }
  }

  // Marshaling helpers

  OZStoredCredential _decodeCredential(Object? raw, String key) {
    try {
      final json = _stringKeyedMap(raw! as Map<Object?, Object?>);
      return SerializableCredential.fromJson(json).toStoredCredential();
    } on Object catch (e) {
      throw SmartAccountStorageException.readFailed(key, cause: e);
    }
  }

  List<OZStoredCredential> _decodeCredentialList(
    List<Object?>? raw,
    String key,
  ) {
    if (raw == null) return const <OZStoredCredential>[];
    return raw
        .map((entry) => _decodeCredential(entry, key))
        .toList(growable: false);
  }

  OZStoredSession _decodeSession(Map<Object?, Object?> raw) {
    try {
      final json = _stringKeyedMap(raw);
      return SerializableSession.fromJson(json).toStoredSession();
    } on Object catch (e) {
      throw SmartAccountStorageException.readFailed('session', cause: e);
    }
  }

  /// Serialises a [OZStoredCredentialUpdate] to a JSON-shaped map. Only
  /// non-null fields are included so the wire payload matches the partial-
  /// update semantics documented on [OZStoredCredentialUpdate].
  Map<String, Object?> _encodeUpdates(OZStoredCredentialUpdate updates) {
    final map = <String, Object?>{};
    if (updates.deploymentStatus != null) {
      map['deploymentStatus'] = updates.deploymentStatus!.name;
    }
    if (updates.deploymentTransactionHash != null) {
      map['deploymentTransactionHash'] = updates.deploymentTransactionHash;
    }
    if (updates.deploymentError != null) {
      map['deploymentError'] = updates.deploymentError;
    }
    if (updates.contractId != null) map['contractId'] = updates.contractId;
    if (updates.lastUsedAt != null) map['lastUsedAt'] = updates.lastUsedAt;
    if (updates.nickname != null) map['nickname'] = updates.nickname;
    if (updates.isPrimary != null) map['isPrimary'] = updates.isPrimary;
    if (updates.transports != null) {
      map['transports'] = List<String>.from(updates.transports!);
    }
    if (updates.deviceType != null) map['deviceType'] = updates.deviceType;
    if (updates.backedUp != null) map['backedUp'] = updates.backedUp;
    return map;
  }

  Map<String, dynamic> _stringKeyedMap(Map<Object?, Object?> raw) {
    final out = <String, dynamic>{};
    raw.forEach((key, value) {
      if (key is String) {
        out[key] = _coerceForJson(value);
      }
    });
    return out;
  }

  /// Recursively coerces nested method-channel values into types the
  /// `SerializableCredential` / `SerializableSession` JSON decoders accept
  /// (`int`, `String`, `bool`, `List<dynamic>`, `Map<String, dynamic>`).
  Object? _coerceForJson(Object? value) {
    if (value is Map) {
      return _stringKeyedMap(value.cast<Object?, Object?>());
    }
    if (value is List) {
      return value
          .map<dynamic>((dynamic e) => _coerceForJson(e as Object?))
          .toList(growable: false);
    }
    return value;
  }

  SmartAccountStorageException _mapStorageException(
    PlatformException e,
    String key,
  ) {
    switch (e.code) {
      case _codeReadFailed:
        return SmartAccountStorageException.readFailed(key, cause: e);
      case _codeWriteFailed:
        return SmartAccountStorageException.writeFailed(key, cause: e);
      default:
        // Unmapped codes are surfaced as write failures because the most
        // common producer of an unmapped code is a native-side bug while
        // attempting to mutate storage. Read-only methods can still receive
        // this fallback; the wrapped `PlatformException.cause` carries the
        // original code so callers can disambiguate if needed.
        return SmartAccountStorageException.writeFailed(key, cause: e);
    }
  }
}

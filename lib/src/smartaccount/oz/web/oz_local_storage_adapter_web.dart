// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:meta/meta.dart';
import 'package:web/web.dart' as web;

import '../../core/smart_account_errors.dart';
import '../oz_storage_adapter.dart';
import '../oz_storage_serialization.dart';

/// Storage adapter backed by the browser's `localStorage` API.
///
/// Provides persistent credential and session storage that survives page
/// reloads and browser restarts. Data is serialized as JSON and byte
/// arrays are encoded as lowercase hex strings via the existing SDK hex
/// helpers.
///
/// Limitations:
/// - Storage is limited to approximately 5 MB per origin.
/// - Data is not encrypted; any script on the same origin can read it.
/// - Available only in browser environments. On non-web targets the
///   conditional-export wiring routes consumers to a stub that throws
///   [UnsupportedError] from each operation.
///
/// For production web applications consider [OZIndexedDBStorageAdapter]
/// instead — it scales beyond the per-origin localStorage cap and
/// supports indexed contract-ID lookups.
///
/// Storage key scheme:
/// - Credentials: `{prefix}cred_{credentialId}` (credentialId is the
///   raw WebAuthn base64URL-safe identifier)
/// - Credential index: `{prefix}credential_index`
/// - Session: `{prefix}session_current`
class OZLocalStorageAdapter implements OZStorageAdapter {
  /// Default key prefix for localStorage entries.
  static const String defaultKeyPrefix = 'stellar_sa_';

  static const String _credKeyPrefix = 'cred_';
  static const String _credIndexKey = 'credential_index';
  static const String _sessionKey = 'session_current';

  /// Prefix prepended to every localStorage key written by this adapter.
  final String keyPrefix;

  /// Optional injected [web.Storage] handle used by tests to drive the
  /// adapter against a fake storage backend without depending on
  /// `window.localStorage`.
  final web.Storage? _injectedStorage;

  Future<void> _tail = Future<void>.value();

  /// Constructs a [OZLocalStorageAdapter] backed by `window.localStorage`.
  OZLocalStorageAdapter({this.keyPrefix = defaultKeyPrefix})
    : _injectedStorage = null;

  /// Constructs a [OZLocalStorageAdapter] backed by an injected
  /// [web.Storage]. Test seam — production code uses the unnamed
  /// constructor.
  @visibleForTesting
  OZLocalStorageAdapter.withStorage({
    required web.Storage storage,
    this.keyPrefix = defaultKeyPrefix,
  }) : _injectedStorage = storage;

  // why: in-browser FIFO serialization without a runtime mutex package.
  // We chain every call onto `_tail` so requests run strictly in arrival
  // order; the per-call `Completer` isolates body-thrown errors from the
  // chain itself, so a single failed write does not poison subsequent
  // calls.
  Future<T> _withLock<T>(FutureOr<T> Function() body) {
    final completer = Completer<T>();
    final previous = _tail;
    _tail = previous.then((_) async {
      try {
        completer.complete(await body());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  // ---------------------------------------------------------------------------
  // Credential operations
  // ---------------------------------------------------------------------------

  @override
  Future<void> save(OZStoredCredential credential) {
    return _withLock<void>(() {
      final storage = _requireLocalStorage();
      try {
        final json = _serializeCredential(credential);
        final index = _readIndex(storage);
        storage.setItem(_credentialKey(credential.credentialId), json);
        if (!index.contains(credential.credentialId)) {
          _writeIndex(storage, [...index, credential.credentialId]);
        }
      } on SmartAccountStorageException {
        rethrow;
      } on Object catch (e) {
        final messageStr = _readJsErrorMessage(e) ?? 'Unknown error';
        if (messageStr.toLowerCase().contains('quota')) {
          throw SmartAccountStorageException.writeFailed(
            'credential:${credential.credentialId}',
            cause: Exception('localStorage quota exceeded: $messageStr'),
          );
        }
        throw SmartAccountStorageException.writeFailed(
          'credential:${credential.credentialId}',
          cause: Exception(messageStr),
        );
      }
    });
  }

  @override
  Future<OZStoredCredential?> get(String credentialId) {
    return _withLock<OZStoredCredential?>(
      () => _readCredential(_requireLocalStorage(), credentialId),
    );
  }

  @override
  Future<List<OZStoredCredential>> getByContract(String contractId) {
    return _withLock<List<OZStoredCredential>>(() {
      return List<OZStoredCredential>.unmodifiable(
        _readAllCredentials().where((cred) => cred.contractId == contractId),
      );
    });
  }

  @override
  Future<List<OZStoredCredential>> getAll() {
    return _withLock<List<OZStoredCredential>>(() {
      return List<OZStoredCredential>.unmodifiable(_readAllCredentials());
    });
  }

  /// Reads every indexed credential. Must only be called from inside a
  /// lock-held body.
  List<OZStoredCredential> _readAllCredentials() {
    final storage = _requireLocalStorage();
    final index = _reading(_credIndexKey, () => _readIndex(storage));
    final result = <OZStoredCredential>[];
    for (final credentialId in index) {
      final credential = _readCredential(storage, credentialId);
      if (credential != null) result.add(credential);
    }
    return result;
  }

  /// Returns the credential stored under [credentialId], or `null` when no
  /// entry exists. Throws [SmartAccountStorageReadFailed] when the entry
  /// cannot be decoded.
  OZStoredCredential? _readCredential(
    web.Storage storage,
    String credentialId,
  ) {
    final json = _reading(
      'credential:$credentialId',
      () => storage.getItem(_credentialKey(credentialId)),
    );
    if (json == null) return null;
    try {
      return _deserializeCredential(json);
    } on Object catch (e) {
      throw SmartAccountStorageException.readFailed(
        'credential:$credentialId',
        cause: Exception(
          _readJsErrorMessage(e) ?? 'Failed to deserialize credential',
        ),
      );
    }
  }

  @override
  Future<void> delete(String credentialId) {
    return _withLock<void>(() {
      final storage = _requireLocalStorage();
      // Read first, so an unreadable index fails the delete before any change.
      final index = _reading(_credIndexKey, () => _readIndex(storage));
      _writing(
        'credential:$credentialId',
        () => storage.removeItem(_credentialKey(credentialId)),
      );
      _writing(
        _credIndexKey,
        () => _writeIndex(
          storage,
          List<String>.from(index)..remove(credentialId),
        ),
      );
    });
  }

  @override
  Future<void> update(String credentialId, OZStoredCredentialUpdate updates) {
    return _withLock<void>(() {
      final storage = _requireLocalStorage();
      final key = _credentialKey(credentialId);
      final existing = _readCredential(storage, credentialId);
      if (existing == null) {
        throw SmartAccountCredentialException.notFound(credentialId);
      }
      final updated = existing.applyUpdate(updates);
      final updatedJson = _serializeCredential(updated);
      try {
        storage.setItem(key, updatedJson);
      } on Object catch (e) {
        final message = _readJsErrorMessage(e) ?? 'Unknown error';
        throw SmartAccountStorageException.writeFailed(
          'credential:$credentialId',
          cause: Exception(message),
        );
      }
    });
  }

  @override
  Future<void> clear() {
    return _withLock<void>(() {
      final storage = _requireLocalStorage();
      final credentialPrefix = _prefixedKey(_credKeyPrefix);
      _writing('credentials', () {
        // Collected first: removing items while iterating shifts the indexes.
        final credentialKeys = <String>[];
        for (var i = 0; i < storage.length; i++) {
          final key = storage.key(i);
          if (key != null && key.startsWith(credentialPrefix)) {
            credentialKeys.add(key);
          }
        }
        for (final key in credentialKeys) {
          storage.removeItem(key);
        }
        storage.removeItem(_prefixedKey(_credIndexKey));
        _clearSessionUnlocked(storage);
      });
    });
  }

  // ---------------------------------------------------------------------------
  // Session operations
  // ---------------------------------------------------------------------------

  @override
  Future<void> saveSession(OZStoredSession session) {
    return _withLock<void>(() {
      final storage = _requireLocalStorage();
      try {
        final json = _serializeSession(session);
        storage.setItem(_prefixedKey(_sessionKey), json);
      } on Object catch (e) {
        final message = _readJsErrorMessage(e) ?? 'Unknown error';
        throw SmartAccountStorageException.writeFailed(
          'session',
          cause: Exception(message),
        );
      }
    });
  }

  @override
  Future<OZStoredSession?> getSession() {
    return _withLock<OZStoredSession?>(() {
      final storage = _requireLocalStorage();
      final json = _reading(
        'session',
        () => storage.getItem(_prefixedKey(_sessionKey)),
      );
      if (json == null) return null;
      try {
        return _deserializeSession(json);
      } on Object catch (e) {
        throw SmartAccountStorageException.readFailed(
          'session',
          cause: Exception(
            _readJsErrorMessage(e) ?? 'Failed to deserialize session',
          ),
        );
      }
    });
  }

  @override
  Future<void> clearSession() {
    return _withLock<void>(() {
      _clearSessionUnlocked(_requireLocalStorage());
    });
  }

  /// Removes the session entry without acquiring [_withLock]. Must only
  /// be called from inside a lock-held body.
  void _clearSessionUnlocked(web.Storage storage) {
    _writing('session', () => storage.removeItem(_prefixedKey(_sessionKey)));
  }

  /// Returns the result of the storage read [body]; a raw browser failure
  /// is thrown as [SmartAccountStorageReadFailed] for [key] with the failure
  /// as cause, and a storage exception of [body] passes unchanged.
  T _reading<T>(String key, T Function() body) {
    try {
      return body();
    } on SmartAccountStorageException {
      rethrow;
    } on Object catch (e) {
      throw SmartAccountStorageException.readFailed(key, cause: e);
    }
  }

  /// Runs the storage write [body]; a raw browser failure is thrown as
  /// [SmartAccountStorageWriteFailed] for [key] with the failure as cause,
  /// and a storage exception of [body] passes unchanged.
  void _writing(String key, void Function() body) {
    try {
      body();
    } on SmartAccountStorageException {
      rethrow;
    } on Object catch (e) {
      throw SmartAccountStorageException.writeFailed(key, cause: e);
    }
  }

  // ---------------------------------------------------------------------------
  // Key helpers
  // ---------------------------------------------------------------------------

  String _prefixedKey(String suffix) => '$keyPrefix$suffix';

  // why: credential ids are WebAuthn base64URL-safe identifiers, so they
  // can be embedded directly in a localStorage key. Consumers can locate
  // their per-credential entries under `<keyPrefix><cred_><credentialId>`.
  String _credentialKey(String credentialId) =>
      _prefixedKey('$_credKeyPrefix$credentialId');

  // ---------------------------------------------------------------------------
  // Index management
  // ---------------------------------------------------------------------------

  /// Throws [SmartAccountStorageReadFailed] when the index cannot be
  /// decoded, so that a list read hides no credential and a save keeps the
  /// index of the stored ones.
  List<String> _readIndex(web.Storage storage) {
    final indexKey = _prefixedKey(_credIndexKey);
    final raw = storage.getItem(indexKey);
    if (raw == null) return const <String>[];
    try {
      final decoded = jsonDecode(raw) as List<Object?>;
      return decoded.map((e) => e! as String).toList(growable: false);
    } on Object catch (e) {
      throw SmartAccountStorageException.readFailed(
        _credIndexKey,
        cause: Exception(
          _readJsErrorMessage(e) ?? 'Failed to deserialize credential index',
        ),
      );
    }
  }

  void _writeIndex(web.Storage storage, List<String> index) {
    final indexKey = _prefixedKey(_credIndexKey);
    storage.setItem(indexKey, jsonEncode(index));
  }

  // ---------------------------------------------------------------------------
  // Environment guard
  // ---------------------------------------------------------------------------

  web.Storage _requireLocalStorage() {
    final injected = _injectedStorage;
    if (injected != null) return injected;
    try {
      return web.window.localStorage;
    } on Object {
      throw SmartAccountStorageException.readFailed(
        'localStorage',
        cause: Exception(
          'localStorage is not available in this environment. '
          'OZLocalStorageAdapter requires a browser environment.',
        ),
      );
    }
  }
}

// ---------------------------------------------------------------------------
// JSON serialization helpers (file-private)
// ---------------------------------------------------------------------------

String _serializeCredential(OZStoredCredential credential) {
  return jsonEncode(credential.toSerializable().toJson());
}

OZStoredCredential _deserializeCredential(String json) {
  final decoded = jsonDecode(json);
  if (decoded is! Map<String, dynamic>) {
    throw const FormatException('Stored credential JSON is not an object');
  }
  return SerializableCredential.fromJson(decoded).toStoredCredential();
}

String _serializeSession(OZStoredSession session) {
  return jsonEncode(session.toSerializable().toJson());
}

OZStoredSession _deserializeSession(String json) {
  final decoded = jsonDecode(json);
  if (decoded is! Map<String, dynamic>) {
    throw const FormatException('Stored session JSON is not an object');
  }
  return SerializableSession.fromJson(decoded).toStoredSession();
}

/// Reads the `message` property from a JS-thrown error, returning `null`
/// when the value is absent, not a string, or unreachable.
String? _readJsErrorMessage(Object error) {
  if (error is SmartAccountException) return error.message;
  if (error is Exception || error is Error) {
    return error.toString();
  }
  if (error is JSObject) {
    try {
      final value = error.getProperty<JSAny?>('message'.toJS);
      if (value is JSString) {
        return value.toDart;
      }
    } on Object {
      // Fall through.
    }
  }
  return error.toString();
}

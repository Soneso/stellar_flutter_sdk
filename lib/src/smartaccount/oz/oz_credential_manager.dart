// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:typed_data';

import 'package:meta/meta.dart';

import '../../soroban/contract_address_guard.dart';
import '../../xdr/xdr.dart';
import '../core/smart_account_errors.dart';
import '../core/smart_account_utils.dart';
import 'oz_base64url.dart';
import 'oz_internal_pipeline_interfaces.dart';
import 'oz_smart_account_events.dart';
import 'oz_storage_adapter.dart';
import 'oz_wallet_provenance.dart';

/// Manages the lifecycle of OpenZeppelin smart-account credentials.
///
/// Provides operations for creating, querying, updating, and deleting stored
/// passkey credentials. Handles credential deployment-state transitions and
/// integrity through validation and error handling.
///
/// Credential state machine:
///
/// - `pending` -> deploy success -> credential DELETED from storage
/// - `pending` -> deploy failure -> `failed` (with `deploymentError` set)
/// - Uncertain confirmation -> `pending` (with error and transaction hash)
/// - `pending` -> sync discovers contract on-chain -> credential DELETED
/// - `failed` -> [deleteCredential] -> credential DELETED from storage
///
/// After a successful deployment (or sync discovery) the credential is
/// removed from storage. Reconnection is handled via sessions or the
/// indexer. Failed deployments can be retried by deleting the credential
/// and creating a new one.
///
/// Credential IDs are Base64URL. Every operation stores and finds a
/// credential under its unpadded ID, also when an app saved it padded, and
/// throws [SmartAccountInvalidInput] for an ID that is not Base64.
///
/// Thread safety: every operation delegates to the [OZStorageAdapter], which
/// is responsible for serialising concurrent calls.
///
/// Example:
/// ```dart
/// final manager = kit.credentialManager;
///
/// final all = await manager.getAllCredentials();
/// final pending = await manager.getPendingCredentials();
///
/// final isDeployed = await manager.sync('base64url-id');
/// await manager.deleteCredential('base64url-id');
/// ```
class OZCredentialManager implements OZWalletCredentialManagerInterface {
  /// Constructs a credential manager bound to the supplied kit. Marked
  /// [internal] because consumers should reach the manager via
  /// `kit.credentialManager` rather than instantiating one directly.
  @internal
  OZCredentialManager(this._kit);

  final OZSmartAccountKitInterface _kit;

  OZStorageAdapter get _storage => _kit.getStorage();

  /// Creates a new pending credential in storage.
  ///
  /// The credential is created with `deploymentStatus = pending`,
  /// `isPrimary = false`, and `createdAt = currentTimeMillis`.
  ///
  /// Validation:
  ///
  /// - [publicKey] must be an uncompressed secp256r1 point (65 bytes,
  ///   `0x04` prefix) on the P-256 curve.
  /// - [credentialId] must be Base64URL; it is stored unpadded.
  /// - [credentialId] must be unique (no existing credential with same ID,
  ///   padded or not).
  ///
  /// Throws [SmartAccountInvalidInput] when validation fails,
  /// [SmartAccountCredentialAlreadyExists] when a credential with the same ID exists,
  /// and [SmartAccountStorageWriteFailed] when persistence fails.
  @override
  Future<OZStoredCredential> createPendingCredential({
    required String credentialId,
    required Uint8List publicKey,
    required String contractId,
    String? nickname,
    List<String>? transports,
    String? deviceType,
    bool? backedUp,
  }) async {
    SmartAccountUtils.requireUncompressedPublicKey(publicKey);
    final credential = OZStoredCredential(
      credentialId: ozCanonicalCredentialId(credentialId),
      publicKey: publicKey,
      contractId: contractId,
      deploymentStatus: OZCredentialDeploymentStatus.pending,
      isPrimary: false,
      nickname: nickname,
      transports: transports,
      deviceType: deviceType,
      backedUp: backedUp,
    );
    await saveNewRecord(credential);
    return credential;
  }

  /// Saves [record] under its unpadded credential ID when no record of its
  /// credential exists under either spelling.
  ///
  /// Throws [SmartAccountCredentialAlreadyExists] when one exists and
  /// [SmartAccountStorageWriteFailed] when persistence fails.
  @override
  @internal
  Future<void> saveNewRecord(OZStoredCredential record) async {
    final canonicalId = ozCanonicalCredentialId(record.credentialId);
    if ((await _findRecord(canonicalId)).record != null) {
      throw SmartAccountCredentialException.alreadyExists(canonicalId);
    }
    await _saveRecord(
      record.copyWith(credentialId: canonicalId),
      removePadded: false,
    );
  }

  /// Replaces the record of [record]'s credential with every field of
  /// [record], under the unpadded credential ID, and removes an entry under
  /// the padded spelling.
  ///
  /// Throws [SmartAccountStorageWriteFailed] when persistence fails.
  @override
  @internal
  Future<void> saveRecord(OZStoredCredential record) async {
    final canonicalId = ozCanonicalCredentialId(record.credentialId);
    final found = await _findRecord(canonicalId);
    await _saveRecord(
      record.copyWith(credentialId: canonicalId),
      removePadded: found.hasPaddedEntry,
    );
  }

  /// Saves a credential to storage with looser semantics than
  /// [createPendingCredential].
  ///
  /// Persists the credential with `deploymentStatus = pending` and
  /// `isPrimary = false`. Unlike [createPendingCredential], deployment
  /// metadata fields ([transports], [deviceType], [backedUp]) are not
  /// retained, and an existing credential with the same ID, padded or not,
  /// is overwritten unless this device verified its wallet. A `null`
  /// [contractId] is stored as the empty string.
  ///
  /// Throws [SmartAccountInvalidInput] when [credentialId] is not Base64URL
  /// or [publicKey] is no uncompressed secp256r1 point on the curve,
  /// [SmartAccountCredentialAlreadyExists] when the stored credential has
  /// status `deployed` and a birth WASM hash, and
  /// [SmartAccountStorageWriteFailed] when persistence fails.
  Future<OZStoredCredential> saveCredential({
    required String credentialId,
    required Uint8List publicKey,
    String? nickname,
    String? contractId,
  }) async {
    final canonicalId = ozCanonicalCredentialId(credentialId);
    SmartAccountUtils.requireUncompressedPublicKey(publicKey);

    final found = await _findRecord(canonicalId);
    final existing = found.record;
    if (existing != null && ozIsApproved(existing)) {
      throw SmartAccountCredentialException.alreadyExists(canonicalId);
    }

    final credential = OZStoredCredential(
      credentialId: canonicalId,
      publicKey: publicKey,
      contractId: contractId ?? '',
      nickname: nickname,
      deploymentStatus: OZCredentialDeploymentStatus.pending,
    );
    await _saveRecord(credential, removePadded: found.hasPaddedEntry);
    return credential;
  }

  /// Synchronises a credential with on-chain state.
  ///
  /// Checks whether the smart-account contract for this credential exists
  /// on-chain by querying the contract instance via Soroban RPC. When the
  /// contract is found the credential is removed from storage (deployment
  /// is confirmed) and `true` is returned. When the contract is missing or
  /// the on-chain check fails (network error, deletion failure, RPC error)
  /// the method returns `false`.
  ///
  /// The broad catch is intentional: transient RPC failures are reported
  /// as "not deployed" rather than surfacing a thrown exception that
  /// callers cannot recover from. The trade-off is a false negative on
  /// RPC outages. Swallowed exceptions are emitted as
  /// [OZSmartAccountEventCredentialSyncFailed] so consumers can observe
  /// transient failures without losing the documented stable-return
  /// contract.
  ///
  /// Throws [SmartAccountCredentialNotFound] when the credential does not exist in
  /// storage and [SmartAccountStorageReadFailed] when the read itself fails.
  Future<bool> sync(String credentialId) async {
    final canonicalId = ozCanonicalCredentialId(credentialId);
    final credential = (await _findRecord(canonicalId)).record;
    if (credential == null) {
      throw SmartAccountCredentialException.notFound(canonicalId);
    }

    final contractAddress = credential.contractId;
    if (contractAddress == null || contractAddress.isEmpty) {
      return false;
    }

    try {
      checkContractDataOwnerAsFormat(contractAddress);
      final result = await _kit.sorobanServer.getContractData(
        contractAddress,
        XdrSCVal.forLedgerKeyContractInstance(),
        XdrContractDataDurability.PERSISTENT,
      );
      if (result != null) {
        await _deleteRecord(canonicalId);
        return true;
      }
      return false;
    } on Exception catch (e, stackTrace) {
      // why: narrowed from a bare catch so programmer errors still
      // propagate; transient failures are absorbed and surfaced via the
      // event emitter.
      _kit.events.emit(
        OZSmartAccountEventCredentialSyncFailed(
          credentialId: canonicalId,
          error: e,
          stackTrace: stackTrace,
        ),
      );
      return false;
    }
  }

  /// Synchronises every stored credential with on-chain state.
  ///
  /// Iterates through all stored credentials, calling [sync] on each.
  /// Credentials confirmed as deployed are removed from storage by [sync].
  /// Returns a summary [OZSyncResult] tally.
  ///
  /// Throws [SmartAccountStorageReadFailed] when reading credentials fails.
  Future<OZSyncResult> syncAll() async {
    final List<OZStoredCredential> all;
    try {
      all = await _storage.getAll();
    } on SmartAccountStorageException {
      rethrow;
    } catch (e) {
      throw SmartAccountStorageException.readFailed('all', cause: e);
    }

    var deployed = 0;
    var pending = 0;
    var failed = 0;

    for (final credential in all) {
      bool exists;
      try {
        exists = await sync(credential.credentialId);
      } on SmartAccountCredentialException {
        // why: sync may have already removed the credential during this
        // loop iteration. Treat that as "not deployed" and move on.
        exists = false;
      }

      if (exists) {
        deployed++;
      } else if (credential.deploymentStatus ==
          OZCredentialDeploymentStatus.failed) {
        failed++;
      } else {
        pending++;
      }
    }

    return OZSyncResult(deployed: deployed, pending: pending, failed: failed);
  }

  /// Deletes a credential from storage with a defensive deploy guard.
  ///
  /// Calls [sync] first; when the contract is already deployed on-chain the
  /// deletion is rejected because the wallet exists on-chain. After
  /// successful deletion a [OZSmartAccountEventCredentialDeleted] event is
  /// emitted on the kit's event emitter.
  ///
  /// Throws [SmartAccountCredentialNotFound] when the credential is missing,
  /// [SmartAccountCredentialInvalid] when the credential is already deployed, and
  /// [SmartAccountStorageWriteFailed] when deletion fails.
  @override
  Future<void> deleteCredential({required String credentialId}) async {
    final canonicalId = ozCanonicalCredentialId(credentialId);
    if ((await _findRecord(canonicalId)).record == null) {
      throw SmartAccountCredentialException.notFound(canonicalId);
    }

    final isDeployed = await sync(canonicalId);
    if (isDeployed) {
      throw SmartAccountCredentialException.invalid(
        'Cannot delete a deployed credential. The wallet exists on-chain.',
      );
    }

    await _deleteRecord(canonicalId);

    _kit.events.emit(
      OZSmartAccountEventCredentialDeleted(credentialId: canonicalId),
    );
  }

  /// Retrieves a credential by its ID, padded or not.
  ///
  /// Returns `null` when no credential is stored under [credentialId].
  /// Throws [SmartAccountInvalidInput] when [credentialId] is not Base64URL
  /// and [SmartAccountStorageReadFailed] when the read fails.
  @override
  Future<OZStoredCredential?> getCredential(String credentialId) async {
    return (await _findRecord(ozCanonicalCredentialId(credentialId))).record;
  }

  /// Retrieves all credentials whose [OZStoredCredential.contractId] matches
  /// the supplied [contractId]. Returns an empty list when no credentials
  /// match. Throws [SmartAccountStorageReadFailed] when reading fails.
  Future<List<OZStoredCredential>> getCredentialsByContract(
    String contractId,
  ) async {
    try {
      return await _storage.getByContract(contractId);
    } on SmartAccountStorageException {
      rethrow;
    } catch (e) {
      throw SmartAccountStorageException.readFailed(
        'contract:${keyForMessage(contractId)}',
        cause: e,
      );
    }
  }

  /// Retrieves all stored credentials regardless of deployment status or
  /// associated contract. Throws [SmartAccountStorageReadFailed] when reading fails.
  Future<List<OZStoredCredential>> getAllCredentials() async {
    try {
      return await _storage.getAll();
    } on SmartAccountStorageException {
      rethrow;
    } catch (e) {
      throw SmartAccountStorageException.readFailed('all', cause: e);
    }
  }

  /// Retrieves credentials for the currently connected wallet. Returns an
  /// empty list when no wallet is connected (rather than throwing) so
  /// consumer code can render a "no wallet" state without exception
  /// handling.
  Future<List<OZStoredCredential>> getForConnectedWallet() async {
    final contractId = _kit.contractId;
    if (contractId == null) return const <OZStoredCredential>[];
    return getCredentialsByContract(contractId);
  }

  /// Retrieves credentials whose deployment status is `pending`, `failed`
  /// or `occupied`, useful for surfacing wallets that still need attention
  /// (retry, sync, or delete).
  ///
  /// Throws [SmartAccountStorageReadFailed] when reading fails.
  Future<List<OZStoredCredential>> getPendingCredentials() async {
    final List<OZStoredCredential> all;
    try {
      all = await _storage.getAll();
    } on SmartAccountStorageException {
      rethrow;
    } catch (e) {
      throw SmartAccountStorageException.readFailed('all', cause: e);
    }

    return all
        .where(
          (c) =>
              c.deploymentStatus == OZCredentialDeploymentStatus.pending ||
              c.deploymentStatus == OZCredentialDeploymentStatus.failed ||
              c.deploymentStatus == OZCredentialDeploymentStatus.occupied,
        )
        .toList(growable: false);
  }

  /// Applies a partial [updates] specification to the credential under
  /// [credentialId]. Only non-null fields in [updates] are written.
  ///
  /// Marked [internal] because the broad update surface leaks
  /// implementation detail; consumers use the named partial-update methods
  /// such as [updateNickname] or the internal [updateLastUsed]/[setPrimary].
  ///
  /// Throws [SmartAccountCredentialNotFound] when the credential does not exist and
  /// [SmartAccountStorageWriteFailed] when the write fails.
  @internal
  Future<void> updateCredential(
    String credentialId,
    OZStoredCredentialUpdate updates,
  ) async {
    await _updateRecord(ozCanonicalCredentialId(credentialId), updates);
  }

  /// Updates the `lastUsedAt` timestamp on the stored credential when one
  /// exists. Internal because the timestamp is driven by the signing
  /// pipeline, not consumer code.
  @override
  @internal
  Future<void> updateLastUsed(String credentialId) async {
    final update = OZStoredCredentialUpdate(
      lastUsedAt: DateTime.now().millisecondsSinceEpoch,
    );
    await updateCredential(credentialId, update);
  }

  /// Updates the nickname of an existing credential. Pass `null` to leave
  /// the nickname unchanged (the partial-update semantics of
  /// [OZStoredCredentialUpdate] do not allow clearing a value to null).
  ///
  /// Throws [SmartAccountCredentialNotFound] when the credential does not exist and
  /// [SmartAccountStorageWriteFailed] when the update fails.
  Future<void> updateNickname(String credentialId, String? nickname) async {
    final update = OZStoredCredentialUpdate(nickname: nickname);
    await updateCredential(credentialId, update);
  }

  /// Sets a credential as the primary credential for its contract.
  ///
  /// First unsets `isPrimary = true` on every other matching credential
  /// (best effort: per-record errors are swallowed because the new primary
  /// is set regardless), then writes `isPrimary = true` on the target
  /// credential.
  ///
  /// Marked [internal] because the wallet lifecycle layer drives primary
  /// assignment.
  ///
  /// Throws [SmartAccountCredentialNotFound] when the credential does not exist and
  /// [SmartAccountStorageWriteFailed] when the write fails.
  @internal
  Future<void> setPrimary(String credentialId) async {
    final canonicalId = ozCanonicalCredentialId(credentialId);
    final credential = (await _findRecord(canonicalId)).record;
    if (credential == null) {
      throw SmartAccountCredentialException.notFound(canonicalId);
    }

    final contractId = credential.contractId;
    final List<OZStoredCredential> allCredentials = contractId != null
        ? await _storage.getByContract(contractId)
        : await _storage.getAll();

    for (final cred in allCredentials) {
      if (cred.isPrimary && cred.credentialId != credential.credentialId) {
        try {
          await _storage.update(
            cred.credentialId,
            const OZStoredCredentialUpdate(isPrimary: false),
          );
        } catch (_) {
          // why: best-effort. The new primary is set regardless. Two
          // credentials briefly marked primary only affects which one
          // wins on auto-connect (first match wins), not correctness.
        }
      }
    }

    await _updateRecord(
      canonicalId,
      const OZStoredCredentialUpdate(isPrimary: true),
    );
  }

  /// Clears every credential from storage. Irreversible; intended for
  /// account-deletion or reset flows.
  ///
  /// Throws [SmartAccountStorageWriteFailed] when clearing fails.
  Future<void> clearAll() async {
    try {
      await _storage.clear();
    } on SmartAccountStorageException {
      rethrow;
    } catch (e) {
      throw SmartAccountStorageException.writeFailed('all', cause: e);
    }
  }

  /// Reads the record of [canonicalId], stored under that spelling or under
  /// its padded spelling, which apps may have passed to the writers. When
  /// both entries exist, the one with status `deployed` and a birth WASM
  /// hash wins, otherwise the canonical one.
  Future<({OZStoredCredential? record, bool hasPaddedEntry})> _findRecord(
    String canonicalId,
  ) async {
    final paddedId = ozPaddedCredentialId(canonicalId);
    try {
      final canonical = await _storage.get(canonicalId);
      final padded = paddedId == canonicalId
          ? null
          : await _storage.get(paddedId);
      final OZStoredCredential? record;
      if (canonical == null) {
        record = padded;
      } else if (padded != null &&
          ozIsApproved(padded) &&
          !ozIsApproved(canonical)) {
        record = padded;
      } else {
        record = canonical;
      }
      return (record: record, hasPaddedEntry: padded != null);
    } on SmartAccountStorageException {
      rethrow;
    } catch (e) {
      throw SmartAccountStorageException.readFailed(canonicalId, cause: e);
    }
  }

  /// Applies [update] to the record of [canonicalId]. A record found under
  /// the padded spelling is saved under [canonicalId] with every field, and
  /// the padded entry is removed.
  Future<void> _updateRecord(
    String canonicalId,
    OZStoredCredentialUpdate update,
  ) async {
    final found = await _findRecord(canonicalId);
    final record = found.record;
    if (record == null) {
      throw SmartAccountCredentialException.notFound(canonicalId);
    }
    if (!found.hasPaddedEntry) {
      try {
        await _storage.update(canonicalId, update);
      } on SmartAccountException {
        rethrow;
      } catch (e) {
        throw SmartAccountStorageException.writeFailed(canonicalId, cause: e);
      }
      return;
    }
    await _saveRecord(
      record.applyUpdate(update).copyWith(credentialId: canonicalId),
      removePadded: true,
    );
  }

  /// Saves [record] under its canonical ID and, with [removePadded], removes
  /// the entry under the padded spelling.
  Future<void> _saveRecord(
    OZStoredCredential record, {
    required bool removePadded,
  }) async {
    final canonicalId = record.credentialId;
    try {
      await _storage.save(record);
      if (removePadded) {
        await _storage.delete(ozPaddedCredentialId(canonicalId));
      }
    } on SmartAccountStorageException {
      rethrow;
    } catch (e) {
      throw SmartAccountStorageException.writeFailed(canonicalId, cause: e);
    }
  }

  /// Removes the record of [canonicalId] under both spellings.
  Future<void> _deleteRecord(String canonicalId) async {
    final paddedId = ozPaddedCredentialId(canonicalId);
    try {
      await _storage.delete(canonicalId);
      if (paddedId != canonicalId) await _storage.delete(paddedId);
    } on SmartAccountStorageException {
      rethrow;
    } catch (e) {
      throw SmartAccountStorageException.writeFailed(canonicalId, cause: e);
    }
  }
}

/// Result of synchronising every credential against on-chain state.
///
/// Returned by [OZCredentialManager.syncAll]; carries the count of
/// credentials confirmed as deployed (and removed from storage), the
/// count still pending deployment, and the count whose deployment is
/// marked as failed.
class OZSyncResult {
  /// Constructs a sync result with the supplied counts.
  const OZSyncResult({
    required this.deployed,
    required this.pending,
    required this.failed,
  });

  /// Number of credentials confirmed as deployed on-chain. The
  /// corresponding credential rows have been removed from storage.
  final int deployed;

  /// Number of credentials still pending deployment.
  final int pending;

  /// Number of credentials whose deployment is marked as failed.
  final int failed;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! OZSyncResult) return false;
    return other.deployed == deployed &&
        other.pending == pending &&
        other.failed == failed;
  }

  @override
  int get hashCode => Object.hash(deployed, pending, failed);

  @override
  String toString() =>
      'OZSyncResult(deployed: $deployed, pending: $pending, failed: $failed)';
}

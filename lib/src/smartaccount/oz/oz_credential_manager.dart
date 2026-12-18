// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:meta/meta.dart';

import '../../soroban/contract_address_guard.dart';
import '../core/smart_account_errors.dart';
import '../core/smart_account_utils.dart';
import 'oz_base64url.dart';
import 'oz_internal_pipeline_interfaces.dart';
import 'oz_smart_account_events.dart';
import 'oz_storage_adapter.dart';
import 'oz_wallet_provenance.dart';

/// Manages the lifecycle of OpenZeppelin smart-account credentials.
///
/// Provides operations for creating, querying, updating, syncing and
/// deleting stored passkey credentials. A record stays stored after its
/// wallet is created or connected; status `deployed` with a birth WASM hash
/// marks a wallet this device verified.
///
/// [sync] checks a record by its kind: the record of a wallet's birth
/// signer, the record of a passkey added to a wallet (it holds a context
/// rule ID), or a record of neither kind.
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

  /// Checks the record of [credentialId] against the chain and returns
  /// whether its passkey is a signer of its wallet.
  ///
  /// - The record of a wallet's birth signer is checked at its wallet or,
  ///   without one, at the address derived for the configured deployer; no
  ///   wallet there gives `false`. The result is whether context rule 0 is
  ///   unexpired and holds the passkey exactly once. Without this device's
  ///   approval, the wallet's creation must first verify with the record's
  ///   passkey as birth signer; once it verifies and rule 0 is read, a
  ///   `failed` or `occupied` record returns to `pending`, also when the
  ///   result is `false`. The record is not approved. A creation that
  ///   contradicts the birth profile or the accepted lists marks the record
  ///   `occupied` with the reason in `deploymentError` and gives `false`.
  /// - The record of an added passkey gives `false` when its wallet is
  ///   absent, otherwise whether its context rule is unexpired and holds the
  ///   passkey exactly once; a record of an addition this device made is
  ///   then approved. When the signer is missing and the stored addition
  ///   transaction failed, an unapproved record becomes `failed`.
  /// - Any other record gives `false`.
  ///
  /// A check that fails emits [OZSmartAccountEventCredentialSyncFailed],
  /// then throws, and leaves the record unchanged.
  ///
  /// Throws [SmartAccountCredentialNotFound] when no record exists,
  /// [SmartAccountStorageReadFailed] when the read fails,
  /// [SmartAccountWalletProvenanceUnverified] when the wallet's creation
  /// cannot be verified, [SmartAccountWalletIndexerBehind] when the indexer
  /// has not yet caught up, and the error of a failed request.
  Future<bool> sync(String credentialId) async =>
      await _sync(ozCanonicalCredentialId(credentialId)) ==
      OZCredentialSyncOutcome.deployed;

  /// Synchronises every stored credential with [sync] and reports the
  /// outcome of each; a credential whose sync throws is reported with its
  /// error, and the others are still synced.
  ///
  /// Throws [SmartAccountStorageReadFailed] when reading credentials fails.
  Future<OZSyncResult> syncAll() async {
    final all = await getAllCredentials();
    final outcomes = <String, OZCredentialSyncOutcome>{};
    final errors = <String, Object>{};
    for (final stored in all) {
      var credentialId = stored.credentialId;
      try {
        credentialId = ozCanonicalCredentialId(credentialId);
        // The padded and the unpadded entry of one credential sync once.
        if (outcomes.containsKey(credentialId)) continue;
        outcomes[credentialId] = await _sync(credentialId);
      } on Exception catch (e) {
        outcomes[credentialId] = OZCredentialSyncOutcome.error;
        errors[credentialId] = e;
      }
    }
    int count(OZCredentialSyncOutcome outcome) =>
        outcomes.values.where((value) => value == outcome).length;
    return OZSyncResult(
      deployed: count(OZCredentialSyncOutcome.deployed),
      pending: count(OZCredentialSyncOutcome.pending),
      failed: count(OZCredentialSyncOutcome.failed),
      occupied: count(OZCredentialSyncOutcome.occupied),
      signerAbsent: count(OZCredentialSyncOutcome.signerAbsent),
      notApplicable: count(OZCredentialSyncOutcome.notApplicable),
      outcomes: Map.unmodifiable(outcomes),
      errors: Map.unmodifiable(errors),
    );
  }

  /// Deletes a credential from storage after a [sync] that returns `false`.
  ///
  /// Runs [sync] first and refuses the deletion when it returns `true` or
  /// throws, except when it throws because the wallet's creation can never
  /// be verified ([SmartAccountWalletProvenanceReason.isPermanent]). A
  /// `false` result permits deletion; it does not prove that the passkey has
  /// no authority over the wallet. After the deletion an
  /// [OZSmartAccountEventCredentialDeleted] event is emitted.
  ///
  /// Throws [SmartAccountCredentialNotFound] when the credential is missing,
  /// [SmartAccountStorageReadFailed] naming [clearAll] when it cannot be
  /// read, [SmartAccountCredentialInvalid] when its passkey is a signer of
  /// its wallet, the error of a sync that throws, and
  /// [SmartAccountStorageWriteFailed] when deletion fails.
  @override
  Future<void> deleteCredential({required String credentialId}) async {
    final canonicalId = ozCanonicalCredentialId(credentialId);
    var isSigner = false;
    try {
      isSigner = await _sync(canonicalId) == OZCredentialSyncOutcome.deployed;
    } on SmartAccountStorageReadFailed catch (e) {
      throw SmartAccountStorageReadFailed(
        'Credential $canonicalId cannot be read from storage, so it cannot '
        'be deleted alone. clearAll() removes every stored credential.',
        e,
      );
    } on SmartAccountWalletProvenanceUnverified catch (e) {
      // A creation that can never be verified leaves nothing to protect.
      if (e.reason?.isPermanent != true) rethrow;
    }
    if (isSigner) {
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

  /// Clears every credential and the session from storage and ends the
  /// in-memory connection, without any check. Irreversible; intended for
  /// account-deletion or reset flows. Emits
  /// [OZSmartAccountEventWalletDisconnected] when it ends a connection.
  ///
  /// The session is cleared and the connection ends also when clearing the
  /// credentials fails.
  ///
  /// Throws [SmartAccountStorageWriteFailed] when clearing the credentials
  /// or the session fails.
  Future<void> clearAll() async {
    Object? failure;
    try {
      await _storage.clear();
    } catch (e) {
      failure = e;
    }
    try {
      await _storage.clearSession();
    } catch (e) {
      failure ??= e;
    }
    await _kit.endConnection();
    if (failure is SmartAccountStorageException) throw failure;
    if (failure != null) {
      throw SmartAccountStorageException.writeFailed('all', cause: failure);
    }
  }

  /// Runs [sync] for the record of [canonicalId] and returns its outcome.
  Future<OZCredentialSyncOutcome> _sync(String canonicalId) async {
    final record = (await _findRecord(canonicalId)).record;
    if (record == null) {
      throw SmartAccountCredentialException.notFound(canonicalId);
    }
    try {
      final provenance = OZWalletProvenance(_kit);
      final credentialId = ozBase64UrlDecode(canonicalId);
      final derived = await provenance.derivedAddresses(credentialId);
      switch (ozRecordKind(record, derived)) {
        case OZRecordKind.birthSigner:
          return await _syncBirthSigner(
            provenance,
            record,
            credentialId,
            configuredAddress: derived.first,
          );
        case OZRecordKind.secondary:
          return await _syncAddition(provenance, record, credentialId);
        case OZRecordKind.neither:
          return OZCredentialSyncOutcome.notApplicable;
      }
    } on Exception catch (e, stackTrace) {
      _kit.events.emit(
        OZSmartAccountEventCredentialSyncFailed(
          credentialId: canonicalId,
          error: e,
          stackTrace: stackTrace,
        ),
      );
      rethrow;
    }
  }

  /// Syncs the record of a wallet's birth signer, checked at its wallet or,
  /// without one, at [configuredAddress].
  Future<OZCredentialSyncOutcome> _syncBirthSigner(
    OZWalletProvenance provenance,
    OZStoredCredential record,
    Uint8List credentialId, {
    required String configuredAddress,
  }) async {
    final recordContract = record.contractId ?? '';
    final contractId = recordContract.isEmpty
        ? configuredAddress
        : recordContract;
    final instances = await provenance.readInstances([contractId]);
    if (instances.entries.isEmpty) return _outcomeOf(record);
    if (ozIsApproved(record)) {
      return await provenance.holdsLiveRule(
            contractId: contractId,
            ruleId: 0,
            publicKey: record.publicKey,
            credentialId: credentialId,
          )
          ? OZCredentialSyncOutcome.deployed
          : OZCredentialSyncOutcome.signerAbsent;
    }
    try {
      await provenance.verifyBirth(
        contractId: contractId,
        credentialId: credentialId,
        publicKey: record.publicKey,
        localHash: record.deploymentTransactionHash,
        latestLedger: instances.latestLedger,
      );
    } on SmartAccountWalletOwnershipUnverified catch (e) {
      return _markOccupied(record, e.message);
    } on SmartAccountWalletProvenanceUnverified catch (e) {
      // These two reasons are proved by the wallet's own creation; the
      // others leave its birth unchecked.
      if (e.reason != SmartAccountWalletProvenanceReason.birthProfileMismatch &&
          e.reason !=
              SmartAccountWalletProvenanceReason.birthBuildNotAccepted) {
        rethrow;
      }
      return _markOccupied(record, e.message);
    }
    final holdsRule = await provenance.holdsLiveRule(
      contractId: contractId,
      ruleId: 0,
      publicKey: record.publicKey,
      credentialId: credentialId,
    );
    var synced = record;
    if (record.deploymentStatus == OZCredentialDeploymentStatus.failed ||
        record.deploymentStatus == OZCredentialDeploymentStatus.occupied) {
      synced = record.copyWith(
        deploymentStatus: OZCredentialDeploymentStatus.pending,
        deploymentError: null,
        setDeploymentError: true,
      );
      await saveRecord(synced);
    }
    return holdsRule ? OZCredentialSyncOutcome.deployed : _outcomeOf(synced);
  }

  /// Marks [record] occupied by a wallet whose creation contradicts it, for
  /// [reason].
  Future<OZCredentialSyncOutcome> _markOccupied(
    OZStoredCredential record,
    String reason,
  ) async {
    await saveRecord(
      record.copyWith(
        deploymentStatus: OZCredentialDeploymentStatus.occupied,
        deploymentError: reason,
        setDeploymentError: true,
      ),
    );
    return OZCredentialSyncOutcome.occupied;
  }

  /// Syncs the record of a passkey added to its wallet.
  Future<OZCredentialSyncOutcome> _syncAddition(
    OZWalletProvenance provenance,
    OZStoredCredential record,
    Uint8List credentialId,
  ) async {
    final contractId = record.contractId ?? '';
    if (contractId.isEmpty ||
        (await provenance.readInstances([contractId])).entries.isEmpty) {
      return _outcomeOf(record);
    }
    if (await provenance.holdsLiveRule(
      contractId: contractId,
      ruleId: record.contextRuleId!,
      publicKey: record.publicKey,
      credentialId: credentialId,
    )) {
      if (ozIsAdditionMarker(record)) {
        await saveRecord(ozApprovedAddition(record));
      }
      return OZCredentialSyncOutcome.deployed;
    }
    final hash = record.deploymentTransactionHash;
    if (!ozIsApproved(record) &&
        record.deploymentStatus != OZCredentialDeploymentStatus.failed &&
        hash != null &&
        await provenance.transactionSucceeded(hash) == false) {
      await saveRecord(
        record.copyWith(
          deploymentStatus: OZCredentialDeploymentStatus.failed,
          deploymentError:
              'The transaction $hash that adds the passkey failed.',
          setDeploymentError: true,
        ),
      );
      return OZCredentialSyncOutcome.failed;
    }
    return _outcomeOf(record);
  }

  /// The sync outcome of [record] when its passkey is not a signer of its
  /// wallet.
  static OZCredentialSyncOutcome _outcomeOf(OZStoredCredential record) =>
      switch (record.deploymentStatus) {
        OZCredentialDeploymentStatus.pending => OZCredentialSyncOutcome.pending,
        OZCredentialDeploymentStatus.failed => OZCredentialSyncOutcome.failed,
        OZCredentialDeploymentStatus.occupied =>
          OZCredentialSyncOutcome.occupied,
        OZCredentialDeploymentStatus.deployed =>
          OZCredentialSyncOutcome.signerAbsent,
      };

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

/// What [OZCredentialManager.syncAll] found for one credential.
enum OZCredentialSyncOutcome {
  /// The passkey is a signer of its wallet: [OZCredentialManager.sync]
  /// returned `true`.
  deployed,

  /// The record has status `pending` after the sync.
  pending,

  /// The record has status `failed` after the sync.
  failed,

  /// The record has status `occupied` after the sync: its address holds a
  /// wallet whose creation contradicts the record.
  occupied,

  /// The record has status `deployed`, but the sync did not find its
  /// passkey as a signer of its wallet.
  signerAbsent,

  /// A record of neither kind: no context rule ID and a wallet off the
  /// addresses derived from its credential. The sync does not check it.
  notApplicable,

  /// The sync threw; [OZSyncResult.errors] holds the error.
  error,
}

/// Result of [OZCredentialManager.syncAll]: the outcome of every stored
/// credential and the number of credentials per outcome.
class OZSyncResult {
  /// Constructs a sync result with the supplied counts, outcomes and errors.
  const OZSyncResult({
    required this.deployed,
    required this.pending,
    required this.failed,
    this.occupied = 0,
    this.signerAbsent = 0,
    this.notApplicable = 0,
    this.outcomes = const <String, OZCredentialSyncOutcome>{},
    this.errors = const <String, Object>{},
  });

  /// Number of credentials whose passkey is a signer of their wallet.
  final int deployed;

  /// Number of credentials with status `pending` after the sync.
  final int pending;

  /// Number of credentials with status `failed` after the sync.
  final int failed;

  /// Number of credentials with status `occupied` after the sync.
  final int occupied;

  /// Number of credentials with status `deployed` whose passkey the sync did
  /// not find as a signer of their wallet.
  final int signerAbsent;

  /// Number of records of neither kind, which the sync does not check.
  final int notApplicable;

  /// The outcome per credential ID.
  final Map<String, OZCredentialSyncOutcome> outcomes;

  /// The error per credential ID whose sync threw.
  final Map<String, Object> errors;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! OZSyncResult) return false;
    return other.deployed == deployed &&
        other.pending == pending &&
        other.failed == failed &&
        other.occupied == occupied &&
        other.signerAbsent == signerAbsent &&
        other.notApplicable == notApplicable &&
        const MapEquality<String, OZCredentialSyncOutcome>().equals(
          other.outcomes,
          outcomes,
        ) &&
        const MapEquality<String, Object>().equals(other.errors, errors);
  }

  @override
  int get hashCode => Object.hash(
    deployed,
    pending,
    failed,
    occupied,
    signerAbsent,
    notApplicable,
    const MapEquality<String, OZCredentialSyncOutcome>().hash(outcomes),
    const MapEquality<String, Object>().hash(errors),
  );

  @override
  String toString() =>
      'OZSyncResult(deployed: $deployed, pending: $pending, failed: $failed, '
      'occupied: $occupied, signerAbsent: $signerAbsent, '
      'notApplicable: $notApplicable, errors: ${errors.length})';
}

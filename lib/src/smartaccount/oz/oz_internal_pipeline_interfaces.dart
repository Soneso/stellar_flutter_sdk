// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:typed_data';

import 'package:meta/meta.dart';

import '../../key_pair.dart';
import '../../soroban/soroban_server.dart';
import '../../stellar_sdk.dart';
import '../../xdr/xdr.dart';
import 'oz_builders.dart';
import 'oz_indexer_client.dart';
import 'oz_relayer_client.dart';
import 'oz_selected_signer.dart';
import 'oz_external_signer_manager.dart';
import 'oz_smart_account_config.dart';
import 'oz_smart_account_events.dart';
import 'oz_smart_account_types.dart';
import 'oz_storage_adapter.dart';
import 'oz_submission_routing.dart';
import 'oz_transaction_operations.dart';
import 'oz_validation.dart';

// Internal interfaces shared by the operations classes. Not re-exported by
// the public barrel; imported privately by the operations layer and accessible
// to test code via deep `src/` imports. Each interface intentionally exposes
// only the methods the transaction pipeline calls; tests can satisfy any of
// them with a minimal stub.

/// Internal abstraction over the credential store the transaction pipeline
/// reaches through. Concrete implementations are supplied by the wallet
/// lifecycle layer.
@internal
abstract class OZCredentialManagerInterface {
  /// Looks up a stored credential by its Base64URL-encoded ID, returning
  /// `null` when no entry exists.
  Future<OZStoredCredential?> getCredential(String credentialId);

  /// Updates the `lastUsedAt` timestamp on the stored credential, if present.
  Future<void> updateLastUsed(String credentialId);
}

/// Internal abstraction over the context-rule manager the transaction
/// pipeline reaches through. Concrete implementations are supplied by the
/// context-rule manager layer.
@internal
abstract class OZContextRuleManagerInterface {
  /// Returns the parsed context rules stored on the connected smart account
  /// below the scan ceiling, expired rules included.
  Future<List<OZParsedContextRule>> listContextRules();

  /// Resolves the context rule IDs that apply to the given auth entry under
  /// the supplied signers and pre-fetched context rules. Implementations
  /// must accept the [contextRules] returned by [listContextRules].
  /// With [latestLedger], rules whose `validUntil` lies before that ledger
  /// are left out.
  Future<List<int>> resolveContextRuleIdsForEntry(
    XdrSorobanAuthorizationEntry entry,
    List<OZSmartAccountSigner> signers,
    List<OZParsedContextRule> contextRules, {
    required int? latestLedger,
  });

  /// Returns the raw on-chain `ScVal` representations of the stored context
  /// rules below the scan ceiling, used to discover external-signer key data
  /// when local storage does not have the credential.
  Future<List<XdrSCVal>> getAllContextRules();

  /// Returns the number of context rules stored on the connected smart
  /// account, expired rules included.
  Future<int> getContextRulesCount();

  /// Returns the raw on-chain `ScVal` representation of a single rule
  /// identified by [id]. Sibling managers (signer manager, policy manager)
  /// use this together with [parseContextRule] to translate a value-form
  /// signer or policy lookup into the on-chain numeric ID before issuing
  /// the matching `remove_signer` / `remove_policy` invocation.
  Future<XdrSCVal> getContextRule(int id);

  /// Parses a raw context-rule `ScVal` into a [OZParsedContextRule]
  /// instance. Exposed via the interface (rather than a class-level
  /// method) so the sibling managers can drive the parser through the
  /// kit's `contextRuleManager` accessor.
  OZParsedContextRule parseContextRule(XdrSCVal scVal);
}

/// Internal abstraction over the multi-signer manager the
/// state-changing managers route through when the caller supplies a
/// non-empty `selectedSigners` list.
///
/// Sibling managers (signer, policy, context-rule) call
/// [submitWithMultipleSigners] through this interface so they avoid
/// the circular import between the concrete `OZMultiSignerManager` and
/// the kit interface that exposes it. The interface declares only the
/// surface the routing helpers need; the multi-signer manager retains
/// its richer typed API for direct consumer use.
@internal
abstract class OZMultiSignerManagerInterface {
  /// Submits [hostFunction] under the [selectedSigners] list, returning
  /// the same [OZTransactionResult] the concrete manager would yield. The
  /// optional [forceMethod] mirrors the named parameter on the concrete
  /// implementation and forces submission via RPC or relayer respectively
  /// instead of letting the SDK pick automatically.
  /// The optional [resolveContextRuleIds] supplies the context rule IDs
  /// for each smart account auth entry and replaces the automatic resolution.
  Future<OZTransactionResult> submitWithMultipleSigners({
    required XdrHostFunction hostFunction,
    required List<OZSelectedSigner> selectedSigners,
    OZSubmissionMethod? forceMethod,
    OZResolveContextRuleIds? resolveContextRuleIds,
  });

  /// Validates [selectedSigners] the way the multi-signer pipeline does,
  /// without any network request.
  Future<void> validateSelectedSigners(List<OZSelectedSigner> selectedSigners);

  /// Submits [hostFunction] under [selectedSigners] with the given
  /// [mutationIntent]. [onSubmitted] receives the transaction hash once
  /// known, before polling; [onOutcome] receives what the submission learned
  /// about the transaction.
  Future<OZTransactionResult> submitWithMultipleSignersWithIntent({
    required XdrHostFunction hostFunction,
    required List<OZSelectedSigner> selectedSigners,
    OZSubmissionMethod? forceMethod,
    OZResolveContextRuleIds? resolveContextRuleIds,
    required OZMutationIntent mutationIntent,
    FutureOr<void> Function(String hash)? onSubmitted,
    void Function(OZSubmissionOutcome outcome)? onOutcome,
  });
}

/// Internal interface the transaction and wallet operations expect their
/// owning kit to satisfy. Concrete implementations are supplied by the
/// smart-account kit layer; this interface keeps the operations classes
/// independent of any one kit implementation and supports test doubles.
@internal
abstract class OZSmartAccountKitInterface {
  /// The configuration in effect on this kit.
  OZSmartAccountConfig get config;

  /// Soroban RPC client used for simulation, submission, and lookups.
  SorobanServer get sorobanServer;

  /// Event emitter for lifecycle notifications. Operations emit signing,
  /// submission, and connection events through this emitter.
  OZSmartAccountEventEmitter get events;

  /// Indexer client, when configured. `null` when the kit has no indexer.
  OZIndexerClient? get indexerClient;

  /// Relayer client, when configured. `null` when the kit has no relayer.
  OZRelayerClient? get relayerClient;

  /// Horizon client from which the kit reads a wallet's creation transaction
  /// when the RPC no longer holds it; `null` when no Horizon server is
  /// configured for the network.
  StellarSDK? get horizon;

  /// Credential manager exposed for transaction-pipeline use.
  OZCredentialManagerInterface get credentialManager;

  /// Context-rule manager exposed for transaction-pipeline use.
  OZContextRuleManagerInterface get contextRuleManager;

  /// Returns the deployer keypair, without a secret for a
  /// [OZSmartAccountConfig.deployerSigner]. Asynchronous because the default
  /// deployer is derived from a fixed seed.
  Future<KeyPair> getDeployer();

  /// Returns the storage adapter currently in use by the kit.
  OZStorageAdapter getStorage();

  /// Returns the active connected state, throwing [SmartAccountWalletNotConnected] when
  /// no wallet is connected.
  ///
  /// Implementations route the paired read of credential ID + contract ID
  /// through their state-mutation lock so callers always observe a coherent
  /// snapshot relative to [setConnectedState] / `disconnect` / `close`.
  Future<OZConnectedState> requireConnected();

  /// Sets the kit's connected state to the supplied credential and contract.
  ///
  /// Implementations route both scalar field writes through their
  /// state-mutation lock so concurrent [requireConnected] / `disconnect` /
  /// `close` calls observe a coherent (credentialId, contractId) pair.
  Future<void> setConnectedState({
    required String credentialId,
    required String contractId,
  });

  /// Sets the kit's connected state to a headless connection bound to
  /// [contractId] with no passkey credential.
  ///
  /// Implementations route the field writes through their state-mutation
  /// lock so concurrent [requireConnected] / `disconnect` / `close` calls
  /// observe a coherent state in which a contract is bound but no credential
  /// is present.
  Future<void> setHeadlessConnectedState({required String contractId});

  /// Removes the stored session when it names this contract, and disconnects
  /// the kit when it is connected to this contract. Any other connection and
  /// any other session stay untouched. A failure to remove the stored session
  /// is dropped, so the error that led here reaches the caller.
  Future<void> dropRefusedWallet(String contractId);

  /// Removes the stored session when it names this contract.
  Future<void> removeSessionIfFor(String contractId);

  /// Ends the in-memory connection without touching storage, and emits
  /// [OZSmartAccountEventWalletDisconnected] when a wallet was connected.
  Future<void> endConnection();

  /// The value of the connection generation, which every write of the
  /// connection state raises.
  int get connectionGeneration;

  /// Ends the in-memory connection when it is still the connection of
  /// [credentialId] and [contractId] at [generation], and returns whether it
  /// ended it. Emits nothing and touches no storage.
  Future<bool> endConnectionIf({
    required int generation,
    required String credentialId,
    required String contractId,
  });

  /// The currently connected smart-account contract address, or `null`
  /// when no wallet is connected. Distinct from [requireConnected]: the
  /// throwing path is for state-changing flows that cannot proceed
  /// unconnected; this nullable accessor supports query methods that
  /// gracefully degrade to an empty result when no wallet is bound to
  /// the kit.
  String? get contractId;

  /// The unified external-signer manager, constructed by the kit from the
  /// supplied configuration. Non-null; provides in-memory keypair
  /// registration and adapter-backed signing for both G-address wallet
  /// signers and Ed25519 external signers.
  OZExternalSignerManager get externalSigners;

  /// The multi-signer manager handle exposed through the kit
  /// interface. Typed as [Object] to avoid a circular import between
  /// the pipeline interfaces and the concrete manager classes; cast to
  /// the concrete `OZMultiSignerManager` (or to
  /// [OZMultiSignerManagerInterface] for pipeline-internal use) when
  /// the call site needs the typed surface.
  Object get multiSignerManager;
}

/// Internal abstraction over the credential-store mutations the wallet
/// lifecycle reaches through. Concrete implementations are supplied by the
/// credential-manager layer.
@internal
abstract class OZWalletCredentialManagerInterface
    implements OZCredentialManagerInterface {
  /// Persists a freshly-registered credential in `pending` status with the
  /// supplied metadata.
  Future<OZStoredCredential> createPendingCredential({
    required String credentialId,
    required Uint8List publicKey,
    required String contractId,
    String? nickname,
    List<String>? transports,
    String? deviceType,
    bool? backedUp,
  });

  /// Saves [record] when no record of its credential exists; throws
  /// `SmartAccountCredentialException.alreadyExists` otherwise.
  Future<void> saveNewRecord(OZStoredCredential record);

  /// Replaces the record of [record]'s credential with every field of
  /// [record].
  Future<void> saveRecord(OZStoredCredential record);

  /// Deletes a credential from local storage. Throws
  /// `SmartAccountCredentialException.notFound` when the credential id does not exist.
  Future<void> deleteCredential({required String credentialId});
}

/// Interface the wallet operations expect the owning kit to satisfy.
/// Extends the transaction-pipeline interface with the wallet-lifecycle
/// methods specific to wallet creation, connection, and deployment.
@internal
abstract class OZSmartAccountWalletKitInterface
    implements OZSmartAccountKitInterface {
  /// Credential manager with full lifecycle write access.
  @override
  OZWalletCredentialManagerInterface get credentialManager;

  /// Transaction operations exposed for autoFund flows in createWallet and
  /// deployPendingCredential.
  OZTransactionOperations get transactionOperations;
}

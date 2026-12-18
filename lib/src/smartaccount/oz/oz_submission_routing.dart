// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:meta/meta.dart';

import '../../account.dart';
import '../../key_pair.dart';
import '../../soroban/sac_client.dart';
import '../../soroban/soroban_server.dart';
import '../../xdr/xdr.dart';
import '../core/smart_account_errors.dart';
import 'oz_internal_pipeline_interfaces.dart';
import 'oz_selected_signer.dart';
import 'oz_smart_account_config.dart';
import 'oz_smart_account_types.dart';
import 'oz_transaction_operations.dart';
import 'oz_validation.dart';

/// Routes a host-function submission to the single-signer or multi-signer
/// pipeline based on whether [selectedSigners] is empty.
///
/// Shared by the signer, policy, and context-rule managers so the
/// single-vs-multi dispatch lives in one place. An empty [selectedSigners]
/// list uses the connected-passkey single-signer path
/// ([OZTransactionOperations.submitWithIntent]); a non-empty list routes to
/// [OZMultiSignerManagerInterface.submitWithMultipleSignersWithIntent].
/// [onSubmitted] receives the transaction hash once known, before polling;
/// [onOutcome] receives what the submission learned about the transaction.
@internal
Future<OZTransactionResult> ozRouteSubmission(
  OZSmartAccountWalletKitInterface kit,
  XdrHostFunction hostFunction,
  List<OZSelectedSigner> selectedSigners,
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds, {
  required OZMutationIntent mutationIntent,
  FutureOr<void> Function(String hash)? onSubmitted,
  void Function(OZSubmissionOutcome outcome)? onOutcome,
}) {
  if (selectedSigners.isEmpty) {
    return kit.transactionOperations.submitWithIntent(
      hostFunction: hostFunction,
      auth: const <XdrSorobanAuthorizationEntry>[],
      forceMethod: forceMethod,
      resolveContextRuleIds: resolveContextRuleIds,
      mutationIntent: mutationIntent,
      onSubmitted: onSubmitted,
      onOutcome: onOutcome,
    );
  }
  final manager = kit.multiSignerManager as OZMultiSignerManagerInterface;
  return manager.submitWithMultipleSignersWithIntent(
    hostFunction: hostFunction,
    selectedSigners: selectedSigners,
    forceMethod: forceMethod,
    resolveContextRuleIds: resolveContextRuleIds,
    mutationIntent: mutationIntent,
    onSubmitted: onSubmitted,
    onOutcome: onOutcome,
  );
}

/// Resolves the submission method for a transaction: honours an explicit
/// [forceMethod], otherwise selects the relayer when one is configured on the
/// [kit] and falls back to direct RPC submission.
@internal
OZSubmissionMethod ozResolveSubmissionMethod(
  OZSmartAccountKitInterface kit,
  OZSubmissionMethod? forceMethod,
) {
  if (forceMethod != null) return forceMethod;
  return kit.relayerClient != null
      ? OZSubmissionMethod.relayer
      : OZSubmissionMethod.rpc;
}

/// Whether [authEntries] hold a source-account entry, which makes a relayer
/// submission send the signed envelope (Mode 2), because the relayer needs a
/// fully signed envelope to fee-bump in that case.
@internal
bool ozHasSourceAccountAuth(List<XdrSorobanAuthorizationEntry> authEntries) =>
    authEntries.any(
      (entry) =>
          entry.credentials.discriminant ==
          XdrSorobanCredentialsType.SOROBAN_CREDENTIALS_SOURCE_ACCOUNT,
    );

/// Validates the signing input of a submission the way its pipeline does:
/// a passkey connection when [selectedSigners] is empty, otherwise the
/// selected signers through
/// [OZMultiSignerManagerInterface.validateSelectedSigners]. Entry points run
/// it before [ozRefuseDeployerEnvelopeSource] so that input errors take
/// precedence over the refusal.
@internal
Future<void> ozValidateSigningInput(
  OZSmartAccountKitInterface kit,
  List<OZSelectedSigner> selectedSigners,
) async {
  final connected = await kit.requireConnected();
  if (selectedSigners.isEmpty) {
    ozRequirePasskeyConnection(connected);
  } else {
    await (kit.multiSignerManager as OZMultiSignerManagerInterface)
        .validateSelectedSigners(selectedSigners);
  }
}

/// Returns the passkey credential id of [connected] and rejects a headless
/// wallet on the single-passkey path. A kit connected via connectToContract
/// has no passkey credential (credentialId is null), so the single-passkey
/// submit path cannot sign; headless operations must use the multi-signer /
/// external-signer pipeline.
@internal
String ozRequirePasskeyConnection(OZConnectedState connected) {
  final credentialId = connected.credentialId;
  if (credentialId == null) {
    throw SmartAccountValidationException.invalidInput(
      'credentialId',
      'This kit is connected headlessly (no passkey); use the multi-signer '
          'pipeline with explicit selectedSigners for headless operations.',
    );
  }
  return credentialId;
}

/// Whether a transaction sent with [forceMethod] goes out as an envelope the
/// deployer sources: through the RPC or without a configured relayer.
@internal
bool ozSendsDeployerEnvelope(
  OZSmartAccountKitInterface kit,
  OZSubmissionMethod? forceMethod,
) =>
    ozResolveSubmissionMethod(kit, forceMethod) != OZSubmissionMethod.relayer ||
    kit.relayerClient == null;

/// Runs [ozRequireEnvelopeSource] for the deployer when [forceMethod] sends
/// an envelope. Callers run it before any prompt and any network request.
@internal
Future<void> ozRefuseDeployerEnvelopeSource(
  OZSmartAccountKitInterface kit,
  OZSubmissionMethod? forceMethod,
) async {
  if (ozSendsDeployerEnvelope(kit, forceMethod)) {
    await ozRequireEnvelopeSource(kit.config, await kit.getDeployer());
  }
}

/// Throws [SmartAccountTransactionSubmissionFailed] when [source] may not
/// source or pay a transaction envelope. [sourceAuthorization] tells that
/// the call needs the deployer's source-account authorization, which no
/// relayer can give.
@internal
Future<void> ozRequireEnvelopeSource(
  OZSmartAccountConfig config,
  KeyPair source, {
  bool sourceAuthorization = false,
}) async {
  final String who;
  if (config.deployerSigner != null && !source.canSign()) {
    who = 'The `deployerSigner` deployer';
  } else if (await OZSmartAccountConfig.isSharedDeployer(source)) {
    who = 'The shared default deployer, whose key is public,';
  } else if (!source.canSign()) {
    who = 'The deployer without a secret';
  } else {
    return;
  }
  throw SmartAccountTransactionException.submissionFailed(
    '$who ${source.accountId} cannot source or pay a transaction. '
    '${sourceAuthorization ? ozSourceAuthorizationAdvice : ozRelayerRouteAdvice}',
  );
}

/// The advice of a refusal that a submission through the relayer resolves.
@internal
const ozRelayerRouteAdvice =
    'Configure a `relayerUrl` and submit through the relayer.';

/// The advice of a refusal for a call that needs the deployer's
/// source-account authorization.
@internal
const ozSourceAuthorizationAdvice =
    "This call needs the deployer's source-account authorization, which a "
    'relayer cannot replace: set a `deployerKeypair` with its secret key.';

/// The failure for a missing deployer account [accountId] that would source
/// a transaction envelope.
@internal
SmartAccountTransactionSubmissionFailed ozSourceAccountMissing(
  String accountId,
) => SmartAccountTransactionException.submissionFailed(
  "The transaction's source account $accountId must exist on-chain. Fund "
  "this account. A call that does not need this account's authorization can "
  'go through a relayer instead.',
);

/// A new simulation source: the null account
/// [SACClient.READ_ONLY_SOURCE_ACCOUNT_ID] with sequence 0. It provides
/// simulation input only, never a sequence or fees, and needs no account
/// request.
@internal
Account ozSimulationSource() =>
    Account(SACClient.READ_ONLY_SOURCE_ACCOUNT_ID, BigInt.zero);

/// What the SDK knows about a transaction it tried to submit.
@internal
sealed class OZSubmissionOutcome {
  const OZSubmissionOutcome();
}

/// The transaction never left the device, or the network or the relayer
/// refused it; [error] reports why.
@internal
final class OZSubmissionNotSent extends OZSubmissionOutcome {
  /// Creates the outcome with the error to report.
  const OZSubmissionNotSent(this.error);

  /// The error that ends the submission.
  final SmartAccountException error;
}

/// The transaction may have been submitted, but its result is unknown: the
/// request failed in transport or timed out, or polling ended without a
/// result.
@internal
final class OZSubmissionUncertain extends OZSubmissionOutcome {
  /// Creates the outcome with the [hash] when known and the [error] to
  /// report.
  const OZSubmissionUncertain(this.hash, this.error);

  /// The transaction hash, when the SDK knows it.
  final String? hash;

  /// The error that ends the submission.
  final SmartAccountException error;
}

/// The network applied the transaction.
@internal
final class OZSubmissionKnown extends OZSubmissionOutcome {
  /// Creates the outcome of the applied transaction [hash] and its RPC
  /// [response].
  const OZSubmissionKnown(this.hash, this.response);

  /// The transaction hash.
  final String hash;

  /// The RPC answer for the applied transaction.
  final GetTransactionResponse response;

  /// Whether the transaction succeeded.
  bool get successful =>
      response.status == GetTransactionResponse.STATUS_SUCCESS;
}

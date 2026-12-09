// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'package:meta/meta.dart';

import '../../account.dart';
import '../../key_pair.dart';
import '../../soroban/sac_client.dart';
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
@internal
Future<OZTransactionResult> ozRouteSubmission(
  OZSmartAccountWalletKitInterface kit,
  XdrHostFunction hostFunction,
  List<OZSelectedSigner> selectedSigners,
  OZSubmissionMethod? forceMethod,
  OZResolveContextRuleIds? resolveContextRuleIds, {
  required OZMutationIntent mutationIntent,
}) {
  if (selectedSigners.isEmpty) {
    return kit.transactionOperations.submitWithIntent(
      hostFunction: hostFunction,
      auth: const <XdrSorobanAuthorizationEntry>[],
      forceMethod: forceMethod,
      resolveContextRuleIds: resolveContextRuleIds,
      mutationIntent: mutationIntent,
    );
  }
  final manager = kit.multiSignerManager as OZMultiSignerManagerInterface;
  return manager.submitWithMultipleSignersWithIntent(
    hostFunction: hostFunction,
    selectedSigners: selectedSigners,
    forceMethod: forceMethod,
    resolveContextRuleIds: resolveContextRuleIds,
    mutationIntent: mutationIntent,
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
/// source or pay a transaction envelope.
@internal
Future<void> ozRequireEnvelopeSource(
  OZSmartAccountConfig config,
  KeyPair source,
) async {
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
    '$who ${source.accountId} cannot source or pay a transaction. Use a '
    'relayer or a `deployerKeypair` with its secret.',
  );
}

/// The failure for a missing deployer account [accountId] that would source
/// and pay a transaction envelope.
@internal
SmartAccountTransactionSubmissionFailed ozFeePayingAccountMissing(
  String accountId,
) => SmartAccountTransactionException.submissionFailed(
  'The fee-paying source account $accountId must exist on-chain to submit '
  'this transaction. Use a relayer (fee sponsoring) so a sponsor account '
  'sources fees, or configure a dedicated `deployerKeypair` you control and '
  'fund that account.',
);

/// A new simulation source: the null account
/// [SACClient.READ_ONLY_SOURCE_ACCOUNT_ID] with sequence 0. It provides
/// simulation input only, never a sequence or fees, and needs no account
/// request.
@internal
Account ozSimulationSource() =>
    Account(SACClient.READ_ONLY_SOURCE_ACCOUNT_ID, BigInt.zero);

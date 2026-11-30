// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'package:meta/meta.dart';

import '../../xdr/xdr.dart';
import 'oz_internal_pipeline_interfaces.dart';
import 'oz_selected_signer.dart';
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

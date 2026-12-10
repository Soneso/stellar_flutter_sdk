// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:dio/dio.dart' as dio;
import 'package:stellar_flutter_sdk/src/smartaccount/oz/oz_internal_pipeline_interfaces.dart';
import 'package:stellar_flutter_sdk/src/smartaccount/oz/oz_smart_account_types.dart';
import 'package:stellar_flutter_sdk/src/smartaccount/oz/oz_submission_routing.dart';
import 'package:stellar_flutter_sdk/src/smartaccount/oz/oz_transaction_operations.dart';
import 'package:stellar_flutter_sdk/src/smartaccount/oz/oz_validation.dart';
import 'package:stellar_flutter_sdk/src/xdr/xdr.dart';

/// Recording mock of [OZTransactionOperations] used by manager tests
/// to assert that single-signer routing reaches the transaction
/// pipeline with the expected host function and options, without
/// performing any RPC interaction.
///
/// The mock extends the production class and overrides every public
/// surface that the OZ managers call (`submit`, `transfer`,
/// `contractCall`, `executeAndSubmit`, `fundWallet`,
/// `simulateAndExtractResult`). Each call records its arguments into
/// a typed record list and returns a canned [OZTransactionResult] from a
/// per-method default. Tests configure the canned outcomes by mutating
/// the public `*Default` fields and inspect captured calls through the
/// matching `*Calls` lists.
class MockOZTransactionOperations extends OZTransactionOperations {
  MockOZTransactionOperations(OZSmartAccountKitInterface kit) : super(kit);

  OZTransactionResult submitDefault = const OZTransactionResult(
    success: true,
    hash: 'mock-submit-hash',
  );

  OZTransactionResult transferDefault = const OZTransactionResult(
    success: true,
    hash: 'mock-transfer-hash',
  );

  OZTransactionResult contractCallDefault = const OZTransactionResult(
    success: true,
    hash: 'mock-contract-call-hash',
  );

  OZTransactionResult executeAndSubmitDefault = const OZTransactionResult(
    success: true,
    hash: 'mock-execute-hash',
  );

  String fundWalletDefault = '100.0000000';
  OZFundWalletResult? fundResultDefault;
  void Function()? onFund;

  /// Defaults to `XdrSCVal.forVoid()` so call sites that only need to assert
  /// the call happened do not need to wire a richer fixture.
  XdrSCVal simulateAndExtractResultDefault = XdrSCVal.forVoid();

  OZTransactionResult? Function(SubmitInvocation invocation)? submitOverride;

  /// Awaited before a submission answers: it may report what the submission
  /// learned through the invocation's callbacks, or throw.
  Future<void> Function(SubmitInvocation invocation)? onSubmit;

  XdrSCVal? Function(XdrHostFunction hostFunction)?
  simulateAndExtractResultOverride;

  final List<SubmitInvocation> submitCalls = <SubmitInvocation>[];
  final List<TransferInvocation> transferCalls = <TransferInvocation>[];
  final List<ContractCallInvocation> contractCallCalls =
      <ContractCallInvocation>[];
  final List<ExecuteAndSubmitInvocation> executeAndSubmitCalls =
      <ExecuteAndSubmitInvocation>[];
  final List<FundWalletInvocation> fundWalletCalls = <FundWalletInvocation>[];
  final List<XdrHostFunction> simulateAndExtractResultCalls =
      <XdrHostFunction>[];

  @override
  Future<OZTransactionResult> submit({
    required XdrHostFunction hostFunction,
    required List<XdrSorobanAuthorizationEntry> auth,
    OZSubmissionMethod? forceMethod,
    OZResolveContextRuleIds? resolveContextRuleIds,
    dio.CancelToken? cancelToken,
  }) => submitWithIntent(
    hostFunction: hostFunction,
    auth: auth,
    forceMethod: forceMethod,
    resolveContextRuleIds: resolveContextRuleIds,
    cancelToken: cancelToken,
    mutationIntent: OZMutationIntent.generic,
  );

  @override
  Future<OZTransactionResult> submitWithIntent({
    required XdrHostFunction hostFunction,
    required List<XdrSorobanAuthorizationEntry> auth,
    OZSubmissionMethod? forceMethod,
    OZResolveContextRuleIds? resolveContextRuleIds,
    dio.CancelToken? cancelToken,
    required OZMutationIntent mutationIntent,
    FutureOr<void> Function(String hash)? onSubmitted,
    void Function(OZSubmissionOutcome outcome)? onOutcome,
  }) async {
    final invocation = SubmitInvocation(
      hostFunction: hostFunction,
      auth: List<XdrSorobanAuthorizationEntry>.unmodifiable(auth),
      forceMethod: forceMethod,
      resolveContextRuleIds: resolveContextRuleIds,
      cancelToken: cancelToken,
      mutationIntent: mutationIntent,
      onSubmitted: onSubmitted,
      onOutcome: onOutcome,
    );
    submitCalls.add(invocation);
    await onSubmit?.call(invocation);
    final override = submitOverride?.call(invocation);
    return override ?? submitDefault;
  }

  @override
  Future<OZTransactionResult> transfer({
    required String tokenContract,
    required String recipient,
    required String amount,
    int? decimals,
    OZSubmissionMethod? forceMethod,
    OZResolveContextRuleIds? resolveContextRuleIds,
    dio.CancelToken? cancelToken,
  }) async {
    transferCalls.add(
      TransferInvocation(
        tokenContract: tokenContract,
        recipient: recipient,
        amount: amount,
        decimals: decimals,
        forceMethod: forceMethod,
        resolveContextRuleIds: resolveContextRuleIds,
        cancelToken: cancelToken,
      ),
    );
    return transferDefault;
  }

  @override
  Future<OZTransactionResult> contractCall({
    required String target,
    required String targetFn,
    List<XdrSCVal> targetArgs = const <XdrSCVal>[],
    OZSubmissionMethod? forceMethod,
    OZResolveContextRuleIds? resolveContextRuleIds,
    dio.CancelToken? cancelToken,
  }) async {
    contractCallCalls.add(
      ContractCallInvocation(
        target: target,
        targetFn: targetFn,
        targetArgs: List<XdrSCVal>.unmodifiable(targetArgs),
        forceMethod: forceMethod,
        resolveContextRuleIds: resolveContextRuleIds,
        cancelToken: cancelToken,
      ),
    );
    return contractCallDefault;
  }

  @override
  Future<OZTransactionResult> executeAndSubmit({
    required String target,
    required String targetFn,
    List<XdrSCVal> targetArgs = const <XdrSCVal>[],
    OZSubmissionMethod? forceMethod,
    OZResolveContextRuleIds? resolveContextRuleIds,
    dio.CancelToken? cancelToken,
  }) async {
    executeAndSubmitCalls.add(
      ExecuteAndSubmitInvocation(
        target: target,
        targetFn: targetFn,
        targetArgs: List<XdrSCVal>.unmodifiable(targetArgs),
        forceMethod: forceMethod,
        resolveContextRuleIds: resolveContextRuleIds,
        cancelToken: cancelToken,
      ),
    );
    return executeAndSubmitDefault;
  }

  @override
  Future<OZFundWalletResult> fundWalletWithResult({
    required String nativeTokenContract,
    OZSubmissionMethod? forceMethod,
    dio.CancelToken? cancelToken,
  }) async {
    onFund?.call();
    final amount = await fundWallet(
      nativeTokenContract: nativeTokenContract,
      forceMethod: forceMethod,
      cancelToken: cancelToken,
    );
    return fundResultDefault ??
        OZFundWalletResult(
          success: true,
          amount: amount,
          transactionHash: 'funding-hash',
        );
  }

  @override
  Future<String> fundWallet({
    required String nativeTokenContract,
    OZSubmissionMethod? forceMethod,
    dio.CancelToken? cancelToken,
  }) async {
    fundWalletCalls.add(
      FundWalletInvocation(
        nativeTokenContract: nativeTokenContract,
        forceMethod: forceMethod,
        cancelToken: cancelToken,
      ),
    );
    return fundWalletDefault;
  }

  @override
  Future<XdrSCVal> simulateAndExtractResult(
    XdrHostFunction hostFunction,
  ) async {
    simulateAndExtractResultCalls.add(hostFunction);
    final override = simulateAndExtractResultOverride?.call(hostFunction);
    return override ?? simulateAndExtractResultDefault;
  }
}

/// Captured invocation record for [submit] and [submitWithIntent].
class SubmitInvocation {
  const SubmitInvocation({
    required this.hostFunction,
    required this.auth,
    required this.forceMethod,
    required this.resolveContextRuleIds,
    required this.cancelToken,
    required this.mutationIntent,
    this.onSubmitted,
    this.onOutcome,
  });

  final XdrHostFunction hostFunction;
  final List<XdrSorobanAuthorizationEntry> auth;
  final OZSubmissionMethod? forceMethod;
  final OZResolveContextRuleIds? resolveContextRuleIds;
  final dio.CancelToken? cancelToken;
  final OZMutationIntent mutationIntent;
  final FutureOr<void> Function(String hash)? onSubmitted;
  final void Function(OZSubmissionOutcome outcome)? onOutcome;
}

/// Captured invocation record for [transfer].
class TransferInvocation {
  const TransferInvocation({
    required this.tokenContract,
    required this.recipient,
    required this.amount,
    required this.decimals,
    required this.forceMethod,
    required this.resolveContextRuleIds,
    required this.cancelToken,
  });

  final String tokenContract;
  final String recipient;
  final String amount;
  final int? decimals;
  final OZSubmissionMethod? forceMethod;
  final OZResolveContextRuleIds? resolveContextRuleIds;
  final dio.CancelToken? cancelToken;
}

/// Captured invocation record for [contractCall].
class ContractCallInvocation {
  const ContractCallInvocation({
    required this.target,
    required this.targetFn,
    required this.targetArgs,
    required this.forceMethod,
    required this.resolveContextRuleIds,
    required this.cancelToken,
  });

  final String target;
  final String targetFn;
  final List<XdrSCVal> targetArgs;
  final OZSubmissionMethod? forceMethod;
  final OZResolveContextRuleIds? resolveContextRuleIds;
  final dio.CancelToken? cancelToken;
}

/// Captured invocation record for [executeAndSubmit].
class ExecuteAndSubmitInvocation {
  const ExecuteAndSubmitInvocation({
    required this.target,
    required this.targetFn,
    required this.targetArgs,
    required this.forceMethod,
    required this.resolveContextRuleIds,
    required this.cancelToken,
  });

  final String target;
  final String targetFn;
  final List<XdrSCVal> targetArgs;
  final OZSubmissionMethod? forceMethod;
  final OZResolveContextRuleIds? resolveContextRuleIds;
  final dio.CancelToken? cancelToken;
}

/// Captured invocation record for [fundWallet].
class FundWalletInvocation {
  const FundWalletInvocation({
    required this.nativeTokenContract,
    required this.forceMethod,
    required this.cancelToken,
  });

  final String nativeTokenContract;
  final OZSubmissionMethod? forceMethod;
  final dio.CancelToken? cancelToken;
}

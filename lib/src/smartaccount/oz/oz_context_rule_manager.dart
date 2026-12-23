// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:typed_data';

import 'package:meta/meta.dart';

import '../../key_pair.dart';
import '../../soroban/soroban_auth.dart';
import '../../util.dart';
import '../../xdr/xdr.dart';
import '../core/smart_account_errors.dart';
import 'oz_address_strkey.dart';
import 'oz_builders.dart';
import 'oz_constants.dart';
import 'oz_contract_error_codes.dart';
import 'oz_internal_pipeline_interfaces.dart';
import 'oz_policy_manager.dart';
import 'oz_selected_signer.dart';
import 'oz_smart_account_builders.dart';
import 'oz_smart_account_types.dart';
import 'oz_submission_routing.dart';
import 'oz_transaction_operations.dart';
import 'oz_validation.dart';

const Set<String> _contextRuleKeys = <String>{
  'context_type',
  'id',
  'name',
  'policies',
  'policy_ids',
  'signer_ids',
  'signers',
  'valid_until',
};

/// The context one invocation needs a rule for, and its name in error
/// messages. [type] is null for a deployment from an executable reference
/// whose tag bytes are not valid UTF-8: the contract compares tag bytes and
/// a rule's tag is a string, so only a Default rule matches it.
typedef _InvocationContext = ({OZContextRuleType? type, String label});

/// The context of an invocation that the rules of [type] match.
_InvocationContext _typedContext(OZContextRuleType type) =>
    (type: type, label: '$type');

/// Manages context rules on OpenZeppelin smart accounts.
///
/// Context rules define the authorisation requirements for different
/// transaction shapes. A rule pairs a [OZContextRuleType] match (default,
/// call-contract, create-contract, or create-contract from an executable
/// reference) with a signer list and a policy
/// list. When a transaction matches a rule, the smart account
/// authorises it only if the rule's signer and policy requirements
/// are met.
///
/// Contract limits:
///
/// - Maximum 15 signers per rule.
/// - Maximum 5 policies per rule.
///
/// State-changing methods accept an optional [OZSelectedSigner] list to
/// route through the multi-signer pipeline; an empty list routes
/// through the single-signer path that the connected passkey signs.
class OZContextRuleManager implements OZContextRuleManagerInterface {
  /// Constructs a context-rule manager bound to the supplied kit.
  /// Marked [internal] because consumers reach the manager via
  /// `kit.contextRuleManager`.
  @internal
  OZContextRuleManager(this._kit);

  final OZSmartAccountKitInterface _kit;

  // -------------------------------------------------------------------------
  // Add context rule
  // -------------------------------------------------------------------------

  /// Adds a new context rule.
  ///
  /// Validates the inputs, builds an
  /// `add_context_rule(context_type, name, valid_until, signers,
  /// policies)` invocation, and routes through the single-signer or
  /// multi-signer pipeline.
  ///
  /// Parameters:
  ///
  /// - [contextType]: the scope the rule applies to — a default rule, a
  ///   contract call, or a contract deployment.
  /// - [name]: non-empty human-readable label for the rule, at most
  ///   [OZConstants.maxNameSize] UTF-8 bytes.
  /// - [validUntil]: the last ledger at which the rule applies; null means
  ///   the rule never expires.
  /// - [signers]: rule signers, at most [OZConstants.maxSigners]. May be
  ///   empty only when [policies] is non-empty. A Delegated signer must be
  ///   a Stellar account (G-address) other than the shared default
  ///   deployer; a contract address, the wallet included, is refused,
  ///   because a contract delegate can let anyone authorize the account
  ///   (GHSA-jpg9-m7w4-c7wc).
  /// - [policies]: policies keyed by the policy contract C-address. Each
  ///   value is that policy's install parameters as an
  ///   [OZPolicyInstallParams] — use a typed subclass such as
  ///   [OZSimpleThresholdPolicyParams], or [OZRawPolicyParams] to wrap a
  ///   pre-encoded [XdrSCVal] for custom policies. At most
  ///   [OZConstants.maxPolicies]. May be empty only when [signers] is
  ///   non-empty.
  /// - [selectedSigners]: empty routes the single-signer passkey path;
  ///   non-empty routes the multi-signer pipeline.
  /// - [forceMethod]: overrides direct-vs-relayer submission.
  /// - [resolveContextRuleIds]: optional per-entry callback that supplies
  ///   the context rule IDs.
  ///
  /// ```dart
  /// await kit.contextRuleManager.addContextRule(
  ///   contextType: const OZContextRuleTypeDefault(),
  ///   name: 'recovery',
  ///   signers: signers,
  ///   policies: {
  ///     policyContractId: OZSimpleThresholdPolicyParams(threshold: 2),
  ///   },
  /// );
  /// ```
  ///
  /// Throws [SmartAccountInvalidInput] when [name] is empty or exceeds
  /// [OZConstants.maxNameSize] UTF-8 bytes, when [signers] and [policies]
  /// are both empty, when [signers] exceeds [OZConstants.maxSigners], when
  /// an external signer's key data exceeds [OZConstants.maxExternalKeySize]
  /// bytes, when a Delegated signer is the shared default deployer or the
  /// wallet itself, when [policies] exceeds [OZConstants.maxPolicies], or
  /// when the `spendingLimit` of an [OZSpendingLimitPolicyParams] is outside
  /// the i128 range.
  /// Throws [SmartAccountInvalidAddress] when a Delegated signer is not a
  /// G-address or a policy address is not a contract address.
  ///
  /// Throws [SmartAccountTransactionSubmissionFailed] when a sign-only
  /// deployer would source the transaction; see "Fee sponsoring" in
  /// [OZTransactionOperations].
  Future<OZTransactionResult> addContextRule({
    required OZContextRuleType contextType,
    required String name,
    int? validUntil,
    required List<OZSmartAccountSigner> signers,
    Map<String, OZPolicyInstallParams> policies =
        const <String, OZPolicyInstallParams>{},
    List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
    OZSubmissionMethod? forceMethod,
    OZResolveContextRuleIds? resolveContextRuleIds,
  }) async {
    final connected = await _kit.requireConnected();

    requireValidContextRuleName(name);

    if (signers.isEmpty && policies.isEmpty) {
      throw SmartAccountValidationException.invalidInput(
        'signers',
        'Context rule must have at least one signer or one policy',
      );
    }

    if (signers.length > OZConstants.maxSigners) {
      throw SmartAccountValidationException.invalidInput(
        'signers',
        'Context rule cannot have more than ${OZConstants.maxSigners} '
            'signers, got: ${signers.length}',
      );
    }

    await requireValidSigners(signers, connected.contractId);

    requireValidPolicies(policies);

    final contextTypeScVal = contextType.toScVal();
    final nameScVal = XdrSCVal.forString(name);

    final XdrSCVal validUntilScVal = validUntil != null
        ? XdrSCVal.forU32(validUntil)
        : XdrSCVal.forVoid();

    final signersScVal = XdrSCVal.forVec(
      signers.map((s) => s.toScVal()).toList(growable: false),
    );

    final policiesScVal = OZPolicyManager.policiesToScVal(<String, XdrSCVal>{
      for (final entry in policies.entries) entry.key: entry.value.toScVal(),
    });

    final functionArgs = <XdrSCVal>[
      contextTypeScVal,
      nameScVal,
      validUntilScVal,
      signersScVal,
      policiesScVal,
    ];

    final hostFunction = XdrHostFunction.forInvokingContractWithArgs(
      XdrInvokeContractArgs(
        Address.forContractId(connected.contractId).toXdr(),
        'add_context_rule',
        functionArgs,
      ),
    );

    return ozRouteSubmission(
      _kit as OZSmartAccountWalletKitInterface,
      hostFunction,
      selectedSigners,
      forceMethod,
      resolveContextRuleIds,
      mutationIntent: OZMutationIntent.admin,
    );
  }

  // -------------------------------------------------------------------------
  // Read methods
  // -------------------------------------------------------------------------

  /// Retrieves a single context rule by its on-chain [id].
  ///
  /// Issues a simulated `get_context_rule(id)` invocation and returns
  /// the raw `ScVal` response. Use [parseContextRule] to translate the
  /// response into a [OZParsedContextRule].
  ///
  /// Parameters:
  ///
  /// - [id]: on-chain id of the context rule.
  @override
  Future<XdrSCVal> getContextRule(int id) async {
    final connected = await _kit.requireConnected();

    final hostFunction = XdrHostFunction.forInvokingContractWithArgs(
      XdrInvokeContractArgs(
        Address.forContractId(connected.contractId).toXdr(),
        'get_context_rule',
        <XdrSCVal>[XdrSCVal.forU32(id)],
      ),
    );

    final transactionOps =
        (_kit as OZSmartAccountWalletKitInterface).transactionOperations;
    return transactionOps.simulateAndExtractResult(hostFunction);
  }

  /// Returns the number of context rules stored on the connected
  /// smart account, expired rules included.
  @override
  Future<int> getContextRulesCount() async {
    final connected = await _kit.requireConnected();

    final hostFunction = XdrHostFunction.forInvokingContractWithArgs(
      XdrInvokeContractArgs(
        Address.forContractId(connected.contractId).toXdr(),
        'get_context_rules_count',
        const <XdrSCVal>[],
      ),
    );

    final transactionOps =
        (_kit as OZSmartAccountWalletKitInterface).transactionOperations;
    final resultScVal = await transactionOps.simulateAndExtractResult(
      hostFunction,
    );

    final u32 = resultScVal.u32;
    if (u32 == null) {
      throw SmartAccountValidationException.invalidInput(
        'result',
        'Expected U32 result from get_context_rules_count, got: $resultScVal',
      );
    }
    return u32.uint32;
  }

  /// Iterates monotonic on-chain IDs, returning the raw `ScVal`
  /// representation of each stored context rule below the scan ceiling,
  /// expired rules included. Stops as soon as the resolved count equals
  /// the on-chain rule count. A removed rule, which the contract reports
  /// as a missing context rule, is skipped.
  ///
  /// Parameters:
  ///
  /// - [maxScanId]: exclusive ceiling on the rule ids scanned. Ids are
  ///   monotonic and may have gaps from removed rules. The scan walks ids
  ///   until it reaches the ceiling or has collected the stored-rule count.
  ///   Defaults to `config.maxContextRuleScanId`.
  ///
  /// Every other simulation failure throws
  /// [SmartAccountTransactionSimulationFailed].
  @override
  Future<List<XdrSCVal>> getAllContextRules({int? maxScanId}) async {
    final scanLimit = maxScanId ?? _kit.config.maxContextRuleScanId;
    final activeCount = await getContextRulesCount();
    if (activeCount == 0) return const <XdrSCVal>[];

    final result = <XdrSCVal>[];
    for (var id = 0; id < scanLimit; id++) {
      if (result.length >= activeCount) break;
      try {
        final ruleScVal = await getContextRule(id);
        result.add(ruleScVal);
      } on SmartAccountTransactionSimulationFailed catch (e) {
        if (e.reportedContractError?.code !=
            OZContractErrorCodes.contextRuleNotFound) {
          rethrow;
        }
      }
    }
    return result;
  }

  /// Lists the stored context rules below the scan ceiling, expired ones
  /// included, parsed into [OZParsedContextRule] instances. Fetches the
  /// rules via [getAllContextRules] and parses each with [parseContextRule].
  ///
  /// Parameters:
  ///
  /// - [maxScanId]: exclusive ceiling on the rule ids scanned. Ids are
  ///   monotonic and may have gaps from removed rules. The scan walks ids
  ///   until it reaches the ceiling or has collected the stored-rule count.
  ///   Defaults to `config.maxContextRuleScanId`.
  @override
  Future<List<OZParsedContextRule>> listContextRules({int? maxScanId}) async {
    final raw = await getAllContextRules(maxScanId: maxScanId);
    return raw.map((scVal) => parseContextRule(scVal)).toList(growable: false);
  }

  // -------------------------------------------------------------------------
  // Parse context rule
  // -------------------------------------------------------------------------

  /// Parses a raw `ScVal` context-rule struct into a typed
  /// [OZParsedContextRule]. Exposed via the interface for sibling
  /// managers (signer manager, policy manager) that resolve value-form
  /// signers and policies to on-chain numeric IDs.
  ///
  /// The Soroban named-struct serialises as `ScVal::Map` with
  /// Symbol-keyed entries; fields are looked up by key name, not
  /// position. Keys (alphabetical): `context_type`, `id`, `name`,
  /// `policies`, `policy_ids`, `signer_ids`, `signers`, `valid_until`.
  /// Every key is required except `signer_ids` and `policy_ids`, which
  /// account builds before `1b5f4534` lack and which then read as empty.
  /// A key outside this set throws.
  @override
  @internal
  OZParsedContextRule parseContextRule(XdrSCVal scVal) {
    final mapEntries = scVal.map;
    if (mapEntries == null) {
      throw SmartAccountValidationException.invalidInput(
        'contextRule',
        'Expected Map ScVal for context rule',
      );
    }

    final fields = <String, XdrSCVal>{};
    for (final entry in mapEntries) {
      final keyBytes = entry.key.symBytes;
      final keySymbol = ozUtf8Text(keyBytes);
      if (keySymbol == null || !_contextRuleKeys.contains(keySymbol)) {
        final key =
            keySymbol ??
            (keyBytes == null
                ? '${entry.key.discriminant}'
                : 'invalid UTF-8 symbol ${Util.bytesToHex(keyBytes)}');
        throw SmartAccountValidationException.invalidInput(
          'contextRule',
          'Unexpected context rule key: $key',
        );
      }
      fields[keySymbol] = entry.val;
    }
    XdrSCVal requireField(String name) =>
        fields[name] ??
        (throw SmartAccountValidationException.invalidInput(
          'contextRule',
          'Missing required field: $name',
        ));

    final id = _expectU32(requireField('id'), fieldName: 'id');

    final nameField = requireField('name');
    final name = ozUtf8Text(nameField.strBytes);
    if (name == null) {
      throw SmartAccountValidationException.invalidInput(
        'name',
        'Expected String for name, got: $nameField',
      );
    }

    final contextType = _parseContextRuleType(requireField('context_type'));

    final signers = _parseSignersVec(requireField('signers'));
    final signerIds = _parseU32Vec(
      fields['signer_ids'],
      fieldName: 'signer_ids',
    );
    final policies = _parseAddressVec(
      requireField('policies'),
      fieldName: 'policies',
    );
    final policyIds = _parseU32Vec(
      fields['policy_ids'],
      fieldName: 'policy_ids',
    );

    final validUntilField = requireField('valid_until');
    final validUntil = validUntilField.discriminant == XdrSCValType.SCV_VOID
        ? null
        : _expectU32(validUntilField, fieldName: 'valid_until');

    return OZParsedContextRule(
      id: id,
      contextType: contextType,
      name: name,
      signers: signers,
      signerIds: signerIds,
      policies: policies,
      policyIds: policyIds,
      validUntil: validUntil,
    );
  }

  OZContextRuleType _parseContextRuleType(XdrSCVal scVal) {
    final vec = scVal.vec;
    if (vec == null) {
      throw SmartAccountValidationException.invalidInput(
        'context_type',
        'Expected Vec for context_type, got: $scVal',
      );
    }
    if (vec.isEmpty) {
      throw SmartAccountValidationException.invalidInput(
        'context_type',
        'context_type Vec is empty',
      );
    }
    final discriminant = ozUtf8Text(vec[0].symBytes);
    if (discriminant == null) {
      throw SmartAccountValidationException.invalidInput(
        'context_type',
        'Expected Symbol discriminant in context_type Vec',
      );
    }
    switch (discriminant) {
      case 'Default':
        return const OZContextRuleTypeDefault();
      case 'CallContract':
        if (vec.length < 2) {
          throw SmartAccountValidationException.invalidInput(
            'context_type',
            'CallContract context_type missing address element',
          );
        }
        final addressXdr = vec[1].address;
        if (addressXdr == null) {
          throw SmartAccountValidationException.invalidInput(
            'context_type',
            'Expected Address for CallContract context_type',
          );
        }
        return OZContextRuleTypeCallContract(
          OZAddressStrKey.fromXdrOrEmpty(addressXdr),
        );
      case 'CreateContract':
        if (vec.length < 2) {
          throw SmartAccountValidationException.invalidInput(
            'context_type',
            'CreateContract context_type missing wasm hash element',
          );
        }
        final bytes = vec[1].bytes;
        if (bytes == null) {
          throw SmartAccountValidationException.invalidInput(
            'context_type',
            'Expected Bytes for CreateContract context_type',
          );
        }
        return OZContextRuleTypeCreateContract(
          Uint8List.fromList(bytes.sCBytes),
        );
      case 'CreateContractExternalRef':
        if (vec.length < 3) {
          throw SmartAccountValidationException.invalidInput(
            'context_type',
            'CreateContractExternalRef context_type needs an owner and a tag '
                'element, got ${vec.length - 1} element(s)',
          );
        }
        final ownerXdr = vec[1].address;
        if (ownerXdr == null) {
          throw SmartAccountValidationException.invalidInput(
            'context_type',
            'Expected Address for CreateContractExternalRef owner',
          );
        }
        final tag = ozUtf8Text(vec[2].strBytes);
        if (tag == null) {
          throw SmartAccountValidationException.invalidInput(
            'context_type',
            'Expected String for CreateContractExternalRef tag',
          );
        }
        return OZContextRuleTypeCreateContractExternalRef(
          ownerXdr.toStrKey(),
          tag,
        );
      default:
        throw SmartAccountValidationException.invalidInput(
          'context_type',
          'Unknown context_type discriminant: $discriminant',
        );
    }
  }

  OZSmartAccountSigner _parseSigner(XdrSCVal scVal) {
    final vec = scVal.vec;
    if (vec == null) {
      throw SmartAccountValidationException.invalidInput(
        'signer',
        'Expected Vec for signer, got: $scVal',
      );
    }
    if (vec.isEmpty) {
      throw SmartAccountValidationException.invalidInput(
        'signer',
        'Signer Vec is empty',
      );
    }
    final discriminant = ozUtf8Text(vec[0].symBytes);
    if (discriminant == null) {
      throw SmartAccountValidationException.invalidInput(
        'signer',
        'Expected Symbol discriminant in signer Vec',
      );
    }
    switch (discriminant) {
      case 'Delegated':
        if (vec.length < 2) {
          throw SmartAccountValidationException.invalidInput(
            'signer',
            'Delegated signer missing address element',
          );
        }
        final addressXdr = vec[1].address;
        if (addressXdr == null) {
          throw SmartAccountValidationException.invalidInput(
            'signer',
            'Expected Address for Delegated signer',
          );
        }
        return OZDelegatedSigner(OZAddressStrKey.fromXdrOrEmpty(addressXdr));
      case 'External':
        if (vec.length < 3) {
          throw SmartAccountValidationException.invalidInput(
            'signer',
            'External signer missing address or keyData element',
          );
        }
        final verifierAddressXdr = vec[1].address;
        if (verifierAddressXdr == null) {
          throw SmartAccountValidationException.invalidInput(
            'signer',
            'Expected Address for External signer verifier',
          );
        }
        final keyDataBytes = vec[2].bytes;
        if (keyDataBytes == null) {
          throw SmartAccountValidationException.invalidInput(
            'signer',
            'Expected Bytes for External signer keyData',
          );
        }
        // why: the OZ contract ABI requires the External signer's
        // verifier to be a contract address (C-address). A G-address in
        // this slot indicates a malformed or tampered on-chain rule;
        // surface it as a validation error rather than silently
        // constructing a broken signer that will fail later at sign time.
        return OZExternalSigner(
          _requireContractAddressFromXdr(verifierAddressXdr),
          Uint8List.fromList(keyDataBytes.sCBytes),
        );
      default:
        throw SmartAccountValidationException.invalidInput(
          'signer',
          'Unknown signer discriminant: $discriminant',
        );
    }
  }

  List<OZSmartAccountSigner> _parseSignersVec(XdrSCVal field) {
    final vec = field.vec;
    if (vec == null) {
      throw SmartAccountValidationException.invalidInput(
        'signers',
        'Expected Vec for signers, got: $field',
      );
    }
    return vec.map(_parseSigner).toList(growable: false);
  }

  List<int> _parseU32Vec(XdrSCVal? field, {required String fieldName}) {
    if (field == null) return const <int>[];
    final vec = field.vec;
    if (vec == null) {
      throw SmartAccountValidationException.invalidInput(
        fieldName,
        'Expected Vec for $fieldName, got: $field',
      );
    }
    return vec
        .map((entry) => _expectU32(entry, fieldName: fieldName))
        .toList(growable: false);
  }

  List<String> _parseAddressVec(XdrSCVal field, {required String fieldName}) {
    final vec = field.vec;
    if (vec == null) {
      throw SmartAccountValidationException.invalidInput(
        fieldName,
        'Expected Vec for $fieldName, got: $field',
      );
    }
    return vec
        .map((entry) {
          final addressXdr = entry.address;
          if (addressXdr == null) {
            throw SmartAccountValidationException.invalidInput(
              fieldName,
              'Expected Address entries in $fieldName',
            );
          }
          return OZAddressStrKey.fromXdrOrEmpty(addressXdr);
        })
        .toList(growable: false);
  }

  int _expectU32(XdrSCVal scVal, {required String fieldName}) {
    final u32 = scVal.u32;
    if (u32 == null) {
      throw SmartAccountValidationException.invalidInput(
        fieldName,
        'Expected U32 for $fieldName, got: $scVal',
      );
    }
    return u32.uint32;
  }

  /// Strict variant of [OZAddressStrKey.fromXdrOrEmpty] that requires the
  /// decoded address to be a Stellar contract C-address. Used for slots
  /// where the OZ contract ABI mandates a contract reference (currently
  /// only the External signer's verifier).
  ///
  /// Throws [SmartAccountValidationException.invalidInput] when [scVal] is empty,
  /// undecodable, or decodes to a non-contract address (G-address,
  /// muxed account, etc.).
  String _requireContractAddressFromXdr(XdrSCAddress scVal) {
    final decoded = OZAddressStrKey.fromXdr(scVal);
    if (decoded == null || decoded.isEmpty) {
      throw SmartAccountValidationException.invalidInput(
        'verifierAddress',
        'External signer verifier address is missing or undecodable',
      );
    }
    if (!StrKey.isValidContractId(decoded)) {
      throw SmartAccountValidationException.invalidInput(
        'verifierAddress',
        'External signer verifier must be a contract address (C...), '
            'got: $decoded',
      );
    }
    return decoded;
  }

  // -------------------------------------------------------------------------
  // Update operations
  // -------------------------------------------------------------------------

  /// Updates the human-readable name of a context rule.
  ///
  /// Parameters:
  ///
  /// - [id]: on-chain id of the context rule.
  /// - [name]: non-empty human-readable label for the rule, at most
  ///   [OZConstants.maxNameSize] UTF-8 bytes.
  /// - [selectedSigners]: empty routes the single-signer passkey path;
  ///   non-empty routes the multi-signer pipeline.
  /// - [forceMethod]: overrides direct-vs-relayer submission.
  /// - [resolveContextRuleIds]: optional per-entry callback that supplies
  ///   the context rule IDs.
  ///
  /// Throws [SmartAccountTransactionSubmissionFailed] when a sign-only
  /// deployer would source the transaction; see "Fee sponsoring" in
  /// [OZTransactionOperations].
  Future<OZTransactionResult> updateName({
    required int id,
    required String name,
    List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
    OZSubmissionMethod? forceMethod,
    OZResolveContextRuleIds? resolveContextRuleIds,
  }) async {
    final connected = await _kit.requireConnected();

    requireValidContextRuleName(name);

    final hostFunction = XdrHostFunction.forInvokingContractWithArgs(
      XdrInvokeContractArgs(
        Address.forContractId(connected.contractId).toXdr(),
        'update_context_rule_name',
        <XdrSCVal>[XdrSCVal.forU32(id), XdrSCVal.forString(name)],
      ),
    );

    return ozRouteSubmission(
      _kit as OZSmartAccountWalletKitInterface,
      hostFunction,
      selectedSigners,
      forceMethod,
      resolveContextRuleIds,
      mutationIntent: OZMutationIntent.admin,
    );
  }

  /// Updates the last ledger at which a context rule applies. Pass `null` to
  /// remove the expiration (encoded on-chain as `Option::None`).
  ///
  /// Parameters:
  ///
  /// - [id]: on-chain id of the context rule.
  /// - [validUntil]: the last ledger at which the rule applies; null means
  ///   the rule never expires.
  /// - [selectedSigners]: empty routes the single-signer passkey path;
  ///   non-empty routes the multi-signer pipeline.
  /// - [forceMethod]: overrides direct-vs-relayer submission.
  /// - [resolveContextRuleIds]: optional per-entry callback that supplies
  ///   the context rule IDs.
  ///
  /// Throws [SmartAccountTransactionSubmissionFailed] when a sign-only
  /// deployer would source the transaction; see "Fee sponsoring" in
  /// [OZTransactionOperations].
  Future<OZTransactionResult> updateValidUntil({
    required int id,
    int? validUntil,
    List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
    OZSubmissionMethod? forceMethod,
    OZResolveContextRuleIds? resolveContextRuleIds,
  }) async {
    final connected = await _kit.requireConnected();

    final XdrSCVal validUntilScVal = validUntil != null
        ? XdrSCVal.forU32(validUntil)
        : XdrSCVal.forVoid();

    final hostFunction = XdrHostFunction.forInvokingContractWithArgs(
      XdrInvokeContractArgs(
        Address.forContractId(connected.contractId).toXdr(),
        'update_context_rule_valid_until',
        <XdrSCVal>[XdrSCVal.forU32(id), validUntilScVal],
      ),
    );

    return ozRouteSubmission(
      _kit as OZSmartAccountWalletKitInterface,
      hostFunction,
      selectedSigners,
      forceMethod,
      resolveContextRuleIds,
      mutationIntent: OZMutationIntent.admin,
    );
  }

  /// Removes a context rule.
  ///
  /// Parameters:
  ///
  /// - [id]: on-chain id of the context rule.
  /// - [selectedSigners]: empty routes the single-signer passkey path;
  ///   non-empty routes the multi-signer pipeline.
  /// - [forceMethod]: overrides direct-vs-relayer submission.
  /// - [resolveContextRuleIds]: optional per-entry callback that supplies
  ///   the context rule IDs.
  ///
  /// Throws [SmartAccountTransactionSubmissionFailed] when a sign-only
  /// deployer would source the transaction; see "Fee sponsoring" in
  /// [OZTransactionOperations].
  Future<OZTransactionResult> removeContextRule({
    required int id,
    List<OZSelectedSigner> selectedSigners = const <OZSelectedSigner>[],
    OZSubmissionMethod? forceMethod,
    OZResolveContextRuleIds? resolveContextRuleIds,
  }) async {
    final connected = await _kit.requireConnected();

    final hostFunction = XdrHostFunction.forInvokingContractWithArgs(
      XdrInvokeContractArgs(
        Address.forContractId(connected.contractId).toXdr(),
        'remove_context_rule',
        <XdrSCVal>[XdrSCVal.forU32(id)],
      ),
    );

    return ozRouteSubmission(
      _kit as OZSmartAccountWalletKitInterface,
      hostFunction,
      selectedSigners,
      forceMethod,
      resolveContextRuleIds,
      mutationIntent: OZMutationIntent.admin,
    );
  }

  // -------------------------------------------------------------------------
  // Context-rule resolution
  // -------------------------------------------------------------------------

  /// Resolves the context-rule IDs that apply to [entry] under the
  /// supplied [signers] against the pre-fetched [contextRules]. With
  /// [latestLedger], rules whose `validUntil` lies before that ledger are
  /// left out.
  @override
  @internal
  Future<List<int>> resolveContextRuleIdsForEntry(
    XdrSorobanAuthorizationEntry entry,
    List<OZSmartAccountSigner> signers,
    List<OZParsedContextRule> contextRules, {
    required int? latestLedger,
  }) async {
    return resolveContextRuleIdsForEntryWithRules(
      entry,
      signers,
      contextRules,
      latestLedger: latestLedger,
    );
  }

  /// Synchronous tiered rule resolution against a pre-fetched [rules] list.
  ///
  /// Algorithm:
  ///
  /// - With [latestLedger], drop every rule whose `validUntil` lies before
  ///   that ledger. A rule whose `validUntil` equals the latest ledger is
  ///   still valid, as the contract judges it. Without [latestLedger] no
  ///   rule is dropped.
  /// - Build the context of each invocation in the auth entry's tree. A
  ///   deployment from an executable reference whose tag is not valid
  ///   UTF-8 has no context type, so only a Default rule matches it.
  /// - For each context, filter the rules to those whose type matches
  ///   (Default matches anything; specific types require equality).
  /// - If exactly one candidate remains, use it, whatever its signers.
  /// - Tier 1: exact bidirectional signer-set match (same size, every
  ///   selected signer in rule, every rule signer in selected).
  /// - Tier 2: rule signers form a subset of selected, AND the rule
  ///   carries no policies.
  /// - In tiers 1 and 2, when the matches hold a rule whose type is not
  ///   [OZContextRuleTypeDefault], the Default rules are dropped from that
  ///   tier's matches. A rule for the exact context is preferred over a
  ///   Default rule that matches equally, so the policies of the specific
  ///   rule are checked.
  /// - Tier 1 decides when exactly one match remains, tier 2 when tier 1
  ///   does not decide and exactly one match remains. The preference holds
  ///   per tier: when the specific rules of tier 1 tie, tier 2 can still
  ///   choose a Default rule. Two or more remaining tier 2 matches throw.
  /// - Tier 3, when tier 2 has no match and [selectedSigners] is not empty:
  ///   the candidates that carry at least one policy and whose signers
  ///   include every selected signer. Exactly one such rule decides,
  ///   whatever its type; several, a specific and a Default rule included,
  ///   throw. The chosen rule's policies decide on chain whether the
  ///   selected signers suffice.
  /// - When no candidates match, throw with the "Add a Default rule"
  ///   hint and name the rules the first step dropped for the context.
  ///   When several candidates match and no tier decides, throw with
  ///   the candidate rule ids and ask the caller to pass the rule ids
  ///   through `resolveContextRuleIds`.
  @internal
  List<int> resolveContextRuleIdsForEntryWithRules(
    XdrSorobanAuthorizationEntry entry,
    List<OZSmartAccountSigner> selectedSigners,
    List<OZParsedContextRule> rules, {
    required int? latestLedger,
  }) {
    final contexts = _buildInvocationContextTypes(entry);
    final activeRules = <OZParsedContextRule>[];
    final expiredRules = <OZParsedContextRule>[];
    for (final rule in rules) {
      final validUntil = rule.validUntil;
      if (latestLedger != null &&
          validUntil != null &&
          validUntil < latestLedger) {
        expiredRules.add(rule);
      } else {
        activeRules.add(rule);
      }
    }
    return contexts
        .map(
          (context) => _resolveSingleContext(
            context,
            selectedSigners,
            activeRules,
            expiredRules,
            latestLedger,
          ),
        )
        .toList(growable: false);
  }

  /// Resolves a single context type by walking the three tiers in order.
  /// Each tier helper returns every rule it matches. Tiers 1 and 2 decide
  /// when exactly one rule remains after [_preferSpecificRules]; tier 3 runs
  /// only when tier 2 matches no rule and [selectedSigners] is not empty, and
  /// decides when it matches exactly one rule. The error for "no candidate"
  /// and the error that asks for the rule ids are thrown here once no tier
  /// has decided.
  int _resolveSingleContext(
    _InvocationContext context,
    List<OZSmartAccountSigner> selectedSigners,
    List<OZParsedContextRule> rules,
    List<OZParsedContextRule> expiredRules,
    int? latestLedger,
  ) {
    final candidates = rules
        .where(
          (rule) => _contextRuleTypeMatches(rule.contextType, context.type),
        )
        .toList(growable: false);

    if (candidates.length == 1) return candidates[0].id;

    final exactSignerMatches = _preferSpecificRules(
      _tier1Matches(candidates, selectedSigners),
    );
    if (exactSignerMatches.length == 1) return exactSignerMatches.first.id;

    final signerSubsetMatches = _preferSpecificRules(
      _tier2Matches(candidates, selectedSigners),
    );
    if (signerSubsetMatches.length == 1) return signerSubsetMatches.first.id;

    // Tier 3: the rule has policies and its signers include every selected
    // signer. A tie in tier 2 skips it, and so does an empty selection, which
    // every rule would include.
    if (signerSubsetMatches.isEmpty && selectedSigners.isNotEmpty) {
      final policySupersetMatches = _tier3Matches(candidates, selectedSigners);
      if (policySupersetMatches.length == 1) {
        return policySupersetMatches.first.id;
      }
    }

    if (candidates.isEmpty) {
      final expiredIds = expiredRules
          .where(
            (rule) => _contextRuleTypeMatches(rule.contextType, context.type),
          )
          .map((rule) => rule.id.toString())
          .join(', ');
      // why: the public listing still returns expired rules, so the error
      // says why they did not count.
      final expiredNote = expiredIds.isEmpty
          ? ''
          : ' Automatic resolution left out the rules that expired before '
                'ledger $latestLedger: $expiredIds.';
      throw SmartAccountValidationException.invalidInput(
        'contextRuleIds',
        'No context rule matches ${context.label}. Add a rule for this '
            'context type or a Default rule.$expiredNote',
      );
    }

    final ids = candidates.map((r) => r.id.toString()).join(', ');
    throw SmartAccountValidationException.invalidInput(
      'contextRuleIds',
      'Unable to resolve a unique context rule for ${context.label}. '
          'Pass the rule IDs through resolveContextRuleIds. '
          'Matched ${candidates.length} rules: $ids.',
    );
  }

  /// Tier 1: exact bidirectional signer-set match (same size, every
  /// selected signer in rule, every rule signer in selected).
  List<OZParsedContextRule> _tier1Matches(
    List<OZParsedContextRule> candidates,
    List<OZSmartAccountSigner> selectedSigners,
  ) {
    return candidates
        .where((rule) {
          if (rule.signers.length != selectedSigners.length) return false;
          return _everySelectedInRule(rule, selectedSigners) &&
              _everyRuleSignerInSelected(rule, selectedSigners);
        })
        .toList(growable: false);
  }

  /// Tier 2: rule signers form a subset of selected, AND the rule
  /// carries no policies.
  List<OZParsedContextRule> _tier2Matches(
    List<OZParsedContextRule> candidates,
    List<OZSmartAccountSigner> selectedSigners,
  ) {
    return candidates
        .where((rule) {
          if (rule.policies.isNotEmpty) return false;
          return _everyRuleSignerInSelected(rule, selectedSigners);
        })
        .toList(growable: false);
  }

  /// Tier 3: the rule's signers include every selected signer, AND the rule
  /// carries at least one policy.
  List<OZParsedContextRule> _tier3Matches(
    List<OZParsedContextRule> candidates,
    List<OZSmartAccountSigner> selectedSigners,
  ) {
    return candidates
        .where(
          (rule) =>
              rule.policies.isNotEmpty &&
              _everySelectedInRule(rule, selectedSigners),
        )
        .toList(growable: false);
  }

  /// Drops the Default rules from [matches], the matches of tier 1 or tier 2,
  /// when they hold a rule for the exact context. Within such a tier a rule
  /// for the exact context is preferred over a Default rule that matches
  /// equally, so the policies of the specific rule are checked. A later tier
  /// can still choose a Default rule. Tier 3 has no such preference.
  List<OZParsedContextRule> _preferSpecificRules(
    List<OZParsedContextRule> matches,
  ) {
    final specific = matches
        .where((rule) => rule.contextType is! OZContextRuleTypeDefault)
        .toList(growable: false);
    return specific.isEmpty ? matches : specific;
  }

  /// Predicate: every signer in [selectedSigners] is present in
  /// [rule.signers]. Used by Tier 1 and Tier 3.
  bool _everySelectedInRule(
    OZParsedContextRule rule,
    List<OZSmartAccountSigner> selectedSigners,
  ) {
    return selectedSigners.every(
      (selected) => rule.signers.any(
        (ruleSigner) =>
            OZSmartAccountBuilders.signersEqual(ruleSigner, selected),
      ),
    );
  }

  /// Predicate: every signer on the rule is present in
  /// [selectedSigners]. Used by Tier 1 and Tier 2.
  bool _everyRuleSignerInSelected(
    OZParsedContextRule rule,
    List<OZSmartAccountSigner> selectedSigners,
  ) {
    return rule.signers.every(
      (ruleSigner) => selectedSigners.any(
        (selected) => OZSmartAccountBuilders.signersEqual(ruleSigner, selected),
      ),
    );
  }

  // -------------------------------------------------------------------------
  // Invocation-tree walking
  // -------------------------------------------------------------------------

  List<_InvocationContext> _buildInvocationContextTypes(
    XdrSorobanAuthorizationEntry entry,
  ) {
    final result = <_InvocationContext>[];
    _collectInvocationContextTypes(entry.rootInvocation.function, result);
    _collectSubInvocationContextTypes(
      entry.rootInvocation.subInvocations,
      result,
    );
    return result;
  }

  void _collectInvocationContextTypes(
    XdrSorobanAuthorizedFunction function,
    List<_InvocationContext> result,
  ) {
    final discriminant = function.discriminant;
    switch (discriminant) {
      case XdrSorobanAuthorizedFunctionType
          .SOROBAN_AUTHORIZED_FUNCTION_TYPE_CONTRACT_FN:
        final contractFn = function.contractFn;
        if (contractFn == null) return;
        result.add(
          _typedContext(
            OZContextRuleTypeCallContract(
              OZAddressStrKey.fromXdrOrEmpty(contractFn.contractAddress),
            ),
          ),
        );
        break;
      case XdrSorobanAuthorizedFunctionType
          .SOROBAN_AUTHORIZED_FUNCTION_TYPE_CREATE_CONTRACT_HOST_FN:
        final createFn = function.createContractHostFn;
        if (createFn == null) return;
        result.add(_createContractContextType(createFn.executable));
        break;
      case XdrSorobanAuthorizedFunctionType
          .SOROBAN_AUTHORIZED_FUNCTION_TYPE_CREATE_CONTRACT_V2_HOST_FN:
        final createV2Fn = function.createContractV2HostFn;
        if (createV2Fn == null) return;
        result.add(_createContractContextType(createV2Fn.executable));
        break;
    }
  }

  void _collectSubInvocationContextTypes(
    List<XdrSorobanAuthorizedInvocation> subInvocations,
    List<_InvocationContext> result,
  ) {
    for (final sub in subInvocations) {
      _collectInvocationContextTypes(sub.function, result);
      _collectSubInvocationContextTypes(sub.subInvocations, result);
    }
  }

  /// Maps the [executable] of a create-contract invocation to the context
  /// the contract matches: [OZContextRuleTypeCreateContract] for a WASM hash,
  /// [OZContextRuleTypeCreateContractExternalRef] for an executable
  /// reference. The reference's tag is the text its bytes spell in UTF-8,
  /// every byte order mark kept. A tag that is not valid UTF-8 gives a
  /// context without a type, named with the owner and the tag bytes in hex.
  _InvocationContext _createContractContextType(
    XdrContractExecutable executable,
  ) {
    final type = executable.type;
    switch (type) {
      case XdrContractExecutableType.CONTRACT_EXECUTABLE_WASM:
        final hash = executable.wasmHash;
        if (hash == null) {
          throw SmartAccountValidationException.invalidInput(
            'executable',
            'WASM contract executable is missing its hash',
          );
        }
        return _typedContext(
          OZContextRuleTypeCreateContract(Uint8List.fromList(hash.hash)),
        );
      case XdrContractExecutableType.CONTRACT_EXECUTABLE_STELLAR_ASSET:
        throw SmartAccountValidationException.invalidInput(
          'executable',
          'CreateContract invocation references a Stellar Asset '
              'Contract, not a WASM contract',
        );
      case XdrContractExecutableType.CONTRACT_EXECUTABLE_EXTERNAL_REF:
        final reference = executable.externalRef;
        if (reference == null) {
          throw SmartAccountValidationException.invalidInput(
            'executable',
            'External reference contract executable is missing its '
                'reference',
          );
        }
        final owner = reference.executableOwner.toStrKey();
        final tag = XdrUtf8.tryDecode(reference.tag);
        if (tag == null) {
          return (
            type: null,
            label:
                'CreateContractExternalRef:$owner:invalid UTF-8 tag '
                '${Util.bytesToHex(reference.tag)}',
          );
        }
        return _typedContext(
          OZContextRuleTypeCreateContractExternalRef(owner, tag),
        );
      default:
        throw SmartAccountValidationException.invalidInput(
          'executable',
          'Unknown contract executable type: $type',
        );
    }
  }

  bool _contextRuleTypeMatches(
    OZContextRuleType ruleType,
    OZContextRuleType? requiredType,
  ) {
    if (ruleType is OZContextRuleTypeDefault) return true;
    return ruleType == requiredType;
  }
}

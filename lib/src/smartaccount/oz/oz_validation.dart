// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:typed_data';

import 'package:meta/meta.dart';

import '../../soroban/contract_address_guard.dart';
import '../../key_pair.dart';
import '../../util.dart';
import '../../xdr/xdr.dart';
import '../core/smart_account_errors.dart';
import 'oz_address_strkey.dart';
import 'oz_constants.dart';
import 'oz_smart_account_config.dart';
import 'oz_smart_account_types.dart';

/// Validates that [address] is a Stellar contract address (C-address).
///
/// Uses full StrKey validation including the CRC16 checksum.
///
/// Throws an [SmartAccountInvalidAddress] validation exception when [address] is not a
/// valid contract address. The exception message is
/// `"<fieldName> must be a valid contract address (C...), got: <address>"`.
void requireContractAddress(String address, {required String fieldName}) {
  if (!StrKey.isValidContractId(address)) {
    throw SmartAccountInvalidAddress(
      '$fieldName must be a valid contract address (C...), got: ${keyForMessage(address)}',
    );
  }
}

/// Returns `true` when [url] is a development localhost URL safe for use as
/// an OZ service endpoint.
///
/// The URL is parsed via [Uri.tryParse] and the resolved host must equal
/// `localhost`, `127.0.0.1`, or `::1` (the IPv6 loopback, which [Uri] strips
/// of its surrounding brackets). Only the `http` scheme is accepted.
///
/// URLs that smuggle a different host through userinfo (for example
/// `http://localhost:8080@evil.com/`, where RFC 3986 parses `localhost:8080`
/// as userinfo and `evil.com` as the host) are rejected by the host check.
/// Any URL that carries userinfo at all is also rejected outright so a
/// parser disagreement between this check and the HTTP client cannot let
/// an attacker-controlled host through.
///
/// Returns `false` for any malformed input, non-HTTP scheme, or non-loopback
/// host.
bool isLocalhostUrl(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null) {
    return false;
  }
  if (uri.scheme.toLowerCase() != 'http') {
    return false;
  }
  final host = uri.host.toLowerCase();
  if (host != 'localhost' && host != '127.0.0.1' && host != '::1') {
    return false;
  }
  // Even with a loopback host, the presence of userinfo signals a
  // host-confusion attack attempt — reject it outright rather than risk a
  // parser disagreement between this check and the HTTP client below.
  if (uri.userInfo.isNotEmpty) {
    return false;
  }
  return true;
}

/// Validates that [address] is a Stellar account ID (G-address) or a Stellar
/// contract address (C-address).
///
/// Uses full StrKey validation including the CRC16 checksum. Muxed account
/// IDs (M-addresses) are intentionally rejected: callers that need muxed
/// addresses must validate them separately.
///
/// Throws an [SmartAccountInvalidAddress] validation exception when [address] is not a
/// valid Stellar address. The exception message is
/// `"<fieldName> must be a valid Stellar address (G... or C...), got: <address>"`.
void requireStellarAddress(String address, {required String fieldName}) {
  if (!StrKey.isValidStellarAccountId(address) &&
      !StrKey.isValidContractId(address)) {
    throw SmartAccountInvalidAddress(
      '$fieldName must be a valid Stellar address (G... or C...), '
      'got: ${keyForMessage(address)}',
    );
  }
}

/// The XDR limit of a contract function name (`SCSymbol`), in bytes.
const int _maxFunctionNameBytes = 32;

/// Validates that [targetFn] is a non-blank contract function name of at most
/// 32 UTF-8 bytes.
///
/// Throws a [SmartAccountValidationException] (`invalidInput`) on `targetFn`
/// when the trimmed value is empty or the name exceeds 32 UTF-8 bytes.
void requireValidFunctionName(String targetFn) {
  if (targetFn.trim().isEmpty) {
    throw SmartAccountValidationException.invalidInput(
      'targetFn',
      'Function name cannot be empty',
    );
  }
  final byteLength = utf8.encode(targetFn).length;
  if (byteLength > _maxFunctionNameBytes) {
    throw SmartAccountValidationException.invalidInput(
      'targetFn',
      'Function name cannot exceed $_maxFunctionNameBytes bytes, '
          'got: $byteLength',
    );
  }
}

/// Validates a context rule name: non-empty and within the OpenZeppelin
/// contract's [OZConstants.maxNameSize]-byte (UTF-8) limit. Rejecting
/// oversized names client-side turns an opaque on-chain failure into a clear
/// error before submission.
///
/// Throws a [SmartAccountValidationException] (`invalidInput`) on `name` when
/// the name is empty or exceeds the byte limit.
void requireValidContextRuleName(String name) {
  if (name.isEmpty) {
    throw SmartAccountValidationException.invalidInput(
      'name',
      'Context rule name cannot be empty',
    );
  }
  final byteLength = utf8.encode(name).length;
  if (byteLength > OZConstants.maxNameSize) {
    throw SmartAccountValidationException.invalidInput(
      'name',
      'Context rule name cannot exceed ${OZConstants.maxNameSize} bytes, '
          'got: $byteLength',
    );
  }
}

/// Validates a policies map (policy contract address -> install
/// parameters): at most [OZConstants.maxPolicies] entries, each keyed by a
/// valid contract address (C...). The map values are the policies' install
/// parameters and are not inspected, so the check performs no encoding
/// work and is safe to run before a passkey ceremony or network access.
///
/// Throws a [SmartAccountValidationException] (`invalidInput`) on
/// `policies` when the map has too many entries, and a
/// [SmartAccountInvalidAddress] validation exception when a key is not a
/// valid contract address.
void requireValidPolicies<V>(Map<String, V> policies) {
  if (policies.length > OZConstants.maxPolicies) {
    throw SmartAccountValidationException.invalidInput(
      'policies',
      'Cannot install more than ${OZConstants.maxPolicies} policies, '
          'got: ${policies.length}',
    );
  }
  for (final address in policies.keys) {
    requireContractAddress(address, fieldName: 'policyAddress');
  }
}

/// Validates signers that are about to be added to the smart account
/// [walletContractId].
///
/// A Delegated signer must be a Stellar account (G-address) other than the
/// shared default deployer ([OZSmartAccountConfig.createDefaultDeployer]). A
/// contract delegate can let anyone authorize the account without a key
/// (GHSA-jpg9-m7w4-c7wc), the wallet itself included, and the default
/// deployer's secret derives from a public string. An External signer's key
/// data must not exceed the OpenZeppelin contract's
/// [OZConstants.maxExternalKeySize]-byte limit.
///
/// Signers already on a wallet are not checked here; reading them never
/// fails on these rules.
///
/// Throws a [SmartAccountValidationException] (`invalidInput`) when a
/// Delegated signer is the default deployer or the wallet itself, or when an
/// External signer's key data is too large, and a
/// [SmartAccountInvalidAddress] validation exception when a Delegated signer
/// is not a G-address.
Future<void> requireValidSigners(
  List<OZSmartAccountSigner> signers,
  String walletContractId,
) async {
  final rules = _AddedSignerRules(walletContractId);
  for (final signer in signers) {
    switch (signer) {
      case OZDelegatedSigner():
        await rules.requireValidDelegate(signer.address);
      case OZExternalSigner():
        _requireExternalKeySize(signer.keyData);
    }
  }
}

/// Exact names of smart-account functions that mutate wallet state or execute
/// arbitrary calls on its behalf.
const Set<String> _walletMutationFunctions = <String>{
  'execute',
  'upgrade',
  'add_policy',
  'remove_policy',
  'add_signer',
  'remove_signer',
  'add_context_rule',
  'remove_context_rule',
  'batch_add_signer',
  'update_context_rule_name',
  'update_context_rule_valid_until',
};

/// The text of [bytes], the payload of a Symbol or String value, or null when
/// the value has another type or the bytes are not valid UTF-8.
@internal
String? ozUtf8Text(Uint8List? bytes) =>
    bytes == null ? null : XdrUtf8.tryDecode(bytes);

/// Whether a signing operation runs on a generic signing path or on a
/// dedicated admin path for smart-account mutations.
@internal
enum OZMutationIntent { generic, admin }

/// Returns the strkey of [address] when it is an account or contract address,
/// and throws [SmartAccountInvalidInput] for every other [XdrSCAddressType].
@internal
String requireAccountOrContractAddress(XdrSCAddress address, String field) {
  switch (address.discriminant) {
    case XdrSCAddressType.SC_ADDRESS_TYPE_ACCOUNT:
    case XdrSCAddressType.SC_ADDRESS_TYPE_CONTRACT:
      return address.toStrKey();
    case XdrSCAddressType.SC_ADDRESS_TYPE_MUXED_ACCOUNT:
      throw SmartAccountInvalidInput(
        '$field has an unsupported address type: scAddressTypeMuxedAccount',
      );
    case XdrSCAddressType.SC_ADDRESS_TYPE_CLAIMABLE_BALANCE:
      throw SmartAccountInvalidInput(
        '$field has an unsupported address type: scAddressTypeClaimableBalance',
      );
    case XdrSCAddressType.SC_ADDRESS_TYPE_LIQUIDITY_POOL:
      throw SmartAccountInvalidInput(
        '$field has an unsupported address type: scAddressTypeLiquidityPool',
      );
    case XdrSCAddressType.SC_ADDRESS_TYPE_MUXED_CONTRACT:
      throw SmartAccountInvalidInput(
        '$field has an unsupported address type: scAddressTypeMuxedContract',
      );
    default:
      throw SmartAccountInvalidInput(
        '$field has an unsupported address type: '
        '${address.discriminant.enumName()}',
      );
  }
}

/// Enforces that [entry] invokes a wallet mutation function on
/// [walletContractId] only on an admin path whose [adminHostFunction] equals
/// the root invocation.
///
/// Walks the invocation tree depth first and checks every contract-call target
/// through [requireAccountOrContractAddress]. For a root `upgrade` call, also
/// checks that the target WASM hash is a 32-byte hash in [acceptedWasmHashes]
/// and that the operator is [walletContractId]. Makes no RPC request.
@internal
void requireWalletMutationIntent(
  XdrSorobanAuthorizationEntry entry,
  String walletContractId,
  XdrHostFunction? adminHostFunction,
  List<String> acceptedWasmHashes,
) {
  final mutations =
      <({XdrInvokeContractArgs call, String functionName, int depth})>[];

  // Depth-first pre-order decides which unsupported address fails first.
  void visit(XdrSorobanAuthorizedInvocation invocation, int depth) {
    final call = invocation.function.contractFn;
    if (invocation.function.discriminant ==
            XdrSorobanAuthorizedFunctionType
                .SOROBAN_AUTHORIZED_FUNCTION_TYPE_CONTRACT_FN &&
        call != null) {
      final target = requireAccountOrContractAddress(
        call.contractAddress,
        'Authorized invocation target',
      );
      // A name whose bytes are not valid UTF-8 names none of these functions.
      final functionName = XdrUtf8.tryDecode(call.functionNameBytes);
      if (target == walletContractId &&
          functionName != null &&
          _walletMutationFunctions.contains(functionName)) {
        mutations.add((call: call, functionName: functionName, depth: depth));
      }
    }
    for (final sub in invocation.subInvocations) {
      visit(sub, depth + 1);
    }
  }

  visit(entry.rootInvocation, 0);

  if (mutations.isEmpty) {
    return;
  }

  if (adminHostFunction == null) {
    throw const SmartAccountInvalidInput(
      'Refusing a smart-account mutation on a generic signing path. '
      'Use the dedicated admin signing method.',
    );
  }

  if (mutations.length > 1 || mutations.first.depth != 0) {
    throw const SmartAccountInvalidInput(
      'Refusing nested or multiple smart-account mutations in one '
      'authorization tree.',
    );
  }

  final hostInvoke = adminHostFunction.invokeContract;
  if (adminHostFunction.discriminant !=
          XdrHostFunctionType.HOST_FUNCTION_TYPE_INVOKE_CONTRACT ||
      hostInvoke == null) {
    throw const SmartAccountInvalidInput(
      'The admin authorization root does not match an invokeContract '
      'transaction.',
    );
  }

  final mutation = mutations.first;
  if (!Util.constantTimeEquals(
    _encodeInvokeContractArgs(mutation.call),
    _encodeInvokeContractArgs(hostInvoke),
  )) {
    throw const SmartAccountInvalidInput(
      'The admin authorization root does not match the transaction host '
      'function.',
    );
  }

  if (mutation.functionName == 'upgrade') {
    _requireValidUpgradeTarget(
      mutation.call,
      walletContractId,
      acceptedWasmHashes,
    );
  }
}

void _requireValidUpgradeTarget(
  XdrInvokeContractArgs call,
  String walletContractId,
  List<String> acceptedWasmHashes,
) {
  final newWasmHashVal = call.args.isNotEmpty ? call.args[0] : null;
  if (newWasmHashVal == null ||
      newWasmHashVal.discriminant != XdrSCValType.SCV_BYTES ||
      newWasmHashVal.bytes == null) {
    throw const SmartAccountInvalidInput(
      'The upgrade target must be a 32-byte WASM hash.',
    );
  }
  final hashBytes = newWasmHashVal.bytes!.sCBytes;
  if (hashBytes.length != 32) {
    throw SmartAccountInvalidInput(
      'newWasmHash must be a 32-byte hash (got ${hashBytes.length} bytes)',
    );
  }
  final hashHex = Util.bytesToHex(hashBytes);
  // Every accepted hash has a digest scheme; the config requires it.
  if (!acceptedWasmHashes.contains(hashHex)) {
    throw SmartAccountInvalidInput(
      'newWasmHash $hashHex is not in `acceptedWasmHashes`, so the SDK would '
      'refuse to connect to the wallet after the upgrade',
    );
  }
  final operatorVal = call.args.length >= 2 ? call.args[1] : null;
  if (operatorVal == null ||
      operatorVal.discriminant != XdrSCValType.SCV_ADDRESS ||
      operatorVal.address == null) {
    throw const SmartAccountInvalidInput(
      'The upgrade operator must be the wallet itself.',
    );
  }
  final operatorAddress = requireAccountOrContractAddress(
    operatorVal.address!,
    'Upgrade operator',
  );
  if (operatorAddress != walletContractId) {
    throw const SmartAccountInvalidInput(
      'The upgrade operator must be the wallet itself.',
    );
  }
}

Uint8List _encodeInvokeContractArgs(XdrInvokeContractArgs args) {
  final stream = XdrDataOutputStream();
  XdrInvokeContractArgs.encode(stream, args);
  return Uint8List.fromList(stream.bytes);
}

/// Wallet functions that add signers, with the index of the argument that
/// holds them and whether that argument is a `Vec` of signers
/// (stellar-accounts 0.8.0 signatures: `add_signer(context_rule_id,
/// signer)`, `batch_add_signer(context_rule_id, signers)`,
/// `add_context_rule(context_type, name, valid_until, signers, policies)`).
const Map<String, ({int index, bool isList})> _signerAddingFunctions =
    <String, ({int index, bool isList})>{
      'add_signer': (index: 1, isList: false),
      'batch_add_signer': (index: 1, isList: true),
      'add_context_rule': (index: 3, isList: true),
    };

/// Validates, with the rules of [requireValidSigners], every signer that an
/// `add_signer`, `batch_add_signer` or `add_context_rule` call on the smart
/// account [walletContractId] adds, as the root call of [entry].
///
/// The signing pipelines run this over each smart account entry before they
/// ask any signer, so a transaction built from raw contract calls cannot add
/// a Delegated signer that `OZSignerManager.addDelegated` or
/// `OZContextRuleManager.addContextRule` refuses. The mutation guard runs
/// first, so a signer-adding call on the smart account is the root. The rules
/// apply to the fields of each signer value as the contract stores them,
/// without the checks of [OZDelegatedSigner] and [OZExternalSigner]: an
/// External signer with empty key data or with a verifier that is no contract
/// passes, as the contract accepts it (the smart-account-kit accepts an
/// account or a contract as verifier and refuses the other address types),
/// while a muxed contract address (W...) as a Delegated address or an
/// External verifier fails, as the kit refuses it. A call without the signer
/// argument is left to the contract, which rejects it.
///
/// Throws a [SmartAccountValidationException] when an added signer fails
/// the rules, or when the signer list argument of `batch_add_signer` or
/// `add_context_rule` is not a `Vec`, and a
/// [SmartAccountTransactionSigningFailed] when an added signer is not a
/// signer value.
Future<void> requireValidAddedSigners(
  XdrSorobanAuthorizationEntry entry,
  String walletContractId,
) async {
  final invocation = entry.rootInvocation;
  final call = invocation.function.contractFn;
  if (invocation.function.discriminant !=
          XdrSorobanAuthorizedFunctionType
              .SOROBAN_AUTHORIZED_FUNCTION_TYPE_CONTRACT_FN ||
      call == null) {
    return;
  }
  // A name whose bytes are not valid UTF-8 names none of these functions.
  final String? functionName = XdrUtf8.tryDecode(call.functionNameBytes);
  final position = _signerAddingFunctions[functionName];
  if (position == null ||
      OZAddressStrKey.fromXdr(call.contractAddress) != walletContractId ||
      call.args.length <= position.index) {
    return;
  }

  final argument = call.args[position.index];
  final List<XdrSCVal> signerValues;
  if (!position.isList) {
    signerValues = <XdrSCVal>[argument];
  } else if (argument.discriminant == XdrSCValType.SCV_VEC) {
    signerValues = argument.vec ?? const <XdrSCVal>[];
  } else {
    throw SmartAccountValidationException.invalidInput(
      'signers',
      '$functionName on $walletContractId carries '
          '${argument.discriminant.enumName()} at argument '
          '${position.index}, where a Vec of signers is expected',
    );
  }
  final rules = _AddedSignerRules(walletContractId);
  for (final value in signerValues) {
    await _requireValidAddedSignerValue(value, rules);
  }
}

/// Applies the rules of [requireValidSigners] to one raw signer [value],
/// read field by field as the contract stores it.
Future<void> _requireValidAddedSignerValue(
  XdrSCVal value,
  _AddedSignerRules rules,
) async {
  final elements = value.discriminant == XdrSCValType.SCV_VEC
      ? value.vec
      : null;
  if (elements == null || elements.isEmpty) {
    throw SmartAccountTransactionException.signingFailed(
      'Signer ScVal is not a non-empty Vec',
    );
  }
  if (elements[0].discriminant != XdrSCValType.SCV_SYMBOL) {
    throw SmartAccountTransactionException.signingFailed(
      'First element of signer Vec is not a Symbol',
    );
  }
  final tag = ozUtf8Text(elements[0].symBytes);
  switch (tag) {
    case 'Delegated':
      final address = elements.length >= 2 ? elements[1].address : null;
      if (address == null) {
        throw SmartAccountTransactionException.signingFailed(
          'Delegated signer second element is not an Address',
        );
      }
      _refuseMuxedContract(address, 'Delegated signer address');
      await rules.requireValidDelegate(address.toStrKey());
    case 'External':
      final verifier = elements.length >= 3 ? elements[1].address : null;
      final keyData = elements.length >= 3 ? elements[2].bytes : null;
      if (verifier == null || keyData == null) {
        throw SmartAccountTransactionException.signingFailed(
          'External signer Vec must hold an Address and Bytes',
        );
      }
      _refuseMuxedContract(verifier, 'External signer verifier address');
      _requireExternalKeySize(keyData.sCBytes);
    default:
      throw SmartAccountTransactionException.signingFailed(
        tag == null
            ? 'Signer type tag is not valid UTF-8'
            : "Unknown signer type tag: '$tag'",
      );
  }
}

/// Refuses a signer [address] of the muxed contract type (W...), which the
/// smart-account-kit cannot convert to a strkey and refuses; every other
/// address type passes.
void _refuseMuxedContract(XdrSCAddress address, String field) {
  if (address.discriminant == XdrSCAddressType.SC_ADDRESS_TYPE_MUXED_CONTRACT) {
    throw SmartAccountValidationException.invalidInput(
      'signer',
      '$field has an unsupported address type: '
          '${address.discriminant.enumName()}, got: ${address.toStrKey()}',
    );
  }
}

void _requireExternalKeySize(Uint8List keyData) {
  if (keyData.length > OZConstants.maxExternalKeySize) {
    throw SmartAccountValidationException.invalidInput(
      'keyData',
      'External signer key data cannot exceed '
          '${OZConstants.maxExternalKeySize} bytes, '
          'got: ${keyData.length}',
    );
  }
}

/// The Delegated signer rules for one validation pass over signers added to
/// the smart account [walletContractId]; the shared default deployer's
/// address is derived once per pass.
final class _AddedSignerRules {
  _AddedSignerRules(this.walletContractId);

  final String walletContractId;

  String? _defaultDeployerAddress;

  Future<void> requireValidDelegate(String address) async {
    final defaultDeployer = _defaultDeployerAddress ??=
        (await OZSmartAccountConfig.createDefaultDeployer()).accountId;
    if (address == defaultDeployer) {
      throw SmartAccountValidationException.invalidInput(
        'signer',
        'The shared default deployer $address cannot be a delegated signer: '
            'its secret derives from a public string, so anyone could '
            'authorize the account through it',
      );
    }
    if (address == walletContractId) {
      throw SmartAccountValidationException.invalidInput(
        'signer',
        'The smart account $walletContractId cannot be its own delegated '
            'signer',
      );
    }
    if (!StrKey.isValidStellarAccountId(address)) {
      throw SmartAccountInvalidAddress(
        'A delegated signer must be a Stellar account (G-address), got: '
        '$address. Delegating to a contract can let anyone authorize the '
        'account.',
      );
    }
  }
}

// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:typed_data';

import '../../soroban/contract_address_guard.dart';
import '../../soroban/soroban_auth.dart';
import '../../util.dart';
import '../../xdr/xdr_sc_val.dart';
import '../core/smart_account_errors.dart';
import 'oz_smart_account_builders.dart';
import 'oz_smart_account_types.dart';
import 'oz_validation.dart';

/// Type of operations a context rule applies to.
///
/// Defines the matching criteria for a context rule, including default
/// catch-all behaviour, contract-specific calls, and contract-creation
/// patterns. Four matching types are supported:
///
/// - [OZContextRuleTypeDefault]: matches any operation. Within tier 1 or
///   tier 2 of automatic resolution, a Default rule is dropped when the
///   same tier also has a specific rule. An earlier tier takes precedence,
///   and tier 3 has no such preference.
/// - [OZContextRuleTypeCallContract]: matches invocations of a specific
///   contract address.
/// - [OZContextRuleTypeCreateContract]: matches contract deployments using a
///   specific WASM hash.
/// - [OZContextRuleTypeCreateContractExternalRef]: matches contract
///   deployments from the executable reference that an owner contract
///   stores under a tag (CAP-0085).
///
/// `toString` returns a short key that error messages use to name a context:
/// `Default`, `CallContract:<contract address>`,
/// `CreateContract:<WASM hash in lowercase hex>` and
/// `CreateContractExternalRef:<owner>:<tag>`.
sealed class OZContextRuleType {
  const OZContextRuleType();

  /// Converts this rule type to its on-chain `ScVal` representation.
  ///
  /// The on-chain shape is:
  ///
  /// - [OZContextRuleTypeDefault]: `Vec([Symbol("Default")])`
  /// - [OZContextRuleTypeCallContract]:
  ///   `Vec([Symbol("CallContract"), Address(contractAddress)])`
  /// - [OZContextRuleTypeCreateContract]:
  ///   `Vec([Symbol("CreateContract"), Bytes(wasmHash)])`
  /// - [OZContextRuleTypeCreateContractExternalRef]:
  ///   `Vec([Symbol("CreateContractExternalRef"), Address(owner), String(tag)])`
  ///
  /// Throws an [SmartAccountInvalidAddress] validation exception when the contract
  /// address on a [OZContextRuleTypeCallContract] or the owner on a
  /// [OZContextRuleTypeCreateContractExternalRef] cannot be encoded.
  XdrSCVal toScVal() {
    final self = this;
    if (self is OZContextRuleTypeDefault) {
      return XdrSCVal.forVec([XdrSCVal.forSymbol('Default')]);
    }
    if (self is OZContextRuleTypeCallContract) {
      try {
        final scAddress = Address.forContractId(self.contractAddress).toXdr();
        return XdrSCVal.forVec([
          XdrSCVal.forSymbol('CallContract'),
          XdrSCVal.forAddress(scAddress),
        ]);
      } catch (e) {
        throw SmartAccountValidationException.invalidAddress(
          keyForMessage(self.contractAddress),
          cause: e,
        );
      }
    }
    if (self is OZContextRuleTypeCreateContract) {
      return XdrSCVal.forVec([
        XdrSCVal.forSymbol('CreateContract'),
        XdrSCVal.forBytes(self.wasmHash),
      ]);
    }
    if (self is OZContextRuleTypeCreateContractExternalRef) {
      final XdrSCVal owner;
      try {
        owner = XdrSCVal.forAddressStrKey(self.owner);
      } catch (e) {
        throw SmartAccountValidationException.invalidAddress(
          keyForMessage(self.owner),
          cause: e,
        );
      }
      return XdrSCVal.forVec([
        XdrSCVal.forSymbol('CreateContractExternalRef'),
        owner,
        XdrSCVal.forString(self.tag),
      ]);
    }
    throw StateError('Unhandled OZContextRuleType: $self');
  }
}

/// Matches any operation. Within tier 1 or tier 2 of automatic resolution, a
/// Default rule is dropped when the same tier also has a specific rule. An
/// earlier tier takes precedence, and tier 3 has no such preference.
final class OZContextRuleTypeDefault extends OZContextRuleType {
  /// Constructs the default rule type.
  const OZContextRuleTypeDefault();

  @override
  bool operator ==(Object other) =>
      identical(this, other) || other is OZContextRuleTypeDefault;

  @override
  int get hashCode => (OZContextRuleTypeDefault).hashCode;

  @override
  String toString() => 'Default';
}

/// Matches invocations targeting a specific contract address.
final class OZContextRuleTypeCallContract extends OZContextRuleType {
  /// Constructs a call-contract rule for [contractAddress] (a C-address).
  const OZContextRuleTypeCallContract(this.contractAddress);

  /// Contract address (C-address, 56 characters) the rule applies to.
  final String contractAddress;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is OZContextRuleTypeCallContract &&
        other.contractAddress == contractAddress;
  }

  @override
  int get hashCode => contractAddress.hashCode;

  @override
  String toString() => 'CallContract:$contractAddress';
}

/// Matches contract deployments using a specific WASM hash.
final class OZContextRuleTypeCreateContract extends OZContextRuleType {
  /// Constructs a create-contract rule for the given [wasmHash] (32 bytes).
  ///
  /// The bytes are copied so the caller may mutate the source buffer
  /// afterwards without affecting the rule.
  OZContextRuleTypeCreateContract(Uint8List wasmHash)
    : wasmHash = Uint8List.fromList(wasmHash);

  /// WASM hash (32 bytes) the rule matches against.
  final Uint8List wasmHash;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! OZContextRuleTypeCreateContract) return false;
    if (other.wasmHash.length != wasmHash.length) return false;
    // why: constant-time byte comparison so a hash-prefix oracle cannot leak
    // through timing differences when comparing wasm-hash rules.
    return Util.constantTimeEquals(wasmHash, other.wasmHash);
  }

  @override
  int get hashCode {
    var result = 1;
    for (final b in wasmHash) {
      result = 31 * result + b;
    }
    return result;
  }

  @override
  String toString() => 'CreateContract:${Util.bytesToHex(wasmHash)}';
}

/// Matches contract deployments from a CAP-0085 executable reference: the
/// WASM hash that the contract [owner] stores under [tag].
///
/// The hash is resolved when the contract is deployed, so the rule trusts
/// the owner contract to keep the reference pointing at acceptable code. An
/// account build without this rule kind, such as stellar-accounts 0.7,
/// rejects it during simulation.
final class OZContextRuleTypeCreateContractExternalRef
    extends OZContextRuleType {
  /// Constructs an external-reference rule for the reference [owner] stores
  /// under [tag].
  const OZContextRuleTypeCreateContractExternalRef(this.owner, this.tag);

  /// Address of the contract that stores the executable reference, a
  /// C-address for a rule built with
  /// [OZBuilders.createCreateContractExternalRefContextType]. A rule read
  /// from the chain keeps the stored address as its strkey.
  final String owner;

  /// The tag the reference is stored under.
  final String tag;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is OZContextRuleTypeCreateContractExternalRef &&
        other.owner == owner &&
        other.tag == tag;
  }

  @override
  int get hashCode => Object.hash(owner, tag);

  @override
  String toString() => 'CreateContractExternalRef:$owner:$tag';
}

/// Parsed representation of a context rule loaded from on-chain storage.
///
/// Carries the rule's identifier, matching type, human-readable name, signer
/// and policy attachments, and an optional last ledger at which it applies.
class OZParsedContextRule {
  /// Constructs a parsed context rule with all fields supplied.
  const OZParsedContextRule({
    required this.id,
    required this.contextType,
    required this.name,
    required this.signers,
    required this.signerIds,
    required this.policies,
    required this.policyIds,
    this.validUntil,
  });

  /// Unique identifier of this context rule.
  final int id;

  /// The matching type that determines which operations this rule applies
  /// to.
  final OZContextRuleType contextType;

  /// Human-readable name for the rule.
  final String name;

  /// Signers that can authorise operations matching this rule.
  final List<OZSmartAccountSigner> signers;

  /// Signer IDs positionally aligned with [signers].
  final List<int> signerIds;

  /// Policy contract addresses constraining matching operations.
  final List<String> policies;

  /// Policy IDs positionally aligned with [policies].
  final List<int> policyIds;

  /// The last ledger at which this rule applies; `null` means no
  /// expiration.
  final int? validUntil;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! OZParsedContextRule) return false;
    return other.id == id &&
        other.contextType == contextType &&
        other.name == name &&
        _listEquals(other.signers, signers) &&
        _listEquals(other.signerIds, signerIds) &&
        _listEquals(other.policies, policies) &&
        _listEquals(other.policyIds, policyIds) &&
        other.validUntil == validUntil;
  }

  @override
  int get hashCode => Object.hash(
    id,
    contextType,
    name,
    Object.hashAll(signers),
    Object.hashAll(signerIds),
    Object.hashAll(policies),
    Object.hashAll(policyIds),
    validUntil,
  );

  static bool _listEquals<T>(List<T> a, List<T> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

/// Builder utilities for OpenZeppelin smart-account context rules.
///
/// Provides type-safe constructors for [OZContextRuleType] and helpers for
/// inspecting parsed rules. These functions are separated from
/// [OZSmartAccountBuilders] to keep core builder utilities free of
/// OZ-specific context-rule types.
class OZBuilders {
  OZBuilders._(); // coverage:ignore-line

  /// Creates a [OZContextRuleTypeDefault] rule.
  ///
  /// Default rules match any operation. Within tier 1 or tier 2 of automatic
  /// resolution, a Default rule is dropped when the same tier also has a
  /// specific rule. An earlier tier takes precedence, and tier 3 has no such
  /// preference.
  static OZContextRuleType createDefaultContextType() {
    return const OZContextRuleTypeDefault();
  }

  /// Creates a [OZContextRuleTypeCallContract] rule for [contractAddress].
  ///
  /// Useful for restricting signers to specific dApps or operations.
  ///
  /// Throws an [SmartAccountInvalidAddress] validation exception when [contractAddress]
  /// is not a valid contract address.
  static OZContextRuleType createCallContractContextType(
    String contractAddress,
  ) {
    requireContractAddress(contractAddress, fieldName: 'contractAddress');
    return OZContextRuleTypeCallContract(contractAddress);
  }

  /// Creates a [OZContextRuleTypeCreateContract] rule from a hex-encoded WASM
  /// hash.
  ///
  /// [wasmHashHex] may optionally be prefixed with `0x`. After stripping the
  /// prefix the string must be exactly 64 hex characters (32 bytes).
  ///
  /// Throws an [SmartAccountInvalidInput] validation exception when [wasmHashHex] is
  /// not the required length or holds a character outside 0-9, a-f and A-F.
  static OZContextRuleType createCreateContractContextTypeFromHex(
    String wasmHashHex,
  ) {
    final cleanHash = wasmHashHex.startsWith('0x')
        ? wasmHashHex.substring(2)
        : wasmHashHex;
    if (cleanHash.length != 64) {
      throw SmartAccountValidationException.invalidInput(
        'wasmHash',
        'WASM hash must be 32 bytes (64 hex characters), got: '
            '${cleanHash.length} characters',
      );
    }
    final Uint8List hashBytes;
    try {
      hashBytes = Util.hexToBytes(cleanHash);
    } on FormatException catch (e) {
      throw SmartAccountValidationException.invalidInput(
        'wasmHash',
        'WASM hash is not hex: ${e.message}',
        cause: e,
      );
    }
    return OZContextRuleTypeCreateContract(hashBytes);
  }

  /// Creates a [OZContextRuleTypeCreateContract] rule from raw WASM-hash
  /// bytes.
  ///
  /// [wasmHash] must be exactly 32 bytes long. Throws an [SmartAccountInvalidInput]
  /// validation exception otherwise.
  static OZContextRuleType createCreateContractContextTypeFromBytes(
    Uint8List wasmHash,
  ) {
    if (wasmHash.length != 32) {
      throw SmartAccountValidationException.invalidInput(
        'wasmHash',
        'WASM hash must be 32 bytes, got: ${wasmHash.length}',
      );
    }
    return OZContextRuleTypeCreateContract(wasmHash);
  }

  /// Creates a [OZContextRuleTypeCreateContractExternalRef] rule.
  ///
  /// The rule applies only when deploying contracts from a CAP-0085
  /// executable reference: the WASM hash that the [owner] contract stores
  /// under [tag]. The hash is resolved at deployment time, so the rule
  /// trusts the owner contract to keep the reference pointing at acceptable
  /// code. An account build without this rule kind, such as
  /// stellar-accounts 0.7, rejects it during simulation.
  ///
  /// ```dart
  /// final contextType = OZBuilders.createCreateContractExternalRefContextType(
  ///   'CDEF5678...',
  ///   'account-v1',
  /// );
  /// ```
  ///
  /// Throws an [SmartAccountInvalidAddress] validation exception when
  /// [owner] is not a valid contract address.
  static OZContextRuleType createCreateContractExternalRefContextType(
    String owner,
    String tag,
  ) {
    requireContractAddress(owner, fieldName: 'owner');
    return OZContextRuleTypeCreateContractExternalRef(owner, tag);
  }

  /// Returns the unique signers from [rules], removing duplicates across
  /// rules.
  ///
  /// Iterates through each rule's signer list and delegates to
  /// [OZSmartAccountBuilders.collectUniqueSigners] for the deduplication
  /// pass; the first occurrence of each unique signer is preserved.
  static List<OZSmartAccountSigner> collectUniqueSignersFromRules(
    List<OZParsedContextRule> rules,
  ) {
    final allSigners = <OZSmartAccountSigner>[];
    for (final rule in rules) {
      allSigners.addAll(rule.signers);
    }
    return OZSmartAccountBuilders.collectUniqueSigners(allSigners);
  }
}

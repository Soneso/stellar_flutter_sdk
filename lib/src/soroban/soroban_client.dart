// Copyright 2025 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:typed_data';

import 'package:stellar_flutter_sdk/src/account.dart';
import 'package:stellar_flutter_sdk/src/constants/network_constants.dart';
import 'package:stellar_flutter_sdk/src/invoke_host_function_operation.dart';
import 'package:stellar_flutter_sdk/src/restore_footprint_operation.dart';
import 'package:stellar_flutter_sdk/src/soroban/contract_address_guard.dart';
import 'package:stellar_flutter_sdk/src/soroban/contract_spec.dart';
import 'package:stellar_flutter_sdk/src/soroban/sac_client.dart';
import 'package:stellar_flutter_sdk/src/soroban/soroban_auth.dart';
import 'package:stellar_flutter_sdk/src/soroban/soroban_contract_parser.dart';
import 'package:stellar_flutter_sdk/src/soroban/soroban_server.dart';
import 'package:stellar_flutter_sdk/src/transaction.dart';
import 'package:stellar_flutter_sdk/src/util.dart';
import 'package:stellar_flutter_sdk/src/xdr/txrep_helper.dart';
import 'package:stellar_flutter_sdk/src/xdr/xdr.dart';

import '../key_pair.dart';
import '../network.dart';

/// A failed simulation observed through [AssembledTransaction.getSimulationData].
///
/// [reportedContractError] is a heuristic selection. Earlier caught errors,
/// several failing contracts, or unrelated rolled-back errors can win.
/// Without RPC debug events, only a contract-error header supplies a code.
class SorobanSimulationException implements Exception {
  /// The simulation failure text, with diagnostic provenance when available.
  final String message;

  /// Immutable snapshot of base64 [XdrDiagnosticEvent] strings in emission
  /// order, including duplicates and entries that cannot be decoded.
  final List<String> diagnosticEventsXdr;

  /// The immutable selection from [SimulateTransactionResponse.reportedContractError].
  final ReportedContractError? reportedContractError;

  /// The original JSON-RPC error, retaining its code, message and data.
  /// The referenced [SorobanRpcErrorResponse] remains mutable.
  final SorobanRpcErrorResponse? rpcError;

  /// Creates a simulation failure with a copied event snapshot.
  /// Diagnostic provenance appends its code and optional contract ID to [message].
  SorobanSimulationException(
    String message, {
    List<String> diagnosticEventsXdr = const <String>[],
    this.reportedContractError,
    this.rpcError,
  }) : diagnosticEventsXdr = List<String>.unmodifiable(diagnosticEventsXdr),
       message = reportedContractError?.appendToMessage(message) ?? message;

  /// Returns the exception prefix followed by [message].
  @override
  String toString() => 'Exception: $message';
}

/// High-level client for interacting with deployed Soroban smart contracts.
///
/// SorobanClient provides a convenient interface for invoking contract methods,
/// handling authorization, and managing transactions. It automatically:
/// - Loads contract specifications and method signatures
/// - Simulates transactions before submission
/// - Handles resource footprints and fees
/// - Manages authorization entries
/// - Polls for transaction completion
///
/// The client simplifies common workflows like:
/// - Reading contract data (read-only calls)
/// - Writing to contracts (state-changing calls)
/// - Deploying new contracts
/// - Installing contract code
///
/// Example - Basic contract interaction:
/// ```dart
/// try {
///   final options = ClientOptions(
///     sourceAccountKeyPair: myKeyPair,
///     contractId: 'CABC...',
///     network: Network.TESTNET,
///     rpcUrl: 'https://soroban-testnet.stellar.org:443',
///   );
///
///   final client = await SorobanClient.forClientOptions(options: options);
///
///   // Read-only call (automatically detected, no signing needed)
///   final balance = await client.invokeMethod(
///     name: 'balance',
///     args: [Address.forAccountId(accountId).toXdrSCVal()],
///   );
///
///   // Write call (automatically signed and submitted)
///   final result = await client.invokeMethod(
///     name: 'transfer',
///     args: [
///       Address.forAccountId(fromAccount).toXdrSCVal(),
///       Address.forAccountId(toAccount).toXdrSCVal(),
///       XdrSCVal.forI128Parts(BigInt.zero, BigInt.from(1000)),
///     ],
///   );
/// } catch (e) {
///   print('Contract invocation failed: $e');
/// }
/// ```
///
/// Example - Deploy a contract (complete workflow):
/// ```dart
/// try {
///   // Step 1: Install the contract code
///   final wasmBytes = await File('contract.wasm').readAsBytes();
///   final installRequest = InstallRequest(
///     wasmBytes: wasmBytes,
///     sourceAccountKeyPair: myKeyPair,
///     network: Network.TESTNET,
///     rpcUrl: rpcUrl,
///   );
///
///   final wasmHash = await SorobanClient.install(installRequest: installRequest);
///   print('Contract installed with hash: $wasmHash');
///
///   // Step 2: Deploy the contract instance
///   final deployRequest = DeployRequest(
///     sourceAccountKeyPair: myKeyPair,
///     network: Network.TESTNET,
///     rpcUrl: rpcUrl,
///     wasmHash: wasmHash,
///     constructorArgs: [XdrSCVal.forU32(initialValue)],
///     // Optional: provide custom salt for deterministic contract ID
///     // salt: XdrUint256(customSaltBytes),
///   );
///
///   final client = await SorobanClient.deploy(deployRequest: deployRequest);
///   print('Contract deployed: ${client.getContractId()}');
///
///   // Step 3: Interact with deployed contract
///   final result = await client.invokeMethod(
///     name: 'initialize',
///     args: [XdrSCVal.forU32(42)],
///   );
///   print('Contract initialized successfully');
/// } catch (e) {
///   print('Deployment failed: $e');
/// }
/// ```
///
/// See also:
/// - [AssembledTransaction] for advanced transaction control
/// - [SorobanServer] for low-level RPC access
/// - [ContractSpec] for type conversion utilities
/// - [Soroban Documentation](https://developers.stellar.org/docs/build/smart-contracts/overview)
class SorobanClient {
  static const _CONSTRUCTOR_FUNC = "__constructor";
  List<XdrSCSpecEntry> _specEntries = List<XdrSCSpecEntry>.empty(
    growable: true,
  );

  /// Client options for interacting with soroban.
  ClientOptions _options;

  /// Contract method names extracted from the spec entries
  List<String> _methodNames = List<String>.empty(growable: true);

  /// Contract specification utility
  late final ContractSpec _contractSpec;

  /// Whether transactions built by this client are read-only, see
  /// [AssembledTransactionOptions.readOnly].
  final bool _readOnly;

  /// Private constructor that requires pre-loaded contract specification entries.
  ///
  /// This constructor is private to ensure proper contract initialization.
  /// Use factory methods instead:
  /// - [SorobanClient.forClientOptions] - Automatically loads contract spec from chain
  /// - [SorobanClient.deploy] - Deploys a new contract and returns initialized client
  ///
  /// Factory methods handle contract spec loading and validation automatically.
  SorobanClient._(this._specEntries, this._options, [this._readOnly = false]) {
    _contractSpec = ContractSpec(_specEntries);
    for (XdrSCSpecEntry entry in _specEntries) {
      if (entry.discriminant == XdrSCSpecEntryKind.SC_SPEC_ENTRY_FUNCTION_V0) {
        final function = entry.functionV0;
        if (function == null || function.name == _CONSTRUCTOR_FUNC) {
          continue;
        }
        _methodNames.add(function.name);
      }
    }
  }

  /// Loads the contract info for the contractId provided by the [options],
  /// and then constructs a SorobanClient by using the loaded contract info.
  ///
  /// A Stellar Asset Contract has no wasm and no contract info. For it the
  /// client opens with the spec embedded in the SDK, after one more read of
  /// the contract instance; see [SACClient].
  ///
  /// Throws an [ArgumentError] before any request when the contractId is
  /// neither a contract (C...) address nor the 64-character hex of a contract
  /// id.
  static Future<SorobanClient> forClientOptions({
    required ClientOptions options,
  }) async {
    checkContractAddress(options.contractId, 'The contract to load');
    SorobanServer server;
    if (options.server != null) {
      server = options.server!;
    } else {
      server = SorobanServer(options.rpcUrl);
      server.enableLogging = options.enableServerLogging;
    }
    final info = await server.loadContractInfoForContractId(options.contractId);
    if (info != null) {
      return SorobanClient._(info.specEntries, options);
    }
    final instance = await server.getContractData(
      options.contractId,
      XdrSCVal.forLedgerKeyContractInstance(),
      XdrContractDataDurability.PERSISTENT,
    );
    final executable =
        instance?.ledgerEntryDataXdr.contractData?.val.instance?.executable;
    if (executable?.discriminant ==
        XdrContractExecutableType.CONTRACT_EXECUTABLE_STELLAR_ASSET) {
      return SorobanClient._(SACClient.specEntries(), options);
    }
    throw Exception(
      "Could not load contract info for the contract: ${options.contractId}",
    );
  }

  /// Creates a SorobanClient from [specEntries] without sending a request.
  ///
  /// The contract id of [options] is checked as an address (`C...`) or as
  /// the 64-character hex of a contract id; a `G...` or other address throws
  /// an [ArgumentError] before any request. The client keeps the given
  /// [specEntries] as they are. With [readOnly] set, the transactions this
  /// client builds follow [AssembledTransactionOptions.readOnly].
  static SorobanClient forSpecEntries({
    required List<XdrSCSpecEntry> specEntries,
    required ClientOptions options,
    bool readOnly = false,
  }) {
    checkContractAddress(options.contractId, 'The contract to invoke');
    return SorobanClient._(specEntries, options, readOnly);
  }

  /// After deploying the contract it creates and returns a new SorobanClient for the deployed contract.
  /// The contract must be installed before calling this method. You can use `SorobanClient.install`
  /// to install the contract.
  ///
  /// The spec of the returned client is read from the installed code before
  /// the deployment is submitted. Code that [SorobanContractParser] rejects,
  /// including code without a spec section, throws
  /// [SorobanContractParserFailed] before any transaction is built; such code
  /// deploys through [CreateContractWithConstructorHostFunction] directly.
  /// Simulation failures observed during validation throw [SorobanSimulationException]
  /// with an event snapshot and the heuristic selection described by
  /// [SimulateTransactionResponse.reportedContractError].
  ///
  /// A transaction that the network included as failed throws an [Exception]
  /// with its hash and its result XDR.
  static Future<SorobanClient> deploy({
    required DeployRequest deployRequest,
  }) async {
    // Load the spec from the wasm code entry before deploying: the code entry
    // was settled by the install transaction, while reading the contract
    // instance right after deployment races the RPC's ledger-entry ingestion,
    // so a successful deployment could surface as a load failure.
    SorobanServer server;
    if (deployRequest.server != null) {
      server = deployRequest.server!;
    } else {
      server = SorobanServer(deployRequest.rpcUrl);
      server.enableLogging = deployRequest.enableSorobanServerLogging;
    }
    final contractInfo = await server.loadContractInfoForWasmId(
      deployRequest.wasmHash,
    );

    final sourceAddress = Address.forAccountId(
      deployRequest.sourceAccountKeyPair.accountId,
    );
    final createContractHostFunction =
        CreateContractWithConstructorHostFunction(
          sourceAddress,
          deployRequest.wasmHash,
          deployRequest.constructorArgs ?? [],
          salt: deployRequest.salt,
        );

    final op = InvokeHostFuncOpBuilder(createContractHostFunction).build();
    final clientOptions = ClientOptions(
      sourceAccountKeyPair: deployRequest.sourceAccountKeyPair,
      contractId: "ignored",
      network: deployRequest.network,
      rpcUrl: deployRequest.rpcUrl,
      server: deployRequest.server,
      enableServerLogging: deployRequest.enableSorobanServerLogging,
    );
    final options = AssembledTransactionOptions(
      clientOptions: clientOptions,
      methodOptions: deployRequest.methodOptions,
      method: SorobanClient._CONSTRUCTOR_FUNC,
      arguments: deployRequest.constructorArgs,
      enableSorobanServerLogging: deployRequest.enableSorobanServerLogging,
    );
    final tx = await AssembledTransaction.buildWithOp(
      operation: op,
      options: options,
    );
    final response = await tx.signAndSend();
    _throwIfFailed(tx, response);
    final contractId = response.getCreatedContractId();
    if (contractId == null) {
      throw Exception("Could not get contract id for deployed contract");
    }
    clientOptions.contractId = StrKey.encodeContractIdHex(contractId);
    if (contractInfo != null) {
      return SorobanClient._(contractInfo.specEntries, clientOptions);
    }
    return SorobanClient.forClientOptions(options: clientOptions);
  }

  /// Deploys a new contract instance from a CAP-85 external reference and
  /// creates a [SorobanClient] for it.
  ///
  /// The executable of the new instance names an owner contract and a tag;
  /// the owner's persistent entry under that tag holds the hash of the wasm
  /// the instance runs. Nothing is installed as part of the deployment.
  ///
  /// The create operation uses the CREATE_CONTRACT_V2 host function form with
  /// the given constructor arguments (an empty vector when none are given), as
  /// [deploy] does. For the plain CREATE_CONTRACT form, build the operation
  /// directly with [CreateContractFromExternalRefHostFunction].
  ///
  /// Only a contract can hold the tag entry, so a
  /// [DeployFromExternalRefRequest.executableOwner] that is not a contract
  /// address fails with an [Exception] naming the owner before any RPC
  /// request is made.
  ///
  /// For a contract owner the reference is resolved before the transaction is
  /// built, so an unresolvable reference fails here with an [Exception]
  /// naming the owner and the tag. One message covers both misses: no entry
  /// under the tag, or an entry that does not hold a 32-byte wasm hash.
  ///
  /// The spec of the returned client is read from the resolved code before
  /// the deployment is submitted. Code that [SorobanContractParser] rejects,
  /// including code without a spec section, throws
  /// [SorobanContractParserFailed] before any transaction is built; such code
  /// deploys through [CreateContractFromExternalRefWithConstructorHostFunction]
  /// directly.
  /// Simulation failures observed during validation throw [SorobanSimulationException]
  /// with an event snapshot and the heuristic selection described by
  /// [SimulateTransactionResponse.reportedContractError].
  ///
  /// A transaction that the network included as failed throws an [Exception]
  /// with its hash and its result XDR.
  static Future<SorobanClient> deployFromExternalRef({
    required DeployFromExternalRefRequest deployRequest,
  }) async {
    final ownerAddress = deployRequest.executableOwner;
    if (ownerAddress.type != Address.TYPE_CONTRACT) {
      // A non-contract owner is spelled as given.
      final owner =
          ownerAddress.accountId ??
          ownerAddress.muxedAccountId ??
          ownerAddress.claimableBalanceId ??
          ownerAddress.liquidityPoolId ??
          ownerAddress.muxedContractId!;
      throw Exception(
        "external reference owner $owner is not a contract: the executable "
        "owner of an external reference must be a contract",
      );
    }

    SorobanServer server;
    if (deployRequest.server != null) {
      server = deployRequest.server!;
    } else {
      server = SorobanServer(deployRequest.rpcUrl);
      server.enableLogging = deployRequest.enableSorobanServerLogging;
    }

    final tagBytes = deployRequest.tag;
    final ref = XdrContractExecutableExternalRef(
      ownerAddress.toXdr(),
      tagBytes,
    );
    final wasmHash = await server.getExternalRefWasmHash(ref);
    if (wasmHash == null) {
      // Spell the contract owner as its "C..." strkey; the field may already
      // hold that spelling.
      final id = ownerAddress.contractId!;
      final owner = StrKey.isValidContractId(id)
          ? id
          : StrKey.encodeContractIdHex(id);
      throw Exception(
        "external reference does not resolve: owner $owner holds no 32-byte "
        "wasm hash entry under tag ${TxRepHelper.escapeBytes(deployRequest.tag)}",
      );
    }

    // Load the spec from the resolved code before deploying: the code entry
    // is already settled, while reading the contract instance right after
    // deployment races the RPC's ledger-entry ingestion, so a successful
    // deployment could surface as a load failure.
    final contractInfo = await server.loadContractInfoForWasmId(
      Util.bytesToHex(wasmHash),
    );

    final sourceAddress = Address.forAccountId(
      deployRequest.sourceAccountKeyPair.accountId,
    );
    final createContractHostFunction =
        CreateContractFromExternalRefWithConstructorHostFunction(
          sourceAddress,
          deployRequest.executableOwner,
          tagBytes,
          deployRequest.constructorArgs ?? [],
          salt: deployRequest.salt,
        );

    final op = InvokeHostFuncOpBuilder(createContractHostFunction).build();
    final clientOptions = ClientOptions(
      sourceAccountKeyPair: deployRequest.sourceAccountKeyPair,
      contractId: "ignored",
      network: deployRequest.network,
      rpcUrl: deployRequest.rpcUrl,
      server: deployRequest.server,
      enableServerLogging: deployRequest.enableSorobanServerLogging,
    );
    final options = AssembledTransactionOptions(
      clientOptions: clientOptions,
      methodOptions: deployRequest.methodOptions,
      method: SorobanClient._CONSTRUCTOR_FUNC,
      arguments: deployRequest.constructorArgs,
      enableSorobanServerLogging: deployRequest.enableSorobanServerLogging,
    );
    final tx = await AssembledTransaction.buildWithOp(
      operation: op,
      options: options,
    );
    final response = await tx.signAndSend();
    _throwIfFailed(tx, response);
    final contractId = response.getCreatedContractId();
    if (contractId == null) {
      throw Exception("Could not get contract id for deployed contract");
    }
    clientOptions.contractId = StrKey.encodeContractIdHex(contractId);
    if (contractInfo != null) {
      return SorobanClient._(contractInfo.specEntries, clientOptions);
    }
    return SorobanClient.forClientOptions(options: clientOptions);
  }

  /// Installs (uploads) the given contract code to soroban.
  /// If successfully it returns the wasm hash of the installed contract as a hex string.
  /// Simulation failures observed during validation throw [SorobanSimulationException]
  /// with an event snapshot and the heuristic selection described by
  /// [SimulateTransactionResponse.reportedContractError].
  ///
  /// A transaction that the network included as failed throws an [Exception]
  /// with its hash and its result XDR.
  static Future<String> install({
    required InstallRequest installRequest,
    bool force = false,
  }) async {
    final uploadContractHostFunction = UploadContractWasmHostFunction(
      installRequest.wasmBytes,
    );
    final op = InvokeHostFuncOpBuilder(uploadContractHostFunction).build();
    final clientOptions = ClientOptions(
      sourceAccountKeyPair: installRequest.sourceAccountKeyPair,
      contractId: "ignored",
      network: installRequest.network,
      rpcUrl: installRequest.rpcUrl,
      server: installRequest.server,
      enableServerLogging: installRequest.enableSorobanServerLogging,
    );
    final options = AssembledTransactionOptions(
      clientOptions: clientOptions,
      methodOptions: MethodOptions(),
      method: "ignored",
      enableSorobanServerLogging: installRequest.enableSorobanServerLogging,
    );
    final tx = await AssembledTransaction.buildWithOp(
      operation: op,
      options: options,
    );

    if (!force && tx.isReadCall()) {
      final simulationData = tx.getSimulationData();
      final returnedValue = simulationData.returnedValue;
      if (returnedValue.bytes == null) {
        throw Exception("Could not extract wasm hash from simulation result");
      } else {
        return Util.bytesToHex(returnedValue.bytes!.sCBytes);
      }
    }

    final response = await tx.signAndSend(force: force);
    _throwIfFailed(tx, response);
    final wasmHash = response.getWasmId();
    if (wasmHash == null) {
      throw new Exception("Could not get wasm hash for installed contract");
    }
    return wasmHash;
  }

  /// Throws an [Exception] with the hash and the result XDR when [response]
  /// says that the network included the transaction of [tx] as failed.
  static void _throwIfFailed(
    AssembledTransaction tx,
    GetTransactionResponse response,
  ) {
    if (response.status == GetTransactionResponse.STATUS_FAILED) {
      final network = tx.options.clientOptions.network;
      final hash = Util.bytesToHex(tx.signed!.hash(network));
      throw Exception(
        "Transaction $hash failed with result: ${response.resultXdr}",
      );
    }
  }

  /// Invokes a contract method and returns the result.
  ///
  /// This is the primary method for contract interaction. It automatically:
  /// - Validates the method exists in the contract
  /// - Simulates the transaction
  /// - Determines if it's a read or write call
  /// - For read calls: returns simulation result immediately
  /// - For write calls: signs, submits, and waits for completion
  ///
  /// Parameters:
  /// - [name] Name of the contract method to invoke
  /// - [args] Method arguments as XdrSCVal values (optional)
  /// - [force] If true, signs and submits even for read-only calls (default: false)
  /// - [methodOptions] Custom fee, timeout, and simulation options
  ///
  /// Returns: XdrSCVal containing the method's return value
  ///
  /// Throws:
  /// - Exception If method doesn't exist, simulation fails, or transaction fails
  ///
  /// Example - Read call:
  /// ```dart
  /// // Get account balance (read-only, no signing needed)
  /// final accountArg = Address.forAccountId('GABC...').toXdrSCVal();
  /// final balance = await client.invokeMethod(
  ///   name: 'balance',
  ///   args: [accountArg],
  /// );
  ///
  /// // Extract integer value
  /// if (balance.i128 != null) {
  ///   final amount = balance.i128!.lo.int64;
  ///   print('Balance: $amount');
  /// }
  /// ```
  ///
  /// Example - Write call:
  /// ```dart
  /// // Transfer tokens (state-changing, automatically signed and submitted)
  /// final fromArg = Address.forAccountId('GABC...').toXdrSCVal();
  /// final toArg = Address.forAccountId('GDEF...').toXdrSCVal();
  /// final amountArg = XdrSCVal.forI128Parts(BigInt.zero, BigInt.from(1000));
  ///
  /// final result = await client.invokeMethod(
  ///   name: 'transfer',
  ///   args: [fromArg, toArg, amountArg],
  /// );
  ///
  /// print('Transfer successful: $result');
  /// ```
  ///
  /// Example - Custom options:
  /// ```dart
  /// final options = MethodOptions(
  ///   fee: 200,  // Higher fee for faster inclusion
  ///   timeoutInSeconds: 60,  // Stop polling after 60 seconds
  ///   restore: true,  // Auto-restore expired entries
  /// );
  ///
  /// final result = await client.invokeMethod(
  ///   name: 'complexOperation',
  ///   args: [arg1, arg2],
  ///   methodOptions: options,
  /// );
  /// ```
  ///
  /// Simulation failures observed during validation throw [SorobanSimulationException]
  /// with an event snapshot and the heuristic selection described by
  /// [SimulateTransactionResponse.reportedContractError].
  ///
  /// See also:
  /// - [buildInvokeMethodTx] for manual transaction control
  /// - [funcArgsToXdrSCValues] for convenient argument conversion
  /// - [MethodOptions] for customizing execution
  Future<XdrSCVal> invokeMethod({
    required String name,
    List<XdrSCVal>? args,
    bool force = false,
    MethodOptions? methodOptions,
  }) async {
    final tx = await buildInvokeMethodTx(
      name: name,
      args: args,
      methodOptions: methodOptions,
    );

    if (!force && tx.isReadCall()) {
      return tx.getSimulationData().returnedValue;
    }

    final response = await tx.signAndSend(force: force);
    if (response.error != null) {
      throw new Exception(
        "Invoke '$name' failed with message: ${response.error!.message} and code: ${response.error!.code}",
      );
    }
    if (response.status != GetTransactionResponse.STATUS_SUCCESS) {
      throw new Exception(
        "Invoke '$name' failed with result: ${response.resultXdr}",
      );
    }
    final result = response.getResultValue();
    if (result == null) {
      throw new Exception(
        "Could not extract return value from '$name' invocation",
      );
    }
    return result;
  }

  /// Creates an  [AssembledTransaction] for invoking the given method by [name] with the args given by [args] if any.
  /// This is usefully if you need to manipulate the transaction before signing and sending.
  Future<AssembledTransaction> buildInvokeMethodTx({
    required String name,
    List<XdrSCVal>? args,
    MethodOptions? methodOptions = null,
  }) async {
    if (!_methodNames.contains(name)) {
      throw Exception("Method '${redactSecretSeeds(name)}' does not exist");
    }
    final options = AssembledTransactionOptions(
      clientOptions: _options,
      methodOptions: methodOptions ?? MethodOptions(),
      method: name,
      arguments: args,
      enableSorobanServerLogging: _options.enableServerLogging,
      readOnly: _readOnly,
    );
    return await AssembledTransaction.build(options: options);
  }

  /// Contract id of the contract represented by this client
  String getContractId() {
    return _options.contractId;
  }

  /// Spec entries of the contract represented by this client.
  List<XdrSCSpecEntry> getSpecEntries() {
    return _specEntries;
  }

  /// Client options for interacting with soroban.
  ClientOptions getOptions() {
    return _options;
  }

  /// Method names of the represented contract.
  List<String> getMethodNames() {
    return _methodNames;
  }

  /// Gets the contract specification utility.
  /// This can be used for advanced type conversion and contract introspection.
  ContractSpec getContractSpec() {
    return _contractSpec;
  }

  /// Convenience method to convert function arguments using ContractSpec.
  /// This simplifies calling contract functions by automatically converting
  /// native Dart values to the correct XdrSCVal types based on the function specification.
  ///
  /// [functionName] The name of the contract function
  /// [args] Map of argument names to values
  ///
  /// Returns a list of XdrSCVal objects ready for contract invocation.
  /// Throws ContractSpecException if the function is not found or arguments are invalid.
  ///
  /// Example:
  /// ```dart
  /// final args = client.funcArgsToXdrSCValues('hello', {'to': 'World'});
  /// final result = await client.invokeHostFunction('hello', args);
  /// ```
  List<XdrSCVal> funcArgsToXdrSCValues(
    String functionName,
    Map<String, dynamic> args,
  ) {
    return _contractSpec.funcArgsToXdrSCValues(functionName, args);
  }

  /// Convenience method to convert a single value using ContractSpec.
  /// This is useful when you need to convert individual values to XdrSCVal
  /// based on type specifications.
  ///
  /// [val] The native Dart value to convert
  /// [ty] The target type specification
  ///
  /// Returns the converted XdrSCVal.
  /// Throws ContractSpecException for invalid types or conversion failures.
  XdrSCVal nativeToXdrSCVal(dynamic val, XdrSCSpecTypeDef ty) {
    return _contractSpec.nativeToXdrSCVal(val, ty);
  }
}

/// The main workhorse of [SorobanClient]. This class is used to wrap a
/// transaction-under-construction and provide high-level interfaces to the most
/// common workflows, while still providing access to low-level stellar-sdk
/// transaction manipulation.
///
/// Most of the time, you will not construct an [AssembledTransaction] directly,
/// but instead receive one as the return value of a [SorobanClient] method.
///
/// Let's look at examples of how to use [AssembledTransaction] for a variety of
/// use-cases:
///
/// ### 1. Simple read call
///
///  Since these only require simulation, you can get the `result` of the call
///  right after constructing your `AssembledTransaction`:
///
/// ```dart
///
///   final clientOptions = new ClientOptions(
///   sourceAccountKeyPair: sourceAccountKeyPair,
///   contractId: "C123...",
///   network: Network.TESTNET,
///   rpcUrl: "https://...");
///
///   List<XdrSCVal> args = [];
///
///   final txOptions = AssembledTransactionOptions(
///   clientOptions: clientOptions,
///   methodOptions: MethodOptions(),
///   method: "myReadMethod",
///   arguments: args);
///
///   final tx = await AssembledTransaction.build(options: txOptions);
///   final result = await tx.getSimulationData().returnedValue;
/// ```
///
///
/// While that looks pretty complicated, most of the time you will use this in
/// conjunction with [SorobanClient], which simplifies it to:
///
/// ```dart
/// final result = await client.invokeMethod(name: 'myReadMethod', args: args);
/// ```
///
/// ### 2. Simple write call
///
/// For write calls that will be simulated and then sent to the network without
/// further manipulation, only one more step is needed:
///
/// ```dart
///  final tx = await AssembledTransaction.build(options: txOptions);
///
///  final response = await tx.signAndSend();
///  if (response.status == GetTransactionResponse.STATUS_SUCCESS) {
///    final result = response.getResultValue();
///  }
/// ```
///
/// If you are using it in conjunction with [SorobanClient]:
///
/// ```dart
///  final result = await client.invokeMethod(name: "myReadMethod", args: args);
///  ```
///
/// ### 3. More fine-grained control over transaction construction
///
/// If you need more control over the transaction before simulating it, you can
/// set various [MethodOptions] when constructing your
/// [AssembledTransaction]. With a [SorobanClient], this can be passed as an
/// argument when calling `invokeMethod` or `buildInvokeMethodTx` :
///
/// ```dart
/// final methodOptions = MethodOptions(fee: 1000,
/// timeoutInSeconds: 20, simulate: false);
///
/// final tx = await client.buildInvokeMethodTx(name: "myWriteMethod",
/// args: args, methodOptions: methodOptions);
/// ```
///
/// Since we've skipped simulation, we can now edit the `raw` transaction builder and
/// then manually call `simulate`:
///
/// ```dart
///  tx.raw!.addMemo(MemoText("Hello!"));
///  await tx.simulate();
/// ```
///  If you need to inspect the simulation later, you can access it with
///  `tx.getSimulationData()`.
///
/// ### 4. Multi-auth workflows
///
/// Soroban, and Stellar in general, allows multiple parties to sign a
/// transaction.
///
/// Let's consider an Atomic Swap contract. Alice wants to give some of her Token
/// A tokens to Bob for some of his Token B tokens.
///
/// ```dart
/// final swapMethodName = "swap";
///
/// final amountA = XdrSCVal.forI128Parts(BigInt.zero, BigInt.from(1000));
/// final minBForA = XdrSCVal.forI128Parts(BigInt.zero, BigInt.from(4500));

/// final amountB = XdrSCVal.forI128Parts(BigInt.zero, BigInt.from(5000));
/// final minAForB = XdrSCVal.forI128Parts(BigInt.zero, BigInt.from(950));
///
/// List<XdrSCVal> args = [
///      Address.forAccountId(aliceId).toXdrSCVal(),
///      Address.forAccountId(bobId).toXdrSCVal(),
///      Address.forContractId(tokenAContractId).toXdrSCVal(),
///      Address.forContractId(tokenBContractId).toXdrSCVal(),
///      amountA,
///      minBForA,
///      amountB,
///      minAForB];
/// ```
///
/// Let's say Alice is also going to be the one signing the final transaction
///  envelope, meaning she is the invoker. So your app, she
///  simulates the `swap` call:
///
/// ```dart
/// final tx = await atomicSwapClient.buildInvokeMethodTx(name: swapMethodName,
/// args: args);
///  ```
/// But your app can't `signAndSend` this right away, because Bob needs to sign
///  it first. You can check this:
///
/// ```dart
///  final whoElseNeedsToSign = tx.needsNonInvokerSigningBy()
///  ```
///
/// You can verify that `whoElseNeedsToSign` is an array of length `1`,
///  containing only Bob's public key.
///
/// If you have Bob's secret key, you can sign it right away with:
///
/// ```dart
/// final bobsKeyPair = KeyPair.fromSecretSeed("S...");
/// await tx.signAuthEntries(signerKeyPair: bobsKeyPair);
/// ```
/// But if you don't have Bob's private key, and e.g. need to send it to another server for signing,
/// you can provide a callback function for signing the auth entry:
///
/// ```dart
/// final bobPublicKeyKeyPair = KeyPair.fromAccountId(bobId);
/// await tx.signAuthEntries(
///   signerKeyPair: bobPublicKeyKeyPair,
///   authorizeEntryDelegate: (entry, network) async {
///
///     // You can send it to some other server for signing by encoding it as a base64xdr string
///     final base64Entry = entry.toBase64EncodedXdrString();
///
///     // send for signing ...
///     // and on the other server you can decode it:
///     final entryToSign =
///     SorobanAuthorizationEntry.fromBase64EncodedXdr(base64Entry);
///
///     // sign it
///     entryToSign.sign(bobKeyPair, network);
///
///     // encode as a base64xdr string and send it back
///     final signedBase64Entry = entryToSign.toBase64EncodedXdrString();
///
///     // here you can now decode it and return it
///     return SorobanAuthorizationEntry.fromBase64EncodedXdr(signedBase64Entry);
/// });
///  ```
/// To see an even more complicated example, where Alice swaps with Bob but the
/// transaction is invoked by yet another party, check out in the SorobanClientTest.testAtomicSwap()
class AssembledTransaction {
  /// The TransactionBuilder as constructed in `AssembledTransaction.build`
  /// Feel free set `simulate: false` in the method options to modify
  /// this object before calling `tx.simulate()` manually. Example:
  ///
  /// ```dart
  /// final methodOptions = MethodOptions(simulate: false);
  ///
  /// final tx = await client.buildInvokeMethodTx(name: "myWriteMethod",
  /// args: args, methodOptions: methodOptions);
  ///
  /// tx.raw!.addMemo(MemoText("Hello!"));
  /// await tx.simulate();
  ///  ```
  TransactionBuilder? raw;

  /// The Transaction as it was built with `raw.build()` right before
  /// simulation. Once this is set, modifying `raw` has no effect.
  Transaction? tx;

  /// The response of the transaction simulation. This is set after the first call
  /// to `simulate`.
  SimulateTransactionResponse? simulationResponse;

  /// The result extracted from the simulation response if it was successfull.
  /// To receive this you can call `tx.getSimulationData()`.
  SimulateHostFunctionResult? _simulationResult = null;

  /// The Soroban server to use for all RPC calls. Taken from
  /// `ClientOptions.server` if provided, otherwise constructed from the
  /// `rpcUrl` in the constructor arguments.
  late SorobanServer server;

  /// The signed transaction. Null if not yet signed.
  Transaction? signed;

  /// The options for constructing and managing this AssembledTransaction.
  AssembledTransactionOptions options;

  /// Copied from [AssembledTransactionOptions.readOnly] when this transaction
  /// is created. Every read-only rule keys on this field, so replacing
  /// [options] does not change it.
  final bool _readOnly;

  /// The operation this transaction was built with. Reused when the
  /// transaction is rebuilt after an automatic footprint restore, so that
  /// transactions built via `buildWithOp` keep their original operation.
  /// Set by `buildWithOp` for every publicly constructible transaction;
  /// null only for internally built footprint-restore transactions, which
  /// simulate with `restore: false` and never enter the restore rebuild.
  InvokeHostFunctionOperation? _originalOp;

  /// Private constructor. Use `AssembledTransaction.build` or `AssembledTransaction.buildWithOp`
  /// to construct an AssembledTransaction.
  AssembledTransaction._(this.options) : _readOnly = options.readOnly {
    final providedServer = this.options.clientOptions.server;
    if (providedServer != null) {
      this.server = providedServer;
    } else {
      this.server = SorobanServer(this.options.clientOptions.rpcUrl);
      this.server.enableLogging = this.options.enableSorobanServerLogging;
    }
  }

  /// Construct a new AssembledTransaction. This is the main way to create a new
  /// AssembledTransaction; the constructor is private.
  ///
  /// It will fetch the account from the network to get the current sequence number, and it will
  /// simulate the transaction to get the expected fee. If you don't want to simulate the transaction,
  /// you can set `simulate` to `false` in the method options.
  ///
  /// If you need to create a soroban operation with a host function other than `InvokeContractHostFunction`, you
  /// can use `AssembledTransaction.buildWithOp` instead.
  ///
  /// Throws an [ArgumentError] before any request when the contractId of the
  /// client options is neither a contract (C...) address nor the 64-character
  /// hex of a contract id.
  /// Failed invocation responses are retained until [getSimulationData] or
  /// signing observes them. A failed automatic restore simulation throws
  /// [SorobanSimulationException] before this call returns.
  static Future<AssembledTransaction> build({
    required AssembledTransactionOptions options,
  }) async {
    final invokeContractHostFunction = InvokeContractHostFunction(
      options.clientOptions.contractId,
      options.method,
      arguments: options.arguments,
    );
    final builder = InvokeHostFuncOpBuilder(invokeContractHostFunction);
    return await buildWithOp(operation: builder.build(), options: options);
  }

  /// Construct a new AssembledTransaction, specifying a soroban operation with a host function other
  /// than `InvokeContractHostFunction` (the default used by `AssembledTransaction.build`).
  /// E.g. `CreateContractWithConstructorHostFunction`
  ///
  /// Throws an [ArgumentError] before any request when [operation] invokes a
  /// contract whose id is neither a contract (C...) address nor the
  /// 64-character hex of a contract id, as a host function decoded from XDR
  /// may carry.
  /// Failed invocation responses are retained until [getSimulationData] or
  /// signing observes them. A failed automatic restore simulation throws
  /// [SorobanSimulationException] before this call returns.
  static Future<AssembledTransaction> buildWithOp({
    required InvokeHostFunctionOperation operation,
    required AssembledTransactionOptions options,
  }) async {
    final HostFunction function = operation.function;
    if (function is InvokeContractHostFunction) {
      checkContractAddress(function.contractID, 'The contract to invoke');
    }
    final tx = AssembledTransaction._(options);
    tx._originalOp = operation;
    final account = await tx._getSourceAccount();
    tx.raw = TransactionBuilder(account);
    final timeBounds = TimeBounds(
      0,
      DateTime.now().millisecondsSinceEpoch ~/ 1000 +
          tx.options.methodOptions.timeoutInSeconds,
    );
    final preconditions = TransactionPreconditions();
    preconditions.timeBounds = timeBounds;
    tx.raw!.addPreconditions(preconditions);
    tx.raw!.addOperation(operation);
    tx.raw!.setMaxOperationFee(tx.options.methodOptions.fee);
    if (options.methodOptions.simulate) {
      await tx.simulate();
    }
    return tx;
  }

  /// Simulates the transaction and assembles the final transaction from the simulation result.
  /// The new fee of [tx] is its fee, less the resource fee it already holds, plus
  /// the resource fee of this simulation; after a simulation, a fee set at or
  /// above the resource fee counts as the whole fee.
  /// To access the simulation response data call `getSimulationData()` after simulation.
  /// Failed invocation responses are retained until [getSimulationData] or
  /// signing observes them. A failed automatic restore simulation throws
  /// [SorobanSimulationException] before this call returns.
  ///
  /// On a read-only transaction, a simulation that needs an automatic restore
  /// throws the refusal of [AssembledTransactionOptions.readOnly].
  Future<void> simulate({bool? restore = null}) async {
    if (tx == null) {
      if (raw == null) {
        throw Exception(
          'Transaction has not yet been assembled; call "AssembledTransaction.build" first.',
        );
      }
      tx = raw!.build();
    }

    var shouldRestore = restore ?? options.methodOptions.restore;
    _simulationResult = null;
    simulationResponse = await server.simulateTransaction(
      SimulateTransactionRequest(
        tx!,
        useUpgradedAuth: options.methodOptions.useUpgradedAuth,
      ),
    );
    if (shouldRestore && simulationResponse!.restorePreamble != null) {
      if (_readOnly) {
        throw _readOnlyRefusal();
      }
      if (options.clientOptions.sourceAccountKeyPair.privateKey == null) {
        throw new Exception(
          'Source account keypair has no private key, but needed for automatic restore.',
        );
      }
      final result = await restoreFootprint(
        restorePreamble: simulationResponse!.restorePreamble!,
      );
      if (result.status == GetTransactionResponse.STATUS_SUCCESS) {
        // Rebuild the transaction with the bumped account sequence number,
        // reusing the operation this transaction was originally built with.
        final sourceAccount = await _getSourceAccount();
        raw = TransactionBuilder(sourceAccount);
        final timeBounds = TimeBounds(
          0,
          DateTime.now().millisecondsSinceEpoch ~/ 1000 +
              options.methodOptions.timeoutInSeconds,
        );
        final preconditions = TransactionPreconditions();
        preconditions.timeBounds = timeBounds;
        raw!.addPreconditions(preconditions);
        raw!.addOperation(_originalOp!);
        raw!.setMaxOperationFee(options.methodOptions.fee);
        tx = null; // force the rebuilt `raw` to be built on re-simulation
        await simulate();
        return;
      }
      throw new Exception(
        "Automatic restore failed! You set 'restore: true' but the attempted "
        "restore did not work. Status: ${result.status} , transaction result xdr: ${result.resultXdr}",
      );
    }
    if (simulationResponse!.transactionData != null) {
      // success
      // The inclusion fee depends on the resource fee of the data replaced below.
      tx!.fee = _inclusionFee(tx!);
      tx!.sorobanTransactionData = simulationResponse!.transactionData!;
      tx!.addResourceFee(simulationResponse!.minResourceFee ?? 0);
      tx!.setSorobanAuth(simulationResponse!.sorobanAuth);
    }
  }

  /// The fee of [transaction] less the resource fee of the Soroban data it
  /// carries when the fee covers it, otherwise the whole fee.
  static int _inclusionFee(Transaction transaction) {
    final fee = transaction.fee;
    final resourceFee =
        transaction.sorobanTransactionData?.resourceFee.int64.toInt() ?? 0;
    return fee >= resourceFee ? fee - resourceFee : fee;
  }

  /// Sign the transaction with the private key of the `sourceAccountKeyPair` provided with the options previously.
  /// If you did not previously provide one that has a private key, you need to include one now.
  /// After signing, this method sends the transaction to the network and polls its status until `options.methodOptions.timeoutInSeconds` has elapsed. One last status request at the deadline can take up to three seconds.
  /// If the transaction has not completed by then, it throws an exception. Otherwise, it returns the `GetTransactionResponse`.
  /// With [force] you can force signing and sending even if it is a read call. Default false.
  /// Returns the get transaction response received after sending and waiting for the transaction to complete.
  ///
  /// A failed simulation throws as in [sign], unless the transaction is already
  /// signed.
  ///
  /// On a read-only transaction this throws the refusal of
  /// [AssembledTransactionOptions.readOnly], also with [force]; a signed
  /// transaction throws it from `send()`.
  Future<GetTransactionResponse> signAndSend({
    KeyPair? sourceAccountKeyPair = null,
    bool force = false,
  }) async {
    if (signed == null) {
      sign(sourceAccountKeyPair: sourceAccountKeyPair, force: force);
    }
    return await send();
  }

  /// Sends the transaction and waits until completed. Returns `GetTransactionResponse`.
  ///
  /// On a read-only transaction this throws the refusal of
  /// [AssembledTransactionOptions.readOnly] before any request.
  Future<GetTransactionResponse> send() async {
    if (_readOnly) {
      throw _readOnlyRefusal();
    }
    if (signed == null) {
      throw Exception(
        "The transaction has not yet been signed. Run `sign` first, or use `signAndSend` instead.",
      );
    }
    final sendTxResponse = await server.sendTransaction(signed!);
    if (sendTxResponse.isErrorResponse) {
      if (sendTxResponse.error != null) {
        throw Exception(
          "Could not send transaction. Rpc error code: ${sendTxResponse.error!.code}, message:  ${sendTxResponse.error!.message}",
        );
      }
      throw Exception("Could not send transaction.");
    }
    // A PENDING submission was accepted into the network's transaction queue
    // and a DUPLICATE one names a transaction already in that queue, so both
    // poll to the transaction's true outcome. Any other status reports a
    // submission the network did not queue, so polling its hash cannot find
    // a result.
    final status = sendTxResponse.status;
    if (status != SendTransactionResponse.STATUS_PENDING &&
        status != SendTransactionResponse.STATUS_DUPLICATE) {
      var message = "Send transaction failed with status: $status";
      if (sendTxResponse.errorResultXdr != null) {
        message +=
            ", error transaction result xdr: ${sendTxResponse.errorResultXdr}";
      }
      final diagnosticEvents = sendTxResponse.diagnosticEvents;
      if (diagnosticEvents != null && diagnosticEvents.isNotEmpty) {
        message +=
            ", diagnostic events: ${diagnosticEvents.map((event) => event.toBase64EncodedXdrString()).join(", ")}";
      }
      throw Exception(message);
    }
    final hash = sendTxResponse.hash;
    if (hash == null) {
      throw Exception(
        "Send transaction response contains no transaction hash.",
      );
    }
    return await _pollStatus(hash);
  }

  Future<GetTransactionResponse> _pollStatus(String transactionId) async {
    final timeout = Duration(seconds: options.methodOptions.timeoutInSeconds);
    const waitTime = Duration(
      seconds: NetworkConstants.TRANSACTION_POLL_WAIT_SECONDS,
    );
    final clock = Stopwatch()..start();
    Object? lastError;

    while (true) {
      var remaining = timeout - clock.elapsed;
      // Timers have millisecond resolution and can fire up to a millisecond
      // before the stopwatch deadline, so the sleep clamped to the deadline
      // is the last.
      var lastRequest = remaining <= waitTime;
      if (remaining > Duration.zero) {
        await Future<void>.delayed(lastRequest ? remaining : waitTime);
      }
      remaining = timeout - clock.elapsed;
      lastRequest = lastRequest || remaining <= Duration.zero;
      try {
        final statusResponse = await server
            .getTransaction(transactionId)
            .timeout(lastRequest ? waitTime : remaining);
        if (statusResponse.isErrorResponse) {
          lastError =
              'RPC error code: ${statusResponse.error!.code}, '
              'message: ${statusResponse.error!.message}';
        } else if (statusResponse.status! !=
            GetTransactionResponse.STATUS_NOT_FOUND) {
          return statusResponse;
        }
      } catch (error) {
        lastError = error;
      }
      if (lastRequest) break;
    }
    throw Exception(
      "Interrupted after waiting ${options.methodOptions.timeoutInSeconds} seconds (options.methodOptions.timeoutInSeconds) for the transaction $transactionId to complete."
      "${lastError == null ? '' : ' Last status request error: $lastError'}",
    );
  }

  /// Sign the transaction with the private key of the `sourceAccountKeyPair` provided with the options previously.
  /// If you did not previously provide one that has a private key, you need to include one now.
  /// With [force] you can force signing and sending even if it is a read call. Default false.
  ///
  /// A failed simulation throws the [SorobanSimulationException] of
  /// [getSimulationData]. With [force] it throws only when [tx] holds no Soroban
  /// data, which an earlier simulation may have set.
  ///
  /// On a read-only transaction this throws the refusal of
  /// [AssembledTransactionOptions.readOnly].
  void sign({KeyPair? sourceAccountKeyPair = null, bool force = false}) {
    if (tx == null) {
      throw Exception("Transaction has not yet been simulated");
    }

    if (!force && isReadCall()) {
      throw Exception(
        "This is a read call. It requires no signature or sending. " +
            "Use `force: true` to sign and send anyway.",
      );
    }
    if (_readOnly) {
      throw _readOnlyRefusal();
    }
    final signerKp =
        sourceAccountKeyPair ?? options.clientOptions.sourceAccountKeyPair;
    if (signerKp.privateKey == null) {
      throw Exception(
        'Source account keypair has no private key, but needed for signing.',
      );
    }
    // With the data of an earlier simulation the network can still accept the
    // transaction.
    if (tx!.sorobanTransactionData == null && _simulationFailed) {
      // Throws the exception of the failed simulation.
      getSimulationData();
    }

    // Every unsigned account that needsNonInvokerSigningBy() reports blocks,
    // at the top level of an entry and in its delegate nodes. The contracts
    // it reports do not block, because a contract address authenticates
    // through its own __check_auth.
    final neededAccountSigners = _neededSignersForSend();
    if (neededAccountSigners.isNotEmpty) {
      throw new Exception(
        "Transaction requires signatures from multiple signers. " +
            "See `needsNonInvokerSigningBy` for details.",
      );
    }

    // clone tx
    final envelopeXdr = tx!.toEnvelopeXdrBase64();
    final clonedTxAbstract = AbstractTransaction.fromEnvelopeXdrString(
      envelopeXdr,
    );
    if (clonedTxAbstract is Transaction) {
      clonedTxAbstract.sign(signerKp, options.clientOptions.network);
      signed = clonedTxAbstract;
    } else {
      throw new Exception("Could not clone transaction for signing.");
    }
  }

  /// Get a list of addresses, other than the invoker of the simulation, that
  /// still need to provide signatures for auth entries in this transaction.
  ///
  /// Soroban allows multiple parties to authorize different parts of a
  /// transaction. Someone needs to sign the final transaction envelope; this
  /// person/account is called the _invoker_, or _source_. Other accounts or
  /// delegates might need to sign individual auth entries.
  ///
  /// This function returns the address of every node that carries no
  /// signature, assuming that the same invoker/source account signs the final
  /// transaction envelope. A node carries no signature when its value is void
  /// or an empty vector (see [SorobanAuthorizationEntry.carriesSignature]).
  /// For ADDRESS and ADDRESS_V2 entries the top-level credential address is
  /// reported when it carries no signature. For ADDRESS_WITH_DELEGATES
  /// entries the top-level address is reported when it carries no signature,
  /// and so is every unsigned delegate node at any depth.
  ///
  /// The list names an account by its `G...` strkey at both levels and a
  /// contract in a delegate node by its `C...` strkey. It names a contract at
  /// the top level in the form its [Address.contractId] carries, which is 64
  /// hex characters for an entry decoded from XDR.
  ///
  /// The list holds accounts and contracts. [sign] stops on every account in
  /// it and on none of the contracts: an account authenticates with its own
  /// signatures, while a contract address authenticates through its
  /// `__check_auth`, which may accept a void or empty signature when only its
  /// delegated signers sign (CAP-71).
  ///
  /// With [includeAlreadySigned] set to true, addresses that already have
  /// signatures are included in the returned list.
  List<String> needsNonInvokerSigningBy({bool includeAlreadySigned = false}) {
    if (tx == null) {
      throw Exception("Transaction has not yet been simulated");
    }
    final ops = tx!.operations;
    if (ops.isEmpty) {
      throw Exception("Unexpected Transaction type; no operations found.");
    }
    final needed = List<String>.empty(growable: true);
    final invokeHostFuncOp = ops.first;
    if (invokeHostFuncOp is InvokeHostFunctionOperation) {
      final authEntries = invokeHostFuncOp.auth;
      for (SorobanAuthorizationEntry entry in authEntries) {
        final arm = entry.credentials.arm;

        if (arm ==
            XdrSorobanCredentialsType.SOROBAN_CREDENTIALS_SOURCE_ACCOUNT) {
          // Source-account entries: no explicit signing needed.
          continue;
        }

        if (arm != XdrSorobanCredentialsType.SOROBAN_CREDENTIALS_ADDRESS &&
            arm != XdrSorobanCredentialsType.SOROBAN_CREDENTIALS_ADDRESS_V2 &&
            arm !=
                XdrSorobanCredentialsType
                    .SOROBAN_CREDENTIALS_ADDRESS_WITH_DELEGATES) {
          throw Exception('Unknown credential arm in auth entry: $arm');
        }

        final inner = entry.credentials.innerAddressCredentials;
        if (inner == null) {
          // Should not happen for any of the three address arms.
          throw Exception('Address credentials missing for arm $arm');
        }

        // Report the top-level address when it carries no signature (or when
        // includeAlreadySigned is true).
        final topUnsigned = !SorobanAuthorizationEntry.carriesSignature(
          inner.signature,
        );
        if (includeAlreadySigned || topUnsigned) {
          final signer = inner.address.accountId ?? inner.address.contractId;
          if (signer != null) {
            needed.add(signer);
          }
        }

        // For WITH_DELEGATES, also walk every delegate node at any depth.
        if (arm ==
            XdrSorobanCredentialsType
                .SOROBAN_CREDENTIALS_ADDRESS_WITH_DELEGATES) {
          final withDelegates =
              entry.credentials.addressWithDelegatesCredentials!;
          _collectUnsignedDelegates(
            withDelegates.delegates,
            needed,
            includeAlreadySigned,
            0,
          );
        }
      }
    }
    return needed;
  }

  /// Depth-first walk of a delegate list, appending unsigned addresses to [out].
  ///
  /// With [accountsOnly] the walk appends account nodes only; it still
  /// descends into the nested delegates of every node.
  ///
  /// [depth] guards against pathological nesting; uses the same limit as
  /// [SorobanAuthorizationEntry._maxDelegateTraversalDepth].
  static void _collectUnsignedDelegates(
    List<SorobanDelegateSignature> delegates,
    List<String> out,
    bool includeAlreadySigned,
    int depth, {
    bool accountsOnly = false,
  }) {
    if (depth > 128) {
      throw Exception('Delegate tree traversal depth limit (128) exceeded');
    }
    for (final node in delegates) {
      final isSigned = SorobanAuthorizationEntry.carriesSignature(
        node.signature,
      );
      final isListed =
          !accountsOnly ||
          node.address.discriminant == XdrSCAddressType.SC_ADDRESS_TYPE_ACCOUNT;
      if ((includeAlreadySigned || !isSigned) && isListed) {
        final nodeAddr = _xdrAddressToStrKey(node.address);
        if (nodeAddr.isNotEmpty) {
          out.add(nodeAddr);
        }
      }
      _collectUnsignedDelegates(
        node.nestedDelegates,
        out,
        includeAlreadySigned,
        depth + 1,
        accountsOnly: accountsOnly,
      );
    }
  }

  /// Returns the strkey for an [XdrSCAddress].
  ///
  /// Returns an empty string for address types that are not valid Soroban
  /// auth targets (muxed, claimable balance, liquidity pool).
  static String _xdrAddressToStrKey(XdrSCAddress addr) {
    if (addr.discriminant == XdrSCAddressType.SC_ADDRESS_TYPE_ACCOUNT &&
        addr.accountId != null) {
      return KeyPair.fromXdrPublicKey(addr.accountId!.accountID).accountId;
    } else if (addr.discriminant == XdrSCAddressType.SC_ADDRESS_TYPE_CONTRACT &&
        addr.contractId != null) {
      return StrKey.encodeContractId(addr.contractId!.hash);
    }
    return '';
  }

  /// Returns the accounts whose signatures the auth entries in [tx] still
  /// lack. An empty list means the transaction is ready to submit.
  ///
  /// The list holds every account (`G...`) that [needsNonInvokerSigningBy]
  /// reports: the top-level address of an ADDRESS, ADDRESS_V2 or
  /// ADDRESS_WITH_DELEGATES entry when it carries no signature, whatever the
  /// delegate nodes of the entry carry, and every unsigned account delegate
  /// node at any depth. The host authenticates an account with its own
  /// signatures. Contract addresses that [needsNonInvokerSigningBy] reports
  /// are left out here, so they never block a send: a contract authenticates
  /// through its `__check_auth`, which may accept a void or empty signature
  /// when only its delegated signers sign (CAP-71).
  List<String> _neededSignersForSend() {
    if (tx == null) {
      return [];
    }
    final ops = tx!.operations;
    if (ops.isEmpty) {
      return [];
    }
    final needed = <String>[];
    final invokeHostFuncOp = ops.first;
    if (invokeHostFuncOp is! InvokeHostFunctionOperation) {
      return needed;
    }
    for (final entry in invokeHostFuncOp.auth) {
      final arm = entry.credentials.arm;
      if (arm == XdrSorobanCredentialsType.SOROBAN_CREDENTIALS_SOURCE_ACCOUNT) {
        continue;
      }

      final inner = entry.credentials.innerAddressCredentials;
      if (inner == null) continue;
      if (inner.address.type == Address.TYPE_ACCOUNT &&
          !SorobanAuthorizationEntry.carriesSignature(inner.signature)) {
        needed.add(inner.address.accountId!);
      }
      if (arm ==
          XdrSorobanCredentialsType
              .SOROBAN_CREDENTIALS_ADDRESS_WITH_DELEGATES) {
        _collectUnsignedDelegates(
          entry.credentials.addressWithDelegatesCredentials!.delegates,
          needed,
          false,
          0,
          accountsOnly: true,
        );
      }
    }
    return needed;
  }

  /// Whether this transaction is a read call. This is determined by the
  /// simulation result and the transaction data. If the transaction is a read
  /// call, it will not need to be signed and sent to the network. If this
  /// returns `false`, then you need to call `signAndSend` on this transaction.
  ///
  /// A transaction is considered a read call when:
  /// - No authorization entries are required (authsCount == 0)
  /// - No ledger entries will be modified (writeLength == 0)
  ///
  /// Read calls can be executed via simulation without blockchain submission,
  /// while write calls require signing and on-chain execution.
  bool isReadCall() {
    final res = getSimulationData();
    final authsCount = res.auth?.length ?? 0;
    final writeLength =
        res.transactionData.resources.footprint.readWrite.length;
    return authsCount == 0 && writeLength == 0;
  }

  /// Signs authorization entries for multi-party transactions.
  ///
  /// Soroban allows multiple parties to authorize different parts of a
  /// transaction. When a transaction requires authorization from accounts or
  /// contracts other than the source/invoker, those parties must sign their
  /// authorization entries before the transaction is submitted.
  ///
  /// All three address credential arms are handled:
  /// - ADDRESS and ADDRESS_V2: matches on the top-level credential address.
  /// - ADDRESS_WITH_DELEGATES: matches on the top-level address AND on every
  ///   delegate node at any depth (depth-first). When the signer address
  ///   matches a delegate node, the signature is routed into that delegate
  ///   node via [SorobanAuthorizationEntry.sign] with `forAddress`. A
  ///   delegate signer never silently matches no entry: if
  ///   [signerKeyPair.accountId] appears in [needsNonInvokerSigningBy] but no
  ///   entry matches during the signing walk, an exception is thrown.
  ///
  /// SOURCE_ACCOUNT entries are skipped. Unknown/unrecognized arms fail fast.
  ///
  /// The credential arm is preserved after signing; V2 entries stay V2.
  ///
  /// Every signature on an entry commits to the entry's single
  /// `signatureExpirationLedger`. When any node of a matching entry already
  /// carries a signature (a value other than void or an empty vector, see
  /// [SorobanAuthorizationEntry.carriesSignature]), the stored expiration is
  /// kept; this includes the signer's own nodes, because new
  /// signatures are appended to the ones a node holds. Otherwise the
  /// expiration is set to [validUntilLedgerSeq] or its default before
  /// signing. Matching entries are signed on copies; the transaction's auth
  /// entries are replaced only after every matching entry has been signed.
  ///
  /// Use [needsNonInvokerSigningBy] to determine which addresses need to sign.
  ///
  /// Parameters:
  /// - [signerKeyPair] KeyPair of the signer (must include private key unless
  ///   [authorizeEntryDelegate] is provided)
  /// - [authorizeEntryDelegate] Optional custom signing function (e.g. for
  ///   remote or HSM signing). When provided, the checks that the signer has
  ///   an unsigned node in [needsNonInvokerSigningBy] and that [signerKeyPair]
  ///   holds a private key are skipped; the expiration check still applies.
  ///   The function receives a copy of each matching entry with its
  ///   expiration set, and the entry it returns replaces the original.
  /// - [validUntilLedgerSeq] Signature expiration ledger for entries that
  ///   carry no signature yet. Defaults to the latest ledger sequence plus
  ///   [NetworkConstants.DEFAULT_LEDGER_EXPIRATION_OFFSET]; the latest ledger
  ///   is fetched at most once per call, and only when an entry needs the
  ///   default.
  ///
  /// Throws:
  /// - Exception If no entries need signing, keypair lacks a private key, or
  ///   the signer address is not found in any entry.
  /// - ArgumentError If [validUntilLedgerSeq] differs from the stored
  ///   expiration of a matching entry that already carries a signature.
  ///   The transaction keeps its auth entries.
  ///
  /// Example - Local signing:
  /// ```dart
  /// final tx = await client.buildInvokeMethodTx(name: 'swap', args: swapArgs);
  ///
  /// // Check who needs to sign
  /// final needsSigning = tx.needsNonInvokerSigningBy();
  /// print('Needs signing by: $needsSigning');
  ///
  /// // Bob signs his auth entry
  /// await tx.signAuthEntries(signerKeyPair: bobKeyPair);
  ///
  /// // Alice (invoker) signs and submits
  /// await tx.signAndSend();
  /// ```
  ///
  /// Example - Remote signing:
  /// ```dart
  /// await tx.signAuthEntries(
  ///   signerKeyPair: KeyPair.fromAccountId(bobAccountId),
  ///   authorizeEntryDelegate: (entry, network) async {
  ///     final base64Entry = entry.toBase64EncodedXdrString();
  ///     final signedBase64 = await sendToSigningServer(base64Entry);
  ///     return SorobanAuthorizationEntry.fromBase64EncodedXdr(signedBase64);
  ///   },
  /// );
  /// ```
  ///
  /// See also:
  /// - [needsNonInvokerSigningBy] to check which addresses need to sign
  /// - [SorobanAuthorizationEntry] for authorization entry details
  Future<void> signAuthEntries({
    required KeyPair signerKeyPair,
    Future<SorobanAuthorizationEntry> Function(
      SorobanAuthorizationEntry entry,
      Network network,
    )?
    authorizeEntryDelegate,
    int? validUntilLedgerSeq,
  }) async {
    final signerAddress = signerKeyPair.accountId;
    if (authorizeEntryDelegate == null) {
      final neededSigning = needsNonInvokerSigningBy();
      if (neededSigning.isEmpty) {
        throw Exception(
          "No unsigned non-invoker auth entries; maybe you already signed?",
        );
      }
      if (!neededSigning.contains(signerAddress)) {
        throw Exception("No auth entries for public key $signerAddress");
      }
      if (signerKeyPair.privateKey == null) {
        throw Exception(
          "You must provide a signer keypair containing the private key.",
        );
      }
    }
    if (tx == null) {
      throw Exception("Transaction has not yet been simulated");
    }
    final ops = tx!.operations;
    if (ops.isEmpty) {
      throw Exception("Unexpected Transaction type; no operations found.");
    }
    final invokeHostFuncOp = ops.first;
    if (invokeHostFuncOp is! InvokeHostFunctionOperation) {
      throw Exception(
        "Unexpected Transaction type; no invoke host function operations found.",
      );
    }

    final authEntries = List<SorobanAuthorizationEntry>.of(
      invokeHostFuncOp.auth,
    );
    int? defaultExpirationLedger;
    for (var i = 0; i < authEntries.length; i++) {
      // Sign a copy so that a failure leaves the transaction's entries intact.
      final entry = SorobanAuthorizationEntry.fromBase64EncodedXdr(
        authEntries[i].toBase64EncodedXdrString(),
      );
      final arm = entry.credentials.arm;

      if (arm == XdrSorobanCredentialsType.SOROBAN_CREDENTIALS_SOURCE_ACCOUNT) {
        // Source-account entries need no explicit signing.
        continue;
      }

      if (arm != XdrSorobanCredentialsType.SOROBAN_CREDENTIALS_ADDRESS &&
          arm != XdrSorobanCredentialsType.SOROBAN_CREDENTIALS_ADDRESS_V2 &&
          arm !=
              XdrSorobanCredentialsType
                  .SOROBAN_CREDENTIALS_ADDRESS_WITH_DELEGATES) {
        throw Exception('Unknown credential arm in auth entry: $arm');
      }

      final inner = entry.credentials.innerAddressCredentials;
      if (inner == null) {
        // Should not happen for any of the three address arms.
        throw Exception('Address credentials missing for arm $arm');
      }

      final topLevelStrKey =
          inner.address.accountId ?? inner.address.contractId ?? '';

      // Determine whether the signer matches the top-level address or any
      // delegate node (for WITH_DELEGATES entries). Only entries the signer is
      // responsible for are touched; entries for other parties are left intact,
      // so a signature already applied by another signer is never disturbed.
      final bool matchesTopLevel = topLevelStrKey == signerAddress;

      bool matchesDelegate = false;
      bool delegateSigned = false;
      if (arm ==
          XdrSorobanCredentialsType
              .SOROBAN_CREDENTIALS_ADDRESS_WITH_DELEGATES) {
        final withDelegates =
            entry.credentials.addressWithDelegatesCredentials!;
        matchesDelegate = _delegateListContains(
          withDelegates.delegates,
          signerAddress,
          0,
        );
        delegateSigned = _delegateListHasSignature(withDelegates.delegates);
      }

      if (!matchesTopLevel && !matchesDelegate) {
        // This entry does not involve the signer; skip.
        continue;
      }

      // Every signature on the entry commits to its stored expiration, so it
      // changes only while no node carries a signature.
      final storedExpiration = inner.signatureExpirationLedger;
      if (delegateSigned ||
          SorobanAuthorizationEntry.carriesSignature(inner.signature)) {
        if (validUntilLedgerSeq != null &&
            validUntilLedgerSeq != storedExpiration) {
          throw ArgumentError.value(
            validUntilLedgerSeq,
            'validUntilLedgerSeq',
            'Auth entry $i already carries a signature committed to '
                'signatureExpirationLedger $storedExpiration',
          );
        }
      } else {
        inner.signatureExpirationLedger =
            validUntilLedgerSeq ??
            (defaultExpirationLedger ??= await _defaultExpirationLedger());
      }

      if (authorizeEntryDelegate != null) {
        // Hand the matching entry off to the external signer.
        final authorized = await authorizeEntryDelegate(
          entry,
          options.clientOptions.network,
        );
        authEntries[i] = authorized;
        continue;
      }

      if (matchesTopLevel && !matchesDelegate) {
        // Sign the top-level credentials.
        entry.sign(signerKeyPair, options.clientOptions.network);
      } else {
        // Signer matches a delegate node (and possibly also the top-level
        // address). forAddress routing signs the top-level credential when the
        // address matches and every matching delegate node in one pass, so a
        // preceding plain sign() would write a duplicate top-level signature the
        // host rejects.
        entry.sign(
          signerKeyPair,
          options.clientOptions.network,
          forAddress: signerAddress,
        );
      }
      authEntries[i] = entry;
    }
    tx!.setSorobanAuth(authEntries);
  }

  /// Returns the latest ledger sequence plus
  /// [NetworkConstants.DEFAULT_LEDGER_EXPIRATION_OFFSET].
  Future<int> _defaultExpirationLedger() async {
    final getLatestLedgerResponse = await server.getLatestLedger();
    if (getLatestLedgerResponse.sequence == null) {
      throw Exception("Could not fetch latest ledger sequence from server");
    }
    return getLatestLedgerResponse.sequence! +
        NetworkConstants.DEFAULT_LEDGER_EXPIRATION_OFFSET;
  }

  /// Returns true when a node in [delegates] or their nested delegates
  /// (depth-first) carries a signature, a value other than void or an empty
  /// vector. The recursion is bounded: [signAuthEntries] walks XDR-decoded
  /// copies, and [XdrDataInputStream] caps delegate nesting at
  /// [XdrDataInputStream.maxRecursiveDecodeDepth] levels.
  static bool _delegateListHasSignature(
    List<SorobanDelegateSignature> delegates,
  ) {
    for (final node in delegates) {
      if (SorobanAuthorizationEntry.carriesSignature(node.signature) ||
          _delegateListHasSignature(node.nestedDelegates)) {
        return true;
      }
    }
    return false;
  }

  /// Returns true when [targetStrKey] appears as the address of any delegate
  /// node in [delegates] or their nested delegates (depth-first).
  static bool _delegateListContains(
    List<SorobanDelegateSignature> delegates,
    String targetStrKey,
    int depth,
  ) {
    if (depth > 128) {
      throw Exception('Delegate tree traversal depth limit (128) exceeded');
    }
    for (final node in delegates) {
      final nodeStr = _xdrAddressToStrKey(node.address);
      if (nodeStr == targetStrKey) return true;
      if (_delegateListContains(
        node.nestedDelegates,
        targetStrKey,
        depth + 1,
      )) {
        return true;
      }
    }
    return false;
  }

  /// Restores the footprint (resource ledger entries that can be read or written)
  /// of an expired transaction.
  ///
  /// The method will:
  /// 1. Build a new transaction aimed at restoring the necessary resources.
  /// 2. Sign this new transaction if a sourceAccountKeyPair with private key is provided.
  /// 3. Send the signed transaction to the network.
  /// 4. Await and return the response from the network.
  ///
  /// The transaction offers the fee of the method options plus the resource fee
  /// of its own simulation.
  ///
  /// Preconditions:
  /// - A `sourceAccountKeyPair` with private key must be provided during the Client initialization.
  /// - On a read-only transaction this throws the refusal of
  ///   [AssembledTransactionOptions.readOnly] before any request.
  ///
  Future<GetTransactionResponse> restoreFootprint({
    required RestorePreamble restorePreamble,
  }) async {
    if (_readOnly) {
      throw _readOnlyRefusal();
    }
    final restoreTx = await _buildFootprintRestoreTransaction(
      options,
      restorePreamble.transactionData,
    );
    return await restoreTx.signAndSend();
  }

  /// Simulation data collected from the transaction simulation.
  ///
  /// Throws [SorobanSimulationException] for a failed simulation or missing
  /// transaction data. Its event snapshot and heuristic reported code retain
  /// diagnostic information; see [SimulateTransactionResponse.reportedContractError].
  SimulateHostFunctionResult getSimulationData() {
    if (_simulationResult != null) {
      return _simulationResult!;
    }
    if (simulationResponse == null) {
      throw Exception("Transaction has not yet been simulated");
    }
    if (_simulationFailed || simulationResponse!.transactionData == null) {
      final response = simulationResponse!;
      final resultError = response.resultError;
      final rpcError = response.error;
      final reason =
          resultError ??
          (rpcError == null
              ? 'null'
              : 'JSON-RPC error ${rpcError.code}: ${rpcError.message}');
      throw SorobanSimulationException(
        'Transaction simulation failed: $reason',
        diagnosticEventsXdr: resultError == null
            ? const <String>[]
            : response.events ?? const <String>[],
        reportedContractError: response.reportedContractError(),
        rpcError: rpcError,
      );
    }

    if (simulationResponse!.restorePreamble != null) {
      throw Exception(
        "You need to restore some contract state before you can invoke this method.\n" +
            "You can set `restore` to true in the options in order to " +
            "automatically restore the contract state when needed.",
      );
    }

    var resultValue = XdrSCVal.forVoid();
    if (simulationResponse!.results != null) {
      if (simulationResponse!.results!.isNotEmpty) {
        final xdr = simulationResponse!.results![0].xdr;
        resultValue = XdrSCVal.fromBase64EncodedXdrString(xdr);
      }
    }
    _simulationResult = SimulateHostFunctionResult(
      simulationResponse!.sorobanAuth,
      simulationResponse!.transactionData!,
      resultValue,
    );
    return _simulationResult!;
  }

  /// Whether the last simulation ended with an RPC error, with an error of the
  /// contract, or with neither transaction data nor a restore preamble.
  bool get _simulationFailed {
    final response = simulationResponse;
    return response != null &&
        (response.error != null ||
            response.resultError != null ||
            (response.transactionData == null &&
                response.restorePreamble == null));
  }

  static Future<AssembledTransaction> _buildFootprintRestoreTransaction(
    AssembledTransactionOptions options,
    XdrSorobanTransactionData transactionData,
  ) async {
    final restoreTx = AssembledTransaction._(options);
    final restoreOp = (RestoreFootprintOperationBuilder()).build();
    final sourceAccount = await restoreTx._getSourceAccount();
    final timeBounds = TimeBounds(
      0,
      DateTime.now().millisecondsSinceEpoch ~/ 1000 +
          restoreTx.options.methodOptions.timeoutInSeconds,
    );
    final preconditions = TransactionPreconditions();
    preconditions.timeBounds = timeBounds;
    restoreTx.raw = TransactionBuilder(sourceAccount)
        .addOperation(restoreOp)
        .setMaxOperationFee(options.methodOptions.fee)
        .addPreconditions(preconditions);
    restoreTx.tx = restoreTx.raw!.build();
    // The fee holds no resource fee yet, so the data carries none either.
    restoreTx.tx!.sorobanTransactionData = XdrSorobanTransactionData(
      transactionData.ext,
      transactionData.resources,
      XdrInt64(BigInt.zero),
    );
    await restoreTx.simulate(restore: false);
    return restoreTx;
  }

  /// The refusal of the write-side rules of
  /// [AssembledTransactionOptions.readOnly], naming the source account and the
  /// read-only client.
  Exception _readOnlyRefusal() {
    return Exception(
      "This transaction was built by a read-only client for source account "
      "${options.clientOptions.sourceAccountKeyPair.accountId}"
      ", which has no keypair to sign with; build it from a client opened "
      "with the submitting account's keypair",
    );
  }

  /// Returns the source account of this transaction; a read-only transaction
  /// takes its zero placeholder, see [AssembledTransactionOptions.readOnly].
  Future<Account> _getSourceAccount() async {
    if (_readOnly) {
      return Account(
        options.clientOptions.sourceAccountKeyPair.accountId,
        BigInt.zero,
      );
    }
    var account = await server.getAccount(
      options.clientOptions.sourceAccountKeyPair.accountId,
    );
    if (account == null) {
      throw Exception(
        "Account: ${options.clientOptions.sourceAccountKeyPair.accountId} not found.",
      );
    }
    return account;
  }
}

/// Configuration options for SorobanClient initialization.
///
/// ClientOptions defines all parameters needed to create and configure a SorobanClient
/// instance for interacting with deployed smart contracts. These options specify the
/// contract to interact with, the network configuration, and authentication details.
///
/// Key considerations:
///
/// Private Key Requirements:
/// - For read-only operations: Only public key is required in sourceAccountKeyPair
/// - For write operations: Private key (secret seed) must be provided for signing
/// - For automatic restore: Private key must be provided if restore flag is enabled
///
/// Network Configuration:
/// - Use Network.TESTNET for Soroban testnet
/// - Use Network.PUBLIC for Soroban mainnet (when available)
/// - Custom networks can be configured via Network constructor
///
/// RPC Endpoint:
/// - Must point to a valid Soroban RPC server
/// - Testnet default: 'https://soroban-testnet.stellar.org:443'
/// - For local development: 'http://localhost:8000/soroban/rpc'
///
/// Fields:
/// - [sourceAccountKeyPair] Keypair for transaction source account
/// - [contractId] Contract address to interact with (C... format)
/// - [network] Stellar network where contract is deployed
/// - [rpcUrl] Soroban RPC server endpoint URL
/// - [enableServerLogging] Enable debug logging for RPC calls
///
/// Example - Read-only client (public key only):
/// ```dart
/// final options = ClientOptions(
///   sourceAccountKeyPair: KeyPair.fromAccountId('GABC...'),
///   contractId: 'CABC...',
///   network: Network.TESTNET,
///   rpcUrl: 'https://soroban-testnet.stellar.org:443',
/// );
///
/// final client = await SorobanClient.forClientOptions(options: options);
/// final balance = await client.invokeMethod(name: 'balance', args: [accountArg]);
/// ```
///
/// Example - Write operations client (private key required):
/// ```dart
/// final options = ClientOptions(
///   sourceAccountKeyPair: KeyPair.fromSecretSeed('S...'),
///   contractId: 'CABC...',
///   network: Network.TESTNET,
///   rpcUrl: 'https://soroban-testnet.stellar.org:443',
///   enableServerLogging: true,  // For debugging
/// );
///
/// final client = await SorobanClient.forClientOptions(options: options);
/// await client.invokeMethod(
///   name: 'transfer',
///   args: [fromArg, toArg, amountArg],
/// );
/// ```
///
/// Example - Using custom network:
/// ```dart
/// final customNetwork = Network('Custom Network', 'custom passphrase');
///
/// final options = ClientOptions(
///   sourceAccountKeyPair: myKeyPair,
///   contractId: contractAddress,
///   network: customNetwork,
///   rpcUrl: 'https://my-custom-rpc.example.com',
/// );
/// ```
///
/// See also:
/// - [SorobanClient.forClientOptions] for creating clients
/// - [MethodOptions] for per-method configuration
/// - [Network] for network configuration details
class ClientOptions {
  /// Keypair of the Stellar account that will send transactions.
  ///
  /// Requirements:
  /// - Read operations: Public key only (KeyPair.fromAccountId)
  /// - Write operations: Must include private key (KeyPair.fromSecretSeed)
  /// - Restore operations: Must include private key if restore flag is enabled
  KeyPair sourceAccountKeyPair;

  /// The address of the contract the client will interact with.
  ///
  /// Must be a valid Stellar contract address starting with 'C'.
  /// Can be obtained from contract deployment or looked up on-chain.
  String contractId;

  /// The Stellar network where the contract is deployed.
  ///
  /// Common values:
  /// - Network.TESTNET - Soroban testnet
  /// - Network.PUBLIC - Soroban mainnet
  /// - Custom Network instance for private networks
  Network network;

  /// The URL of the Soroban RPC server to use for contract interaction.
  ///
  /// Must be a complete URL including protocol and port.
  /// Examples:
  /// - Testnet: 'https://soroban-testnet.stellar.org:443'
  /// - Local: 'http://localhost:8000/soroban/rpc'
  String rpcUrl;

  /// Enable logging of RPC server responses.
  ///
  /// When true, a server constructed from [rpcUrl] reports each RPC response
  /// through `dart:developer` `log`. To receive the messages in a sink of
  /// your own, pass a [server] whose [SorobanServer.logger] is set; a
  /// provided server keeps its own logging setting. Useful for debugging
  /// contract interactions. Default: false.
  bool enableServerLogging = false;

  /// Optional: A preconfigured [SorobanServer] to use for all RPC calls
  /// instead of constructing one from [rpcUrl].
  ///
  /// Provide this to reuse a single RPC connection across operations
  /// (e.g. to guarantee that all calls hit the same backend node of a
  /// load-balanced RPC endpoint) or to supply a server with a custom
  /// HTTP client configuration.
  ///
  /// When provided, the server is used as configured; [enableServerLogging]
  /// does not modify its logging setting.
  SorobanServer? server;

  /// Creates ClientOptions for SorobanClient initialization.
  ///
  /// Parameters:
  /// - [sourceAccountKeyPair]: Account keypair for sending transactions
  /// - [contractId]: Contract address to interact with
  /// - [network]: Network where contract is deployed
  /// - [rpcUrl]: Soroban RPC server URL
  /// - [enableServerLogging]: Enable debug logging (default: false)
  /// - [server]: Preconfigured SorobanServer to use instead of constructing one from [rpcUrl]
  ClientOptions({
    required this.sourceAccountKeyPair,
    required this.contractId,
    required this.network,
    required this.rpcUrl,
    this.enableServerLogging = false,
    this.server,
  });
}

/// Options for fine-tuning contract method invocation behavior.
///
/// These options control transaction parameters and simulation behavior
/// when invoking contract methods through SorobanClient.
class MethodOptions {
  /// The fee to pay for the transaction in stroops (1 stroop = 0.0000001 XLM).
  /// Default: 100 stroops (NetworkConstants.DEFAULT_SOROBAN_BASE_FEE).
  int fee;

  /// Transaction timeout in seconds from current time.
  /// Default: 300 seconds (5 minutes, NetworkConstants.DEFAULT_TIMEOUT_SECONDS).
  int timeoutInSeconds;

  /// Whether to automatically simulate the transaction when constructing the AssembledTransaction.
  /// Default: true.
  bool simulate = true;

  /// If true, will automatically attempt to restore the transaction if there
  /// are archived entries that need renewal.
  /// Default: false.
  bool restore = false;

  /// Selects the credential arm the simulation requests: true (the default)
  /// asks the RPC server for ADDRESS_V2 credential entries (protocol 27+),
  /// false for legacy ADDRESS entries. The flag is forwarded to
  /// [SimulateTransactionRequest] and always sent in the request.
  ///
  /// RPCs that do not support the flag silently ignore it and return legacy
  /// ADDRESS entries; support is detected by inspecting the credential arm of
  /// the returned entries, not by an error code.
  ///
  /// Set this to false on a network below protocol 27, where V2 entries
  /// invalidate the transaction. Default: true.
  bool useUpgradedAuth = true;

  /// Creates MethodOptions for contract method invocation.
  ///
  /// Parameters:
  /// - [fee] Transaction fee in stroops (default: 100)
  /// - [timeoutInSeconds] Transaction timeout (default: 300 seconds)
  /// - [simulate] Auto-simulate transaction (default: true)
  /// - [restore] Auto-restore archived entries (default: false)
  /// - [useUpgradedAuth] Request ADDRESS_V2 credential entries (default: true)
  ///
  /// Example:
  /// ```dart
  /// final options = MethodOptions(
  ///   fee: 200,
  ///   timeoutInSeconds: 60,
  ///   restore: true,
  /// );
  /// ```
  MethodOptions({
    this.fee = NetworkConstants.DEFAULT_SOROBAN_BASE_FEE,
    this.timeoutInSeconds = NetworkConstants.DEFAULT_TIMEOUT_SECONDS,
    this.simulate = true,
    this.restore = false,
    this.useUpgradedAuth = true,
  });
}

/// Configuration options for constructing an AssembledTransaction.
///
/// AssembledTransactionOptions combines all parameters needed to build, simulate, and
/// execute a Soroban smart contract transaction. These options control the contract method
/// to invoke, arguments to pass, fee settings, timeout, and client configuration.
///
/// This class is typically used internally by SorobanClient but can be used directly
/// for advanced use cases requiring fine-grained transaction control.
///
/// Options Structure:
///
/// Client Configuration ([clientOptions]):
/// - Source account keypair for signing
/// - Contract ID to interact with
/// - Network configuration
/// - RPC server URL
///
/// Method Configuration ([methodOptions]):
/// - Transaction fee limits
/// - Timeout duration
/// - Simulation control
/// - Automatic restore settings
///
/// Invocation Details:
/// - Contract method name
/// - Method arguments (XDR-encoded)
/// - Debug logging control
///
/// Fields:
/// - [clientOptions]: Client configuration for network and authentication
/// - [methodOptions]: Transaction execution parameters
/// - [method]: Name of contract method to invoke
/// - [arguments]: XDR-encoded arguments for the method (optional)
/// - [enableSorobanServerLogging]: Enable debug logging for RPC calls
///
/// Example - Basic invocation options:
/// ```dart
/// final clientOpts = ClientOptions(
///   sourceAccountKeyPair: myKeyPair,
///   contractId: 'CABC...',
///   network: Network.TESTNET,
///   rpcUrl: rpcUrl,
/// );
///
/// final methodOpts = MethodOptions(
///   fee: 200,
///   timeoutInSeconds: 60,
/// );
///
/// final options = AssembledTransactionOptions(
///   clientOptions: clientOpts,
///   methodOptions: methodOpts,
///   method: 'transfer',
///   arguments: [fromArg, toArg, amountArg],
/// );
///
/// final tx = await AssembledTransaction.build(options: options);
/// ```
///
/// Example - Advanced configuration with restore:
/// ```dart
/// final methodOpts = MethodOptions(
///   fee: 500,
///   timeoutInSeconds: 120,
///   restore: true,  // Auto-restore expired entries
///   simulate: true,
/// );
///
/// final options = AssembledTransactionOptions(
///   clientOptions: clientOptions,
///   methodOptions: methodOpts,
///   method: 'complexOperation',
///   arguments: complexArgs,
///   enableSorobanServerLogging: true,  // Debug RPC calls
/// );
///
/// final tx = await AssembledTransaction.build(options: options);
/// ```
///
/// Example - Deployment transaction options:
/// ```dart
/// // For deploying contracts (used internally by SorobanClient.deploy)
/// final deployOpts = AssembledTransactionOptions(
///   clientOptions: clientOptions,
///   methodOptions: MethodOptions(),
///   method: '__constructor',
///   arguments: constructorArgs,
/// );
///
/// final operation = InvokeHostFuncOpBuilder(createContractHostFunction).build();
/// final tx = await AssembledTransaction.buildWithOp(
///   operation: operation,
///   options: deployOpts,
/// );
/// ```
///
/// Example - Manual simulation control:
/// ```dart
/// final methodOpts = MethodOptions(
///   simulate: false,  // Skip initial simulation
/// );
///
/// final options = AssembledTransactionOptions(
///   clientOptions: clientOptions,
///   methodOptions: methodOpts,
///   method: 'myMethod',
///   arguments: args,
/// );
///
/// final tx = await AssembledTransaction.build(options: options);
///
/// // Modify transaction before simulation
/// tx.raw!.addMemo(MemoText('Custom memo'));
///
/// // Now simulate
/// await tx.simulate();
/// ```
///
/// See also:
/// - [AssembledTransaction.build] for building transactions with these options
/// - [ClientOptions] for client configuration details
/// - [MethodOptions] for method execution parameters
/// - [SorobanClient.invokeMethod] for simplified invocation
class AssembledTransactionOptions {
  ClientOptions clientOptions;
  MethodOptions methodOptions;

  /// Name of the contract method to call
  String method;

  /// Arguments to pass to the method call
  List<XdrSCVal>? arguments;

  /// Enable soroban server logging (helpful for debugging). Default: false.
  ///
  /// A server constructed from [ClientOptions.rpcUrl] reports each RPC
  /// response through `dart:developer` `log`; a server provided as
  /// [ClientOptions.server] reports through its own [SorobanServer.logger].
  bool enableSorobanServerLogging = false;

  /// Builds a read-only transaction: the transaction envelope is never signed,
  /// submitted, or restored, and `signAuthEntries` still signs authorization
  /// entries with a supplied `signerKeyPair`. A transaction that is not
  /// simulated throws "Transaction has not yet been simulated". Without
  /// `force`, `sign()` then throws its read-call message when `isReadCall()` is
  /// true; `isReadCall()` throws from `getSimulationData()` for a failed
  /// simulation or a restore preamble. With `force`, the read-call check and
  /// `isReadCall()` are skipped, so the read-only refusal is thrown instead of
  /// the `getSimulationData()` error. The read-only refusal is also thrown with
  /// `force` and with a `sourceAccountKeyPair`.
  ///
  /// Simulation takes its source account from a zero sequence number instead
  /// of a request, so the account needs no entry. The write rules of
  /// [AssembledTransaction] (`simulate` with a restore, `sign`, `signAndSend`,
  /// `send`, and `restoreFootprint`) throw an exception that names the source
  /// account and the read-only client. Default false.
  final bool readOnly;

  /// Creates configuration options for assembling a Soroban contract method call transaction.
  ///
  /// Parameters:
  /// - [clientOptions] Client configuration including source account and network details
  /// - [methodOptions] Method execution parameters including fee and timeout settings
  /// - [method] Name of the contract method to invoke
  /// - [arguments] Arguments to pass to the contract method call
  /// - [enableSorobanServerLogging] Enable server-side logging for debugging
  /// - [readOnly] Build a read-only transaction; see
  ///   [AssembledTransactionOptions.readOnly].
  ///
  /// Example:
  /// ```dart
  /// final options = AssembledTransactionOptions(
  ///   clientOptions: myClientOptions,
  ///   methodOptions: MethodOptions(),
  ///   method: 'transfer',
  ///   arguments: [fromArg, toArg, amountArg],
  /// );
  /// ```
  AssembledTransactionOptions({
    required this.clientOptions,
    required this.methodOptions,
    required this.method,
    this.arguments = null,
    this.enableSorobanServerLogging = false,
    this.readOnly = false,
  });
}

/// Request configuration for installing Soroban contract WASM code.
///
/// Uploads and stores contract code on the ledger, returning a hash that can be
/// used to deploy contract instances via DeployRequest.
class InstallRequest {
  /// The contract code wasm bytes to install.
  Uint8List wasmBytes;

  /// Keypair of the Stellar account that will send this transaction.
  /// The keypair must contain the private key for signing.
  KeyPair sourceAccountKeyPair;

  /// The Stellar network this contract is to be installed.
  Network network;

  /// The URL of the RPC instance that will be used to install the contract.
  String rpcUrl;

  /// Optional: Enable soroban server logging (helpful for debugging). Default: false.
  ///
  /// A server constructed from [rpcUrl] reports each RPC response through
  /// `dart:developer` `log`. To receive the messages in a sink of your own,
  /// pass a [server] whose [SorobanServer.logger] is set.
  bool enableSorobanServerLogging = false;

  /// Optional: A preconfigured [SorobanServer] to use for all RPC calls
  /// instead of constructing one from [rpcUrl]. When provided, the server
  /// is used as configured; [enableSorobanServerLogging] does not modify
  /// its logging setting.
  SorobanServer? server;

  /// Creates an InstallRequest for uploading contract WASM code to Soroban.
  ///
  /// This request configuration is used with SorobanClient.install to upload and store
  /// contract WebAssembly bytecode on the ledger, returning a WASM hash for deployment.
  ///
  /// Parameters:
  /// - [wasmBytes] Contract WebAssembly bytecode to install
  /// - [sourceAccountKeyPair] Account keypair with private key for signing
  /// - [network] Stellar network for installation (TESTNET, PUBLIC, etc.)
  /// - [rpcUrl] Soroban RPC server URL
  /// - [enableSorobanServerLogging] Enable debug logging (default: false)
  /// - [server] Preconfigured SorobanServer to use instead of constructing one from [rpcUrl]
  ///
  /// Example:
  /// ```dart
  /// final request = InstallRequest(
  ///   wasmBytes: contractBytes,
  ///   sourceAccountKeyPair: myKeyPair,
  ///   network: Network.TESTNET,
  ///   rpcUrl: rpcUrl,
  /// );
  /// final wasmHash = await SorobanClient.install(installRequest: request);
  /// ```
  InstallRequest({
    required this.wasmBytes,
    required this.sourceAccountKeyPair,
    required this.network,
    required this.rpcUrl,
    this.enableSorobanServerLogging = false,
    this.server,
  });
}

/// Request configuration for deploying a Soroban smart contract.
///
/// Deploys a contract instance from previously installed WASM code.
/// The contract is assigned a unique ID derived from the deployer address and salt.
class DeployRequest {
  /// Keypair of the Stellar account that will send this transaction.
  /// The keypair must contain the private key for signing.
  KeyPair sourceAccountKeyPair;

  /// The Stellar network this contract is to be deployed.
  Network network;

  /// The URL of the RPC instance that will be used to deploy the contract.
  String rpcUrl;

  /// The hash of the Wasm blob (in hex string format), which must already be installed on-chain.
  String wasmHash;

  /// Optional: Constructor/Initialization args for the contract's `__constructor` method.
  /// Only required if the contract has a constructor function.
  List<XdrSCVal>? constructorArgs;

  /// Optional: Salt used to generate the contract's ID. If not provided, a random 32-byte
  /// salt will be generated automatically during contract deployment.
  XdrUint256? salt;

  /// Optional: Method options used to fine tune the transaction.
  /// If not provided, default MethodOptions will be used.
  late MethodOptions methodOptions;

  /// Optional: Enable soroban server logging (helpful for debugging). Default: false.
  ///
  /// A server constructed from [rpcUrl] reports each RPC response through
  /// `dart:developer` `log`. To receive the messages in a sink of your own,
  /// pass a [server] whose [SorobanServer.logger] is set.
  bool enableSorobanServerLogging = false;

  /// Optional: A preconfigured [SorobanServer] to use for all RPC calls
  /// instead of constructing one from [rpcUrl]. When provided, the server
  /// is used as configured; [enableSorobanServerLogging] does not modify
  /// its logging setting.
  SorobanServer? server;

  /// Creates a DeployRequest for deploying a contract instance from installed WASM.
  ///
  /// This request configuration is used with SorobanClient.deploy to create a new
  /// contract instance from previously installed WASM code. The contract ID is derived
  /// from the deployer address and salt.
  ///
  /// Parameters:
  /// - [sourceAccountKeyPair] Account keypair with private key for signing
  /// - [network] Stellar network for deployment (TESTNET, PUBLIC, etc.)
  /// - [rpcUrl] Soroban RPC server URL
  /// - [wasmHash] Hex-encoded hash of installed WASM code (from SorobanClient.install)
  /// - [constructorArgs] Optional constructor arguments if contract has __constructor
  /// - [salt] Optional salt for deterministic contract ID (random if not provided)
  /// - [methodOptions] Optional transaction tuning options (fee, timeout, etc.)
  /// - [enableSorobanServerLogging] Enable debug logging (default: false)
  /// - [server] Preconfigured SorobanServer to use instead of constructing one from [rpcUrl]
  ///
  /// Example:
  /// ```dart
  /// final request = DeployRequest(
  ///   sourceAccountKeyPair: myKeyPair,
  ///   network: Network.TESTNET,
  ///   rpcUrl: rpcUrl,
  ///   wasmHash: installedHash,
  ///   constructorArgs: [XdrSCVal.forU32(42)],
  /// );
  /// final client = await SorobanClient.deploy(deployRequest: request);
  /// ```
  DeployRequest({
    required this.sourceAccountKeyPair,
    required this.network,
    required this.rpcUrl,
    required this.wasmHash,
    this.constructorArgs,
    this.salt,
    MethodOptions? methodOptions,
    this.enableSorobanServerLogging = false,
    this.server,
  }) {
    this.methodOptions = methodOptions ?? MethodOptions();
  }
}

/// Request configuration for deploying a Soroban smart contract from a CAP-85
/// external reference.
///
/// The executable is not a wasm hash: it names an owner contract and a tag,
/// and the owner holds a persistent contract data entry under that tag whose
/// value is the 32-byte hash of an already uploaded wasm. The created
/// instance runs that code. Nothing is installed as part of the deployment;
/// the owner contract already holds the tag entry.
class DeployFromExternalRefRequest {
  /// Keypair of the Stellar account that will send this transaction.
  /// The keypair must contain the private key for signing.
  KeyPair sourceAccountKeyPair;

  /// The Stellar network this contract is to be deployed.
  Network network;

  /// The URL of the RPC instance that will be used to deploy the contract.
  String rpcUrl;

  /// The contract holding the executable tag entry the new instance runs.
  Address executableOwner;

  /// The tag the owner holds the executable entry under; matched byte for byte.
  ///
  /// An executable tag is an XDR string, which carries arbitrary bytes. For a
  /// text tag, use the [DeployFromExternalRefRequest.forTagString] constructor.
  Uint8List tag;

  /// The text [tag] spells, read as UTF-8.
  ///
  /// Every leading byte order mark is kept. Throws a FormatException when the
  /// bytes are not valid UTF-8.
  String get tagString => XdrUtf8.decode(tag);

  /// Optional: Constructor/Initialization args for the contract's `__constructor` method.
  /// Only required if the contract has a constructor function.
  List<XdrSCVal>? constructorArgs;

  /// Optional: Salt used to generate the contract's ID. If not provided, a random 32-byte
  /// salt will be generated automatically during contract deployment.
  XdrUint256? salt;

  /// Optional: Method options used to fine tune the transaction.
  /// If not provided, default MethodOptions will be used.
  late MethodOptions methodOptions;

  /// Optional: Enable soroban server logging (helpful for debugging). Default: false.
  ///
  /// A server constructed from [rpcUrl] reports each RPC response through
  /// `dart:developer` `log`. To receive the messages in a sink of your own,
  /// pass a [server] whose [SorobanServer.logger] is set.
  bool enableSorobanServerLogging = false;

  /// Optional: A preconfigured [SorobanServer] to use for all RPC calls
  /// instead of constructing one from [rpcUrl]. When provided, the server
  /// is used as configured; [enableSorobanServerLogging] does not modify
  /// its logging setting.
  SorobanServer? server;

  /// Creates a DeployFromExternalRefRequest for deploying a contract instance
  /// from a CAP-85 external reference.
  ///
  /// Parameters:
  /// - [sourceAccountKeyPair] Account keypair with private key for signing
  /// - [network] Stellar network for deployment (TESTNET, PUBLIC, etc.)
  /// - [rpcUrl] Soroban RPC server URL
  /// - [executableOwner] Contract holding the executable tag entry
  /// - [tag] Tag of the executable entry on the owner, as raw bytes; matched byte for byte
  /// - [constructorArgs] Optional constructor arguments if contract has __constructor
  /// - [salt] Optional salt for deterministic contract ID (random if not provided)
  /// - [methodOptions] Optional transaction tuning options (fee, timeout, etc.)
  /// - [enableSorobanServerLogging] Enable debug logging (default: false)
  /// - [server] Preconfigured SorobanServer to use instead of constructing one from [rpcUrl]
  ///
  /// Example:
  /// ```dart
  /// final request = DeployFromExternalRefRequest.forTagString(
  ///   sourceAccountKeyPair: myKeyPair,
  ///   network: Network.TESTNET,
  ///   rpcUrl: rpcUrl,
  ///   executableOwner: Address.forContractId(ownerContractIdHex),
  ///   tag: 'token-v1',
  /// );
  /// final client =
  ///     await SorobanClient.deployFromExternalRef(deployRequest: request);
  /// ```
  DeployFromExternalRefRequest({
    required this.sourceAccountKeyPair,
    required this.network,
    required this.rpcUrl,
    required this.executableOwner,
    required this.tag,
    this.constructorArgs,
    this.salt,
    MethodOptions? methodOptions,
    this.enableSorobanServerLogging = false,
    this.server,
  }) {
    this.methodOptions = methodOptions ?? MethodOptions();
  }

  /// Creates a DeployFromExternalRefRequest over the UTF-8 encoding of [tag].
  DeployFromExternalRefRequest.forTagString({
    required KeyPair sourceAccountKeyPair,
    required Network network,
    required String rpcUrl,
    required Address executableOwner,
    required String tag,
    List<XdrSCVal>? constructorArgs,
    XdrUint256? salt,
    MethodOptions? methodOptions,
    bool enableSorobanServerLogging = false,
    SorobanServer? server,
  }) : this(
         sourceAccountKeyPair: sourceAccountKeyPair,
         network: network,
         rpcUrl: rpcUrl,
         executableOwner: executableOwner,
         tag: Uint8List.fromList(utf8.encode(tag)),
         constructorArgs: constructorArgs,
         salt: salt,
         methodOptions: methodOptions,
         enableSorobanServerLogging: enableSorobanServerLogging,
         server: server,
       );
}

/// Result data from simulating a Soroban contract invocation.
///
/// SimulateHostFunctionResult contains the essential data extracted from a successful
/// transaction simulation. This includes authorization requirements, resource footprint,
/// and the simulated return value.
///
/// This class is used internally by AssembledTransaction to store simulation results
/// and is returned by getSimulationData(). It provides:
///
/// Authorization Information:
/// - List of authorization entries that need signing before submission
/// - Identifies which parties must authorize the transaction
/// - Contains signature placeholders to be filled during signing
///
/// Resource Requirements:
/// - Transaction data including resource footprint (read/write ledger entries)
/// - Resource limits and fees required for execution
/// - Used to prepare the final transaction for submission
///
/// Return Value:
/// - The value that would be returned by the contract function
/// - Useful for read-only calls where no submission is needed
/// - Can be used to validate results before committing
///
/// Fields:
/// - [auth]: Authorization entries requiring signatures (null if none needed)
/// - [transactionData]: Soroban transaction data with resource footprint
/// - [returnedValue]: The simulated return value from the contract
///
/// Example - Accessing simulation results:
/// ```dart
/// final tx = await client.buildInvokeMethodTx(name: 'balance', args: [accountArg]);
///
/// // For read calls, get result immediately from simulation
/// if (tx.isReadCall()) {
///   final simulationData = tx.getSimulationData();
///   final balance = simulationData.returnedValue;
///   print('Balance: ${balance.i128?.lo.int64}');
/// }
/// ```
///
/// Example - Checking authorization requirements:
/// ```dart
/// final tx = await client.buildInvokeMethodTx(name: 'transfer', args: transferArgs);
/// final simulationData = tx.getSimulationData();
///
/// if (simulationData.auth != null && simulationData.auth!.isNotEmpty) {
///   print('Transaction requires ${simulationData.auth!.length} authorization(s)');
///
///   for (var entry in simulationData.auth!) {
///     final address = entry.credentials.innerAddressCredentials?.address;
///     print('Needs signature from: ${address?.accountId ?? address?.contractId}');
///   }
/// }
/// ```
///
/// Example - Inspecting resource footprint:
/// ```dart
/// final simulationData = tx.getSimulationData();
/// final footprint = simulationData.transactionData.resources.footprint;
///
/// print('Read entries: ${footprint.readOnly.length}');
/// print('Write entries: ${footprint.readWrite.length}');
/// print('Instructions: ${simulationData.transactionData.resources.instructions.uint32}');
/// ```
///
/// See also:
/// - [AssembledTransaction.getSimulationData] for retrieving this data
/// - [SimulateTransactionResponse] for raw RPC simulation response
/// - [SorobanAuthorizationEntry] for authorization entry details
class SimulateHostFunctionResult {
  /// List of authorization entries that need signatures.
  ///
  /// Each entry represents a party that must authorize part of the transaction.
  /// Will be null or empty for transactions requiring only source account authorization.
  List<SorobanAuthorizationEntry>? auth;

  /// Transaction data containing resource footprint and limits.
  ///
  /// Includes:
  /// - Resource footprint (ledger entries to be read/written)
  /// - Resource limits (CPU instructions, memory, etc.)
  /// - Used to construct the final transaction for submission
  XdrSorobanTransactionData transactionData;

  /// The value returned by simulating the contract invocation.
  ///
  /// This is the result that would be returned if the transaction were executed.
  /// For read-only calls, this is the primary data of interest.
  XdrSCVal returnedValue;

  /// Creates a SimulateHostFunctionResult.
  ///
  /// Parameters:
  /// - [auth]: Authorization entries (null if none required)
  /// - [transactionData]: Soroban transaction data with resource info
  /// - [returnedValue]: Simulated return value from contract
  SimulateHostFunctionResult(
    this.auth,
    this.transactionData,
    this.returnedValue,
  );
}

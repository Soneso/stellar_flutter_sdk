@Timeout(Duration(minutes: 5))
import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import 'soroban_test_support.dart';

// These tests sign authorization entries by hand between the simulation and
// the sending of a transaction. See
// https://developers.stellar.org/docs/learn/fundamentals/contract-development/authorization

final _server = SorobanServer(testnetRpcUrl);

final _authContract = deploySharedContract(_server, 'soroban_auth_contract');

/// The contract returns the sum per user, so a new user gets this value back.
const _incrementValue = 4;

/// Ledgers from the simulation until a signature expires.
const _signatureLifetime = 100;

/// An unsigned call that adds to the counter of [user], for which the contract
/// requires the authorization of [user].
Future<Transaction> _incrementTransaction(
  SharedContract authContract, {
  required Address user,
}) => buildTransaction(
  _server,
  InvokeHostFuncOpBuilder(
    InvokeContractHostFunction(
      authContract.contractId,
      'increment',
      arguments: [user.toXdrSCVal(), XdrSCVal.forU32(_incrementValue)],
    ),
  ).build(),
  source: authContract.deployer,
);

/// A user signs the entry for a call that another account submits. The
/// simulation has to return credentials of the type [arm].
Future<void> _expectSignedIncrement({
  required bool useUpgradedAuth,
  required XdrSorobanCredentialsType arm,
}) async {
  final authContract = await _authContract;
  final user = await fundedKeyPair(_server);
  final transaction = await _incrementTransaction(
    authContract,
    user: Address.forAccountId(user.accountId),
  );
  final simulation = await simulate(
    _server,
    SimulateTransactionRequest(transaction, useUpgradedAuth: useUpgradedAuth),
  );

  final entry = simulation.sorobanAuth!.single;
  expect(entry.credentials.arm, arm);
  final credentials = entry.credentials.innerAddressCredentials!;
  expect(credentials.address.accountId, user.accountId);
  credentials.signatureExpirationLedger =
      simulation.latestLedger! + _signatureLifetime;
  entry.sign(user, Network.TESTNET);
  expectSignature(credentials.signature, signer: user, entry: entry);

  applySimulation(transaction, simulation, signedAuth: [entry]);
  final response = await signAndSend(
    _server,
    transaction,
    source: authContract.deployer,
  );
  final operation = response.xdrTransactionEnvelope!.v1!.tx.operations.single;
  final storedEntry = operation.body.invokeHostFunctionOp!.auth.single;
  expect(storedEntry.credentials.discriminant, arm);
  expect(response.getResultValue()!.u32!.uint32, _incrementValue);
}

void main() {
  test(
    'a user signs an ADDRESS_V2 entry',
    () => _expectSignedIncrement(
      useUpgradedAuth: true,
      arm: XdrSorobanCredentialsType.SOROBAN_CREDENTIALS_ADDRESS_V2,
    ),
  );

  test(
    'a user signs an ADDRESS entry',
    () => _expectSignedIncrement(
      useUpgradedAuth: false,
      arm: XdrSorobanCredentialsType.SOROBAN_CREDENTIALS_ADDRESS,
    ),
  );

  // The `__check_auth` of the modular account verifies no signature of its own.
  // It accepts a call that one of the signers from its constructor authorizes
  // as delegate.
  test('a delegate signs for a contract account', () async {
    final authContract = await _authContract;
    final delegate = await fundedKeyPair(_server);
    final account = await deployContract(
      _server,
      'soroban_modular_account_contract',
      source: authContract.deployer,
      constructorArgs: [
        XdrSCVal.forVec([XdrSCVal.forAccountAddress(delegate.accountId)]),
      ],
    );
    final accountAddress = Address.forContractId(account.getContractId());

    final transaction = await _incrementTransaction(
      authContract,
      user: accountAddress,
    );
    final feeBeforeSimulation = transaction.fee;
    final simulation = await simulate(
      _server,
      SimulateTransactionRequest(transaction),
    );
    final simulatedEntry = simulation.sorobanAuth!.single;
    final simulatedCredentials =
        simulatedEntry.credentials.innerAddressCredentials!;
    expect(simulatedCredentials.address, accountAddress);

    final expirationLedger = simulation.latestLedger! + _signatureLifetime;
    final entry = SorobanAuthorizationEntry.withDelegates(simulatedEntry, [
      SorobanDelegateDescriptor(delegate.accountId),
    ], expirationLedger);
    entry.sign(delegate, Network.TESTNET, forAddress: delegate.accountId);

    expect(
      entry.credentials.arm,
      XdrSorobanCredentialsType.SOROBAN_CREDENTIALS_ADDRESS_WITH_DELEGATES,
    );
    final credentials = entry.credentials.addressWithDelegatesCredentials!;
    final accountCredentials = credentials.addressCredentials;
    expect(accountCredentials.nonce, simulatedCredentials.nonce);
    expect(accountCredentials.signatureExpirationLedger, expirationLedger);
    expect(accountCredentials.signature.discriminant, XdrSCValType.SCV_VOID);
    final delegateSignature = credentials.delegates.single;
    expect(delegateSignature.address.toStrKey(), delegate.accountId);
    expectSignature(
      delegateSignature.signature,
      signer: delegate,
      entry: entry,
    );

    // Only the enforcing simulation runs `__check_auth`, so only its footprint
    // and resources cover what the account and its delegate read.
    transaction.setSorobanAuth([entry]);
    final enforced = await simulate(
      _server,
      SimulateTransactionRequest(transaction, authMode: 'enforce'),
    );
    applySimulation(transaction, enforced, signedAuth: [entry]);
    expect(transaction.fee, feeBeforeSimulation + enforced.minResourceFee!);

    final response = await signAndSend(
      _server,
      transaction,
      source: authContract.deployer,
    );
    expect(response.getResultValue()!.u32!.uint32, _incrementValue);
  });
}

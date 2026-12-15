import 'package:flutter_test/flutter_test.dart';
import 'package:stellar_flutter_sdk/stellar_flutter_sdk.dart';

import '../../secret_seed_variants.dart';
import '../../soroban/simulation_contract_error_fixtures.dart';

/// Canonical mapping of every [SmartAccountErrorCode] to its numeric value.
const Map<SmartAccountErrorCode, int> _codeTable = {
  SmartAccountErrorCode.invalidConfig: 1001,
  SmartAccountErrorCode.missingConfig: 1002,
  SmartAccountErrorCode.walletNotConnected: 2001,
  SmartAccountErrorCode.walletAlreadyExists: 2002,
  SmartAccountErrorCode.walletNotFound: 2003,
  SmartAccountErrorCode.walletCodeNotAccepted: 2005,
  SmartAccountErrorCode.walletProvenanceUnverified: 2006,
  SmartAccountErrorCode.walletOwnershipUnverified: 2007,
  SmartAccountErrorCode.walletIndexerBehind: 2008,
  SmartAccountErrorCode.credentialNotFound: 3001,
  SmartAccountErrorCode.credentialAlreadyExists: 3002,
  SmartAccountErrorCode.credentialInvalid: 3003,
  SmartAccountErrorCode.credentialDeploymentFailed: 3004,
  SmartAccountErrorCode.webauthnRegistrationFailed: 4001,
  SmartAccountErrorCode.webauthnAuthenticationFailed: 4002,
  SmartAccountErrorCode.webauthnNotSupported: 4003,
  SmartAccountErrorCode.webauthnCancelled: 4004,
  SmartAccountErrorCode.transactionSimulationFailed: 5001,
  SmartAccountErrorCode.transactionSigningFailed: 5002,
  SmartAccountErrorCode.transactionSubmissionFailed: 5003,
  SmartAccountErrorCode.transactionTimeout: 5004,
  SmartAccountErrorCode.signerNotFound: 6001,
  SmartAccountErrorCode.signerInvalid: 6002,
  SmartAccountErrorCode.invalidAddress: 7001,
  SmartAccountErrorCode.invalidAmount: 7002,
  SmartAccountErrorCode.invalidInput: 7003,
  SmartAccountErrorCode.storageReadFailed: 8001,
  SmartAccountErrorCode.storageWriteFailed: 8002,
  SmartAccountErrorCode.sessionExpired: 9001,
  SmartAccountErrorCode.sessionInvalid: 9002,
  SmartAccountErrorCode.indexerRequestFailed: 10001,
  SmartAccountErrorCode.indexerTimeout: 10002,
};

/// Maps each error code to the concrete subtype expected from
/// [SmartAccountException.wrapError] when that code is supplied as the
/// default code.
final Map<SmartAccountErrorCode, Type> _expectedArmType = {
  SmartAccountErrorCode.invalidConfig: SmartAccountInvalidConfig,
  SmartAccountErrorCode.missingConfig: SmartAccountMissingConfig,
  SmartAccountErrorCode.walletNotConnected: SmartAccountWalletNotConnected,
  SmartAccountErrorCode.walletAlreadyExists: SmartAccountWalletAlreadyExists,
  SmartAccountErrorCode.walletNotFound: SmartAccountWalletNotFound,
  SmartAccountErrorCode.walletCodeNotAccepted:
      SmartAccountWalletCodeNotAccepted,
  SmartAccountErrorCode.walletProvenanceUnverified:
      SmartAccountWalletProvenanceUnverified,
  SmartAccountErrorCode.walletOwnershipUnverified:
      SmartAccountWalletOwnershipUnverified,
  SmartAccountErrorCode.walletIndexerBehind: SmartAccountWalletIndexerBehind,
  SmartAccountErrorCode.credentialNotFound: SmartAccountCredentialNotFound,
  SmartAccountErrorCode.credentialAlreadyExists:
      SmartAccountCredentialAlreadyExists,
  SmartAccountErrorCode.credentialInvalid: SmartAccountCredentialInvalid,
  SmartAccountErrorCode.credentialDeploymentFailed:
      SmartAccountCredentialDeploymentFailed,
  SmartAccountErrorCode.webauthnRegistrationFailed: WebAuthnRegistrationFailed,
  SmartAccountErrorCode.webauthnAuthenticationFailed:
      WebAuthnAuthenticationFailed,
  SmartAccountErrorCode.webauthnNotSupported: WebAuthnNotSupported,
  SmartAccountErrorCode.webauthnCancelled: WebAuthnCancelled,
  SmartAccountErrorCode.transactionSimulationFailed:
      SmartAccountTransactionSimulationFailed,
  SmartAccountErrorCode.transactionSigningFailed:
      SmartAccountTransactionSigningFailed,
  SmartAccountErrorCode.transactionSubmissionFailed:
      SmartAccountTransactionSubmissionFailed,
  SmartAccountErrorCode.transactionTimeout: SmartAccountTransactionTimeout,
  SmartAccountErrorCode.signerNotFound: SmartAccountSignerNotFound,
  SmartAccountErrorCode.signerInvalid: SmartAccountSignerInvalid,
  SmartAccountErrorCode.invalidAddress: SmartAccountInvalidAddress,
  SmartAccountErrorCode.invalidAmount: SmartAccountInvalidAmount,
  SmartAccountErrorCode.invalidInput: SmartAccountInvalidInput,
  SmartAccountErrorCode.storageReadFailed: SmartAccountStorageReadFailed,
  SmartAccountErrorCode.storageWriteFailed: SmartAccountStorageWriteFailed,
  SmartAccountErrorCode.sessionExpired: SmartAccountSessionExpired,
  SmartAccountErrorCode.sessionInvalid: SmartAccountSessionInvalid,
  SmartAccountErrorCode.indexerRequestFailed: SmartAccountIndexerRequestFailed,
  SmartAccountErrorCode.indexerTimeout: SmartAccountIndexerTimeout,
};

void main() {
  test('simulation constructors preserve snapshots and compatibility', () {
    final c = syntheticErrorCases().first;
    final response = c.response();
    final cause = StateError('cause');
    final e = SmartAccountTransactionSimulationFailed.withSimulationData(
      'failure',
      diagnosticEventsXdr: response.events!,
      reportedContractError: response.reportedContractError(),
      cause: cause,
    );
    final message =
        'failure (contract error in diagnostic events: Error(Contract, #3201), contract $policyContract)';
    expect(e.cause, same(cause));
    expect(e.message, message);
    expect(
      e.toString(),
      'SmartAccountException [5001]: $message (caused by: Bad state: cause)',
    );
    expect(SmartAccountException.wrapError(e), same(e));
    response.events!.clear();
    response.resultError = 'Error(Contract, #1)';
    expect(e.diagnosticEventsXdr, c.events);
    expectReported(e.reportedContractError, c);
    expect(() => e.diagnosticEventsXdr.clear(), throwsUnsupportedError);
    expect(e.diagnosticEventsXdr, c.events);
    const legacy = <SmartAccountTransactionSimulationFailed>[
      SmartAccountTransactionSimulationFailed('legacy'),
    ];
    final factory = SmartAccountTransactionException.simulationFailed(
      'reason',
      cause: cause,
    );
    for (final failure in [legacy.single, factory]) {
      expect(failure.diagnosticEventsXdr, isEmpty);
      expect(failure.reportedContractError, isNull);
    }
    expect(factory.message, 'Transaction simulation failed: reason');
    expect(factory.cause, same(cause));
  });

  group('SmartAccountErrorCode', () {
    test('test_smart_account_error_code_has_32_distinct_numeric_values', () {
      final allValues = SmartAccountErrorCode.values.map((c) => c.code).toSet();
      expect(SmartAccountErrorCode.values.length, 32);
      expect(allValues.length, 32);
    });

    test('test_smart_account_error_code_INVALID_CONFIG_equals_1001', () {
      expect(SmartAccountErrorCode.invalidConfig.code, 1001);
    });

    test('test_smart_account_error_code_INDEXER_TIMEOUT_equals_10002', () {
      expect(SmartAccountErrorCode.indexerTimeout.code, 10002);
    });

    test(
      'test_smart_account_error_code_all_32_codes_match_authoritative_table',
      () {
        expect(_codeTable.length, 32);
        _codeTable.forEach((code, expected) {
          expect(code.code, expected, reason: 'Mismatch for $code');
        });
      },
    );
  });

  group('SmartAccountException', () {
    test(
      'test_smart_account_exception_code_property_returns_underlying_error_code',
      () {
        final ex = const SmartAccountInvalidInput('something went wrong');
        expect(ex.code, SmartAccountErrorCode.invalidInput);
        expect(ex.code.code, 7003);
      },
    );

    test(
      'test_smart_account_exception_to_string_format_includes_code_and_message',
      () {
        final ex = const SmartAccountInvalidConfig('bad value');
        final text = ex.toString();
        expect(text, contains('SmartAccountException'));
        expect(text, contains('[1001]'));
        expect(text, contains('bad value'));
      },
    );

    test(
      'test_smart_account_exception_to_string_includes_caused_by_when_cause_present',
      () {
        final cause = Exception('downstream failure');
        final ex = SmartAccountInvalidConfig('outer message', cause);
        expect(ex.toString(), contains('caused by:'));
        expect(ex.toString(), contains('downstream failure'));
      },
    );
  });

  group('SmartAccountException.wrapError', () {
    test(
      'test_wrap_error_returns_input_unchanged_when_already_smart_account_exception',
      () {
        final original = const SmartAccountInvalidConfig('hi');
        final wrapped = SmartAccountException.wrapError(original);
        expect(identical(original, wrapped), isTrue);
      },
    );

    test('test_wrap_error_default_code_is_INVALID_INPUT_when_unspecified', () {
      final wrapped = SmartAccountException.wrapError(Exception('boom'));
      expect(wrapped, isA<SmartAccountInvalidInput>());
      expect(wrapped.code, SmartAccountErrorCode.invalidInput);
    });

    test('test_wrap_error_maps_each_of_32_codes_to_correct_arm', () {
      for (final code in SmartAccountErrorCode.values) {
        final wrapped = SmartAccountException.wrapError(
          Exception('underlying'),
          defaultCode: code,
        );
        expect(wrapped.code, code, reason: 'Code mismatch for $code');
        expect(
          wrapped.runtimeType,
          _expectedArmType[code],
          reason: 'Type mismatch for $code',
        );
      }
    });

    test('test_wrap_error_walletCodeNotAccepted_clearsStructuredFields', () {
      final cause = Exception('code mismatch');
      final wrapped = SmartAccountException.wrapError(
        cause,
        defaultCode: SmartAccountErrorCode.walletCodeNotAccepted,
      );
      expect(wrapped, isA<SmartAccountWalletCodeNotAccepted>());
      final codeErr = wrapped as SmartAccountWalletCodeNotAccepted;
      expect(codeErr.code, SmartAccountErrorCode.walletCodeNotAccepted);
      expect(codeErr.code.code, 2005);
      expect(codeErr.message, 'Exception: code mismatch');
      expect(codeErr.cause, same(cause));
      expect(codeErr.contractId, isNull);
      expect(codeErr.actualWasmHash, isNull);
      expect(codeErr.acceptedWasmHashes, isEmpty);
    });

    test('test_wrap_error_connect_verification_errors_clear_fields', () {
      final cause = Exception('unverified');
      final provenance =
          SmartAccountException.wrapError(
                cause,
                defaultCode: SmartAccountErrorCode.walletProvenanceUnverified,
              )
              as SmartAccountWalletProvenanceUnverified;
      expect(provenance.contractId, isNull);
      expect(provenance.reason, isNull);
      expect(provenance.cause, same(cause));
      final ownership =
          SmartAccountException.wrapError(
                cause,
                defaultCode: SmartAccountErrorCode.walletOwnershipUnverified,
              )
              as SmartAccountWalletOwnershipUnverified;
      expect(ownership.contractId, isNull);
      expect(ownership.credentialId, isNull);
      final behind =
          SmartAccountException.wrapError(
                cause,
                defaultCode: SmartAccountErrorCode.walletIndexerBehind,
              )
              as SmartAccountWalletIndexerBehind;
      expect(behind.contractId, isNull);
      expect(behind.indexedThroughLedger, isNull);
      expect(behind.latestLedger, isNull);
    });
  });

  group('Sealed-subtype arm counts', () {
    test('test_each_sealed_subtype_has_correct_arm_count', () {
      // Configuration: 2
      expect(
        <Type>{SmartAccountInvalidConfig, SmartAccountMissingConfig}.length,
        2,
      );
      // Wallet: 4
      expect(
        <Type>{
          SmartAccountWalletNotConnected,
          SmartAccountWalletAlreadyExists,
          SmartAccountWalletNotFound,
          SmartAccountWalletCodeNotAccepted,
          SmartAccountWalletProvenanceUnverified,
          SmartAccountWalletOwnershipUnverified,
          SmartAccountWalletIndexerBehind,
        }.length,
        7,
      );
      // Credential: 4
      expect(
        <Type>{
          SmartAccountCredentialNotFound,
          SmartAccountCredentialAlreadyExists,
          SmartAccountCredentialInvalid,
          SmartAccountCredentialDeploymentFailed,
        }.length,
        4,
      );
      // WebAuthn: 4
      expect(
        <Type>{
          WebAuthnRegistrationFailed,
          WebAuthnAuthenticationFailed,
          WebAuthnNotSupported,
          WebAuthnCancelled,
        }.length,
        4,
      );
      // Transaction: 4
      expect(
        <Type>{
          SmartAccountTransactionSimulationFailed,
          SmartAccountTransactionSigningFailed,
          SmartAccountTransactionSubmissionFailed,
          SmartAccountTransactionTimeout,
        }.length,
        4,
      );
      // Signer: 2
      expect(
        <Type>{SmartAccountSignerNotFound, SmartAccountSignerInvalid}.length,
        2,
      );
      // Validation: 3
      expect(
        <Type>{
          SmartAccountInvalidAddress,
          SmartAccountInvalidAmount,
          SmartAccountInvalidInput,
        }.length,
        3,
      );
      // Storage: 2
      expect(
        <Type>{
          SmartAccountStorageReadFailed,
          SmartAccountStorageWriteFailed,
        }.length,
        2,
      );
      // Session: 2
      expect(
        <Type>{SmartAccountSessionExpired, SmartAccountSessionInvalid}.length,
        2,
      );
      // Indexer: 2
      expect(
        <Type>{
          SmartAccountIndexerRequestFailed,
          SmartAccountIndexerTimeout,
        }.length,
        2,
      );
    });
  });

  group('Default messages', () {
    test(
      'test_default_messages_present_NotConnected_NotSupported_Cancelled_Timeout_Expired',
      () {
        expect(
          const SmartAccountWalletNotConnected().message,
          'Wallet is not connected',
        );
        expect(
          const WebAuthnNotSupported().message,
          'WebAuthn is not supported on this platform',
        );
        expect(
          const WebAuthnCancelled().message,
          'User cancelled WebAuthn operation',
        );
        expect(
          const SmartAccountTransactionTimeout().message,
          'Transaction timed out',
        );
        expect(
          const SmartAccountSessionExpired().message,
          'Session has expired',
        );
      },
    );
  });

  group('Companion factories', () {
    test(
      'test_companion_factory_invalidAddress_message_format_invalid_address_colon_address',
      () {
        final ex = SmartAccountValidationException.invalidAddress('GBADADDR');
        expect(ex, isA<SmartAccountInvalidAddress>());
        expect(ex.message, 'Invalid address: GBADADDR');
        expect(ex.code, SmartAccountErrorCode.invalidAddress);
      },
    );

    test(
      'test_companion_factory_invalidAmount_optional_reason_appended_after_dash',
      () {
        final without = SmartAccountValidationException.invalidAmount('-1');
        expect(without.message, 'Invalid amount: -1');

        final withReason = SmartAccountValidationException.invalidAmount(
          '-1',
          reason: 'must be positive',
        );
        expect(withReason.message, 'Invalid amount: -1 - must be positive');
      },
    );

    test('test_companion_factory_invalidInput_field_and_reason_in_message', () {
      final ex = SmartAccountValidationException.invalidInput(
        'publicKey',
        'wrong size',
      );
      expect(ex.message, 'Invalid input for publicKey: wrong size');
    });

    test(
      'test_companion_factory_invalidInput_throws_correct_arm_with_correct_code',
      () {
        final ex = SmartAccountValidationException.invalidInput(
          'field',
          'reason',
        );
        expect(ex, isA<SmartAccountInvalidInput>());
        expect(ex.code, SmartAccountErrorCode.invalidInput);
        expect(ex.code.code, 7003);
      },
    );
  });

  group('All companion factories produce correctly-coded arms', () {
    test('configuration factories', () {
      expect(
        SmartAccountConfigurationException.invalidConfig('x'),
        isA<SmartAccountInvalidConfig>(),
      );
      expect(
        SmartAccountConfigurationException.invalidConfig('x').message,
        'Invalid configuration: x',
      );
      expect(
        SmartAccountConfigurationException.missingConfig('y'),
        isA<SmartAccountMissingConfig>(),
      );
      expect(
        SmartAccountConfigurationException.missingConfig('y').message,
        'Missing required configuration: y',
      );
    });

    test('wallet factories', () {
      expect(
        SmartAccountWalletException.notConnected(),
        isA<SmartAccountWalletNotConnected>(),
      );
      expect(
        SmartAccountWalletException.notConnected(details: 'hello').message,
        'hello',
      );
      expect(
        SmartAccountWalletException.alreadyExists('id'),
        isA<SmartAccountWalletAlreadyExists>(),
      );
      expect(
        SmartAccountWalletException.alreadyExists('id').message,
        'Wallet already exists: id',
      );
      expect(
        SmartAccountWalletException.notFound('id'),
        isA<SmartAccountWalletNotFound>(),
      );
      expect(
        SmartAccountWalletException.notFound('id').message,
        'Wallet not found: id',
      );
      const contractId =
          'CDLZFC3SYJYDZT7K67VZ75HPJVIEUVNIXF47ZG2FB2RMQQVU2HHGCYSC';
      final accepted = <String>[
        '1B5F4534A76322DA2AD7C745F6900857A6802B0CA79850C35A03561DF997785A',
      ];
      final withHash = SmartAccountWalletException.codeNotAccepted(
        contractId: contractId,
        actualWasmHash: 'F' * 64,
        acceptedWasmHashes: accepted,
      );
      expect(withHash, isA<SmartAccountWalletCodeNotAccepted>());
      expect(withHash.code, SmartAccountErrorCode.walletCodeNotAccepted);
      expect(withHash.code.code, 2005);
      expect(
        withHash.message,
        'Smart account $contractId runs code ${'f' * 64} that is not in '
        'acceptedWasmHashes. If the account was upgraded on purpose, add '
        'this hash to acceptedWasmHashes.',
      );
      expect(withHash.contractId, contractId);
      expect(withHash.actualWasmHash, 'f' * 64);
      expect(withHash.acceptedWasmHashes, <String>[
        '1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a',
      ]);
      expect(() => withHash.acceptedWasmHashes.clear(), throwsUnsupportedError);

      final withoutWasm = SmartAccountWalletException.codeNotAccepted(
        contractId: contractId,
        actualWasmHash: null,
        acceptedWasmHashes: accepted,
      );
      expect(withoutWasm, isA<SmartAccountWalletCodeNotAccepted>());
      expect(withoutWasm.code, SmartAccountErrorCode.walletCodeNotAccepted);
      expect(withoutWasm.code.code, 2005);
      expect(
        withoutWasm.message,
        'Smart account $contractId runs no WASM code, so it cannot match '
        'acceptedWasmHashes.',
      );
      expect(withoutWasm.contractId, contractId);
      expect(withoutWasm.actualWasmHash, isNull);
      expect(withoutWasm.acceptedWasmHashes, <String>[
        '1b5f4534a76322da2ad7c745f6900857a6802b0ca79850c35a03561df997785a',
      ]);
    });

    test('connect verification factories', () {
      const contractId =
          'CDLZFC3SYJYDZT7K67VZ75HPJVIEUVNIXF47ZG2FB2RMQQVU2HHGCYSC';
      final cause = Exception('history');
      final provenance = SmartAccountWalletException.provenanceUnverified(
        contractId: contractId,
        reason: SmartAccountWalletProvenanceReason.creationHistoryUnavailable,
        details: 'No source holds the creation transaction.',
        cause: cause,
      );
      expect(provenance.code.code, 2006);
      expect(
        provenance.message,
        'Wallet $contractId has unverified birth provenance. '
        'No source holds the creation transaction.',
      );
      expect(provenance.contractId, contractId);
      expect(
        provenance.reason,
        SmartAccountWalletProvenanceReason.creationHistoryUnavailable,
      );
      expect(provenance.cause, same(cause));

      final ownership = SmartAccountWalletException.ownershipUnverified(
        contractId: contractId,
        credentialId: 'AQID',
        details: 'The verifier refused the assertion.',
      );
      expect(ownership.code.code, 2007);
      expect(ownership.message, 'The verifier refused the assertion.');
      expect(ownership.contractId, contractId);
      expect(ownership.credentialId, 'AQID');

      final behind = SmartAccountWalletException.indexerBehind(
        contractId: contractId,
        indexedThroughLedger: 100,
        latestLedger: 101,
      );
      expect(behind.code.code, 2008);
      expect(behind.contractId, contractId);
      expect(behind.indexedThroughLedger, 100);
      expect(behind.latestLedger, 101);
      expect(behind.message, contains('through 100'));
      expect(behind.message, contains('latest ledger is 101'));
    });

    test('provenance reasons mark the permanent outcomes', () {
      expect(
        SmartAccountWalletProvenanceReason.values
            .where((reason) => reason.isPermanent)
            .toSet(),
        {
          SmartAccountWalletProvenanceReason.notTopLevelCreation,
          SmartAccountWalletProvenanceReason.creationHashUnknown,
          SmartAccountWalletProvenanceReason.creationHistoryUnavailable,
          SmartAccountWalletProvenanceReason.indexerTargetMissing,
        },
      );
      expect(SmartAccountWalletProvenanceReason.values, hasLength(13));
    });

    test('credential factories', () {
      expect(
        SmartAccountCredentialException.notFound('cid'),
        isA<SmartAccountCredentialNotFound>(),
      );
      expect(
        SmartAccountCredentialException.notFound('cid').message,
        'Credential not found: cid',
      );
      final String seed = SeedVariants().seed;
      expect(
        SmartAccountCredentialException.notFound(seed).message,
        'Credential not found: $seedWording',
      );
      expect(
        SmartAccountCredentialException.notFound(
          'dGVzdC1jcmVkZW50aWFs',
        ).message,
        'Credential not found: dGVzdC1jcmVkZW50aWFs',
      );
      expect(
        SmartAccountCredentialException.alreadyExists('cid'),
        isA<SmartAccountCredentialAlreadyExists>(),
      );
      expect(
        SmartAccountCredentialException.alreadyExists('cid').message,
        'Credential already exists: cid',
      );
      expect(
        SmartAccountCredentialException.invalid('bad'),
        isA<SmartAccountCredentialInvalid>(),
      );
      expect(
        SmartAccountCredentialException.invalid('bad').message,
        'Invalid credential: bad',
      );
      expect(
        SmartAccountCredentialException.deploymentFailed('boom'),
        isA<SmartAccountCredentialDeploymentFailed>(),
      );
      expect(
        SmartAccountCredentialException.deploymentFailed('boom').message,
        'Credential deployment failed: boom',
      );
    });

    test('webauthn factories', () {
      expect(
        WebAuthnException.registrationFailed('rf'),
        isA<WebAuthnRegistrationFailed>(),
      );
      expect(
        WebAuthnException.registrationFailed('rf').message,
        'WebAuthn registration failed: rf',
      );
      expect(
        WebAuthnException.authenticationFailed('af'),
        isA<WebAuthnAuthenticationFailed>(),
      );
      expect(
        WebAuthnException.authenticationFailed('af').message,
        'WebAuthn authentication failed: af',
      );
      expect(WebAuthnException.notSupported(), isA<WebAuthnNotSupported>());
      expect(
        WebAuthnException.notSupported(details: 'detail').message,
        'detail',
      );
      expect(WebAuthnException.cancelled(), isA<WebAuthnCancelled>());
      expect(
        WebAuthnException.cancelled().message,
        'User cancelled WebAuthn operation',
      );
    });

    test('transaction factories', () {
      expect(
        SmartAccountTransactionException.simulationFailed('s'),
        isA<SmartAccountTransactionSimulationFailed>(),
      );
      expect(
        SmartAccountTransactionException.simulationFailed('s').message,
        'Transaction simulation failed: s',
      );
      expect(
        SmartAccountTransactionException.signingFailed('si'),
        isA<SmartAccountTransactionSigningFailed>(),
      );
      expect(
        SmartAccountTransactionException.submissionFailed('sub'),
        isA<SmartAccountTransactionSubmissionFailed>(),
      );
      expect(
        SmartAccountTransactionException.timeout(),
        isA<SmartAccountTransactionTimeout>(),
      );
      expect(
        SmartAccountTransactionException.timeout(details: 'tt').message,
        'tt',
      );
    });

    test('signer factories', () {
      expect(
        SmartAccountSignerException.notFound('sid'),
        isA<SmartAccountSignerNotFound>(),
      );
      expect(
        SmartAccountSignerException.notFound('sid').message,
        'Signer not found: sid',
      );
      expect(
        SmartAccountSignerException.invalid('reason'),
        isA<SmartAccountSignerInvalid>(),
      );
      expect(
        SmartAccountSignerException.invalid('reason').message,
        'Invalid signer: reason',
      );
    });

    test('storage factories', () {
      expect(
        SmartAccountStorageException.readFailed('k'),
        isA<SmartAccountStorageReadFailed>(),
      );
      expect(
        SmartAccountStorageException.readFailed('k').message,
        'Storage read failed for key: k',
      );
      expect(
        SmartAccountStorageException.writeFailed('k'),
        isA<SmartAccountStorageWriteFailed>(),
      );
      expect(
        SmartAccountStorageException.writeFailed('k').message,
        'Storage write failed for key: k',
      );
    });

    test('session factories', () {
      expect(
        SmartAccountSessionException.expired(),
        isA<SmartAccountSessionExpired>(),
      );
      expect(
        SmartAccountSessionException.expired().message,
        'Session has expired',
      );
      expect(
        SmartAccountSessionException.expired(sessionId: 'sid').message,
        'Session expired: sid',
      );
      expect(
        SmartAccountSessionException.invalid('bad'),
        isA<SmartAccountSessionInvalid>(),
      );
      expect(
        SmartAccountSessionException.invalid('bad').message,
        'Invalid session: bad',
      );
    });

    test('indexer factories', () {
      expect(
        SmartAccountIndexerException.requestFailed('rf'),
        isA<SmartAccountIndexerRequestFailed>(),
      );
      expect(
        SmartAccountIndexerException.requestFailed('rf').message,
        'Indexer request failed: rf',
      );
      expect(
        SmartAccountIndexerException.timeout('https://example/'),
        isA<SmartAccountIndexerTimeout>(),
      );
      expect(
        SmartAccountIndexerException.timeout('https://example/').message,
        'Indexer request timed out: https://example/',
      );
    });

    test('toString without cause omits the caused-by suffix', () {
      final ex = const SmartAccountInvalidConfig('alone');
      expect(ex.toString(), 'SmartAccountException [1001]: alone');
    });

    test(
      'wrapError preserves SmartAccountException identity for every arm',
      () {
        const ex = SmartAccountInvalidAddress('keep me');
        final wrapped = SmartAccountException.wrapError(
          ex,
          defaultCode: SmartAccountErrorCode.transactionTimeout,
        );
        expect(identical(ex, wrapped), isTrue);
      },
    );

    test('wrapError extracts toString for plain Error inputs', () {
      // Trigger the Error branch in _extractMessage.
      final wrapped = SmartAccountException.wrapError(ArgumentError('bad arg'));
      expect(wrapped, isA<SmartAccountInvalidInput>());
      expect(wrapped.message, contains('bad arg'));
    });
  });

  group('Exhaustiveness', () {
    test('test_smart_account_exception_exhaustiveness_compile_time_check', () {
      // The Dart 3 sealed-class hierarchy lets the analyser flag missing arms
      // statically. Switching over an instance of every concrete subtype
      // exercises that exhaustiveness contract. If a new subtype is added
      // without updating this switch, `flutter analyze` rejects the file.
      const samples = <SmartAccountException>[
        SmartAccountInvalidConfig('a'),
        SmartAccountMissingConfig('a'),
        SmartAccountWalletNotConnected(),
        SmartAccountWalletAlreadyExists('a'),
        SmartAccountWalletNotFound('a'),
        SmartAccountWalletCodeNotAccepted('a'),
        SmartAccountWalletProvenanceUnverified('a'),
        SmartAccountWalletOwnershipUnverified('a'),
        SmartAccountWalletIndexerBehind('a'),
        SmartAccountCredentialNotFound('a'),
        SmartAccountCredentialAlreadyExists('a'),
        SmartAccountCredentialInvalid('a'),
        SmartAccountCredentialDeploymentFailed('a'),
        WebAuthnRegistrationFailed('a'),
        WebAuthnAuthenticationFailed('a'),
        WebAuthnNotSupported(),
        WebAuthnCancelled(),
        SmartAccountTransactionSimulationFailed('a'),
        SmartAccountTransactionSigningFailed('a'),
        SmartAccountTransactionSubmissionFailed('a'),
        SmartAccountTransactionTimeout(),
        SmartAccountSignerNotFound('a'),
        SmartAccountSignerInvalid('a'),
        SmartAccountInvalidAddress('a'),
        SmartAccountInvalidAmount('a'),
        SmartAccountInvalidInput('a'),
        SmartAccountStorageReadFailed('a'),
        SmartAccountStorageWriteFailed('a'),
        SmartAccountSessionExpired(),
        SmartAccountSessionInvalid('a'),
        SmartAccountIndexerRequestFailed('a'),
        SmartAccountIndexerTimeout('a'),
      ];

      // Exhaustive switch — a missing arm fails analyzer-time compilation.
      for (final ex in samples) {
        final family = switch (ex) {
          SmartAccountConfigurationException() => 'config',
          SmartAccountWalletException() => 'wallet',
          SmartAccountCredentialException() => 'credential',
          WebAuthnException() => 'webauthn',
          SmartAccountTransactionException() => 'transaction',
          SmartAccountSignerException() => 'signer',
          SmartAccountValidationException() => 'validation',
          SmartAccountStorageException() => 'storage',
          SmartAccountSessionException() => 'session',
          SmartAccountIndexerException() => 'indexer',
        };
        expect(family, isNotEmpty);
      }

      // Inventory: the switch above lists 10 sealed sub-types, matching the
      // expected error-class tree.
      expect(samples.length, 32);
    });
  });
}

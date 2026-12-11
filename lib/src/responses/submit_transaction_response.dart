// Copyright 2020 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'response.dart';
import '../xdr/xdr.dart';
import '../util.dart';
import 'transaction_response.dart';

/// Represents the Horizon server response after submitting a transaction.
///
/// This response indicates whether the transaction was successfully included in
/// a ledger or was rejected. It provides the transaction hash, ledger number,
/// and detailed XDR information about the transaction execution.
///
/// Fields:
/// - [hash] Transaction hash (also known as transaction ID)
/// - [ledger] Ledger sequence number where the transaction was included (if successful)
/// - [extras] Additional information including result codes and XDR data (mainly for failures)
/// - [successfulTransaction] Full transaction details (if successful)
/// - [type] Problem type URI for a rejected submission, or null when absent
/// - [title] Problem summary for a rejected submission, or null when absent
/// - [status] HTTP problem status, or null when absent
/// - [detail] Problem explanation, or null when absent
///
/// Use the [success] getter to check if the transaction was successful.
///
/// Example:
/// ```dart
/// final response = await sdk.submitTransaction(transaction);
/// if (response.success) {
///   print('Transaction submitted successfully!');
///   print('Hash: ${response.hash}');
///   print('Ledger: ${response.ledger}');
/// } else {
///   print('Transaction failed: ${response.extras?.resultCodes?.transactionResultCode}');
/// }
/// ```
///
/// See also:
/// - [Stellar developer docs](https://developers.stellar.org)
/// - [TransactionBuilder] for building transactions
class SubmitTransactionResponse extends Response {
  /// Transaction hash (also known as transaction ID)
  String? hash;

  /// Ledger sequence number where the transaction was included (if successful)
  int? ledger;

  String? _strEnvelopeXdr;
  final String? _strResultXdr;
  String? _strMetaXdr;
  String? _strFeeMetaXdr;

  /// Additional information including result codes and XDR data
  SubmitTransactionResponseExtras? extras;

  /// Full transaction details (if successful)
  TransactionResponse? successfulTransaction;

  /// Problem type URI, sent by Horizon for a rejected submission.
  String? type;

  /// Problem summary, sent by Horizon for a rejected submission.
  String? title;

  /// HTTP problem status, sent by Horizon for a rejected submission.
  int? status;

  /// Problem explanation, sent when Horizon provides detail for a rejection.
  String? detail;

  /// Creates a SubmitTransactionResponse from Horizon API data.
  ///
  /// This constructor is typically called internally when deserializing JSON responses
  /// from Horizon API transaction submission endpoints.
  ///
  /// Parameters:
  /// - [extras] Additional diagnostic information for failures
  /// - [ledger] Ledger sequence where transaction was included
  /// - [hash] Transaction hash
  /// - [_strEnvelopeXdr] Base64-encoded transaction envelope XDR
  /// - [_strResultXdr] Base64-encoded transaction result XDR
  /// - [_strMetaXdr] Base64-encoded transaction metadata XDR
  /// - [_strFeeMetaXdr] Base64-encoded fee metadata XDR
  /// - [successfulTransaction] Full transaction details if successful
  /// - [type] Problem type for a rejected submission, or null when absent
  /// - [title] Problem summary for a rejected submission, or null when absent
  /// - [status] HTTP problem status, or null when absent
  /// - [detail] Problem explanation, or null when absent
  SubmitTransactionResponse(
    this.extras,
    this.ledger,
    this.hash,
    this._strEnvelopeXdr,
    this._strResultXdr,
    this._strMetaXdr,
    this._strFeeMetaXdr,
    this.successfulTransaction, {
    this.type,
    this.title,
    this.status,
    this.detail,
  });

  /// Returns true if the transaction was successfully included in a ledger.
  ///
  /// This checks the transaction result XDR to determine success. For fee-bump
  /// transactions, it checks the inner transaction result. A result XDR that
  /// cannot be read answers false.
  ///
  /// Example:
  /// ```dart
  /// final response = await sdk.submitTransaction(transaction);
  /// if (response.success) {
  ///   print('Transaction successful!');
  /// } else {
  ///   print('Transaction failed: ${response.extras?.resultCodes}');
  /// }
  /// ```
  bool get success {
    if (_strResultXdr != null) {
      final XdrTransactionResult result;
      try {
        result = XdrTransactionResult.fromBase64EncodedXdrString(_strResultXdr);
      } catch (e) {
        // A result that cannot be read cannot confirm success. Reading it
        // raises both Exception shapes (malformed base64) and Error shapes
        // (a truncated body indexes past the buffer), so the catch is
        // deliberately unqualified.
        return false;
      }
      if (result.result.discriminant == XdrTransactionResultCode.txSUCCESS) {
        return true;
      } else if (result.result.discriminant ==
              XdrTransactionResultCode.txFEE_BUMP_INNER_SUCCESS &&
          result.result.innerResultPair != null) {
        XdrInnerTransactionResultPair innerResultPair =
            result.result.innerResultPair!;
        if (innerResultPair.result.result.discriminant ==
            XdrTransactionResultCode.txSUCCESS) {
          return true;
        }
      }
    }
    return false;
  }

  /// Returns the base64-encoded transaction envelope XDR.
  ///
  /// For successful transactions, returns the envelope from the main response.
  /// For failed transactions, returns the envelope from the extras field if available.
  String? get envelopeXdr {
    if (this.success) {
      return this._strEnvelopeXdr;
    } else {
      if (this.extras != null) {
        return this.extras!.envelopeXdr;
      }
      return null;
    }
  }

  /// Returns the base64-encoded transaction result XDR.
  ///
  /// For successful transactions, returns the result from the main response.
  /// For failed transactions, returns the result from the extras field if available.
  String? get resultXdr {
    if (this.success) {
      return this._strResultXdr;
    } else {
      if (this.extras != null) {
        return this.extras!.resultXdr;
      }
      return null;
    }
  }

  /// Returns the base64-encoded transaction result metadata XDR.
  ///
  /// For successful transactions, returns the metadata from the main response.
  /// For failed transactions, returns the metadata from the extras field if available.
  String? get resultMetaXdr {
    if (this.success) {
      return this._strMetaXdr;
    } else {
      if (this.extras != null) {
        return this.extras!.strMetaXdr;
      }
      return null;
    }
  }

  /// Returns the base64-encoded fee metadata XDR.
  ///
  /// For successful transactions, returns the fee metadata from the main response.
  /// For failed transactions, returns the fee metadata from the extras field if available.
  String? get feeMetaXdr {
    if (this.success) {
      return this._strFeeMetaXdr;
    } else {
      if (this.extras != null) {
        return this.extras!.strFeeMetaXdr;
      }
      return null;
    }
  }

  /// Decodes the transaction result XDR into an XdrTransactionResult object.
  ///
  /// Returns null if the result XDR is not available or cannot be decoded.
  XdrTransactionResult? getTransactionResultXdr() {
    if (this.resultXdr == null) {
      return null;
    }
    try {
      return XdrTransactionResult.fromBase64EncodedXdrString(this.resultXdr!);
    } catch (e) {
      return null;
    }
  }

  /// Decodes the transaction metadata XDR into an XdrTransactionMeta object.
  ///
  /// Returns null if the metadata XDR is not available or cannot be decoded.
  XdrTransactionMeta? getTransactionMetaResultXdr() {
    if (this.resultMetaXdr == null) {
      return null;
    }

    try {
      return XdrTransactionMeta.fromBase64EncodedXdrString(this.resultMetaXdr!);
    } catch (e) {
      return null;
    }
  }

  /// Decodes the fee metadata XDR into an XdrLedgerEntryChanges object.
  ///
  /// Returns null if the fee metadata XDR is not available or cannot be decoded.
  XdrLedgerEntryChanges? getFeeMetaXdr() {
    if (this.feeMetaXdr == null) {
      return null;
    }

    try {
      return XdrLedgerEntryChanges.fromBase64EncodedXdrString(this.feeMetaXdr!);
    } catch (e) {
      return null;
    }
  }

  /// Helper method that returns Offer ID for ManageOffer from TransactionResult Xdr.
  /// This is helpful when you need the ID of an offer to update it later.
  ///
  /// Answers null when the transaction did not succeed, when no operation sits
  /// at [position], or when the operation there is not a manage offer.
  /// For a fee bump the inner transaction's operations are read.
  int? getOfferIdFromResult(int position) {
    if (!this.success) {
      return null;
    }

    // [resultXdr] returns the string [success] already decoded, so the decode
    // cannot fail here.
    final result = XdrTransactionResult.fromBase64EncodedXdrString(
      this.resultXdr!,
    );

    // A fee bump carries its operation results on the inner transaction.
    final results =
        result.result.results ??
        result.result.innerResultPair?.result.result.results;
    if (results == null || position < 0 || position >= results.length) {
      return null;
    }

    final tr = results[position].tr;
    final disc = tr?.discriminant;
    if (disc != XdrOperationType.MANAGE_SELL_OFFER &&
        disc != XdrOperationType.MANAGE_BUY_OFFER) {
      return null;
    }

    XdrManageOfferResult? manageResult =
        disc == XdrOperationType.MANAGE_SELL_OFFER
        ? tr!.manageSellOfferResult
        : tr!.manageBuyOfferResult;

    if (manageResult?.success?.offer.offer == null) {
      return null;
    }

    return manageResult!.success!.offer.offer!.offerID.int64.toInt();
  }

  /// Helper method that returns Claimable Balance ID for CreateClaimableBalance from TransactionResult XDR.
  /// This is helpful when you need the created Claimable Balance ID to show it to the user
  ///
  /// Answers null when the transaction did not succeed, when no operation sits
  /// at [position], or when the operation there is not a CreateClaimableBalance.
  /// For a fee bump the inner transaction's operations are read.
  ///
  /// The id is the bare 64 character hash of the created balance, keeping this
  /// method's original signature; a claimable balance read from XDR elsewhere
  /// instead carries the 72 character form Horizon serves. Either spelling
  /// feeds the builders unchanged, since they accept both.
  String? getClaimableBalanceIdIdFromResult(int position) {
    if (!this.success) {
      return null;
    }

    // [resultXdr] returns the string [success] already decoded, so the decode
    // cannot fail here.
    final result = XdrTransactionResult.fromBase64EncodedXdrString(
      this.resultXdr!,
    );

    // A fee bump carries its operation results on the inner transaction.
    final results =
        result.result.results ??
        result.result.innerResultPair?.result.result.results;
    if (results == null || position < 0 || position >= results.length) {
      return null;
    }

    final tr = results[position].tr;
    if (tr?.discriminant != XdrOperationType.CREATE_CLAIMABLE_BALANCE) {
      return null;
    }

    final balanceID = tr!.createClaimableBalanceResult?.balanceID;
    if (balanceID?.v0 == null) {
      return null;
    }

    return Util.bytesToHex(balanceID!.v0!.hash);
  }

  /// Constructs a SubmitTransactionResponse from JSON returned by Horizon API.
  factory SubmitTransactionResponse.fromJson(Map<String, dynamic> json) =>
      SubmitTransactionResponse(
          json['extras'] == null
              ? null
              : SubmitTransactionResponseExtras.fromJson(json['extras']),
          convertInt(json['ledger']),
          json['hash'],
          json['envelope_xdr'],
          json['result_xdr'],
          json['result_meta_xdr'],
          json['fee_meta_xdr'],
          json['successful'] == true
              ? TransactionResponse.fromJson(json)
              : null,
          type: json['type'],
          title: json['title'],
          status: convertInt(json['status']),
          detail: json['detail'],
        )
        ..rateLimitLimit = convertInt(json['rateLimitLimit'])
        ..rateLimitRemaining = convertInt(json['rateLimitRemaining'])
        ..rateLimitReset = convertInt(json['rateLimitReset']);
}

/// Contains diagnostic result codes for failed transactions.
///
/// When a transaction submission fails, this class provides detailed error
/// codes at both the transaction level and individual operation level. These
/// codes help developers understand exactly why the transaction failed.
///
/// The transaction result code indicates overall transaction failure reasons
/// (e.g., tx_failed, tx_bad_seq, tx_insufficient_balance).
///
/// The operations result codes array contains one result code per operation
/// in the transaction, indicating which specific operations failed and why
/// (e.g., op_underfunded, op_no_destination, op_line_full).
///
/// See also:
/// - [SubmitTransactionResponseExtras] for the parent extras container
/// - [Stellar developer docs](https://developers.stellar.org)
class ExtrasResultCodes {
  /// Overall transaction result code supplied by Horizon.
  String transactionResultCode;
  List<String?>? operationsResultCodes;

  /// Inner result code, sent for fee-bump failures carrying an inner result.
  String? innerTransactionResultCode;

  /// Creates an ExtrasResultCodes with transaction and operation result codes.
  ///
  /// This constructor is typically called internally when deserializing JSON error responses
  /// from Horizon API endpoints. It stores both transaction-level and operation-level error codes.
  ///
  /// Parameters:
  /// - [transactionResultCode] Overall transaction failure reason (e.g., "tx_failed", "tx_bad_seq")
  /// - [operationsResultCodes] Result codes for each operation in the transaction (e.g., "op_underfunded")
  /// - [innerTransactionResultCode] Inner result code for a fee-bump failure
  ExtrasResultCodes(
    this.transactionResultCode,
    this.operationsResultCodes, [
    this.innerTransactionResultCode,
  ]);

  /// Constructs ExtrasResultCodes from JSON error response.
  factory ExtrasResultCodes.fromJson(Map<String, dynamic> json) =>
      ExtrasResultCodes(
        json['transaction'],
        json['operations'] != null
            ? List<String>.from(json['operations'].map((e) => e))
            : null,
        json['inner_transaction'],
      );
}

/// Additional diagnostic information for transaction submission results.
///
/// Contains low-level XDR data and result codes that provide detailed
/// information about transaction execution. This data is useful for:
/// - Debugging failed transactions
/// - Analyzing transaction effects
/// - Understanding fee consumption
/// - Examining the exact transaction envelope submitted
///
/// Fields include:
/// - envelopeXdr: Base64-encoded envelope, or null when rejected before decoding
/// - resultXdr: Base64-encoded result, or null for malformed or invalid requests
/// - strMetaXdr: Transaction metadata including ledger state changes
/// - strFeeMetaXdr: Fee-related metadata
/// - resultCodes: Human-readable result codes for failures
/// - diagnosticEvents: Diagnostic event XDR supplied with a failure, or null when absent
/// - invalidField: Rejected submission parameter, or null when absent
/// - reason: Parameter validation reason, or null when absent
///
/// See also:
/// - [SubmitTransactionResponse] for the main submission response
/// - [ExtrasResultCodes] for detailed error codes
class SubmitTransactionResponseExtras {
  /// Envelope XDR, absent when Horizon rejects the request before decoding it.
  String? envelopeXdr;

  /// Result XDR, absent for malformed envelopes and invalid submission requests.
  String? resultXdr;
  String? strMetaXdr;
  String? strFeeMetaXdr;
  ExtrasResultCodes? resultCodes;

  /// Base64-encoded diagnostic events, sent when a failure supplies diagnostics.
  List<String>? diagnosticEvents;

  /// Invalid request field, sent when Horizon rejects a submission parameter.
  String? invalidField;

  /// Parameter validation reason, sent together with [invalidField].
  String? reason;

  /// Creates a SubmitTransactionResponseExtras from Horizon API error data.
  ///
  /// This constructor is typically called internally when deserializing JSON error responses
  /// from Horizon API endpoints.
  ///
  /// Parameters:
  /// - [envelopeXdr] Base64-encoded envelope, or null when rejected before decoding
  /// - [resultXdr] Base64-encoded result, or null for malformed or invalid requests
  /// - [strMetaXdr] Base64-encoded transaction metadata XDR
  /// - [strFeeMetaXdr] Base64-encoded fee metadata XDR
  /// - [resultCodes] Human-readable result codes for failures
  /// - [diagnosticEvents] Diagnostic event XDR supplied with a failure, or null when absent
  /// - [invalidField] Parameter rejected during request validation, or null when absent
  /// - [reason] Reason the parameter is invalid, or null when absent
  SubmitTransactionResponseExtras(
    this.envelopeXdr,
    this.resultXdr,
    this.strMetaXdr,
    this.strFeeMetaXdr,
    this.resultCodes, {
    this.diagnosticEvents,
    this.invalidField,
    this.reason,
  });

  /// Constructs SubmitTransactionResponseExtras from JSON error response.
  factory SubmitTransactionResponseExtras.fromJson(Map<String, dynamic> json) =>
      SubmitTransactionResponseExtras(
        json['envelope_xdr'],
        json['result_xdr'],
        json['result_meta_xdr'],
        json['fee_meta_xdr'],
        json['result_codes'] == null
            ? null
            : ExtrasResultCodes.fromJson(json['result_codes']),
        diagnosticEvents: json['diagnostic_events'] == null
            ? null
            : List<String>.from(json['diagnostic_events']),
        invalidField: json['invalid_field'],
        reason: json['reason'],
      );
}

/// Exception thrown when transaction submission times out.
///
/// This exception is raised when Horizon cannot determine the status of a submitted
/// transaction before its internal timeout. This typically occurs during high network
/// congestion when Stellar Core cannot confirm the transaction quickly enough.
///
/// When this exception is thrown, the transaction may still be included in a future
/// ledger. The transaction hash is available in the [extras] field and should be used
/// to check the transaction status later.
///
/// Recovery strategy:
/// ```dart
/// try {
///   final response = await sdk.submitTransaction(transaction);
/// } catch (e) {
///   if (e is SubmitTransactionTimeoutResponseException) {
///     final txHash = e.hash;
///     if (txHash != null) {
///       // Poll transaction status using the hash
///       await Future.delayed(Duration(seconds: 5));
///       final txResponse = await sdk.transactions.transaction(txHash);
///       // Check if transaction succeeded
///     }
///   }
/// }
/// ```
///
/// See also:
/// - [SubmitTransactionResponse] for successful submissions
/// - [Stellar developer docs](https://developers.stellar.org)
class SubmitTransactionTimeoutResponseException implements Exception {
  /// Identifies the problem type.
  String type;

  /// A short, human-readable summary of the problem type.
  String title;

  /// The HTTP status code for this occurrence of the problem.
  int status;

  /// A human-readable explanation specific to this occurrence of the problem.
  String detail;

  /// Additional details that might help the client understand the error(s) that occurred.
  Map<String, dynamic>? extras;

  /// Extracts the transaction hash from the extras field if available.
  ///
  /// Returns the transaction hash string if present in the error response extras,
  /// or null if not available. Use this hash to poll for transaction status after
  /// a timeout error.
  String? get hash {
    if (extras != null &&
        extras!.containsKey('hash') &&
        extras!['hash'] is String) {
      return extras!['hash'] as String;
    }
    return null;
  }

  /// Creates a SubmitTransactionTimeoutResponseException from Horizon API timeout error.
  ///
  /// This constructor is typically called internally when the SDK receives a timeout
  /// response from Horizon.
  ///
  /// Parameters:
  /// - [type] Identifies the problem type
  /// - [title] Short human-readable summary of the problem
  /// - [status] HTTP status code for this error
  /// - [detail] Human-readable explanation of the problem
  /// - [extras] Additional error details including transaction hash
  SubmitTransactionTimeoutResponseException({
    required this.type,
    required this.title,
    required this.status,
    required this.detail,
    this.extras,
  });

  /// Returns a string representation of this instance for debugging.
  @override
  String toString() {
    return "Submit transaction timeout response from Horizon" +
        " - type: $type - title:$title - status:$status - detail:$detail";
  }

  /// Constructs a SubmitTransactionTimeoutResponseException from JSON error response.
  factory SubmitTransactionTimeoutResponseException.fromJson(
    Map<String, dynamic> json,
  ) => SubmitTransactionTimeoutResponseException(
    type: json['type'],
    title: json['title'],
    status: json['status'],
    detail: json['detail'],
    extras: json['extras'],
  );
}

/// Exception thrown when Horizon returns an unexpected response status.
///
/// This exception is raised when the HTTP status code from Horizon does not match
/// any of the expected response codes (200 for success, 504 for timeout, or standard
/// error codes). This typically indicates an API version mismatch, server error, or
/// network issue.
///
/// Deprecated: Use [UnknownResponse] instead. This class is maintained for backward
/// compatibility but will be removed in a future version.
///
/// Example:
/// ```dart
/// try {
///   final response = await sdk.submitTransaction(transaction);
/// } on SubmitTransactionUnknownResponseException catch (e) {
///   print('Unexpected status code: ${e.code}');
///   print('Response body: ${e.body}');
/// }
/// ```
///
/// See also:
/// - [UnknownResponse] for the replacement class
/// - [SubmitTransactionTimeoutResponseException] for timeout errors
@Deprecated('Use [UnknownResponse]')
class SubmitTransactionUnknownResponseException extends UnknownResponse {
  SubmitTransactionUnknownResponseException(super.code, super.body);
}

/// Response of async transaction submission to Horizon.
/// See [Stellar developer docs](https://developers.stellar.org)
class SubmitAsyncTransactionResponse {
  static const txStatusError = 'ERROR';
  static const txStatusPending = 'PENDING';
  static const txStatusDuplicate = 'DUPLICATE';
  static const txStatusTryAgainLater = 'TRY_AGAIN_LATER';

  /// Status of the transaction submission.
  /// Possible values: `ERROR`, `PENDING`, `DUPLICATE`, `TRY_AGAIN_LATER`
  String txStatus;

  /// Hash of the transaction.
  String hash;

  /// The HTTP status code of the response obtained from Horizon.
  int httpStatusCode;

  /// Rejection result XDR, sent for ERROR status when Stellar Core supplies it.
  String? errorResultXdr;

  /// Creates a SubmitAsyncTransactionResponse from Horizon API data.
  ///
  /// This constructor is typically called internally when deserializing JSON responses
  /// from Horizon API async transaction submission endpoints.
  ///
  /// Parameters:
  /// - [txStatus] Status of the transaction submission (ERROR, PENDING, DUPLICATE, TRY_AGAIN_LATER)
  /// - [hash] Hash of the transaction
  /// - [httpStatusCode] HTTP status code of the response from Horizon
  /// - [errorResultXdr] Rejection result for ERROR status when supplied
  SubmitAsyncTransactionResponse({
    required this.txStatus,
    required this.hash,
    required this.httpStatusCode,
    this.errorResultXdr,
  });

  /// Constructs a SubmitAsyncTransactionResponse from JSON returned by Horizon API.
  factory SubmitAsyncTransactionResponse.fromJson(
    Map<String, dynamic> json,
    int httpResponseStatusCode,
  ) => SubmitAsyncTransactionResponse(
    txStatus: json['tx_status'],
    hash: json['hash'],
    httpStatusCode: httpResponseStatusCode,
    errorResultXdr: json['error_result_xdr'],
  );
}

/// Thrown if the response of async transaction submission to Horizon represents a known problem.
/// See [Stellar developer docs](https://developers.stellar.org)
class SubmitAsyncTransactionProblem implements Exception {
  /// Identifies the problem type.
  String type;

  /// A short, human-readable summary of the problem type.
  String title;

  /// The HTTP status code for this occurrence of the problem.
  int status;

  /// A human-readable explanation specific to this occurrence of the problem.
  String detail;

  /// Additional details that might help the client understand the error(s) that occurred.
  Map<String, dynamic>? extras;

  /// Creates a SubmitAsyncTransactionProblem with error details from async transaction submission.
  ///
  /// This constructor is typically called internally when the SDK receives a known error
  /// response for async transaction submission. It follows the standard problem details format.
  ///
  /// Parameters:
  /// - [type] Identifies the problem type (URI reference)
  /// - [title] Short human-readable summary of the problem
  /// - [status] HTTP status code for this problem (e.g., 400, 500)
  /// - [detail] Human-readable explanation specific to this occurrence
  /// - [extras] Additional diagnostic information from Horizon (optional)
  SubmitAsyncTransactionProblem({
    required this.type,
    required this.title,
    required this.status,
    required this.detail,
    this.extras,
  });

  /// Returns a string representation of this instance for debugging.
  @override
  String toString() {
    return "Submit async transaction problem response from Horizon" +
        " - type: $type - title:$title - status:$status - detail:$detail";
  }

  /// Constructs a SubmitAsyncTransactionProblem from JSON error response.
  factory SubmitAsyncTransactionProblem.fromJson(Map<String, dynamic> json) =>
      SubmitAsyncTransactionProblem(
        type: json['type'],
        title: json['title'],
        status: json['status'],
        detail: json['detail'],
        extras: json['extras'],
      );
}

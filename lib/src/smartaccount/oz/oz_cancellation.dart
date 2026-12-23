// Copyright 2026 The Stellar Flutter SDK Authors. All rights reserved.
// Use of this source code is governed by a license that can be
// found in the LICENSE file.

import 'package:dio/dio.dart' as dio;
import 'package:meta/meta.dart';

import '../core/smart_account_errors.dart';

/// Throws [SmartAccountTransactionSubmissionFailed] for a cancelled token
/// or a Dio cancellation: [error] itself or the first Dio cancellation along
/// its [SmartAccountException.cause] chain. The token's cancellation takes
/// precedence over the caught error.
/// Called between awaits and in catches to preserve cancellation even when
/// a dependency wraps it or does not observe the token itself.
@internal
void ozCheckCancellation(dio.CancelToken? cancelToken, [Object? error]) {
  if (cancelToken != null && cancelToken.isCancelled) {
    throw SmartAccountTransactionException.submissionFailed(
      'Operation cancelled',
      cause: cancelToken.cancelError,
    );
  }
  var cause = error;
  while (cause != null) {
    if (cause is dio.DioException &&
        cause.type == dio.DioExceptionType.cancel) {
      throw SmartAccountTransactionException.submissionFailed(
        'Operation cancelled',
        cause: cause,
      );
    }
    cause = cause is SmartAccountException ? cause.cause : null;
  }
}

/// Ends a cancelled call before its body starts or when it returns or throws
/// an [Exception]. Errors from the body pass through unchanged.
@internal
Future<T> ozEndCancelledCall<T>(
  dio.CancelToken? cancelToken,
  Future<T> Function() body,
) async {
  ozCheckCancellation(cancelToken);
  try {
    final result = await body();
    ozCheckCancellation(cancelToken);
    return result;
  } on Exception {
    ozCheckCancellation(cancelToken);
    rethrow;
  }
}

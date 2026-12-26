/// What the generated service operations call. [ApiCore] implements it over HTTP.
library;

import 'json.dart';

/// Sends one service operation and answers its decoded JSON body (null when there is none).
abstract interface class ServiceCaller {
  /// Calls [method] on [path], with `{name}` placeholders filled from [pathParams].
  ///
  /// [bodyHasIdempotencyKey] marks an operation whose body takes an `idempotencyKey` the service
  /// dedupes on; such a write is then safe to repeat.
  Future<Object?> call({
    required String method,
    required String path,
    Map<String, String> pathParams,
    Map<String, String> query,
    JsonObject? body,
    required bool bodyHasIdempotencyKey,
  });
}

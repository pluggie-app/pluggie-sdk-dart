/// Every refusal or failure the SDK raises, so callers branch on `code` (or the subclass).
library;

/// A non-2xx answer, or a call that never got one.
///
/// [code] is the stable `E_*` code from the service; [status] is the HTTP status, 0 when the
/// call got no answer.
class PluggieException implements Exception {
  /// Creates an exception; prefer [PluggieException.fromStatus] when you have an answer.
  const PluggieException({
    required this.status,
    required this.code,
    required this.message,
    this.issues = const <Object?>[],
    this.details = const <String, Object?>{},
    this.requestId,
  });

  /// Picks the subclass for [status].
  factory PluggieException.fromStatus({
    required int status,
    required String code,
    required String message,
    List<Object?> issues = const <Object?>[],
    Map<String, Object?> details = const <String, Object?>{},
    String? requestId,
    Duration? retryAfter,
  }) {
    switch (status) {
      case 400 || 422:
        return ValidationException._(
          code,
          message,
          status,
          issues,
          details,
          requestId,
        );
      case 401:
        return AuthException._(code, message, issues, details, requestId);
      case 402:
        return PlanException._(code, message, issues, details, requestId);
      case 403:
        return ForbiddenException._(code, message, issues, details, requestId);
      case 404:
        return NotFoundException._(code, message, issues, details, requestId);
      case 409:
        return ConflictException._(code, message, issues, details, requestId);
      case 429:
        return RateLimitException._(
          code,
          message,
          issues,
          details,
          requestId,
          retryAfter,
        );
      case >= 500:
        return ServerException._(
          code,
          message,
          status,
          issues,
          details,
          requestId,
        );
      default:
        return PluggieException(
          status: status,
          code: code,
          message: message,
          issues: issues,
          details: details,
          requestId: requestId,
        );
    }
  }

  /// The HTTP status; 0 when there was no answer.
  final int status;

  /// The stable `E_*` code.
  final String code;

  /// A sentence for people, naming the fix where the service knows it.
  final String message;

  /// Field-level reasons for a validation refusal.
  final List<Object?> issues;

  /// Facts about the refusal, such as the limit reached.
  final Map<String, Object?> details;

  /// The `x-request-id` of the answer, to quote to support.
  final String? requestId;

  @override
  String toString() => '$runtimeType($code, status $status): $message';
}

/// 400 or 422: the input did not fit.
final class ValidationException extends PluggieException {
  const ValidationException._(
    String code,
    String message,
    int status,
    List<Object?> issues,
    Map<String, Object?> details,
    String? requestId,
  ) : super(
          status: status,
          code: code,
          message: message,
          issues: issues,
          details: details,
          requestId: requestId,
        );
}

/// 401: no valid credential. `E_AUTH_*` codes keep their meaning.
final class AuthException extends PluggieException {
  /// There is no session to act on.
  const AuthException.signedOut()
      : super(
          status: 401,
          code: 'E_AUTH_SIGNED_OUT',
          message: 'Nobody is signed in.',
        );

  const AuthException._(
    String code,
    String message,
    List<Object?> issues,
    Map<String, Object?> details,
    String? requestId,
  ) : super(
          status: 401,
          code: code,
          message: message,
          issues: issues,
          details: details,
          requestId: requestId,
        );
}

/// 402: the plan does not include this.
final class PlanException extends PluggieException {
  const PlanException._(
    String code,
    String message,
    List<Object?> issues,
    Map<String, Object?> details,
    String? requestId,
  ) : super(
          status: 402,
          code: code,
          message: message,
          issues: issues,
          details: details,
          requestId: requestId,
        );
}

/// 403: the credential is valid but may not do this.
final class ForbiddenException extends PluggieException {
  const ForbiddenException._(
    String code,
    String message,
    List<Object?> issues,
    Map<String, Object?> details,
    String? requestId,
  ) : super(
          status: 403,
          code: code,
          message: message,
          issues: issues,
          details: details,
          requestId: requestId,
        );
}

/// 404: there is no such thing, or the caller may not know it exists.
final class NotFoundException extends PluggieException {
  const NotFoundException._(
    String code,
    String message,
    List<Object?> issues,
    Map<String, Object?> details,
    String? requestId,
  ) : super(
          status: 404,
          code: code,
          message: message,
          issues: issues,
          details: details,
          requestId: requestId,
        );
}

/// 409: the state changed under the call.
final class ConflictException extends PluggieException {
  const ConflictException._(
    String code,
    String message,
    List<Object?> issues,
    Map<String, Object?> details,
    String? requestId,
  ) : super(
          status: 409,
          code: code,
          message: message,
          issues: issues,
          details: details,
          requestId: requestId,
        );
}

/// 429: too many calls; [retryAfter] is what the server asked for, when it said.
final class RateLimitException extends PluggieException {
  const RateLimitException._(
    String code,
    String message,
    List<Object?> issues,
    Map<String, Object?> details,
    String? requestId,
    this.retryAfter,
  ) : super(
          status: 429,
          code: code,
          message: message,
          issues: issues,
          details: details,
          requestId: requestId,
        );

  /// The wait the `Retry-After` header asked for.
  final Duration? retryAfter;
}

/// 5xx: the service failed.
final class ServerException extends PluggieException {
  const ServerException._(
    String code,
    String message,
    int status,
    List<Object?> issues,
    Map<String, Object?> details,
    String? requestId,
  ) : super(
          status: status,
          code: code,
          message: message,
          issues: issues,
          details: details,
          requestId: requestId,
        );
}

/// The call got no answer: offline, DNS, a dropped connection or a timeout.
final class NetworkException extends PluggieException {
  /// Creates the exception; [cause] is the underlying error.
  const NetworkException(String message, {this.cause})
      : super(status: 0, code: 'E_NETWORK', message: message);

  /// The underlying error.
  final Object? cause;
}

/// An answer that is not the shape the SDK expects (a proxy page, a contract drift).
final class ResponseFormatException extends PluggieException {
  /// Creates the exception for an answer with [status].
  const ResponseFormatException(String message, {required super.status})
      : super(code: 'E_RESPONSE_FORMAT', message: message);
}

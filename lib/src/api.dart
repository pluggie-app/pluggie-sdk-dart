/// The HTTP core: credentials, retries, timeouts and error mapping, shared by every surface.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:http/http.dart' as http;

import 'errors.dart';
import 'json.dart';
import 'service_caller.dart';

/// Waits for [duration]; replaced in tests.
typedef Sleeper = Future<void> Function(Duration duration);

/// Seams for tests: the wait between attempts, randomness, the clock and key generation.
final class Seams {
  /// Creates the seams; every one defaults to the real thing.
  const Seams({this.sleep, this.random, this.now, this.newKey});

  /// Waits between attempts.
  final Sleeper? sleep;

  /// A number in [0, 1) for jitter.
  final double Function()? random;

  /// The current time.
  final DateTime Function()? now;

  /// A fresh idempotency key.
  final String Function()? newKey;
}

const _baseDelayMs = 250;
const _maxDelayMs = 8000;
const _maxRetryAfter = Duration(seconds: 60);

/// Whether a refused or failed call is made again. A 429 or 503 was refused before the work ran;
/// a 502, 504 or a dropped connection may have run it, so a write repeats then only when [safe].
bool shouldRetry(int status, {required bool safe}) {
  if (status == 429 || status == 503) return true;
  if (status == 0 || status == 502 || status == 504) return safe;
  return false;
}

/// Full-jitter exponential backoff; a `Retry-After` from the server wins when it is longer.
Duration retryDelay(int attempt, Duration? retryAfter, double random) {
  final ceiling = min(_maxDelayMs, _baseDelayMs * (1 << min(attempt, 10)));
  final jittered = Duration(milliseconds: (random * ceiling).floor());
  final asked = retryAfter == null
      ? Duration.zero
      : (retryAfter > _maxRetryAfter ? _maxRetryAfter : retryAfter);
  return jittered > asked ? jittered : asked;
}

/// Sends requests with the app's credentials and the SDK's retry rules.
final class ApiCore implements ServiceCaller {
  /// Creates the core for the gateway at [baseUrl].
  ApiCore({
    required String baseUrl,
    required this.publishableKey,
    required this.client,
    required this.maxRetries,
    required this.timeout,
    Seams seams = const Seams(),
  })  : baseUrl = baseUrl.replaceAll(RegExp(r'/+$'), ''),
        sleep = seams.sleep ?? ((d) => Future<void>.delayed(d)),
        _random = seams.random ?? Random().nextDouble,
        _newKey = seams.newKey ?? _uuid;

  /// The gateway, without a trailing slash.
  final String baseUrl;

  /// The `plg_pk_` key sent as the bearer.
  final String publishableKey;

  /// The transport.
  final http.Client client;

  /// Repeats after a refusal or failure.
  final int maxRetries;

  /// Per attempt.
  final Duration timeout;

  /// Waits between attempts.
  final Sleeper sleep;

  final double Function() _random;
  final String Function() _newKey;

  /// The signed-in user's access token, refreshed when it is about to expire; null when signed out.
  late Future<String?> Function() userToken;

  /// Refreshes the session after a 401; false when it could not (the session is then dropped).
  late Future<bool> Function() refreshSession;

  /// Signs the user out locally, after a 401 that a refresh did not cure.
  late Future<void> Function() dropSession;

  /// `baseUrl + path`, with [query] values that are a String or an Iterable of them.
  Uri uri(String path, [Map<String, Object>? query]) {
    final base = Uri.parse('$baseUrl$path');
    return query == null || query.isEmpty
        ? base
        : base.replace(queryParameters: query);
  }

  /// Sends the request [build] makes, retrying and refreshing as the rules say, and answers the
  /// buffered 2xx response. [build] runs once per attempt.
  Future<http.Response> execute(
    http.BaseRequest Function() build, {
    bool authed = true,
    bool retrySafe = false,
    String? idempotencyKey,
  }) async {
    var tries = 0;
    var refreshed = false;
    while (true) {
      final user = authed ? await userToken() : null;
      PluggieException error;
      try {
        final response = await _once(build(), authed, user, idempotencyKey);
        if (response.statusCode >= 200 && response.statusCode < 300)
          return response;
        error = errorFor(response.statusCode, response.body, response.headers);
      } on NetworkException catch (e) {
        error = e;
      }
      if (error.status == 401 && user != null) {
        if (!refreshed) {
          refreshed = true;
          if (await refreshSession()) continue;
        } else {
          await dropSession();
        }
        throw error;
      }
      if (tries < maxRetries && shouldRetry(error.status, safe: retrySafe)) {
        final retryAfter =
            error is RateLimitException ? error.retryAfter : null;
        await sleep(retryDelay(tries, retryAfter, _random()));
        tries++;
        continue;
      }
      throw error;
    }
  }

  /// Opens a streaming 200 response (no retries; the caller reconnects). A 401 refreshes once.
  Future<http.StreamedResponse> openStream(
    http.BaseRequest Function() build,
  ) async {
    var refreshed = false;
    while (true) {
      final user = await userToken();
      http.StreamedResponse streamed;
      try {
        streamed = await client
            .send(_decorate(build(), true, user, null))
            .timeout(timeout);
      } on Exception catch (e) {
        throw NetworkException('The stream could not be opened: $e', cause: e);
      }
      if (streamed.statusCode == 200) return streamed;
      final response = await http.Response.fromStream(streamed);
      final error = errorFor(
        response.statusCode,
        response.body,
        response.headers,
      );
      if (error.status == 401 && user != null) {
        if (!refreshed) {
          refreshed = true;
          if (await refreshSession()) continue;
        } else {
          await dropSession();
        }
      }
      throw error;
    }
  }

  http.BaseRequest _decorate(
    http.BaseRequest request,
    bool authed,
    String? user,
    String? idempotencyKey,
  ) {
    request.headers.putIfAbsent('accept', () => 'application/json');
    if (authed) request.headers['authorization'] = 'Bearer $publishableKey';
    if (user != null) request.headers['x-user-token'] = user;
    if (idempotencyKey != null)
      request.headers['idempotency-key'] = idempotencyKey;
    return request;
  }

  Future<http.Response> _once(
    http.BaseRequest request,
    bool authed,
    String? user,
    String? idempotencyKey,
  ) async {
    try {
      final streamed = await client
          .send(_decorate(request, authed, user, idempotencyKey))
          .timeout(timeout);
      return await http.Response.fromStream(streamed).timeout(timeout);
    } on Exception catch (e) {
      throw NetworkException(
        e is TimeoutException
            ? 'The request timed out.'
            : 'The request failed: $e',
        cause: e,
      );
    }
  }

  /// A fresh idempotency key.
  String newKey() => _newKey();

  /// A JSON request for [method] on [uri].
  http.Request jsonRequest(String method, Uri uri, [Object? body]) {
    final request = http.Request(method, uri);
    if (body != null) {
      request.headers['content-type'] = 'application/json';
      request.body = jsonEncode(body);
    }
    return request;
  }

  /// Decodes a 2xx [response] body: null when empty, otherwise JSON.
  Object? decodeBody(http.Response response) {
    if (response.statusCode == 204 || response.bodyBytes.isEmpty) return null;
    try {
      return jsonDecode(response.body);
    } on FormatException {
      throw ResponseFormatException(
        'The answer is not JSON.',
        status: response.statusCode,
      );
    }
  }

  /// Sends a JSON request and answers its decoded body.
  Future<Object?> json(
    String method,
    String path, {
    Map<String, Object>? query,
    Object? body,
    bool authed = true,
    bool retrySafe = false,
    String? idempotencyKey,
  }) async {
    final target = uri(path, query);
    final response = await execute(
      () => jsonRequest(method, target, body),
      authed: authed,
      retrySafe: retrySafe,
      idempotencyKey: idempotencyKey,
    );
    return decodeBody(response);
  }

  @override
  Future<Object?> call({
    required String method,
    required String path,
    Map<String, String> pathParams = const {},
    Map<String, String> query = const {},
    JsonObject? body,
    required bool bodyHasIdempotencyKey,
  }) {
    final write = method != 'GET';
    final key = write ? _newKey() : null;
    final payload = body != null &&
            bodyHasIdempotencyKey &&
            key != null &&
            !body.containsKey('idempotencyKey')
        ? {...body, 'idempotencyKey': key}
        : body;
    return json(
      method,
      fillPath(path, pathParams),
      query: query.isEmpty ? null : query,
      body: payload,
      retrySafe: !write || bodyHasIdempotencyKey,
      idempotencyKey: key,
    );
  }
}

/// `/items/{id}` with `{'id': 'a b'}` becomes `/items/a%20b`; a missing value is a caller bug.
String fillPath(String template, Map<String, String> params) =>
    template.replaceAllMapped(RegExp(r'\{([^}]+)\}'), (m) {
      final value = params[m[1]];
      if (value == null)
        throw ArgumentError('The path $template needs "${m[1]}".');
      return Uri.encodeComponent(value);
    });

/// The exception for a non-2xx answer.
PluggieException errorFor(
  int status,
  String body,
  Map<String, String> headers,
) {
  var code = 'E_HTTP_$status';
  var message = 'The request failed with HTTP $status.';
  var issues = const <Object?>[];
  var details = const <String, Object?>{};
  try {
    final parsed = jsonDecode(body);
    if (parsed is Map<String, Object?>) {
      final c = parsed['code'];
      final m = parsed['error'];
      final i = parsed['issues'];
      final d = parsed['details'];
      if (c is String) code = c;
      if (m is String) message = m;
      if (i is List<Object?>) issues = i;
      if (d is Map<String, Object?>) details = d;
    }
  } on FormatException {
    // Not JSON (a proxy page): the generic code and message stand.
  }
  final seconds = int.tryParse(headers['retry-after'] ?? '');
  return PluggieException.fromStatus(
    status: status,
    code: code,
    message: message,
    issues: issues,
    details: details,
    requestId: headers['x-request-id'],
    retryAfter: seconds == null ? null : Duration(seconds: seconds),
  );
}

String _uuid() {
  final random = Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  String hex(int from, int to) => bytes
      .sublist(from, to)
      .map((b) => b.toRadixString(16).padLeft(2, '0'))
      .join();
  return '${hex(0, 4)}-${hex(4, 6)}-${hex(6, 8)}-${hex(8, 10)}-${hex(10, 16)}';
}

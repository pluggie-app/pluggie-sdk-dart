/// The entry point: one client per app and environment.
library;

import 'package:http/http.dart' as http;

import 'api.dart';
import 'auth.dart';
import 'changes.dart';
import 'collection.dart';
import 'generated/services.dart';
import 'json.dart';
import 'push.dart';
import 'storage.dart';

/// Talks to one environment of a Pluggie app.
///
/// ```dart
/// final pluggie = PluggieClient(
///   url: 'https://api.example.com',
///   environment: 'production',
///   publishableKey: 'plg_pk_...',
/// );
/// ```
final class PluggieClient {
  /// Creates a client.
  ///
  /// [url] is your Pluggie gateway; [environment] is the environment's slug; [publishableKey]
  /// is a `plg_pk_` key, which is safe to ship in an app. [storage] keeps the session between
  /// runs (memory by default). Pass [httpClient] to share a connection pool or to test.
  factory PluggieClient({
    required String url,
    required String environment,
    required String publishableKey,
    SessionStorage? storage,
    http.Client? httpClient,
    int maxRetries = 2,
    Duration timeout = const Duration(seconds: 30),
    Seams seams = const Seams(),
  }) {
    final uri = Uri.tryParse(url);
    if (uri == null ||
        !uri.hasScheme ||
        uri.host.isEmpty ||
        !uri.scheme.startsWith('http')) {
      throw ArgumentError.value(
        url,
        'url',
        'must be an http(s) URL such as https://api.example.com',
      );
    }
    if (environment.isEmpty) {
      throw ArgumentError.value(
        environment,
        'environment',
        'must not be empty',
      );
    }
    if (!publishableKey.startsWith('plg_pk_')) {
      throw ArgumentError.value(
        'a key starting "${publishableKey.length < 7 ? publishableKey : publishableKey.substring(0, 7)}"',
        'publishableKey',
        publishableKey.startsWith('plg_')
            ? 'must be a publishable key (plg_pk_...). Secret keys never belong in an app: '
                'create a publishable key in the admin.'
            : 'must be a publishable key (plg_pk_...).',
      );
    }
    if (maxRetries < 0)
      throw ArgumentError.value(
        maxRetries,
        'maxRetries',
        'must not be negative',
      );
    final owned = httpClient == null;
    final core = ApiCore(
      baseUrl: url,
      publishableKey: publishableKey,
      client: httpClient ?? http.Client(),
      maxRetries: maxRetries,
      timeout: timeout,
      seams: seams,
    );
    return PluggieClient._(
      core,
      Auth(
        core: core,
        environment: environment,
        storage: storage ?? MemorySessionStorage(),
        now: seams.now,
      ),
      closeHttp: owned,
    );
  }

  PluggieClient._(this._core, this.auth, {required bool closeHttp})
      : push = Push(_core),
        services = Services(_core),
        _closeHttp = closeHttp;

  final ApiCore _core;
  final bool _closeHttp;

  /// Sign-up, sign-in and the session.
  final Auth auth;

  /// Push notification devices.
  final Push push;

  /// The service operations an app may call as a signed-in user (chat, subscriptions, ...).
  final Services services;

  /// The entries of [name] as JSON maps.
  Collection<JsonObject> collection(String name) =>
      collectionOf(name, (json) => json);

  /// The entries of [name], decoded by [fromJson].
  Collection<T> collectionOf<T>(
    String name,
    T Function(JsonObject json) fromJson,
  ) {
    if (name.isEmpty)
      throw ArgumentError.value(name, 'name', 'must not be empty');
    return Collection<T>(_core, name, fromJson);
  }

  /// Changes to any of [collections] (all when empty), as JSON maps.
  Stream<Change<JsonObject>> subscribe({
    List<String> collections = const [],
    String? since,
  }) =>
      streamChanges(
        _core,
        collections: collections,
        decode: (json) => json,
        since: since,
      );

  /// Releases the client's resources; the HTTP client is closed only when the SDK made it.
  Future<void> close() async {
    await auth.close();
    if (_closeHttp) _core.client.close();
  }
}

# pluggie

Dart and Flutter client for [Pluggie](https://pluggie.app) apps: sign-in, collections, live
changes, push registration and the app-facing service operations. Pure Dart, null-safe, no Flutter
dependency, built on `package:http`.

## Quickstart (5 minutes)

The package is not on pub.dev yet, so depend on a tag of this repository:

```yaml
dependencies:
  pluggie:
    git:
      url: https://github.com/pluggie-app/pluggie-sdk-dart.git
      ref: v0.1.0
```

Create a **publishable key** (`plg_pk_...`) for your environment in the admin. It is safe to ship in
an app. The client refuses any other key.

```dart
import 'package:pluggie/pluggie.dart';

final pluggie = PluggieClient(
  url: 'https://api.example.com',   // your Pluggie gateway
  environment: 'production',
  publishableKey: 'plg_pk_...',
);
```

### Sign in

```dart
await pluggie.auth.restore(); // picks up a saved session

final result = await pluggie.auth.signIn(email: 'ada@example.com', password: '...');
switch (result) {
  case SignedIn(:final user):
    print('Hello ${user.name}');
  case MfaRequired(:final mfaToken):
    await pluggie.auth.completeMfa(mfaToken: mfaToken, code: '123456');
}

pluggie.auth.onChange.listen((user) => print(user?.email ?? 'signed out'));
```

`signUp` answers `VerificationSent` when an email code is needed: finish with `confirmSignUp`.
Access tokens refresh before they expire and once after a 401.

### Collections

```dart
final posts = pluggie.collection('posts');

final page = await posts.list(ListQuery(
  limit: 20,
  sort: [Sort('createdAt', descending: true)],
  filters: [Filter.eq('status', 'live'), Filter('views', FilterOp.gte, 10)],
));
final id = await posts.create({'title': 'Hello'});
await posts.update(id, {'title': 'Hello again'});
await posts.delete(id);

// Typed entries.
final typed = pluggie.collectionOf('posts', Post.fromJson);

// Live changes; cancel the subscription to close the connection.
final sub = posts.subscribe().listen((c) => print('${c.kind.name} ${c.id}'));

// Files.
final file = await posts.upload(bytes, filename: 'cover.png',
    contentType: 'image/png', field: 'cover', entryId: id);
```

### Push

```dart
await pluggie.push.register(token: fcmToken, platform: PushPlatform.android);
await pluggie.push.unregister(token: fcmToken);
```

### Service operations

The operations an app may call as a user are generated from the platform's OpenAPI document:

```dart
final answer = await pluggie.services.ai.agents.ask(
  AiAgentsAskRequest(agent: 'support', question: 'How do I reset my password?'),
);
await pluggie.services.analytics.track(
  AnalyticsTrackRequest(events: [AnalyticsTrackRequestEventsItem(name: 'view')]),
);
```

### Flutter: keep the session

`MemorySessionStorage` is the default. Implement `SessionStorage` over secure storage so users stay
signed in. The saved text holds tokens, so never write it to plain preferences.

```dart
class SecureStorage implements SessionStorage {
  final _s = const FlutterSecureStorage();
  @override Future<String?> read() => _s.read(key: 'pluggie');
  @override Future<void> write(String value) => _s.write(key: 'pluggie', value: value);
  @override Future<void> delete() => _s.delete(key: 'pluggie');
}
```

### Server (Dart)

The same client works in a Dart server or script; pass `httpClient:` to share a connection pool.
Never put a secret key (`plg_sk_...`) in a client app.

## Errors

Every failure is a `PluggieException` with `status`, `code`, `message`, `issues`, `details` and
`requestId`: `ValidationException` (400, 422), `AuthException` (401), `PlanException` (402),
`ForbiddenException` (403), `NotFoundException` (404), `ConflictException` (409),
`RateLimitException` (429, with `retryAfter`), `ServerException` (5xx) and `NetworkException`
(no answer).

## Retries

429 and 503 repeat up to `maxRetries` (default 2) with jittered backoff, honouring `Retry-After`.
A dropped connection, 502 or 504 repeats only for reads and for calls that carry an idempotency
key. Writes send an `Idempotency-Key` header that is kept across retries. Each attempt times out
after `timeout` (default 30 s).

## Development

```sh
sh tool/check.sh                      # analysis, format, tests and generated code
dart run tool/generate.dart           # rebuild lib/src/generated
```

`openapi/pluggie.openapi.json` is Pluggie's API, pinned. The generator (`tool/generate.dart`) reads
it and emits models and operations for the operations marked `x-pluggie-for-narrowed-tokens`: those
an app may call as its signed-in user. To follow a newer API, replace that file and run the generator.
We run the checks on our own machines, so a pull request shows no checks here.

## License

MIT

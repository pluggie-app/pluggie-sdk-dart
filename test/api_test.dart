import 'dart:async';

import 'package:http/http.dart' as http;
import 'package:pluggie/pluggie.dart';
import 'package:pluggie/src/api.dart';
import 'package:test/test.dart';

import 'support.dart';

void main() {
  group('retry rules', () {
    test('429 and 503 always retry', () {
      expect(shouldRetry(429, safe: false), isTrue);
      expect(shouldRetry(503, safe: false), isTrue);
    });
    test('a dropped connection, 502 and 504 retry only when safe', () {
      for (final status in [0, 502, 504]) {
        expect(shouldRetry(status, safe: false), isFalse, reason: '$status');
        expect(shouldRetry(status, safe: true), isTrue, reason: '$status');
      }
    });
    test('other failures never retry', () {
      expect(shouldRetry(400, safe: true), isFalse);
      expect(shouldRetry(500, safe: true), isFalse);
    });
    test('backoff grows, is capped and honours Retry-After up to 60s', () {
      expect(retryDelay(0, null, 1), const Duration(milliseconds: 250));
      expect(retryDelay(1, null, 1), const Duration(milliseconds: 500));
      expect(retryDelay(20, null, 1), const Duration(milliseconds: 8000));
      expect(retryDelay(0, null, 0), Duration.zero);
      expect(
        retryDelay(0, const Duration(seconds: 3), 0),
        const Duration(seconds: 3),
      );
      expect(
        retryDelay(0, const Duration(minutes: 5), 0),
        const Duration(seconds: 60),
      );
    });
  });

  group('requests', () {
    test(
      'send the publishable key and no user token when signed out',
      () async {
        final server = FakeServer([
          const Reply(200, {'data': <Object?>[], 'hasMore': false}),
        ]);
        await clientFor(server).collection('posts').list();
        final sent = server.sent.single;
        expect(sent.headers['authorization'], 'Bearer $key');
        expect(sent.headers.containsKey('x-user-token'), isFalse);
        expect(sent.url.toString(), '$base/api/v1/posts');
      },
    );

    test('send the user token once signed in', () async {
      final server = FakeServer();
      final client = clientFor(server);
      await signIn(client, server);
      server.enqueue(const Reply(200, {'data': <Object?>[], 'hasMore': false}));
      await client.collection('posts').list();
      expect(server.sent.last.headers['x-user-token'], 'access-1');
    });

    test('a retry of a write keeps one idempotency key', () async {
      final server = FakeServer([
        const Reply(503),
        const Reply(201, {'id': 'e1'}),
      ]);
      final id =
          await clientFor(server).collection('posts').create({'title': 'x'});
      expect(id, 'e1');
      final keys = server.sent.map((s) => s.headers['idempotency-key']).toSet();
      expect(keys, {'key-1'});
      expect(server.sleeps, hasLength(1));
    });

    test('Retry-After on a 429 sets the wait', () async {
      final server = FakeServer([
        const Reply(
          429,
          {'error': 'slow down', 'code': 'E_RATE'},
          {'retry-after': '7'},
        ),
        const Reply(200, {'data': <Object?>[], 'hasMore': false}),
      ]);
      await clientFor(server, random: () => 0).collection('posts').list();
      expect(server.sleeps.single, const Duration(seconds: 7));
    });

    test('gives up after maxRetries and throws the last error', () async {
      final server = FakeServer([
        const Reply(503),
        const Reply(503),
        const Reply(503),
      ]);
      await expectLater(
        clientFor(server).collection('posts').list(),
        throwsA(isA<ServerException>()),
      );
      expect(server.sent, hasLength(3));
    });

    test('maxRetries 0 never retries', () async {
      final server = FakeServer([const Reply(503)]);
      await expectLater(
        clientFor(server, maxRetries: 0).collection('posts').list(),
        throwsA(isA<ServerException>()),
      );
      expect(server.sent, hasLength(1));
    });

    test('a dropped connection retries a read but not a write', () async {
      final read = FakeServer([
        http.ClientException('reset'),
        const Reply(200, {'data': <Object?>[], 'hasMore': false}),
      ]);
      await clientFor(read).collection('posts').list();
      expect(read.sent, hasLength(2));

      final write = FakeServer([http.ClientException('reset')]);
      await expectLater(
        clientFor(write).collection('posts').create({'a': 1}),
        throwsA(isA<NetworkException>()),
      );
      expect(write.sent, hasLength(1));
    });

    test('a timeout is a NetworkException', () async {
      final server = FakeServer([TimeoutException('slow')]);
      await expectLater(
        clientFor(server, maxRetries: 0).collection('posts').list(),
        throwsA(
          isA<NetworkException>().having(
            (e) => e.message,
            'message',
            contains('timed out'),
          ),
        ),
      );
    });

    test('a non-JSON success answer is a ResponseFormatException', () async {
      final server = FakeServer([const Reply(200, '<html>')]);
      await expectLater(
        clientFor(server).collection('posts').list(),
        throwsA(isA<ResponseFormatException>()),
      );
    });
  });

  group('errors', () {
    final cases = <int, Matcher>{
      400: isA<ValidationException>(),
      422: isA<ValidationException>(),
      401: isA<AuthException>(),
      402: isA<PlanException>(),
      403: isA<ForbiddenException>(),
      404: isA<NotFoundException>(),
      409: isA<ConflictException>(),
      429: isA<RateLimitException>(),
      500: isA<ServerException>(),
      418: isA<PluggieException>(),
    };
    cases.forEach((status, matcher) {
      test('$status maps to its class', () async {
        final server = FakeServer([
          Reply(
            status,
            {
              'error': 'nope',
              'code': 'E_X',
              'issues': ['i'],
              'details': {'a': 1},
            },
            {'x-request-id': 'r1'},
          ),
        ]);
        await expectLater(
          clientFor(server, maxRetries: 0).collection('posts').get('a'),
          throwsA(
            allOf(
              matcher,
              isA<PluggieException>()
                  .having((e) => e.status, 'status', status)
                  .having((e) => e.code, 'code', 'E_X')
                  .having((e) => e.message, 'message', 'nope')
                  .having((e) => e.requestId, 'requestId', 'r1')
                  .having((e) => e.issues, 'issues', ['i']).having(
                      (e) => e.details, 'details', {'a': 1}),
            ),
          ),
        );
      });
    });

    test('a body that is not JSON still gives a usable error', () async {
      final server = FakeServer([const Reply(502, 'bad gateway')]);
      await expectLater(
        clientFor(server, maxRetries: 0).collection('posts').get('a'),
        throwsA(
          isA<ServerException>().having((e) => e.code, 'code', 'E_HTTP_502'),
        ),
      );
    });

    test('toString names the class, code and status', () {
      final e = PluggieException.fromStatus(
        status: 404,
        code: 'E_NF',
        message: 'gone',
      );
      expect(e.toString(), 'NotFoundException(E_NF, status 404): gone');
    });
  });

  group('401 handling', () {
    test('refreshes once and repeats the call', () async {
      final server = FakeServer();
      final client = clientFor(server);
      await signIn(client, server);
      server.enqueue(
        const Reply(401, {'error': 'expired', 'code': 'E_AUTH_EXPIRED'}),
      );
      server.enqueue(
        Reply(200, signedInJson(access: 'access-2', refresh: 'refresh-2')),
      );
      server.enqueue(const Reply(200, {'data': <Object?>[], 'hasMore': false}));
      await client.collection('posts').list();
      expect(server.sent.last.headers['x-user-token'], 'access-2');
      expect(server.sent[2].path, endsWith('/refresh'));
    });

    test('signs out when the refresh is refused', () async {
      final server = FakeServer();
      final client = clientFor(server);
      await signIn(client, server);
      final changes = <User?>[];
      client.auth.onChange.listen(changes.add);
      server.enqueue(
        const Reply(401, {'error': 'expired', 'code': 'E_AUTH_EXPIRED'}),
      );
      server.enqueue(
        const Reply(401, {'error': 'revoked', 'code': 'E_AUTH_REVOKED'}),
      );
      await expectLater(
        client.collection('posts').list(),
        throwsA(isA<AuthException>()),
      );
      await Future<void>.delayed(Duration.zero);
      expect(client.auth.user, isNull);
      expect(changes, [null]);
    });

    test('a 401 that survives a refresh drops the session', () async {
      final server = FakeServer();
      final client = clientFor(server);
      await signIn(client, server);
      server.enqueue(const Reply(401, {'error': 'x', 'code': 'E_AUTH_X'}));
      server.enqueue(Reply(200, signedInJson(access: 'access-2')));
      server.enqueue(const Reply(401, {'error': 'x', 'code': 'E_AUTH_X'}));
      await expectLater(
        client.collection('posts').list(),
        throwsA(isA<AuthException>()),
      );
      expect(client.auth.user, isNull);
    });

    test('a 401 with no session is thrown as is', () async {
      final server = FakeServer([
        const Reply(401, {'error': 'x', 'code': 'E_AUTH_NO_KEY'}),
      ]);
      await expectLater(
        clientFor(server).collection('posts').list(),
        throwsA(
          isA<AuthException>().having((e) => e.code, 'code', 'E_AUTH_NO_KEY'),
        ),
      );
      expect(server.sent, hasLength(1));
    });
  });

  group('fillPath', () {
    test(
      'encodes values',
      () => expect(fillPath('/a/{id}', {'id': 'x y'}), '/a/x%20y'),
    );
    test('throws on a missing value', () {
      expect(() => fillPath('/a/{id}', {}), throwsArgumentError);
    });
  });
}

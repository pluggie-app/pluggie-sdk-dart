import 'dart:convert';

import 'package:pluggie/pluggie.dart';
import 'package:test/test.dart';

import 'support.dart';

void main() {
  setUp(() => clock = DateTime.utc(2030, 1, 1, 12));

  group('signUp', () {
    test('answers VerificationSent and posts the fields', () async {
      final server = FakeServer([
        const Reply(201, {
          'status': 'verification_sent',
          'verificationId': 'v1',
          'email': 'a@example.com',
        }),
      ]);
      final result = await clientFor(server).auth.signUp(
            email: 'a@example.com',
            password: 'pw',
            name: 'Ada',
            birthDate: DateTime.utc(1990, 5, 6),
          );
      expect(
        result,
        isA<VerificationSent>().having((r) => r.verificationId, 'id', 'v1'),
      );
      final sent = server.sent.single;
      expect(sent.path, '/api/v1/_svc/auth/id/production/sign-up');
      expect(sent.json, {
        'email': 'a@example.com',
        'password': 'pw',
        'name': 'Ada',
        'birthDate': '1990-05-06',
      });
      expect(sent.headers.containsKey('authorization'), isFalse);
    });

    test('can sign in at once, or ask for MFA', () async {
      final server = FakeServer([
        Reply(201, signedInJson()),
        const Reply(200, {
          'status': 'mfa_required',
          'mfaToken': 'm',
          'expiresAt': '2030-01-01T12:05:00.000Z',
        }),
      ]);
      final client = clientFor(server);
      expect(
        await client.auth.signUp(email: 'a@example.com', password: 'pw'),
        isA<SignedIn>(),
      );
      expect(
        await client.auth.signUp(email: 'b@example.com', password: 'pw'),
        isA<MfaRequired>(),
      );
    });

    test('confirmSignUp signs in', () async {
      final server = FakeServer([Reply(200, signedInJson())]);
      final result = await clientFor(server)
          .auth
          .confirmSignUp(verificationId: 'v1', code: '123456');
      expect(result, isA<SignedIn>());
      expect(server.sent.single.json, {
        'verificationId': 'v1',
        'code': '123456',
      });
    });
  });

  group('signIn', () {
    test('keeps the session, sets the user and emits it', () async {
      final server = FakeServer([Reply(200, signedInJson())]);
      final client = clientFor(server);
      final seen = <User?>[];
      client.auth.onChange.listen(seen.add);
      final result = await client.auth.signIn(
        email: 'a@example.com',
        password: 'pw',
      );
      await Future<void>.delayed(Duration.zero);
      expect(result, isA<SignedIn>());
      final user = (result as SignedIn).user;
      expect(user.email, 'a@example.com');
      expect(user.providers, ['password']);
      expect(user.name, 'Ada');
      expect(client.auth.user?.id, 'u1');
      expect(
        client.auth.session?.accessExpiresAt,
        clock.add(const Duration(seconds: 600)),
      );
      expect(seen.single?.id, 'u1');
    });

    test('MFA: completeMfa finishes the sign-in', () async {
      final server = FakeServer([
        const Reply(200, {
          'status': 'mfa_required',
          'mfaToken': 'm1',
          'expiresAt': '2030-01-01T12:05:00.000Z',
        }),
        Reply(200, signedInJson()),
      ]);
      final client = clientFor(server);
      final first = await client.auth.signIn(
        email: 'a@example.com',
        password: 'pw',
      );
      expect(
        first,
        isA<MfaRequired>().having((m) => m.mfaToken, 'token', 'm1'),
      );
      final done = await client.auth.completeMfa(
        mfaToken: 'm1',
        code: '000000',
      );
      expect(done.user.id, 'u1');
      expect(server.sent.last.json, {'mfaToken': 'm1', 'code': '000000'});
    });

    test('completeMfa that is asked for MFA again fails', () async {
      final server = FakeServer([
        const Reply(200, {
          'status': 'mfa_required',
          'mfaToken': 'm',
          'expiresAt': '2030-01-01T12:05:00.000Z',
        }),
      ]);
      await expectLater(
        clientFor(server).auth.completeMfa(mfaToken: 'm', code: '1'),
        throwsA(isA<ResponseFormatException>()),
      );
    });

    test(
      'a wrong password is an AuthException with the service code',
      () async {
        final server = FakeServer([
          const Reply(401, {
            'error': 'Wrong email or password.',
            'code': 'E_AUTH_INVALID_CREDENTIALS',
          }),
        ]);
        final client = clientFor(server);
        await expectLater(
          client.auth.signIn(email: 'a@example.com', password: 'x'),
          throwsA(
            isA<AuthException>().having(
              (e) => e.code,
              'code',
              'E_AUTH_INVALID_CREDENTIALS',
            ),
          ),
        );
        expect(
          server.sent,
          hasLength(1),
          reason: 'auth calls are not retried or refreshed',
        );
      },
    );

    test('an unknown status is a ResponseFormatException', () async {
      final server = FakeServer([
        const Reply(200, {'status': 'weird'}),
      ]);
      await expectLater(
        clientFor(server).auth.signIn(email: 'a@example.com', password: 'x'),
        throwsA(isA<ResponseFormatException>()),
      );
    });

    test('a malformed user is a ResponseFormatException', () async {
      final bad = signedInJson()..['user'] = {'id': 1};
      final server = FakeServer([Reply(200, bad)]);
      await expectLater(
        clientFor(server).auth.signIn(email: 'a@example.com', password: 'x'),
        throwsA(isA<ResponseFormatException>()),
      );
    });
  });

  group('refresh', () {
    test(
      'an access token about to expire is refreshed before the call',
      () async {
        final server = FakeServer();
        final client = clientFor(server);
        await signIn(client, server, expiresIn: 600);
        clock = clock.add(const Duration(seconds: 590));
        server.enqueue(
          Reply(200, signedInJson(access: 'access-2', refresh: 'refresh-2')),
        );
        server.enqueue(
          const Reply(200, {'data': <Object?>[], 'hasMore': false}),
        );
        await client.collection('posts').list();
        expect(server.sent[1].path, endsWith('/refresh'));
        expect(server.sent[1].json, {'refreshToken': 'refresh-1'});
        expect(server.sent[2].headers['x-user-token'], 'access-2');
      },
    );

    test('an unexpired token is not refreshed', () async {
      final server = FakeServer();
      final client = clientFor(server);
      await signIn(client, server);
      server.enqueue(const Reply(200, {'data': <Object?>[], 'hasMore': false}));
      await client.collection('posts').list();
      expect(server.sent, hasLength(2));
    });

    test('calls made together share one refresh', () async {
      final server = FakeServer();
      final client = clientFor(server);
      await signIn(client, server, expiresIn: 10);
      server.enqueue(Reply(200, signedInJson(access: 'access-2')));
      server.enqueue(const Reply(200, {'data': <Object?>[], 'hasMore': false}));
      server.enqueue(const Reply(200, {'data': <Object?>[], 'hasMore': false}));
      final posts = client.collection('posts');
      await Future.wait([posts.list(), posts.list()]);
      expect(
        server.sent.where((s) => s.path.endsWith('/refresh')),
        hasLength(1),
      );
    });

    test('with no session it throws a signed-out AuthException', () async {
      await expectLater(
        clientFor(FakeServer()).auth.refresh(),
        throwsA(
          isA<AuthException>().having(
            (e) => e.code,
            'code',
            'E_AUTH_SIGNED_OUT',
          ),
        ),
      );
    });

    test(
        'a refused refresh while preparing a call signs out and sends the call without a user',
        () async {
      final server = FakeServer();
      final client = clientFor(server);
      await signIn(client, server, expiresIn: 5);
      server.enqueue(
        const Reply(401, {'error': 'revoked', 'code': 'E_AUTH_REVOKED'}),
      );
      server.enqueue(const Reply(200, {'data': <Object?>[], 'hasMore': false}));
      await client.collection('posts').list();
      expect(client.auth.user, isNull);
      expect(server.sent.last.headers.containsKey('x-user-token'), isFalse);
    });

    test(
      'a network failure while refreshing is thrown, and the session stays',
      () async {
        final server = FakeServer();
        final client = clientFor(server, maxRetries: 0);
        await signIn(client, server, expiresIn: 5);
        server.enqueue(Exception('offline'));
        await expectLater(
          client.collection('posts').list(),
          throwsA(isA<NetworkException>()),
        );
        expect(client.auth.user, isNotNull);
      },
    );
  });

  group('signOut', () {
    test('tells the service and forgets the session', () async {
      final storage = MemorySessionStorage();
      final server = FakeServer();
      final client = clientFor(server, storage: storage);
      await signIn(client, server);
      server.enqueue(const Reply(204));
      await client.auth.signOut();
      expect(server.sent.last.json, {'refreshToken': 'refresh-1'});
      expect(client.auth.user, isNull);
      expect(await storage.read(), isNull);
    });

    test('forgets locally even when the service cannot be reached', () async {
      final server = FakeServer();
      final client = clientFor(server, maxRetries: 0);
      await signIn(client, server);
      server.enqueue(Exception('offline'));
      await expectLater(
        client.auth.signOut(),
        throwsA(isA<NetworkException>()),
      );
      expect(client.auth.user, isNull);
    });

    test('with nobody signed in it does nothing', () async {
      final server = FakeServer();
      await clientFor(server).auth.signOut();
      expect(server.sent, isEmpty);
    });
  });

  group('storage', () {
    test('a new client restores the saved session', () async {
      final storage = MemorySessionStorage();
      final first = FakeServer();
      await signIn(clientFor(first, storage: storage), first);

      final second = FakeServer([
        const Reply(200, {'data': <Object?>[], 'hasMore': false}),
      ]);
      final client = clientFor(second, storage: storage);
      expect((await client.auth.restore())?.id, 'u1');
      await client.collection('posts').list();
      expect(second.sent.single.headers['x-user-token'], 'access-1');
    });

    test('calls restore by themselves', () async {
      final storage = MemorySessionStorage();
      final first = FakeServer();
      await signIn(clientFor(first, storage: storage), first);
      final second = FakeServer([
        const Reply(200, {'data': <Object?>[], 'hasMore': false}),
      ]);
      await clientFor(second, storage: storage).collection('posts').list();
      expect(second.sent.single.headers['x-user-token'], 'access-1');
    });

    test('a corrupt or expired save is dropped', () async {
      for (final saved in ['not json', '{"accessToken":1}']) {
        final storage = MemorySessionStorage();
        await storage.write(saved);
        expect(
          await clientFor(FakeServer(), storage: storage).auth.restore(),
          isNull,
        );
        expect(await storage.read(), isNull);
      }
      final storage = MemorySessionStorage();
      final server = FakeServer();
      await signIn(clientFor(server, storage: storage), server);
      clock = DateTime.utc(2031);
      expect(
        await clientFor(FakeServer(), storage: storage).auth.restore(),
        isNull,
      );
      expect(await storage.read(), isNull);
    });

    test('the saved text is JSON of the session', () async {
      final storage = MemorySessionStorage();
      final server = FakeServer();
      await signIn(clientFor(server, storage: storage), server);
      final saved = jsonDecode((await storage.read())!) as Map<String, Object?>;
      expect(saved['refreshToken'], 'refresh-1');
    });
  });
}

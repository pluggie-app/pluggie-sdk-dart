import 'package:pluggie/pluggie.dart';
import 'package:test/test.dart';

import 'support.dart';

void main() {
  group('PluggieClient', () {
    PluggieClient make({
      String url = base,
      String environment = 'production',
      String publishableKey = key,
    }) =>
        PluggieClient(
          url: url,
          environment: environment,
          publishableKey: publishableKey,
        );

    test('refuses a key that is not plg_pk_', () {
      expect(
        () => make(publishableKey: 'plg_sk_abc'),
        throwsA(
          isA<ArgumentError>().having(
            (e) => e.toString(),
            'text',
            contains('Secret keys never belong'),
          ),
        ),
      );
      expect(() => make(publishableKey: 'abc'), throwsArgumentError);
      expect(() => make(publishableKey: ''), throwsArgumentError);
    });

    test('never prints the key it refused', () {
      try {
        make(publishableKey: 'plg_sk_SECRETVALUE');
        fail('should throw');
      } on ArgumentError catch (e) {
        expect(e.toString(), isNot(contains('SECRETVALUE')));
      }
    });

    test('refuses a bad url or environment', () {
      expect(() => make(url: 'nope'), throwsArgumentError);
      expect(() => make(url: 'ftp://x.example.com'), throwsArgumentError);
      expect(() => make(environment: ''), throwsArgumentError);
    });

    test('refuses negative retries', () {
      expect(
        () => PluggieClient(
          url: base,
          environment: 'e',
          publishableKey: key,
          maxRetries: -1,
        ),
        throwsArgumentError,
      );
    });

    test('a trailing slash on the url is fine', () async {
      final server = FakeServer([
        const Reply(200, {'data': <Object?>[], 'hasMore': false}),
      ]);
      final client = PluggieClient(
        url: '$base//',
        environment: 'e',
        publishableKey: key,
        httpClient: server.client,
      );
      await client.collection('posts').list();
      expect(server.sent.single.url.toString(), '$base/api/v1/posts');
    });

    test('close works with its own and a given http client', () async {
      await make().close();
      await clientFor(FakeServer()).close();
    });
  });

  group('push', () {
    test('register and unregister post the token', () async {
      final server = FakeServer([const Reply(204), const Reply(204)]);
      final client = clientFor(server);
      await client.push.register(token: 'tok', platform: PushPlatform.android);
      await client.push.unregister(token: 'tok');
      expect(server.sent[0].path, '/api/v1/_svc/notify/me/devices');
      expect(server.sent[0].json, {'token': 'tok', 'platform': 'android'});
      expect(server.sent[1].path, '/api/v1/_svc/notify/me/devices/unregister');
      expect(server.sent[1].json, {'token': 'tok'});
    });

    test('an empty token is an ArgumentError', () {
      final client = clientFor(FakeServer());
      expect(
        () => client.push.register(token: '', platform: PushPlatform.ios),
        throwsArgumentError,
      );
      expect(() => client.push.unregister(token: ''), throwsArgumentError);
    });

    test('without a session the service answers 401', () async {
      final server = FakeServer([
        const Reply(401, {
          'error': 'Sign in first.',
          'code': 'E_AUTH_REQUIRED',
        }),
      ]);
      await expectLater(
        clientFor(server).push.register(token: 't', platform: PushPlatform.web),
        throwsA(isA<AuthException>()),
      );
    });
  });

  group('services', () {
    test(
      'a generated operation posts its body and decodes the answer',
      () async {
        final server = FakeServer([
          const Reply(200, {
            'ids': ['e1', 'e2'],
          }),
        ]);
        final res = await clientFor(server).services.analytics.track(
              const AnalyticsTrackRequest(
                events: [
                  AnalyticsTrackRequestEventsItem(name: 'view', value: 2)
                ],
              ),
            );
        expect(res.ids, ['e1', 'e2']);
        final sent = server.sent.single;
        expect(sent.path, '/api/v1/_svc/analytics/track');
        expect(sent.json, {
          'events': [
            {'name': 'view', 'value': 2},
          ],
        });
        expect(sent.headers['idempotency-key'], 'key-1');
        expect(sent.headers['authorization'], 'Bearer $key');
      },
    );

    test('an answer of the wrong shape is a ResponseFormatException', () async {
      final server = FakeServer([
        const Reply(200, {'ids': 'nope'}),
      ]);
      await expectLater(
        clientFor(server)
            .services
            .analytics
            .track(const AnalyticsTrackRequest(events: [])),
        throwsA(isA<ResponseFormatException>()),
      );
    });

    test(
      'an operation with path params fills them and sends the user token',
      () async {
        final server = FakeServer();
        final client = clientFor(server);
        await signIn(client, server);
        server.enqueue(const Reply(200, {}));
        final call = client.services.ai.agents.ask(
          const AiAgentsAskRequest(agent: 'my agent', question: 'hi'),
        );
        await call.then<void>((_) {}, onError: (Object _) {});
        expect(server.sent.last.path, '/api/v1/_svc/ai/agents/my%20agent/ask');
        expect(server.sent.last.headers['x-user-token'], 'access-1');
        expect(server.sent.last.json, containsPair('question', 'hi'));
      },
    );
  });

  group('SessionStorage', () {
    test('memory storage round-trips', () async {
      final s = MemorySessionStorage();
      expect(await s.read(), isNull);
      await s.write('x');
      expect(await s.read(), 'x');
      await s.delete();
      expect(await s.read(), isNull);
    });
  });

  group('query', () {
    test('FilterOp wire names', () {
      expect(FilterOp.inList.wire, 'in');
      expect(FilterOp.notIn.wire, 'nin');
      expect(FilterOp.neOrUnset.wire, 'neOrUnset');
    });
    test('Sort text', () {
      expect(const Sort('a').text, 'a');
      expect(const Sort('a', descending: true).text, 'a:desc');
    });
  });
}

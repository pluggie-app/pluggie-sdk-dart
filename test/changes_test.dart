import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:pluggie/pluggie.dart';
import 'package:pluggie/src/changes.dart' show parseEvents;
import 'package:test/test.dart';

import 'support.dart';

String change(String cursor, String id, [String kind = 'created']) =>
    'id: $cursor\n'
    'event: change\n'
    'data: ${jsonEncode({
          'cursor': cursor,
          'collection': 'posts',
          'id': id,
          'kind': kind,
          'at': '2030-01-01T12:00:00.000Z',
          'changedFields': ['title'],
          if (kind != 'deleted') 'data': {'id': id, 'title': 'T$id'},
        })}\n\n';

Stream<List<int>> Function() body(String text) => () => sse(text);

void main() {
  test('parseEvents handles comments, multi-line data and CRLF', () async {
    final events = await parseEvents(
      sse(
        ': open\r\n\r\nevent: a\r\ndata: 1\r\ndata: 2\r\n\r\ndata:x\n\nfield-only\n\n',
      ),
    ).toList();
    expect(
      [for (final e in events) (e.name, e.data)],
      [('a', '1\n2'), ('message', 'x')],
    );
  });

  test('a sticky chunk boundary inside a line is joined', () async {
    final text = utf8.encode(change('c1', 'a'));
    final chunks = Stream<List<int>>.fromIterable([
      text.sublist(0, 7),
      text.sublist(7),
    ]);
    expect(await parseEvents(chunks).length, 1);
  });

  group('poll', () {
    test('reads a page', () async {
      final server = FakeServer([
        Reply(200, {
          'changes': [
            {
              'cursor': 'c1',
              'collection': 'posts',
              'id': 'a',
              'kind': 'updated',
              'at': '2030-01-01T12:00:00.000Z',
              'changedFields': ['title'],
              'data': {'id': 'a', 'title': 'T'},
            },
            {
              'cursor': 'c2',
              'collection': 'posts',
              'id': 'b',
              'kind': 'deleted',
              'at': '2030-01-01T12:00:01.000Z',
            },
          ],
          'cursor': 'c2',
          'hasMore': false,
        }),
      ]);
      final page = await clientFor(server)
          .collection('posts')
          .changes(since: 'c0', limit: 50);
      expect(page.cursor, 'c2');
      expect(page.changes.map((c) => c.kind), [
        ChangeKind.updated,
        ChangeKind.deleted,
      ]);
      expect(page.changes.first.data?['title'], 'T');
      expect(page.changes.first.changedFields, ['title']);
      expect(page.changes.last.data, isNull);
      expect(server.sent.single.url.queryParameters, {
        'collections': 'posts',
        'since': 'c0',
        'limit': '50',
      });
    });

    test('an unknown kind is a ResponseFormatException', () async {
      final server = FakeServer([
        const Reply(200, {
          'changes': [
            {
              'cursor': 'c',
              'collection': 'p',
              'id': 'a',
              'kind': 'moved',
              'at': '2030-01-01T12:00:00.000Z',
            },
          ],
          'hasMore': false,
        }),
      ]);
      await expectLater(
        clientFor(server).collection('p').changes(),
        throwsA(isA<ResponseFormatException>()),
      );
    });

    test('a body with no changes list fails', () async {
      final server = FakeServer([
        const Reply(200, {'hasMore': false}),
      ]);
      await expectLater(
        clientFor(server).collection('p').changes(),
        throwsA(isA<ResponseFormatException>()),
      );
    });
  });

  group('subscribe', () {
    test('yields changes and reconnects from the server cursor', () async {
      final server = FakeServer([
        body(
          ': open\n\n${change('c1', 'a')}${change('c2', 'b', 'deleted')}event: cursor\ndata: {"cursor":"c9"}\n\n',
        ),
        body(change('c10', 'c', 'updated')),
      ]);
      final got = await clientFor(server)
          .collection('posts')
          .subscribe()
          .take(3)
          .toList();
      expect(got.map((c) => c.id), ['a', 'b', 'c']);
      expect(got.map((c) => c.kind), [
        ChangeKind.created,
        ChangeKind.deleted,
        ChangeKind.updated,
      ]);
      expect(server.sent[0].url.queryParameters, {'collections': 'posts'});
      expect(server.sent[1].url.queryParameters, {
        'collections': 'posts',
        'since': 'c9',
      });
      expect(server.sent[0].headers['accept'], 'text/event-stream');
    });

    test(
      'reconnects from the last change after a stream that ends with no cursor',
      () async {
        final server = FakeServer([
          body(change('c1', 'a')),
          body(change('c2', 'b')),
        ]);
        final got = await clientFor(server)
            .collection('posts')
            .subscribe(since: 's0')
            .take(2)
            .toList();
        expect(got.map((c) => c.id), ['a', 'b']);
        expect(server.sent[0].url.queryParameters['since'], 's0');
        expect(server.sent[1].url.queryParameters['since'], 'c1');
      },
    );

    test('client-wide subscribe omits the collection filter', () async {
      final server = FakeServer([body(change('c1', 'a'))]);
      await clientFor(server).subscribe().first;
      expect(server.sent.single.url.queryParameters, isEmpty);
    });

    test('retries a failed connection, then gives up', () async {
      final server = FakeServer([Exception('x'), body(change('c1', 'a'))]);
      final first =
          await clientFor(server).collection('posts').subscribe().first;
      expect(first.id, 'a');
      expect(server.sleeps, hasLength(1));

      final dead = FakeServer([Exception('x'), Exception('x'), Exception('x')]);
      await expectLater(
        clientFor(dead).collection('posts').subscribe().toList(),
        throwsA(isA<NetworkException>()),
      );
    });

    test('a connection that drops mid-stream reconnects', () async {
      Stream<List<int>> dropping() async* {
        yield utf8.encode(change('c1', 'a'));
        throw http.ClientException('reset');
      }

      final server = FakeServer([dropping, body(change('c2', 'b'))]);
      final got = await clientFor(server)
          .collection('posts')
          .subscribe()
          .take(2)
          .toList();
      expect(got.map((c) => c.id), ['a', 'b']);
      expect(server.sent[1].url.queryParameters['since'], 'c1');
    });

    test('a stream that keeps dropping with nothing gives up', () async {
      final server = FakeServer([body(''), body(''), body('')]);
      await expectLater(
        clientFor(server).collection('posts').subscribe().toList(),
        throwsA(isA<NetworkException>()),
      );
    });

    test(
      '429 (too many streams) ends the stream with RateLimitException',
      () async {
        final server = FakeServer([
          const Reply(429, {
            'error': 'Too many streams',
            'code': 'E_RATE_LIMITED',
          }),
        ]);
        await expectLater(
          clientFor(server).collection('posts').subscribe().toList(),
          throwsA(isA<RateLimitException>()),
        );
      },
    );

    test('a 401 refreshes once and reopens', () async {
      final server = FakeServer();
      final client = clientFor(server);
      await signIn(client, server);
      server.enqueue(
        const Reply(401, {'error': 'x', 'code': 'E_AUTH_EXPIRED'}),
      );
      server.enqueue(Reply(200, signedInJson(access: 'access-2')));
      server.enqueue(body(change('c1', 'a')));
      await client.collection('posts').subscribe().first;
      expect(server.sent.last.headers['x-user-token'], 'access-2');
    });

    test('a persistent 401 signs out', () async {
      final server = FakeServer();
      final client = clientFor(server);
      await signIn(client, server);
      server.enqueue(
        const Reply(401, {'error': 'x', 'code': 'E_AUTH_EXPIRED'}),
      );
      server.enqueue(Reply(200, signedInJson(access: 'access-2')));
      server.enqueue(
        const Reply(401, {'error': 'x', 'code': 'E_AUTH_EXPIRED'}),
      );
      await expectLater(
        client.collection('posts').subscribe().toList(),
        throwsA(isA<AuthException>()),
      );
      expect(client.auth.user, isNull);
    });

    test('cancelling stops reconnecting', () async {
      final server = FakeServer([
        body(change('c1', 'a')),
        () => StreamController<List<int>>().stream,
      ]);
      final sub =
          clientFor(server).collection('posts').subscribe().listen((_) {});
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await sub.cancel();
      expect(server.sent, hasLength(2));
    });
  });
}

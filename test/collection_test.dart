import 'package:http/http.dart' as http;
import 'package:pluggie/pluggie.dart';
import 'package:test/test.dart';

import 'support.dart';

void main() {
  test('list sends every query part', () async {
    final server = FakeServer([
      const Reply(200, {
        'data': [
          {'id': 'a', 'title': 'A'},
        ],
        'hasMore': true,
        'nextCursor': 'c2',
      }),
    ]);
    final page = await clientFor(server).collection('posts').list(
          ListQuery(
            limit: 10,
            offset: 5,
            cursor: 'c1',
            sort: const [Sort('title'), Sort('createdAt', descending: true)],
            select: const ['title', 'body'],
            expand: const ['author'],
            include: const ['drafts'],
            search: 'hello',
            locale: 'fr',
            filters: [
              const Filter.eq('status', 'live'),
              const Filter('views', FilterOp.gte, 3),
              const Filter.inList('tag', ['a', 'b']),
              const Filter.exists('cover'),
              const Filter('cover2', FilterOp.exists, false),
              Filter('at', FilterOp.lt, DateTime.utc(2030, 1, 2)),
              const Filter('title', FilterOp.notIn, ['x']),
            ],
          ),
        );
    expect(page.data.single['title'], 'A');
    expect(page.hasMore, isTrue);
    expect(page.nextCursor, 'c2');
    expect(server.sent.single.url.queryParameters, {
      'limit': '10',
      'offset': '5',
      'cursor': 'c1',
      'sort': 'title,createdAt:desc',
      'select': 'title,body',
      'expand': 'author',
      'include': 'drafts',
      'q': 'hello',
      'locale': 'fr',
      'status': 'live',
      'views[gte]': '3',
      'tag[in]': 'a,b',
      'cover[exists]': 'true',
      'cover2[exists]': 'false',
      'at[lt]': '2030-01-02T00:00:00.000Z',
      'title[nin]': 'x',
    });
  });

  test('list with no query sends none', () async {
    final server = FakeServer([
      const Reply(200, {'data': <Object?>[], 'hasMore': false}),
    ]);
    final page = await clientFor(server).collection('posts').list();
    expect(server.sent.single.url.query, isEmpty);
    expect(page.nextCursor, isNull);
  });

  test('list rejects a body with no data list', () async {
    final server = FakeServer([
      const Reply(200, {'hasMore': false}),
    ]);
    await expectLater(
      clientFor(server).collection('posts').list(),
      throwsA(isA<ResponseFormatException>()),
    );
  });

  test('listAll follows the cursor and keeps the filters', () async {
    final server = FakeServer([
      const Reply(200, {
        'data': [
          {'id': '1'},
        ],
        'hasMore': true,
        'nextCursor': 'c2',
      }),
      const Reply(200, {
        'data': [
          {'id': '2'},
        ],
        'hasMore': false,
      }),
    ]);
    final ids = await clientFor(server)
        .collection('posts')
        .listAll(
          const ListQuery(limit: 1, offset: 4, filters: [Filter.eq('a', 1)]),
        )
        .map((e) => e['id'])
        .toList();
    expect(ids, ['1', '2']);
    expect(server.sent[1].url.queryParameters, {
      'limit': '1',
      'cursor': 'c2',
      'a': '1',
    });
  });

  test('typed collections decode entries', () async {
    final server = FakeServer([
      const Reply(200, {
        'data': {'id': 'a', 'title': 'A'},
      }),
    ]);
    final post = await clientFor(server)
        .collectionOf(
          'posts',
          (json) => (json['id']! as String, json['title']! as String),
        )
        .get('a', select: ['title'], expand: ['author'], locale: 'de');
    expect(post, ('a', 'A'));
    expect(server.sent.single.url.queryParameters, {
      'select': 'title',
      'expand': 'author',
      'locale': 'de',
    });
    expect(server.sent.single.path, '/api/v1/posts/a');
  });

  test('get encodes the id and rejects an empty one', () async {
    final server = FakeServer([
      const Reply(200, {
        'data': {'id': 'a b'},
      }),
    ]);
    final posts = clientFor(server).collection('posts');
    await posts.get('a b');
    expect(server.sent.single.url.path, '/api/v1/posts/a%20b');
    expect(() => posts.get(''), throwsArgumentError);
  });

  test('get answers NotFoundException for 404', () async {
    final server = FakeServer([
      const Reply(404, {'error': 'No such entry.', 'code': 'E_NOT_FOUND'}),
    ]);
    await expectLater(
      clientFor(server).collection('posts').get('x'),
      throwsA(isA<NotFoundException>()),
    );
  });

  test('create posts the fields and answers the id', () async {
    final server = FakeServer([
      const Reply(201, {'id': 'new'}),
    ]);
    expect(
      await clientFor(server).collection('posts').create({'title': 'T'}),
      'new',
    );
    final sent = server.sent.single;
    expect(sent.method, 'POST');
    expect(sent.json, {'title': 'T'});
    expect(sent.headers['content-type'], contains('application/json'));
    expect(sent.headers['idempotency-key'], 'key-1');
  });

  test('create surfaces validation issues', () async {
    final server = FakeServer([
      const Reply(422, {
        'error': 'Invalid',
        'code': 'E_VALIDATION',
        'issues': [
          {'path': 'title'},
        ],
      }),
    ]);
    await expectLater(
      clientFor(server).collection('posts').create({}),
      throwsA(
        isA<ValidationException>().having(
          (e) => e.issues,
          'issues',
          hasLength(1),
        ),
      ),
    );
  });

  test('update patches and answers the entry', () async {
    final server = FakeServer([
      const Reply(200, {
        'data': {'id': 'a', 'title': 'N'},
      }),
    ]);
    final entry =
        await clientFor(server).collection('posts').update('a', {'title': 'N'});
    expect(entry['title'], 'N');
    expect(server.sent.single.method, 'PATCH');
  });

  test('delete answers nothing on 204', () async {
    final server = FakeServer([const Reply(204)]);
    await clientFor(server).collection('posts').delete('a');
    expect(server.sent.single.method, 'DELETE');
  });

  group('upload', () {
    test('sends a multipart file part', () async {
      final server = FakeServer([
        const Reply(201, {'id': 'f1', 'url': 'https://cdn/x.png'}),
      ]);
      final file = await clientFor(server)
          .collection('posts')
          .upload([1, 2, 3], filename: 'x.png', contentType: 'image/png');
      expect(file.id, 'f1');
      expect(file.url, 'https://cdn/x.png');
      final sent = server.sent.single;
      expect(sent.path, '/api/v1/posts/uploads');
      expect(sent.headers['content-type'], startsWith('multipart/form-data'));
      expect(sent.body, contains('name="file"'));
      expect(sent.body, contains('filename="x.png"'));
      expect(sent.body, contains('image/png'));
    });

    test('attaches the file to an entry field', () async {
      final server = FakeServer([
        const Reply(201, {'id': 'f1', 'url': 'u'}),
        const Reply(200, {
          'data': {'id': 'e1'},
        }),
      ]);
      await clientFor(server)
          .collection('posts')
          .upload([1], filename: 'a.bin', field: 'cover', entryId: 'e1');
      expect(server.sent[1].method, 'PATCH');
      expect(server.sent[1].path, '/api/v1/posts/e1');
      expect(server.sent[1].json, {'cover': 'f1'});
    });

    test('field without entryId is an ArgumentError', () {
      expect(
        () => clientFor(FakeServer())
            .collection('posts')
            .upload([1], filename: 'a', field: 'cover'),
        throwsArgumentError,
      );
    });

    test('a 413 is a PluggieException with status 413', () async {
      final server = FakeServer([
        const Reply(413, {'error': 'Too big', 'code': 'E_TOO_LARGE'}),
      ]);
      await expectLater(
        clientFor(server).collection('posts').upload([1], filename: 'a'),
        throwsA(isA<PluggieException>().having((e) => e.status, 'status', 413)),
      );
    });

    test('a dropped connection is not retried', () async {
      final server = FakeServer([http.ClientException('reset')]);
      await expectLater(
        clientFor(server).collection('posts').upload([1], filename: 'a'),
        throwsA(isA<NetworkException>()),
      );
      expect(server.sent, hasLength(1));
    });
  });

  test('an empty collection name is an ArgumentError', () {
    expect(() => clientFor(FakeServer()).collection(''), throwsArgumentError);
  });
}

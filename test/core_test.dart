import 'package:pluggie/pluggie.dart';
import 'package:pluggie/src/api.dart';
import 'package:pluggie/src/json.dart';
import 'package:test/test.dart';

import 'support.dart';

ApiCore core(FakeServer server) => ApiCore(
      baseUrl: base,
      publishableKey: key,
      client: server.client,
      maxRetries: 2,
      timeout: const Duration(seconds: 5),
      seams: Seams(sleep: (d) async => server.sleeps.add(d)),
    )
      ..userToken = (() async => null)
      ..refreshSession = (() async => false)
      ..dropSession = (() async {});

void main() {
  test('the default idempotency key is a v4 UUID', () {
    final k = core(FakeServer()).newKey();
    expect(
      k,
      matches(
        RegExp(
          r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
        ),
      ),
    );
    expect(core(FakeServer()).newKey(), isNot(k));
  });

  test(
    'a body that takes an idempotencyKey gets one, and a 502 then retries',
    () async {
      final server = FakeServer([
        const Reply(502),
        const Reply(200, {'ok': true}),
      ]);
      await core(server).call(
        method: 'POST',
        path: '/api/v1/_svc/x/y',
        body: {'a': 1},
        bodyHasIdempotencyKey: true,
      );
      expect(server.sent, hasLength(2));
      final first = server.sent[0].json! as Map<String, Object?>;
      expect(first['idempotencyKey'], isA<String>());
      expect(
        (server.sent[1].json! as Map<String, Object?>)['idempotencyKey'],
        first['idempotencyKey'],
      );
    },
  );

  test('a key the caller set is kept', () async {
    final server = FakeServer([
      const Reply(200, {'ok': true}),
    ]);
    await core(server).call(
      method: 'POST',
      path: '/p',
      body: {'idempotencyKey': 'mine'},
      bodyHasIdempotencyKey: true,
    );
    expect(
      (server.sent.single.json! as Map<String, Object?>)['idempotencyKey'],
      'mine',
    );
  });

  test(
    'a write without an idempotencyKey body is not retried on 502',
    () async {
      final server = FakeServer([
        const Reply(502, {'error': 'x', 'code': 'E_BAD_GATEWAY'}),
      ]);
      await expectLater(
        core(server).call(
          method: 'POST',
          path: '/p',
          body: {'a': 1},
          bodyHasIdempotencyKey: false,
        ),
        throwsA(isA<ServerException>()),
      );
      expect(server.sent, hasLength(1));
    },
  );

  test('a GET sends no idempotency key and the query', () async {
    final server = FakeServer([
      const Reply(200, {'ok': true}),
    ]);
    await core(server).call(
      method: 'GET',
      path: '/p/{id}',
      pathParams: {'id': 'a'},
      query: {'q': '1'},
      bodyHasIdempotencyKey: false,
    );
    expect(server.sent.single.headers.containsKey('idempotency-key'), isFalse);
    expect(server.sent.single.url.toString(), '$base/p/a?q=1');
  });

  group('json readers', () {
    test('asObject refuses a non-object', () {
      expect(() => asObject(1), throwsA(isA<ResponseFormatException>()));
      expect(asObject({'a': 1}), {'a': 1});
    });
    test('decodeResponse converts shape errors', () {
      expect(
        () => decodeResponse<int>(() => throw FormatException('bad')),
        throwsA(isA<ResponseFormatException>()),
      );
      expect(
        () => decodeResponse<int>(() => ('x' as Object) as int),
        throwsA(isA<ResponseFormatException>()),
      );
    });
    test('field readers refuse wrong types', () {
      final o = <String, Object?>{
        'a': 1,
        'l': [1],
        't': 'nope',
        'n': null,
        's': 'x',
        'b': 'x',
      };
      expect(() => o.str('a'), throwsA(isA<ResponseFormatException>()));
      expect(() => o.optStr('a'), throwsA(isA<ResponseFormatException>()));
      expect(() => o.boolean('b'), throwsA(isA<ResponseFormatException>()));
      expect(() => o.integer('s'), throwsA(isA<ResponseFormatException>()));
      expect(() => o.strList('l'), throwsA(isA<ResponseFormatException>()));
      expect(() => o.time('t'), throwsA(isA<ResponseFormatException>()));
      expect(o.optStr('n'), isNull);
      expect(o.optTime('n'), isNull);
    });
  });

  test('a bad change event ends the stream with an error', () async {
    final server = FakeServer([
      () => sse('event: change\ndata: {not json\n\n'),
    ]);
    await expectLater(
      clientFor(server).collection('posts').subscribe().toList(),
      throwsA(isA<FormatException>()),
    );
    final bad = FakeServer([
      () => sse('event: change\ndata: {"cursor":"c"}\n\n'),
    ]);
    await expectLater(
      clientFor(bad).collection('posts').subscribe().toList(),
      throwsA(isA<ResponseFormatException>()),
    );
  });
}

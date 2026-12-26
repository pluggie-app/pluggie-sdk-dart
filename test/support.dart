import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pluggie/pluggie.dart';

/// One request the client sent.
final class Sent {
  Sent(this.request, this.body);
  final http.BaseRequest request;
  final String body;

  String get method => request.method;
  Uri get url => request.url;
  String get path => request.url.path;
  Map<String, String> get headers => request.headers;
  Object? get json => body.isEmpty ? null : jsonDecode(body);
}

/// What the fake server answers with: a status, a JSON-able body and headers.
final class Reply {
  const Reply(this.status, [this.body, this.headers = const {}]);
  final int status;
  final Object? body;
  final Map<String, String> headers;
}

/// A scripted server: answers come from [script] in order; a throwing step simulates no answer.
final class FakeServer {
  FakeServer([List<Object> script = const []]) : _script = [...script];
  final List<Object> _script;
  final List<Sent> sent = [];
  final List<Duration> sleeps = [];

  void enqueue(Object step) => _script.add(step);

  late final http.Client client = MockClient.streaming((
    request,
    bodyStream,
  ) async {
    final bytes = await bodyStream.toBytes();
    sent.add(Sent(request, utf8.decode(bytes, allowMalformed: true)));
    if (_script.isEmpty)
      throw StateError('unscripted request ${request.method} ${request.url}');
    final step = _script.removeAt(0);
    if (step is Exception) throw step;
    if (step is Stream<List<int>> Function()) {
      return http.StreamedResponse(
        step(),
        200,
        headers: {'content-type': 'text/event-stream'},
      );
    }
    final reply = step as Reply;
    final text = reply.body == null
        ? ''
        : reply.body is String
            ? reply.body! as String
            : jsonEncode(reply.body);
    return http.StreamedResponse(
      Stream.value(utf8.encode(text)),
      reply.status,
      headers: reply.headers,
    );
  });
}

const key = 'plg_pk_test';
const base = 'https://api.example.com';

DateTime clock = DateTime.utc(2030, 1, 1, 12);

Map<String, Object?> userJson([String id = 'u1']) => {
      'id': id,
      'email': 'a@example.com',
      'emailVerified': true,
      'name': 'Ada',
      'status': 'active',
      'providers': ['password'],
      'mfa': false,
      'lastSignInAt': null,
      'createdAt': '2029-01-01T00:00:00.000Z',
    };

Map<String, Object?> signedInJson({
  String access = 'access-1',
  String refresh = 'refresh-1',
  int expiresIn = 600,
}) =>
    {
      'status': 'signed_in',
      'accessToken': access,
      'tokenType': 'Bearer',
      'expiresIn': expiresIn,
      'refreshToken': refresh,
      'refreshExpiresAt': '2030-02-01T00:00:00.000Z',
      'user': userJson(),
    };

/// A client on [server] with no real waiting and a controllable clock.
PluggieClient clientFor(
  FakeServer server, {
  SessionStorage? storage,
  int maxRetries = 2,
  double Function()? random,
  Duration timeout = const Duration(seconds: 30),
}) =>
    PluggieClient(
      url: base,
      environment: 'production',
      publishableKey: key,
      storage: storage,
      httpClient: server.client,
      maxRetries: maxRetries,
      timeout: timeout,
      seams: Seams(
        sleep: (d) async => server.sleeps.add(d),
        random: random ?? () => 1.0 - 1e-9,
        now: () => clock,
        newKey: _keys().call,
      ),
    );

String Function() _keys() {
  var n = 0;
  return () => 'key-${++n}';
}

/// Signs in on [client] so later calls carry a user token.
Future<void> signIn(
  PluggieClient client,
  FakeServer server, {
  int expiresIn = 600,
}) async {
  server.enqueue(Reply(200, signedInJson(expiresIn: expiresIn)));
  await client.auth.signIn(email: 'a@example.com', password: 'pw');
}

Stream<List<int>> sse(String text) => Stream.value(utf8.encode(text));

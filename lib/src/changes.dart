/// The changes feed: a polled page, and a live stream that reconnects on its own.
library;

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'api.dart';
import 'errors.dart';
import 'json.dart';

/// What happened to an entry.
enum ChangeKind {
  /// A new entry.
  created,

  /// An entry changed.
  updated,

  /// An entry was removed.
  deleted,
}

/// One change to an entry in a collection.
final class Change<T> {
  /// Creates a change.
  const Change({
    required this.cursor,
    required this.collection,
    required this.id,
    required this.kind,
    required this.at,
    this.changedFields = const [],
    this.data,
  });

  /// Reads a change from the feed; [decode] builds `data` from the entry JSON.
  factory Change.fromJson(JsonObject json, T Function(JsonObject) decode) {
    final kind = json.str('kind');
    final data = json['data'];
    return Change(
      cursor: json.str('cursor'),
      collection: json.str('collection'),
      id: json.str('id'),
      kind: ChangeKind.values.firstWhere(
        (k) => k.name == kind,
        orElse: () => throw ResponseFormatException(
          'Unknown change kind "$kind".',
          status: 200,
        ),
      ),
      at: json.time('at'),
      changedFields: json['changedFields'] == null
          ? const []
          : json.strList('changedFields'),
      data: data == null ? null : decode(asObject(data)),
    );
  }

  /// Resume point: pass to `since` to continue after this change.
  final String cursor;

  /// The collection the entry belongs to.
  final String collection;

  /// The entry's id.
  final String id;

  /// Created, updated or deleted.
  final ChangeKind kind;

  /// When it happened.
  final DateTime at;

  /// The fields an update touched.
  final List<String> changedFields;

  /// The entry after the change; null for a delete.
  final T? data;
}

/// A page of the polled changes feed.
final class ChangesPage<T> {
  /// Creates a page.
  const ChangesPage({
    required this.changes,
    required this.cursor,
    required this.hasMore,
  });

  /// The changes, oldest first.
  final List<Change<T>> changes;

  /// Pass as `since` for the next page.
  final String? cursor;

  /// Whether more changes wait.
  final bool hasMore;
}

/// Reads one page of the changes feed.
Future<ChangesPage<T>> pollChanges<T>(
  ApiCore core, {
  required List<String> collections,
  required T Function(JsonObject) decode,
  String? since,
  int? limit,
}) async {
  final body = asObject(
    await core.json(
      'GET',
      '/api/v1/changes',
      query: {
        if (collections.isNotEmpty) 'collections': collections.join(','),
        if (since != null) 'since': since,
        if (limit != null) 'limit': '$limit',
      },
      retrySafe: true,
    ),
  );
  return decodeResponse(() {
    final raw = body['changes'];
    if (raw is! List<Object?>) {
      throw const ResponseFormatException(
        'Field "changes" should be a list.',
        status: 200,
      );
    }
    return ChangesPage(
      changes: [for (final c in raw) Change.fromJson(asObject(c), decode)],
      cursor: body['cursor'] as String?,
      hasMore: body.boolean('hasMore'),
    );
  });
}

/// Streams changes live. The server closes a stream about every minute with a cursor; this
/// reconnects from it, and from the last change after a dropped connection, so no change is
/// missed. Errors the caller must act on (401, 403, 429) end the stream with that exception.
/// Cancelling the subscription closes the connection at once.
Stream<Change<T>> streamChanges<T>(
  ApiCore core, {
  required List<String> collections,
  required T Function(JsonObject) decode,
  String? since,
}) {
  final controller = StreamController<Change<T>>();
  final stop = Completer<void>();
  StreamSubscription<SseEvent>? open;

  Future<void> run() async {
    var cursor = since;
    var failures = 0;
    Future<void> backoff() async {
      if (++failures > core.maxRetries) {
        throw const NetworkException('The change stream kept dropping.');
      }
      await core.sleep(retryDelay(failures - 1, null, 0.5));
    }

    while (!stop.isCompleted) {
      final resume = cursor;
      http.StreamedResponse response;
      try {
        response = await core.openStream(
          () => http.Request(
            'GET',
            core.uri('/api/v1/changes/stream', {
              if (collections.isNotEmpty) 'collections': collections.join(','),
              if (resume != null) 'since': resume,
            }),
          )..headers['accept'] = 'text/event-stream',
        );
      } on NetworkException {
        await backoff();
        continue;
      }
      if (stop.isCompleted) return;
      var received = false;
      final ended = Completer<void>();
      open = _events(response.stream).listen(
        (event) {
          received = true;
          failures = 0;
          try {
            if (event.name == 'cursor') {
              final next = asObject(jsonDecode(event.data))['cursor'];
              if (next is String) cursor = next;
            } else if (event.name == 'change') {
              final change = Change.fromJson(
                asObject(jsonDecode(event.data)),
                decode,
              );
              cursor = change.cursor;
              controller.add(change);
            }
          } on FormatException catch (e, trace) {
            if (!ended.isCompleted) ended.completeError(e, trace);
          } on PluggieException catch (e, trace) {
            if (!ended.isCompleted) ended.completeError(e, trace);
          }
        },
        onError: (Object e, StackTrace trace) {
          if (!ended.isCompleted) ended.completeError(e, trace);
        },
        onDone: () {
          if (!ended.isCompleted) ended.complete();
        },
        cancelOnError: true,
      );
      try {
        await Future.any([ended.future, stop.future]);
      } on http.ClientException {
        await backoff();
        continue;
      }
      if (stop.isCompleted) return;
      if (!received) await backoff();
    }
  }

  controller
    ..onListen = () {
      run().catchError((Object error, StackTrace trace) {
        if (!controller.isClosed) controller.addError(error, trace);
      }).whenComplete(() {
        if (!controller.isClosed) unawaited(controller.close());
      });
    }
    ..onCancel = () async {
      if (!stop.isCompleted) stop.complete();
      await open?.cancel();
    };
  return controller.stream;
}

/// One server-sent event.
final class SseEvent {
  /// Creates an event.
  const SseEvent(this.name, this.data);

  /// The `event:` field, `message` when absent.
  final String name;

  /// The `data:` lines joined by newlines.
  final String data;
}

// Not an async* generator: cancelling one blocks until its next event, which holds the
// connection open.
Stream<SseEvent> _events(Stream<List<int>> bytes) {
  var name = 'message';
  final data = <String>[];
  return bytes
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .transform(
    StreamTransformer<String, SseEvent>.fromHandlers(
      handleData: (line, sink) {
        if (line.isEmpty) {
          if (data.isNotEmpty) sink.add(SseEvent(name, data.join('\n')));
          name = 'message';
          data.clear();
        } else if (!line.startsWith(':')) {
          final split = line.indexOf(':');
          final field = split < 0 ? line : line.substring(0, split);
          var value = split < 0 ? '' : line.substring(split + 1);
          if (value.startsWith(' ')) value = value.substring(1);
          if (field == 'event') name = value;
          if (field == 'data') data.add(value);
        }
      },
    ),
  );
}

/// Splits a raw SSE byte stream into events (exposed for tests).
Stream<SseEvent> parseEvents(Stream<List<int>> bytes) => _events(bytes);

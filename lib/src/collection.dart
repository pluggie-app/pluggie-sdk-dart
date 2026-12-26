/// Read and write one collection of the app's content.
library;

import 'dart:async';

import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart';

import 'api.dart';
import 'changes.dart';
import 'errors.dart';
import 'json.dart';
import 'query.dart';

/// A page of entries.
final class Page<T> {
  /// Creates a page.
  const Page({required this.data, required this.hasMore, this.nextCursor});

  /// The entries.
  final List<T> data;

  /// Whether another page follows.
  final bool hasMore;

  /// Pass to [ListQuery.cursor] (see [ListQuery.withCursor]) for the next page.
  final String? nextCursor;
}

/// A file stored by [Collection.upload].
final class UploadedFile {
  /// Creates the result.
  const UploadedFile({required this.id, required this.url});

  /// The file's id, to set on a media field.
  final String id;

  /// Where the file is served from.
  final String url;
}

/// The entries of one collection, as [T] (a JSON map unless the client was given a decoder).
final class Collection<T> {
  /// Used by [PluggieClient.collection]; build a client rather than this.
  Collection(this._core, this.name, this._decode);

  final ApiCore _core;

  /// The collection's name.
  final String name;

  final T Function(JsonObject) _decode;

  String get _path => '/api/v1/${Uri.encodeComponent(name)}';

  String _entry(String id) {
    if (id.isEmpty) throw ArgumentError.value(id, 'id', 'must not be empty');
    return '$_path/${Uri.encodeComponent(id)}';
  }

  /// Lists entries matching [query].
  Future<Page<T>> list([ListQuery query = const ListQuery()]) async {
    final body = asObject(
      await _core.json('GET', _path, query: query.toParams(), retrySafe: true),
    );
    return decodeResponse(() {
      final raw = body['data'];
      if (raw is! List<Object?>) {
        throw const ResponseFormatException(
          'Field "data" should be a list.',
          status: 200,
        );
      }
      return Page(
        data: [for (final e in raw) _decode(asObject(e))],
        hasMore: body.boolean('hasMore'),
        nextCursor: body.optStr('nextCursor'),
      );
    });
  }

  /// Every entry matching [query], paging as needed.
  Stream<T> listAll([ListQuery query = const ListQuery()]) async* {
    var next = query;
    while (true) {
      final page = await list(next);
      for (final entry in page.data) {
        yield entry;
      }
      final cursor = page.nextCursor;
      if (!page.hasMore || cursor == null) return;
      next = next.withCursor(cursor);
    }
  }

  /// Reads one entry; throws [NotFoundException] when there is none.
  Future<T> get(
    String id, {
    List<String> select = const [],
    List<String> expand = const [],
    String? locale,
  }) async {
    final body = asObject(
      await _core.json(
        'GET',
        _entry(id),
        query: {
          if (select.isNotEmpty) 'select': select.join(','),
          if (expand.isNotEmpty) 'expand': expand.join(','),
          if (locale != null) 'locale': locale,
        },
        retrySafe: true,
      ),
    );
    return decodeResponse(() => _decode(asObject(body['data'])));
  }

  /// Creates an entry from [fields] and answers its id.
  Future<String> create(JsonObject fields) async {
    final body = asObject(
      await _core.json('POST', _path, body: fields, idempotencyKey: _key()),
    );
    return decodeResponse(() => body.str('id'));
  }

  /// Changes the given [fields] of an entry and answers it as stored.
  Future<T> update(String id, JsonObject fields) async {
    final body = asObject(
      await _core.json(
        'PATCH',
        _entry(id),
        body: fields,
        idempotencyKey: _key(),
      ),
    );
    return decodeResponse(() => _decode(asObject(body['data'])));
  }

  /// Removes an entry.
  Future<void> delete(String id) async {
    await _core.json('DELETE', _entry(id), idempotencyKey: _key());
  }

  /// Changes made to this collection since [since], one page.
  Future<ChangesPage<T>> changes({String? since, int? limit}) => pollChanges(
        _core,
        collections: [name],
        decode: _decode,
        since: since,
        limit: limit,
      );

  /// Live changes to this collection. Pass the last [Change.cursor] you saw as [since] to resume.
  /// Cancel the subscription to close the connection.
  Stream<Change<T>> subscribe({String? since}) =>
      streamChanges(_core, collections: [name], decode: _decode, since: since);

  /// Stores a file. With [field] and [entryId] it also sets that media field on the entry.
  Future<UploadedFile> upload(
    List<int> bytes, {
    required String filename,
    String? contentType,
    String? field,
    String? entryId,
  }) async {
    if ((field == null) != (entryId == null)) {
      throw ArgumentError(
        'Pass both field and entryId to attach the file, or neither.',
      );
    }
    final target = _core.uri('$_path/uploads');
    final response = await _core.execute(
      () => http.MultipartRequest('POST', target)
        ..files.add(
          http.MultipartFile.fromBytes(
            'file',
            bytes,
            filename: filename,
            contentType:
                contentType == null ? null : MediaType.parse(contentType),
          ),
        ),
      idempotencyKey: _key(),
    );
    final body = asObject(_core.decodeBody(response));
    final file = decodeResponse(
      () => UploadedFile(id: body.str('id'), url: body.str('url')),
    );
    if (field != null && entryId != null) {
      await update(entryId, {field: file.id});
    }
    return file;
  }

  String _key() => _core.newKey();
}

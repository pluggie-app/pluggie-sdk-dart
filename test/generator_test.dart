import 'dart:io';

import 'package:test/test.dart';

import '../tool/generate_lib.dart';

Map<String, Object?> doc(
  Map<String, Object?> op, {
  Map<String, Object?> schemas = const {},
}) =>
    {
      'openapi': '3.1.0',
      'paths': {
        '/api/v1/_svc/demo/things/{id}': {'post': op},
      },
      'components': {'schemas': schemas},
    };

Map<String, Object?> op({
  Map<String, Object?>? body,
  List<Object?> parameters = const [],
  Map<String, Object?>? response,
  bool narrowed = true,
}) =>
    {
      'operationId': 'demo.things.make',
      'summary': 'Make a thing.',
      if (narrowed) 'x-pluggie-for-narrowed-tokens': true,
      'parameters': [
        {
          'name': 'id',
          'in': 'path',
          'required': true,
          'schema': {'type': 'string'},
        },
        ...parameters,
      ],
      if (body != null)
        'requestBody': {
          'content': {
            'application/json': {'schema': body},
          },
        },
      'responses': {
        '200': {
          'content': {
            'application/json': {
              'schema': response ??
                  {
                    'type': 'object',
                    'required': ['ok'],
                    'properties': {
                      'ok': {'type': 'boolean'},
                    },
                  },
            },
          },
        },
      },
    };

void main() {
  test('a document with no narrowed operations fails loudly', () {
    expect(
      () => generate(doc(op(narrowed: false))),
      throwsA(isA<StateError>()),
    );
  });

  test('only narrowed operations are generated', () {
    final other = doc(op());
    final paths = other['paths']! as Map<String, Object?>;
    paths['/api/v1/_svc/demo/other'] = {
      'get': op(narrowed: false)..['operationId'] = 'demo.other.get',
    };
    final files = generate(other);
    expect(files['services.dart'], isNot(contains('OtherNamespace')));
  });

  test('path, query and body inputs become one request class', () {
    final files = generate(
      doc(
        op(
          parameters: [
            {
              'name': 'limit',
              'in': 'query',
              'schema': {'type': 'integer'},
            },
            {
              'name': 'tags',
              'in': 'query',
              'schema': {
                'type': 'array',
                'items': {'type': 'string'},
              },
            },
          ],
          body: {
            'type': 'object',
            'required': ['title'],
            'properties': {
              'title': {'type': 'string'},
              'kind': {
                'type': 'string',
                'enum': ['a', 'b'],
              },
              'note': {
                'anyOf': [
                  {'type': 'string'},
                  {'type': 'null'},
                ],
              },
              'userId': {
                'type': 'string',
                'description': 'Act for this user (management callers only).',
              },
            },
          },
        ),
      ),
    );
    final models = files['models.dart']!;
    expect(models, contains('class DemoThingsMakeRequest'));
    expect(models, contains('required this.id'));
    expect(models, contains('required this.title'));
    expect(models, contains('this.limit'));
    expect(models, isNot(contains('userId')));
    expect(models, contains("'id': id"));
    final services = files['services.dart']!;
    expect(services, contains("path: '/api/v1/_svc/demo/things/{id}'"));
    expect(services, contains('Future<DemoThingsMakeResponse> make('));
    expect(services, contains('final DemoNamespace demo'));
  });

  test('an idempotencyKey in the body is flagged for the caller', () {
    final files = generate(
      doc(
        op(
          body: {
            'type': 'object',
            'properties': {
              'idempotencyKey': {'type': 'string'},
            },
          },
        ),
      ),
    );
    expect(files['services.dart'], contains('bodyHasIdempotencyKey: true'));
  });

  test('a body that takes no properties is sent as an empty object', () {
    final files = generate(
      doc(op(body: {'type': 'object', 'additionalProperties': false})),
    );
    expect(files['services.dart'], contains('body: const {}'));
  });

  test('a body with undeclared properties fails loudly', () {
    expect(
      () => generate(doc(op(body: {'type': 'object'}))),
      throwsA(isA<StateError>()),
    );
  });

  test('two inputs with one name fail loudly', () {
    expect(
      () => generate(
        doc(
          op(
            parameters: [
              {
                'name': 'x',
                'in': 'query',
                'schema': {'type': 'string'},
              },
            ],
            body: {
              'type': 'object',
              'properties': {
                'x': {'type': 'string'},
              },
            },
          ),
        ),
      ),
      throwsA(isA<StateError>()),
    );
  });

  test('a non-JSON request body fails loudly', () {
    final bad = op();
    bad['requestBody'] = {
      'content': {
        'text/plain': {
          'schema': {'type': 'string'},
        },
      },
    };
    expect(() => generate(doc(bad)), throwsA(isA<StateError>()));
  });

  test('refs resolve to generated model classes', () {
    final files = generate(
      doc(
        op(response: {r'$ref': '#/components/schemas/Thing'}),
        schemas: {
          'Thing': {
            'type': 'object',
            'required': ['id'],
            'properties': {
              'id': {'type': 'string'},
              'count': {'type': 'integer'},
              'score': {'type': 'number'},
              'meta': {
                'type': 'object',
                'additionalProperties': {'type': 'string'},
              },
              'anything': <String, Object?>{},
            },
          },
        },
      ),
    );
    final models = files['models.dart']!;
    expect(models, contains('class Thing'));
    expect(models, contains('final int? count'));
    expect(models, contains('final num? score'));
    expect(models, contains('Map<String, String>? meta'));
    expect(files['services.dart'], contains('Future<Thing> make('));
  });

  test('generating is deterministic', () {
    expect(generate(doc(op())), generate(doc(op())));
  });

  test('formatAll yields formatted source', () async {
    final files = await formatAll(generate(doc(op())));
    expect(files['models.dart'], endsWith('\n'));
    expect(files['services.dart'], isNot(contains('\r')));
  });

  test(
    'the committed files match what the generator produces from them (header)',
    () {
      final text = File('lib/src/generated/services.dart').readAsStringSync();
      expect(text, startsWith('// GENERATED by tool/generate.dart'));
    },
  );
}

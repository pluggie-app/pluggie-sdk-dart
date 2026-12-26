// Generates lib/src/generated/{models,services}.dart from the pinned openapi/pluggie.openapi.json.
//
//   dart run tool/generate.dart [--check]
//
// Only operations marked `x-pluggie-for-narrowed-tokens: true` are generated, plus the models they
// use. `--check` writes nothing and fails when the committed files differ.
import 'dart:convert';
import 'dart:io';

import 'generate_lib.dart';

Future<void> main(List<String> args) async {
  final check = args.contains('--check');
  final root = File(Platform.script.toFilePath()).parent.parent.path;
  final doc = jsonDecode(
    File('$root/openapi/pluggie.openapi.json').readAsStringSync(),
  );
  if (doc is! Map<String, Object?>)
    throw StateError('The pinned document is not a JSON object.');

  final files = generate(doc);
  final formatted = await formatAll(files);
  final outDir = '$root/lib/src/generated';
  var drift = false;
  for (final entry in formatted.entries) {
    final path = '$outDir/${entry.key}';
    final file = File(path);
    final current = file.existsSync() ? file.readAsStringSync() : null;
    if (current == entry.value) continue;
    if (check) {
      drift = true;
      stderr.writeln('drift: ${entry.key} differs from the pinned document');
    } else {
      file
        ..createSync(recursive: true)
        ..writeAsStringSync(entry.value);
      stdout.writeln('wrote ${entry.key}');
    }
  }
  if (drift) {
    stderr.writeln('Run `dart run tool/generate.dart` and commit the result.');
    exit(1);
  }
}

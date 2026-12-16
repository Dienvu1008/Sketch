// Fails when packages/sketch_engine/lib imports anything outside the allow-list.
//   dart run tools/check_engine_purity.dart
import 'dart:io';

const allowed = ['dart:core', 'dart:math', 'dart:convert', 'dart:typed_data', 'dart:collection'];

void main(List<String> args) {
  final root = Directory(args.isNotEmpty ? args.first : 'packages/sketch_engine/lib');
  if (!root.existsSync()) {
    stderr.writeln('missing ${root.path}');
    exitCode = 2;
    return;
  }
  final directive = RegExp(r'''^\s*(import|export|part)\s+['"]([^'"]+)['"]''', multiLine: true);
  var bad = 0, files = 0;
  for (final f in root.listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
    files++;
    final text = f.readAsStringSync();
    for (final m in directive.allMatches(text)) {
      final uri = m.group(2)!;
      final ok = allowed.contains(uri) || (!uri.contains(':') && !uri.startsWith('dart')) || uri.startsWith('package:sketch_engine/');
      if (!ok) {
        stderr.writeln('${f.path}: forbidden ${m.group(1)} "$uri"');
        bad++;
      }
    }
  }
  stdout.writeln(bad == 0 ? 'engine purity OK ($files files)' : '$bad forbidden imports');
  // `dart run` ignores the value main returns; only exitCode reaches check_all.
  exitCode = bad == 0 ? 0 : 1;
}

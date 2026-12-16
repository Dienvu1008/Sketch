// Package boundaries:
//  - sketch_flutter/lib may import only dart:*, package:flutter/*, package:sketch_engine/* and itself, and its
//    pubspec may depend only on flutter and sketch_engine;
//  - sketch_engine's pubspec has no runtime dependencies (its imports are checked by check_engine_purity.dart);
//  - neither package mentions LifeFlow.
//   dart run tools/check_boundaries.dart
import 'dart:io';

void main() {
  var bad = 0;
  void fail(String m) {
    stderr.writeln(m);
    bad++;
  }

  final directive = RegExp(r'''^\s*(import|export|part)\s+['"]([^'"]+)['"]''', multiLine: true);
  var files = 0;
  for (final f in Directory('packages/sketch_flutter/lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
    files++;
    for (final m in directive.allMatches(f.readAsStringSync())) {
      final u = m.group(2)!;
      final ok = u.startsWith('dart:') || u.startsWith('package:flutter/') || u.startsWith('package:sketch_engine/') || u.startsWith('package:sketch_flutter/') || !u.contains(':');
      if (!ok) fail('${f.path}: forbidden ${m.group(1)} "$u"');
    }
  }

  Set<String> deps(String pubspec) {
    final lines = File(pubspec).readAsLinesSync();
    final out = <String>{};
    var inDeps = false;
    for (final l in lines) {
      if (RegExp(r'^\S').hasMatch(l)) inDeps = l.trim() == 'dependencies:';
      final m = RegExp(r'^  ([a-z_]+):').firstMatch(l);
      if (inDeps && m != null) out.add(m.group(1)!);
    }
    return out;
  }

  final fd = deps('packages/sketch_flutter/pubspec.yaml');
  if (!fd.every({'flutter', 'sketch_engine'}.contains)) fail('sketch_flutter depends on ${fd.difference({'flutter', 'sketch_engine'})}');
  final ed = deps('packages/sketch_engine/pubspec.yaml');
  if (ed.isNotEmpty) fail('sketch_engine has runtime dependencies: $ed');

  for (final root in ['packages/sketch_engine/lib', 'packages/sketch_flutter/lib']) {
    for (final f in Directory(root).listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      if (RegExp('lifeflow', caseSensitive: false).hasMatch(f.readAsStringSync())) fail('${f.path} mentions LifeFlow');
    }
  }
  stdout.writeln(bad == 0 ? 'boundaries OK (sketch_flutter: $files files, deps $fd; sketch_engine deps none)' : '$bad boundary violations');
  // `dart run` ignores the value main returns; only exitCode reaches check_all.
  exitCode = bad == 0 ? 0 : 1;
}

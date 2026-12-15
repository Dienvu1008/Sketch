// Cost of scene operations (copy-on-write scene) as scenes grow.
//   dart compile exe benchmark/ops_bench.dart -o build/ops_bench.exe && build/ops_bench.exe
import 'dart:io';
import 'dart:math' as math;

import 'package:sketch_engine/sketch_engine.dart';

import 'gen.dart';

var _k = 0;

double avgUs(int n, void Function(int) f) {
  _k = 0;
  for (var i = 0; i < math.min(n, 3); i++) {
    f(_k++);
  }
  final sw = Stopwatch()..start();
  for (var i = 0; i < n; i++) {
    f(_k++);
  }
  return sw.elapsedMicroseconds / n;
}

void main() {
  final out = StringBuffer();
  void p(String s) {
    stdout.writeln(s);
    out.writeln(s);
  }

  p('ops_bench ${DateTime.now().toIso8601String()}  ${Platform.operatingSystem} ${Platform.operatingSystemVersion}  cpus=${Platform.numberOfProcessors}');
  p('Times are microseconds per call. Strokes have 30 samples here to keep 50k strokes in memory.');
  p('${'strokes'.padLeft(8)} ${'add stroke'.padLeft(11)} ${'undo'.padLeft(8)} ${'delete 1'.padLeft(9)} ${'move 100'.padLeft(9)} ${'group 50'.padLeft(10)} ${'validate'.padLeft(10)} ${'bounds'.padLeft(8)} ${'build ms'.padLeft(9)} ${'hit pt'.padLeft(8)} ${'erase seg'.padLeft(10)} ${'marquee'.padLeft(9)} ${'cull walk'.padLeft(10)}');
  for (final n in [1000, 10000, 50000]) {
    final sw = Stopwatch()..start();
    final scene = genScene(GenSpec(strokes: n, meanSamples: 30));
    final build = sw.elapsedMilliseconds;
    final ed = SketchEditor(scene, maxSteps: 100000);
    final rng = math.Random(1);
    final fresh = [for (var i = 0; i < 120; i++) genStroke(rng, 'n$i', GenSpec(strokes: n, meanSamples: 30), 1000, 0)];
    final add = avgUs(50, (i) => ed.apply(Edits.add('layer-1', fresh[i])));
    final undo = avgUs(50, (i) => ed.undo());
    ed.reset(ed.scene);
    final del = avgUs(20, (i) => ed.apply(Edits.remove(ed.scene, ['s${i * 3}'])));
    final ids = [for (var i = 0; i < 100; i++) 's${100 + i * 7}'];
    final move = avgUs(10, (i) => ed.apply(Edits.translate(ed.scene, ids, 1, 1)));
    final grp = avgUs(5, (i) => ed.apply(Edits.group(ed.scene, 'g$i', [for (var k = 0; k < 50; k++) 's${400 + i * 50 + k}'])));
    final val = avgUs(3, (_) => validateScene(ed.scene));
    final bnd = avgUs(3, (_) => ed.scene.contentBounds);
    final side = GenSpec(strokes: n).side;
    final pr = math.Random(5);
    final pts = [for (var i = 0; i < 256; i++) (pr.nextDouble() * side, pr.nextDouble() * side)];
    final ht = SceneHitTester(ed.scene);
    final hit = avgUs(100, (i) => ht.hitPoint(pts[i % 256].$1, pts[i % 256].$2, radius: 6));
    final ers = avgUs(100, (i) => ht.strokesAlongSegment(pts[i % 256].$1, pts[i % 256].$2, pts[i % 256].$1 + 30, pts[i % 256].$2 + 5, 8));
    final mq = avgUs(20, (i) => ht.idsInRect(Rect(pts[i % 256].$1, pts[i % 256].$2, pts[i % 256].$1 + 400, pts[i % 256].$2 + 300)));
    final cull = avgUs(20, (i) => walkScene(ed.scene, _NullSink(), options: RenderOptions(viewRect: Rect(pts[i % 256].$1, pts[i % 256].$2, pts[i % 256].$1 + 1000, pts[i % 256].$2 + 700))));
    p('${n.toString().padLeft(8)} ${add.toStringAsFixed(0).padLeft(11)} ${undo.toStringAsFixed(0).padLeft(8)} ${del.toStringAsFixed(0).padLeft(9)} ${move.toStringAsFixed(0).padLeft(9)} ${grp.toStringAsFixed(0).padLeft(10)} ${val.toStringAsFixed(0).padLeft(10)} ${bnd.toStringAsFixed(0).padLeft(8)} ${build.toString().padLeft(9)} ${hit.toStringAsFixed(0).padLeft(8)} ${ers.toStringAsFixed(0).padLeft(10)} ${mq.toStringAsFixed(0).padLeft(9)} ${cull.toStringAsFixed(0).padLeft(10)}');
  }
  Directory('results').createSync(recursive: true);
  File('results/ops_bench.txt').writeAsStringSync(out.toString());
}

/// Accepts every draw call and does nothing, so the walker's own cost (traversal, bounds, culling) is measured.
class _NullSink implements RenderSink {
  @override
  void beginElement(String id, Affine toDocument) {}
  @override
  void endElement() {}
  @override
  void drawPath(OutlinePath Function() build, {Object? cacheKey, double lod = 0, int? fill, int? stroke, double strokeWidth = 0, double alpha = 1}) {}
  @override
  void drawText(TextRun run) {}
  @override
  void drawImage(ImageRun run) {}
}

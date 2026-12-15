// Pure Dart micro-benchmark: is a spatial index needed for viewport culling, hit testing and erasing?
// Run AOT for meaningful numbers:
//   dart compile exe bin/index_bench.dart -o build/index_bench.exe && build/index_bench.exe
import 'dart:io';
import 'dart:math' as math;

import 'package:s1_spikes/core/generator.dart';
import 'package:s1_spikes/core/hit.dart';

double timeUs(int iterations, void Function(int) body) {
  for (var i = 0; i < math.min(iterations, 20); i++) {
    body(i); // warm-up
  }
  final sw = Stopwatch()..start();
  for (var i = 0; i < iterations; i++) {
    body(i);
  }
  return sw.elapsedMicroseconds / iterations;
}

void main(List<String> args) {
  final sizes = args.isEmpty ? [1000, 5000, 10000, 30000] : args.map(int.parse).toList();
  final out = StringBuffer();
  void p(String s) {
    stdout.writeln(s);
    out.writeln(s);
  }

  p('index_bench ${DateTime.now().toIso8601String()}  ${Platform.operatingSystem} ${Platform.operatingSystemVersion}  cpus=${Platform.numberOfProcessors}');
  p('viewport 1000x700 doc units; hit radius 6; eraser sweep 30 units radius 8; strokes ~100 samples');
  p('${'strokes'.padLeft(8)} ${'gen ms'.padLeft(8)} ${'grid build ms'.padLeft(14)} | ${'cull lin us'.padLeft(12)} ${'cull grid us'.padLeft(13)} | ${'hit lin us'.padLeft(11)} ${'hit grid us'.padLeft(12)} | ${'erase lin us'.padLeft(13)} ${'erase grid us'.padLeft(13)}');
  for (final n in sizes) {
    final g = Stopwatch()..start();
    final scene = generateScene(SceneSpec(strokes: n, rects: n ~/ 20, texts: n ~/ 20));
    final genMs = g.elapsedMilliseconds;
    final side = SceneSpec(strokes: n).side;
    final lin = LinearIndex(scene.items);
    final b = Stopwatch()..start();
    final grid = GridIndex(scene.items);
    final buildMs = b.elapsedMilliseconds;
    final rng = math.Random(9);
    final pts = [for (var i = 0; i < 512; i++) (rng.nextDouble() * side, rng.nextDouble() * side)];
    var sink = 0;
    final cullLin = timeUs(400, (i) => sink += lin.countInRect(pts[i % 512].$1, pts[i % 512].$2, pts[i % 512].$1 + 1000, pts[i % 512].$2 + 700));
    final cullGrid = timeUs(400, (i) => sink += grid.countInRect(pts[i % 512].$1, pts[i % 512].$2, pts[i % 512].$1 + 1000, pts[i % 512].$2 + 700));
    final hitLin = timeUs(400, (i) => sink += lin.hitPoint(pts[i % 512].$1, pts[i % 512].$2, 6));
    final hitGrid = timeUs(400, (i) => sink += grid.hitPoint(pts[i % 512].$1, pts[i % 512].$2, 6));
    final erLin = timeUs(400, (i) => sink += lin.eraseSweep(pts[i % 512].$1, pts[i % 512].$2, pts[i % 512].$1 + 30, pts[i % 512].$2 + 5, 8));
    final erGrid = timeUs(400, (i) => sink += grid.eraseSweep(pts[i % 512].$1, pts[i % 512].$2, pts[i % 512].$1 + 30, pts[i % 512].$2 + 5, 8));
    p('${n.toString().padLeft(8)} ${genMs.toString().padLeft(8)} ${buildMs.toString().padLeft(14)} | ${cullLin.toStringAsFixed(1).padLeft(12)} ${cullGrid.toStringAsFixed(1).padLeft(13)} | ${hitLin.toStringAsFixed(1).padLeft(11)} ${hitGrid.toStringAsFixed(1).padLeft(12)} | ${erLin.toStringAsFixed(1).padLeft(13)} ${erGrid.toStringAsFixed(1).padLeft(13)}');
    if (sink == -1) p('unreachable');
  }
  Directory('results').createSync(recursive: true);
  File('results/index_bench.txt').writeAsStringSync(out.toString());
}

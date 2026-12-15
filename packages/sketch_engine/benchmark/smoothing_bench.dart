// Smoothing strategies compared, and corner detection quality on synthetic polylines with known corners.
//   dart compile exe benchmark/smoothing_bench.dart -o build/smoothing_bench.exe && build/smoothing_bench.exe
import 'dart:io';
import 'dart:math' as math;

import 'package:sketch_engine/sketch_engine.dart';

import 'gen.dart';

void main() {
  final out = StringBuffer();
  void p(String s) {
    stdout.writeln(s);
    out.writeln(s);
  }

  p('smoothing_bench ${DateTime.now().toIso8601String()}  ${Platform.operatingSystem}  cpus=${Platform.numberOfProcessors}');

  // 1. Throughput.
  final strokes = genScene(const GenSpec(strokes: 3000)).elements.values.whereType<InkStrokeElement>().toList();
  p('\n1. Outline cost, ${strokes.length} generated strokes (mean 100 samples), width 4, microseconds per stroke');
  for (final s in SmoothingStrategy.values) {
    final brush = BrushConfig(smoothing: SmoothingConfig(strategy: s));
    for (final e in strokes.take(50)) {
      buildOutline(e.ink, brush);
    }
    final sw = Stopwatch()..start();
    var verbs = 0;
    for (final e in strokes) {
      verbs += buildOutline(e.ink, brush).verbCount;
    }
    p('   ${s.name.padRight(18)} ${(sw.elapsedMicroseconds / strokes.length).toStringAsFixed(1).padLeft(7)} us/stroke   ${(verbs / strokes.length).toStringAsFixed(0).padLeft(5)} path verbs/stroke');
  }

  // 2. False corners on smooth strokes.
  p('\n2. Corners reported on smooth generated strokes (there are none by construction), window = 1.5 x width');
  for (final angle in [40.0, 55.0, 70.0, 90.0]) {
    var total = 0, withAny = 0;
    for (final e in strokes) {
      final xs = e.ink.x.toList(), ys = e.ink.y.toList();
      final c = detectCorners(xs, ys, 6, angle * math.pi / 180);
      total += c.length;
      if (c.isNotEmpty) withAny++;
    }
    p('   threshold ${angle.toStringAsFixed(0).padLeft(3)} deg: ${total.toString().padLeft(5)} corners in ${strokes.length} strokes, ${(100 * withAny / strokes.length).toStringAsFixed(2)} % of strokes affected');
  }

  // 3. Recall and precision on polylines with known corners.
  p('\n3. Corner detection on synthetic polylines with known corners (1-4 corners, turns 60-120 degrees, segments 40-120 units)');
  p('   Recall = true corners found within 6 units of the vertex. A reported corner farther than 12 units from every vertex is a false positive.');
  p('   ${'turn thr'.padRight(9)} ${'noise'.padRight(6)} ${'step'.padRight(5)} ${'recall'.padLeft(8)} ${'false pos / stroke'.padLeft(19)}');
  for (final thr in [40.0, 55.0, 70.0]) {
    for (final noise in [0.0, 0.25, 0.6]) {
      for (final step in [1.0, 2.5, 5.0]) {
        final rng = math.Random(100 + (thr + noise * 10 + step).round());
        var truth = 0, found = 0, fp = 0;
        const trials = 300;
        for (var t = 0; t < trials; t++) {
          final k = 1 + rng.nextInt(4);
          var x = 0.0, y = 0.0, heading = rng.nextDouble() * 2 * math.pi;
          final xs = <double>[x], ys = <double>[y];
          final vertices = <(double, double)>[];
          for (var seg = 0; seg <= k; seg++) {
            final len = 40 + rng.nextDouble() * 80;
            final n = (len / step).round();
            for (var i = 1; i <= n; i++) {
              x += math.cos(heading) * len / n;
              y += math.sin(heading) * len / n;
              xs.add(x + (rng.nextDouble() - 0.5) * 2 * noise);
              ys.add(y + (rng.nextDouble() - 0.5) * 2 * noise);
            }
            if (seg < k) {
              vertices.add((x, y));
              final turn = (60 + rng.nextDouble() * 60) * math.pi / 180 * (rng.nextBool() ? 1 : -1);
              heading += turn;
            }
          }
          final c = detectCorners(xs, ys, 6, thr * math.pi / 180);
          truth += vertices.length;
          for (final v in vertices) {
            if (c.any((i) => math.sqrt(math.pow(xs[i] - v.$1, 2) + math.pow(ys[i] - v.$2, 2)) < 6)) found++;
          }
          for (final i in c) {
            if (vertices.every((v) => math.sqrt(math.pow(xs[i] - v.$1, 2) + math.pow(ys[i] - v.$2, 2)) > 12)) fp++;
          }
        }
        p('   ${thr.toStringAsFixed(0).padRight(9)} ${noise.toString().padRight(6)} ${step.toString().padRight(5)} ${(100 * found / truth).toStringAsFixed(1).padLeft(7)}% ${(fp / trials).toStringAsFixed(3).padLeft(19)}');
      }
    }
  }
  Directory('results').createSync(recursive: true);
  File('results/smoothing_bench.txt').writeAsStringSync(out.toString());
}

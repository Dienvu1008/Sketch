import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:sketch_engine/sketch_engine.dart' as se;
import 'package:sketch_flutter/sketch_flutter.dart';

/// Writes a review image (not an assertion about looks): the same strokes under the three smoothing strategies.
/// Rows: none, uniform, cornerPreserving. Columns: zigzag, check mark, loop with a tail, noisy square.
void main() {
  testWidgets('write smoothing comparison image for visual review', (t) async {
    final rng = math.Random(4);
    List<se.StrokeSample> poly(List<(double, double)> v, {double step = 1.5, double noise = 0.0}) {
      final out = <se.StrokeSample>[];
      var tm = 0;
      for (var i = 0; i + 1 < v.length; i++) {
        final dx = v[i + 1].$1 - v[i].$1, dy = v[i + 1].$2 - v[i].$2;
        final n = math.max(1, (math.sqrt(dx * dx + dy * dy) / step).round());
        for (var k = 0; k < n; k++) {
          out.add(se.StrokeSample(v[i].$1 + dx * k / n + (rng.nextDouble() - 0.5) * noise, v[i].$2 + dy * k / n + (rng.nextDouble() - 0.5) * noise, tm += 8000, pressure: 0.35 + 0.5 * math.sin(math.pi * (out.length % 90) / 90)));
        }
      }
      out.add(se.StrokeSample(v.last.$1, v.last.$2, tm += 8000, pressure: 0.4));
      return out;
    }

    final shapes = <List<se.StrokeSample>>[
      poly([(0, 40), (20, 0), (40, 40), (60, 0), (80, 40)], noise: 0.3),
      poly([(0, 20), (14, 38), (60, 0)], noise: 0.3),
      [
        for (var i = 0; i <= 160; i++)
          se.StrokeSample(30 + 28 * math.cos(i / 160 * 2 * math.pi * 1.15) + (i > 140 ? (i - 140) * 1.2 : 0), 24 + 20 * math.sin(i / 160 * 2 * math.pi * 1.15) * (1 - i / 700), i * 8000, pressure: 0.3 + 0.6 * math.sin(math.pi * i / 160))
      ],
      poly([(0, 0), (60, 0), (60, 40), (0, 40), (0, 0)], noise: 0.6),
    ];
    final strategies = [se.SmoothingStrategy.none, se.SmoothingStrategy.uniform, se.SmoothingStrategy.cornerPreserving];
    final els = <se.Element>[];
    for (var r = 0; r < strategies.length; r++) {
      for (var c = 0; c < shapes.length; c++) {
        els.add(se.InkStrokeElement(
          id: 'e$r$c',
          ink: se.InkData.fromSamples(shapes[c]),
          brush: se.BrushConfig(width: 6, smoothing: se.SmoothingConfig(strategy: strategies[r])),
          frame: se.Frame(20 + c * 110.0, 20 + r * 70.0),
          inputKind: se.InputKind.stylus,
        ));
      }
    }
    final scene = se.Scene(layers: [se.Layer(id: 'L', elementIds: [for (final e in els) e.id])], elements: {for (final e in els) e.id: e});
    final r = await t.runAsync(() => renderScenePng(scene, scale: 3, background: const ui.Color(0xFFFFFFFF)));
    final dir = Directory('../../docs/sketch/results')..createSync(recursive: true);
    File('${dir.path}/s2-smoothing-compare.png').writeAsBytesSync(r!.png);
    expect(r.png.length, greaterThan(1000));
  });
}

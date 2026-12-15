import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:sketch_engine/sketch_engine.dart' as se;
import 'package:sketch_flutter/sketch_flutter.dart';

import 'raster_helpers.dart';

void main() {
  group('width follows pressure (measured from pixels, through the production sink)', () {
    for (final zoom in [0.25, 1.0, 8.0, 32.0]) {
      testWidgets('constant pressure at zoom $zoom', (t) async {
        for (final p in [0.0, 0.5, 1.0]) {
          final el = straight('s', length: 200, width: 4, pressure: p, frame: const se.Frame(100, 50));
          // The line's middle (200, 50) lands at screen (400, 300).
          final view = se.ViewTransform(scale: zoom, ox: 400 - 200 * zoom, oy: 300 - 50 * zoom);
          final r = await rasterize(t, sceneOf([el]), view);
          final want = 4 * (0.4 + 0.6 * p) * zoom;
          expect((r.columnSum(400) - want).abs(), lessThan(1.0), reason: 'p=$p zoom=$zoom got ${r.columnSum(400)} want $want');
        }
      });
    }

    testWidgets('a pressure ramp', (t) async {
      final el = straight('s', width: 10, ramp: (u) => 0.1 + 0.8 * u, frame: const se.Frame(100, 50));
      final view = se.ViewTransform(scale: 2, ox: 400 - 200 * 2, oy: 300 - 50 * 2);
      final r = await rasterize(t, sceneOf([el]), view);
      for (final u in [0.2, 0.4, 0.6, 0.8]) {
        final col = ((100 + 200 * u) * 2 + view.ox).round();
        final want = 10 * (0.4 + 0.6 * (0.1 + 0.8 * u)) * 2;
        expect((r.columnSum(col) - want).abs(), lessThan(1.5), reason: 'u=$u');
      }
    });

    for (final zoom in [1.0, 32.0]) {
      testWidgets('a dot is a circle at zoom $zoom', (t) async {
        final el = se.InkStrokeElement(id: 'd', ink: se.InkData.fromSamples([const se.StrokeSample(0, 0, 0, pressure: 1)]), brush: const se.BrushConfig(width: 8));
        final r = await rasterize(t, sceneOf([el]), se.ViewTransform(scale: zoom, ox: 400, oy: 300));
        final want = math.pi * math.pow(4.0 * zoom, 2);
        expect((r.area - want).abs() / want, lessThan(zoom > 8 ? 0.005 : 0.04));
      });
    }
  });

  group('local-frame rendering at far coordinates (S1-2 regression)', () {
    // A vertical line at a far document x. The exact screen position of its centre is known.
    for (final far in [1e4, 1e5, 1e6, 1e7]) {
      for (final zoom in [7.3, 47.3]) {
        testWidgets('far=$far zoom=$zoom', (t) async {
          final docX = far + 0.37;
          final el = straight('s', length: 6, width: 0.5, pressure: 1, vertical: true, n: 20, frame: se.Frame(docX, 1000));
          final view = se.ViewTransform(scale: zoom, ox: 400 - docX * zoom, oy: 300 - 1003 * zoom);
          final r = await rasterize(t, sceneOf([el]), view);
          final err = (r.centroid.cx - 400).abs();
          // ignore: avoid_print
          print('far=$far zoom=$zoom local-frame error ${err.toStringAsFixed(4)} px');
          expect(err, lessThan(0.15));
        });
      }
    }

    testWidgets('the same far stroke rotated about its own origin stays put and keeps its width', (t) async {
      const far = 5e6 + 0.25;
      for (final rot in [0.0, math.pi / 6, math.pi / 2, 2.0]) {
        final el = straight('s', length: 40, width: 4, pressure: 1, frame: se.Frame(far, far, rot));
        final view = se.ViewTransform(scale: 5, ox: 400 - far * 5, oy: 300 - far * 5);
        final r = await rasterize(t, sceneOf([el]), view);
        // Centroid of a straight line of length 40 is its middle: origin + R(rot) * (20, 0).
        final ex = 400 + 5 * 20 * math.cos(rot), ey = 300 + 5 * 20 * math.sin(rot);
        expect((r.centroid.cx - ex).abs(), lessThan(0.5), reason: 'rot=$rot');
        expect((r.centroid.cy - ey).abs(), lessThan(0.5), reason: 'rot=$rot');
        expect(r.area, closeTo(40 * 4 * 5 * 5 + math.pi * 4 * 5 * 5 * 0, 0.12 * 40 * 4 * 25), reason: 'area is rotation independent (within caps and antialiasing)');
      }
    });
  });

  group('walker behavior through the real canvas', () {
    testWidgets('layer opacity and element opacity multiply into the pixels', (t) async {
      final box = se.ShapeElement(id: 'b', kind: se.ShapeKind.rectangle, width: 100, height: 100, fill: 0xFF000000, stroke: null, opacity: 0.5);
      final scene = se.Scene(layers: const [se.Layer(id: 'L', opacity: 0.5, elementIds: ['b'])], elements: {'b': box});
      final r = await rasterize(t, scene, const se.ViewTransform(ox: 10, oy: 10));
      expect(r.a(50, 50), closeTo(0.25, 0.02));
    });

    testWidgets('hidden layers are not drawn; culling skips elements outside the viewport', (t) async {
      final scene = se.Scene(
        layers: const [se.Layer(id: 'L', elementIds: ['a']), se.Layer(id: 'H', visible: false, elementIds: ['b'])],
        elements: {
          'a': const se.ShapeElement(id: 'a', kind: se.ShapeKind.rectangle, width: 50, height: 50, fill: 0xFF000000),
          'b': const se.ShapeElement(id: 'b', kind: se.ShapeKind.rectangle, width: 50, height: 50, fill: 0xFF000000, frame: se.Frame(200, 0)),
        },
      );
      final r = await rasterize(t, scene, const se.ViewTransform());
      expect(r.a(25, 25), 1);
      expect(r.a(225, 25), 0);
    });

    testWidgets('a group moves its children without rewriting them', (t) async {
      final e = se.SketchEditor(se.Scene.empty());
      for (final (id, x) in [('a', 0.0), ('b', 100.0)]) {
        e.apply(se.Edits.add('layer-1', se.ShapeElement(id: id, kind: se.ShapeKind.rectangle, width: 40, height: 40, fill: 0xFF000000, stroke: null, frame: se.Frame(x, 0))));
      }
      e.apply(se.Edits.group(e.scene, 'g', ['a', 'b']));
      e.apply(se.Edits.translate(e.scene, ['g'], 0, 200));
      final r = await rasterize(t, e.scene, const se.ViewTransform());
      expect(r.a(20, 220), 1);
      expect(r.a(120, 220), 1);
      expect(r.a(20, 20), 0);
    });
  });

  group('pointer adapter', () {
    test('kinds map one to one; trackpad is mouse-like; unknown stays unknown', () {
      expect(inputKindOf(ui.PointerDeviceKind.stylus), se.InputKind.stylus);
      expect(inputKindOf(ui.PointerDeviceKind.invertedStylus), se.InputKind.invertedStylus);
      expect(inputKindOf(ui.PointerDeviceKind.touch), se.InputKind.touch);
      expect(inputKindOf(ui.PointerDeviceKind.trackpad), se.InputKind.mouse);
      expect(inputKindOf(ui.PointerDeviceKind.unknown), se.InputKind.unknown);
    });
  });
}

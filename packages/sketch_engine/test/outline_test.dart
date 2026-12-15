import 'dart:math' as math;

import 'package:sketch_engine/sketch_engine.dart';
import 'package:test/test.dart';

import 'helpers.dart';

/// Points on the path's curves (8 steps per curve), enough to measure extents and widths.
List<(double, double)> flatten(OutlinePath p) {
  final pts = <(double, double)>[];
  var c = 0;
  var cx = 0.0, cy = 0.0;
  for (final cmd in p.cmds) {
    switch (cmd) {
      case 0:
      case 1:
        cx = p.coords[c];
        cy = p.coords[c + 1];
        pts.add((cx, cy));
        c += 2;
      case 2:
        final x1 = p.coords[c], y1 = p.coords[c + 1], x2 = p.coords[c + 2], y2 = p.coords[c + 3];
        for (var i = 1; i <= 8; i++) {
          final t = i / 8, u = 1 - t;
          pts.add((u * u * cx + 2 * u * t * x1 + t * t * x2, u * u * cy + 2 * u * t * y1 + t * t * y2));
        }
        cx = x2;
        cy = y2;
        c += 4;
      case 3:
        final x1 = p.coords[c], y1 = p.coords[c + 1], x2 = p.coords[c + 2], y2 = p.coords[c + 3], x3 = p.coords[c + 4], y3 = p.coords[c + 5];
        for (var i = 1; i <= 8; i++) {
          final t = i / 8, u = 1 - t;
          pts.add((
            u * u * u * cx + 3 * u * u * t * x1 + 3 * u * t * t * x2 + t * t * t * x3,
            u * u * u * cy + 3 * u * u * t * y1 + 3 * u * t * t * y2 + t * t * t * y3
          ));
        }
        cx = x3;
        cy = y3;
        c += 6;
      default:
        break;
    }
  }
  return pts;
}

(double, double, double, double) extent(Iterable<(double, double)> pts) {
  var l = double.infinity, t = double.infinity, r = -double.infinity, b = -double.infinity;
  for (final p in pts) {
    l = math.min(l, p.$1);
    r = math.max(r, p.$1);
    t = math.min(t, p.$2);
    b = math.max(b, p.$2);
  }
  return (l, t, r, b);
}

BrushConfig flat(SmoothingStrategy s, {double width = 8, int passes = 2}) =>
    BrushConfig(type: BrushType.basic, width: width, thinning: 0, missingPressure: MissingPressureMode.constant, smoothing: SmoothingConfig(strategy: s, passes: passes));

/// An "L": right for 100 units then down for 100 units, one sample per [step] units.
InkData lShape(double step) {
  final s = <StrokeSample>[];
  var t = 0;
  for (var x = 0.0; x < 100; x += step) {
    s.add(StrokeSample(x, 0, t += 8000));
  }
  for (var y = 0.0; y <= 100; y += step) {
    s.add(StrokeSample(100, y, t += 8000));
  }
  return InkData.fromSamples(s);
}

/// A "V": down-right to the apex at the top is y=0... the apex is the topmost point.
InkData vShape(double step) {
  final s = <StrokeSample>[];
  var t = 0;
  for (var i = 0.0; i < 50; i += step) {
    s.add(StrokeSample(-50 + i, 50 - i, t += 8000));
  }
  for (var i = 0.0; i <= 50; i += step) {
    s.add(StrokeSample(i, i, t += 8000));
  }
  return InkData.fromSamples(s);
}

void main() {
  group('detectCorners', () {
    List<double> xs(InkData d) => d.x.toList();
    List<double> ys(InkData d) => d.y.toList();
    final rad55 = 55 * math.pi / 180;

    test('finds the single corner of an L, independent of sampling rate', () {
      for (final step in [1.0, 2.0, 4.0]) {
        final d = lShape(step);
        final c = detectCorners(xs(d), ys(d), 6, rad55);
        expect(c.length, 1, reason: 'step $step');
        expect((d.x[c.single] - 100).abs() + d.y[c.single].abs(), lessThan(step * 2.5), reason: 'step $step');
      }
    });

    test('a smooth circle has no corners', () {
      final xs = [for (var i = 0; i <= 180; i++) 50 * math.cos(i * 2 * math.pi / 180)];
      final ys = [for (var i = 0; i <= 180; i++) 50 * math.sin(i * 2 * math.pi / 180)];
      expect(detectCorners(xs, ys, 6, rad55), isEmpty);
    });

    test('jitter on a straight line is not a corner', () {
      final rng = math.Random(4);
      final xs = [for (var i = 0; i < 200; i++) i * 1.0];
      final ys = [for (var i = 0; i < 200; i++) (rng.nextDouble() - 0.5) * 0.6];
      expect(detectCorners(xs, ys, 6, rad55), isEmpty);
    });

    test('a zigzag has one corner per apex and none at the ends', () {
      final xs = <double>[], ys = <double>[];
      for (var k = 0; k < 4; k++) {
        for (var i = 0; i < 20; i++) {
          xs.add(k * 40 + i * 2.0);
          ys.add(k.isEven ? i * 2.0 : 40 - i * 2.0);
        }
      }
      final c = detectCorners(xs, ys, 6, rad55);
      expect(c.length, 3);
      expect(c.contains(0), isFalse);
    });

    test('a tight smooth arc is not a corner, because its turn shrinks at finer scale', () {
      // Radius 5 circle sampled every 1 unit: over a 6 unit window it turns about 69 degrees (above the threshold),
      // but over a 3 unit window only about 34. A real corner turns the same at both scales.
      final xs = [for (var i = 0; i <= 120; i++) 5 * math.cos(i / 5)];
      final ys = [for (var i = 0; i <= 120; i++) 5 * math.sin(i / 5)];
      expect(detectCorners(xs, ys, 6, 55 * math.pi / 180), isEmpty);
      expect(detectCorners(xs, ys, 6, 55 * math.pi / 180, scaleConsistency: 0), isNotEmpty, reason: 'without the scale check the same arc is reported');
    });

    test('too short a path has none', () {
      expect(detectCorners([0, 1], [0, 1], 6, rad55), isEmpty);
    });
  });

  group('smoothing strategies compared (apex of a V, jitter on a line)', () {
    double apexTop(SmoothingStrategy s, double step) {
      final o = buildOutline(vShape(step), flat(s));
      return extent(flatten(o)).$2; // true apex at y=0; round pen radius 4 -> -4 when the apex is preserved
    }

    test('corner-preserving keeps the apex; uniform smoothing rounds it off', () {
      final results = <String, double>{};
      for (final s in SmoothingStrategy.values) {
        results[s.name] = apexTop(s, 1);
      }
      // ignore: avoid_print
      print('apex top (ideal -4.0): $results');
      expect(results['cornerPreserving']!, closeTo(-4, 0.2));
      expect(results['none']!, closeTo(-3.2, 0.2), reason: 'midpoint curves alone already round a 90 degree apex');
      expect(results['uniform']!, greaterThan(-2.6), reason: 'uniform smoothing pulls the apex further inward');
    });

    test('corner-preserving apex does not depend on the sampling rate', () {
      for (final step in [0.5, 1.0, 2.0, 4.0]) {
        expect(apexTop(SmoothingStrategy.cornerPreserving, step), closeTo(-4, 0.3), reason: 'step $step');
      }
    });

    test('both smoothing strategies reduce edge jitter versus none; corner-preserving is as good as uniform on a jittery line', () {
      final rng = math.Random(12);
      final s = [for (var i = 0; i < 200; i++) StrokeSample(i * 1.0, (rng.nextDouble() - 0.5) * 1.2, i * 8000)];
      final d = InkData.fromSamples(s);
      double edgeStd(SmoothingStrategy st) {
        final pts = flatten(buildOutline(d, flat(st, width: 6))).where((p) => p.$1 > 30 && p.$1 < 170 && p.$2 < 0).map((p) => p.$2).toList();
        final mean = pts.reduce((a, b) => a + b) / pts.length;
        return math.sqrt(pts.fold(0.0, (a, b) => a + (b - mean) * (b - mean)) / pts.length);
      }

      final none = edgeStd(SmoothingStrategy.none), uni = edgeStd(SmoothingStrategy.uniform), cp = edgeStd(SmoothingStrategy.cornerPreserving);
      // ignore: avoid_print
      print('edge std (jitter amplitude 0.6): none=$none uniform=$uni cornerPreserving=$cp');
      expect(uni, lessThan(none));
      expect(cp, lessThan(none));
      expect(cp, lessThan(uni * 1.5));
    });

    test('a corner is a round join: the joint is covered by both parts and the path stays one fill', () {
      final o = buildOutline(lShape(1), flat(SmoothingStrategy.cornerPreserving));
      expect(o.cmds.where((c) => c == 4).length, 2, reason: 'two closed subpaths, one per side of the corner');
      final (l, t, r, b) = extent(flatten(o));
      expect(r, closeTo(104, 0.2));
      expect(t, closeTo(-4, 0.2));
      expect(b, closeTo(104, 0.2));
      expect(l, closeTo(-4, 0.2));
    });

    test('raw samples are untouched by any strategy', () {
      final d = vShape(1);
      final before = InkData.fromSamples(d.toSamples());
      for (final s in SmoothingStrategy.values) {
        buildOutline(d, flat(s));
      }
      expect(d.contentEquals(before), isTrue);
    });
  });

  group('outline geometry', () {
    test('deterministic: identical input gives identical coordinates', () {
      final e = randomStroke(math.Random(5), 'a');
      final a = buildOutline(e.ink, e.brush), b = buildOutline(e.ink, e.brush);
      expect(a.cmds, b.cmds);
      expect(a.coords, b.coords);
    });

    test('a single sample is a circle of the brush radius', () {
      final d = InkData.fromSamples([const StrokeSample(10, 20, 0, pressure: 1)]);
      final (l, t, r, b) = extent(flatten(buildOutline(d, const BrushConfig(width: 10))));
      expect(r - l, closeTo(10, 0.05));
      expect(b - t, closeTo(10, 0.05));
    });

    double thicknessAtMid(double pressure, BrushConfig brush) {
      final d = InkData.fromSamples([for (var i = 0; i < 100; i++) StrokeSample(i * 2.0, 0, i * 8000, pressure: pressure)]);
      final pts = flatten(buildOutline(d, brush)).where((p) => (p.$1 - 100).abs() < 6).map((p) => p.$2);
      final (_, t, _, b) = extent(pts.map((p) => (0.0, p)));
      return b - t;
    }

    test('width follows pressure through the configured response (thinning 0.6, width 10)', () {
      const lin = BrushConfig(width: 10);
      expect(thicknessAtMid(1, lin), closeTo(10, 0.1));
      expect(thicknessAtMid(0, lin), closeTo(4, 0.1));
      expect(thicknessAtMid(0.5, lin), closeTo(7, 0.1));
      const gamma2 = BrushConfig(width: 10, pressureResponse: PressureResponse(gamma: 2));
      expect(thicknessAtMid(0.5, gamma2), closeTo(10 * (0.4 + 0.6 * 0.25), 0.1));
    });

    test('thinning 0 ignores pressure', () {
      const b = BrushConfig(width: 10, thinning: 0);
      expect(thicknessAtMid(0.1, b), closeTo(thicknessAtMid(1, b), 1e-9));
    });

    test('missing pressure: constant mode uses the configured value, speed mode is bounded and deterministic', () {
      final d = InkData.fromSamples([for (var i = 0; i < 100; i++) StrokeSample(i * 2.0, 0, i * 8000)]);
      double mid(BrushConfig b) {
        final pts = flatten(buildOutline(d, b)).where((p) => (p.$1 - 100).abs() < 6).map((p) => (0.0, p.$2));
        final (_, t, _, bt) = extent(pts);
        return bt - t;
      }

      const constant = BrushConfig(width: 10, missingPressure: MissingPressureMode.constant, missingPressureValue: 1);
      expect(mid(constant), closeTo(10, 0.1));
      const speed = BrushConfig(width: 10);
      final w = mid(speed);
      expect(w, inInclusiveRange(4, 10));
      expect(mid(speed), w);
    });

    test('taper narrows the end', () {
      final d = InkData.fromSamples([for (var i = 0; i < 100; i++) StrokeSample(i * 2.0, 0, i * 8000, pressure: 1)]);
      final o = buildOutline(d, const BrushConfig(width: 10, taperEnd: 60));
      final nearEnd = flatten(o).where((p) => p.$1 > 170 && p.$1 < 180).map((p) => p.$2);
      final (_, t, _, b) = extent(nearEnd.map((v) => (0.0, v)));
      expect(b - t, lessThan(8));
    });

    test('level of detail (maximum deviation) keeps the shape but drops vertices', () {
      final e = randomStroke(math.Random(9), 'x');
      final full = buildOutline(e.ink, e.brush);
      final lod = buildOutline(e.ink, e.brush, lodTolerance: 2);
      expect(lod.verbCount, lessThan(full.verbCount));
      final a = extent(flatten(full)), b = extent(flatten(lod));
      for (final (u, v) in [(a.$1, b.$1), (a.$2, b.$2), (a.$3, b.$3), (a.$4, b.$4)]) {
        expect((u - v).abs(), lessThan(8));
      }
    });

    test('scale factors stretch positions but not the pen width', () {
      final d = InkData.fromSamples([for (var i = 0; i < 20; i++) StrokeSample(i * 5.0, 0, i * 8000, pressure: 1)]);
      final (l, t, r, b) = extent(flatten(buildOutline(d, const BrushConfig(width: 6), scaleX: 3, scaleY: 1)));
      expect(r - l, closeTo(95 * 3 + 6, 0.2));
      expect(b - t, closeTo(6, 0.1));
    });

    test('property: the outline stays inside the element bounds for random strokes and brushes', () {
      final rng = math.Random(77);
      for (var i = 0; i < 200; i++) {
        final e = randomStroke(rng, 's$i');
        final brush = BrushConfig.forType(BrushType.values[rng.nextInt(4)], width: 1 + rng.nextDouble() * 20).copyWith(
          smoothing: SmoothingConfig(strategy: SmoothingStrategy.values[rng.nextInt(3)], passes: rng.nextInt(4)),
        );
        final el = e.copyWith(brush: brush);
        final b = el.localBounds!.inflate(brush.width * 1e-3); // cubic arc caps may overshoot a circle by 0.03 %
        for (final p in flatten(buildOutline(el.ink, brush))) {
          expect(b.containsPoint(p.$1, p.$2), isTrue, reason: 'stroke $i point $p outside $b');
        }
      }
    });
  });

  group('local-frame rendering (S1-2 regression)', () {
    test('a far-away element has the same small local geometry as one at the origin; only its transform is large', () {
      final samples = [for (var i = 0; i < 60; i++) StrokeSample(i * 2.0, 10 * math.sin(i / 6), i * 8000, pressure: 0.5)];
      final near = stroke('near', samples);
      final far = stroke('far', samples, frame: const Frame(1e6 + 0.37, -2e6 + 0.11));
      final scene = Scene.empty().withElements({'near': near, 'far': far}).withLayers([
        const Layer(id: 'layer-1', elementIds: ['near', 'far'])
      ]);
      final sink = RecordingSink();
      walkScene(scene, sink);
      expect(sink.paths.length, 2);
      expect(sink.paths[0].coords, sink.paths[1].coords, reason: 'geometry is identical in the local frame');
      expect(sink.paths[1].coords.every((v) => v.abs() < 200), isTrue, reason: 'no large numbers in path data');
      expect(sink.affines[1].tx, 1e6 + 0.37, reason: 'the large number lives in one float64 translation');
      expect(sink.affines[1].ty, -2e6 + 0.11);
    });

    test('document bounds of a far element are exact', () {
      final far = stroke('far', line(10, dx: 5), frame: const Frame(1e8, 1e8), brush: const BrushConfig(width: 4));
      final scene = Scene.empty().withElements({'far': far}).withLayers([
        const Layer(id: 'layer-1', elementIds: ['far'])
      ]);
      final b = scene.documentBounds('far')!;
      expect(b.left, closeTo(1e8 - 2, 1e-6));
      expect(b.right, closeTo(1e8 + 45 + 2, 1e-6));
    });
  });
}

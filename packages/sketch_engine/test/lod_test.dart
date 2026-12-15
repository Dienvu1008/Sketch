import 'dart:math' as math;

import 'package:sketch_engine/sketch_engine.dart';
import 'package:test/test.dart';

import 'helpers.dart';
import 'outline_test.dart' show extent, flatten;

double segDist(double px, double py, double ax, double ay, double bx, double by) {
  final dx = bx - ax, dy = by - ay;
  final l2 = dx * dx + dy * dy;
  var t = l2 == 0 ? 0.0 : ((px - ax) * dx + (py - ay) * dy) / l2;
  t = t < 0 ? 0 : (t > 1 ? 1 : t);
  return math.sqrt(math.pow(px - (ax + t * dx), 2) + math.pow(py - (ay + t * dy), 2));
}

/// Largest distance from any of the points (px, py) to the polyline through the kept indices.
double maxDeviation(List<double> xs, List<double> ys, List<int> keep) {
  var worst = 0.0;
  for (var i = 0; i < xs.length; i++) {
    var best = double.infinity;
    for (var k = 0; k + 1 < keep.length; k++) {
      best = math.min(best, segDist(xs[i], ys[i], xs[keep[k]], ys[keep[k]], xs[keep[k + 1]], ys[keep[k + 1]]));
    }
    worst = math.max(worst, best);
  }
  return worst;
}

BrushConfig fine(double w, {SmoothingStrategy s = SmoothingStrategy.cornerPreserving}) => BrushConfig(type: BrushType.basic, width: w, thinning: 0, missingPressure: MissingPressureMode.constant, smoothing: SmoothingConfig(strategy: s));

void main() {
  group('simplifyPolyline: tolerance is a maximum geometric deviation', () {
    test('property: every dropped point is within the tolerance of the simplified line; ends are kept', () {
      final rng = math.Random(21);
      for (var trial = 0; trial < 150; trial++) {
        final n = 3 + rng.nextInt(300);
        final xs = <double>[], ys = <double>[];
        var x = 0.0, y = 0.0;
        for (var i = 0; i < n; i++) {
          xs.add(x);
          ys.add(y);
          x += (rng.nextDouble() - 0.3) * 4;
          y += (rng.nextDouble() - 0.5) * 4;
        }
        final tol = [0.1, 0.5, 2.0, 8.0][trial % 4];
        final keep = simplifyPolyline(xs, ys, tolerance: tol);
        expect(keep.first, 0);
        expect(keep.last, n - 1);
        expect(maxDeviation(xs, ys, keep), lessThanOrEqualTo(tol + 1e-9), reason: 'trial $trial tolerance $tol');
        expect(keep.length, lessThanOrEqualTo(n));
      }
    });

    test('deterministic, sorted, and a straight run collapses to its two ends', () {
      final xs = [for (var i = 0; i < 100; i++) i * 1.0], ys = List<double>.filled(100, 5);
      expect(simplifyPolyline(xs, ys, tolerance: 0.01), [0, 99]);
      expect(simplifyPolyline(xs, ys, tolerance: 0.01), simplifyPolyline(xs, ys, tolerance: 0.01));
    });

    test('protected points survive even where they are within tolerance', () {
      final xs = [for (var i = 0; i < 50; i++) i * 1.0], ys = List<double>.filled(50, 0);
      final protect = List<bool>.filled(50, false)..[17] = true..[31] = true;
      expect(simplifyPolyline(xs, ys, tolerance: 5, protect: protect), [0, 17, 31, 49]);
    });

    test('a value channel (pressure) is preserved: a sudden change is kept although the line is straight', () {
      final xs = [for (var i = 0; i < 60; i++) i * 1.0], ys = List<double>.filled(60, 0);
      final v = [for (var i = 0; i < 60; i++) i < 30 ? 0.2 : 0.9];
      final without = simplifyPolyline(xs, ys, tolerance: 1);
      final withV = simplifyPolyline(xs, ys, tolerance: 1, values: v, valueTolerance: 0.05);
      expect(without, [0, 59]);
      expect(withV.length, greaterThan(2));
      expect(withV.any((i) => i >= 28 && i <= 31), isTrue);
    });

    test('degenerate inputs', () {
      expect(simplifyPolyline(const [], const [], tolerance: 1), isEmpty);
      expect(simplifyPolyline([1], [1], tolerance: 1), [0]);
      expect(simplifyPolyline([1, 2], [1, 2], tolerance: 1), [0, 1]);
    });
  });

  group('level of detail in the outline', () {
    test('never touches stored samples, and zero tolerance is exactly the full-fidelity outline', () {
      final e = randomStroke(math.Random(5), 'a');
      final before = InkData.fromSamples(e.ink.toSamples());
      final full = buildOutline(e.ink, e.brush);
      final zero = buildOutline(e.ink, e.brush, lodTolerance: 0);
      buildOutline(e.ink, e.brush, lodTolerance: 5);
      expect(zero.coords, full.coords);
      expect(zero.cmds, full.cmds);
      expect(e.ink.contentEquals(before), isTrue);
    });

    test('fewer vertices as tolerance grows; the outline always stays inside the element bounds', () {
      final rng = math.Random(8);
      for (var i = 0; i < 60; i++) {
        final e = randomStroke(rng, 's$i').copyWith(brush: fine(4));
        final counts = [for (final t in [0.0, 0.5, 2.0, 8.0]) buildOutline(e.ink, e.brush, lodTolerance: t).verbCount];
        for (var k = 1; k < counts.length; k++) {
          expect(counts[k], lessThanOrEqualTo(counts[k - 1]), reason: 'stroke $i counts $counts');
        }
        final b = e.localBounds!.inflate(0.05);
        for (final p in flatten(buildOutline(e.ink, e.brush, lodTolerance: 8))) {
          expect(b.containsPoint(p.$1, p.$2), isTrue);
        }
      }
    });

    test('outline extents move by no more than the tolerance', () {
      final rng = math.Random(31);
      for (var i = 0; i < 60; i++) {
        final e = randomStroke(rng, 's$i').copyWith(brush: fine(3));
        for (final tol in [0.5, 2.0]) {
          final a = extent(flatten(buildOutline(e.ink, e.brush))), b = extent(flatten(buildOutline(e.ink, e.brush, lodTolerance: tol)));
          for (final (u, v) in [(a.$1, b.$1), (a.$2, b.$2), (a.$3, b.$3), (a.$4, b.$4)]) {
            expect((u - v).abs(), lessThanOrEqualTo(tol + 0.3), reason: 'stroke $i tol $tol');
          }
        }
      }
    });
  });

  group('hazards for simplification (synthetic stand-ins; real handwriting is still to be checked)', () {
    test('a diacritic dot is still drawn, at its size', () {
      final dot = InkData.fromSamples([const StrokeSample(0, 0, 0, pressure: 0.8), const StrokeSample(0.4, 0.2, 8000, pressure: 0.8), const StrokeSample(0.2, 0.5, 16000, pressure: 0.8)]);
      final full = extent(flatten(buildOutline(dot, fine(3)))), lod = extent(flatten(buildOutline(dot, fine(3), lodTolerance: 4)));
      expect(lod.$3 - lod.$1, greaterThan(2.5), reason: 'still a visible mark');
      expect((full.$3 - lod.$3).abs(), lessThan(1));
      expect(buildOutline(dot, fine(3), lodTolerance: 4).isEmpty, isFalse);
    });

    test('a tiny stroke collapses to a short line but is never removed', () {
      final tiny = InkData.fromSamples([for (var i = 0; i < 12; i++) StrokeSample(i * 0.2, math.sin(i) * 0.1, i * 8000)]);
      final o = buildOutline(tiny, fine(2), lodTolerance: 10);
      expect(o.isEmpty, isFalse);
      final (l, t, r, b) = extent(flatten(o));
      expect(r - l, greaterThan(2));
      expect(b - t, greaterThan(1.5));
    });

    test('sharp direction changes stay sharp under simplification', () {
      final v = InkData.fromSamples([
        for (var i = 0; i < 50; i++) StrokeSample(-50.0 + i, 50.0 - i, i * 8000),
        for (var i = 0; i <= 50; i++) StrokeSample(i.toDouble(), i.toDouble(), (50 + i) * 8000),
      ]);
      final full = extent(flatten(buildOutline(v, fine(8)))).$2, lod = extent(flatten(buildOutline(v, fine(8), lodTolerance: 3))).$2;
      expect(full, closeTo(-4, 0.2));
      expect(lod, closeTo(full, 0.2), reason: 'the apex is a protected corner');
    });

    test('close parallel strokes do not merge: tolerance below half the gap keeps them apart', () {
      // Two gently wavy lines 3 units apart with a 1.2 unit pen.
      List<StrokeSample> wave(double y0) => [for (var i = 0; i < 200; i++) StrokeSample(i * 0.5, y0 + math.sin(i / 9) * 0.8, i * 8000)];
      final a = InkData.fromSamples(wave(0)), b = InkData.fromSamples(wave(3));
      const tol = 0.5; // gap 3 minus pen 1.2 leaves 1.8; two simplified lines can each move 0.5
      final fa = flatten(buildOutline(a, fine(1.2), lodTolerance: tol)), fb = flatten(buildOutline(b, fine(1.2), lodTolerance: tol));
      var closest = double.infinity;
      for (final p in fa) {
        for (final q in fb) {
          closest = math.min(closest, math.sqrt(math.pow(p.$1 - q.$1, 2) + math.pow(p.$2 - q.$2, 2)));
        }
      }
      expect(closest, greaterThan(0.3), reason: 'a visible gap remains between the outlines');
    });

    test('a tight loop stays a loop', () {
      final loop = InkData.fromSamples([for (var i = 0; i <= 80; i++) StrokeSample(6 * math.cos(i / 80 * 2 * math.pi), 6 * math.sin(i / 80 * 2 * math.pi), i * 8000)]);
      final full = extent(flatten(buildOutline(loop, fine(2)))), lod = extent(flatten(buildOutline(loop, fine(2), lodTolerance: 0.4)));
      // The tolerance bounds the centerline polyline. Midpoint curves and smoothing then round a tight curve a little more:
      // here (radius 6, tolerance 0.4) the extents shrink by 1.1, 2.7 times the tolerance. Documented in ADR-0010.
      expect(lod.$3 - lod.$1, closeTo(full.$3 - full.$1, 3 * 0.4 + 0.1));
      expect(lod.$4 - lod.$2, closeTo(full.$4 - full.$2, 3 * 0.4 + 0.1));
    });
  });
}

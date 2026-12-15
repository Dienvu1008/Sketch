import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:s1_spikes/core/view.dart';

void main() {
  group('S1-2 viewport math (float64)', () {
    test('toDocument inverts toScreen over the whole zoom range', () {
      final rng = math.Random(3);
      for (var i = 0; i < 20000; i++) {
        final s = math.exp(rng.nextDouble() * (math.log(ViewTransform.maxScale / ViewTransform.minScale))) * ViewTransform.minScale;
        final v = ViewTransform(scale: s, ox: (rng.nextDouble() - 0.5) * 1e6, oy: (rng.nextDouble() - 0.5) * 1e6);
        final dx = (rng.nextDouble() - 0.5) * 1e6, dy = (rng.nextDouble() - 0.5) * 1e6;
        final (sx, sy) = v.toScreen(dx, dy);
        final (bx, by) = v.toDocument(sx, sy);
        expect((bx - dx).abs(), lessThan(1e-6), reason: 'x scale $s');
        expect((by - dy).abs(), lessThan(1e-6), reason: 'y scale $s');
      }
    });

    test('1,000 random zoom/pan steps keep the focal document point fixed (< 1e-6 doc units)', () {
      final rng = math.Random(11);
      var v = const ViewTransform();
      var worst = 0.0;
      for (var i = 0; i < 1000; i++) {
        final fx = rng.nextDouble() * 1200, fy = rng.nextDouble() * 800;
        final before = v.toDocument(fx, fy);
        v = v.zoomedByAt(fx, fy, math.exp((rng.nextDouble() - 0.5) * 0.8));
        final after = v.toDocument(fx, fy);
        // Only meaningful when the scale was not clamped; a clamp still must keep the focal point.
        worst = math.max(worst, math.max((after.$1 - before.$1).abs(), (after.$2 - before.$2).abs()));
        v = v.panned((rng.nextDouble() - 0.5) * 300, (rng.nextDouble() - 0.5) * 300);
      }
      // ignore: avoid_print
      print('worst focal drift over 1000 steps: $worst doc units, final $v');
      expect(worst, lessThan(1e-6));
    });

    test('100,000 zoom in/out round trips: accumulated drift of a fixed document point', () {
      var v = const ViewTransform(ox: 300, oy: 200);
      const doc = (123.456, -789.012);
      final screenBefore = v.toScreen(doc.$1, doc.$2);
      final rng = math.Random(5);
      for (var i = 0; i < 100000; i++) {
        final fx = rng.nextDouble() * 1000, fy = rng.nextDouble() * 700;
        final f = 1.0 + rng.nextDouble() * 0.5;
        v = v.zoomedByAt(fx, fy, f).zoomedByAt(fx, fy, 1 / f);
      }
      final screenAfter = v.toScreen(doc.$1, doc.$2);
      final err = math.max((screenAfter.$1 - screenBefore.$1).abs(), (screenAfter.$2 - screenBefore.$2).abs());
      // ignore: avoid_print
      print('drift after 100,000 in/out pairs: $err screen px, scale ${v.scale}');
      expect(err, lessThan(0.001), reason: 'must stay far below a visible 0.1 px');
    });

    test('scale is clamped and fit centers the content', () {
      expect(const ViewTransform().zoomedAt(0, 0, 1e9).scale, ViewTransform.maxScale);
      expect(const ViewTransform().zoomedAt(0, 0, 1e-9).scale, ViewTransform.minScale);
      final v = ViewTransform.fit(0, 0, 1000, 500, 800, 600);
      final (cx, cy) = v.toScreen(500, 250);
      expect(cx, closeTo(400, 1e-9));
      expect(cy, closeTo(300, 1e-9));
    });
  });
}

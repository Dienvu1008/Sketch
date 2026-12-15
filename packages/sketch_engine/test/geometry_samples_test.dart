import 'dart:math' as math;
import 'dart:typed_data';

import 'package:sketch_engine/sketch_engine.dart';
import 'package:test/test.dart';

double f32(double v) => (Float32List(1)..[0] = v)[0];

void main() {
  group('Affine and Frame', () {
    test('multiply applies the right operand first and invert undoes it', () {
      final m = Affine.translation(10, 20).multiply(Affine.rotation(math.pi / 3)).multiply(Affine.scale(2, 3));
      final (x, y) = m.apply(1.5, -2.5);
      final (bx, by) = m.invert()!.apply(x, y);
      expect(bx, closeTo(1.5, 1e-12));
      expect(by, closeTo(-2.5, 1e-12));
    });

    test('singular matrices have no inverse', () {
      expect(Affine.scale(0, 1).invert(), isNull);
    });

    test('applyToRect bounds a rotated rectangle', () {
      final r = Affine.rotation(math.pi / 2).applyToRect(const Rect(0, 0, 10, 4));
      expect(r.left, closeTo(-4, 1e-12));
      expect(r.right, closeTo(0, 1e-12));
      expect(r.bottom, closeTo(10, 1e-12));
    });

    test('Frame.composedWith equals composing the matrices', () {
      const child = Frame(5, 7, 0.4), parent = Frame(100, -50, 1.1);
      final c = child.composedWith(parent);
      final viaMatrix = parent.toAffine().multiply(child.toAffine());
      final direct = c.toAffine();
      for (final (px, py) in [(0.0, 0.0), (3.0, 4.0), (-9.0, 2.5)]) {
        final a = viaMatrix.apply(px, py), b = direct.apply(px, py);
        expect(a.$1, closeTo(b.$1, 1e-9));
        expect(a.$2, closeTo(b.$2, 1e-9));
      }
    });

    test('translating a frame never touches rotation', () {
      expect(const Frame(1, 2, 0.5).translated(3, 4), const Frame(4, 6, 0.5));
    });
  });

  group('ViewTransform (S1-2 findings kept as regression tests)', () {
    test('toDocument inverts toScreen over the whole zoom range', () {
      final rng = math.Random(3);
      for (var i = 0; i < 20000; i++) {
        final s = math.exp(rng.nextDouble() * math.log(ViewTransform.maxScale / ViewTransform.minScale)) * ViewTransform.minScale;
        final v = ViewTransform(scale: s, ox: (rng.nextDouble() - 0.5) * 1e6, oy: (rng.nextDouble() - 0.5) * 1e6);
        final dx = (rng.nextDouble() - 0.5) * 1e6, dy = (rng.nextDouble() - 0.5) * 1e6;
        final (sx, sy) = v.toScreen(dx, dy);
        final (bx, by) = v.toDocument(sx, sy);
        expect((bx - dx).abs(), lessThan(1e-6));
        expect((by - dy).abs(), lessThan(1e-6));
      }
    });

    test('1,000 random zoom and pan steps keep the focal point fixed', () {
      final rng = math.Random(11);
      var v = const ViewTransform();
      var worst = 0.0;
      for (var i = 0; i < 1000; i++) {
        final fx = rng.nextDouble() * 1200, fy = rng.nextDouble() * 800;
        final before = v.toDocument(fx, fy);
        v = v.zoomedByAt(fx, fy, math.exp((rng.nextDouble() - 0.5) * 0.8));
        final after = v.toDocument(fx, fy);
        worst = math.max(worst, math.max((after.$1 - before.$1).abs(), (after.$2 - before.$2).abs()));
        v = v.panned((rng.nextDouble() - 0.5) * 300, (rng.nextDouble() - 0.5) * 300);
      }
      expect(worst, lessThan(1e-6));
    });

    test('scale clamps and fit centers', () {
      expect(const ViewTransform().zoomedAt(0, 0, 1e9).scale, ViewTransform.maxScale);
      final v = ViewTransform.fit(const Rect(0, 0, 1000, 500), 800, 600);
      final (cx, cy) = v.toScreen(500, 250);
      expect(cx, closeTo(400, 1e-9));
      expect(cy, closeTo(300, 1e-9));
    });

    test('element translation is small even when the offset and the document coordinate are huge', () {
      const v = ViewTransform(scale: 47.3);
      const docX = 1e6 + 0.37;
      final view = ViewTransform(scale: 47.3, ox: 400 - docX * 47.3, oy: 0);
      final (tx, _) = view.elementTranslation(docX, 0);
      expect(tx, closeTo(400, 1e-6), reason: 'the matrix that reaches the GPU holds a screen-sized number');
      expect(v.scale, 47.3);
    });
  });

  group('InkData', () {
    test('columnar storage reproduces the samples exactly', () {
      final src = [
        const StrokeSample(0.1, 0.2, 5, pressure: 0.3, tilt: 0.4),
        const StrokeSample(1, 2, 6),
        const StrokeSample(-0.0, 5e-324, 7, pressure: 0.0, azimuth: 3.0),
      ];
      final d = InkData.fromSamples(src);
      expect(d.toSamples(), src);
      expect(d.hasPressure, isTrue);
      expect(d.tilt, isNotNull);
    });

    test('an optional column that is absent everywhere is not allocated', () {
      final d = InkData.fromSamples([const StrokeSample(0, 0, 0), const StrokeSample(1, 1, 1)]);
      expect(d.pressure, isNull);
      expect(d.tilt, isNull);
      final all = InkData.fromColumns(
        x: Float64List(2),
        y: Float64List(2),
        t: Int64List(2),
        pressure: Float64List.fromList([double.nan, double.nan]),
      );
      expect(all.pressure, isNull, reason: 'canonical form');
    });

    test('non-finite coordinates are rejected', () {
      expect(() => InkData.fromSamples([StrokeSample(double.nan, 0, 0)]), throwsArgumentError);
      expect(() => InkData.fromSamples([StrokeSample(0, double.infinity, 0)]), throwsArgumentError);
    });

    test('contentEquals compares bits of values and presence', () {
      final a = InkData.fromSamples([const StrokeSample(1, 2, 3, pressure: 0.5)]);
      final b = InkData.fromSamples([const StrokeSample(1, 2, 3, pressure: 0.5)]);
      final c = InkData.fromSamples([const StrokeSample(1, 2, 3, pressure: 0.5000000000000001)]);
      expect(a.contentEquals(b), isTrue);
      expect(a.contentEquals(c), isFalse);
    });
  });

  group('pressure normalization', () {
    test('mouse, touch and unknown never carry pressure; max <= min means none', () {
      expect(normalizePressure(1, 1, 1, InputKind.mouse), isNull);
      expect(normalizePressure(0.7, 0, 1, InputKind.touch), isNull);
      expect(normalizePressure(0.7, 0, 1, InputKind.unknown), isNull);
      expect(normalizePressure(1, 1, 1, InputKind.stylus), isNull);
    });

    test('value is (raw-min)/(max-min), unrounded, for any reported range', () {
      const raw = 0.123456789012345;
      expect(normalizePressure(raw, 0, 1, InputKind.stylus), raw);
      expect(normalizePressure(333, 0, 1024, InputKind.stylus), 333 / 1024);
      expect(normalizePressure(f32(0.4567891), 0, 1, InputKind.invertedStylus), f32(0.4567891));
    });

    test('clamps and rejects non-finite values', () {
      expect(normalizePressure(-0.2, 0, 1, InputKind.stylus), 0.0);
      expect(normalizePressure(1.4, 0, 1, InputKind.stylus), 1.0);
      expect(normalizePressure(double.nan, 0, 1, InputKind.stylus), isNull);
    });
  });
}

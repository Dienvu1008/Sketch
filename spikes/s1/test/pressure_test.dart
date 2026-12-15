import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:s1_spikes/core/sample.dart';

double f32(double v) => (Float32List(1)..[0] = v)[0];

void main() {
  group('S1-1 pressure normalization', () {
    test('mouse and touch never carry pressure', () {
      expect(normalizePressure(1, 1, 1, InputKind.mouse), isNull);
      expect(normalizePressure(0.7, 0, 1, InputKind.touch), isNull);
      expect(normalizePressure(0.7, 0, 1, InputKind.unknown), isNull);
    });

    test('stylus without a usable range (max <= min) has no pressure', () {
      expect(normalizePressure(1, 1, 1, InputKind.stylus), isNull);
      expect(normalizePressure(0.5, 1, 0.5, InputKind.stylus), isNull);
    });

    test('stylus value is (raw-min)/(max-min), unrounded', () {
      const raw = 0.123456789012345;
      expect(normalizePressure(raw, 0, 1, InputKind.stylus), raw);
      // Another reported range: 0..1024 (a driver that reports levels instead of a fraction).
      expect(normalizePressure(333, 0, 1024, InputKind.stylus), 333 / 1024);
      expect(normalizePressure(f32(0.4567891), 0, 1, InputKind.invertedStylus), f32(0.4567891));
    });

    test('clamps to 0..1 and rejects non-finite input', () {
      expect(normalizePressure(-0.2, 0, 1, InputKind.stylus), 0.0);
      expect(normalizePressure(1.4, 0, 1, InputKind.stylus), 1.0);
      expect(normalizePressure(double.nan, 0, 1, InputKind.stylus), isNull);
      expect(normalizePressure(0.5, 0, double.infinity, InputKind.stylus), isNull);
    });
  });

  group('S1-1 raw sample serialization', () {
    InkStroke strokeOf(List<StrokeSample> s) => InkStroke(id: 'a', samples: s, kind: InputKind.stylus);

    test('10,000 random samples round-trip bit-exactly, including float32-origin and extreme values', () {
      final rng = math.Random(7);
      final samples = <StrokeSample>[];
      for (var i = 0; i < 10000; i++) {
        // Android reports float32 pressure; a float32 widened to double must survive unchanged.
        final p = i % 3 == 0 ? f32(rng.nextDouble()) : (i % 3 == 1 ? rng.nextDouble() : null);
        samples.add(StrokeSample(
          (rng.nextDouble() - 0.5) * 1e6,
          (rng.nextDouble() - 0.5) * 1e6,
          i * 8333 + rng.nextInt(50),
          pressure: p,
          tilt: i % 5 == 0 ? rng.nextDouble() * math.pi / 2 : null,
          azimuth: i % 7 == 0 ? rng.nextDouble() * 2 * math.pi : null,
        ));
      }
      samples.addAll(const [
        StrokeSample(-0.0, 5e-324, 0, pressure: 5e-324),
        StrokeSample(1.7976931348623157e308, -1.7976931348623157e308, 1, pressure: 1.0),
        StrokeSample(0.1 + 0.2, 1 / 3, 2, pressure: 1 / 3),
      ]);
      final text = strokeOf(samples).encode();
      final back = InkStroke.decode(text);
      expect(back.samples.length, samples.length);
      for (var i = 0; i < samples.length; i++) {
        final a = samples[i], b = back.samples[i];
        expect(b.x.toString(), a.x.toString(), reason: 'x[$i]');
        expect(b.y.toString(), a.y.toString(), reason: 'y[$i]');
        expect(b.tMicros, a.tMicros);
        expect(b.pressure, a.pressure, reason: 'pressure[$i]');
        expect(b.tilt, a.tilt);
        expect(b.azimuth, a.azimuth);
      }
      // Deterministic: encoding the decoded stroke gives the same text.
      expect(back.encode(), text);
    });

    test('missing pressure stays missing, zero pressure stays zero', () {
      final back = InkStroke.decode(strokeOf(const [StrokeSample(1, 2, 3), StrokeSample(1, 2, 4, pressure: 0.0)]).encode());
      expect(back.samples[0].pressure, isNull);
      expect(back.samples[1].pressure, 0.0);
      expect(back.hasPressure, isTrue);
    });

    test('malformed samples are rejected, not repaired', () {
      InkStroke.decode(strokeOf(const []).encode()); // empty list is representable
      Map<String, Object?> withSamples(Object? s) => {...jsonDecode(strokeOf(const []).encode()) as Map<String, Object?>, 'samples': s};
      expect(() => InkStroke.fromJson(withSamples([[1, 2]])), throwsFormatException);
      expect(() => InkStroke.fromJson(withSamples([['x', 2, 3, null, null, null]])), throwsFormatException);
      expect(() => InkStroke.fromJson(withSamples([[1, 2, 3.5, null, null, null]])), throwsFormatException);
      expect(() => InkStroke.fromJson(withSamples('nope')), throwsFormatException);
      expect(() => InkStroke.fromJson({...withSamples([]), 'kind': 'laser'}), throwsFormatException);
      expect(() => InkStroke.fromJson({...withSamples([]), 'width': -1}), throwsFormatException);
    });

    test('bounds include half the base width', () {
      final s = InkStroke(id: 'b', baseWidth: 10, samples: const [StrokeSample(0, 0, 0), StrokeSample(100, 50, 1)]);
      expect(s.bounds, (l: -5.0, t: -5.0, r: 105.0, b: 55.0));
    });
  });
}

import 'dart:math' as math;

import 'sample.dart';
import 'scene.dart';

/// Parameters of the benchmark scene. Everything is derived from [seed], so a run is reproducible.
class SceneSpec {
  const SceneSpec({
    required this.strokes,
    this.seed = 1,
    this.meanSamples = 100,
    this.hz = 120,
    this.density = 0.0009,
    this.rects = 0,
    this.texts = 0,
    this.originX = 0,
    this.originY = 0,
  });

  final int strokes;
  final int seed;

  /// Samples per stroke, uniform in [0.4, 1.6] x mean. 100 samples at 120 Hz is a 0.83 s stroke,
  /// about one handwritten word or a short sketch line. 120 Hz is an assumption until the
  /// probe measures the real S Pen rate.
  final int meanSamples;
  final int hz;

  /// Strokes per square document unit. The canvas side is derived so density stays equal at every size.
  final double density;
  final int rects, texts;
  final double originX, originY;

  double get side => math.sqrt(strokes / density);
}

/// Handwriting-like strokes: a heading that turns smoothly, constant-ish speed with a bell speed profile,
/// pressure that rises and falls. Pressure is present for every stroke (stylus case).
SpikeScene generateScene(SceneSpec s) {
  final rng = math.Random(s.seed);
  final items = <SceneItem>[];
  final side = s.side;
  final dtMicros = (1e6 / s.hz).round();
  var tClock = 0;
  for (var i = 0; i < s.strokes; i++) {
    final n = (s.meanSamples * (0.4 + 1.2 * rng.nextDouble())).round().clamp(2, 100000);
    var x = s.originX + rng.nextDouble() * side;
    var y = s.originY + rng.nextDouble() * side;
    var heading = rng.nextDouble() * 2 * math.pi;
    var curve = (rng.nextDouble() - 0.5) * 0.12;
    final samples = <StrokeSample>[];
    final peak = 1.5 + rng.nextDouble() * 2.5; // document units per sample at mid-stroke
    for (var k = 0; k < n; k++) {
      final u = k / (n - 1);
      final speed = peak * (0.25 + 0.75 * math.sin(math.pi * u));
      final p = (0.15 + 0.8 * math.sin(math.pi * u)).clamp(0.0, 1.0).toDouble();
      samples.add(StrokeSample(x, y, tClock + k * dtMicros, pressure: p));
      curve += (rng.nextDouble() - 0.5) * 0.04;
      curve = curve.clamp(-0.2, 0.2).toDouble();
      heading += curve;
      x += math.cos(heading) * speed;
      y += math.sin(heading) * speed;
    }
    tClock += n * dtMicros + 200000;
    items.add(InkStroke(
      id: 's$i',
      samples: samples,
      kind: InputKind.stylus,
      color: 0xFF000000 | (rng.nextInt(0x606060)),
      baseWidth: 2 + rng.nextDouble() * 3,
    ).asItem);
  }
  for (var i = 0; i < s.rects; i++) {
    items.add(RectItem('r$i', s.originX + rng.nextDouble() * side, s.originY + rng.nextDouble() * side, 40 + rng.nextDouble() * 160, 30 + rng.nextDouble() * 120,
        fill: 0x22000000 | rng.nextInt(0xFFFFFF)));
  }
  for (var i = 0; i < s.texts; i++) {
    items.add(TextItem('t$i', s.originX + rng.nextDouble() * side, s.originY + rng.nextDouble() * side, 'Note $i: sketch benchmark', fontSize: 14 + rng.nextInt(14).toDouble()));
  }
  return SpikeScene(items);
}

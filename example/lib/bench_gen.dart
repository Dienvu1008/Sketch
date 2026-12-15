import 'dart:math' as math;
import 'dart:typed_data';

import 'package:sketch_engine/sketch_engine.dart';

/// Deterministic benchmark scene generator (seed fixed), shared by all benchmarks.
///
/// Strokes are handwriting-like: smooth heading changes, bell-shaped speed, rising and falling pressure.
/// [floatPressure] widens a float32 to double, which is what an Android pointer event delivers.
/// [quantizedCoords] snaps coordinates to a 1/64 grid: a best case for compression, not a claim about real devices.
class GenSpec {
  const GenSpec({
    required this.strokes,
    this.seed = 1,
    this.meanSamples = 100,
    this.hz = 120,
    this.density = 0.0009,
    this.floatPressure = true,
    this.quantizedCoords = false,
    this.withTiltAzimuth = false,
    this.shapes = 0,
    this.paletteSize = 0,
  });

  final int strokes, seed, meanSamples, hz, shapes;

  /// 0: every stroke gets its own random color (worst case for any batching). k > 0: colors come from a palette of k.
  final int paletteSize;
  final double density;
  final bool floatPressure, quantizedCoords, withTiltAzimuth;
  double get side => math.sqrt(strokes / density);
}

double _f32(double v) => (Float32List(1)..[0] = v)[0];

InkStrokeElement genStroke(math.Random rng, String id, GenSpec s, double side, int t0) {
  final n = (s.meanSamples * (0.4 + 1.2 * rng.nextDouble())).round().clamp(2, 1000000);
  final dt = (1e6 / s.hz).round();
  var x = rng.nextDouble() * side, y = rng.nextDouble() * side;
  final ox = x, oy = y;
  var heading = rng.nextDouble() * 2 * math.pi;
  var curve = (rng.nextDouble() - 0.5) * 0.12;
  final peak = 1.5 + rng.nextDouble() * 2.5;
  final xs = Float64List(n), ys = Float64List(n), ps = Float64List(n);
  final ts = Int64List(n);
  final tl = s.withTiltAzimuth ? Float64List(n) : null, az = s.withTiltAzimuth ? Float64List(n) : null;
  for (var k = 0; k < n; k++) {
    final u = k / (n - 1);
    final speed = peak * (0.25 + 0.75 * math.sin(math.pi * u));
    final p = (0.15 + 0.8 * math.sin(math.pi * u)).clamp(0.0, 1.0).toDouble();
    var lx = x - ox, ly = y - oy;
    if (s.quantizedCoords) {
      lx = (lx * 64).roundToDouble() / 64;
      ly = (ly * 64).roundToDouble() / 64;
    }
    xs[k] = lx;
    ys[k] = ly;
    ps[k] = s.floatPressure ? _f32(p) : p;
    ts[k] = t0 + k * dt + (rng.nextInt(7) - 3);
    if (tl != null) {
      tl[k] = _f32(0.6 + 0.1 * math.sin(k / 9.0));
      az![k] = _f32(1.2 + 0.2 * math.cos(k / 13.0));
    }
    curve = (curve + (rng.nextDouble() - 0.5) * 0.04).clamp(-0.2, 0.2).toDouble();
    heading += curve;
    x += math.cos(heading) * speed;
    y += math.sin(heading) * speed;
  }
  return InkStrokeElement(
    id: id,
    ink: InkData.fromColumns(x: xs, y: ys, t: ts, pressure: ps, tilt: tl, azimuth: az),
    brush: BrushConfig(width: 2 + rng.nextDouble() * 3),
    color: s.paletteSize > 0 ? (0xFF000000 | (((rng.nextInt(s.paletteSize) * 0x1F3A5B) & 0x606060))) : 0xFF000000 | rng.nextInt(0x606060),
    inputKind: InputKind.stylus,
    frame: Frame(ox, oy),
  );
}

Scene genScene(GenSpec s) {
  final rng = math.Random(s.seed);
  final side = s.side;
  final elements = <String, Element>{};
  final ids = <String>[];
  var t = 0;
  for (var i = 0; i < s.strokes; i++) {
    final e = genStroke(rng, 's$i', s, side, t);
    t += e.ink.length * (1e6 / s.hz).round() + 200000;
    elements[e.id] = e;
    ids.add(e.id);
  }
  for (var i = 0; i < s.shapes; i++) {
    final e = ShapeElement(id: 'r$i', kind: ShapeKind.values[rng.nextInt(4)], width: 40 + rng.nextDouble() * 160, height: 30 + rng.nextDouble() * 120, fill: 0x22000000 | rng.nextInt(0xFFFFFF), frame: Frame(rng.nextDouble() * side, rng.nextDouble() * side));
    elements[e.id] = e;
    ids.add(e.id);
  }
  return Scene(layers: [Layer(id: 'layer-1', elementIds: ids)], elements: elements);
}

SketchDocument genDoc(GenSpec s) => SketchDocument(id: 'bench', title: 'bench', createdAt: DateTime.utc(2026), updatedAt: DateTime.utc(2026), scene: genScene(s));

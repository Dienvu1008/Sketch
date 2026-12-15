import 'dart:math' as math;

import 'sample.dart';

/// Path as flat arrays. Commands: 0 M(2) 1 L(2) 2 Q(4) 3 C(6) 4 Z(0).
/// Pure Dart so the same geometry feeds Flutter paths and SVG.
class OutlinePath {
  final List<int> cmds = [];
  final List<double> coords = [];

  void moveTo(double x, double y) {
    cmds.add(0);
    coords..add(x)..add(y);
  }

  void lineTo(double x, double y) {
    cmds.add(1);
    coords..add(x)..add(y);
  }

  void quadTo(double cx, double cy, double x, double y) {
    cmds.add(2);
    coords..add(cx)..add(cy)..add(x)..add(y);
  }

  void cubicTo(double a, double b, double c, double d, double x, double y) {
    cmds.add(3);
    coords..add(a)..add(b)..add(c)..add(d)..add(x)..add(y);
  }

  void close() => cmds.add(4);

  /// Circular arc around (cx, cy), from angle [a0], sweeping [sweep] radians, in
  /// 90 degree cubic pieces (max radial error about 0.03 percent of r).
  void arc(double cx, double cy, double r, double a0, double sweep) {
    final n = (sweep.abs() / (math.pi / 2)).ceil().clamp(1, 8);
    final step = sweep / n;
    final k = 4 / 3 * math.tan(step / 4);
    for (var i = 0; i < n; i++) {
      final a = a0 + step * i, b = a + step;
      final x0 = cx + r * math.cos(a), y0 = cy + r * math.sin(a);
      final x3 = cx + r * math.cos(b), y3 = cy + r * math.sin(b);
      cubicTo(x0 - k * r * math.sin(a), y0 + k * r * math.cos(a), x3 + k * r * math.sin(b), y3 - k * r * math.cos(b), x3, y3);
    }
  }

  String toSvgD({int digits = 3}) {
    final sb = StringBuffer();
    var c = 0;
    String f(double v) {
      final s = v.toStringAsFixed(digits);
      return s.contains('.') ? s.replaceFirst(RegExp(r'\.?0+$'), '') : s;
    }

    for (final cmd in cmds) {
      switch (cmd) {
        case 0:
          sb.write('M${f(coords[c])} ${f(coords[c + 1])}');
          c += 2;
        case 1:
          sb.write('L${f(coords[c])} ${f(coords[c + 1])}');
          c += 2;
        case 2:
          sb.write('Q${f(coords[c])} ${f(coords[c + 1])} ${f(coords[c + 2])} ${f(coords[c + 3])}');
          c += 4;
        case 3:
          sb.write('C${f(coords[c])} ${f(coords[c + 1])} ${f(coords[c + 2])} ${f(coords[c + 3])} ${f(coords[c + 4])} ${f(coords[c + 5])}');
          c += 6;
        case 4:
          sb.write('Z');
      }
    }
    return sb.toString();
  }
}

/// Parameters of the render-time stroke shape. None of this is stored in the
/// document; raw samples stay untouched.
class OutlineOptions {
  const OutlineOptions({
    this.thinning = 0.6,
    this.smoothingPasses = 2,
    this.minSpacingFactor = 0.2,
    this.taperStart = 0,
    this.taperEnd = 0,
  });

  /// 0: width ignores pressure. 0.6: radius runs from 40% (p=0) to 100% (p=1).
  final double thinning;

  /// Passes of a 1-2-1 kernel over positions (endpoints fixed).
  final int smoothingPasses;

  /// Samples closer than `width * factor` to the last kept one are dropped for rendering only.
  final double minSpacingFactor;
  final double taperStart;
  final double taperEnd;
}

/// Pressure used when a stroke has none: slower movement gives a thicker line.
/// Documented as a render heuristic; unit-tested for determinism and range.
double simulatedPressure(double dist, int dtMicros, double width) {
  if (dtMicros <= 0) return 0.6;
  final v = dist / (dtMicros / 1000.0); // doc units per ms
  final r = (v / (width * 1.5)).clamp(0.0, 1.0);
  return 0.85 - 0.5 * r;
}

/// Builds the filled outline of [samples] drawn with [width] (document units).
/// Returns a closed path. A single point (or all-coincident points) gives a circle.
OutlinePath buildOutline(List<StrokeSample> samples, double width, [OutlineOptions o = const OutlineOptions()]) {
  final path = OutlinePath();
  if (samples.isEmpty) return path;

  // 1. Decimate for rendering only.
  final minSp = width * o.minSpacingFactor;
  final xs = <double>[], ys = <double>[], ps = <double?>[], ts = <int>[];
  for (var i = 0; i < samples.length; i++) {
    final s = samples[i];
    final last = i == samples.length - 1;
    if (xs.isNotEmpty) {
      final d = math.sqrt(math.pow(s.x - xs.last, 2) + math.pow(s.y - ys.last, 2));
      if (d < minSp && !last) continue;
      if (last && d < 1e-9 && xs.length > 1) {
        // Duplicate end point: keep the earlier one but adopt the final pressure.
        ps[ps.length - 1] = s.pressure ?? ps.last;
        continue;
      }
    }
    xs.add(s.x);
    ys.add(s.y);
    ps.add(s.pressure);
    ts.add(s.tMicros);
  }
  final n = xs.length;
  final w2 = width / 2;

  // Pressure per kept point.
  final hasP = ps.any((p) => p != null);
  final pr = List<double>.filled(n, 0.6);
  for (var i = 0; i < n; i++) {
    if (hasP) {
      pr[i] = ps[i] ?? (i > 0 ? pr[i - 1] : 0.5);
    } else if (i > 0) {
      final d = math.sqrt(math.pow(xs[i] - xs[i - 1], 2) + math.pow(ys[i] - ys[i - 1], 2));
      final target = simulatedPressure(d, ts[i] - ts[i - 1], width);
      pr[i] = pr[i - 1] + (target - pr[i - 1]) * 0.4;
    } else {
      pr[i] = 0.6;
    }
  }

  // Degenerate: a dot.
  double len = 0;
  for (var i = 1; i < n; i++) {
    len += math.sqrt(math.pow(xs[i] - xs[i - 1], 2) + math.pow(ys[i] - ys[i - 1], 2));
  }
  if (n == 1 || len < 1e-9) {
    final r = w2 * (1 - o.thinning + o.thinning * pr[n - 1]);
    path.moveTo(xs[0] + r, ys[0]);
    path.arc(xs[0], ys[0], r, 0, 2 * math.pi);
    path.close();
    return path;
  }

  // 2. Smooth positions (1-2-1), endpoints fixed.
  var sx = List<double>.of(xs), sy = List<double>.of(ys);
  for (var pass = 0; pass < o.smoothingPasses && n > 2; pass++) {
    final nx = List<double>.of(sx), ny = List<double>.of(sy);
    for (var i = 1; i < n - 1; i++) {
      nx[i] = (sx[i - 1] + 2 * sx[i] + sx[i + 1]) / 4;
      ny[i] = (sy[i - 1] + 2 * sy[i] + sy[i + 1]) / 4;
    }
    sx = nx;
    sy = ny;
  }

  // 3. Radii with optional tapers (by arc length).
  final rad = List<double>.filled(n, 0);
  var acc = 0.0;
  for (var i = 0; i < n; i++) {
    if (i > 0) acc += math.sqrt(math.pow(sx[i] - sx[i - 1], 2) + math.pow(sy[i] - sy[i - 1], 2));
    var r = w2 * (1 - o.thinning + o.thinning * pr[i].clamp(0.0, 1.0));
    if (o.taperStart > 0 && acc < o.taperStart) r *= 0.2 + 0.8 * (acc / o.taperStart);
    if (o.taperEnd > 0 && len - acc < o.taperEnd) r *= 0.2 + 0.8 * ((len - acc) / o.taperEnd);
    rad[i] = r;
  }

  // 4. Normals from central tangents.
  final nxs = List<double>.filled(n, 0), nys = List<double>.filled(n, 0);
  for (var i = 0; i < n; i++) {
    final a = i == 0 ? 0 : i - 1, b = i == n - 1 ? n - 1 : i + 1;
    var tx = sx[b] - sx[a], ty = sy[b] - sy[a];
    final l = math.sqrt(tx * tx + ty * ty);
    if (l < 1e-12) {
      tx = i > 0 ? nys[i - 1] * -1 : 1; // inherit previous direction
      ty = i > 0 ? nxs[i - 1] : 0;
    } else {
      tx /= l;
      ty /= l;
    }
    nxs[i] = -ty;
    nys[i] = tx;
  }

  // 5. Left side forward with midpoint quadratics, end cap, right side back, start cap.
  double lx(int i) => sx[i] + nxs[i] * rad[i];
  double ly(int i) => sy[i] + nys[i] * rad[i];
  double rx(int i) => sx[i] - nxs[i] * rad[i];
  double ry(int i) => sy[i] - nys[i] * rad[i];

  path.moveTo(lx(0), ly(0));
  for (var i = 1; i < n - 1; i++) {
    path.quadTo(lx(i), ly(i), (lx(i) + lx(i + 1)) / 2, (ly(i) + ly(i + 1)) / 2);
  }
  path.lineTo(lx(n - 1), ly(n - 1));
  // End cap: from the left normal angle sweeping -pi through the forward direction.
  path.arc(sx[n - 1], sy[n - 1], rad[n - 1], math.atan2(nys[n - 1], nxs[n - 1]), -math.pi);
  for (var i = n - 2; i >= 1; i--) {
    path.quadTo(rx(i), ry(i), (rx(i) + rx(i - 1)) / 2, (ry(i) + ry(i - 1)) / 2);
  }
  path.lineTo(rx(0), ry(0));
  // Start cap: from the right normal angle sweeping -pi through the backward direction.
  path.arc(sx[0], sy[0], rad[0], math.atan2(-nys[0], -nxs[0]), -math.pi);
  path.close();
  return path;
}

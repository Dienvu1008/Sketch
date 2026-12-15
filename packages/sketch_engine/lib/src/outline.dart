import 'dart:math' as math;
import 'dart:typed_data';

import 'brush.dart';
import 'samples.dart';

/// A path as flat arrays so thousands of them stay cheap.
/// Commands: 0 M(2) 1 L(2) 2 Q(4) 3 C(6) 4 Z(0), coordinates in the owner's local frame.
/// Pure Dart: the same geometry feeds Flutter paths and SVG output.
class OutlinePath {
  final List<int> cmds = [];
  final List<double> coords = [];

  bool get isEmpty => cmds.isEmpty;
  int get verbCount => cmds.length;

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

  /// Circular arc around (cx, cy) starting at angle [a0] and turning by [sweep] radians, as cubic pieces of at
  /// most 90 degrees (radial error below 0.03 percent of the radius). Assumes the pen is already at the start point.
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

  /// A full circle as a closed subpath.
  void circle(double cx, double cy, double r) {
    moveTo(cx + r, cy);
    arc(cx, cy, r, 0, 2 * math.pi);
    close();
  }

  /// Bounds of all control points (a conservative bound of the curve).
  (double, double, double, double)? get controlBounds {
    if (coords.isEmpty) return null;
    var l = coords[0], t = coords[1], r = l, b = t;
    for (var i = 2; i < coords.length; i += 2) {
      final x = coords[i], y = coords[i + 1];
      if (x < l) l = x;
      if (x > r) r = x;
      if (y < t) t = y;
      if (y > b) b = y;
    }
    return (l, t, r, b);
  }

  String toSvgD({int digits = 3}) {
    final sb = StringBuffer();
    var c = 0;
    String f(double v) {
      final s = v.toStringAsFixed(digits);
      if (!s.contains('.')) return s;
      final t = s.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
      return t == '-0' ? '0' : t;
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

/// Indices of corners in a polyline: points where the path turns sharply, independent of the sampling rate.
///
/// The turn at a point is the angle between the chords to the points [window] of path length before and after it.
/// A point is a corner when that turn is at least [thresholdRadians] **and** the turn measured over half the window
/// is still at least [scaleConsistency] times as large. A real corner turns by the same angle at every scale; a tight
/// but smooth arc turns less when looked at more closely, so it is rejected. Points closer than a window to either end
/// are never corners, and neighbouring candidates within one window are reduced to the sharpest.
List<int> detectCorners(List<double> xs, List<double> ys, double window, double thresholdRadians, {double scaleConsistency = 0.7}) {
  final n = xs.length;
  if (n < 3 || window <= 0) return const [];
  final s = Float64List(n);
  for (var i = 1; i < n; i++) {
    s[i] = s[i - 1] + math.sqrt(math.pow(xs[i] - xs[i - 1], 2) + math.pow(ys[i] - ys[i - 1], 2));
  }

  // Largest j <= i with s[i] - s[j] >= w, or -1.
  int before(int i, double w) {
    var lo = 0, hi = i, ans = -1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      if (s[i] - s[mid] >= w) {
        ans = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return ans;
  }

  // Smallest j >= i with s[j] - s[i] >= w, or -1.
  int after(int i, double w) {
    var lo = i, hi = n - 1, ans = -1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      if (s[mid] - s[i] >= w) {
        ans = mid;
        hi = mid - 1;
      } else {
        lo = mid + 1;
      }
    }
    return ans;
  }

  double? turnAt(int i, double w) {
    final a = before(i, w), b = after(i, w);
    if (a < 0 || b < 0) return null;
    final ax = xs[i] - xs[a], ay = ys[i] - ys[a], bx = xs[b] - xs[i], by = ys[b] - ys[i];
    final la = math.sqrt(ax * ax + ay * ay), lb = math.sqrt(bx * bx + by * by);
    if (la < 1e-12 || lb < 1e-12) return null;
    return math.acos(((ax * bx + ay * by) / (la * lb)).clamp(-1.0, 1.0));
  }

  final cand = <(int, double)>[];
  for (var i = 1; i < n - 1; i++) {
    final turn = turnAt(i, window);
    if (turn == null || turn < thresholdRadians) continue;
    final fine = turnAt(i, window / 2);
    if (fine == null || fine < turn * scaleConsistency) continue;
    cand.add((i, turn));
  }
  cand.sort((p, q) => q.$2.compareTo(p.$2));
  final accepted = <int>[];
  for (final c in cand) {
    if (accepted.every((a) => (s[a] - s[c.$1]).abs() >= window)) accepted.add(c.$1);
  }
  accepted.sort();
  return accepted;
}

double _simulatedPressure(double dist, int dtMicros, double width) {
  if (dtMicros <= 0) return 0.6;
  final v = dist / (dtMicros / 1000.0);
  final r = (v / (width * 1.5)).clamp(0.0, 1.0);
  return 0.85 - 0.5 * r;
}

/// Builds the filled outline of a stroke, in the element's local frame, with the stroke's samples scaled by
/// ([scaleX], [scaleY]). Deterministic: the same stored samples and brush always give the same path.
///
/// [lodSpacing] (document units) drops samples closer than that to the previous kept sample, for rendering at
/// low zoom. It affects only this output; the stored samples are untouched.
///
/// A stroke with corners becomes several closed subpaths that share the corner point and have round ends, so a
/// corner is a round join. They are in one path: filling it once never double-blends translucent strokes.
OutlinePath buildOutline(InkData ink, BrushConfig brush, {double scaleX = 1, double scaleY = 1, double lodSpacing = 0}) {
  final path = OutlinePath();
  if (ink.length == 0) return path;
  final sm = brush.smoothing;
  final width = brush.width;
  final minSp = math.max(width * sm.minSpacingFactor, lodSpacing);

  // 1. Corners are found on the raw samples, so thinning them out cannot cut a corner off.
  final n0 = ink.length;
  final isCorner = List<bool>.filled(n0, false);
  if (sm.strategy == SmoothingStrategy.cornerPreserving && n0 >= 3) {
    final rx = List<double>.generate(n0, (i) => ink.x[i] * scaleX), ry = List<double>.generate(n0, (i) => ink.y[i] * scaleY);
    final found = detectCorners(rx, ry, math.max(width * sm.cornerWindowFactor, lodSpacing), sm.cornerAngleDegrees * math.pi / 180);
    for (final c in found) {
      isCorner[c] = true;
    }
  }

  // 2. Decimate for rendering only; corners and both ends are always kept.
  final xs = <double>[], ys = <double>[], ts = <int>[];
  final ps = <double?>[];
  final corners = <int>[]; // indices into the kept arrays
  for (var i = 0; i < n0; i++) {
    final x = ink.x[i] * scaleX, y = ink.y[i] * scaleY;
    final last = i == n0 - 1;
    if (xs.isNotEmpty) {
      final d = math.sqrt(math.pow(x - xs.last, 2) + math.pow(y - ys.last, 2));
      if (d < minSp && !last && !isCorner[i]) continue;
      if ((last || isCorner[i]) && d < 1e-9 && xs.length > 1) {
        ps[ps.length - 1] = ink.pressureAt(i) ?? ps.last;
        if (isCorner[i] && !last) corners.add(xs.length - 1);
        continue;
      }
    }
    if (isCorner[i] && !last && xs.isNotEmpty) corners.add(xs.length);
    xs.add(x);
    ys.add(y);
    ts.add(ink.t[i]);
    ps.add(ink.pressureAt(i));
  }
  final n = xs.length;
  final cornerIdx = (corners.where((c) => c > 0 && c < n - 1).toSet().toList()..sort());

  // 2. Effective pressure per kept point.
  final hasP = ps.any((p) => p != null);
  final pr = List<double>.filled(n, brush.missingPressureValue);
  for (var i = 0; i < n; i++) {
    if (hasP) {
      final raw = ps[i] ?? (i > 0 ? pr[i - 1] : 0.5);
      pr[i] = brush.pressureResponse.apply(raw);
    } else if (brush.missingPressure == MissingPressureMode.speed && i > 0) {
      final d = math.sqrt(math.pow(xs[i] - xs[i - 1], 2) + math.pow(ys[i] - ys[i - 1], 2));
      final target = _simulatedPressure(d, ts[i] - ts[i - 1], width);
      pr[i] = pr[i - 1] + (target - pr[i - 1]) * 0.4;
    }
  }

  // Dot.
  var len = 0.0;
  for (var i = 1; i < n; i++) {
    len += math.sqrt(math.pow(xs[i] - xs[i - 1], 2) + math.pow(ys[i] - ys[i - 1], 2));
  }
  double radiusAt(double p) => width / 2 * (1 - brush.thinning + brush.thinning * p.clamp(0.0, 1.0));
  if (n == 1 || len < 1e-9) {
    path.circle(xs[0], ys[0], radiusAt(pr[n - 1]));
    return path;
  }

  // 3. Smoothing, with corner points held fixed.
  final fixed = List<bool>.filled(n, false);
  fixed[0] = fixed[n - 1] = true;
  for (final c in cornerIdx) {
    fixed[c] = true;
  }
  var sx = List<double>.of(xs), sy = List<double>.of(ys);
  if (sm.strategy != SmoothingStrategy.none) {
    for (var pass = 0; pass < sm.passes && n > 2; pass++) {
      final nx = List<double>.of(sx), ny = List<double>.of(sy);
      for (var i = 1; i < n - 1; i++) {
        if (fixed[i]) continue;
        nx[i] = (sx[i - 1] + 2 * sx[i] + sx[i + 1]) / 4;
        ny[i] = (sy[i - 1] + 2 * sy[i] + sy[i + 1]) / 4;
      }
      sx = nx;
      sy = ny;
    }
  }

  // 4. Radii with tapers at the stroke's two ends.
  final rad = List<double>.filled(n, 0);
  var acc = 0.0;
  double total = 0;
  for (var i = 1; i < n; i++) {
    total += math.sqrt(math.pow(sx[i] - sx[i - 1], 2) + math.pow(sy[i] - sy[i - 1], 2));
  }
  for (var i = 0; i < n; i++) {
    if (i > 0) acc += math.sqrt(math.pow(sx[i] - sx[i - 1], 2) + math.pow(sy[i] - sy[i - 1], 2));
    var r = radiusAt(pr[i]);
    if (brush.taperStart > 0 && acc < brush.taperStart) r *= 0.2 + 0.8 * (acc / brush.taperStart);
    if (brush.taperEnd > 0 && total - acc < brush.taperEnd) r *= 0.2 + 0.8 * ((total - acc) / brush.taperEnd);
    rad[i] = r;
  }

  // 5. One closed subpath per corner-free run.
  final cuts = [0, ...cornerIdx, n - 1];
  for (var k = 0; k + 1 < cuts.length; k++) {
    _emitRun(path, sx, sy, rad, cuts[k], cuts[k + 1]);
  }
  return path;
}

void _emitRun(OutlinePath path, List<double> sx, List<double> sy, List<double> rad, int a, int b) {
  final m = b - a + 1;
  final nx = List<double>.filled(m, 0), ny = List<double>.filled(m, 0);
  for (var j = 0; j < m; j++) {
    final i0 = j == 0 ? a : a + j - 1, i1 = j == m - 1 ? b : a + j + 1;
    var tx = sx[i1] - sx[i0], ty = sy[i1] - sy[i0];
    final l = math.sqrt(tx * tx + ty * ty);
    if (l < 1e-12) {
      tx = j > 0 ? -ny[j - 1] : 1;
      ty = j > 0 ? nx[j - 1] : 0;
    } else {
      tx /= l;
      ty /= l;
    }
    nx[j] = -ty;
    ny[j] = tx;
  }
  double lx(int j) => sx[a + j] + nx[j] * rad[a + j];
  double ly(int j) => sy[a + j] + ny[j] * rad[a + j];
  double rx(int j) => sx[a + j] - nx[j] * rad[a + j];
  double ry(int j) => sy[a + j] - ny[j] * rad[a + j];

  path.moveTo(lx(0), ly(0));
  for (var j = 1; j < m - 1; j++) {
    path.quadTo(lx(j), ly(j), (lx(j) + lx(j + 1)) / 2, (ly(j) + ly(j + 1)) / 2);
  }
  path.lineTo(lx(m - 1), ly(m - 1));
  // End cap from the left normal, turning -pi through the forward direction.
  path.arc(sx[b], sy[b], rad[b], math.atan2(ny[m - 1], nx[m - 1]), -math.pi);
  for (var j = m - 2; j >= 1; j--) {
    path.quadTo(rx(j), ry(j), (rx(j) + rx(j - 1)) / 2, (ry(j) + ry(j - 1)) / 2);
  }
  path.lineTo(rx(0), ry(0));
  // Start cap from the right normal, turning -pi through the backward direction.
  path.arc(sx[a], sy[a], rad[a], math.atan2(-ny[0], -nx[0]), -math.pi);
  path.close();
}

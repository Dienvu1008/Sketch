import 'dart:typed_data';

/// Pointer kinds as the engine sees them. Mapped from the platform by an adapter.
enum InputKind { mouse, touch, stylus, invertedStylus, unknown }

/// One captured sample in the stroke's local coordinates.
///
/// [pressure] is `(raw - min) / (max - min)` from the platform's reported range, never rounded; `null` when
/// the input has no usable pressure. [tilt] and [azimuth] are radians as reported by the platform. [tMicros]
/// is the platform's monotonic timestamp in microseconds.
class StrokeSample {
  const StrokeSample(this.x, this.y, this.tMicros, {this.pressure, this.tilt, this.azimuth});

  final double x, y;
  final int tMicros;
  final double? pressure, tilt, azimuth;

  @override
  bool operator ==(Object other) =>
      other is StrokeSample &&
      other.x == x &&
      other.y == y &&
      other.tMicros == tMicros &&
      other.pressure == pressure &&
      other.tilt == tilt &&
      other.azimuth == azimuth;

  @override
  int get hashCode => Object.hash(x, y, tMicros, pressure, tilt, azimuth);

  @override
  String toString() => 'StrokeSample($x, $y, t=$tMicros, p=$pressure, tilt=$tilt, az=$azimuth)';
}

/// Immutable columnar storage of raw samples: 8 bytes per value, no per-sample objects.
///
/// Optional columns are allocated only when some sample has the attribute; inside a column `NaN` marks an absent
/// value (a NaN is never a valid sample value, construction rejects non-finite input).
class InkData {
  InkData._(this.x, this.y, this.t, this.pressure, this.tilt, this.azimuth);

  /// Takes ownership of the arrays; callers must not mutate them afterwards.
  /// Throws [ArgumentError] on length mismatch or non-finite values.
  factory InkData.fromColumns({
    required Float64List x,
    required Float64List y,
    required Int64List t,
    Float64List? pressure,
    Float64List? tilt,
    Float64List? azimuth,
  }) {
    final n = x.length;
    if (y.length != n || t.length != n) throw ArgumentError('x, y and t must have the same length');
    for (final c in [pressure, tilt, azimuth]) {
      if (c != null && c.length != n) throw ArgumentError('optional columns must match the sample count');
    }
    for (var i = 0; i < n; i++) {
      if (!x[i].isFinite || !y[i].isFinite) throw ArgumentError('sample $i has a non-finite coordinate');
    }
    for (final c in [pressure, tilt, azimuth]) {
      if (c == null) continue;
      for (var i = 0; i < n; i++) {
        if (c[i].isInfinite) throw ArgumentError('sample $i has an infinite optional value');
      }
    }
    return InkData._(x, y, t, _dropIfAbsent(pressure), _dropIfAbsent(tilt), _dropIfAbsent(azimuth));
  }

  /// An optional column in which every value is absent is the same as no column; canonicalizing keeps equality and encodings unique.
  static Float64List? _dropIfAbsent(Float64List? c) {
    if (c == null) return null;
    for (var i = 0; i < c.length; i++) {
      if (!c[i].isNaN) return c;
    }
    return null;
  }

  factory InkData.fromSamples(List<StrokeSample> s) {
    final n = s.length;
    final x = Float64List(n), y = Float64List(n);
    final t = Int64List(n);
    var hp = false, ht = false, ha = false;
    for (final e in s) {
      hp |= e.pressure != null;
      ht |= e.tilt != null;
      ha |= e.azimuth != null;
    }
    final p = hp ? Float64List(n) : null, tl = ht ? Float64List(n) : null, az = ha ? Float64List(n) : null;
    for (var i = 0; i < n; i++) {
      final e = s[i];
      x[i] = e.x;
      y[i] = e.y;
      t[i] = e.tMicros;
      if (p != null) p[i] = e.pressure ?? double.nan;
      if (tl != null) tl[i] = e.tilt ?? double.nan;
      if (az != null) az[i] = e.azimuth ?? double.nan;
    }
    return InkData.fromColumns(x: x, y: y, t: t, pressure: p, tilt: tl, azimuth: az);
  }

  final Float64List x, y;
  final Int64List t;
  final Float64List? pressure, tilt, azimuth;

  int get length => x.length;
  bool get hasPressure => pressure != null;

  StrokeSample operator [](int i) => StrokeSample(
        x[i],
        y[i],
        t[i],
        pressure: _opt(pressure, i),
        tilt: _opt(tilt, i),
        azimuth: _opt(azimuth, i),
      );

  static double? _opt(Float64List? c, int i) {
    if (c == null) return null;
    final v = c[i];
    return v.isNaN ? null : v;
  }

  /// Pressure at sample [i], or null when absent.
  double? pressureAt(int i) => _opt(pressure, i);

  List<StrokeSample> toSamples() => [for (var i = 0; i < length; i++) this[i]];

  /// Bounds of the sample positions: (left, top, right, bottom). Requires at least one sample.
  (double, double, double, double) get extent {
    var l = x[0], r = x[0], t0 = y[0], b = y[0];
    for (var i = 1; i < x.length; i++) {
      if (x[i] < l) l = x[i];
      if (x[i] > r) r = x[i];
      if (y[i] < t0) t0 = y[i];
      if (y[i] > b) b = y[i];
    }
    return (l, t0, r, b);
  }

  /// Exact content equality, bit for bit on the floating-point values.
  bool contentEquals(InkData o) {
    if (length != o.length) return false;
    if ((pressure == null) != (o.pressure == null) || (tilt == null) != (o.tilt == null) || (azimuth == null) != (o.azimuth == null)) {
      return false;
    }
    for (var i = 0; i < length; i++) {
      if (x[i] != o.x[i] || y[i] != o.y[i] || t[i] != o.t[i]) return false;
    }
    bool same(Float64List? a, Float64List? b) {
      if (a == null || b == null) return true;
      for (var i = 0; i < a.length; i++) {
        final av = a[i], bv = b[i];
        if (av.isNaN != bv.isNaN) return false;
        if (!av.isNaN && av != bv) return false;
      }
      return true;
    }

    return same(pressure, o.pressure) && same(tilt, o.tilt) && same(azimuth, o.azimuth);
  }

  /// Approximate heap bytes held by the columns.
  int get approxBytes => length * (8 * 3) + (pressure == null ? 0 : length * 8) + (tilt == null ? 0 : length * 8) + (azimuth == null ? 0 : length * 8);
}

/// Normalizes a platform pressure reading. Returns `null` when the input kind cannot report pressure, the platform
/// reports no usable range (`max <= min`, which Flutter reports for a mouse), or a value is not finite.
/// This is only normalization. The pressure-to-width response is separate ([PressureResponse]).
double? normalizePressure(double raw, double min, double max, InputKind kind) {
  if (kind != InputKind.stylus && kind != InputKind.invertedStylus) return null;
  if (!raw.isFinite || !min.isFinite || !max.isFinite) return null;
  if (!(max > min)) return null;
  final n = (raw - min) / (max - min);
  return n < 0 ? 0.0 : (n > 1 ? 1.0 : n);
}

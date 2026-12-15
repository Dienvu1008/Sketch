import 'dart:convert';
import 'dart:math' as math;

/// Pointer kinds as the policy sees them. Mapped from Flutter in the adapter.
enum InputKind { mouse, touch, stylus, invertedStylus, unknown }

/// One captured pointer sample in DOCUMENT coordinates.
///
/// [pressure] is normalized to 0..1 as `(raw - min) / (max - min)` using the
/// range the platform reported with the event. It is `null` when the input
/// has no usable pressure (mouse, touch, or a device whose reported range is
/// empty). It is never rounded.
class StrokeSample {
  const StrokeSample(this.x, this.y, this.tMicros, {this.pressure, this.tilt, this.azimuth});

  final double x;
  final double y;
  final int tMicros;
  final double? pressure;
  final double? tilt;
  final double? azimuth;

  List<Object?> toJson() => [x, y, tMicros, pressure, tilt, azimuth];

  static StrokeSample fromJson(Object? v) {
    if (v is! List || v.length != 6) throw const FormatException('sample must be a 6-element array');
    final x = _num(v[0], 'x'), y = _num(v[1], 'y');
    final t = v[2];
    if (t is! int) throw const FormatException('t must be an integer');
    return StrokeSample(x, y, t,
        pressure: v[3] == null ? null : _num(v[3], 'pressure'),
        tilt: v[4] == null ? null : _num(v[4], 'tilt'),
        azimuth: v[5] == null ? null : _num(v[5], 'azimuth'));
  }

  static double _num(Object? v, String name) {
    if (v is num && v.toDouble().isFinite) return v.toDouble();
    throw FormatException('$name must be a finite number');
  }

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
}

/// Normalizes a raw platform pressure. Returns null when the platform reports
/// no usable range (`max <= min`, which is what Flutter reports for a mouse),
/// when the value is not finite, or when the input is not a stylus.
double? normalizePressure(double raw, double min, double max, InputKind kind) {
  if (kind != InputKind.stylus && kind != InputKind.invertedStylus) return null;
  if (!raw.isFinite || !min.isFinite || !max.isFinite) return null;
  if (!(max > min)) return null;
  final n = (raw - min) / (max - min);
  if (n.isNaN) return null;
  return n < 0 ? 0.0 : (n > 1 ? 1.0 : n);
}

class InkStroke {
  InkStroke({
    required this.id,
    required this.samples,
    this.kind = InputKind.mouse,
    this.color = 0xFF000000,
    this.baseWidth = 4,
    this.opacity = 1,
  });

  final String id;
  final List<StrokeSample> samples;
  final InputKind kind;
  final int color;
  final double baseWidth;
  final double opacity;

  bool get hasPressure => samples.any((s) => s.pressure != null);

  /// Bounds of the sample centers inflated by half the base width.
  ({double l, double t, double r, double b}) get bounds {
    var l = double.infinity, t = double.infinity, r = -double.infinity, b = -double.infinity;
    for (final s in samples) {
      l = math.min(l, s.x);
      t = math.min(t, s.y);
      r = math.max(r, s.x);
      b = math.max(b, s.y);
    }
    final h = baseWidth / 2;
    return (l: l - h, t: t - h, r: r + h, b: b + h);
  }

  Map<String, Object?> toJson() => {
        'id': id,
        'type': 'ink',
        'kind': kind.name,
        'color': color,
        'width': baseWidth,
        'opacity': opacity,
        'samples': [for (final s in samples) s.toJson()],
      };

  static InkStroke fromJson(Map<String, Object?> m) {
    final raw = m['samples'];
    if (raw is! List) throw const FormatException('samples must be an array');
    final id = m['id'];
    if (id is! String || id.isEmpty) throw const FormatException('id must be a non-empty string');
    final kind = InputKind.values.where((k) => k.name == m['kind']).firstOrNull;
    if (kind == null) throw FormatException('unknown input kind ${m['kind']}');
    final color = m['color'], width = m['width'], opacity = m['opacity'];
    if (color is! int || width is! num || opacity is! num) throw const FormatException('bad style');
    if (!width.toDouble().isFinite || width <= 0) throw const FormatException('width must be positive');
    return InkStroke(
      id: id,
      kind: kind,
      color: color,
      baseWidth: width.toDouble(),
      opacity: opacity.toDouble(),
      samples: [for (final s in raw) StrokeSample.fromJson(s)],
    );
  }

  String encode() => jsonEncode(toJson());
  static InkStroke decode(String s) => fromJson(jsonDecode(s) as Map<String, Object?>);
}

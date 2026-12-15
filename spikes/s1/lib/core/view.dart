import 'dart:math' as math;

/// Viewport mapping `screen = doc * scale + offset`, in float64.
///
/// View state only. The document never stores it.
class ViewTransform {
  const ViewTransform({this.scale = 1, this.ox = 0, this.oy = 0});

  static const double minScale = 0.01;
  static const double maxScale = 64;

  final double scale;
  final double ox;
  final double oy;

  (double, double) toScreen(double x, double y) => (x * scale + ox, y * scale + oy);
  (double, double) toDocument(double sx, double sy) => ((sx - ox) / scale, (sy - oy) / scale);

  /// New scale (clamped) with the document point under screen point (fx, fy) kept fixed.
  ViewTransform zoomedAt(double fx, double fy, double newScale) {
    final s = newScale.clamp(minScale, maxScale).toDouble();
    final (dx, dy) = toDocument(fx, fy);
    return ViewTransform(scale: s, ox: fx - dx * s, oy: fy - dy * s);
  }

  /// Multiplies the scale by [factor] around (fx, fy).
  ViewTransform zoomedByAt(double fx, double fy, double factor) => zoomedAt(fx, fy, scale * factor);

  ViewTransform panned(double dx, double dy) => ViewTransform(scale: scale, ox: ox + dx, oy: oy + dy);

  /// The part of the document visible in a viewport of the given size.
  ({double l, double t, double r, double b}) visibleDoc(double w, double h) {
    final (l, t) = toDocument(0, 0);
    final (r, b) = toDocument(w, h);
    return (l: l, t: t, r: r, b: b);
  }

  /// Translation for an element whose local origin sits at document point
  /// (dx, dy), computed in float64. See the float32 finding in the S1-2 report:
  /// drawing with a root matrix that holds the large offset loses precision.
  (double, double) elementTranslation(double dx, double dy) => (dx * scale + ox, dy * scale + oy);

  static ViewTransform fit(double l, double t, double r, double b, double vw, double vh, {double pad = 48}) {
    final w = r - l, h = b - t;
    if (w <= 0 || h <= 0 || vw <= 0 || vh <= 0) return const ViewTransform();
    final s = math.min((vw - 2 * pad) / w, (vh - 2 * pad) / h).clamp(minScale, maxScale).toDouble();
    return ViewTransform(scale: s, ox: vw / 2 - (l + r) / 2 * s, oy: vh / 2 - (t + b) / 2 * s);
  }

  @override
  String toString() => 'ViewTransform(scale: $scale, ox: $ox, oy: $oy)';
}

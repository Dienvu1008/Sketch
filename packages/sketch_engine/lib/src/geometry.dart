import 'dart:math' as math;

/// Axis-aligned rectangle. Document units, y grows downward.
class Rect {
  const Rect(this.left, this.top, this.right, this.bottom);

  factory Rect.fromLTWH(double l, double t, double w, double h) => Rect(l, t, l + w, t + h);

  final double left, top, right, bottom;

  double get width => right - left;
  double get height => bottom - top;
  double get centerX => (left + right) / 2;
  double get centerY => (top + bottom) / 2;
  bool get isFinite => left.isFinite && top.isFinite && right.isFinite && bottom.isFinite;

  bool overlaps(Rect o) => !(right < o.left || left > o.right || bottom < o.top || top > o.bottom);
  bool containsPoint(double x, double y) => x >= left && x <= right && y >= top && y <= bottom;

  Rect union(Rect o) => Rect(math.min(left, o.left), math.min(top, o.top), math.max(right, o.right), math.max(bottom, o.bottom));
  Rect inflate(double d) => Rect(left - d, top - d, right + d, bottom + d);
  Rect translate(double dx, double dy) => Rect(left + dx, top + dy, right + dx, bottom + dy);

  static Rect? unionAll(Iterable<Rect> rects) {
    Rect? out;
    for (final r in rects) {
      out = out == null ? r : out.union(r);
    }
    return out;
  }

  @override
  bool operator ==(Object other) => other is Rect && other.left == left && other.top == top && other.right == right && other.bottom == bottom;

  @override
  int get hashCode => Object.hash(left, top, right, bottom);

  @override
  String toString() => 'Rect($left, $top, $right, $bottom)';
}

/// 2D affine map: `x' = a*x + c*y + tx`, `y' = b*x + d*y + ty`.
class Affine {
  const Affine(this.a, this.b, this.c, this.d, this.tx, this.ty);

  static const identity = Affine(1, 0, 0, 1, 0, 0);

  factory Affine.translation(double x, double y) => Affine(1, 0, 0, 1, x, y);

  factory Affine.rotation(double radians) {
    final c = math.cos(radians), s = math.sin(radians);
    return Affine(c, s, -s, c, 0, 0);
  }

  factory Affine.scale(double sx, double sy) => Affine(sx, 0, 0, sy, 0, 0);

  final double a, b, c, d, tx, ty;

  bool get isFinite => a.isFinite && b.isFinite && c.isFinite && d.isFinite && tx.isFinite && ty.isFinite;
  double get determinant => a * d - b * c;

  /// `this * other`: applies [other] first, then this.
  Affine multiply(Affine o) => Affine(
        a * o.a + c * o.b,
        b * o.a + d * o.b,
        a * o.c + c * o.d,
        b * o.c + d * o.d,
        a * o.tx + c * o.ty + tx,
        b * o.tx + d * o.ty + ty,
      );

  /// The inverse map, or null when the matrix is singular.
  Affine? invert() {
    final det = determinant;
    if (det == 0 || !det.isFinite) return null;
    final ia = d / det, ib = -b / det, ic = -c / det, id = a / det;
    return Affine(ia, ib, ic, id, -(ia * tx + ic * ty), -(ib * tx + id * ty));
  }

  (double, double) apply(double x, double y) => (a * x + c * y + tx, b * x + d * y + ty);

  /// Bounding box of the transformed rectangle.
  Rect applyToRect(Rect r) {
    final p = [apply(r.left, r.top), apply(r.right, r.top), apply(r.right, r.bottom), apply(r.left, r.bottom)];
    var l = double.infinity, t = double.infinity, rr = -double.infinity, b = -double.infinity;
    for (final q in p) {
      l = math.min(l, q.$1);
      t = math.min(t, q.$2);
      rr = math.max(rr, q.$1);
      b = math.max(b, q.$2);
    }
    return Rect(l, t, rr, b);
  }

  @override
  String toString() => 'Affine($a, $b, $c, $d, $tx, $ty)';
}

/// The local coordinate frame of an element: an origin in the parent's space and a rotation about it.
/// Rigid by design (no scale or shear), so compositions stay rigid and a stroke's raw samples are never rewritten
/// by moving or rotating it.
class Frame {
  const Frame(this.x, this.y, [this.rotation = 0]);

  static const origin = Frame(0, 0);

  final double x, y, rotation;

  bool get isFinite => x.isFinite && y.isFinite && rotation.isFinite;

  Affine toAffine() => rotation == 0 ? Affine.translation(x, y) : Affine.translation(x, y).multiply(Affine.rotation(rotation));

  Frame translated(double dx, double dy) => Frame(x + dx, y + dy, rotation);
  Frame withRotation(double r) => Frame(x, y, r);

  /// This frame placed inside [parent]: the result is expressed in the parent's parent space.
  Frame composedWith(Frame parent) {
    final (px, py) = parent.toAffine().apply(x, y);
    return Frame(px, py, rotation + parent.rotation);
  }

  @override
  bool operator ==(Object other) => other is Frame && other.x == x && other.y == y && other.rotation == rotation;

  @override
  int get hashCode => Object.hash(x, y, rotation);

  @override
  String toString() => 'Frame($x, $y, $rotation)';
}

/// Viewport mapping `screen = doc * scale + offset` in float64. View state only; never part of a document.
class ViewTransform {
  const ViewTransform({this.scale = 1, this.ox = 0, this.oy = 0});

  static const double minScale = 0.01;
  static const double maxScale = 64;

  final double scale;
  final double ox, oy;

  (double, double) toScreen(double x, double y) => (x * scale + ox, y * scale + oy);
  (double, double) toDocument(double sx, double sy) => ((sx - ox) / scale, (sy - oy) / scale);

  ViewTransform zoomedAt(double fx, double fy, double newScale) {
    final s = newScale.clamp(minScale, maxScale).toDouble();
    final (dx, dy) = toDocument(fx, fy);
    return ViewTransform(scale: s, ox: fx - dx * s, oy: fy - dy * s);
  }

  ViewTransform zoomedByAt(double fx, double fy, double factor) => zoomedAt(fx, fy, scale * factor);
  ViewTransform panned(double dx, double dy) => ViewTransform(scale: scale, ox: ox + dx, oy: oy + dy);

  /// The document rectangle visible in a viewport of [w] x [h] screen units.
  Rect visibleDocument(double w, double h) {
    final (l, t) = toDocument(0, 0);
    final (r, b) = toDocument(w, h);
    return Rect(l, t, r, b);
  }

  /// Translation for an element whose local origin is the document point ([x], [y]), computed in float64.
  /// Renderers must use this per element instead of one large root-canvas translation: a root matrix holding a
  /// large offset loses sub-pixel accuracy in float32 (measured in the S1 report).
  (double, double) elementTranslation(double x, double y) => (x * scale + ox, y * scale + oy);

  static ViewTransform fit(Rect r, double vw, double vh, {double padding = 48}) {
    if (r.width <= 0 || r.height <= 0 || vw <= 0 || vh <= 0) return const ViewTransform();
    final s = math.min((vw - 2 * padding) / r.width, (vh - 2 * padding) / r.height).clamp(minScale, maxScale).toDouble();
    return ViewTransform(scale: s, ox: vw / 2 - r.centerX * s, oy: vh / 2 - r.centerY * s);
  }

  @override
  String toString() => 'ViewTransform(scale: $scale, ox: $ox, oy: $oy)';
}

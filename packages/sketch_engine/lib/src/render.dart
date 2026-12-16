import 'dart:math' as math;

import 'connectors.dart';
import 'geometry.dart';
import 'text.dart';
import 'model.dart';
import 'outline.dart';
import 'routing.dart';

class TextRun {
  const TextRun({
    required this.text,
    required this.dx,
    required this.dy,
    required this.width,
    required this.height,
    required this.fontFamily,
    required this.fontSize,
    required this.color,
    required this.align,
    this.weight = 400,
    this.italic = false,
    this.alpha = 1,
    this.lineHeight = 1.25,
    this.padding = 0,
    this.fallbacks = const [],
  });

  final String text;

  /// Top-left of the text box in the element's local frame.
  final double dx, dy, width, height;
  final String fontFamily;
  final double fontSize;
  final int color;
  final TextAlignment align;
  /// CSS-style weight, 100 to 900.
  final int weight;
  final bool italic;
  bool get bold => weight >= 600;
  final double alpha;

  /// Line box height as a multiple of [fontSize].
  final double lineHeight;

  /// Inset of the text area inside the box on every side.
  final double padding;
  final List<String> fallbacks;

  TextStyleSpec get style => TextStyleSpec(fontFamily: fontFamily, fallbacks: fallbacks, fontSize: fontSize, weight: weight, italic: italic, lineHeight: lineHeight, align: align);

  /// Width available for lines.
  double get innerWidth => width - 2 * padding > 1 ? width - 2 * padding : 1;
}

class ImageRun {
  const ImageRun({required this.asset, required this.width, required this.height, this.crop, this.alpha = 1});
  final AssetRef asset;
  final double width, height;
  final Rect? crop;
  final double alpha;
}

/// What a backend (Flutter canvas, SVG writer, a test recorder) must be able to draw. Everything is expressed in the
/// local frame of the element announced by [beginElement], whose map to document space is given as an [Affine].
/// A backend computes its own screen transform per element, so large document coordinates never share one matrix.
abstract interface class RenderSink {
  void beginElement(String id, Affine toDocument);
  void endElement();

  /// Fills and/or strokes a path. [build] creates the geometry lazily so a caching backend can skip it.
  /// [cacheKey] (an immutable element) and [lod] identify the geometry for such a cache.
  /// Strokes use round caps and joins. Colors are ARGB; [alpha] multiplies their opacity.
  void drawPath(OutlinePath Function() build, {Object? cacheKey, double lod = 0, int? fill, int? stroke, double strokeWidth = 0, double alpha = 1});

  void drawText(TextRun run);
  void drawImage(ImageRun run);
}

class RenderOptions {
  const RenderOptions({this.viewRect, this.lodTolerance = 0, this.includeHiddenLayers = false, this.minElementExtent = 0, this.transformOf, this.elementOverride});

  /// Only elements whose document bounds overlap this rectangle are drawn (null: everything).
  final Rect? viewRect;

  /// Maximum geometric deviation, in document units, allowed when simplifying strokes for drawing at low zoom (see
  /// [buildOutline]). 0 draws full-fidelity geometry, which is what exports use.
  final double lodTolerance;
  final bool includeHiddenLayers;

  /// EXPERIMENTAL. Elements whose document-space bounding box is smaller than this in both directions are skipped and
  /// counted in [WalkStats.tiny]. It removes small marks entirely, so no policy in this package uses it; keep it 0 for
  /// anything a user can see. Off by default.
  final double minElementExtent;

  /// A temporary document-space transform for a top-level element, applied while drawing only (for example the offset
  /// of a selection being dragged). Null or a null result: drawn where it is. The scene is not modified.
  final Affine? Function(String id)? transformOf;

  /// A temporary replacement for a top-level element, drawn in its place (same id, same z position) instead of the
  /// scene's element: for example the connector whose end is being dragged. Null or a null result: the scene's element.
  /// The scene is not modified.
  final Element? Function(String id)? elementOverride;
}

class WalkStats {
  int drawn = 0, culled = 0, tiny = 0;
}

/// Draws a scene into a [RenderSink] in paint order: layers back to front, elements back to front inside them.
/// Layer visibility and opacity are applied here; element and layer opacity multiply into each draw call.
/// (Group opacity is not true compositing: overlapping children blend individually. Documented limitation.)
WalkStats walkScene(Scene scene, RenderSink sink, {RenderOptions options = const RenderOptions()}) {
  final stats = WalkStats();
  for (final layer in scene.layers) {
    if (!layer.visible && !options.includeHiddenLayers) continue;
    for (final id in layer.elementIds) {
      _walk(scene, options.elementOverride?.call(id) ?? scene.elements[id], options.transformOf?.call(id) ?? Affine.identity, layer.opacity, sink, options, stats);
    }
  }
  return stats;
}

void _walk(Scene scene, Element? e, Affine parent, double alpha, RenderSink sink, RenderOptions o, WalkStats stats, {bool cacheKey = true}) {
  if (e == null) return;
  if (e is ConnectorElement) {
    final live = o.transformOf == null ? e : _liveConnector(scene, e, parent, o.transformOf!);
    if (!identical(live, e)) {
      // Drawn where it is during a drag: not the cached geometry of the element.
      _walk(scene, live, Affine.identity, alpha, sink, RenderOptions(viewRect: o.viewRect, lodTolerance: o.lodTolerance, minElementExtent: o.minElementExtent), stats, cacheKey: false);
      return;
    }
  }
  final affine = parent.multiply(e.frame.toAffine());
  if (e is GroupElement) {
    for (final c in e.childIds) {
      _walk(scene, scene.elements[c], affine, alpha, sink, o, stats);
    }
    return;
  }
  final lb = e.localBounds;
  if (lb == null) return;
  if (o.viewRect != null || o.minElementExtent > 0) {
    final db = affine.applyToRect(lb);
    if (o.viewRect != null && !db.overlaps(o.viewRect!)) {
      stats.culled++;
      return;
    }
    if (o.minElementExtent > 0 && db.width < o.minElementExtent && db.height < o.minElementExtent) {
      stats.tiny++;
      return;
    }
  }
  stats.drawn++;
  sink.beginElement(e.id, affine);
  switch (e) {
    case InkStrokeElement():
      final lod = o.lodTolerance;
      sink.drawPath(() => buildOutline(e.ink, e.brush, scaleX: e.scaleX, scaleY: e.scaleY, lodTolerance: lod), cacheKey: e, lod: lod, fill: e.color, alpha: alpha * e.opacity);
    case ShapeElement():
      final closed = e.kind != ShapeKind.line && e.kind != ShapeKind.arrow && !(e.kind == ShapeKind.freeform && e.fill == null);
      sink.drawPath(
        () => shapePath(e),
        cacheKey: e,
        fill: closed ? e.fill : null,
        stroke: e.stroke,
        strokeWidth: e.strokeWidth,
        alpha: alpha * e.opacity,
      );
    case TextElement():
      if (e.background != null) {
        sink.drawPath(() => _rect(e.width, e.height), cacheKey: e, fill: e.background, alpha: alpha * e.opacity);
      }
      sink.drawText(textRunOf(e, alpha: alpha));
    case StickyNoteElement():
      sink.drawPath(() => _rect(e.width, e.height), cacheKey: e, fill: e.color, alpha: alpha);
      for (final run in stickyTextRuns(e, alpha: alpha)) {
        sink.drawText(run);
      }    case ImageElement():
      sink.drawImage(ImageRun(asset: e.asset, width: e.width, height: e.height, crop: e.crop, alpha: alpha * e.opacity));
    case FrameElement():
      if (e.background != null) sink.drawPath(() => _rect(e.width, e.height), cacheKey: e, fill: e.background, alpha: alpha);
      sink.drawPath(() => _rect(e.width, e.height), cacheKey: e, stroke: e.borderColor, strokeWidth: 2, alpha: alpha);
      sink.drawText(TextRun(text: e.title, dx: 0, dy: -22, width: e.width, height: 20, fontFamily: 'default', fontSize: 14, color: e.borderColor, align: TextAlignment.start, alpha: alpha));
    case ConnectorElement():
      final key = cacheKey ? e : null;
      final a = alpha * e.opacity;
      sink.drawPath(() => connectorStrokePath(e), cacheKey: key, stroke: e.stroke, strokeWidth: e.strokeWidth, alpha: a);
      if (e.startArrow == ArrowHead.triangle || e.endArrow == ArrowHead.triangle) {
        sink.drawPath(() => connectorHeadFillPath(e), cacheKey: key == null ? null : _HeadKey.of(e), fill: e.stroke, alpha: a);
      }
      final run = connectorLabelRun(e, alpha: alpha);
      if (run != null) sink.drawText(run);
    case GroupElement():
      break;
  }
  sink.endElement();
}

/// [e] as it appears while elements are dragged ([RenderOptions.transformOf]): ends attached to a dragged element move
/// with it; a dragged connector's free ends and waypoints move with it. [e] itself when nothing it depends on moves.
/// Only translations are followed (drags); other temporary transforms draw the connector where it is.
ConnectorElement _liveConnector(Scene scene, ConnectorElement e, Affine parent, Affine? Function(String id) transformOf) {
  bool shift(Affine m) => m.a == 1 && m.b == 0 && m.c == 0 && m.d == 1;
  ConnectorEnd moved(ConnectorEnd end) {
    if (end is! AttachedEnd) return end;
    final t = transformOf(Connectors.topLevelOf(scene, end.elementId));
    if (t == null || !shift(t) || (t.tx == 0 && t.ty == 0)) return end;
    return end.withResolved(end.atX + t.tx, end.atY + t.ty, end.side);
  }

  final a = moved(e.start), b = moved(e.end);
  final self = shift(parent) && (parent.tx != 0 || parent.ty != 0);
  if (identical(a, e.start) && identical(b, e.end) && !self) return e;
  return e.copyWith(start: a, end: b, frame: self ? e.frame.translated(parent.tx, parent.ty) : null);
}

/// Cache identity of a connector's filled arrowheads (a second path of the same element).
class _HeadKey {
  _HeadKey._();
  static final Expando<_HeadKey> _keys = Expando();
  static _HeadKey of(ConnectorElement e) => _keys[e] ??= _HeadKey._();
}

/// The dash pattern of [d] for stroke width [w]: (on, off) lengths, or null for a solid line.
(double, double)? _dashOf(LineDash d, double w) => switch (d) {
      LineDash.solid => null,
      LineDash.dashed => (math.max(4.0, 4 * w), math.max(3.0, 3 * w)),
      // A very short dash with round caps draws a dot.
      LineDash.dotted => (w * 0.01, math.max(2.0, 2.5 * w)),
    };

/// Length an end is pulled back so the line stops at the base of a filled arrowhead.
double _trimFor(ArrowHead h, double head) => h == ArrowHead.triangle ? head * math.cos(0.45) : 0;

/// The stroked part of a connector in its local frame: the route (dashed if so styled) and open arrowheads.
OutlinePath connectorStrokePath(ConnectorElement e) {
  final p = OutlinePath();
  final r = e.route;
  if (r.length < 4) return p;
  final pts = [for (var i = 0; i + 1 < r.length; i += 2) (r[i], r[i + 1])];
  final head = e.headSize;
  _trim(pts, _trimFor(e.startArrow, head), fromStart: true);
  _trim(pts, _trimFor(e.endArrow, head), fromStart: false);
  final dash = _dashOf(e.dash, e.strokeWidth);
  // The line leaves a gap under the label so the text stays readable on any background.
  final run = connectorLabelRun(e);
  final pieces = run == null ? [pts] : _outside(pts, Rect(run.dx, run.dy, run.dx + run.width, run.dy + run.height));
  for (final piece in pieces) {
    if (piece.length < 2) continue;
    if (dash == null) {
      p.moveTo(piece.first.$1, piece.first.$2);
      for (final q in piece.skip(1)) {
        p.lineTo(q.$1, q.$2);
      }
    } else {
      _dashed(p, piece, dash.$1, dash.$2);
    }
  }
  final (sx, sy, sdx, sdy) = _endDirection(r, start: true);
  final (ex, ey, edx, edy) = _endDirection(r, start: false);
  if (e.startArrow == ArrowHead.arrow) _openHead(p, sx, sy, sdx, sdy, head);
  if (e.endArrow == ArrowHead.arrow) _openHead(p, ex, ey, edx, edy, head);
  return p;
}

/// The label of a connector as a text run in its local frame, centred on the route at the label's position. The box is
/// sized with [EstimateTextLayouter] plus a margin, so the editor, the canvas and exports agree without a font. Null
/// without a label; with [editing], also for an empty label (the text field needs a box).
TextRun? connectorLabelRun(ConnectorElement e, {double alpha = 1, bool editing = false}) {
  final l = e.label;
  if (l == null || (l.text.isEmpty && !editing)) return null;
  final r = e.route;
  if (r.length < 4) return null;
  final (x, y) = pointAlong([for (var i = 0; i + 1 < r.length; i += 2) (r[i], r[i + 1])], l.t);
  const lineHeight = 1.25;
  final m = const EstimateTextLayouter().layout(l.text.isEmpty ? ' ' : l.text, TextStyleSpec(fontSize: l.fontSize, align: TextAlignment.center), l.fontSize * 16);
  final pad = l.fontSize * 0.3;
  final w = math.max(m.width, l.fontSize * 2) + l.fontSize + 2 * pad, h = math.max(m.height, l.fontSize * lineHeight) + 2 * pad;
  return TextRun(
      text: l.text, dx: x - w / 2, dy: y - h / 2, width: w, height: h, fontFamily: 'default', fontSize: l.fontSize, color: l.color, align: TextAlignment.center, lineHeight: lineHeight, padding: pad, alpha: alpha * e.opacity);
}

/// The parts of polyline [pts] outside rectangle [r], as separate polylines.
List<List<(double, double)>> _outside(List<(double, double)> pts, Rect r) {
  final out = <List<(double, double)>>[];
  var cur = <(double, double)>[];
  for (var i = 1; i < pts.length; i++) {
    final a = pts[i - 1], b = pts[i];
    final dx = b.$1 - a.$1, dy = b.$2 - a.$2;
    // Liang-Barsky: the parameter interval of the segment inside the rectangle.
    var t0 = 0.0, t1 = 1.0;
    var inside = true;
    for (final (pp, q) in [(-dx, a.$1 - r.left), (dx, r.right - a.$1), (-dy, a.$2 - r.top), (dy, r.bottom - a.$2)]) {
      if (pp == 0) {
        if (q < 0) inside = false;
      } else {
        final t = q / pp;
        if (pp < 0) {
          if (t > t0) t0 = t;
        } else if (t < t1) {
          t1 = t;
        }
      }
    }
    if (cur.isEmpty) cur.add(a);
    if (!inside || t0 >= t1) {
      cur.add(b);
      continue;
    }
    if (t0 > 0) cur.add((a.$1 + dx * t0, a.$2 + dy * t0));
    if (cur.length >= 2) out.add(cur);
    cur = t1 < 1 ? [(a.$1 + dx * t1, a.$2 + dy * t1), b] : [];
  }
  if (cur.length >= 2) out.add(cur);
  return out;
}

/// The filled arrowheads of a connector (triangles), in its local frame.
OutlinePath connectorHeadFillPath(ConnectorElement e) {
  final p = OutlinePath();
  final r = e.route;
  if (r.length < 4) return p;
  final head = e.headSize;
  void tri((double, double, double, double) d) {
    final (x, y, dx, dy) = d;
    if (dx == 0 && dy == 0) return;
    const ang = 0.45;
    p.moveTo(x, y);
    for (final sign in [1, -1]) {
      final c = math.cos(ang * sign), sn = math.sin(ang * sign);
      p.lineTo(x - head * (dx * c - dy * sn), y - head * (dx * sn + dy * c));
    }
    p.close();
  }

  if (e.startArrow == ArrowHead.triangle) tri(_endDirection(r, start: true));
  if (e.endArrow == ArrowHead.triangle) tri(_endDirection(r, start: false));
  return p;
}

/// The tip of the route at one end and the unit direction pointing out of the route there (0, 0 when degenerate).
(double, double, double, double) _endDirection(List<double> r, {required bool start}) {
  final n = r.length;
  final tx = start ? r[0] : r[n - 2], ty = start ? r[1] : r[n - 1];
  // The nearest distinct point along the route.
  if (start) {
    for (var i = 2; i + 1 < n; i += 2) {
      final dx = tx - r[i], dy = ty - r[i + 1];
      final l = math.sqrt(dx * dx + dy * dy);
      if (l > 1e-9) return (tx, ty, dx / l, dy / l);
    }
  } else {
    for (var i = n - 4; i >= 0; i -= 2) {
      final dx = tx - r[i], dy = ty - r[i + 1];
      final l = math.sqrt(dx * dx + dy * dy);
      if (l > 1e-9) return (tx, ty, dx / l, dy / l);
    }
  }
  return (tx, ty, 0, 0);
}

void _openHead(OutlinePath p, double x, double y, double dx, double dy, double head) {
  if (dx == 0 && dy == 0) return;
  const ang = 0.5;
  for (final sign in [1, -1]) {
    final c = math.cos(ang * sign), sn = math.sin(ang * sign);
    p.moveTo(x, y);
    p.lineTo(x - head * (dx * c - dy * sn), y - head * (dx * sn + dy * c));
  }
}

/// Shortens the polyline by [by] at one end (never past its other end).
void _trim(List<(double, double)> pts, double by, {required bool fromStart}) {
  if (by <= 0 || pts.length < 2) return;
  var left = by;
  while (pts.length >= 2) {
    final a = fromStart ? pts[0] : pts[pts.length - 1];
    final b = fromStart ? pts[1] : pts[pts.length - 2];
    final dx = b.$1 - a.$1, dy = b.$2 - a.$2;
    final l = math.sqrt(dx * dx + dy * dy);
    if (l > left || pts.length == 2) {
      // A route shorter than the trim keeps a tenth of its last segment, so the line never inverts.
      final f = l == 0 ? 0.0 : (l > left ? left / l : 0.9);
      final q = (a.$1 + dx * f, a.$2 + dy * f);
      if (fromStart) {
        pts[0] = q;
      } else {
        pts[pts.length - 1] = q;
      }
      return;
    }
    left -= l;
    if (fromStart) {
      pts.removeAt(0);
    } else {
      pts.removeLast();
    }
  }
}

/// Appends [pts] as dashes of length [on] separated by [off], the pattern running continuously across corners.
void _dashed(OutlinePath p, List<(double, double)> pts, double on, double off) {
  var drawing = true;
  var remain = on;
  var penDown = false;
  for (var i = 1; i < pts.length; i++) {
    var (ax, ay) = pts[i - 1];
    final (bx, by) = pts[i];
    var l = math.sqrt((bx - ax) * (bx - ax) + (by - ay) * (by - ay));
    if (l == 0) continue;
    final ux = (bx - ax) / l, uy = (by - ay) / l;
    while (l > 0) {
      final step = math.min(remain, l);
      final nx = ax + ux * step, ny = ay + uy * step;
      if (drawing) {
        if (!penDown) {
          p.moveTo(ax, ay);
          penDown = true;
        }
        p.lineTo(nx, ny);
      }
      ax = nx;
      ay = ny;
      l -= step;
      remain -= step;
      if (remain <= 1e-12) {
        drawing = !drawing;
        remain = drawing ? on : off;
        penDown = false;
      }
    }
  }
}

/// The text run of a text box. The editor uses the same function to place its text field.
TextRun textRunOf(TextElement e, {double alpha = 1}) => TextRun(
      text: e.text,
      dx: 0,
      dy: 0,
      width: e.width,
      height: e.height,
      fontFamily: e.fontFamily,
      fontSize: e.fontSize,
      color: e.color,
      align: e.align,
      weight: e.fontWeight,
      italic: e.italic,
      lineHeight: e.lineHeight,
      padding: e.padding,
      alpha: alpha * e.opacity,
    );

/// The text runs of a sticky note: an optional bold title line, then the body, both inset by the note's padding. The
/// editor uses the same function to place its text field, so editing and rendering agree.
List<TextRun> stickyTextRuns(StickyNoteElement e, {double alpha = 1}) {
  final p = e.padding;
  final w = math.max(1.0, e.width - 2 * p);
  final out = <TextRun>[];
  var top = p;
  final title = e.title;
  if (title != null && title.isNotEmpty) {
    final h = e.fontSize * e.lineHeight;
    out.add(TextRun(text: title, dx: p, dy: top, width: w, height: h, fontFamily: e.fontFamily, fontSize: e.fontSize, color: e.textColor, align: e.align, weight: 700, lineHeight: e.lineHeight, alpha: alpha));
    top += h + e.fontSize * 0.3;
  }
  out.add(TextRun(text: e.text, dx: p, dy: top, width: w, height: math.max(1.0, e.height - top - p), fontFamily: e.fontFamily, fontSize: e.fontSize, color: e.textColor, align: e.align, weight: e.fontWeight, lineHeight: e.lineHeight, alpha: alpha));
  return out;
}

OutlinePath _rect(double w, double h) => OutlinePath()
  ..moveTo(0, 0)
  ..lineTo(w, 0)
  ..lineTo(w, h)
  ..lineTo(0, h)
  ..close();

const double _kappa = 0.5522847498307936;

/// The outline of a shape in its local frame. Arrow heads are part of the path (stroked, round caps).
OutlinePath shapePath(ShapeElement s) {
  final p = OutlinePath();
  final w = s.width, h = s.height;
  switch (s.kind) {
    case ShapeKind.rectangle:
      return _rect(w, h);
    case ShapeKind.roundedRectangle:
      final r = math.min(s.cornerRadius, math.min(w, h) / 2);
      if (r <= 0) return _rect(w, h);
      p.moveTo(r, 0);
      p.lineTo(w - r, 0);
      p.arc(w - r, r, r, -math.pi / 2, math.pi / 2);
      p.lineTo(w, h - r);
      p.arc(w - r, h - r, r, 0, math.pi / 2);
      p.lineTo(r, h);
      p.arc(r, h - r, r, math.pi / 2, math.pi / 2);
      p.lineTo(0, r);
      p.arc(r, r, r, math.pi, math.pi / 2);
      p.close();
    case ShapeKind.ellipse:
      final cx = w / 2, cy = h / 2, kx = cx * _kappa, ky = cy * _kappa;
      p.moveTo(w, cy);
      p.cubicTo(w, cy + ky, cx + kx, h, cx, h);
      p.cubicTo(cx - kx, h, 0, cy + ky, 0, cy);
      p.cubicTo(0, cy - ky, cx - kx, 0, cx, 0);
      p.cubicTo(cx + kx, 0, w, cy - ky, w, cy);
      p.close();
    case ShapeKind.triangle:
      p
        ..moveTo(w / 2, 0)
        ..lineTo(w, h)
        ..lineTo(0, h)
        ..close();
    case ShapeKind.polygon:
    case ShapeKind.line:
    case ShapeKind.arrow:
    case ShapeKind.freeform:
      final pts = s.points;
      if (pts.length < 4) return p;
      p.moveTo(pts[0], pts[1]);
      for (var i = 2; i + 1 < pts.length; i += 2) {
        p.lineTo(pts[i], pts[i + 1]);
      }
      if (s.kind == ShapeKind.polygon || (s.kind == ShapeKind.freeform && s.fill != null)) p.close();
      if (s.kind == ShapeKind.arrow) {
        final n = pts.length;
        final tx = pts[n - 2], ty = pts[n - 1];
        final dx = tx - pts[n - 4], dy = ty - pts[n - 3];
        final len = math.sqrt(dx * dx + dy * dy);
        if (len > 1e-9) {
          final head = math.max(10.0, s.strokeWidth * 4);
          final ux = dx / len, uy = dy / len;
          const ang = 0.5; // radians, half the head opening
          for (final sign in [1, -1]) {
            final c = math.cos(ang * sign), sn = math.sin(ang * sign);
            p.moveTo(tx, ty);
            p.lineTo(tx - head * (ux * c - uy * sn), ty - head * (ux * sn + uy * c));
          }
        }
      }
  }
  return p;
}

/// A backend that records what it is asked to draw. Used to test the walker and as the reference for sinks.
class RecordingSink implements RenderSink {
  final List<String> events = [];
  final List<Affine> affines = [];
  final List<OutlinePath> paths = [];

  @override
  void beginElement(String id, Affine toDocument) {
    events.add('begin $id');
    affines.add(toDocument);
  }

  @override
  void endElement() => events.add('end');

  @override
  void drawPath(OutlinePath Function() build, {Object? cacheKey, double lod = 0, int? fill, int? stroke, double strokeWidth = 0, double alpha = 1}) {
    final p = build();
    paths.add(p);
    events.add('path fill=${fill?.toRadixString(16)} stroke=${stroke?.toRadixString(16)} w=$strokeWidth a=${alpha.toStringAsFixed(3)} verbs=${p.verbCount}');
  }

  @override
  void drawText(TextRun run) => events.add('text "${run.text}" a=${run.alpha.toStringAsFixed(3)}');

  @override
  void drawImage(ImageRun run) => events.add('image ${run.asset.id}');
}

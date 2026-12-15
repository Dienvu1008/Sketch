import 'dart:math' as math;

import 'geometry.dart';
import 'text.dart';
import 'model.dart';
import 'outline.dart';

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
    this.bold = false,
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
  final bool bold, italic;
  final double alpha;

  /// Line box height as a multiple of [fontSize].
  final double lineHeight;

  /// Inset of the text area inside the box on every side.
  final double padding;
  final List<String> fallbacks;

  TextStyleSpec get style => TextStyleSpec(fontFamily: fontFamily, fallbacks: fallbacks, fontSize: fontSize, weight: bold ? 700 : 400, italic: italic, lineHeight: lineHeight, align: align);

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
  const RenderOptions({this.viewRect, this.lodTolerance = 0, this.includeHiddenLayers = false, this.minElementExtent = 0, this.transformOf});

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
      _walk(scene, scene.elements[id], options.transformOf?.call(id) ?? Affine.identity, layer.opacity, sink, options, stats);
    }
  }
  return stats;
}

void _walk(Scene scene, Element? e, Affine parent, double alpha, RenderSink sink, RenderOptions o, WalkStats stats) {
  if (e == null) return;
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
      sink.drawText(TextRun(
        text: e.text,
        dx: 0,
        dy: 0,
        width: e.width,
        height: e.height,
        fontFamily: e.fontFamily,
        fontSize: e.fontSize,
        color: e.color,
        align: e.align,
        bold: e.bold,
        italic: e.italic,
        alpha: alpha * e.opacity,
      ));
    case StickyNoteElement():
      sink.drawPath(() => _rect(e.width, e.height), cacheKey: e, fill: e.color, alpha: alpha);
      var top = 10.0;
      final title = e.title;
      if (title != null && title.isNotEmpty) {
        sink.drawText(TextRun(text: title, dx: 12, dy: top, width: e.width - 24, height: e.fontSize * 1.4, fontFamily: 'default', fontSize: e.fontSize, color: e.textColor, align: TextAlignment.start, bold: true, alpha: alpha));
        top += e.fontSize * 1.6;
      }
      sink.drawText(TextRun(text: e.text, dx: 12, dy: top, width: e.width - 24, height: math.max(1, e.height - top - 10), fontFamily: 'default', fontSize: e.fontSize, color: e.textColor, align: TextAlignment.start, alpha: alpha));
    case ImageElement():
      sink.drawImage(ImageRun(asset: e.asset, width: e.width, height: e.height, crop: e.crop, alpha: alpha * e.opacity));
    case FrameElement():
      if (e.background != null) sink.drawPath(() => _rect(e.width, e.height), cacheKey: e, fill: e.background, alpha: alpha);
      sink.drawPath(() => _rect(e.width, e.height), cacheKey: e, stroke: e.borderColor, strokeWidth: 2, alpha: alpha);
      sink.drawText(TextRun(text: e.title, dx: 0, dy: -22, width: e.width, height: 20, fontFamily: 'default', fontSize: 14, color: e.borderColor, align: TextAlignment.start, alpha: alpha));
    case GroupElement():
      break;
  }
  sink.endElement();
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

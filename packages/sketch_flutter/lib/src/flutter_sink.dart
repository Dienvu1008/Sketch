import 'dart:typed_data';
import 'dart:ui' as ui;

import 'dart:math' as math;

import 'package:flutter/painting.dart' show FontWeight, TextDirection, TextPainter, TextSpan, TextStyle;
import 'package:sketch_engine/sketch_engine.dart' as se;

import 'asset_images.dart';
import 'render_warning.dart';
import 'text_layout.dart';

/// Resolves an asset reference to a decoded image. The engine never holds image data; the host does.
abstract interface class SketchImageResolver {
  /// A decoded image, or null when it is missing or not yet loaded (a placeholder is drawn and a warning recorded).
  ui.Image? imageFor(se.AssetRef asset);
}

/// Converts engine paths to `ui.Path` once per (element, level of detail) and keeps them while the element object is
/// alive. Elements are immutable, so an edited element is a new object and gets a new entry; nothing is invalidated by hand.
class PathCache {
  final Expando<Map<double, (ui.Path, int)>> _byElement = Expando('sketch path cache');
  int hits = 0, misses = 0;

  /// Verb count of the path returned by the last [get] (for statistics).
  int lastVerbs = 0;

  ui.Path get(Object element, double lod, se.OutlinePath Function() build) {
    final m = _byElement[element] ??= {};
    final cached = m[lod];
    if (cached != null) {
      hits++;
      lastVerbs = cached.$2;
      return cached.$1;
    }
    misses++;
    final built = build();
    final path = toUiPath(built);
    m[lod] = (path, built.verbCount);
    lastVerbs = built.verbCount;
    return path;
  }
}

ui.Path toUiPath(se.OutlinePath p) {
  final path = ui.Path();
  final c = p.coords;
  var i = 0;
  for (final cmd in p.cmds) {
    switch (cmd) {
      case 0:
        path.moveTo(c[i], c[i + 1]);
        i += 2;
      case 1:
        path.lineTo(c[i], c[i + 1]);
        i += 2;
      case 2:
        path.quadraticBezierTo(c[i], c[i + 1], c[i + 2], c[i + 3]);
        i += 4;
      case 3:
        path.cubicTo(c[i], c[i + 1], c[i + 2], c[i + 3], c[i + 4], c[i + 5]);
        i += 6;
      case 4:
        path.close();
    }
  }
  return path;
}

ui.Color _argb(int argb, double alpha) {
  final a = ((argb >> 24) & 0xFF) / 255.0 * alpha;
  return ui.Color.fromARGB((a.clamp(0.0, 1.0) * 255).round(), (argb >> 16) & 0xFF, (argb >> 8) & 0xFF, argb & 0xFF);
}

/// Draws engine render commands onto a `ui.Canvas`.
///
/// **Local-frame rendering.** For each element the sink builds its own screen matrix in float64:
/// `translation = documentOrigin * scale + viewOffset`, and the linear part is the element's rotation times the scale.
/// The canvas therefore never receives a large offset, only a screen-sized one for visible elements. A single root
/// translation by a large offset measurably loses sub-pixel accuracy (S1 report, section S1-2).
class FlutterRenderSink implements se.RenderSink {
  FlutterRenderSink(this.canvas, this.view, {PathCache? paths, this.images, List<SketchRenderWarning>? warnings})
      : paths = paths ?? PathCache(),
        warnings = warnings ?? [];

  final ui.Canvas canvas;
  final se.ViewTransform view;
  final PathCache paths;
  final SketchImageResolver? images;
  final List<SketchRenderWarning> warnings;
  final Map<String, TextPainter> _text = {};
  final Set<String> _warned = {};

  /// Statistics for the walk this sink was used for.
  int pathsDrawn = 0, verbsDrawn = 0;

  @override
  void beginElement(String id, se.Affine m) {
    canvas.save();
    final s = view.scale;
    final (tx, ty) = view.elementTranslation(m.tx, m.ty);
    final mat = Float64List(16)
      ..[0] = m.a * s
      ..[1] = m.b * s
      ..[4] = m.c * s
      ..[5] = m.d * s
      ..[10] = 1
      ..[12] = tx
      ..[13] = ty
      ..[15] = 1;
    canvas.transform(mat);
  }

  @override
  void endElement() {
    canvas.restore();
  }

  @override
  void drawPath(se.OutlinePath Function() build, {Object? cacheKey, double lod = 0, int? fill, int? stroke, double strokeWidth = 0, double alpha = 1}) {
    final ui.Path path;
    if (cacheKey == null) {
      final built = build();
      path = toUiPath(built);
      verbsDrawn += built.verbCount;
    } else {
      path = paths.get(cacheKey, lod, build);
      verbsDrawn += paths.lastVerbs;
    }
    pathsDrawn++;
    if (fill != null) {
      canvas.drawPath(path, ui.Paint()..color = _argb(fill, alpha));
    }
    if (stroke != null && strokeWidth > 0) {
      canvas.drawPath(
        path,
        ui.Paint()
          ..style = ui.PaintingStyle.stroke
          ..strokeWidth = strokeWidth
          ..strokeCap = ui.StrokeCap.round
          ..strokeJoin = ui.StrokeJoin.round
          ..color = _argb(stroke, alpha),
      );
    }
  }

  @override
  void drawText(se.TextRun r) {
    if (r.text.isEmpty) return;
    final key = '${r.text}|${r.style.cacheKey}|${r.color}|${r.innerWidth}|${r.alpha}';
    final tp = _text[key] ??= buildTextPainter(r.text, r.style, r.innerWidth, color: r.color, alpha: r.alpha);
    canvas.save();
    canvas.clipRect(ui.Rect.fromLTWH(r.dx, r.dy, r.width, r.height));
    tp.paint(canvas, ui.Offset(r.dx + r.padding, r.dy + r.padding));
    canvas.restore();
  }

  /// A box that says why the image is not shown. Loading: a light box. Missing or damaged: a hatched box with a cross
  /// and the label, so the element is visibly there and can be selected, moved or deleted.
  void _placeholder(ui.Rect dst, String? label, {bool loading = false}) {
    canvas.drawRect(dst, ui.Paint()..color = loading ? const ui.Color(0x22999999) : const ui.Color(0x55999999));
    final line = ui.Paint()
      ..style = ui.PaintingStyle.stroke
      ..strokeWidth = math.max(1, dst.shortestSide / 200)
      ..color = loading ? const ui.Color(0x55888888) : const ui.Color(0xFFB3261E);
    canvas.drawRect(dst, line);
    if (loading) return;
    canvas.drawLine(dst.topLeft, dst.bottomRight, line);
    canvas.drawLine(dst.topRight, dst.bottomLeft, line);
    if (label == null) return;
    final size = (dst.shortestSide / 8).clamp(6, 28).toDouble();
    final tp = TextPainter(
      text: TextSpan(text: label, style: TextStyle(fontFamily: bundledFontFamily, fontSize: size, fontWeight: FontWeight.w700, color: const ui.Color(0xFFB3261E), backgroundColor: const ui.Color(0xDDFFFFFF))),
      textDirection: TextDirection.ltr,
      maxLines: 2,
    )..layout(maxWidth: dst.width);
    tp.paint(canvas, dst.center - ui.Offset(tp.width / 2, tp.height / 2));
    tp.dispose();
  }

  @override
  void drawImage(se.ImageRun r) {
    final img = images?.imageFor(r.asset);
    final dst = ui.Rect.fromLTWH(0, 0, r.width, r.height);
    if (img == null) {
      final res = images;
      final label = res is SketchImageStatus ? (res as SketchImageStatus).placeholderLabel(r.asset) : null;
      if (_warned.add(r.asset.id)) warnings.add(SketchRenderWarning(SketchRenderWarningCode.imageUnavailable, assetId: r.asset.id));
      _placeholder(dst, label, loading: res is SketchImageStatus && label == null);
      return;
    }
    final c = r.crop;
    final src = c == null
        ? ui.Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble())
        : ui.Rect.fromLTRB(c.left * img.width, c.top * img.height, c.right * img.width, c.bottom * img.height);
    canvas.drawImageRect(
        img,
        src,
        dst,
        ui.Paint()
          ..color = ui.Color.fromRGBO(255, 255, 255, r.alpha)
          ..filterQuality = ui.FilterQuality.medium);
  }
}

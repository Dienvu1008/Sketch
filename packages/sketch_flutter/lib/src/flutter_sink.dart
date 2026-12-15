import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart' show FontStyle, FontWeight, TextAlign, TextDirection, TextPainter, TextSpan, TextStyle;
import 'package:sketch_engine/sketch_engine.dart' as se;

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
  FlutterRenderSink(this.canvas, this.view, {PathCache? paths, this.images, List<String>? warnings})
      : paths = paths ?? PathCache(),
        warnings = warnings ?? [];

  final ui.Canvas canvas;
  final se.ViewTransform view;
  final PathCache paths;
  final SketchImageResolver? images;
  final List<String> warnings;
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
    final key = '${r.text}|${r.fontFamily}|${r.fontSize}|${r.color}|${r.align.name}|${r.bold}|${r.italic}|${r.width}|${r.alpha}';
    var tp = _text[key];
    if (tp == null) {
      tp = TextPainter(
        text: TextSpan(
          text: r.text,
          style: TextStyle(
            fontFamily: r.fontFamily == 'default' ? null : r.fontFamily,
            fontSize: r.fontSize,
            color: _argb(r.color, r.alpha),
            fontWeight: r.bold ? FontWeight.bold : FontWeight.normal,
            fontStyle: r.italic ? FontStyle.italic : FontStyle.normal,
          ),
        ),
        textAlign: switch (r.align) { se.TextAlignment.start => TextAlign.start, se.TextAlignment.center => TextAlign.center, se.TextAlignment.end => TextAlign.end },
        textDirection: TextDirection.ltr,
      )..layout(minWidth: r.width, maxWidth: r.width);
      _text[key] = tp;
    }
    canvas.save();
    canvas.clipRect(ui.Rect.fromLTWH(r.dx, r.dy, r.width, r.height));
    tp.paint(canvas, ui.Offset(r.dx, r.dy));
    canvas.restore();
  }

  @override
  void drawImage(se.ImageRun r) {
    final img = images?.imageFor(r.asset);
    final dst = ui.Rect.fromLTWH(0, 0, r.width, r.height);
    if (img == null) {
      if (_warned.add(r.asset.id)) warnings.add('image asset ${r.asset.id} is not available; a placeholder is drawn');
      canvas.drawRect(dst, ui.Paint()..color = const ui.Color(0x55999999));
      canvas.drawRect(
        dst,
        ui.Paint()
          ..style = ui.PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = const ui.Color(0xFF888888),
      );
      return;
    }
    final c = r.crop;
    final src = c == null ? ui.Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()) : ui.Rect.fromLTRB(c.left * img.width, c.top * img.height, c.right * img.width, c.bottom * img.height);
    canvas.drawImageRect(img, src, dst, ui.Paint()..color = ui.Color.fromRGBO(255, 255, 255, r.alpha)..filterQuality = ui.FilterQuality.medium);
  }
}

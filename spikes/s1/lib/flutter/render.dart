import 'dart:ui' as ui;

import 'package:flutter/painting.dart' show TextPainter, TextSpan, TextStyle, TextDirection;

import '../core/outline.dart';
import '../core/scene.dart';
import '../core/view.dart';

enum RenderMode {
  /// Rebuild every outline every frame, draw everything, big offset in the root matrix.
  naive,

  /// Cached element paths in local frames, bounds culling, per-element float64 translation.
  cachedCulled,

  /// Whole scene recorded once as a Picture and replayed with a root matrix (no culling).
  picture,
}

ui.Path toUiPath(OutlinePath p, {double dx = 0, double dy = 0}) {
  final path = ui.Path();
  final c = p.coords;
  var i = 0;
  for (final cmd in p.cmds) {
    switch (cmd) {
      case 0:
        path.moveTo(c[i] - dx, c[i + 1] - dy);
        i += 2;
      case 1:
        path.lineTo(c[i] - dx, c[i + 1] - dy);
        i += 2;
      case 2:
        path.quadraticBezierTo(c[i] - dx, c[i + 1] - dy, c[i + 2] - dx, c[i + 3] - dy);
        i += 4;
      case 3:
        path.cubicTo(c[i] - dx, c[i + 1] - dy, c[i + 2] - dx, c[i + 3] - dy, c[i + 4] - dx, c[i + 5] - dy);
        i += 6;
      case 4:
        path.close();
    }
  }
  return path;
}

ui.Color _color(int argb, [double opacity = 1]) {
  final a = (((argb >> 24) & 0xFF) / 255.0) * opacity;
  return ui.Color.fromARGB((a * 255).round(), (argb >> 16) & 0xFF, (argb >> 8) & 0xFF, argb & 0xFF);
}

/// An element prepared for drawing in a local frame whose origin is document point ([ox], [oy]).
class CachedItem {
  CachedItem(this.ox, this.oy, this.bounds, this.drawLocal);
  final double ox, oy;
  final Bounds bounds;
  final void Function(ui.Canvas) drawLocal;
}

class RenderCache {
  RenderCache({this.options = const OutlineOptions()});
  final OutlineOptions options;
  final Map<String, CachedItem> _items = {};
  ui.Picture? _picture;
  SpikeScene? _pictureScene;

  CachedItem get(SceneItem item) => _items.putIfAbsent(item.id, () => _build(item));

  int get length => _items.length;

  CachedItem _build(SceneItem item) {
    final b = item.bounds;
    if (item is InkSceneItem) {
      final s = item.stroke;
      final ox = b.l, oy = b.t;
      final path = toUiPath(buildOutline(s.samples, s.baseWidth, options), dx: ox, dy: oy);
      final paint = ui.Paint()..color = _color(s.color, s.opacity);
      return CachedItem(ox, oy, b, (c) => c.drawPath(path, paint));
    }
    if (item is RectItem) {
      final fill = ui.Paint()..color = _color(item.fill);
      final line = ui.Paint()
        ..style = ui.PaintingStyle.stroke
        ..strokeWidth = item.strokeWidth
        ..color = _color(item.stroke);
      final r = ui.Rect.fromLTWH(0, 0, item.w, item.h);
      return CachedItem(item.x, item.y, b, (c) {
        c.drawRect(r, fill);
        c.drawRect(r, line);
      });
    }
    if (item is TextItem) {
      final tp = TextPainter(
        text: TextSpan(text: item.text, style: TextStyle(fontSize: item.fontSize, color: _color(item.color))),
        textDirection: TextDirection.ltr,
      )..layout();
      return CachedItem(item.x, item.y, b, (c) => tp.paint(c, ui.Offset.zero));
    }
    return CachedItem(b.l, b.t, b, (_) {});
  }

  ui.Picture pictureFor(SpikeScene scene) {
    if (_picture != null && identical(_pictureScene, scene)) return _picture!;
    _picture?.dispose();
    final rec = ui.PictureRecorder();
    final c = ui.Canvas(rec);
    for (final item in scene.items) {
      final ci = get(item);
      c.save();
      c.translate(ci.ox, ci.oy);
      ci.drawLocal(c);
      c.restore();
    }
    _picture = rec.endRecording();
    _pictureScene = scene;
    return _picture!;
  }

  void dispose() {
    _picture?.dispose();
    _items.clear();
  }
}

class PaintStats {
  PaintStats(this.drawn, this.culled);
  final int drawn, culled;
}

/// The single scene drawing routine. The screen painter and the exporter both call it,
/// so exports are rendered by the same code as the editor and never from a screenshot.
PaintStats paintScene(
  ui.Canvas canvas,
  ViewTransform v,
  ui.Size size,
  SpikeScene scene,
  RenderCache cache, {
  RenderMode mode = RenderMode.cachedCulled,
  ui.Color? background,
}) {
  if (background != null) canvas.drawRect(ui.Offset.zero & size, ui.Paint()..color = background);
  var drawn = 0, culled = 0;
  switch (mode) {
    case RenderMode.naive:
      canvas.save();
      canvas.translate(v.ox, v.oy);
      canvas.scale(v.scale);
      for (final item in scene.items) {
        if (item is InkSceneItem) {
          final s = item.stroke;
          final path = toUiPath(buildOutline(s.samples, s.baseWidth, cache.options));
          canvas.drawPath(path, ui.Paint()..color = _color(s.color, s.opacity));
        } else {
          final ci = cache.get(item);
          canvas.save();
          canvas.translate(ci.ox, ci.oy);
          ci.drawLocal(canvas);
          canvas.restore();
        }
        drawn++;
      }
      canvas.restore();
    case RenderMode.cachedCulled:
      final vis = v.visibleDoc(size.width, size.height);
      for (final item in scene.items) {
        final b = item.bounds;
        if (b.r < vis.l || b.l > vis.r || b.b < vis.t || b.t > vis.b) {
          culled++;
          continue;
        }
        final ci = cache.get(item);
        final (tx, ty) = v.elementTranslation(ci.ox, ci.oy);
        canvas.save();
        canvas.translate(tx, ty);
        canvas.scale(v.scale);
        ci.drawLocal(canvas);
        canvas.restore();
        drawn++;
      }
    case RenderMode.picture:
      canvas.save();
      canvas.translate(v.ox, v.oy);
      canvas.scale(v.scale);
      canvas.drawPicture(cache.pictureFor(scene));
      canvas.restore();
      drawn = scene.items.length;
  }
  return PaintStats(drawn, culled);
}

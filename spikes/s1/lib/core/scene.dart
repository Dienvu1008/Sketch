import 'dart:convert';
import 'dart:math' as math;

import 'sample.dart';

typedef Bounds = ({double l, double t, double r, double b});

abstract class SceneItem {
  String get id;
  Bounds get bounds;
  Map<String, Object?> toJson();
}

extension InkAsItem on InkStroke {
  InkSceneItem get asItem => InkSceneItem(this);
}

class InkSceneItem implements SceneItem {
  InkSceneItem(this.stroke);
  final InkStroke stroke;
  @override
  String get id => stroke.id;
  @override
  Bounds get bounds => stroke.bounds;
  @override
  Map<String, Object?> toJson() => stroke.toJson();
}

class RectItem implements SceneItem {
  RectItem(this.id, this.x, this.y, this.w, this.h, {this.fill = 0x00000000, this.stroke = 0xFF000000, this.strokeWidth = 2});
  @override
  final String id;
  final double x, y, w, h;
  final int fill, stroke;
  final double strokeWidth;
  @override
  Bounds get bounds => (l: x - strokeWidth / 2, t: y - strokeWidth / 2, r: x + w + strokeWidth / 2, b: y + h + strokeWidth / 2);
  @override
  Map<String, Object?> toJson() => {'id': id, 'type': 'rect', 'x': x, 'y': y, 'w': w, 'h': h, 'fill': fill, 'stroke': stroke, 'strokeWidth': strokeWidth};
}

class TextItem implements SceneItem {
  TextItem(this.id, this.x, this.y, this.text, {this.fontSize = 20, this.color = 0xFF000000});
  @override
  final String id;
  final double x, y, fontSize;
  final String text;
  final int color;
  // Width is an estimate for bounds only; real layout belongs to the renderer.
  @override
  Bounds get bounds => (l: x, t: y, r: x + text.length * fontSize * 0.6, b: y + fontSize * 1.3);
  @override
  Map<String, Object?> toJson() => {'id': id, 'type': 'text', 'x': x, 'y': y, 'text': text, 'fontSize': fontSize, 'color': color};
}

/// Z-order is list order, back to front.
class SpikeScene {
  SpikeScene(this.items);
  final List<SceneItem> items;

  Bounds? get bounds {
    if (items.isEmpty) return null;
    var l = double.infinity, t = double.infinity, r = -double.infinity, b = -double.infinity;
    for (final i in items) {
      final bb = i.bounds;
      l = math.min(l, bb.l);
      t = math.min(t, bb.t);
      r = math.max(r, bb.r);
      b = math.max(b, bb.b);
    }
    return (l: l, t: t, r: r, b: b);
  }

  String encode() => jsonEncode({'format': 'sketch-spike', 'version': 1, 'items': [for (final i in items) i.toJson()]});
}

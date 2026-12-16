import 'dart:math' as math;

import 'geometry.dart';
import 'model.dart';
import 'render.dart' show connectorLabelRun;

double _segDist2(double px, double py, double ax, double ay, double bx, double by) {
  final dx = bx - ax, dy = by - ay;
  final l2 = dx * dx + dy * dy;
  var t = l2 == 0 ? 0.0 : ((px - ax) * dx + (py - ay) * dy) / l2;
  t = t < 0 ? 0 : (t > 1 ? 1 : t);
  final cx = ax + t * dx - px, cy = ay + t * dy - py;
  return cx * cx + cy * cy;
}

bool _cross(double ax, double ay, double bx, double by, double cx, double cy, double dx, double dy) {
  double o(double px, double py, double qx, double qy, double rx, double ry) => (qx - px) * (ry - py) - (qy - py) * (rx - px);
  final d1 = o(ax, ay, bx, by, cx, cy), d2 = o(ax, ay, bx, by, dx, dy);
  final d3 = o(cx, cy, dx, dy, ax, ay), d4 = o(cx, cy, dx, dy, bx, by);
  return ((d1 > 0) != (d2 > 0)) && ((d3 > 0) != (d4 > 0));
}

/// Hit testing over the scene by linear scan (S1 profiling showed no index is needed at the tested sizes).
/// Queries are in document space; each element is tested in its own local frame through the inverse of its
/// document transform, so far-from-origin content is tested with small numbers.
class SceneHitTester {
  SceneHitTester(this.scene);
  final Scene scene;

  /// Topmost visible, unlocked element under (x, y) within [radius] document units, or null.
  /// Elements in hidden or locked layers are skipped unless [includeLocked].
  String? hitPoint(double x, double y, {double radius = 0, bool includeLocked = false}) {
    // Frame title bars come first: frames sit at the back of their layer, and content placed over a title must not
    // make the frame impossible to pick up (ADR-0014).
    for (var li = scene.layers.length - 1; li >= 0; li--) {
      final layer = scene.layers[li];
      if (!layer.visible || (layer.locked && !includeLocked)) continue;
      for (var i = layer.elementIds.length - 1; i >= 0; i--) {
        final e = scene.elements[layer.elementIds[i]];
        if (e is! FrameElement || (e.locked && !includeLocked)) continue;
        final inv = e.frame.toAffine().invert();
        if (inv == null) continue;
        final (lx, ly) = inv.apply(x, y);
        if (ly <= 0 && ly >= -FrameElement.titleHeight - radius && lx >= -radius && lx <= e.width + radius) return e.id;
      }
    }
    for (var li = scene.layers.length - 1; li >= 0; li--) {
      final layer = scene.layers[li];
      if (!layer.visible || (layer.locked && !includeLocked)) continue;
      for (var i = layer.elementIds.length - 1; i >= 0; i--) {
        final hit = _hit(layer.elementIds[i], Affine.identity, x, y, radius, includeLocked);
        if (hit != null) return hit;
      }
    }
    return null;
  }

  String? _hit(String id, Affine parent, double x, double y, double radius, bool includeLocked) {
    final e = scene.elements[id];
    if (e == null || (e.locked && !includeLocked)) return null;
    final m = parent.multiply(e.frame.toAffine());
    if (e is GroupElement) {
      for (var i = e.childIds.length - 1; i >= 0; i--) {
        final h = _hit(e.childIds[i], m, x, y, radius, includeLocked);
        if (h != null) return id; // a hit inside a group selects the group
      }
      return null;
    }
    final inv = m.invert();
    if (inv == null) return null;
    final (lx, ly) = inv.apply(x, y);
    final b = e.localBounds;
    if (b == null || !b.inflate(radius).containsPoint(lx, ly)) return null;
    switch (e) {
      case InkStrokeElement():
        return _inkHit(e, lx, ly, radius) ? id : null;
      case ShapeElement():
        return _shapeHit(e, lx, ly, radius) ? id : null;
      case ConnectorElement():
        // Along the route only (stroke half-width plus the pointer radius); arrowheads lie on it.
        final tol = radius + e.strokeWidth / 2;
        final p = e.route;
        for (var i = 2; i + 1 < p.length; i += 2) {
          if (_segDist2(lx, ly, p[i - 2], p[i - 1], p[i], p[i + 1]) <= tol * tol) return id;
        }
        final run = connectorLabelRun(e);
        return run != null && Rect(run.dx, run.dy, run.dx + run.width, run.dy + run.height).inflate(radius).containsPoint(lx, ly) ? id : null;
      case FrameElement():
        // A frame is a region, not a surface (ADR-0014): only its title bar and its border select it, so a tap inside
        // reaches the content (or nothing).
        final tol = radius + 4;
        final inTitle = ly <= 0 && ly >= -FrameElement.titleHeight - radius && lx >= -radius && lx <= e.width + radius;
        final inner = lx > tol && ly > tol && lx < e.width - tol && ly < e.height - tol;
        return inTitle || !inner ? id : null;
      default:
        return id;
    }
  }

  bool _inkHit(InkStrokeElement e, double lx, double ly, double radius) {
    final r = radius + e.brush.width / 2;
    final r2 = r * r;
    final d = e.ink;
    final sx = e.scaleX, sy = e.scaleY;
    if (d.length == 1) return math.pow(d.x[0] * sx - lx, 2) + math.pow(d.y[0] * sy - ly, 2) <= r2;
    for (var i = 1; i < d.length; i++) {
      if (_segDist2(lx, ly, d.x[i - 1] * sx, d.y[i - 1] * sy, d.x[i] * sx, d.y[i] * sy) <= r2) return true;
    }
    return false;
  }

  bool _shapeHit(ShapeElement e, double lx, double ly, double radius) {
    final tol = radius + (e.stroke == null ? 0 : e.strokeWidth / 2);
    if (e.usesPoints) {
      final p = e.points;
      for (var i = 2; i + 1 < p.length; i += 2) {
        if (_segDist2(lx, ly, p[i - 2], p[i - 1], p[i], p[i + 1]) <= tol * tol) return true;
      }
      if (e.kind == ShapeKind.polygon || e.fill != null) return e.fill != null && _inPolygon(p, lx, ly);
      return false;
    }
    final inside = lx >= 0 && ly >= 0 && lx <= e.width && ly <= e.height;
    if (e.fill != null) return inside || Rect(0, 0, e.width, e.height).inflate(tol).containsPoint(lx, ly);
    // Unfilled: only the outline counts (bounding box edge band).
    final outer = Rect(0, 0, e.width, e.height).inflate(tol);
    final innerOk = lx > tol && ly > tol && lx < e.width - tol && ly < e.height - tol;
    return outer.containsPoint(lx, ly) && !innerOk;
  }

  bool _inPolygon(List<double> p, double x, double y) {
    var inside = false;
    final n = p.length ~/ 2;
    for (var i = 0, j = n - 1; i < n; j = i++) {
      final xi = p[2 * i], yi = p[2 * i + 1], xj = p[2 * j], yj = p[2 * j + 1];
      if (((yi > y) != (yj > y)) && (x < (xj - xi) * (y - yi) / (yj - yi) + xi)) inside = !inside;
    }
    return inside;
  }

  /// Ink strokes touched by the swept segment (ax, ay) to (bx, by) thickened by [radius]: the stroke eraser.
  List<String> strokesAlongSegment(double ax, double ay, double bx, double by, double radius) {
    final out = <String>[];
    for (final layer in scene.layers) {
      if (!layer.visible || layer.locked) continue;
      for (final id in layer.elementIds) {
        _sweep(id, Affine.identity, ax, ay, bx, by, radius, out);
      }
    }
    return out;
  }

  void _sweep(String id, Affine parent, double ax, double ay, double bx, double by, double radius, List<String> out) {
    final e = scene.elements[id];
    if (e == null || e.locked) return;
    final m = parent.multiply(e.frame.toAffine());
    if (e is GroupElement) {
      for (final c in e.childIds) {
        _sweep(c, m, ax, ay, bx, by, radius, out);
      }
      return;
    }
    if (e is! InkStrokeElement) return;
    final inv = m.invert();
    if (inv == null) return;
    final (lax, lay) = inv.apply(ax, ay);
    final (lbx, lby) = inv.apply(bx, by);
    final b = e.localBounds;
    if (b == null) return;
    final sweepBox = Rect(math.min(lax, lbx), math.min(lay, lby), math.max(lax, lbx), math.max(lay, lby)).inflate(radius);
    if (!sweepBox.overlaps(b)) return;
    final r = radius + e.brush.width / 2;
    final r2 = r * r;
    final d = e.ink;
    final sx = e.scaleX, sy = e.scaleY;
    bool hit = false;
    if (d.length == 1) {
      hit = _segDist2(d.x[0] * sx, d.y[0] * sy, lax, lay, lbx, lby) <= r2;
    } else {
      for (var i = 1; i < d.length && !hit; i++) {
        final px = d.x[i - 1] * sx, py = d.y[i - 1] * sy, qx = d.x[i] * sx, qy = d.y[i] * sy;
        hit = _cross(lax, lay, lbx, lby, px, py, qx, qy) ||
            _segDist2(px, py, lax, lay, lbx, lby) <= r2 ||
            _segDist2(qx, qy, lax, lay, lbx, lby) <= r2 ||
            _segDist2(lax, lay, px, py, qx, qy) <= r2 ||
            _segDist2(lbx, lby, px, py, qx, qy) <= r2;
      }
    }
    if (hit) out.add(id);
  }

  /// Top-level elements whose document bounds overlap [r] (marquee selection by bounds). A frame is taken only when the
  /// rectangle encloses it completely, so a box drawn inside a frame selects its content, not the frame.
  List<String> idsInRect(Rect r) {
    final out = <String>[];
    for (final layer in scene.layers) {
      if (!layer.visible || layer.locked) continue;
      for (final id in layer.elementIds) {
        final b = scene.documentBounds(id);
        final e = scene.elements[id];
        if (b == null || e == null || e.locked) continue;
        if (e is FrameElement ? (r.left <= b.left && r.top <= b.top && r.right >= b.right && r.bottom >= b.bottom) : b.overlaps(r)) out.add(id);
      }
    }
    return out;
  }
}

import 'dart:math' as math;

import 'sample.dart';
import 'scene.dart';

double _segDist2(double px, double py, double ax, double ay, double bx, double by) {
  final dx = bx - ax, dy = by - ay;
  final l2 = dx * dx + dy * dy;
  var t = l2 == 0 ? 0.0 : ((px - ax) * dx + (py - ay) * dy) / l2;
  t = t < 0 ? 0 : (t > 1 ? 1 : t);
  final cx = ax + t * dx - px, cy = ay + t * dy - py;
  return cx * cx + cy * cy;
}

/// True when the point (x, y) is within [radius] of the stroke's centerline polyline.
bool strokeHitsPoint(InkStroke s, double x, double y, double radius) {
  final r = radius + s.baseWidth / 2;
  final r2 = r * r;
  final p = s.samples;
  if (p.length == 1) {
    final dx = p[0].x - x, dy = p[0].y - y;
    return dx * dx + dy * dy <= r2;
  }
  for (var i = 1; i < p.length; i++) {
    if (_segDist2(x, y, p[i - 1].x, p[i - 1].y, p[i].x, p[i].y) <= r2) return true;
  }
  return false;
}

/// Eraser: true when the swept segment (ax, ay)-(bx, by), thickened by [radius], touches the stroke.
bool strokeHitsSweep(InkStroke s, double ax, double ay, double bx, double by, double radius) {
  final r = radius + s.baseWidth / 2;
  final r2 = r * r;
  final p = s.samples;
  if (p.length == 1) return _segDist2(p[0].x, p[0].y, ax, ay, bx, by) <= r2;
  for (var i = 1; i < p.length; i++) {
    // Segment-to-segment distance: it is zero when they cross, else the min endpoint distance.
    if (_segmentsCross(ax, ay, bx, by, p[i - 1].x, p[i - 1].y, p[i].x, p[i].y)) return true;
    final d = math.min(
      math.min(_segDist2(p[i - 1].x, p[i - 1].y, ax, ay, bx, by), _segDist2(p[i].x, p[i].y, ax, ay, bx, by)),
      math.min(_segDist2(ax, ay, p[i - 1].x, p[i - 1].y, p[i].x, p[i].y), _segDist2(bx, by, p[i - 1].x, p[i - 1].y, p[i].x, p[i].y)),
    );
    if (d <= r2) return true;
  }
  return false;
}

bool _segmentsCross(double ax, double ay, double bx, double by, double cx, double cy, double dx, double dy) {
  double o(double px, double py, double qx, double qy, double rx, double ry) => (qx - px) * (ry - py) - (qy - py) * (rx - px);
  final d1 = o(ax, ay, bx, by, cx, cy), d2 = o(ax, ay, bx, by, dx, dy);
  final d3 = o(cx, cy, dx, dy, ax, ay), d4 = o(cx, cy, dx, dy, bx, by);
  return ((d1 > 0) != (d2 > 0)) && ((d3 > 0) != (d4 > 0));
}

bool _overlap(Bounds b, double l, double t, double r, double bt) => !(b.r < l || b.l > r || b.b < t || b.t > bt);

/// Linear scans over all items. The baseline the index must beat to be justified.
class LinearIndex {
  LinearIndex(this.items) : bounds = [for (final i in items) i.bounds];
  final List<SceneItem> items;
  final List<Bounds> bounds;

  int countInRect(double l, double t, double r, double b) {
    var n = 0;
    for (var i = 0; i < bounds.length; i++) {
      if (_overlap(bounds[i], l, t, r, b)) n++;
    }
    return n;
  }

  /// Topmost stroke hit by the point, or -1.
  int hitPoint(double x, double y, double radius) {
    for (var i = items.length - 1; i >= 0; i--) {
      final b = bounds[i];
      if (!_overlap(b, x - radius, y - radius, x + radius, y + radius)) continue;
      final it = items[i];
      if (it is InkSceneItem && strokeHitsPoint(it.stroke, x, y, radius)) return i;
    }
    return -1;
  }

  int eraseSweep(double ax, double ay, double bx, double by, double radius) {
    var n = 0;
    final l = math.min(ax, bx) - radius, r = math.max(ax, bx) + radius, t = math.min(ay, by) - radius, bt = math.max(ay, by) + radius;
    for (var i = 0; i < items.length; i++) {
      if (!_overlap(bounds[i], l, t, r, bt)) continue;
      final it = items[i];
      if (it is InkSceneItem && strokeHitsSweep(it.stroke, ax, ay, bx, by, radius)) n++;
    }
    return n;
  }
}

/// Uniform grid over item bounds. Deliberately the simplest possible index; if even this is not
/// needed at the target scene sizes, an R-tree is not either.
class GridIndex {
  GridIndex(this.items, {this.cell = 256}) : bounds = [for (final i in items) i.bounds] {
    for (var i = 0; i < items.length; i++) {
      final b = bounds[i];
      for (var cy = (b.t / cell).floor(); cy <= (b.b / cell).floor(); cy++) {
        for (var cx = (b.l / cell).floor(); cx <= (b.r / cell).floor(); cx++) {
          (_cells[_key(cx, cy)] ??= []).add(i);
        }
      }
    }
  }
  final List<SceneItem> items;
  final List<Bounds> bounds;
  final double cell;
  final Map<int, List<int>> _cells = {};

  int _key(int cx, int cy) => (cx + 0x100000) * 0x200000 + (cy + 0x100000);

  List<int> candidates(double l, double t, double r, double b) {
    final seen = <int>{};
    final out = <int>[];
    for (var cy = (t / cell).floor(); cy <= (b / cell).floor(); cy++) {
      for (var cx = (l / cell).floor(); cx <= (r / cell).floor(); cx++) {
        final c = _cells[_key(cx, cy)];
        if (c == null) continue;
        for (final i in c) {
          if (seen.add(i) && _overlap(bounds[i], l, t, r, b)) out.add(i);
        }
      }
    }
    return out;
  }

  int countInRect(double l, double t, double r, double b) => candidates(l, t, r, b).length;

  int hitPoint(double x, double y, double radius) {
    final c = candidates(x - radius, y - radius, x + radius, y + radius);
    var best = -1;
    for (final i in c) {
      final it = items[i];
      if (i > best && it is InkSceneItem && strokeHitsPoint(it.stroke, x, y, radius)) best = i;
    }
    return best;
  }

  int eraseSweep(double ax, double ay, double bx, double by, double radius) {
    final l = math.min(ax, bx) - radius, r = math.max(ax, bx) + radius, t = math.min(ay, by) - radius, bt = math.max(ay, by) + radius;
    var n = 0;
    for (final i in candidates(l, t, r, bt)) {
      final it = items[i];
      if (it is InkSceneItem && strokeHitsSweep(it.stroke, ax, ay, bx, by, radius)) n++;
    }
    return n;
  }
}

import 'dart:math' as math;

/// Side of an element an endpoint leaves from. [none] for a free point (no preferred direction).
enum AnchorSide { top, right, bottom, left, none }

/// An endpoint as the router sees it: a document point and the direction it must leave in.
class RouteEnd {
  const RouteEnd(this.x, this.y, [this.side = AnchorSide.none]);
  final double x, y;
  final AnchorSide side;

  (double, double) get outward => switch (side) {
        AnchorSide.top => (0.0, -1.0),
        AnchorSide.right => (1.0, 0.0),
        AnchorSide.bottom => (0.0, 1.0),
        AnchorSide.left => (-1.0, 0.0),
        AnchorSide.none => (0.0, 0.0),
      };
}

/// Straight route: the two end points, plus any waypoints in between, in order.
List<(double, double)> routeStraight(RouteEnd a, RouteEnd b, {List<(double, double)> waypoints = const []}) => [(a.x, a.y), ...waypoints, (b.x, b.y)];

/// Deterministic orthogonal route with at most five segments and no obstacle avoidance.
///
/// Each attached end first leaves its element by [stub] along its side's outward direction; the two stub points are
/// then joined with one bend (if their directions allow an L) or two bends through the midpoint (a Z). Free ends have no
/// stub. All segments are axis-aligned; equal inputs always give equal output.
List<(double, double)> routeOrthogonal(RouteEnd a, RouteEnd b, {double stub = 16}) {
  final (adx, ady) = a.outward;
  final (bdx, bdy) = b.outward;
  final p0 = (a.x, a.y), p3 = (b.x, b.y);
  final p1 = (a.x + adx * stub, a.y + ady * stub);
  final p2 = (b.x + bdx * stub, b.y + bdy * stub);
  final pts = <(double, double)>[p0];
  if (p1 != p0) pts.add(p1);

  // Which axis to travel first from p1: the axis of a's outward direction; a free end goes along the longer distance.
  bool horizontalFirst;
  if (a.side == AnchorSide.left || a.side == AnchorSide.right) {
    horizontalFirst = true;
  } else if (a.side == AnchorSide.top || a.side == AnchorSide.bottom) {
    horizontalFirst = false;
  } else {
    horizontalFirst = (p2.$1 - p1.$1).abs() >= (p2.$2 - p1.$2).abs();
  }
  final bHorizontal = b.side == AnchorSide.left || b.side == AnchorSide.right;
  final bVertical = b.side == AnchorSide.top || b.side == AnchorSide.bottom;

  if (p1.$1 == p2.$1 || p1.$2 == p2.$2) {
    // already aligned: straight between the stubs
  } else if (horizontalFirst && (bVertical || b.side == AnchorSide.none)) {
    pts.add((p2.$1, p1.$2)); // L: across, then along b's axis
  } else if (!horizontalFirst && (bHorizontal || b.side == AnchorSide.none)) {
    pts.add((p1.$1, p2.$2)); // L: down, then across
  } else if (horizontalFirst) {
    final mx = (p1.$1 + p2.$1) / 2; // Z through the vertical midline
    pts
      ..add((mx, p1.$2))
      ..add((mx, p2.$2));
  } else {
    final my = (p1.$2 + p2.$2) / 2; // Z through the horizontal midline
    pts
      ..add((p1.$1, my))
      ..add((p2.$1, my));
  }
  if (p2 != pts.last) pts.add(p2);
  if (p3 != pts.last) pts.add(p3);
  return _dropCollinear(pts);
}

List<(double, double)> _dropCollinear(List<(double, double)> p) {
  if (p.length < 3) return p;
  final out = <(double, double)>[p.first];
  for (var i = 1; i < p.length - 1; i++) {
    final a = out.last, b = p[i], c = p[i + 1];
    final cross = (b.$1 - a.$1) * (c.$2 - a.$2) - (b.$2 - a.$2) * (c.$1 - a.$1);
    final backtrack = (b.$1 - a.$1) * (c.$1 - b.$1) + (b.$2 - a.$2) * (c.$2 - b.$2) < 0;
    if (cross.abs() > 1e-9 || backtrack) out.add(b);
  }
  out.add(p.last);
  return out;
}

/// Length of a polyline.
double polylineLength(List<(double, double)> p) {
  var s = 0.0;
  for (var i = 1; i < p.length; i++) {
    s += math.sqrt(math.pow(p[i].$1 - p[i - 1].$1, 2) + math.pow(p[i].$2 - p[i - 1].$2, 2));
  }
  return s;
}

/// The point at fraction [t] (0..1) of the length of [p], used for connector labels.
(double, double) pointAlong(List<(double, double)> p, double t) {
  final total = polylineLength(p);
  if (p.length < 2 || total == 0) return p.first;
  var target = t.clamp(0.0, 1.0) * total;
  for (var i = 1; i < p.length; i++) {
    final l = math.sqrt(math.pow(p[i].$1 - p[i - 1].$1, 2) + math.pow(p[i].$2 - p[i - 1].$2, 2));
    if (target <= l || i == p.length - 1) {
      final f = l == 0 ? 0.0 : target / l;
      return (p[i - 1].$1 + (p[i].$1 - p[i - 1].$1) * f, p[i - 1].$2 + (p[i].$2 - p[i - 1].$2) * f);
    }
    target -= l;
  }
  return p.last;
}

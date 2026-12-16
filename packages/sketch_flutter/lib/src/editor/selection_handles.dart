import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:sketch_engine/sketch_engine.dart' as se;

/// A handle under the pointer. [hx] and [hy] are -1, 0 or 1: the side of the box the handle sits on (0 = middle).
/// A rotation handle has [isRotation] set and hx = hy = 0. An endpoint handle of a line or arrow has [endpoint] 0 (start)
/// or 1 (end) and hx = hy = 0.
///
/// A connector also has waypoint handles ([waypoint] = index) and, on each segment between its ends and waypoints, an
/// insert handle ([insertAt] = the index the new waypoint gets).
class HandleHit {
  const HandleHit(this.hx, this.hy, {this.isRotation = false})
      : endpoint = null,
        waypoint = null,
        insertAt = null;
  const HandleHit.endpoint(int this.endpoint)
      : hx = 0,
        hy = 0,
        isRotation = false,
        waypoint = null,
        insertAt = null;
  const HandleHit.waypoint(int this.waypoint)
      : hx = 0,
        hy = 0,
        isRotation = false,
        endpoint = null,
        insertAt = null;
  const HandleHit.insert(int this.insertAt)
      : hx = 0,
        hy = 0,
        isRotation = false,
        endpoint = null,
        waypoint = null;
  final int hx, hy;
  final bool isRotation;
  final int? endpoint, waypoint, insertAt;
  bool get isCorner => hx != 0 && hy != 0;
  bool get isEndpoint => endpoint != null;

  /// A connector handle other than an endpoint: a waypoint or an insert handle.
  bool get isRouteHandle => waypoint != null || insertAt != null;

  @override
  bool operator ==(Object other) =>
      other is HandleHit && other.hx == hx && other.hy == hy && other.isRotation == isRotation && other.endpoint == endpoint && other.waypoint == waypoint && other.insertAt == insertAt;

  @override
  int get hashCode => Object.hash(hx, hy, isRotation, endpoint, waypoint, insertAt);

  @override
  String toString() => isRotation
      ? 'HandleHit(rotate)'
      : isEndpoint
          ? 'HandleHit.endpoint($endpoint)'
          : waypoint != null
              ? 'HandleHit.waypoint($waypoint)'
              : insertAt != null
                  ? 'HandleHit.insert($insertAt)'
                  : 'HandleHit($hx, $hy)';
}

/// Handle geometry of a selection, in document space.
///
/// One element (not a group): an oriented box, the element's [se.geometryBox] in its local coordinates, so handles follow
/// its rotation and resizing works along its own axes ([se.Transforms.resizeLocal]).
/// Several elements or a group: the axis-aligned union of their document bounds, resized with [se.Transforms.scaleAbout]
/// about the opposite handle (uniformly when something is rotated, because rigid frames cannot shear).
///
/// One straight line or arrow ([se.Transforms.hasEndpoints]): two endpoint handles instead of the box handles and no
/// rotation handle. Each endpoint moves on its own ([endpointOp]); the body is still dragged as a whole.
class SelectionFrame {
  SelectionFrame._(this.ids, this.box, this.toDocument, {required this.oriented, this.rotatable = true, this.endpoints, this.connector});

  /// The single selected connector, if that is the selection: endpoint, waypoint and insert handles ([connectorOp]).
  final se.ConnectorElement? connector;

  bool get isConnector => connector != null;

  /// Document positions of the connector's waypoints.
  late final List<(double, double)> waypointsDoc = () {
    final c = connector;
    if (c == null) return const <(double, double)>[];
    final m = c.frame.toAffine();
    return [for (var i = 0; i + 1 < c.waypoints.length; i += 2) m.apply(c.waypoints[i], c.waypoints[i + 1])];
  }();

  /// The points the route is controlled by: start, waypoints, end. Insert handle i sits between points i and i + 1.
  List<(double, double)> get _controlPoints => [endpoints!.$1, ...waypointsDoc, endpoints!.$2];

  (double, double) _insertPoint(int i) {
    final p = _controlPoints;
    return ((p[i].$1 + p[i + 1].$1) / 2, (p[i].$2 + p[i + 1].$2) / 2);
  }

  /// Insert handles shown at this view: on segments long enough on screen to keep them apart from the other handles.
  List<int> insertHandles(se.ViewTransform v) {
    if (!isConnector) return const [];
    final p = _controlPoints;
    return [
      for (var i = 0; i + 1 < p.length; i++)
        if (math.sqrt(_d2(p[i].$1, p[i].$2, p[i + 1].$1, p[i + 1].$2)) * v.scale >= 6 * handleSize) i
    ];
  }

  /// Mouse and pen hover: handles are this many screen pixels from their centre.
  static const double mouseRadius = 7;

  /// Touch and stylus: a larger target (about 7 mm at 160 dpi baseline).
  static const double touchRadius = 18;

  /// Distance in screen pixels from the top edge to the rotation handle.
  static const double rotationOffset = 28;

  /// Visual size of a handle square, screen pixels.
  static const double handleSize = 8;

  final List<String> ids;

  /// The box, in the coordinates [toDocument] maps from.
  final se.Rect box;
  final se.Affine toDocument;

  /// True for a single element's own box (resizeLocal); false for a union of bounds (scaleAbout).
  final bool oriented;

  /// False when the selection contains a frame: frames do not rotate (ADR-0014), so there is no rotation handle.
  final bool rotatable;

  /// Document positions of the start and end of a single selected line or arrow; null otherwise.
  final ((double, double), (double, double))? endpoints;

  /// True when this frame shows endpoint handles instead of box handles.
  bool get isLine => endpoints != null;

  /// The frame of connector [e] alone. Connectors are top-level, so their frame is their whole document transform and
  /// no scene lookup is needed (used for the preview of a connector edit, which has no scene of its own).
  static SelectionFrame? forConnector(se.ConnectorElement e) {
    final b = se.geometryBox(e);
    if (b == null || !b.isFinite) return null;
    return SelectionFrame._([e.id], b, e.frame.toAffine(), oriented: true, rotatable: false, endpoints: (e.endPoint(e.start), e.endPoint(e.end)), connector: e);
  }

  static SelectionFrame? of(se.Scene scene, List<String> ids) {
    if (ids.isEmpty) return null;
    final rotatable = !ids.any((id) => scene.element(id) is se.FrameElement);
    if (ids.length == 1) {
      final e = scene.element(ids.single);
      if (e is se.ConnectorElement) return forConnector(e);
      if (se.Transforms.hasEndpoints(e)) {
        final b = se.geometryBox(e!);
        final ends = se.Transforms.endpoints(scene, e.id);
        if (b != null && b.isFinite && ends.$1.$1.isFinite && ends.$1.$2.isFinite && ends.$2.$1.isFinite && ends.$2.$2.isFinite) {
          return SelectionFrame._(ids, b, scene.documentAffine(e.id), oriented: true, rotatable: false, endpoints: ends);
        }
      }
      if (e != null && e is! se.GroupElement) {
        final b = se.geometryBox(e);
        if (b != null && b.isFinite) return SelectionFrame._(ids, b, scene.documentAffine(e.id), oriented: true, rotatable: rotatable);
      }
    }
    final u = se.Rect.unionAll([
      for (final id in ids)
        if (scene.documentBounds(id) case final b?) b
    ]);
    if (u == null || !u.isFinite) return null;
    return SelectionFrame._(ids, u, se.Affine.identity, oriented: false, rotatable: rotatable);
  }

  /// Document position of the point at (hx, hy) on the box (-1 left/top, 0 middle, 1 right/bottom).
  (double, double) pointAt(int hx, int hy) {
    final x = hx < 0 ? box.left : (hx > 0 ? box.right : box.centerX);
    final y = hy < 0 ? box.top : (hy > 0 ? box.bottom : box.centerY);
    return toDocument.apply(x, y);
  }

  (double, double) get center => pointAt(0, 0);

  /// Document position of handle [h]: an endpoint, or the box point it sits on.
  (double, double) handlePoint(HandleHit h) {
    final ends = endpoints;
    if (h.endpoint case final i? when ends != null) return i == 0 ? ends.$1 : ends.$2;
    if (h.waypoint case final i? when i < waypointsDoc.length) return waypointsDoc[i];
    if (h.insertAt case final i? when isConnector) return _insertPoint(i);
    return pointAt(h.hx, h.hy);
  }

  /// The connector edit for handle [h] at [curDoc]: an endpoint becomes [endAt] of the pointer (attached to an object
  /// under it, or free), a waypoint moves, an insert handle adds a waypoint there. Null when nothing changes.
  se.Operation? connectorOp(HandleHit h, (double, double) curDoc, se.ConnectorEnd Function((double, double) doc, se.ConnectorElement c) endAt) {
    final c = connector;
    if (c == null) return null;
    final inv = c.frame.toAffine().invert();
    if (inv == null) return null;
    se.ConnectorElement? next;
    if (h.endpoint case final i?) {
      final e = endAt(curDoc, c);
      if (e == (i == 0 ? c.start : c.end)) return null;
      next = i == 0 ? c.copyWith(start: e) : c.copyWith(end: e);
      if (next.endPoint(next.start) == next.endPoint(next.end) && next.waypoints.isEmpty) throw se.OperationRejected('the ends would coincide', code: se.RejectionCode.endpointsCoincide);
    } else if (h.waypoint case final i?) {
      final (lx, ly) = inv.apply(curDoc.$1, curDoc.$2);
      final w = List.of(c.waypoints);
      if (w[2 * i] == lx && w[2 * i + 1] == ly) return null;
      w[2 * i] = lx;
      w[2 * i + 1] = ly;
      next = c.copyWith(waypoints: w);
    } else if (h.insertAt case final i?) {
      final (lx, ly) = inv.apply(curDoc.$1, curDoc.$2);
      next = c.copyWith(waypoints: List.of(c.waypoints)..insertAll(2 * i, [lx, ly]));
    }
    return next == null ? null : se.ReplaceElement(next, opLabel: h.isEndpoint ? 'Move connector end' : 'Edit connector route');
  }

  /// Moves endpoint handle [h] to [curDoc]; the other endpoint stays. With [snap] the line's angle is a multiple of
  /// 15 degrees about the fixed endpoint (the length follows the pointer's projection). Throws [se.OperationRejected]
  /// when both endpoints would coincide; null when nothing changes.
  se.Operation? endpointOp(se.Scene scene, HandleHit h, (double, double) curDoc, {bool snap = false}) {
    final ends = endpoints;
    final i = h.endpoint;
    if (ends == null || i == null) return null;
    final fixed = i == 0 ? ends.$2 : ends.$1;
    var (x, y) = curDoc;
    if (snap) {
      final dx = x - fixed.$1, dy = y - fixed.$2;
      const step = math.pi / 12;
      final a = (math.atan2(dy, dx) / step).round() * step;
      // Exact zeros at multiples of 90 degrees, so a snapped vertical or horizontal line stays exactly so.
      double clean(double v) => v.abs() < 1e-12 ? 0 : v;
      final ux = clean(math.cos(a)), uy = clean(math.sin(a));
      final len = dx * ux + dy * uy;
      x = fixed.$1 + ux * len;
      y = fixed.$2 + uy * len;
    }
    final cur = i == 0 ? ends.$1 : ends.$2;
    if (x == cur.$1 && y == cur.$2) return null;
    return se.Transforms.moveEndpoint(scene, ids.single, i, x, y);
  }

  /// Whether document point ([x], [y]) lies inside the box (grown by [tolerance] document units).
  bool contains(double x, double y, {double tolerance = 0}) {
    final inv = toDocument.invert();
    if (inv == null) return false;
    final (lx, ly) = inv.apply(x, y);
    return box.inflate(tolerance).containsPoint(lx, ly);
  }

  /// Unit vector (document = screen direction; the view has no rotation) pointing away from the top edge.
  (double, double) get _up {
    final (ax, ay) = toDocument.apply(0, 0);
    final (bx, by) = toDocument.apply(0, -1);
    final dx = bx - ax, dy = by - ay;
    final len = math.sqrt(dx * dx + dy * dy);
    return len == 0 ? (0.0, -1.0) : (dx / len, dy / len);
  }

  /// Screen size of the box along its own axes.
  (double, double) _screenSize(se.ViewTransform v) {
    final (lx, ly) = pointAt(-1, 0);
    final (rx, ry) = pointAt(1, 0);
    final (tx, ty) = pointAt(0, -1);
    final (bx, by) = pointAt(0, 1);
    return (math.sqrt(_d2(lx, ly, rx, ry)) * v.scale, math.sqrt(_d2(tx, ty, bx, by)) * v.scale);
  }

  /// The handles shown and hit-tested at this view. Edge handles are left out when the box is too small on screen for
  /// them to be told apart from the corners (and along a side of zero length, such as a horizontal line's height).
  List<(int, int)> handles(se.ViewTransform v) {
    if (isLine) return const [];
    final (w, h) = _screenSize(v);
    final out = <(int, int)>[];
    for (final hy in const [-1, 0, 1]) {
      for (final hx in const [-1, 0, 1]) {
        if (hx == 0 && hy == 0) continue;
        if (hx == 0 && w < 3 * handleSize) continue;
        if (hy == 0 && h < 3 * handleSize) continue;
        out.add((hx, hy));
      }
    }
    return out;
  }

  /// Screen position of the rotation handle and of the box point its stem starts from. It sits [rotationOffset] pixels
  /// beyond the top edge. When that is outside [viewport] (the selection touches the top of the view), it moves beyond
  /// the bottom edge; when both are outside (the selection is larger than the view), it is kept inside the view,
  /// [touchRadius] from its border, so it can always be reached.
  ((double, double), (double, double)) rotationHandle(se.ViewTransform v, {ui.Size? viewport}) {
    final (ux, uy) = _up;
    ((double, double), (double, double)) beyond(int hy) {
      final p = pointAt(0, hy);
      final (x, y) = v.toScreen(p.$1, p.$2);
      final s = hy < 0 ? 1.0 : -1.0;
      return ((x + s * ux * rotationOffset, y + s * uy * rotationOffset), (x, y));
    }

    final above = beyond(-1);
    if (viewport == null) return above;
    const m = touchRadius;
    bool inside((double, double) q) => q.$1 >= m && q.$1 <= viewport.width - m && q.$2 >= m && q.$2 <= viewport.height - m;
    if (inside(above.$1)) return above;
    final below = beyond(1);
    if (inside(below.$1)) return below;
    final (ax, ay) = above.$1;
    final clamped = (ax.clamp(m, math.max(m, viewport.width - m)).toDouble(), ay.clamp(m, math.max(m, viewport.height - m)).toDouble());
    return (clamped, clamped);
  }

  (double, double) rotationHandleScreen(se.ViewTransform v, {ui.Size? viewport}) => rotationHandle(v, viewport: viewport).$1;

  /// The handle at screen point ([sx], [sy]), or null. The rotation handle wins, then corners, then edges; among equals
  /// the nearest wins.
  HandleHit? hitHandle(se.ViewTransform v, double sx, double sy, {bool touch = false, ui.Size? viewport}) {
    final r = touch ? touchRadius : mouseRadius;
    if (endpoints case final ends?) {
      // The nearer endpoint wins when both are in reach (a line shorter than two targets on screen).
      final (ax, ay) = v.toScreen(ends.$1.$1, ends.$1.$2);
      final (bx, by) = v.toScreen(ends.$2.$1, ends.$2.$2);
      final da = _d2(ax, ay, sx, sy), db = _d2(bx, by, sx, sy);
      if (da <= r * r || db <= r * r) return HandleHit.endpoint(db < da ? 1 : 0);
      // Then waypoints, then insert handles; the nearest of each kind.
      HandleHit? best;
      var bestD = r * r;
      for (var i = 0; i < waypointsDoc.length; i++) {
        final (px, py) = v.toScreen(waypointsDoc[i].$1, waypointsDoc[i].$2);
        final d = _d2(px, py, sx, sy);
        if (d <= bestD) {
          best = HandleHit.waypoint(i);
          bestD = d;
        }
      }
      if (best != null) return best;
      for (final i in insertHandles(v)) {
        final q = _insertPoint(i);
        final (px, py) = v.toScreen(q.$1, q.$2);
        final d = _d2(px, py, sx, sy);
        if (d <= bestD) {
          best = HandleHit.insert(i);
          bestD = d;
        }
      }
      return best;
    }
    if (rotatable) {
      final (rx, ry) = rotationHandleScreen(v, viewport: viewport);
      if (_d2(rx, ry, sx, sy) <= r * r) return const HandleHit(0, 0, isRotation: true);
    }
    HandleHit? best;
    var bestD = double.infinity;
    var bestCorner = false;
    for (final (hx, hy) in handles(v)) {
      final (dx, dy) = pointAt(hx, hy);
      final (px, py) = v.toScreen(dx, dy);
      final d = _d2(px, py, sx, sy);
      if (d > r * r) continue;
      final corner = hx != 0 && hy != 0;
      if ((corner && !bestCorner) || (corner == bestCorner && d < bestD)) {
        best = HandleHit(hx, hy);
        bestD = d;
        bestCorner = corner;
      }
    }
    return best;
  }

  static double _d2(double ax, double ay, double bx, double by) => (ax - bx) * (ax - bx) + (ay - by) * (ay - by);

  /// Draws the outline and, with [showHandles], the handles. ([dx], [dy]) is a document offset (a drag in progress).
  void paint(ui.Canvas canvas, se.ViewTransform v, ui.Color accent, {double dx = 0, double dy = 0, bool showHandles = true, ui.Size? viewport}) {
    ui.Offset scr(int hx, int hy) {
      final (x, y) = pointAt(hx, hy);
      final (px, py) = v.toScreen(x + dx, y + dy);
      return ui.Offset(px, py);
    }

    final line = ui.Paint()
      ..style = ui.PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = accent;
    if (endpoints case final ends?) {
      ui.Offset at((double, double) p) {
        final (px, py) = v.toScreen(p.$1 + dx, p.$2 + dy);
        return ui.Offset(px, py);
      }

      final a = at(ends.$1), b = at(ends.$2);
      final c = connector;
      if (c != null) {
        final route = c.routeDocument;
        canvas.drawPath(ui.Path()..addPolygon([for (final p in route) at(p)], false), line);
        if (!showHandles) return;
        final fill = ui.Paint()..color = const ui.Color(0xFFFFFFFF);
        final solid = ui.Paint()..color = accent;
        for (final i in insertHandles(v)) {
          final q = at(_insertPoint(i));
          canvas.drawCircle(q, 3, fill);
          canvas.drawCircle(q, 3, line);
        }
        for (final w in waypointsDoc) {
          final r = ui.Rect.fromCenter(center: at(w), width: handleSize, height: handleSize);
          canvas.drawRect(r, fill);
          canvas.drawRect(r, line);
        }
        // An attached end is drawn filled, a free one hollow.
        for (final (p, e) in [(a, c.start), (b, c.end)]) {
          canvas.drawCircle(p, handleSize / 2 + 1, e is se.AttachedEnd ? solid : fill);
          canvas.drawCircle(p, handleSize / 2 + 1, line);
        }
        return;
      }
      canvas.drawLine(a, b, line);
      if (!showHandles) return;
      final fill = ui.Paint()..color = const ui.Color(0xFFFFFFFF);
      for (final p in [a, b]) {
        canvas.drawCircle(p, handleSize / 2 + 1, fill);
        canvas.drawCircle(p, handleSize / 2 + 1, line);
      }
      return;
    }
    final outline = ui.Path()..addPolygon([scr(-1, -1), scr(1, -1), scr(1, 1), scr(-1, 1)], true);
    canvas.drawPath(outline, line);
    if (!showHandles) return;

    final fill = ui.Paint()..color = const ui.Color(0xFFFFFFFF);
    if (rotatable) {
      final ((rx, ry), (sx, sy)) = rotationHandle(v, viewport: viewport);
      final rot = ui.Offset(rx + dx * v.scale, ry + dy * v.scale);
      final stem = ui.Offset(sx + dx * v.scale, sy + dy * v.scale);
      if (stem != rot) canvas.drawLine(stem, rot, line);
      canvas.drawCircle(rot, handleSize / 2 + 1, fill);
      canvas.drawCircle(rot, handleSize / 2 + 1, line);
    }
    for (final (hx, hy) in handles(v)) {
      final r = ui.Rect.fromCenter(center: scr(hx, hy), width: handleSize, height: handleSize);
      canvas.drawRect(r, fill);
      canvas.drawRect(r, line);
    }
  }

  /// Rotation about the box centre by the angle swept from [startDoc] to [curDoc]. With [snap], the resulting angle of a
  /// single element (or the swept angle of a multi-selection) is a multiple of 15 degrees. Null when nothing changes.
  se.Operation? rotateOp(se.Scene scene, HandleHit h, (double, double) startDoc, (double, double) curDoc, {bool snap = false}) {
    final (cx, cy) = center;
    final a0 = math.atan2(startDoc.$2 - cy, startDoc.$1 - cx);
    final a1 = math.atan2(curDoc.$2 - cy, curDoc.$1 - cx);
    var delta = a1 - a0;
    if (snap) {
      const step = math.pi / 12;
      final base = oriented ? (scene.element(ids.single)?.frame.rotation ?? 0) : 0.0;
      delta = ((base + delta) / step).round() * step - base;
    }
    if (delta.abs() < 1e-9) return null;
    return se.Transforms.rotate(scene, ids, delta, cx, cy);
  }

  /// Resize that puts handle [h] at [curDoc]. With [proportional] (or for a multi-selection containing rotated content)
  /// the aspect ratio is kept. Throws [se.OperationRejected] when the box would flip or vanish; null when nothing changes.
  se.Operation? resizeOp(se.Scene scene, HandleHit h, (double, double) curDoc, {bool proportional = false}) {
    if (h.isRotation || h.isEndpoint) return null;
    if (oriented) {
      final inv = toDocument.invert();
      if (inv == null) return null;
      final (lx, ly) = inv.apply(curDoc.$1, curDoc.$2);
      var l = box.left, t = box.top, r = box.right, b = box.bottom;
      if (h.hx > 0) r = lx;
      if (h.hx < 0) l = lx;
      if (h.hy > 0) b = ly;
      if (h.hy < 0) t = ly;
      if (proportional && h.isCorner && box.width > 0 && box.height > 0) {
        final s = math.max((r - l) / box.width, (b - t) / box.height);
        final w = box.width * s, hh = box.height * s;
        if (h.hx > 0) {
          r = l + w;
        } else {
          l = r - w;
        }
        if (h.hy > 0) {
          b = t + hh;
        } else {
          t = b - hh;
        }
      }
      // A zero-length side (a straight line) cannot be scaled; keep it where it is.
      if (box.width < 1e-9) (l, r) = (box.left, box.right);
      if (box.height < 1e-9) (t, b) = (box.top, box.bottom);
      final target = se.Rect(l, t, r, b);
      if (target == box) return null;
      if ((box.width > 0 && target.width <= 0) || (box.height > 0 && target.height <= 0)) throw se.OperationRejected('the box would flip', code: se.RejectionCode.wouldFlip);
      return se.Transforms.resizeLocal(scene, ids.single, target);
    }
    final w = box.width, hh = box.height;
    double fx = 1, fy = 1;
    final px = h.hx > 0 ? box.left : (h.hx < 0 ? box.right : box.centerX);
    final py = h.hy > 0 ? box.top : (h.hy < 0 ? box.bottom : box.centerY);
    if (h.hx != 0 && w > 0) fx = (h.hx > 0 ? curDoc.$1 - box.left : box.right - curDoc.$1) / w;
    if (h.hy != 0 && hh > 0) fy = (h.hy > 0 ? curDoc.$2 - box.top : box.bottom - curDoc.$2) / hh;
    if (!(fx > 0 && fy > 0)) throw se.OperationRejected('the box would flip', code: se.RejectionCode.wouldFlip);
    se.Operation uniform() {
      final s = h.isCorner ? math.max(fx, fy) : (h.hx != 0 ? fx : fy);
      return se.Transforms.scaleAbout(scene, ids, s, s, px, py);
    }

    if (fx == 1 && fy == 1) return null;
    if (proportional) return uniform();
    try {
      return se.Transforms.scaleAbout(scene, ids, fx, fy, px, py);
    } on se.OperationRejected {
      return uniform();
    }
  }
}

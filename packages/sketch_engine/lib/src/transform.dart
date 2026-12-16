import 'dart:math' as math;

import 'geometry.dart';
import 'model.dart';
import 'ops.dart';

/// Geometry of [e] scaled by (sx, sy) about its own local origin. Only the element's own data changes: box sizes,
/// point lists, or stroke scale factors (raw samples are never rewritten). Brush and stroke widths are not scaled.
/// Groups are handled by [Transforms] (their children move).
Element scaleGeometry(Element e, double sx, double sy) {
  switch (e) {
    case InkStrokeElement():
      return e.copyWith(scaleX: e.scaleX * sx, scaleY: e.scaleY * sy);
    case ShapeElement():
      if (e.usesPoints) {
        return e.copyWith(points: [for (var i = 0; i < e.points.length; i++) e.points[i] * (i.isEven ? sx : sy)]);
      }
      return e.copyWith(width: e.width * sx, height: e.height * sy, cornerRadius: e.cornerRadius * math.min(sx, sy));
    case TextElement():
      // A uniform scale scales the typography with the box (the text looks the same, larger); a non-uniform one only
      // changes the box, and the text re-wraps at its own size.
      if (_uniform(sx, sy)) return e.copyWith(width: e.width * sx, height: e.height * sy, fontSize: e.fontSize * sx, padding: e.padding * sx);
      return e.copyWith(width: e.width * sx, height: e.height * sy);
    case StickyNoteElement():
      if (_uniform(sx, sy)) return e.copyWith(width: e.width * sx, height: e.height * sy, fontSize: e.fontSize * sx, padding: e.padding * sx);
      return e.copyWith(width: e.width * sx, height: e.height * sy);
    case ImageElement():
      return e.copyWith(width: e.width * sx, height: e.height * sy);
    case FrameElement():
      return e.copyWith(width: e.width * sx, height: e.height * sy);
    case ConnectorElement():
      // Free ends and waypoints scale; attached ends follow their targets.
      ConnectorEnd sc(ConnectorEnd end) => end is FreeEnd ? FreeEnd(end.x * sx, end.y * sy) : end;
      return e.copyWith(start: sc(e.start), end: sc(e.end), waypoints: [for (var i = 0; i < e.waypoints.length; i++) e.waypoints[i] * (i.isEven ? sx : sy)]);
    case GroupElement():
      return e;
  }
}

bool _uniform(double sx, double sy) => (sx - sy).abs() <= 1e-9 * math.max(sx.abs(), sy.abs());

/// The local-space rectangle that resize handles work on: the element's geometry without stroke or brush inflation,
/// so dragging a handle to a point puts the visible edge (centerline) there. Null for groups.
Rect? geometryBox(Element e) => switch (e) {
      InkStrokeElement() => () {
          if (e.ink.length == 0) return null;
          final (l, t, r, b) = e.ink.extent;
          final xs = [l * e.scaleX, r * e.scaleX], ys = [t * e.scaleY, b * e.scaleY];
          return Rect(xs.reduce(math.min), ys.reduce(math.min), xs.reduce(math.max), ys.reduce(math.max));
        }(),
      ShapeElement() when e.usesPoints => () {
          if (e.points.length < 2) return null;
          var l = e.points[0], t = e.points[1], r = l, b = t;
          for (var i = 2; i + 1 < e.points.length; i += 2) {
            l = math.min(l, e.points[i]);
            r = math.max(r, e.points[i]);
            t = math.min(t, e.points[i + 1]);
            b = math.max(b, e.points[i + 1]);
          }
          return Rect(l, t, r, b);
        }(),
      ShapeElement() => Rect(0, 0, e.width, e.height),
      TextElement() => Rect(0, 0, e.width, e.height),
      StickyNoteElement() => Rect(0, 0, e.width, e.height),
      ImageElement() => Rect(0, 0, e.width, e.height),
      FrameElement() => Rect(0, 0, e.width, e.height),
      ConnectorElement() => () {
          final p = e.route;
          if (p.length < 2) return null;
          var l = p[0], t = p[1], r = l, b = t;
          for (var i = 2; i + 1 < p.length; i += 2) {
            l = math.min(l, p[i]);
            r = math.max(r, p[i]);
            t = math.min(t, p[i + 1]);
            b = math.max(b, p[i + 1]);
          }
          return Rect(l, t, r, b);
        }(),
      GroupElement() => null,
    };

bool _hasRotation(Scene s, Element e) {
  if (e.frame.rotation != 0) return true;
  if (e is GroupElement) {
    for (final c in e.childIds) {
      final ce = s.elements[c];
      if (ce != null && _hasRotation(s, ce)) return true;
    }
  }
  return false;
}

/// Transformation builders. Every result is a [Batch] of [ReplaceElement]s, so undo is exact and element identities and
/// z-order never change. Locked elements are skipped by the editor before calling these; the builders reject them.
class Transforms {
  const Transforms._();

  static void _checkUnlocked(Scene s, Iterable<String> ids) {
    for (final id in ids) {
      final e = s.elements[id];
      if (e == null) throw OperationRejected('element $id does not exist', code: RejectionCode.notFound, details: {'id': id});
      if (e.locked) throw OperationRejected('element $id is locked', code: RejectionCode.locked, details: {'id': id});
    }
  }

  static (double, double) _rotate(double x, double y, double px, double py, double a) {
    final c = math.cos(a), sn = math.sin(a);
    final dx = x - px, dy = y - py;
    return (px + dx * c - dy * sn, py + dx * sn + dy * c);
  }

  /// Rotates top-level elements by [radians] about the document point ([px], [py]). Rigid: only frames change.
  static Operation rotate(Scene s, Iterable<String> ids, double radians, double px, double py) {
    final list = ids.toList();
    _checkUnlocked(s, list);
    final ops = <Operation>[];
    for (final id in list) {
      final p = s.placementOf(id);
      if (p == null || !p.isLayer) throw OperationRejected('$id is not a top-level element', code: RejectionCode.notTopLevel, details: {'id': id});
      final e = s.elements[id]!;
      if (e is FrameElement) throw OperationRejected('frames do not rotate', code: RejectionCode.frameNotRotatable);
      final (nx, ny) = _rotate(e.frame.x, e.frame.y, px, py, radians);
      ops.add(ReplaceElement(e.withFrame(Frame(nx, ny, e.frame.rotation + radians)), opLabel: 'Rotate'));
    }
    return Batch('Rotate', ops);
  }

  /// Scales top-level elements by (sx, sy) about the document point ([px], [py]): positions move away from the pivot,
  /// geometry scales about each element's own origin (text and sticky notes scale their typography only when the scale is
/// uniform). A non-uniform scale is rejected when an element (or anything
  /// inside a group) is rotated, because rigid frames cannot express the resulting shear; callers use a uniform
  /// factor in that case. Factors must be positive (no flipping in the MVP).
  static Operation scaleAbout(Scene s, Iterable<String> ids, double sx, double sy, double px, double py) {
    final list = ids.toList();
    _checkUnlocked(s, list);
    if (!(sx > 0 && sy > 0) || !sx.isFinite || !sy.isFinite) throw OperationRejected('scale factors must be positive and finite', code: RejectionCode.invalidOperation);
    final ops = <Operation>[];
    for (final id in list) {
      final p = s.placementOf(id);
      if (p == null || !p.isLayer) throw OperationRejected('$id is not a top-level element', code: RejectionCode.notTopLevel, details: {'id': id});
      _scaleInto(s, s.elements[id]!, sx, sy, px, py, ops);
    }
    return Batch('Resize', ops);
  }

  static void _scaleInto(Scene s, Element e, double sx, double sy, double px, double py, List<Operation> ops) {
    if ((sx - sy).abs() > 1e-12 * math.max(sx, sy) && _hasRotation(s, e)) {
      throw OperationRejected('${e.id} is rotated; only uniform scaling is possible', code: RejectionCode.rotatedNonUniformScale, details: {'id': e.id});
    }
    final nx = px + (e.frame.x - px) * sx, ny = py + (e.frame.y - py) * sy;
    final moved = e.withFrame(Frame(nx, ny, e.frame.rotation));
    if (e is GroupElement) {
      ops.add(ReplaceElement(moved, opLabel: 'Resize'));
      // Children are in the group's local frame, whose origin is now at (nx, ny); scale them about that origin.
      for (final c in e.childIds) {
        final ce = s.elements[c];
        if (ce != null) _scaleInto(s, ce, sx, sy, 0, 0, ops);
      }
      return;
    }
    ops.add(ReplaceElement(scaleGeometry(moved, sx, sy), opLabel: 'Resize'));
  }

  /// Resizes one element along its own axes, so that its [geometryBox] becomes [target] (both in the element's local
  /// coordinates before the change). Works for rotated elements; the element's frame moves so the opposite edge stays put.
  static Operation resizeLocal(Scene s, String id, Rect target) {
    _checkUnlocked(s, [id]);
    final e = s.elements[id]!;
    if (e is GroupElement) throw OperationRejected('resize groups with scaleAbout', code: RejectionCode.invalidOperation);
    final box = geometryBox(e);
    if (box == null) throw OperationRejected('$id has no geometry to resize', code: RejectionCode.noGeometry, details: {'id': id});
    final sx = box.width.abs() < 1e-9 ? 1.0 : target.width / box.width;
    final sy = box.height.abs() < 1e-9 ? 1.0 : target.height / box.height;
    if (!(sx > 0 && sy > 0) || !sx.isFinite || !sy.isFinite) throw OperationRejected('the box would be empty or flipped', code: RejectionCode.wouldFlip);
    // Local point L maps to L' = target.topLeft + (L - box.topLeft) * s. The new origin is L'(0, 0) in old local space.
    final ox = target.left - box.left * sx, oy = target.top - box.top * sy;
    final m = s.documentAffine(id);
    final parent = s.placementOf(id)!;
    final parentAffine = parent.isLayer ? Affine.identity : s.documentAffine(parent.containerId);
    final (dx, dy) = m.apply(ox, oy);
    final (lx, ly) = parentAffine.invert()!.apply(dx, dy);
    final next = scaleGeometry(e.withFrame(Frame(lx, ly, e.frame.rotation)), sx, sy);
    return ReplaceElement(next, opLabel: 'Resize');
  }

  /// True for a straight line or arrow shape with exactly two points: the elements that get endpoint handles.
  static bool hasEndpoints(Element? e) => e is ShapeElement && (e.kind == ShapeKind.line || e.kind == ShapeKind.arrow) && e.points.length == 4;

  /// Document positions of the start and end of a line or arrow ([hasEndpoints]).
  static ((double, double), (double, double)) endpoints(Scene s, String id) {
    final e = s.elements[id];
    if (!hasEndpoints(e)) throw OperationRejected('$id is not a straight line or arrow', code: RejectionCode.notALine, details: {'id': id});
    final p = (e! as ShapeElement).points;
    final m = s.documentAffine(id);
    return (m.apply(p[0], p[1]), m.apply(p[2], p[3]));
  }

  /// Moves one endpoint ([index] 0 = start, 1 = end) of a line or arrow to document point ([x], [y]); the other endpoint
  /// stays exactly where it is. The frame keeps its rotation and is placed at the start point, so the stored form stays
  /// `points = [0, 0, dx, dy]` with the frame at the start. Rejected when the two endpoints would coincide.
  static Operation moveEndpoint(Scene s, String id, int index, double x, double y) {
    _checkUnlocked(s, [id]);
    if (index != 0 && index != 1) throw ArgumentError.value(index, 'index');
    final e = s.elements[id];
    if (!hasEndpoints(e) || e is! ShapeElement) throw OperationRejected('$id is not a straight line or arrow', code: RejectionCode.notALine, details: {'id': id});
    if (!x.isFinite || !y.isFinite) throw OperationRejected('the endpoint is not finite', code: RejectionCode.notFinite);
    final (a, b) = endpoints(s, id);
    final start = index == 0 ? (x, y) : a;
    final end = index == 1 ? (x, y) : b;
    final parent = s.placementOf(id)!;
    final toParent = parent.isLayer ? Affine.identity : s.documentAffine(parent.containerId).invert();
    if (toParent == null) throw OperationRejected('the parent transform is singular', code: RejectionCode.invalidOperation);
    final (sx, sy) = toParent.apply(start.$1, start.$2);
    final (ex, ey) = toParent.apply(end.$1, end.$2);
    final back = Affine.rotation(-e.frame.rotation);
    final (lx, ly) = back.apply(ex - sx, ey - sy);
    if (lx * lx + ly * ly == 0) throw OperationRejected('the endpoints would coincide', code: RejectionCode.endpointsCoincide);
    return ReplaceElement(e.copyWith(points: [0, 0, lx, ly], frame: Frame(sx, sy, e.frame.rotation)), opLabel: 'Move endpoint');
  }

  /// Copies of the elements (and, for groups, everything inside them, with new ids) offset by (dx, dy). In each layer
  /// the copies go just above the topmost original of that layer, in the originals' order. Returns the operation and the
  /// ids of the new top-level copies.
  static (Operation, List<String>) duplicate(Scene s, Iterable<String> ids, String Function() newId, {double dx = 16, double dy = 16}) {
    final (op, map) = duplicateMapped(s, ids, newId, dx: dx, dy: dy);
    return (op, map.values.toList());
  }

  /// As [duplicate], with the id of each top-level copy keyed by its original's id (in paint order).
  static (Operation, Map<String, String>) duplicateMapped(Scene s, Iterable<String> ids, String Function() newId, {double dx = 16, double dy = 16}) {
    final list = ids.where((id) => s.placementOf(id)?.isLayer ?? false).toSet().toList();
    if (list.isEmpty) throw OperationRejected('nothing to duplicate', code: RejectionCode.nothingToDuplicate);
    list.sort((a, b) => _paintIndex(s, a).compareTo(_paintIndex(s, b)));
    final insertAt = <String, int>{};
    for (final id in list) {
      final p = s.placementOf(id)!;
      insertAt[p.containerId] = math.max(insertAt[p.containerId] ?? 0, p.index + 1);
    }
    final ops = <Operation>[];
    final created = <String, String>{};
    final all = <String, String>{}; // every copied id, nested ones included
    for (final id in list) {
      final layer = s.placementOf(id)!.containerId;
      final e = s.elements[id]!;
      final copyId = newId();
      created[id] = copyId;
      _addCopy(s, e, copyId, newId, ops, container: layer, index: insertAt[layer]!, offset: (dx, dy), all: all);
      insertAt[layer] = insertAt[layer]! + 1;
    }
    // Copied connectors attach to the copies of their targets. An end whose target was not copied becomes a free end at
    // the copy's position of that end (it does not reach back to the original).
    for (var i = 0; i < ops.length; i++) {
      final op = ops[i];
      if (op is! AddElement) continue;
      final c = op.element;
      if (c is! ConnectorElement) continue;
      final orig = s.elements[all.entries.firstWhere((x) => x.value == c.id).key]! as ConnectorElement;
      ConnectorEnd remap(ConnectorEnd end) {
        if (end is! AttachedEnd) return end;
        final to = all[end.elementId];
        if (to != null) return AttachedEnd(to, end.u, end.v, end.atX + dx, end.atY + dy, side: end.side);
        final (lx, ly) = (orig.frame.toAffine().invert() ?? Affine.identity).apply(end.atX, end.atY);
        return FreeEnd(lx, ly);
      }

      ops[i] = AddElement(c.copyWith(start: remap(c.start), end: remap(c.end)), op.containerId, op.index);
    }
    return (Batch('Duplicate', ops), created);
  }

  static void _addCopy(Scene s, Element e, String id, String Function() newId, List<Operation> ops, {required String container, int? index, (double, double)? offset, Map<String, String>? all}) {
    all?[e.id] = id;
    final f = offset == null ? e.frame : e.frame.translated(offset.$1, offset.$2);
    if (e is GroupElement) {
      ops.add(AddElement(GroupElement(id: id, childIds: const [], frame: f, name: e.name, refs: e.refs, extra: e.extra), container, index));
      for (final c in e.childIds) {
        final ce = s.elements[c];
        if (ce != null) _addCopy(s, ce, newId(), newId, ops, container: id, all: all);
      }
      return;
    }
    ops.add(AddElement(_withId(e, id).withFrame(f), container, index));
  }
  static Element _withId(Element e, String id) => switch (e) {
        InkStrokeElement() => InkStrokeElement(id: id, ink: e.ink, brush: e.brush, color: e.color, opacity: e.opacity, scaleX: e.scaleX, scaleY: e.scaleY, inputKind: e.inputKind, frame: e.frame, name: e.name, refs: e.refs, extra: e.extra),
        ShapeElement() => ShapeElement(id: id, kind: e.kind, width: e.width, height: e.height, cornerRadius: e.cornerRadius, points: e.points, fill: e.fill, stroke: e.stroke, strokeWidth: e.strokeWidth, opacity: e.opacity, frame: e.frame, name: e.name, refs: e.refs, extra: e.extra),
        TextElement() => e.copyWith(id: id),
        StickyNoteElement() => e.copyWith(id: id),
        ImageElement() => e.copyWith(id: id, locked: false),
        // A copied frame starts empty; [Frames.duplicate] fills in the copies of its members.
        FrameElement() => e.copyWith(id: id, memberIds: const [], locked: false),
        // Attached ends are re-pointed by [duplicateMapped] once every copy has its id.
        ConnectorElement() => e.copyWith(id: id),
        GroupElement() => throw StateError('groups are copied by _copyTree'),
      };

  static int _paintIndex(Scene s, String id) {
    var i = 0;
    for (final l in s.layers) {
      for (final e in l.elementIds) {
        if (e == id) return i;
        i++;
      }
    }
    return -1;
  }

  /// Aligns top-level elements by their document bounds.
  static Operation align(Scene s, Iterable<String> ids, AlignMode mode) {
    final list = ids.toList();
    _checkUnlocked(s, list);
    final boxes = {for (final id in list) id: s.documentBounds(id)};
    final all = Rect.unionAll(boxes.values.whereType<Rect>());
    if (all == null || list.length < 2) throw OperationRejected('align needs at least two elements with bounds', code: RejectionCode.alignNeedsTwo);
    final ops = <Operation>[];
    for (final id in list) {
      final b = boxes[id];
      if (b == null) continue;
      final (dx, dy) = switch (mode) {
        AlignMode.left => (all.left - b.left, 0.0),
        AlignMode.centerX => (all.centerX - b.centerX, 0.0),
        AlignMode.right => (all.right - b.right, 0.0),
        AlignMode.top => (0.0, all.top - b.top),
        AlignMode.middle => (0.0, all.centerY - b.centerY),
        AlignMode.bottom => (0.0, all.bottom - b.bottom),
      };
      if (dx == 0 && dy == 0) continue;
      final e = s.elements[id]!;
      ops.add(ReplaceElement(e.withFrame(e.frame.translated(dx, dy)), opLabel: 'Align'));
    }
    return Batch('Align', ops);
  }

  /// Spreads three or more elements so the gaps between their bounds are equal, keeping the outermost two in place.
  static Operation distribute(Scene s, Iterable<String> ids, {required bool horizontal}) {
    final list = ids.toList();
    _checkUnlocked(s, list);
    final items = [for (final id in list) if (s.documentBounds(id) case final b?) (id, b)];
    if (items.length < 3) throw OperationRejected('distribute needs at least three elements', code: RejectionCode.distributeNeedsThree);
    items.sort((a, b) => horizontal ? a.$2.left.compareTo(b.$2.left) : a.$2.top.compareTo(b.$2.top));
    double lo(Rect r) => horizontal ? r.left : r.top;
    double size(Rect r) => horizontal ? r.width : r.height;
    final span = (horizontal ? items.last.$2.right : items.last.$2.bottom) - lo(items.first.$2);
    final used = items.fold<double>(0, (a, i) => a + size(i.$2));
    final gap = (span - used) / (items.length - 1);
    var at = lo(items.first.$2);
    final ops = <Operation>[];
    for (final (id, b) in items) {
      final d = at - lo(b);
      if (d != 0) {
        final e = s.elements[id]!;
        ops.add(ReplaceElement(e.withFrame(horizontal ? e.frame.translated(d, 0) : e.frame.translated(0, d)), opLabel: 'Distribute'));
      }
      at += size(b) + gap;
    }
    return Batch('Distribute', ops);
  }
}

enum AlignMode { left, centerX, right, top, middle, bottom }

/// Geometry of a new shape dragged from (x0, y0) to (x1, y1) in document space. With [constrain], boxes become squares
/// and lines snap to multiples of 45 degrees. The frame origin is the top-left (boxes) or the start point (lines).
ShapeElement shapeFromDrag(String id, ShapeKind kind, double x0, double y0, double x1, double y1, {bool constrain = false, int? fill, int? stroke = 0xFF1B1B1B, double strokeWidth = 2, int polygonSides = 5}) {
  if (kind == ShapeKind.line || kind == ShapeKind.arrow || kind == ShapeKind.freeform) {
    var dx = x1 - x0, dy = y1 - y0;
    if (constrain) {
      final len = math.sqrt(dx * dx + dy * dy);
      final a = (math.atan2(dy, dx) / (math.pi / 4)).round() * (math.pi / 4);
      dx = len * math.cos(a);
      dy = len * math.sin(a);
    }
    return ShapeElement(id: id, kind: kind, points: [0, 0, dx, dy], stroke: stroke, strokeWidth: strokeWidth, frame: Frame(x0, y0));
  }
  var w = (x1 - x0).abs(), h = (y1 - y0).abs();
  if (constrain) w = h = math.max(w, h);
  final l = x1 >= x0 ? x0 : x0 - w, t = y1 >= y0 ? y0 : y0 - h;
  if (kind == ShapeKind.polygon) {
    final n = polygonSides.clamp(3, 12);
    final pts = <double>[];
    for (var i = 0; i < n; i++) {
      final a = -math.pi / 2 + i * 2 * math.pi / n;
      pts
        ..add(w / 2 + w / 2 * math.cos(a))
        ..add(h / 2 + h / 2 * math.sin(a));
    }
    return ShapeElement(id: id, kind: kind, points: pts, fill: fill, stroke: stroke, strokeWidth: strokeWidth, frame: Frame(l, t));
  }
  return ShapeElement(id: id, kind: kind, width: math.max(w, 1), height: math.max(h, 1), fill: fill, stroke: stroke, strokeWidth: strokeWidth, cornerRadius: math.min(16, math.min(w, h) / 4), frame: Frame(l, t));
}

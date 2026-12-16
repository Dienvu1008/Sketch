import 'dart:math' as math;

import 'geometry.dart';
import 'model.dart';
import 'ops.dart';
import 'routing.dart';
import 'transform.dart';
import 'validate.dart';

/// Connector rules (ADR-0015): which elements accept attachments, where an attachment lands, where a new connector goes
/// in z-order, and how attached ends follow their targets.
class Connectors {
  const Connectors._();

  /// The side midpoints, the default anchors, as (u, v): top, right, bottom, left.
  static const List<(double, double)> sideMidpoints = [(0.5, 0.0), (1.0, 0.5), (0.5, 1.0), (0.0, 0.5)];

  /// Elements a connector end can attach to: shapes with an outline (not lines, arrows or freeform paths), text boxes,
  /// sticky notes and images. Not ink strokes, frames (deferred), groups or other connectors.
  static bool isEligibleTarget(Element? e) => switch (e) {
        ShapeElement() => e.kind != ShapeKind.line && e.kind != ShapeKind.arrow && e.kind != ShapeKind.freeform,
        TextElement() || StickyNoteElement() || ImageElement() => true,
        _ => false,
      };

  /// The point of [box]'s outline in the direction of (u, v) from its centre, normalized so that the larger of
  /// |pu - 0.5| and |pv - 0.5| is 0.5. Null at the centre.
  static (double, double)? _perimeter(double u, double v) {
    final nu = u - 0.5, nv = v - 0.5;
    final m = math.max(nu.abs(), nv.abs());
    if (m == 0) return null;
    final k = 0.5 / m;
    return (0.5 + nu * k, 0.5 + nv * k);
  }

  /// Local position of anchor (u, v) on [e]'s outline (see [AttachedEnd]).
  static (double, double) outlinePoint(Element e, double u, double v) {
    final box = geometryBox(e)!;
    final cx = box.centerX, cy = box.centerY;
    final p = _perimeter(u, v);
    if (p == null) return (cx, cy);
    final px = box.left + p.$1 * box.width, py = box.top + p.$2 * box.height;
    if (e is! ShapeElement) return (px, py);
    switch (e.kind) {
      case ShapeKind.ellipse:
        final rx = box.width / 2, ry = box.height / 2;
        final dx = px - cx, dy = py - cy;
        if (rx == 0 || ry == 0) return (px, py);
        final s = 1 / math.sqrt((dx / rx) * (dx / rx) + (dy / ry) * (dy / ry));
        return (cx + dx * s, cy + dy * s);
      case ShapeKind.triangle:
        return _rayPolygon([box.width / 2, 0, box.width, box.height, 0, box.height], cx, cy, px, py);
      case ShapeKind.polygon:
        return _rayPolygon(e.points, cx, cy, px, py);
      default:
        return (px, py);
    }
  }

  /// Where the ray from (cx, cy) towards (px, py) first crosses the polygon [pts]; (px, py) when it does not.
  static (double, double) _rayPolygon(List<double> pts, double cx, double cy, double px, double py) {
    final dx = px - cx, dy = py - cy;
    final n = pts.length ~/ 2;
    double? best;
    for (var i = 0; i < n; i++) {
      final ax = pts[2 * i], ay = pts[2 * i + 1];
      final bx = pts[(2 * i + 2) % (2 * n)], by = pts[(2 * i + 3) % (2 * n)];
      final ex = bx - ax, ey = by - ay;
      final den = dx * ey - dy * ex;
      if (den.abs() < 1e-12) continue;
      final qx = ax - cx, qy = ay - cy;
      final t = (qx * ey - qy * ex) / den;
      final s = (qx * dy - qy * dx) / den;
      if (t > 1e-12 && s >= -1e-12 && s <= 1 + 1e-12 && (best == null || t < best)) best = t;
    }
    return best == null ? (px, py) : (cx + dx * best, cy + dy * best);
  }

  /// Document position and route direction of anchor (u, v) on element [id], or null when it is missing or not
  /// eligible. The direction is the side of the box the anchor lies on, turned by the element's rotation and rounded to
  /// the nearest document axis.
  ///
  /// [affineOf] can supply the element's document transform when the caller already knows it.
  static ({double x, double y, AnchorSide side})? resolveAnchor(Scene s, String id, double u, double v, {Affine Function(String id)? affineOf}) {
    final e = s.elements[id];
    if (!isEligibleTarget(e)) return null;
    final (lx, ly) = outlinePoint(e!, u, v);
    final m = affineOf == null ? s.documentAffine(id) : affineOf(id);
    final (x, y) = m.apply(lx, ly);
    final p = _perimeter(u, v);
    var side = AnchorSide.none;
    if (p != null) {
      final vertical = (p.$2 - 0.5).abs() >= (p.$1 - 0.5).abs();
      final (nx, ny) = vertical ? (0.0, p.$2 < 0.5 ? -1.0 : 1.0) : (p.$1 < 0.5 ? -1.0 : 1.0, 0.0);
      final dx = m.a * nx + m.c * ny, dy = m.b * nx + m.d * ny;
      side = dx.abs() > dy.abs() + 1e-12 ? (dx > 0 ? AnchorSide.right : AnchorSide.left) : (dy > 0 ? AnchorSide.bottom : AnchorSide.top);
    }
    return (x: x, y: y, side: side);
  }

  /// The anchor on element [id]'s outline in the direction of document point ([x], [y]) from its centre, as (u, v)
  /// on the box's perimeter. The centre itself gives the top midpoint.
  static (double, double) anchorToward(Scene s, String id, double x, double y) {
    final e = s.elements[id];
    if (e == null) throw OperationRejected('element $id does not exist', code: RejectionCode.notFound, details: {'id': id});
    final box = geometryBox(e);
    final inv = s.documentAffine(id).invert();
    if (box == null || inv == null) throw OperationRejected('$id has no outline', code: RejectionCode.noGeometry, details: {'id': id});
    final (lx, ly) = inv.apply(x, y);
    final nu = box.width == 0 ? 0.0 : (lx - box.left) / box.width - 0.5;
    final nv = box.height == 0 ? 0.0 : (ly - box.top) / box.height - 0.5;
    final p = _perimeter(nu + 0.5, nv + 0.5);
    if (p == null) return sideMidpoints.first;
    // Exact 0 or 1 on the dominant axis, so the anchor lies on the perimeter despite rounding.
    final vertical = nv.abs() >= nu.abs();
    final u = vertical ? p.$1.clamp(0.0, 1.0).toDouble() : (nu < 0 ? 0.0 : 1.0);
    final v = vertical ? (nv < 0 ? 0.0 : 1.0) : p.$2.clamp(0.0, 1.0).toDouble();
    return (u, v);
  }

  /// An end attached to [id] at (u, v), resolved now. Throws [OperationRejected] when [id] cannot take attachments.
  static AttachedEnd attach(Scene s, String id, double u, double v) {
    if (!(u >= 0 && u <= 1 && v >= 0 && v <= 1)) throw OperationRejected('an anchor lies in 0..1 on both axes', code: RejectionCode.invalidAnchor);
    final r = resolveAnchor(s, id, u, v);
    if (r == null) {
      final missing = s.elements[id] == null;
      throw OperationRejected(missing ? 'element $id does not exist' : '$id cannot have connectors attached',
          code: missing ? RejectionCode.notFound : RejectionCode.cannotAttach, details: {'id': id});
    }
    return AttachedEnd(id, u, v, r.x, r.y, side: r.side);
  }

  /// [c] with its attached ends re-resolved against [s]; [c] itself when nothing changed. An end whose target is in
  /// [removed] (deleted by the operation being applied) becomes a free end at its last resolved position. An end whose
  /// target is missing for another reason (a dangling reference read from a file) or is not eligible keeps its data and
  /// is drawn at its last resolved position.
  static ConnectorElement refresh(Scene s, ConnectorElement c, {Set<String> removed = const {}, Affine Function(String id)? affineOf}) {
    ConnectorEnd fix(ConnectorEnd e) {
      if (e is! AttachedEnd) return e;
      final target = s.elements[e.elementId];
      if (target == null) {
        if (!removed.contains(e.elementId)) return e;
        final inv = c.frame.toAffine().invert() ?? Affine.identity;
        final (x, y) = inv.apply(e.atX, e.atY);
        return FreeEnd(x, y);
      }
      final r = resolveAnchor(s, e.elementId, e.u, e.v, affineOf: affineOf);
      if (r == null || (r.x == e.atX && r.y == e.atY && r.side == e.side)) return e;
      return e.withResolved(r.x, r.y, r.side);
    }

    final a = fix(c.start), b = fix(c.end);
    if (identical(a, c.start) && identical(b, c.end)) return c;
    return c.copyWith(start: a, end: b);
  }

  /// Every connector re-resolved (after loading). Returns [s] when nothing changed.
  static Scene resolveAll(Scene s) {
    Map<String, Element>? out;
    for (final e in s.elements.values) {
      if (e is! ConnectorElement) continue;
      final n = refresh(s, e);
      if (!identical(n, e)) (out ??= Map.of(s.elements))[e.id] = n;
    }
    return out == null ? s : Scene(layers: s.layers, elements: out);
  }

  /// The topmost top-level element in a visible layer that can take a connector end and whose box (its
  /// [geometryBox], grown by [tolerance] document units) contains document point ([x], [y]). The inside of an unfilled
  /// shape counts, so a drop anywhere on the object attaches to it.
  static String? targetAt(Scene s, double x, double y, {double tolerance = 0}) {
    for (var li = s.layers.length - 1; li >= 0; li--) {
      final layer = s.layers[li];
      if (!layer.visible) continue;
      for (var i = layer.elementIds.length - 1; i >= 0; i--) {
        final e = s.elements[layer.elementIds[i]];
        if (!isEligibleTarget(e)) continue;
        final inv = e!.frame.toAffine().invert();
        final b = geometryBox(e);
        if (inv == null || b == null) continue;
        final (lx, ly) = inv.apply(x, y);
        if (b.inflate(tolerance).containsPoint(lx, ly)) return e.id;
      }
    }
    return null;
  }

  /// [targetAt] through a [ConnectorTargetIndex] of [s], built on first use and kept while [s] is the same object. A
  /// connector gesture queries one point per pointer move against an unchanged scene, so the index is built once per
  /// gesture (or less) and each query looks at the elements near the point only.
  static String? targetAtIndexed(Scene s, double x, double y, {double tolerance = 0}) => (_indexes[s] ??= ConnectorTargetIndex(s)).at(x, y, tolerance: tolerance);

  static final Expando<ConnectorTargetIndex> _indexes = Expando('connector target index');

  /// Ids of the connectors with an end attached to one of [topLevelIds] or to anything inside them. Their drawing
  /// depends on those elements: a cache must treat them as live while those elements move.
  static Set<String> attachedTo(Scene s, Set<String> topLevelIds) {
    if (topLevelIds.isEmpty) return const {};
    final out = <String>{};
    for (final id in s.connectorIds) {
      final e = s.elements[id]! as ConnectorElement;
      for (final end in [e.start, e.end]) {
        if (end is AttachedEnd && s.elements.containsKey(end.elementId) && topLevelIds.contains(topLevelOf(s, end.elementId))) {
          out.add(e.id);
          break;
        }
      }
    }
    return out;
  }

  /// The top-level element that contains [id] (itself when top-level).
  static String topLevelOf(Scene s, String id) {
    var cur = id;
    var p = s.placementOf(cur);
    while (p != null && !p.isLayer) {
      cur = p.containerId;
      p = s.placementOf(cur);
    }
    return cur;
  }

  /// Adds connector [c] just above the higher (in paint order) of the elements its ends are attached to, in that
  /// element's layer; with no attached end, at the top of [layerId]. Nothing else moves in z-order. Ends attached to
  /// elements that cannot take attachments are rejected.
  static Operation create(Scene s, ConnectorElement c, {required String layerId}) {
    if (s.elements.containsKey(c.id)) throw OperationRejected('id ${c.id} already exists', code: RejectionCode.alreadyExists, details: {'id': c.id});
    (int, int, String)? best; // layer index, index in layer, layer id
    for (final e in [c.start, c.end]) {
      if (e is! AttachedEnd) continue;
      if (e.elementId == c.id || !isEligibleTarget(s.elements[e.elementId])) throw OperationRejected('${e.elementId} cannot have connectors attached', code: RejectionCode.cannotAttach, details: {'id': e.elementId});
      final p = s.placementOf(topLevelOf(s, e.elementId));
      if (p == null || !p.isLayer) throw OperationRejected('${e.elementId} is not in the scene', code: RejectionCode.notFound, details: {'id': e.elementId});
      final li = s.layerIndex(p.containerId);
      if (best == null || li > best.$1 || (li == best.$1 && p.index > best.$2)) best = (li, p.index, p.containerId);
    }
    final ConnectorElement resolved = refresh(s, c);
    if (best == null) {
      if (s.layerById(layerId) == null) throw OperationRejected('layer $layerId does not exist', code: RejectionCode.layerNotFound, details: {'id': layerId});
      return Batch('Add connector', [AddElement(resolved, layerId)]);
    }
    return Batch('Add connector', [AddElement(resolved, best.$3, best.$2 + 1)]);
  }

  /// Load-time and editing diagnostics of connectors, all warnings: ends attached to missing or ineligible elements
  /// (drawn at their last resolved position, nothing removed) and presentation values this build does not know (drawn
  /// with the default, the original value kept for saving).
  static List<Diagnostic> diagnostics(Scene s) {
    final out = <Diagnostic>[];
    for (final c in s.elements.values) {
      if (c is! ConnectorElement) continue;
      final p = 'elements[${c.id}]';
      for (final (name, e) in [('start', c.start), ('end', c.end)]) {
        if (e is! AttachedEnd) continue;
        final t = s.elements[e.elementId];
        if (t == null) {
          out.add(Diagnostic(Severity.warning, '$p.$name', 'dangling-attachment',
              'the $name is attached to ${e.elementId}, which does not exist; it is drawn at its last known position and kept', {'end': name, 'target': e.elementId}));
        } else if (e.elementId == c.id || !isEligibleTarget(t)) {
          out.add(Diagnostic(Severity.warning, '$p.$name', 'ineligible-attachment',
              'the $name is attached to ${e.elementId} (${t.type}), which cannot take connectors; it is drawn at its last known position and kept', {'end': name, 'target': e.elementId, 'targetType': t.type}));
        }
      }
      for (final k in c.preserved.entries) {
        out.add(Diagnostic(Severity.warning, '$p.${k.key}', 'unknown-value', '${k.key} "${k.value}" is not supported by this version; the default is shown and the value is kept', {'property': k.key, 'value': k.value}));
      }
    }
    return out;
  }
}

/// A uniform grid over the document bounds of the elements [Connectors.targetAt] considers (top-level, eligible, in a
/// visible layer), for repeated point queries against one scene. Same answer as [Connectors.targetAt]: the candidate
/// with the highest paint position whose box (grown by the tolerance) contains the point.
///
/// Why a grid: queries are single points, elements on a board are of similar size and spread out, and the scene does
/// not change during the gesture. Elements covering more than [maxCellsPerElement] cells are kept in a short list that
/// every query checks, so a few huge objects do not fill the grid.
class ConnectorTargetIndex {
  ConnectorTargetIndex(Scene s, {this.cellSize = 256, this.maxCellsPerElement = 256}) {
    var paint = 0;
    for (final layer in s.layers) {
      for (final id in layer.elementIds) {
        final z = paint++;
        if (!layer.visible) continue;
        final e = s.elements[id];
        if (!Connectors.isEligibleTarget(e)) continue;
        final m = e!.frame.toAffine();
        final inv = m.invert();
        final box = geometryBox(e);
        if (inv == null || box == null) continue;
        final t = _Target(id, z, inv, box);
        final b = m.applyToRect(box);
        final x0 = (b.left / cellSize).floor(), x1 = (b.right / cellSize).floor();
        final y0 = (b.top / cellSize).floor(), y1 = (b.bottom / cellSize).floor();
        if ((x1 - x0 + 1) * (y1 - y0 + 1) > maxCellsPerElement) {
          _large.add(t);
          continue;
        }
        for (var cx = x0; cx <= x1; cx++) {
          for (var cy = y0; cy <= y1; cy++) {
            (_cells[_key(cx, cy)] ??= []).add(t);
          }
        }
      }
    }
  }

  final double cellSize;
  final int maxCellsPerElement;
  final Map<int, List<_Target>> _cells = {};
  final List<_Target> _large = [];

  static int _key(int cx, int cy) => (cx << 32) ^ (cy & 0xFFFFFFFF);

  /// The topmost eligible element whose box, grown by [tolerance], contains document point ([x], [y]), or null.
  String? at(double x, double y, {double tolerance = 0}) {
    _Target? best;
    void test(_Target t) {
      if (best != null && t.z <= best!.z) return;
      final (lx, ly) = t.inv.apply(x, y);
      if (t.box.inflate(tolerance).containsPoint(lx, ly)) best = t;
    }

    final x0 = ((x - tolerance) / cellSize).floor(), x1 = ((x + tolerance) / cellSize).floor();
    final y0 = ((y - tolerance) / cellSize).floor(), y1 = ((y + tolerance) / cellSize).floor();
    for (var cx = x0; cx <= x1; cx++) {
      for (var cy = y0; cy <= y1; cy++) {
        final list = _cells[_key(cx, cy)];
        if (list != null) list.forEach(test);
      }
    }
    _large.forEach(test);
    return best?.id;
  }
}

class _Target {
  _Target(this.id, this.z, this.inv, this.box);
  final String id;
  final int z;
  final Affine inv;
  final Rect box;
}
/// The follow step of [Operation.apply]: connectors whose attached elements (or their groups) were changed, added or
/// removed by the operation get their resolved end positions updated, in the same working copy. An end whose target was
/// removed becomes free at its last position. Returns the inverses (the previous connector objects), so the change is
/// part of the same undo step, and the connector ids of the resulting scene. Equal inputs give equal positions, so
/// applying an inverse never changes anything here.
///
/// Cost: proportional to the number of connectors and of touched elements, not to the scene size. The connector ids are
/// carried from scene to scene, groups are only walked when a group was touched, and top-level targets are resolved
/// from their own frame.
(List<Operation>, List<String>) followConnectors(SceneWorkingCopy w) {
  final touched = w.touched;
  final before = w.base.connectorIds;
  if (touched.isEmpty) return (const [], before);
  var ids = before;
  for (final id in touched) {
    if ((w.base.elements[id] is ConnectorElement) != (w.elements[id] is ConnectorElement)) {
      ids = [for (final x in {...before, ...touched}) if (w.elements[x] is ConnectorElement) x];
      break;
    }
  }
  if (ids.isEmpty) return (const [], ids);
  final view = w.toScene();
  final groupTouched = touched.any((id) => w.elements[id] is GroupElement);
  bool hit(String id) {
    if (touched.contains(id)) return true;
    if (!groupTouched) return false;
    var p = view.placementOf(id);
    while (p != null && !p.isLayer) {
      if (touched.contains(p.containerId)) return true;
      p = view.placementOf(p.containerId);
    }
    return false;
  }

  Affine affineOf(String id) {
    final e = w.elements[id];
    // Whichever placement index already exists; building one costs a pass over the scene.
    final top = (w.structural.contains(id) || w.hasParentIndex) ? w.isTopLevel(id) : (w.base.placementOf(id)?.isLayer ?? false);
    if (e != null && top) return e.frame.toAffine();
    return view.documentAffine(id);
  }

  final updates = <ConnectorElement>[];
  for (final id in ids) {
    final c = w.elements[id]! as ConnectorElement;
    final s = c.start, e = c.end;
    final sa = s is AttachedEnd ? s : null, ea = e is AttachedEnd ? e : null;
    if (sa == null && ea == null) continue;
    if (!touched.contains(id) && !(sa != null && hit(sa.elementId)) && !(ea != null && hit(ea.elementId))) continue;
    final removed = {
      for (final x in [sa, ea])
        if (x != null && touched.contains(x.elementId) && !w.elements.containsKey(x.elementId)) x.elementId
    };
    final n = Connectors.refresh(view, c, removed: removed, affineOf: affineOf);
    if (!identical(n, c)) updates.add(n);
  }
  final out = <Operation>[];
  for (final n in updates) {
    out.add(ReplaceElement(w.elements[n.id]!, opLabel: 'Follow'));
    w.elements[n.id] = n;
  }
  return (out, ids);
}
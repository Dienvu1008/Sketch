import 'dart:math' as math;

import 'geometry.dart';
import 'model.dart';
import 'ops.dart';
import 'transform.dart';

/// Frame operations (ADR-0014). A frame is a region with an explicit member list, never a container: members keep their
/// layers, z positions and coordinates. Membership changes only here, through explicit commands, never because of
/// geometry. Every result is one [Batch], so each command is one undo step.
class Frames {
  const Frames._();

  /// The frame that lists [id], or null.
  static FrameElement? frameOf(Scene s, String id) {
    for (final e in s.elements.values) {
      if (e is FrameElement && e.memberIds.contains(id)) return e;
    }
    return null;
  }

  /// [ids] plus the members of every frame among them (for moving and duplicating a frame with its content).
  static List<String> withMembers(Scene s, Iterable<String> ids) {
    final out = <String>[...ids];
    for (final id in ids) {
      final e = s.elements[id];
      if (e is FrameElement) {
        for (final m in e.memberIds) {
          if (s.elements.containsKey(m) && !out.contains(m)) out.add(m);
        }
      }
    }
    return out;
  }

  static void _checkMember(Scene s, String id) {
    final e = s.elements[id];
    if (e == null) throw OperationRejected('element $id does not exist', code: RejectionCode.notFound, details: {'id': id});
    if (e is FrameElement) throw OperationRejected('frames cannot be members of frames', code: RejectionCode.frameInFrame);
    final p = s.placementOf(id);
    if (p == null || !p.isLayer) throw OperationRejected('$id is inside a group; only top-level elements can be members', code: RejectionCode.insideGroup, details: {'id': id});
  }

  /// Removes [ids] from whatever frames list them (other than [except]), as operations.
  static List<Operation> _leaveOtherFrames(Scene s, Set<String> ids, {String? except}) => [
        for (final e in s.elements.values)
          if (e is FrameElement && e.id != except && e.memberIds.any(ids.contains))
            ReplaceElement(e.copyWith(memberIds: [for (final m in e.memberIds) if (!ids.contains(m)) m]), opLabel: 'Frame membership'),
      ];

  /// A new empty frame covering [box] (document units) at the back of [layerId].
  static Operation create(Scene s, String frameId, Rect box, String layerId, {String title = 'Frame', int? background}) {
    if (s.layerById(layerId) == null) throw OperationRejected('layer $layerId does not exist', code: RejectionCode.layerNotFound, details: {'id': layerId});
    if (!(box.width > 0 && box.height > 0)) throw OperationRejected('a frame needs a positive size', code: RejectionCode.frameNeedsSize);
    return Batch('Add frame', [AddElement(FrameElement(id: frameId, title: title, width: box.width, height: box.height, background: background, frame: Frame(box.left, box.top)), layerId, 0)]);
  }

  /// A new frame around [ids] (their document bounds grown by [margin]), with them as members. The frame goes to the
  /// back of [layerId]; members taken from another frame leave it in the same step.
  static Operation createFromSelection(Scene s, String frameId, Iterable<String> ids, String layerId, {String title = 'Frame', double margin = 24, int? background}) {
    final list = ids.toList();
    if (list.isEmpty) throw OperationRejected('select something to frame', code: RejectionCode.nothingSelected);
    for (final id in list) {
      _checkMember(s, id);
    }
    final b = Rect.unionAll([for (final id in list) if (s.documentBounds(id) case final r?) r]);
    if (b == null) throw OperationRejected('the selection has no extent', code: RejectionCode.noExtent);
    final box = b.inflate(margin);
    return Batch('Frame selection', [
      ..._leaveOtherFrames(s, list.toSet()),
      AddElement(FrameElement(id: frameId, title: title, width: box.width, height: box.height, background: background, memberIds: list, frame: Frame(box.left, box.top)), layerId, 0),
    ]);
  }

  /// Adds [ids] to [frameId] (taking them out of any other frame).
  static Operation addMembers(Scene s, String frameId, Iterable<String> ids) {
    final f = s.elements[frameId];
    if (f is! FrameElement) throw OperationRejected('$frameId is not a frame', code: RejectionCode.notAFrame, details: {'id': frameId});
    final add = [for (final id in ids) if (id != frameId) id];
    for (final id in add) {
      _checkMember(s, id);
    }
    final next = [...f.memberIds, for (final id in add) if (!f.memberIds.contains(id)) id];
    if (next.length == f.memberIds.length) throw OperationRejected('already in this frame', code: RejectionCode.alreadyInFrame);
    return Batch('Add to frame', [..._leaveOtherFrames(s, add.toSet(), except: frameId), ReplaceElement(f.copyWith(memberIds: next), opLabel: 'Add to frame')]);
  }

  /// Takes [ids] out of their frames. Nothing moves.
  static Operation removeMembers(Scene s, Iterable<String> ids) {
    final ops = _leaveOtherFrames(s, ids.toSet());
    if (ops.isEmpty) throw OperationRejected('not in a frame', code: RejectionCode.notInFrame);
    return Batch('Remove from frame', ops);
  }

  /// Deletes frames together with their members ("delete with contents"; plain delete keeps the members).
  static Operation deleteWithContents(Scene s, Iterable<String> frameIds) => Edits.remove(s, withMembers(s, frameIds));

  /// Copies of [ids] offset by (dx, dy); a copied frame brings copies of its members, and lists those copies.
  static (Operation, List<String>) duplicate(Scene s, Iterable<String> ids, String Function() newId, {double dx = 16, double dy = 16}) {
    final all = withMembers(s, ids);
    final (op, map) = Transforms.duplicateMapped(s, all, newId, dx: dx, dy: dy);
    final fix = <Operation>[];
    for (final MapEntry(key: orig, value: copy) in map.entries) {
      final e = s.elements[orig];
      if (e is FrameElement) {
        final members = [for (final m in e.memberIds) if (map[m] case final c?) c];
        fix.add(ReplaceElement(e.copyWith(id: copy, memberIds: members, frame: e.frame.translated(dx, dy), locked: false), opLabel: 'Duplicate'));
      }
    }
    final selected = ids.toSet();
    return (Batch('Duplicate', [op, ...fix]), [for (final MapEntry(key: o, value: c) in map.entries) if (selected.contains(o)) c]);
  }

  /// Members of [frameId] whose bounds lie entirely outside the frame's box: the editor can point them out. Nothing is
  /// changed by geometry.
  static List<String> membersOutside(Scene s, String frameId) {
    final f = s.elements[frameId];
    if (f is! FrameElement) return const [];
    final fb = s.documentBounds(frameId);
    if (fb == null) return const [];
    return [
      for (final m in f.memberIds)
        if (s.documentBounds(m) case final b? when !b.overlaps(fb)) m,
    ];
  }

  /// Document box of a frame without its title bar (its region for export).
  static Rect? region(Scene s, String frameId) {
    final f = s.elements[frameId];
    if (f is! FrameElement) return null;
    final m = s.documentAffine(frameId);
    return m.applyToRect(Rect(0, 0, math.max(f.width, 0), math.max(f.height, 0)));
  }
}

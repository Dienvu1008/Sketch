import 'dart:collection';

import 'connectors.dart';
import 'model.dart';

/// Why an operation was rejected, as a stable code a user interface can translate. The engine never produces user
/// text; [OperationRejected.message] is an English diagnostic for logs and developers.
enum RejectionCode {
  /// An element, layer or container named by the operation does not exist (`details['id']`).
  notFound,

  /// A layer named by the operation does not exist (`details['id']`).
  layerNotFound,

  /// An element or layer with this id already exists (`details['id']`).
  alreadyExists,

  /// The element is locked (`details['id']`).
  locked,

  /// The element is inside a group; the operation needs a top-level element (`details['id']`).
  insideGroup,

  /// The operation needs a top-level element (`details['id']`).
  notTopLevel,

  /// Connectors are always top-level elements of a layer.
  connectorsTopLevel,

  /// This element cannot take a connector end (`details['id']`): strokes, frames, groups, lines and connectors.
  cannotAttach,

  /// A connector anchor lies outside 0..1.
  invalidAnchor,

  /// The element has no geometry or outline for this operation (`details['id']`).
  noGeometry,

  /// The element is not a straight line or arrow (`details['id']`).
  notALine,

  /// The two ends of a line or connector would be at the same point.
  endpointsCoincide,

  /// A coordinate is not finite.
  notFinite,

  /// A resize would flip the box or make it empty.
  wouldFlip,

  /// A rotated element (or a group containing one) can only be scaled uniformly (`details['id']`).
  rotatedNonUniformScale,

  /// Frames do not rotate.
  frameNotRotatable,

  /// The element is not a frame (`details['id']`).
  notAFrame,

  /// A frame cannot be a member of a frame.
  frameInFrame,

  /// The element is already a member of this frame.
  alreadyInFrame,

  /// The element is not in a frame.
  notInFrame,

  /// A frame needs a positive size.
  frameNeedsSize,

  /// Nothing is selected for the operation.
  nothingSelected,

  /// The selection has no extent (nothing with a size).
  noExtent,

  /// Grouping needs at least two elements.
  groupNeedsTwo,

  /// The elements are on different layers.
  differentLayers,

  /// The element is not a group (`details['id']`).
  notAGroup,

  /// There is nothing to duplicate.
  nothingToDuplicate,

  /// Aligning needs at least two elements.
  alignNeedsTwo,

  /// Distributing needs at least three elements.
  distributeNeedsThree,

  /// The last layer cannot be removed.
  lastLayer,

  /// The operation is malformed (an internal error, for example an index out of range). Not caused by a user choice.
  invalidOperation,
}

/// Thrown when an operation cannot be applied. The scene is left unchanged.
class OperationRejected implements Exception {
  OperationRejected(this.message, {this.code = RejectionCode.invalidOperation, this.details = const {}});

  /// English diagnostic for logs and developers; never shown to users as is.
  final String message;

  /// What a user interface translates.
  final RejectionCode code;

  /// Structured values for the translated message, such as `id`.
  final Map<String, Object?> details;

  @override
  String toString() => 'OperationRejected(${code.name}): $message';
}

typedef OpResult = ({Scene scene, Operation inverse});

/// A mutable copy of a scene used while one operation (or a whole [Batch]) runs. It is created once per
/// [Operation.apply], so a batch of k primitive operations copies the element map once, not k times.
/// It is discarded if any operation throws, which makes every operation atomic.
class SceneWorkingCopy {
  SceneWorkingCopy(Scene s)
      : base = s,
        _tracked = _TrackedElements(Map.of(s.elements)),
        layers = List.of(s.layers);

  /// The scene this copy was made from.
  final Scene base;

  final _TrackedElements _tracked;
  Map<String, Element> get elements => _tracked;
  final List<Layer> layers;
  Map<String, String>? _parent;

  /// Ids of elements written, removed, inserted or taken out of a container so far (for [followConnectors]).
  Set<String> get touched => _tracked.touched;

  /// Ids of elements inserted into or taken out of a container so far.
  final Set<String> structural = {};

  Map<String, String> get _parents {
    final m = _parent;
    if (m != null) return m;
    final built = <String, String>{};
    for (final l in layers) {
      for (final id in l.elementIds) {
        built[id] = l.id;
      }
    }
    for (final e in elements.values) {
      if (e is GroupElement) {
        for (final c in e.childIds) {
          built[c] = e.id;
        }
      }
    }
    return _parent = built;
  }

  int layerIndex(String id) => layers.indexWhere((l) => l.id == id);

  /// True once the parent index exists (an operation looked up or changed a placement), so [isTopLevel] is cheap.
  bool get hasParentIndex => _parent != null;

  /// Whether [id] is now directly in a layer.
  bool isTopLevel(String id) {
    final c = _parents[id];
    return c != null && layerIndex(c) >= 0;
  }

  bool exists(String id) => elements.containsKey(id) || layerIndex(id) >= 0;

  /// The id list of a layer or group, or null when [containerId] is neither.
  List<String>? children(String containerId) {
    final li = layerIndex(containerId);
    if (li >= 0) return layers[li].elementIds;
    final g = elements[containerId];
    return g is GroupElement ? g.childIds : null;
  }

  void setChildren(String containerId, List<String> ids) {
    final view = UnmodifiableListView(ids);
    final li = layerIndex(containerId);
    if (li >= 0) {
      layers[li] = layers[li].copyWith(elementIds: view);
    } else {
      elements[containerId] = (elements[containerId]! as GroupElement).copyWith(childIds: view);
    }
  }

  Placement? placement(String id) {
    final c = _parents[id];
    if (c == null) return null;
    final list = children(c)!;
    return (containerId: c, isLayer: layerIndex(c) >= 0, index: list.indexOf(id));
  }

  /// Inserts [id] into a container and records its parent.
  void insertChild(String containerId, int index, String id) {
    final list = [...children(containerId)!]..insert(index, id);
    setChildren(containerId, list);
    _parents[id] = containerId;
    _tracked.touched.add(id);
    structural.add(id);
  }

  void removeChild(String containerId, int index, String id) {
    final list = [...children(containerId)!]..removeAt(index);
    setChildren(containerId, list);
    _parents.remove(id);
    _tracked.touched.add(id);
    structural.add(id);
  }

  bool isInSubtree(String root, String candidate) {
    if (root == candidate) return true;
    final e = elements[root];
    if (e is GroupElement) {
      for (final c in e.childIds) {
        if (isInSubtree(c, candidate)) return true;
      }
    }
    return false;
  }

  Scene toScene({List<String>? connectorIds}) => Scene.unsafeOwn(layers, _tracked.inner, connectorIds: connectorIds);
}

/// The element map of a working copy, recording which keys are written or removed.
class _TrackedElements extends MapBase<String, Element> {
  _TrackedElements(this.inner);
  final Map<String, Element> inner;
  final Set<String> touched = {};

  @override
  Element? operator [](Object? key) => inner[key];

  @override
  void operator []=(String key, Element value) {
    touched.add(key);
    inner[key] = value;
  }

  @override
  Element? remove(Object? key) {
    if (key is String) touched.add(key);
    return inner.remove(key);
  }

  @override
  void clear() {
    touched.addAll(inner.keys);
    inner.clear();
  }

  @override
  Iterable<String> get keys => inner.keys;
  @override
  Iterable<Element> get values => inner.values;
  @override
  bool containsKey(Object? key) => inner.containsKey(key);
  @override
  int get length => inner.length;
}

/// A reversible scene change. [apply] returns the new scene and the exact inverse operation, computed from the
/// scene it was applied to, so undo restores identities, positions in z-order and element objects.
abstract class Operation {
  const Operation();
  String get label;

  /// Applies to [scene] and returns the new scene with the inverse. Atomic: throws [OperationRejected] and changes nothing.
  OpResult apply(Scene scene) {
    final w = SceneWorkingCopy(scene);
    final inv = applyTo(w);
    // Connectors attached to anything this changed follow it, in the same step (ADR-0015).
    final (follow, connectorIds) = followConnectors(w);
    return (scene: w.toScene(connectorIds: connectorIds), inverse: follow.isEmpty ? inv : Batch(inv.label, [...follow.reversed, inv]));
  }

  /// Applies to a working copy and returns the inverse. For operation authors; [apply] is the public entry point.
  Operation applyTo(SceneWorkingCopy w);

  /// Rough heap size of the data this operation (and its inverse) retain.
  int get approxBytes => 64;
}

class Batch extends Operation {
  const Batch(this.label, this.ops);
  @override
  final String label;
  final List<Operation> ops;

  @override
  Operation applyTo(SceneWorkingCopy w) {
    final inverses = <Operation>[];
    for (final op in ops) {
      inverses.add(op.applyTo(w));
    }
    return Batch(label, inverses.reversed.toList());
  }

  @override
  int get approxBytes => ops.fold(64, (a, o) => a + o.approxBytes);
}

/// Adds [element] to a layer or group at [index] (null: on top). A group must be added empty.
class AddElement extends Operation {
  const AddElement(this.element, this.containerId, [this.index]);
  final Element element;
  final String containerId;
  final int? index;

  @override
  String get label => 'Add ${element.type}';

  @override
  int get approxBytes => 64 + element.approxBytes;

  @override
  Operation applyTo(SceneWorkingCopy w) {
    final e = element;
    if (w.exists(e.id)) throw OperationRejected('id ${e.id} already exists', code: RejectionCode.alreadyExists, details: {'id': e.id});
    final c = w.children(containerId);
    if (c == null) throw OperationRejected('container $containerId does not exist', code: RejectionCode.notFound, details: {'id': containerId});
    if (e is GroupElement && e.childIds.isNotEmpty) throw OperationRejected('a group must be added empty', code: RejectionCode.invalidOperation);
    if (e is ConnectorElement && w.layerIndex(containerId) < 0) throw OperationRejected('connectors are top-level elements', code: RejectionCode.connectorsTopLevel);
    final i = index ?? c.length;
    if (i < 0 || i > c.length) throw OperationRejected('index $i out of range 0..${c.length}', code: RejectionCode.invalidOperation);
    w.elements[e.id] = e;
    w.insertChild(containerId, i, e.id);
    return RemoveElement(e.id);
  }
}

/// Removes one element that has no children. The inverse restores the same object at the same z-position.
class RemoveElement extends Operation {
  const RemoveElement(this.id);
  final String id;

  @override
  String get label => 'Remove element';

  @override
  Operation applyTo(SceneWorkingCopy w) {
    final e = w.elements[id];
    final p = w.placement(id);
    if (e == null || p == null) throw OperationRejected('element $id does not exist', code: RejectionCode.notFound, details: {'id': id});
    if (e is GroupElement && e.childIds.isNotEmpty) throw OperationRejected('group $id still has children', code: RejectionCode.invalidOperation, details: {'id': id});
    w.removeChild(p.containerId, p.index, id);
    w.elements.remove(id);
    return AddElement(e, p.containerId, p.index);
  }
}

/// Replaces an element with a changed version of itself (same id and type, same children for groups).
class ReplaceElement extends Operation {
  const ReplaceElement(this.element, {this.opLabel = 'Edit element'});
  final Element element;
  final String opLabel;

  @override
  String get label => opLabel;

  @override
  int get approxBytes => 64 + element.approxBytes;

  @override
  Operation applyTo(SceneWorkingCopy w) {
    final old = w.elements[element.id];
    if (old == null) throw OperationRejected('element ${element.id} does not exist', code: RejectionCode.notFound, details: {'id': element.id});
    if (old.type != element.type) throw OperationRejected('cannot change the type of ${element.id}', code: RejectionCode.invalidOperation);
    final e = element;
    if (old is GroupElement && e is GroupElement && !_sameList(old.childIds, e.childIds)) {
      throw OperationRejected('group membership changes through MoveElement', code: RejectionCode.invalidOperation);
    }
    w.elements[e.id] = e;
    return ReplaceElement(old, opLabel: opLabel);
  }
}

bool _sameList(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// Moves an element to [index] of [containerId] (index after the element is taken out; null: on top).
class MoveElement extends Operation {
  const MoveElement(this.id, this.containerId, [this.index]);
  final String id, containerId;
  final int? index;

  @override
  String get label => 'Reorder';

  @override
  Operation applyTo(SceneWorkingCopy w) {
    final p = w.placement(id);
    if (p == null) throw OperationRejected('element $id does not exist', code: RejectionCode.notFound, details: {'id': id});
    if (w.children(containerId) == null) throw OperationRejected('container $containerId does not exist', code: RejectionCode.notFound, details: {'id': containerId});
    if (w.isInSubtree(id, containerId)) throw OperationRejected('cannot move $id into itself', code: RejectionCode.invalidOperation);
    if (w.elements[id] is ConnectorElement && w.layerIndex(containerId) < 0) throw OperationRejected('connectors are top-level elements', code: RejectionCode.connectorsTopLevel);
    w.removeChild(p.containerId, p.index, id);
    final to = w.children(containerId)!;
    final i = index ?? to.length;
    if (i < 0 || i > to.length) {
      // restore before rejecting so a failed move inside a batch still leaves the copy consistent
      w.insertChild(p.containerId, p.index, id);
      throw OperationRejected('index $i out of range 0..${to.length}', code: RejectionCode.invalidOperation);
    }
    w.insertChild(containerId, i, id);
    return MoveElement(id, p.containerId, p.index);
  }
}

class AddLayer extends Operation {
  const AddLayer(this.layer, [this.index]);
  final Layer layer;
  final int? index;

  @override
  String get label => 'Add layer';

  @override
  Operation applyTo(SceneWorkingCopy w) {
    if (w.exists(layer.id)) throw OperationRejected('id ${layer.id} already exists', code: RejectionCode.alreadyExists, details: {'id': layer.id});
    if (layer.elementIds.isNotEmpty) throw OperationRejected('a layer must be added empty', code: RejectionCode.invalidOperation);
    final i = index ?? w.layers.length;
    if (i < 0 || i > w.layers.length) throw OperationRejected('layer index out of range', code: RejectionCode.invalidOperation);
    w.layers.insert(i, layer);
    return RemoveLayer(layer.id);
  }
}

class RemoveLayer extends Operation {
  const RemoveLayer(this.id);
  final String id;

  @override
  String get label => 'Remove layer';

  @override
  Operation applyTo(SceneWorkingCopy w) {
    final i = w.layerIndex(id);
    if (i < 0) throw OperationRejected('layer $id does not exist', code: RejectionCode.layerNotFound, details: {'id': id});
    final l = w.layers[i];
    if (l.elementIds.isNotEmpty) throw OperationRejected('layer $id is not empty', code: RejectionCode.invalidOperation, details: {'id': id});
    if (w.layers.length == 1) throw OperationRejected('the last layer cannot be removed', code: RejectionCode.lastLayer);
    w.layers.removeAt(i);
    return AddLayer(l, i);
  }
}

/// Changes a layer's name, visibility, lock and opacity. Its element list is not changed.
class UpdateLayer extends Operation {
  const UpdateLayer(this.layerId, {this.name, this.visible, this.locked, this.opacity});
  final String layerId;
  final String? name;
  final bool? visible, locked;
  final double? opacity;

  @override
  String get label => 'Edit layer';

  @override
  Operation applyTo(SceneWorkingCopy w) {
    final i = w.layerIndex(layerId);
    if (i < 0) throw OperationRejected('layer $layerId does not exist', code: RejectionCode.layerNotFound, details: {'id': layerId});
    final old = w.layers[i];
    w.layers[i] = old.copyWith(name: name, visible: visible, locked: locked, opacity: opacity);
    return UpdateLayer(layerId, name: old.name, visible: old.visible, locked: old.locked, opacity: old.opacity);
  }
}

class MoveLayer extends Operation {
  const MoveLayer(this.id, this.index);
  final String id;
  final int index;

  @override
  String get label => 'Reorder layer';

  @override
  Operation applyTo(SceneWorkingCopy w) {
    final i = w.layerIndex(id);
    if (i < 0) throw OperationRejected('layer $id does not exist', code: RejectionCode.layerNotFound, details: {'id': id});
    final l = w.layers.removeAt(i);
    if (index < 0 || index > w.layers.length) {
      w.layers.insert(i, l);
      throw OperationRejected('layer index out of range', code: RejectionCode.invalidOperation);
    }
    w.layers.insert(index, l);
    return MoveLayer(id, i);
  }
}

enum ZOrder { toFront, toBack, forward, backward }

/// Builders that turn an intent into primitive operations, computed against the scene the user is looking at.
/// The result is a [Batch] of primitives, so its inverse is exact by construction.
class Edits {
  const Edits._();

  static Operation add(String layerId, Element e, {int? index}) => AddElement(e, layerId, index);

  /// Removes the elements and everything inside any group among them. A removed element also leaves the member list of
  /// any frame that is kept, in the same batch (ADR-0014); removing a frame keeps its members where they are.
  static Operation remove(Scene s, Iterable<String> ids) {
    final top = _topmost(s, ids);
    final ops = <Operation>[];
    final gone = <String>{};
    for (final id in top) {
      final sub = s.subtreeOf(id).reversed; // children before parents
      for (final x in sub) {
        ops.add(RemoveElement(x));
        gone.add(x);
      }
    }
    for (final e in s.elements.values) {
      if (e is FrameElement && !gone.contains(e.id) && e.memberIds.any(gone.contains)) {
        ops.add(ReplaceElement(e.copyWith(memberIds: [for (final m in e.memberIds) if (!gone.contains(m)) m]), opLabel: 'Delete'));
      }
    }
    return Batch(ops.length == 1 ? 'Delete' : 'Delete ${top.length} elements', ops);
  }

  /// Moves elements by a vector in document space. Elements inside a group are moved in that group's frame.
  static Operation translate(Scene s, Iterable<String> ids, double dx, double dy) {
    final ops = <Operation>[];
    for (final id in _topmost(s, ids)) {
      final e = s.elements[id];
      if (e == null) throw OperationRejected('element $id does not exist', code: RejectionCode.notFound, details: {'id': id});
      final p = s.placementOf(id);
      var lx = dx, ly = dy;
      if (p != null && !p.isLayer) {
        final inv = s.documentAffine(p.containerId).invert();
        if (inv == null) throw OperationRejected('parent frame of $id is singular', code: RejectionCode.invalidOperation);
        lx = inv.a * dx + inv.c * dy;
        ly = inv.b * dx + inv.d * dy;
      }
      ops.add(ReplaceElement(e.withFrame(e.frame.translated(lx, ly)), opLabel: 'Move'));
    }
    return Batch('Move', ops);
  }

  static Operation zOrder(Scene s, String id, ZOrder how) {
    final p = s.placementOf(id);
    if (p == null) throw OperationRejected('element $id does not exist', code: RejectionCode.notFound, details: {'id': id});
    final n = (s.layerById(p.containerId)?.elementIds ?? (s.elements[p.containerId] as GroupElement).childIds).length;
    final target = switch (how) {
      ZOrder.toFront => n - 1,
      ZOrder.toBack => 0,
      ZOrder.forward => (p.index + 1).clamp(0, n - 1),
      ZOrder.backward => (p.index - 1).clamp(0, n - 1),
    };
    return MoveElement(id, p.containerId, target);
  }

  static Operation moveToLayer(Scene s, Iterable<String> ids, String layerId) {
    if (s.layerById(layerId) == null) throw OperationRejected('layer $layerId does not exist', code: RejectionCode.layerNotFound, details: {'id': layerId});
    final ops = <Operation>[];
    for (final id in _topmost(s, ids)) {
      final p = s.placementOf(id);
      if (p == null) throw OperationRejected('element $id does not exist', code: RejectionCode.notFound, details: {'id': id});
      if (!p.isLayer) throw OperationRejected('$id is inside a group; ungroup it first', code: RejectionCode.insideGroup, details: {'id': id});
      ops.add(MoveElement(id, layerId));
    }
    return Batch('Move to layer', ops);
  }

  /// Groups top-level elements of one layer. The group sits above its topmost member; members keep their order,
  /// and because the new group's frame is the identity nothing moves on screen.
  static Operation group(Scene s, String groupId, Iterable<String> ids) {
    // Connectors stay top-level (ADR-0015); attached ones keep following the grouped elements.
    final list = [for (final id in _topmost(s, ids)) if (s.elements[id] is! ConnectorElement) id];
    if (list.length < 2) throw OperationRejected('grouping needs at least two elements', code: RejectionCode.groupNeedsTwo);
    String? layer;
    final placed = <(int, String)>[];
    for (final id in list) {
      final p = s.placementOf(id);
      if (p == null) throw OperationRejected('element $id does not exist', code: RejectionCode.notFound, details: {'id': id});
      if (!p.isLayer) throw OperationRejected('$id is inside a group', code: RejectionCode.insideGroup, details: {'id': id});
      if (layer != null && layer != p.containerId) throw OperationRejected('elements are on different layers', code: RejectionCode.differentLayers);
      layer = p.containerId;
      placed.add((p.index, id));
    }
    placed.sort((a, b) => a.$1.compareTo(b.$1));
    final ops = <Operation>[AddElement(GroupElement(id: groupId, childIds: const []), layer!, placed.last.$1 + 1)];
    for (final m in placed) {
      ops.add(MoveElement(m.$2, groupId));
    }
    return Batch('Group', ops);
  }

  /// Dissolves a group. Children take the group's place in z-order with their frames composed with the group's.
  static Operation ungroup(Scene s, String groupId) {
    final g = s.elements[groupId];
    final p = s.placementOf(groupId);
    if (g is! GroupElement || p == null) throw OperationRejected('$groupId is not a group', code: RejectionCode.notAGroup, details: {'id': groupId});
    final ops = <Operation>[];
    var at = p.index + 1;
    for (final id in g.childIds) {
      final c = s.elements[id]!;
      ops.add(ReplaceElement(c.withFrame(c.frame.composedWith(g.frame)), opLabel: 'Ungroup'));
      ops.add(MoveElement(id, p.containerId, at++));
    }
    ops.add(RemoveElement(groupId));
    return Batch('Ungroup', ops);
  }

  /// Deletes a layer together with its elements.
  static Operation deleteLayer(Scene s, String layerId) {
    final l = s.layerById(layerId);
    if (l == null) throw OperationRejected('layer $layerId does not exist', code: RejectionCode.layerNotFound, details: {'id': layerId});
    return Batch('Delete layer', [
      if (l.elementIds.isNotEmpty) remove(s, l.elementIds),
      RemoveLayer(layerId),
    ]);
  }

  /// Ids with those that have a selected ancestor removed, in the order given.
  static List<String> _topmost(Scene s, Iterable<String> ids) {
    final set = ids.toSet();
    final out = <String>[];
    for (final id in ids) {
      var cur = s.placementOf(id);
      var covered = false;
      while (cur != null && !cur.isLayer) {
        if (set.contains(cur.containerId)) {
          covered = true;
          break;
        }
        cur = s.placementOf(cur.containerId);
      }
      if (!covered && !out.contains(id)) out.add(id);
    }
    return out;
  }
}

class _Step {
  _Step(this.label, this.undo, this.redo) : bytes = undo.approxBytes + redo.approxBytes;
  final String label;
  final Operation undo, redo;
  final int bytes;
}

/// Holds the current scene and its undo/redo history. Every change goes through [apply].
///
/// A drag or a stroke is one undo step: open a [begin] transaction, apply the intermediate operations (or none), and
/// [end]; [rollback] abandons it and restores the starting scene without leaving a history entry.
/// History is bounded by entry count and by the approximate bytes the operations retain.
class SketchEditor {
  SketchEditor(this._scene, {this.maxSteps = 500, this.maxBytes = 128 * 1024 * 1024});

  final int maxSteps, maxBytes;
  Scene _scene;
  final List<_Step> _undo = [], _redo = [];
  int _bytes = 0;
  int _depth = 0;
  final List<Operation> _txUndo = [], _txRedo = [];
  String _txLabel = '';
  Scene? _txStart;

  Scene get scene => _scene;
  bool get inTransaction => _depth > 0;
  bool get canUndo => _undo.isNotEmpty && _depth == 0;
  bool get canRedo => _redo.isNotEmpty && _depth == 0;
  String? get undoLabel => _undo.isEmpty ? null : _undo.last.label;
  String? get redoLabel => _redo.isEmpty ? null : _redo.last.label;
  int get undoDepth => _undo.length;
  int get historyBytes => _bytes;

  /// Applies [op]. Throws [OperationRejected] (scene unchanged, an open transaction stays open).
  void apply(Operation op) {
    final r = op.apply(_scene);
    _scene = r.scene;
    if (_depth > 0) {
      _txUndo.add(r.inverse);
      _txRedo.add(op);
    } else {
      _push(_Step(op.label, r.inverse, op));
    }
  }

  void _push(_Step s) {
    _undo.add(s);
    _bytes += s.bytes;
    for (final r in _redo) {
      _bytes -= r.bytes;
    }
    _redo.clear();
    while (_undo.length > 1 && (_undo.length > maxSteps || _bytes > maxBytes)) {
      _bytes -= _undo.removeAt(0).bytes;
    }
  }

  void begin(String label) {
    if (_depth == 0) {
      _txUndo.clear();
      _txRedo.clear();
      _txLabel = label;
      _txStart = _scene;
    }
    _depth++;
  }

  void end() {
    if (_depth == 0) throw StateError('no transaction is open');
    _depth--;
    if (_depth == 0 && _txRedo.isNotEmpty) {
      _push(_Step(_txLabel, Batch(_txLabel, _txUndo.reversed.toList()), Batch(_txLabel, List.of(_txRedo))));
    }
    if (_depth == 0) _txStart = null;
  }

  /// Abandons the open transaction: the scene returns to its state at [begin], and no history entry is made.
  void rollback() {
    if (_depth == 0) return;
    _scene = _txStart ?? _scene;
    _depth = 0;
    _txUndo.clear();
    _txRedo.clear();
    _txStart = null;
  }

  /// Runs [body] as one undo step; on error everything it applied is rolled back and the error rethrown.
  T transaction<T>(String label, T Function() body) {
    final nested = _depth > 0;
    final before = _scene;
    final u = _txUndo.length, r = _txRedo.length;
    begin(label);
    try {
      final v = body();
      end();
      return v;
    } catch (_) {
      _scene = before;
      if (nested) {
        _txUndo.length = u;
        _txRedo.length = r;
        _depth--;
      } else {
        _depth = 0;
        _txUndo.clear();
        _txRedo.clear();
        _txStart = null;
      }
      rethrow;
    }
  }

  bool undo() {
    if (!canUndo) return false;
    final s = _undo.removeLast();
    _scene = s.undo.apply(_scene).scene;
    _redo.add(s);
    return true;
  }

  bool redo() {
    if (!canRedo) return false;
    final s = _redo.removeLast();
    _scene = s.redo.apply(_scene).scene;
    _undo.add(s);
    return true;
  }

  /// Replaces the scene (after loading) and clears history.
  void reset(Scene scene) {
    _scene = scene;
    _undo.clear();
    _redo.clear();
    _bytes = 0;
    _depth = 0;
    _txUndo.clear();
    _txRedo.clear();
    _txStart = null;
  }
}

/// Convenience used by tests and editors: the document-space position of a local point of an element.
(double, double) toDocument(Scene s, String id, double lx, double ly) => s.documentAffine(id).apply(lx, ly);

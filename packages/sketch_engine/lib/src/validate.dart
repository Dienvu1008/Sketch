import 'connectors.dart';
import 'model.dart';

enum Severity { error, warning }

class Diagnostic {
  const Diagnostic(this.severity, this.path, this.code, this.message, [this.details = const {}]);

  /// Structured values a user interface can use with [code] (the [message] is an English diagnostic).
  final Map<String, Object?> details;
  final Severity severity;

  /// Where the problem is, e.g. `elements[s12].ink.pressure[40]`.
  final String path;
  final String code;
  final String message;

  bool get isError => severity == Severity.error;

  @override
  String toString() => '${severity.name} $code at $path: $message';
}

/// Hard limits that keep malformed or hostile content from exhausting memory or breaking arithmetic.
class SceneLimits {
  const SceneLimits({
    this.maxCoordinate = 1e9,
    this.maxElements = 1000000,
    this.maxSamplesPerStroke = 2000000,
    this.maxTextLength = 200000,
    this.maxIdLength = 128,
    this.maxPoints = 100000,
    this.maxLayers = 1000,
    this.maxGroupDepth = 64,
  });

  /// Largest absolute coordinate, size or offset. Renderers must keep working at this distance (local frames).
  final double maxCoordinate;
  final int maxElements, maxSamplesPerStroke, maxTextLength, maxIdLength, maxPoints, maxLayers, maxGroupDepth;
}

final _idPattern = RegExp(r'^[A-Za-z0-9][A-Za-z0-9_.:\-]*$');

/// Checks a scene's structure and values. Errors make a scene invalid; warnings flag odd but loadable data.
List<Diagnostic> validateScene(Scene scene, {SceneLimits limits = const SceneLimits()}) {
  final out = <Diagnostic>[];
  void err(String path, String code, String msg) => out.add(Diagnostic(Severity.error, path, code, msg));
  void warn(String path, String code, String msg) => out.add(Diagnostic(Severity.warning, path, code, msg));

  bool goodId(String id) => id.isNotEmpty && id.length <= limits.maxIdLength && _idPattern.hasMatch(id);
  bool fin(double v) => v.isFinite && v.abs() <= limits.maxCoordinate;

  if (scene.layers.isEmpty) err('layers', 'no-layer', 'a scene needs at least one layer');
  if (scene.layers.length > limits.maxLayers) err('layers', 'too-many-layers', '${scene.layers.length} layers exceed ${limits.maxLayers}');
  if (scene.elements.length > limits.maxElements) err('elements', 'too-many-elements', '${scene.elements.length} elements exceed ${limits.maxElements}');

  final seen = <String>{};
  for (final l in scene.layers) {
    final p = 'layers[${l.id}]';
    if (!goodId(l.id)) err(p, 'bad-id', 'invalid layer id');
    if (!seen.add(l.id)) err(p, 'duplicate-id', 'id used twice');
    if (!(l.opacity >= 0 && l.opacity <= 1)) err('$p.opacity', 'bad-opacity', 'opacity ${l.opacity} is outside 0..1');
    if (l.name.length > 500) err('$p.name', 'too-long', 'layer name too long');
  }

  // Each element must be referenced by exactly one container.
  final refCount = <String, int>{};
  void ref(String container, String child) {
    refCount[child] = (refCount[child] ?? 0) + 1;
    if (!scene.elements.containsKey(child)) err('$container.elementIds', 'dangling-reference', 'refers to missing element $child');
  }

  for (final l in scene.layers) {
    for (final id in l.elementIds) {
      ref('layers[${l.id}]', id);
    }
  }
  for (final e in scene.elements.values) {
    if (e is GroupElement) {
      for (final id in e.childIds) {
        ref('elements[${e.id}]', id);
      }
    }
  }

  for (final entry in scene.elements.entries) {
    final id = entry.key, e = entry.value;
    final p = 'elements[$id]';
    if (e.id != id) err(p, 'id-mismatch', 'map key and element id differ');
    if (!goodId(id)) err(p, 'bad-id', 'invalid element id');
    if (!seen.add(id)) err(p, 'duplicate-id', 'id also used by a layer');
    final rc = refCount[id] ?? 0;
    if (rc == 0) err(p, 'unreachable', 'element is in no layer or group, so it can never be shown or selected');
    if (rc > 1) err(p, 'multiple-parents', 'element is referenced by $rc containers');
    if (!fin(e.frame.x) || !fin(e.frame.y)) err('$p.frame', 'bad-coordinate', 'frame position ${e.frame.x}, ${e.frame.y} is not finite or exceeds ${limits.maxCoordinate}');
    if (!e.frame.rotation.isFinite) err('$p.frame.rotation', 'bad-number', 'rotation is not finite');
    for (final r in e.refs) {
      if (r.type.isEmpty || r.id.isEmpty) err('$p.refs', 'bad-reference', 'resource reference needs a type and an id');
    }
    switch (e) {
      case InkStrokeElement():
        final n = e.ink.length;
        if (n == 0) err('$p.ink', 'empty-stroke', 'a stroke needs at least one sample');
        if (n > limits.maxSamplesPerStroke) err('$p.ink', 'too-many-samples', '$n samples exceed ${limits.maxSamplesPerStroke}');
        if (!(e.opacity >= 0 && e.opacity <= 1)) err('$p.opacity', 'bad-opacity', 'opacity is outside 0..1');
        if (!(e.brush.width > 0) || !fin(e.brush.width)) err('$p.brush.width', 'bad-size', 'brush width must be positive and finite');
        if (!fin(e.scaleX) || !fin(e.scaleY) || e.scaleX == 0 || e.scaleY == 0) err('$p.scale', 'bad-scale', 'scale must be finite and non-zero');
        for (var i = 0; i < n; i++) {
          if (e.ink.x[i].abs() > limits.maxCoordinate || e.ink.y[i].abs() > limits.maxCoordinate) {
            err('$p.ink[$i]', 'bad-coordinate', 'sample coordinate exceeds ${limits.maxCoordinate}');
            break;
          }
        }
        final pr = e.ink.pressure;
        if (pr != null) {
          for (var i = 0; i < n; i++) {
            final v = pr[i];
            if (!v.isNaN && (v < 0 || v > 1)) {
              err('$p.ink.pressure[$i]', 'bad-pressure', 'pressure $v is outside 0..1');
              break;
            }
          }
        }
        for (var i = 1; i < n; i++) {
          if (e.ink.t[i] < e.ink.t[i - 1]) {
            warn('$p.ink.t[$i]', 'timestamp-order', 'timestamps are not non-decreasing');
            break;
          }
        }
      case ShapeElement():
        if (e.usesPoints) {
          if (e.points.length.isOdd) err('$p.points', 'bad-points', 'odd number of coordinates');
          if (e.points.length ~/ 2 > limits.maxPoints) err('$p.points', 'too-many-points', 'too many points');
          final min = switch (e.kind) { ShapeKind.line || ShapeKind.arrow => 2, ShapeKind.polygon => 3, _ => 2 };
          if (e.points.length ~/ 2 < min) err('$p.points', 'too-few-points', '${e.kind.name} needs at least $min points');
          if (e.points.any((v) => !fin(v))) err('$p.points', 'bad-coordinate', 'a point is not finite or too large');
        } else {
          if (!(e.width > 0 && e.height > 0) || !fin(e.width) || !fin(e.height)) err(p, 'bad-size', 'width and height must be positive and finite');
        }
        if (!(e.opacity >= 0 && e.opacity <= 1)) err('$p.opacity', 'bad-opacity', 'opacity is outside 0..1');
        if (!(e.strokeWidth >= 0) || !fin(e.strokeWidth)) err('$p.strokeWidth', 'bad-size', 'stroke width must be finite and not negative');
        if (e.cornerRadius < 0 || !e.cornerRadius.isFinite) err('$p.cornerRadius', 'bad-size', 'corner radius must be finite and not negative');
        if (e.fill == null && e.stroke == null) warn(p, 'invisible', 'shape has neither fill nor stroke');
      case TextElement():
        if (e.text.length > limits.maxTextLength) err('$p.text', 'too-long', 'text is too long');
        if (!(e.width > 0 && e.height > 0 && e.fontSize > 0) || !fin(e.width) || !fin(e.height) || !fin(e.fontSize)) err(p, 'bad-size', 'size and font size must be positive and finite');
        _checkTypography(e.fontWeight, e.lineHeight, e.padding, e.width, e.height, p, err);
      case StickyNoteElement():
        if (e.text.length > limits.maxTextLength) err('$p.text', 'too-long', 'text is too long');
        if (!(e.width > 0 && e.height > 0) || !fin(e.width) || !fin(e.height)) err(p, 'bad-size', 'size must be positive and finite');
        if (e.tags.length > 100) err('$p.tags', 'too-many', 'too many tags');
        if (!(e.fontSize > 0) || !fin(e.fontSize)) err('$p.fontSize', 'bad-size', 'font size must be positive and finite');
        _checkTypography(e.fontWeight, e.lineHeight, e.padding, e.width, e.height, p, err);
      case ImageElement():
        if (e.asset.id.isEmpty) err('$p.asset', 'bad-asset', 'asset id is empty');
        if (e.asset.pixelWidth <= 0 || e.asset.pixelHeight <= 0) err('$p.asset', 'bad-asset', 'asset pixel size must be positive');
        if (!(e.width > 0 && e.height > 0) || !fin(e.width) || !fin(e.height)) err(p, 'bad-size', 'size must be positive and finite');
        if (!(e.opacity >= 0 && e.opacity <= 1)) err('$p.opacity', 'bad-opacity', 'opacity is outside 0..1');
        final c = e.crop;
        if (c != null && !(c.left >= 0 && c.top >= 0 && c.right <= 1 && c.bottom <= 1 && c.width > 0 && c.height > 0)) {
          err('$p.crop', 'bad-crop', 'crop must lie inside 0..1 and have area');
        }
      case FrameElement():
        if (!(e.width > 0 && e.height > 0) || !fin(e.width) || !fin(e.height)) err(p, 'bad-size', 'size must be positive and finite');
        if (e.title.length > 1000) err('$p.title', 'too-long', 'title is too long');
        // Membership problems are warnings, not errors: a document with a bad member list still opens, and the editor
        // ignores the invalid entries (ADR-0014). Operations never create them.
        final seen = <String>{};
        for (final m in e.memberIds) {
          if (!seen.add(m)) warn('$p.members', 'duplicate-member', '$m is listed twice');
          final me = scene.elements[m];
          if (me == null) {
            warn('$p.members', 'dangling-member', 'member $m does not exist');
          } else if (me is FrameElement) {
            warn('$p.members', 'frame-member', 'frame $m cannot be a member of a frame');
          } else if (!(scene.placementOf(m)?.isLayer ?? false)) {
            warn('$p.members', 'nested-member', 'member $m is inside a group');
          }
        }
      case GroupElement():
        if (e.childIds.isEmpty) warn(p, 'empty-group', 'group has no children');
      case ConnectorElement():
        if (!(scene.placementOf(id)?.isLayer ?? true)) err(p, 'nested-connector', 'a connector must be a top-level element of a layer');
        for (final (name, end) in [('start', e.start), ('end', e.end)]) {
          switch (end) {
            case FreeEnd():
              if (!fin(end.x) || !fin(end.y)) err('$p.$name', 'bad-coordinate', 'the point is not finite or too large');
            case AttachedEnd():
              if (!goodId(end.elementId)) err('$p.$name', 'bad-reference', 'invalid element id');
              if (!(end.u >= 0 && end.u <= 1 && end.v >= 0 && end.v <= 1)) err('$p.$name.anchor', 'bad-anchor', 'an anchor lies in 0..1 on both axes');
              if (!fin(end.atX) || !fin(end.atY)) err('$p.$name.at', 'bad-coordinate', 'the last known position is not finite or too large');
          }
        }
        if (e.waypoints.length.isOdd) err('$p.waypoints', 'bad-points', 'odd number of coordinates');
        if (e.waypoints.length ~/ 2 > limits.maxPoints) err('$p.waypoints', 'too-many-points', 'too many waypoints');
        if (e.waypoints.any((v) => !fin(v))) err('$p.waypoints', 'bad-coordinate', 'a waypoint is not finite or too large');
        if (!(e.opacity >= 0 && e.opacity <= 1)) err('$p.opacity', 'bad-opacity', 'opacity is outside 0..1');
        if (!(e.strokeWidth > 0) || !fin(e.strokeWidth)) err('$p.strokeWidth', 'bad-size', 'stroke width must be positive and finite');
        final label = e.label;
        if (label != null) {
          if (label.text.length > limits.maxTextLength) err('$p.label.text', 'too-long', 'label text is too long');
          if (!(label.t >= 0 && label.t <= 1)) err('$p.label.t', 'bad-number', 'the label position lies in 0..1');
          if (!(label.fontSize > 0) || !fin(label.fontSize)) err('$p.label.fontSize', 'bad-size', 'font size must be positive and finite');
        }
    }
  }
  // Attachments to missing or ineligible elements and unknown presentation values: warnings (ADR-0015).
  out.addAll(Connectors.diagnostics(scene));

  // An element listed by two frames.
  final owner = <String, String>{};
  for (final f in scene.elements.values.whereType<FrameElement>()) {
    for (final m in f.memberIds) {
      final o = owner[m];
      if (o != null && o != f.id) warn('elements[${f.id}].members', 'member-of-two-frames', '$m is also a member of $o');
      owner[m] ??= f.id;
    }
  }
  // Group cycles and depth.
  for (final e in scene.elements.values.whereType<GroupElement>()) {
    var depth = 0;
    final path = <String>{e.id};
    var cur = scene.placementOf(e.id);
    while (cur != null && !cur.isLayer) {
      if (!path.add(cur.containerId)) {
        err('elements[${e.id}]', 'group-cycle', 'group is its own ancestor');
        break;
      }
      depth++;
      cur = scene.placementOf(cur.containerId);
      if (depth > limits.maxGroupDepth) {
        err('elements[${e.id}]', 'group-too-deep', 'groups nest deeper than ${limits.maxGroupDepth}');
        break;
      }
    }
  }
  return out;
}

/// Convenience: true when [validateScene] finds no errors.
bool isValidScene(Scene scene, {SceneLimits limits = const SceneLimits()}) => !validateScene(scene, limits: limits).any((d) => d.isError);

void _checkTypography(int weight, double lineHeight, double padding, double width, double height, String p, void Function(String, String, String) err) {
  if (weight < 100 || weight > 900) err('$p.weight', 'bad-weight', 'font weight must be between 100 and 900');
  if (!(lineHeight > 0 && lineHeight <= 10)) err('$p.lineHeight', 'bad-size', 'line height must be in (0, 10]');
  if (!(padding >= 0) || !padding.isFinite || padding * 2 >= width || padding * 2 >= height) err('$p.padding', 'bad-size', 'padding must be finite, not negative and smaller than half the box');
}

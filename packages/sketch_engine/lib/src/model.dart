import 'dart:collection';
import 'dart:math' as math;

import 'geometry.dart';
import 'brush.dart';
import 'render.dart' show connectorLabelRun;
import 'routing.dart';
import 'samples.dart';

/// Reference to a binary asset (ADR-0013). An element carries only this. The bytes live in the document's asset store
/// (embedded as SKCH asset blocks) or in a host store, never in the scene JSON.
class AssetRef {
  const AssetRef(this.id, this.mimeType, this.pixelWidth, this.pixelHeight, {this.sha256, this.byteLength = 0});

  /// Stable identity. For imported images it is `sha256:<64 lowercase hex>` of the original bytes. Never a path.
  final String id;
  final String mimeType;
  final int pixelWidth, pixelHeight;

  /// Lowercase hex SHA-256 of the original bytes; for imported images equal to the hex in [id].
  final String? sha256;

  /// Size of the original bytes; 0 when unknown (references written before S4-3).
  final int byteLength;

  @override
  bool operator ==(Object other) =>
      other is AssetRef &&
      other.id == id &&
      other.mimeType == mimeType &&
      other.pixelWidth == pixelWidth &&
      other.pixelHeight == pixelHeight &&
      other.sha256 == sha256 &&
      other.byteLength == byteLength;

  @override
  int get hashCode => Object.hash(id, mimeType, pixelWidth, pixelHeight, sha256, byteLength);
}

/// Opaque reference to something in the host application (a task, a document...). The host resolves and authorizes it.
class ResourceRef {
  const ResourceRef(this.type, this.id);
  final String type, id;

  @override
  bool operator ==(Object other) => other is ResourceRef && other.type == type && other.id == id;

  @override
  int get hashCode => Object.hash(type, id);
}

enum TextAlignment { start, center, end }

enum ShapeKind { rectangle, roundedRectangle, ellipse, triangle, polygon, line, arrow, freeform }

/// Base of everything placed in a scene. Immutable. Geometry is expressed in the element's local frame
/// ([frame] places it in its parent). [extra] holds unknown JSON members so newer data survives a round trip.
sealed class Element {
  const Element({required this.id, this.frame = Frame.origin, this.locked = false, this.name, this.refs = const [], this.extra = const {}});

  final String id;
  final Frame frame;
  final bool locked;
  final String? name;
  final List<ResourceRef> refs;
  final Map<String, Object?> extra;

  String get type;

  /// Bounds in the local frame, or null when it depends on children (groups).
  Rect? get localBounds;

  Element withFrame(Frame f);
  Element withLocked(bool v);
  Element withName(String? n);
  Element withRefs(List<ResourceRef> r);

  /// Rough heap size, used for history budgeting.
  int get approxBytes => 200;

  /// Bounds in the parent's space.
  Rect? get parentBounds {
    final b = localBounds;
    return b == null ? null : frame.toAffine().applyToRect(b);
  }
}

class InkStrokeElement extends Element {
  InkStrokeElement({
    required super.id,
    required this.ink,
    this.brush = const BrushConfig(),
    this.color = 0xFF000000,
    this.opacity = 1,
    this.scaleX = 1,
    this.scaleY = 1,
    this.inputKind = InputKind.unknown,
    super.frame,
    super.locked,
    super.name,
    super.refs,
    super.extra,
  });

  /// Raw samples in local coordinates. Moving or rotating the stroke changes [frame] only.
  final InkData ink;
  final BrushConfig brush;
  final int color;
  final double opacity;

  /// Resize factors applied to the sample positions at render time (the brush width is not scaled).
  final double scaleX, scaleY;
  final InputKind inputKind;

  @override
  String get type => 'ink';

  late final Rect? _bounds = _computeBounds();

  Rect? _computeBounds() {
    if (ink.length == 0) return null;
    final (l, t, r, b) = ink.extent;
    final x0 = l * scaleX, x1 = r * scaleX, y0 = t * scaleY, y1 = b * scaleY;
    final h = brush.width / 2;
    return Rect((x0 < x1 ? x0 : x1) - h, (y0 < y1 ? y0 : y1) - h, (x0 < x1 ? x1 : x0) + h, (y0 < y1 ? y1 : y0) + h);
  }

  @override
  Rect? get localBounds => _bounds;

  @override
  int get approxBytes => 300 + ink.approxBytes;

  InkStrokeElement copyWith({
    InkData? ink,
    BrushConfig? brush,
    int? color,
    double? opacity,
    double? scaleX,
    double? scaleY,
    Frame? frame,
    bool? locked,
    String? name,
    List<ResourceRef>? refs,
    Map<String, Object?>? extra,
  }) =>
      InkStrokeElement(
        id: id,
        ink: ink ?? this.ink,
        brush: brush ?? this.brush,
        color: color ?? this.color,
        opacity: opacity ?? this.opacity,
        scaleX: scaleX ?? this.scaleX,
        scaleY: scaleY ?? this.scaleY,
        inputKind: inputKind,
        frame: frame ?? this.frame,
        locked: locked ?? this.locked,
        name: name ?? this.name,
        refs: refs ?? this.refs,
        extra: extra ?? this.extra,
      );

  @override
  InkStrokeElement withFrame(Frame f) => copyWith(frame: f);
  @override
  InkStrokeElement withLocked(bool v) => copyWith(locked: v);
  @override
  InkStrokeElement withName(String? n) => InkStrokeElement(id: id, ink: ink, brush: brush, color: color, opacity: opacity, scaleX: scaleX, scaleY: scaleY, inputKind: inputKind, frame: frame, locked: locked, name: n, refs: refs, extra: extra);
  @override
  InkStrokeElement withRefs(List<ResourceRef> r) => copyWith(refs: r);
}

class ShapeElement extends Element {
  const ShapeElement({
    required super.id,
    required this.kind,
    this.width = 100,
    this.height = 100,
    this.cornerRadius = 12,
    this.points = const [],
    this.fill,
    this.stroke = 0xFF000000,
    this.strokeWidth = 2,
    this.opacity = 1,
    super.frame,
    super.locked,
    super.name,
    super.refs,
    super.extra,
  });

  final ShapeKind kind;

  /// Box size for rectangle, rounded rectangle, ellipse, triangle.
  final double width, height;
  final double cornerRadius;

  /// Flat local x,y pairs for polygon, line, arrow, freeform.
  final List<double> points;
  final int? fill;
  final int? stroke;
  final double strokeWidth;
  final double opacity;

  @override
  String get type => 'shape';

  bool get usesPoints => kind == ShapeKind.polygon || kind == ShapeKind.line || kind == ShapeKind.arrow || kind == ShapeKind.freeform;

  @override
  Rect? get localBounds {
    final double h = (stroke == null ? 0.0 : strokeWidth / 2) + (kind == ShapeKind.arrow ? strokeWidth * 3 : 0.0);
    if (!usesPoints) return Rect(0, 0, width, height).inflate(h);
    if (points.length < 2) return null;
    var l = points[0], t = points[1], r = l, b = t;
    for (var i = 2; i + 1 < points.length; i += 2) {
      if (points[i] < l) l = points[i];
      if (points[i] > r) r = points[i];
      if (points[i + 1] < t) t = points[i + 1];
      if (points[i + 1] > b) b = points[i + 1];
    }
    return Rect(l, t, r, b).inflate(h);
  }

  @override
  int get approxBytes => 200 + points.length * 8;

  ShapeElement copyWith({
    double? width,
    double? height,
    double? cornerRadius,
    List<double>? points,
    int? Function()? fill,
    int? Function()? stroke,
    double? strokeWidth,
    double? opacity,
    Frame? frame,
    bool? locked,
    String? Function()? name,
    List<ResourceRef>? refs,
  }) =>
      ShapeElement(
        id: id,
        kind: kind,
        width: width ?? this.width,
        height: height ?? this.height,
        cornerRadius: cornerRadius ?? this.cornerRadius,
        points: points ?? this.points,
        fill: fill == null ? this.fill : fill(),
        stroke: stroke == null ? this.stroke : stroke(),
        strokeWidth: strokeWidth ?? this.strokeWidth,
        opacity: opacity ?? this.opacity,
        frame: frame ?? this.frame,
        locked: locked ?? this.locked,
        name: name == null ? this.name : name(),
        refs: refs ?? this.refs,
        extra: extra,
      );

  @override
  ShapeElement withFrame(Frame f) => copyWith(frame: f);
  @override
  ShapeElement withLocked(bool v) => copyWith(locked: v);
  @override
  ShapeElement withName(String? n) => copyWith(name: () => n);
  @override
  ShapeElement withRefs(List<ResourceRef> r) => copyWith(refs: r);
}

/// A text box. Content and style are persisted; layout (line breaks) is never stored and is recomputed by a
/// [TextLayouter] in the renderer (ADR-0012). [width] and [height] are the element's bounds; text that does not fit is
/// clipped, never deleted.
class TextElement extends Element {
  const TextElement({
    required super.id,
    required this.text,
    this.fontFamily = 'default',
    this.fontSize = 20,
    this.fontWeight = 400,
    this.italic = false,
    this.color = 0xFF000000,
    this.align = TextAlignment.start,
    this.lineHeight = 1.25,
    this.padding = 0,
    this.width = 200,
    this.height = 40,
    this.autoHeight = false,
    this.background,
    this.opacity = 1,
    super.frame,
    super.locked,
    super.name,
    super.refs,
    super.extra,
  });

  final String text;

  /// A family name the renderer maps to a font. `default` is the editor's controlled default (ADR-0017).
  final String fontFamily;
  final double fontSize;

  /// CSS-style weight, 100 to 900. The renderer shows the nearest available face.
  final int fontWeight;
  final bool italic;
  final int color;
  final TextAlignment align;

  /// Line box height as a multiple of [fontSize].
  final double lineHeight;

  /// Inset of the text area inside the box, on every side.
  final double padding;
  final double width, height;

  /// When true the editor keeps [height] equal to the laid-out text height (plus padding) after edits and width
  /// changes. The stored height is still authoritative for bounds; nothing is laid out at load.
  final bool autoHeight;
  final int? background;
  final double opacity;

  bool get bold => fontWeight >= 600;

  @override
  String get type => 'text';

  @override
  Rect? get localBounds => Rect(0, 0, width, height);

  @override
  int get approxBytes => 200 + text.length * 2;

  TextElement copyWith({
    String? id,
    String? text,
    String? fontFamily,
    double? fontSize,
    int? fontWeight,
    bool? italic,
    int? color,
    TextAlignment? align,
    double? lineHeight,
    double? padding,
    double? width,
    double? height,
    bool? autoHeight,
    int? Function()? background,
    double? opacity,
    Frame? frame,
    bool? locked,
    String? Function()? name,
    List<ResourceRef>? refs,
    Map<String, Object?>? extra,
  }) =>
      TextElement(
        id: id ?? this.id,
        text: text ?? this.text,
        fontFamily: fontFamily ?? this.fontFamily,
        fontSize: fontSize ?? this.fontSize,
        fontWeight: fontWeight ?? this.fontWeight,
        italic: italic ?? this.italic,
        color: color ?? this.color,
        align: align ?? this.align,
        lineHeight: lineHeight ?? this.lineHeight,
        padding: padding ?? this.padding,
        width: width ?? this.width,
        height: height ?? this.height,
        autoHeight: autoHeight ?? this.autoHeight,
        background: background == null ? this.background : background(),
        opacity: opacity ?? this.opacity,
        frame: frame ?? this.frame,
        locked: locked ?? this.locked,
        name: name == null ? this.name : name(),
        refs: refs ?? this.refs,
        extra: extra ?? this.extra,
      );

  @override
  TextElement withFrame(Frame f) => copyWith(frame: f);
  @override
  TextElement withLocked(bool v) => copyWith(locked: v);
  @override
  TextElement withName(String? n) => copyWith(name: () => n);
  @override
  TextElement withRefs(List<ResourceRef> r) => copyWith(refs: r);
}

/// A sticky note: a colored square with an optional bold title and body text, inset by [padding]. Fixed size; text that
/// does not fit is clipped (and flagged by the editor), never deleted.
class StickyNoteElement extends Element {
  const StickyNoteElement({
    required super.id,
    required this.text,
    this.title,
    this.color = 0xFFFFE08A,
    this.textColor = 0xFF222222,
    this.width = 180,
    this.height = 180,
    this.fontFamily = 'default',
    this.fontSize = 16,
    this.fontWeight = 400,
    this.align = TextAlignment.start,
    this.lineHeight = 1.3,
    this.padding = 12,
    this.tags = const [],
    super.frame,
    super.locked,
    super.name,
    super.refs,
    super.extra,
  });

  final String text;
  final String? title;
  final int color, textColor;
  final double width, height;
  final String fontFamily;
  final double fontSize;
  final int fontWeight;
  final TextAlignment align;
  final double lineHeight;

  /// Inset of the text area inside the note, on every side.
  final double padding;
  final List<String> tags;

  @override
  String get type => 'sticky';

  @override
  Rect? get localBounds => Rect(0, 0, width, height);

  @override
  int get approxBytes => 250 + text.length * 2;

  StickyNoteElement copyWith({
    String? id,
    String? text,
    String? Function()? title,
    int? color,
    int? textColor,
    double? width,
    double? height,
    String? fontFamily,
    double? fontSize,
    int? fontWeight,
    TextAlignment? align,
    double? lineHeight,
    double? padding,
    List<String>? tags,
    Frame? frame,
    bool? locked,
    String? Function()? name,
    List<ResourceRef>? refs,
    Map<String, Object?>? extra,
  }) =>
      StickyNoteElement(
        id: id ?? this.id,
        text: text ?? this.text,
        title: title == null ? this.title : title(),
        color: color ?? this.color,
        textColor: textColor ?? this.textColor,
        width: width ?? this.width,
        height: height ?? this.height,
        fontFamily: fontFamily ?? this.fontFamily,
        fontSize: fontSize ?? this.fontSize,
        fontWeight: fontWeight ?? this.fontWeight,
        align: align ?? this.align,
        lineHeight: lineHeight ?? this.lineHeight,
        padding: padding ?? this.padding,
        tags: tags ?? this.tags,
        frame: frame ?? this.frame,
        locked: locked ?? this.locked,
        name: name == null ? this.name : name(),
        refs: refs ?? this.refs,
        extra: extra ?? this.extra,
      );

  @override
  StickyNoteElement withFrame(Frame f) => copyWith(frame: f);
  @override
  StickyNoteElement withLocked(bool v) => copyWith(locked: v);
  @override
  StickyNoteElement withName(String? n) => copyWith(name: () => n);
  @override
  StickyNoteElement withRefs(List<ResourceRef> r) => copyWith(refs: r);
}
class ImageElement extends Element {
  const ImageElement({
    required super.id,
    required this.asset,
    required this.width,
    required this.height,
    this.crop,
    this.opacity = 1,
    super.frame,
    super.locked,
    super.name,
    super.refs,
    super.extra,
  });

  final AssetRef asset;
  final double width, height;

  /// Visible part of the image in normalized (0..1) image coordinates.
  final Rect? crop;
  final double opacity;

  @override
  String get type => 'image';

  @override
  Rect? get localBounds => Rect(0, 0, width, height);

  ImageElement copyWith({String? id, AssetRef? asset, double? width, double? height, Rect? Function()? crop, double? opacity, Frame? frame, bool? locked, String? Function()? name, List<ResourceRef>? refs, Map<String, Object?>? extra}) =>
      ImageElement(
        id: id ?? this.id,
        asset: asset ?? this.asset,
        width: width ?? this.width,
        height: height ?? this.height,
        crop: crop == null ? this.crop : crop(),
        opacity: opacity ?? this.opacity,
        frame: frame ?? this.frame,
        locked: locked ?? this.locked,
        name: name == null ? this.name : name(),
        refs: refs ?? this.refs,
        extra: extra ?? this.extra,
      );

  @override
  ImageElement withFrame(Frame f) => copyWith(frame: f);
  @override
  ImageElement withLocked(bool v) => copyWith(locked: v);
  @override
  ImageElement withName(String? n) => copyWith(name: () => n);
  @override
  ImageElement withRefs(List<ResourceRef> r) => copyWith(refs: r);
}

/// A named visual region of the canvas with explicit membership (ADR-0014). It is not a container: members stay in
/// their layers, at their own z positions and coordinates; the frame only lists them. Moving a frame moves its
/// members; resizing it changes only its own box; deleting it keeps them. Frames do not clip and do not nest.
class FrameElement extends Element {
  const FrameElement({
    required super.id,
    required this.title,
    required this.width,
    required this.height,
    this.background,
    this.borderColor = 0xFF8A8A8A,
    this.memberIds = const [],
    super.frame,
    super.locked,
    super.name,
    super.refs,
    super.extra,
  });
  final String title;
  final double width, height;
  final int? background;
  final int borderColor;

  /// Top-level elements that belong to this frame. Changed only by explicit membership operations, never by geometry.
  final List<String> memberIds;

  /// Height of the title bar above the box, in document units (part of the bounds, hit area of the frame).
  static const double titleHeight = 24;

  @override
  String get type => 'frame';
  @override
  Rect? get localBounds => Rect(0, -titleHeight, width, height);

  FrameElement copyWith({
    String? id,
    String? title,
    double? width,
    double? height,
    int? Function()? background,
    int? borderColor,
    List<String>? memberIds,
    Frame? frame,
    bool? locked,
    String? Function()? name,
    List<ResourceRef>? refs,
    Map<String, Object?>? extra,
  }) =>
      FrameElement(
        id: id ?? this.id,
        title: title ?? this.title,
        width: width ?? this.width,
        height: height ?? this.height,
        background: background == null ? this.background : background(),
        borderColor: borderColor ?? this.borderColor,
        memberIds: memberIds ?? this.memberIds,
        frame: frame ?? this.frame,
        locked: locked ?? this.locked,
        name: name == null ? this.name : name(),
        refs: refs ?? this.refs,
        extra: extra ?? this.extra,
      );
  @override
  FrameElement withFrame(Frame f) => copyWith(frame: f);
  @override
  FrameElement withLocked(bool v) => copyWith(locked: v);
  @override
  FrameElement withName(String? n) => copyWith(name: () => n);
  @override
  FrameElement withRefs(List<ResourceRef> r) => copyWith(refs: r);
}

/// How a connector's path runs between its ends (ADR-0015). Interpreting an unknown routing would change geometry, so
/// a document with one is refused rather than loaded with a substitute.
enum ConnectorRouting { straight, orthogonal }

/// Arrowhead at one end of a connector. Presentation only: a connector does not have to be a directed relationship.
enum ArrowHead { none, arrow, triangle }

/// Stroke pattern of a connector. Presentation only.
enum LineDash { solid, dashed, dotted }

/// One end of a connector.
sealed class ConnectorEnd {
  const ConnectorEnd();
}

/// An end at a point of its own, in the connector's local coordinates (it moves with the connector).
class FreeEnd extends ConnectorEnd {
  const FreeEnd(this.x, this.y);
  final double x, y;

  @override
  bool operator ==(Object other) => other is FreeEnd && other.x == x && other.y == y;
  @override
  int get hashCode => Object.hash(x, y);
  @override
  String toString() => 'FreeEnd($x, $y)';
}

/// An end attached to the boundary of another element (ADR-0015).
///
/// The attachment is ([u], [v]) in the target's [geometryBox], normalized to 0..1 on each axis in the target's own
/// (rotated, resized) frame, so it follows translation, rotation and resizing. The attachment point is where the ray from
/// the box centre through (u, v) leaves the target's outline; side midpoints are (0.5, 0), (1, 0.5), (0.5, 1), (0, 0.5).
///
/// [atX], [atY] is the last resolved document position. It is recovery data only: kept current by every operation
/// (see `followConnectors`) and written at save, it is used when the target is missing. [side] is the derived direction
/// the route leaves in (document axes), recomputed with [atX], [atY]; it is never stored.
class AttachedEnd extends ConnectorEnd {
  const AttachedEnd(this.elementId, this.u, this.v, this.atX, this.atY, {this.side = AnchorSide.none});
  final String elementId;
  final double u, v;
  final double atX, atY;
  final AnchorSide side;

  AttachedEnd withResolved(double x, double y, AnchorSide s) => AttachedEnd(elementId, u, v, x, y, side: s);

  @override
  bool operator ==(Object other) => other is AttachedEnd && other.elementId == elementId && other.u == u && other.v == v && other.atX == atX && other.atY == atY && other.side == side;
  @override
  int get hashCode => Object.hash(elementId, u, v, atX, atY, side);
  @override
  String toString() => 'AttachedEnd($elementId, $u, $v, at $atX, $atY, $side)';
}

/// Optional text on a connector, at fraction [t] of the route's length.
class ConnectorLabel {
  const ConnectorLabel({required this.text, this.t = 0.5, this.fontSize = 14, this.color = 0xFF1B1B1B, this.extra = const {}});
  final String text;
  final double t, fontSize;
  final int color;

  /// Unknown members of the label object, kept for a round trip.
  final Map<String, Object?> extra;
}

/// A line between two ends, each free or attached to another element (ADR-0015). Always top-level in a layer.
///
/// Only the inputs are data: the ends, [routing] and [waypoints] (local coordinates). The route itself is derived
/// ([routeDocument]) from the ends' current positions and never stored; attached ends follow their targets through the
/// operation layer, which refreshes their resolved positions whenever a target changes.
class ConnectorElement extends Element {
  ConnectorElement({
    required super.id,
    required this.start,
    required this.end,
    this.routing = ConnectorRouting.straight,
    this.waypoints = const [],
    this.startArrow = ArrowHead.none,
    this.endArrow = ArrowHead.none,
    this.stroke = 0xFF1B1B1B,
    this.strokeWidth = 2,
    this.dash = LineDash.solid,
    this.opacity = 1,
    this.label,
    this.preserved = const {},
    super.frame,
    super.locked,
    super.name,
    super.refs,
    super.extra,
  });

  final ConnectorEnd start, end;
  final ConnectorRouting routing;

  /// Flat local x, y pairs the route passes through, in order.
  final List<double> waypoints;
  final ArrowHead startArrow, endArrow;
  final int stroke;
  final double strokeWidth;
  final LineDash dash;
  final double opacity;
  final ConnectorLabel? label;

  /// Presentation values read from a file that this build does not know (for example a newer arrowhead), by JSON
  /// member name. The element uses the documented default instead, and the original value is written back on save
  /// as long as that property is not changed (ADR-0015, unknown-value policy).
  final Map<String, Object?> preserved;

  /// Stub length of orthogonal routes, in document units.
  static const double orthogonalStub = 16;

  @override
  String get type => 'connector';

  /// Document position of an end: an attached end's resolved position, or a free end through the frame.
  (double, double) endPoint(ConnectorEnd e) => switch (e) {
        AttachedEnd() => (e.atX, e.atY),
        FreeEnd() => frame.toAffine().apply(e.x, e.y),
      };

  /// The route in document coordinates, from the current end positions. Connectors are top-level, so the frame is the
  /// whole local-to-document map.
  late final List<(double, double)> routeDocument = routeFrom(endPoint(start), endPoint(end));

  /// The route for given end positions (document coordinates), for drawing an end that is being moved.
  List<(double, double)> routeFrom((double, double) a, (double, double) b) {
    final m = frame.toAffine();
    final wps = [for (var i = 0; i + 1 < waypoints.length; i += 2) m.apply(waypoints[i], waypoints[i + 1])];
    AnchorSide sideOf(ConnectorEnd e) => e is AttachedEnd ? e.side : AnchorSide.none;
    final ra = RouteEnd(a.$1, a.$2, sideOf(start)), rb = RouteEnd(b.$1, b.$2, sideOf(end));
    if (routing == ConnectorRouting.straight || wps.isNotEmpty) {
      if (routing == ConnectorRouting.straight) return routeStraight(ra, rb, waypoints: wps);
      // Orthogonal through waypoints: each leg is an L or Z between consecutive points.
      final pts = <(double, double)>[];
      final stops = [ra, for (final w in wps) RouteEnd(w.$1, w.$2), rb];
      for (var i = 1; i < stops.length; i++) {
        final leg = routeOrthogonal(stops[i - 1], stops[i], stub: orthogonalStub);
        pts.addAll(i == 1 ? leg : leg.skip(1));
      }
      return pts;
    }
    return routeOrthogonal(ra, rb, stub: orthogonalStub);
  }

  /// The route in local coordinates, flat x, y pairs.
  late final List<double> route = () {
    final inv = frame.toAffine().invert() ?? Affine.identity;
    return [
      for (final p in routeDocument) ...[inv.apply(p.$1, p.$2).$1, inv.apply(p.$1, p.$2).$2]
    ];
  }();

  /// Extra extent beyond the centerline for arrowheads, in document units.
  double get headSize => math.max(10.0, strokeWidth * 4);

  @override
  late final Rect? localBounds = () {
    final p = route;
    if (p.length < 2) return null;
    var l = p[0], t = p[1], r = l, b = t;
    for (var i = 2; i + 1 < p.length; i += 2) {
      l = math.min(l, p[i]);
      r = math.max(r, p[i]);
      t = math.min(t, p[i + 1]);
      b = math.max(b, p[i + 1]);
    }
    final heads = startArrow != ArrowHead.none || endArrow != ArrowHead.none;
    final line = Rect(l, t, r, b).inflate(strokeWidth / 2 + (heads ? headSize : 0));
    final run = connectorLabelRun(this);
    return run == null ? line : line.union(Rect(run.dx, run.dy, run.dx + run.width, run.dy + run.height));
  }();

  @override
  int get approxBytes => 300 + waypoints.length * 8 + (label?.text.length ?? 0) * 2;

  ConnectorElement copyWith({
    String? id,
    ConnectorEnd? start,
    ConnectorEnd? end,
    ConnectorRouting? routing,
    List<double>? waypoints,
    ArrowHead? startArrow,
    ArrowHead? endArrow,
    int? stroke,
    double? strokeWidth,
    LineDash? dash,
    double? opacity,
    ConnectorLabel? Function()? label,
    Frame? frame,
    bool? locked,
    String? Function()? name,
    List<ResourceRef>? refs,
    Map<String, Object?>? extra,
  }) {
    // Changing a property drops the preserved unknown value of that property: the user chose a known one.
    var kept = preserved;
    if (kept.isNotEmpty && (startArrow != null || endArrow != null || dash != null)) {
      kept = {
        for (final e in kept.entries)
          if (!(e.key == 'startArrow' && startArrow != null) && !(e.key == 'endArrow' && endArrow != null) && !(e.key == 'dash' && dash != null)) e.key: e.value
      };
    }
    return ConnectorElement(
      id: id ?? this.id,
      start: start ?? this.start,
      end: end ?? this.end,
      routing: routing ?? this.routing,
      waypoints: waypoints ?? this.waypoints,
      startArrow: startArrow ?? this.startArrow,
      endArrow: endArrow ?? this.endArrow,
      stroke: stroke ?? this.stroke,
      strokeWidth: strokeWidth ?? this.strokeWidth,
      dash: dash ?? this.dash,
      opacity: opacity ?? this.opacity,
      label: label == null ? this.label : label(),
      preserved: kept,
      frame: frame ?? this.frame,
      locked: locked ?? this.locked,
      name: name == null ? this.name : name(),
      refs: refs ?? this.refs,
      extra: extra ?? this.extra,
    );
  }

  @override
  ConnectorElement withFrame(Frame f) => copyWith(frame: f);
  @override
  ConnectorElement withLocked(bool v) => copyWith(locked: v);
  @override
  ConnectorElement withName(String? n) => copyWith(name: () => n);
  @override
  ConnectorElement withRefs(List<ResourceRef> r) => copyWith(refs: r);
}

class GroupElement extends Element {
  const GroupElement({required super.id, required this.childIds, super.frame, super.locked, super.name, super.refs, super.extra});

  final List<String> childIds;

  @override
  String get type => 'group';

  @override
  Rect? get localBounds => null;

  @override
  int get approxBytes => 150 + childIds.length * 24;

  GroupElement copyWith({List<String>? childIds, Frame? frame, bool? locked, String? Function()? name, List<ResourceRef>? refs}) => GroupElement(
        id: id,
        childIds: childIds ?? this.childIds,
        frame: frame ?? this.frame,
        locked: locked ?? this.locked,
        name: name == null ? this.name : name(),
        refs: refs ?? this.refs,
        extra: extra,
      );

  @override
  GroupElement withFrame(Frame f) => copyWith(frame: f);
  @override
  GroupElement withLocked(bool v) => copyWith(locked: v);
  @override
  GroupElement withName(String? n) => copyWith(name: () => n);
  @override
  GroupElement withRefs(List<ResourceRef> r) => copyWith(refs: r);
}

/// A named, ordered container of top-level elements. [elementIds] runs back to front.
class Layer {
  const Layer({required this.id, this.name = 'Layer', this.visible = true, this.locked = false, this.opacity = 1, this.elementIds = const [], this.extra = const {}});

  final String id, name;
  final bool visible, locked;
  final double opacity;
  final List<String> elementIds;
  final Map<String, Object?> extra;

  Layer copyWith({String? name, bool? visible, bool? locked, double? opacity, List<String>? elementIds}) =>
      Layer(id: id, name: name ?? this.name, visible: visible ?? this.visible, locked: locked ?? this.locked, opacity: opacity ?? this.opacity, elementIds: elementIds ?? this.elementIds, extra: extra);
}

enum BackgroundKind { plain, grid, dots, ruled }

class CanvasSettings {
  const CanvasSettings({this.background = BackgroundKind.plain, this.backgroundColor = 0xFFFFFFFF, this.gridSize = 32});
  final BackgroundKind background;
  final int backgroundColor;
  final double gridSize;
}

/// Where an element sits: its container (a layer or a group) and its index there.
typedef Placement = ({String containerId, bool isLayer, int index});

/// The immutable element graph. Every change returns a new [Scene]; unchanged elements are shared.
/// Z-order is explicit: layers back to front, and inside each container its id list back to front.
class Scene {
  Scene({required List<Layer> layers, required Map<String, Element> elements})
      : layers = List.unmodifiable(layers),
        elements = Map.unmodifiable(elements),
        _knownConnectorIds = null;

  /// Wraps the given collections without copying. The caller must never touch them again. Used by operations, which
  /// may also pass the ids of the scene's connectors (so they are not searched for again).
  Scene.unsafeOwn(List<Layer> layers, Map<String, Element> elements, {List<String>? connectorIds})
      : layers = UnmodifiableListView(layers),
        elements = UnmodifiableMapView(elements),
        _knownConnectorIds = connectorIds;

  final List<String>? _knownConnectorIds;

  /// Ids of the connector elements, in no particular order.
  late final List<String> connectorIds = _knownConnectorIds ?? [for (final e in elements.values) if (e is ConnectorElement) e.id];

  factory Scene.empty({String layerId = 'layer-1', String layerName = 'Layer 1'}) => Scene(layers: [Layer(id: layerId, name: layerName)], elements: const {});

  final List<Layer> layers;
  final Map<String, Element> elements;

  Element? element(String id) => elements[id];

  Layer? layerById(String id) {
    for (final l in layers) {
      if (l.id == id) return l;
    }
    return null;
  }

  int layerIndex(String id) => layers.indexWhere((l) => l.id == id);

  late final Map<String, Placement> _placements = _buildPlacements();

  Map<String, Placement> _buildPlacements() {
    final m = <String, Placement>{};
    for (final l in layers) {
      for (var i = 0; i < l.elementIds.length; i++) {
        m[l.elementIds[i]] = (containerId: l.id, isLayer: true, index: i);
      }
    }
    for (final e in elements.values) {
      if (e is GroupElement) {
        for (var i = 0; i < e.childIds.length; i++) {
          m[e.childIds[i]] = (containerId: e.id, isLayer: false, index: i);
        }
      }
    }
    return m;
  }

  Placement? placementOf(String id) => _placements[id];

  /// Ids of [id] and all its descendants, parents first.
  List<String> subtreeOf(String id) {
    final out = <String>[];
    void walk(String i) {
      out.add(i);
      final e = elements[i];
      if (e is GroupElement) {
        for (final c in e.childIds) {
          walk(c);
        }
      }
    }

    walk(id);
    return out;
  }

  /// The element's frame composed with all its ancestors': the map from local to document space.
  Affine documentAffine(String id) {
    var a = Affine.identity;
    String? cur = id;
    while (cur != null) {
      final e = elements[cur];
      if (e == null) break;
      a = e.frame.toAffine().multiply(a);
      final p = _placements[cur];
      cur = (p == null || p.isLayer) ? null : p.containerId;
    }
    return a;
  }

  /// Document-space bounds of an element (groups: union of their descendants). Null for an empty group.
  Rect? documentBounds(String id) {
    final e = elements[id];
    if (e == null) return null;
    final inParent = _boundsInParent(e);
    if (inParent == null) return null;
    final p = _placements[id];
    if (p == null || p.isLayer) return inParent;
    final parentAffine = documentAffine(p.containerId);
    return parentAffine.applyToRect(inParent);
  }

  Rect? _boundsInParent(Element e) {
    if (e is GroupElement) {
      Rect? u;
      for (final c in e.childIds) {
        final ce = elements[c];
        if (ce == null) continue;
        final b = _boundsInParent(ce);
        if (b != null) u = u == null ? b : u.union(b);
      }
      return u == null ? null : e.frame.toAffine().applyToRect(u);
    }
    return e.parentBounds;
  }

  /// The document-space rectangle a [FrameElement] covers (without its title), for exporting a frame on its own.
  /// Null when [id] is not a frame.
  Rect? frameRegion(String id) {
    final e = elements[id];
    if (e is! FrameElement) return null;
    return documentAffine(id).applyToRect(Rect(0, 0, e.width, e.height));
  }

  /// Document-space bounds of all visible content.
  Rect? get contentBounds {
    Rect? u;
    for (final l in layers) {
      for (final id in l.elementIds) {
        final e = elements[id];
        if (e == null) continue;
        final b = _boundsInParent(e);
        if (b != null) u = u == null ? b : u.union(b);
      }
    }
    return u;
  }

  /// Top-level element ids in paint order (back to front), across layers.
  Iterable<String> get topLevelPaintOrder sync* {
    for (final l in layers) {
      yield* l.elementIds;
    }
  }

  // ---- primitive structural edits (used by operations) ----

  Scene withElements(Map<String, Element> e) => Scene(layers: layers, elements: e);

  Scene withLayers(List<Layer> l) => Scene(layers: l, elements: elements);

  Scene copyWith({List<Layer>? layers, Map<String, Element>? elements}) => Scene(layers: layers ?? this.layers, elements: elements ?? this.elements);
}

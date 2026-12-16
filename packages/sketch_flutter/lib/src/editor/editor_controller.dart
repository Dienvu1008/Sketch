import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:sketch_engine/sketch_engine.dart' as se;

import '../asset_images.dart';
import '../flutter_sink.dart';
import '../gesture_proxy.dart';
import '../layered_cache.dart';
import '../scene_painter.dart';
import '../text_layout.dart';
import '../l10n/sketch_localizations.dart';
import 'selection_handles.dart';

enum SketchTool { pen, eraser, select, pan, shape, text, sticky, frame, connector }

/// Two ways of using the same scene: Sketch (pen first) and Whiteboard (select first, shapes and objects). The mode
/// changes defaults and the tool bar, never the data.
enum EditorMode { sketch, whiteboard }

/// What the user draws with. [width] is in **screen** pixels at the moment a stroke starts, so a stroke looks the
/// same width whatever the zoom; it is converted to document units when the stroke is committed.
@immutable
class BrushSettings {
  const BrushSettings({
    this.type = se.BrushType.pen,
    this.color = 0xFF1B1B1B,
    this.width = 4,
    this.opacity = 1,
    this.smoothing = se.SmoothingStrategy.cornerPreserving,
    this.pressureGamma = 1,
  });

  final se.BrushType type;
  final int color;
  final double width;
  final double opacity;
  final se.SmoothingStrategy smoothing;

  /// Provisional: the response curve is device dependent and not calibrated (ADR-0008).
  final double pressureGamma;

  BrushSettings copyWith({se.BrushType? type, int? color, double? width, double? opacity, se.SmoothingStrategy? smoothing, double? pressureGamma}) =>
      BrushSettings(
        type: type ?? this.type,
        color: color ?? this.color,
        width: width ?? this.width,
        opacity: opacity ?? this.opacity,
        smoothing: smoothing ?? this.smoothing,
        pressureGamma: pressureGamma ?? this.pressureGamma,
      );

  se.BrushConfig toBrush(double viewScale) => se.BrushConfig.forType(type, width: width / viewScale).copyWith(
        smoothing: se.SmoothingConfig(strategy: smoothing),
        pressureResponse: se.PressureResponse(gamma: pressureGamma),
      );

  /// Highlighters are translucent by nature; everything else uses [opacity].
  double get effectiveOpacity => type == se.BrushType.highlighter ? math.min(opacity, 0.35) : opacity;
}

enum ShapeFill { none, light, solid }

/// How new shapes look. Stroke color and width come from the brush (width in screen pixels, like strokes).
@immutable
class ShapeSettings {
  const ShapeSettings({this.kind = se.ShapeKind.rectangle, this.fill = ShapeFill.none, this.polygonSides = 5});
  final se.ShapeKind kind;
  final ShapeFill fill;
  final int polygonSides;

  ShapeSettings copyWith({se.ShapeKind? kind, ShapeFill? fill, int? polygonSides}) =>
      ShapeSettings(kind: kind ?? this.kind, fill: fill ?? this.fill, polygonSides: polygonSides ?? this.polygonSides);

  int? fillColor(int color) => switch (fill) { ShapeFill.none => null, ShapeFill.light => (color & 0x00FFFFFF) | 0x33000000, ShapeFill.solid => color };
}

/// Defaults for new text boxes and sticky notes. Sizes are in **document** units (a font size is a property of the
/// document, unlike brush and stroke widths, which follow the screen). Color comes from the brush.
@immutable
class TextSettings {
  const TextSettings({this.fontSize = 20, this.fontWeight = 400, this.align = se.TextAlignment.start, this.stickyColor = 0xFFFFE08A});
  final double fontSize;
  final int fontWeight;
  final se.TextAlignment align;
  final int stickyColor;

  TextSettings copyWith({double? fontSize, int? fontWeight, se.TextAlignment? align, int? stickyColor}) => TextSettings(
        fontSize: fontSize ?? this.fontSize,
        fontWeight: fontWeight ?? this.fontWeight,
        align: align ?? this.align,
        stickyColor: stickyColor ?? this.stickyColor,
      );
}

/// How new connectors look (ADR-0015): straight with no arrowheads unless chosen, because a connector is not
/// necessarily a directed relationship. Color and width come from the brush, as for shapes.
@immutable
class ConnectorSettings {
  const ConnectorSettings({this.routing = se.ConnectorRouting.straight, this.startArrow = se.ArrowHead.none, this.endArrow = se.ArrowHead.none, this.dash = se.LineDash.solid});
  final se.ConnectorRouting routing;
  final se.ArrowHead startArrow, endArrow;
  final se.LineDash dash;

  ConnectorSettings copyWith({se.ConnectorRouting? routing, se.ArrowHead? startArrow, se.ArrowHead? endArrow, se.LineDash? dash}) => ConnectorSettings(
      routing: routing ?? this.routing, startArrow: startArrow ?? this.startArrow, endArrow: endArrow ?? this.endArrow, dash: dash ?? this.dash);
}

/// What an [EditorNotice] is about. The text comes from [SketchLocalizations.notice], so a host shows it in its own
/// language.
enum EditorNoticeCode {
  /// The active layer was removed (for example by undo).
  activeLayerMissing,

  /// The active layer is locked (`args['layer']`: its name).
  layerLocked,

  /// The active layer is hidden (`args['layer']`: its name).
  layerHidden,

  /// Adding to a frame needs exactly one frame in the selection.
  selectOneFrame,

  /// The element is locked.
  elementLocked,

  /// An image shows a placeholder (`args['missing']`: true for missing bytes, false for damaged bytes; `args['asset']`).
  imageUnavailable,

  /// Connector ends attached to missing or ineligible objects (`args['count']`).
  connectorEndsDangling,

  /// Connector style values this version does not know (`args['count']`).
  connectorValuesUnknown,

  /// The engine refused an operation ([EditorNotice.rejection]; `args` holds its details).
  rejected,

  /// An image import was refused ([EditorNotice.importRefusal]; `args` holds its details).
  importRefused,
}

/// Why an action did nothing, or something the user should know. Shown by the host; never thrown. It carries a code
/// and values, not text: `SketchLocalizations.of(context).notice(n)` gives the text in the user's language.
class EditorNotice {
  const EditorNotice(this.code, {this.isError = false, this.args = const {}, this.rejection, this.importRefusal});

  /// A notice for an operation the engine refused.
  factory EditorNotice.rejected(se.OperationRejected e) => EditorNotice(EditorNoticeCode.rejected, isError: true, rejection: e.code, args: e.details);

  final EditorNoticeCode code;
  final bool isError;

  /// Values for the message (see [EditorNoticeCode]).
  final Map<String, Object?> args;
  final se.RejectionCode? rejection;
  final se.ImportRefusal? importRefusal;

  /// The English text, for logs and tests. A user interface shows `SketchLocalizations.of(context).notice(this)`.
  String get message => const SketchLocalizationsEn().notice(this);

  @override
  String toString() => 'EditorNotice(${code.name}${rejection == null ? '' : ' ${rejection!.name}'}, $args)';
}

enum _Gesture { none, drawing, erasing, marquee, pressing, dragging, panning, creatingShape, creatingText, creatingFrame, creatingConnector, resizing, rotating }

/// State and behavior of the editor, independent of any widget. A [SketchCanvas] shows it and feeds it pointer events;
/// a host application owns persistence and passes documents in and out.
///
/// The scene in [history] is the only source of truth. The layered cache is a temporary rendering cache, valid only
/// for scenes whose content outside the live range is identical (ADR-0016). During a resize or rotate, a preview scene
/// (the real operation applied to the current scene, never committed until the gesture ends) is drawn instead.
class SketchEditorController extends ChangeNotifier {
  SketchEditorController({
    se.SketchDocument? document,
    se.ArbitrationConfig arbitration = const se.ArbitrationConfig(),
    ProxyConfig proxyConfig = const ProxyConfig(),
    this.useProxy = true,
    this.lod = LodPolicy.off,
    EditorMode mode = EditorMode.sketch,
  })  : _arbitration = arbitration,
        _mode = mode,
        cache = LayeredSceneCache(proxyConfig) {
    images = AssetImageCache(() => _assets, onDecoded: _imagesChanged);
    _arbiter = se.PointerArbiter(effectiveArbitration);
    _tool = mode == EditorMode.sketch ? SketchTool.pen : SketchTool.select;
    load(document ?? newDocument());
  }

  // ---------------------------------------------------------------------------------------------------------------
  // Document lifecycle

  static int _idCounter = 0;

  /// A unique id without a dependency: time in microseconds plus a counter, base 36.
  static String newId(String prefix) => '$prefix-${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}-${(_idCounter++).toRadixString(36)}';

  /// A new empty document. [localizations] names it and its first layer (English by default).
  static se.SketchDocument newDocument({String? title, SketchLocalizations localizations = const SketchLocalizationsEn()}) {
    final now = DateTime.now().toUtc();
    return se.SketchDocument(
        id: newId('sketch'), title: title ?? localizations.untitledSketch, createdAt: now, updatedAt: now, scene: se.Scene.empty(layerName: localizations.defaultLayerName(1)));
  }

  late se.SketchDocument _document;
  late se.SketchEditor history;
  se.Scene? _savedScene;
  String _savedTitle = '';

  se.SketchDocument get documentInfo => _document;
  se.Scene get scene => history.scene;

  /// True when the scene or title differs from the last [markSaved] (or [load]).
  bool get isDirty => !identical(scene, _savedScene) || _document.title != _savedTitle;

  /// Replaces everything with [doc]. History, selection and caches are reset; the view is fitted to the content.
  void load(se.SketchDocument doc) {
    _document = doc;
    history = se.SketchEditor(doc.scene);
    _savedScene = history.scene;
    _savedTitle = doc.title;
    _selection.clear();
    _activeLayerId = doc.scene.layers.last.id;
    _gesture = _Gesture.none;
    _recorder = null;
    _preview = null;
    _clearEditing();
    _rebuildArbiter();
    cache.invalidate();
    paths = PathCache();
    _assets = doc.assets;
    images.clear();
    // Fit now when the canvas is already laid out; otherwise at the first layout. (Before S4-3b the fit could stay
    // pending until the next resize, so a soft keyboard opening later made the view jump.)
    if (_viewport.isEmpty) {
      _pendingFit = true;
    } else {
      _pendingFit = false;
      final b = doc.scene.contentBounds;
      _view = b == null ? se.ViewTransform(ox: _viewport.width / 2, oy: _viewport.height / 2) : se.ViewTransform.fit(b, _viewport.width, _viewport.height);
    }
    _bumpScene();
    for (final p in se.assetDiagnostics(doc.scene, doc.assets)) {
      _notice(EditorNotice(EditorNoticeCode.imageUnavailable, isError: true, args: {'missing': p.status == se.AssetStatus.missing, 'asset': p.id, 'problem': p.code}));
    }
    // Connectors attached to missing objects, or with values this version does not know: kept, and said so (ADR-0015).
    final connectorProblems = se.Connectors.diagnostics(doc.scene);
    if (connectorProblems.isNotEmpty) {
      final dangling = connectorProblems.where((d) => d.code != 'unknown-value').length;
      final unknown = connectorProblems.length - dangling;
      if (dangling > 0) _notice(EditorNotice(EditorNoticeCode.connectorEndsDangling, isError: true, args: {'count': dangling}));
      if (unknown > 0) _notice(EditorNotice(EditorNoticeCode.connectorValuesUnknown, args: {'count': unknown}));
    }
  }

  /// The document as it should be saved now (scene and metadata, updatedAt set to now). A text edit in progress is
  /// committed first, so an autosave never loses typed text.
  se.SketchDocument snapshot() {
    if (isEditingText) commitTextEdit();
    return _document.copyWith(scene: scene, updatedAt: DateTime.now().toUtc(), assets: _assets);
  }

  /// Encodes [snapshot] in the provisional SKCH container, with the image bytes embedded (a standalone file).
  Uint8List encode() => se.encodeDocumentBinary(snapshot());

  /// As [encode], with what happened to each image (ADR-0013). A host must ask before overwriting a file when the report
  /// is lossy (damaged or missing images).
  (Uint8List, se.AssetSaveReport) encodeWithReport({bool embedAssets = true}) => se.encodeDocumentBinaryWithReport(snapshot(), embedAssets: embedAssets);

  // ---------------------------------------------------------------------------------------------------------------
  // Images (ADR-0013)

  se.AssetStore _assets = se.AssetStore.empty;

  /// The document's image assets (bytes and status). Grows during a session; unreferenced ones are dropped at save.
  se.AssetStore get assets => _assets;

  /// Decoded images for display, bounded in memory.
  late final AssetImageCache images;

  /// Import limits, provisional (ADR-0013 defaults).
  se.AssetLimits assetLimits = const se.AssetLimits();

  void _imagesChanged() {
    if (_disposed) return;
    // The cached bitmaps may show placeholders where an image has now been decoded.
    cache.invalidate();
    _bumpScene();
  }

  /// Adds an image from its file bytes: validated by content (not by file name), hashed, stored once however often it
  /// is inserted, placed centred at document point [at] (default: the middle of the view) at one document unit per
  /// pixel, scaled down to fit half the view. One undo step. Returns the new element id, or null with a notice.
  String? insertImage(Uint8List bytes, {(double, double)? at, String? name}) {
    final problem = _drawableLayerProblem();
    if (problem != null) {
      _notice(problem);
      return null;
    }
    final r = se.importImage(bytes, limits: assetLimits);
    if (!r.ok) {
      _notice(EditorNotice(EditorNoticeCode.importRefused, isError: true, importRefusal: r.refusalCode, args: r.details));
      return null;
    }
    final a = r.asset!;
    _assets = _assets.put(a);
    final w = a.ref.pixelWidth.toDouble(), h = a.ref.pixelHeight.toDouble();
    final fitW = _viewport.isEmpty ? 600.0 : _viewport.width / 2 / _view.scale, fitH = _viewport.isEmpty ? 600.0 : _viewport.height / 2 / _view.scale;
    final k = math.min(1.0, math.min(fitW / w, fitH / h));
    final c = at ?? _view.toDocument(_viewport.width / 2, _viewport.height / 2);
    final id = newId('image');
    final el = se.ImageElement(id: id, asset: a.ref, width: w * k, height: h * k, name: name, frame: se.Frame(c.$1 - w * k / 2, c.$2 - h * k / 2));
    if (!_apply(se.Edits.add(_activeLayerId, el))) return null;
    if (_mode == EditorMode.whiteboard) {
      _tool = SketchTool.select;
      select([id]);
    }
    return id;
  }

  /// Call after the host has stored [snap] successfully.
  void markSaved(se.SketchDocument snap) {
    _document = snap;
    _savedScene = snap.scene;
    _savedTitle = snap.title;
    notifyListeners();
  }

  void rename(String title) {
    _document = _document.copyWith(title: title);
    notifyListeners();
  }

  // ---------------------------------------------------------------------------------------------------------------
  // Mode

  EditorMode _mode;
  EditorMode get mode => _mode;
  set mode(EditorMode m) {
    if (m == _mode) return;
    if (_gesture != _Gesture.none) cancelGesture();
    _mode = m;
    _rebuildArbiter();
    tool = m == EditorMode.sketch ? SketchTool.pen : SketchTool.select;
  }

  // ---------------------------------------------------------------------------------------------------------------
  // View

  se.ViewTransform _view = const se.ViewTransform();
  ui.Size _viewport = ui.Size.zero;
  double _pixelRatio = 1;
  bool _pendingFit = false;

  se.ViewTransform get view => _view;
  ui.Size get viewport => _viewport;
  double get pixelRatio => _pixelRatio;

  /// Called by the canvas on layout.
  ///
  /// Changes are told apart (S4-3b): a new pixel ratio invalidates the cache; a new size alone (a soft keyboard, a
  /// window resize, rotation) keeps it, and it keeps serving as long as its bitmaps cover the new viewport (otherwise
  /// it is recaptured at idle). The view is not moved, except to keep a text field that is being edited visible.
  void setViewport(ui.Size size, double pixelRatio) {
    if (size == _viewport && pixelRatio == _pixelRatio) return;
    final ratioChanged = pixelRatio != _pixelRatio;
    final old = _viewport;
    _viewport = size;
    _pixelRatio = pixelRatio;
    viewportChanges++;
    if (_pendingFit && !size.isEmpty) {
      _pendingFit = false;
      final b = scene.contentBounds;
      _view = b == null ? se.ViewTransform(ox: size.width / 2, oy: size.height / 2) : se.ViewTransform.fit(b, size.width, size.height);
    }
    if (ratioChanged || old.isEmpty) cache.invalidate();
    if (isEditingText) _keepEditingVisible();
    _bumpView(idle: true);
  }

  /// Viewport size or pixel-ratio changes seen (diagnostics and benchmarks).
  int viewportChanges = 0;

  /// Pans just enough that the text area being edited stays inside the viewport (a soft keyboard has covered the bottom
  /// of the canvas). The caret line is what matters most, so the bottom of the edited element is kept in view first.
  void _keepEditingVisible() {
    final e = _editEl;
    if (e == null || _viewport.isEmpty) return;
    final b = (_preview ?? scene).documentBounds(e.id);
    if (b == null) return;
    const margin = 16.0;
    final (_, top) = _view.toScreen(b.left, b.top);
    final (_, bottom) = _view.toScreen(b.right, b.bottom);
    var dy = 0.0;
    if (bottom > _viewport.height - margin) dy = _viewport.height - margin - bottom;
    // Never push the top of the element above the canvas when the element fits.
    if (top + dy < margin && bottom - top <= _viewport.height - 2 * margin) dy = margin - top;
    if (dy != 0) _view = _view.panned(0, dy);
  }

  /// Called by the text field when its content grows (a new line) so the caret stays visible above a soft keyboard.
  void ensureEditingVisible() {
    final before = _view;
    _keepEditingVisible();
    if (!identical(before, _view)) _bumpView(idle: true);
  }

  void setView(se.ViewTransform v) {
    _view = v;
    _bumpView(idle: _gesture == _Gesture.none);
  }

  void fitToContent() {
    final b = scene.contentBounds;
    if (b == null || _viewport.isEmpty) {
      _view = se.ViewTransform(ox: _viewport.width / 2, oy: _viewport.height / 2);
    } else {
      _view = se.ViewTransform.fit(b, _viewport.width, _viewport.height);
    }
    _bumpView(idle: true);
  }

  void resetZoom() {
    final c = _view.toDocument(_viewport.width / 2, _viewport.height / 2);
    _view = _view.zoomedAt(_viewport.width / 2, _viewport.height / 2, 1);
    final (sx, sy) = _view.toScreen(c.$1, c.$2);
    _view = _view.panned(_viewport.width / 2 - sx, _viewport.height / 2 - sy);
    _bumpView(idle: true);
  }

  /// Mouse wheel or trackpad: zoom around the pointer.
  void zoomAt(double x, double y, double factor) {
    _view = _view.zoomedByAt(x, y, factor);
    _bumpView(idle: true);
  }

  void panBy(double dx, double dy) {
    _view = _view.panned(dx, dy);
    _bumpView(idle: true);
  }

  // ---------------------------------------------------------------------------------------------------------------
  // Tools, brush, shapes, layers

  late SketchTool _tool;
  BrushSettings _brush = const BrushSettings();
  ShapeSettings _shape = const ShapeSettings();
  String _activeLayerId = 'layer-1';

  SketchTool get tool => _tool;
  BrushSettings get brush => _brush;
  ShapeSettings get shape => _shape;
  String get activeLayerId => _activeLayerId;

  set tool(SketchTool t) {
    if (isEditingText) commitTextEdit();
    if (_gesture != _Gesture.none) cancelGesture();
    _tool = t;
    if (t != SketchTool.select) _selection.clear();
    _selectionChanged();
    notifyListeners();
  }

  set brush(BrushSettings b) {
    _brush = b;
    notifyListeners();
  }

  set shape(ShapeSettings s) {
    _shape = s;
    notifyListeners();
  }

  set activeLayerId(String id) {
    if (scene.layerById(id) == null) return;
    _activeLayerId = id;
    _selectionChanged();
    notifyListeners();
  }

  void setLayerVisible(String id, bool visible) => _apply(se.UpdateLayer(id, visible: visible));
  void setLayerLocked(String id, bool locked) {
    _apply(se.UpdateLayer(id, locked: locked));
    if (locked) {
      _selection.removeWhere((e) => _layerOf(e) == id);
      _selectionChanged();
    }
  }

  void addLayer() {
    final id = newId('layer');
    _apply(se.AddLayer(se.Layer(id: id, name: localizations.defaultLayerName(scene.layers.length + 1))));
    _activeLayerId = id;
    notifyListeners();
  }

  String? _layerOf(String elementId) {
    var p = scene.placementOf(elementId);
    while (p != null && !p.isLayer) {
      p = scene.placementOf(p.containerId);
    }
    return p?.containerId;
  }

  // ---------------------------------------------------------------------------------------------------------------
  // Selection and object commands

  final Set<String> _selection = {};
  Set<String> get selection => Set.unmodifiable(_selection);

  /// The ids that can be transformed: selected, existing and not locked.
  List<String> get _editable => [
        for (final id in _selection)
          if (scene.element(id) case final e? when !e.locked) id
      ];

  /// Document bounds of the selection, or null.
  se.Rect? get selectionBounds => se.Rect.unionAll([
        for (final id in _selection)
          if (scene.documentBounds(id) case final b?) b
      ]);

  /// Handle geometry for the current selection in document space, or null when nothing editable is selected.
  SelectionFrame? get selectionFrame {
    final edit = _connectorEdit;
    if (edit != null) return SelectionFrame.forConnector(edit);
    return SelectionFrame.of(_preview ?? scene, _editable);
  }

  se.ConnectorElement? _connectorEdit;

  /// While a connector's end or route is being dragged: the edited connector, drawn in place of the scene's one. The
  /// scene itself does not change until the gesture ends.
  se.Element? Function(String id)? get elementOverride {
    final edit = _connectorEdit;
    if (edit == null) return null;
    return (id) => id == edit.id ? edit : null;
  }

  void selectAll() {
    _selection
      ..clear()
      ..addAll(se.SceneHitTester(scene).idsInRect(const se.Rect(-1e12, -1e12, 1e12, 1e12)));
    _selectionChanged();
    notifyListeners();
  }

  void select(Iterable<String> ids) {
    _selection
      ..clear()
      ..addAll(ids.where((id) => scene.element(id) != null));
    _selectionChanged();
    notifyListeners();
  }

  void clearSelection() {
    if (_selection.isEmpty) return;
    _selection.clear();
    _selectionChanged();
    notifyListeners();
  }

  void deleteSelection() {
    if (_selection.isEmpty) return;
    _apply(se.Edits.remove(scene, _selection.toList()));
    _selection.clear();
    _selectionChanged();
  }

  void duplicateSelection() {
    final ids = _editable;
    if (ids.isEmpty) return;
    final off = 16 / _view.scale;
    try {
      // A duplicated frame brings copies of its members (ADR-0014).
      final (op, created) = se.Frames.duplicate(scene, ids, () => newId('copy'), dx: off, dy: off);
      if (_apply(op)) select(created);
    } on se.OperationRejected catch (e) {
      _notice(EditorNotice.rejected(e));
    }
  }

  void zOrder(se.ZOrder how) {
    final ids = _editable;
    if (ids.isEmpty) return;
    // Move in an order that keeps the selection's relative order: from the top when raising, from the bottom when lowering.
    final order = paintOrder(scene).map((e) => e.element.id).toList();
    ids.sort((a, b) => order.indexOf(a).compareTo(order.indexOf(b)));
    final seq = (how == se.ZOrder.toFront || how == se.ZOrder.backward) ? ids : ids.reversed.toList();
    history.begin('Reorder');
    try {
      for (final id in seq) {
        history.apply(se.Edits.zOrder(scene, id, how));
      }
      history.end();
    } on se.OperationRejected catch (e) {
      history.rollback();
      _notice(EditorNotice.rejected(e));
    }
    _selectionChanged();
    _bumpScene();
  }

  void align(se.AlignMode mode) => _applyOrNotice(() => se.Transforms.align(scene, _editable, mode));
  void distribute({required bool horizontal}) => _applyOrNotice(() => se.Transforms.distribute(scene, _editable, horizontal: horizontal));

  void _applyOrNotice(se.Operation Function() build) {
    try {
      _apply(build());
    } on se.OperationRejected catch (e) {
      _notice(EditorNotice.rejected(e));
    }
  }

  // ---------------------------------------------------------------------------------------------------------------
  // History

  bool get canUndo => history.canUndo && _gesture == _Gesture.none && !isEditingText;
  bool get canRedo => history.canRedo && _gesture == _Gesture.none && !isEditingText;

  void undo() {
    if (!canUndo) return;
    history.undo();
    _selection.removeWhere((id) => scene.element(id) == null);
    _selectionChanged();
    _bumpScene();
  }

  void redo() {
    if (!canRedo) return;
    history.redo();
    _selection.removeWhere((id) => scene.element(id) == null);
    _selectionChanged();
    _bumpScene();
  }

  /// Applies an operation, turning a rejection into a notice instead of an exception.
  bool _apply(se.Operation op) {
    try {
      history.apply(op);
      _bumpScene();
      return true;
    } on se.OperationRejected catch (e) {
      _notice(EditorNotice.rejected(e));
      return false;
    }
  }

  // ---------------------------------------------------------------------------------------------------------------
  // Pointer handling

  se.ArbitrationConfig _arbitration;
  late se.PointerArbiter _arbiter;
  se.ArbitrationConfig get arbitration => _arbitration;
  set arbitration(se.ArbitrationConfig c) {
    cancelGesture();
    _arbitration = c;
    _rebuildArbiter();
    notifyListeners();
  }

  /// The configuration the arbiter really runs with: the host's, plus the mode policy. In whiteboard mode a single
  /// finger interacts with objects (select, move, resize, pan the empty canvas) and never draws; in sketch mode it only
  /// pans and zooms. The pen and the mouse are the same in both modes. All of it is provisional until tested on devices.
  se.ArbitrationConfig get effectiveArbitration => _arbitration.copyWith(touchInteracts: _mode == EditorMode.whiteboard);

  void _rebuildArbiter() {
    final seen = _arbiter.penSeen;
    _arbiter = se.PointerArbiter(effectiveArbitration)..penSeen = seen;
  }

  bool get penSeen => _arbiter.penSeen;

  /// Shift (from the keyboard): squares, 45 degree lines, proportional resize, 15 degree rotation steps.
  bool constrain = false;

  _Gesture _gesture = _Gesture.none;
  se.StrokeRecorder? _recorder;
  (double, double)? _lastDoc;
  (double, double)? _gestureStartDoc;
  se.Rect? _marquee;
  double _dragDx = 0, _dragDy = 0;
  Set<String> _dragIds = {};
  se.Scene? _preview;
  se.Operation? _previewOp;
  HandleHit? _handle;
  SelectionFrame? _handleFrame;
  se.ShapeElement? _creating;
  // A press on the select tool that has not moved far enough to be a drag yet (see [_beginSelect]).
  String? _pendingId; // the topmost eligible object under the press, if any
  bool _pendingWasSelected = false;
  (double, double)? _pressScreen; // screen position of the press, logical pixels
  double _pressSlop = 4;
  bool _tapClears = false; // a finger press on empty canvas that pans; a tap without movement clears the selection
  Set<String> _marqueeBase = {};

  /// Pointer movement, in logical screen pixels, before a press becomes a drag. PROVISIONAL: a policy choice, not
  /// calibrated on any device; touch and stylus allow more jitter than a mouse.
  static const double mouseDragSlop = 4, stylusDragSlop = 6, touchDragSlop = 10;

  /// Distance, in logical screen pixels, within which an object counts as under the pointer. PROVISIONAL.
  static const double mouseHitRadius = 6, stylusHitRadius = 8, touchHitRadius = 12;

  static double dragSlopFor(se.InputKind k) => switch (k) { se.InputKind.touch => touchDragSlop, se.InputKind.stylus || se.InputKind.invertedStylus => stylusDragSlop, _ => mouseDragSlop };
  static double hitRadiusFor(se.InputKind k) => switch (k) { se.InputKind.touch => touchHitRadius, se.InputKind.stylus || se.InputKind.invertedStylus => stylusHitRadius, _ => mouseHitRadius };

  /// Additive selection (Shift, Ctrl or Command held, set by the canvas): a press adds the object to the selection, or
  /// removes it again on a tap if it was already selected; a box adds to the selection. Never discards it.
  bool additive = false;

  /// Document-space samples of the stroke being drawn (empty when none).
  List<se.StrokeSample> get liveSamples => _gesture == _Gesture.drawing ? (_recorder?.documentSamples ?? const []) : const [];
  se.Rect? get marquee => _marquee;
  bool get dragging => _gesture == _Gesture.dragging;
  (double, double) get dragOffset => (_dragDx, _dragDy);

  /// The shape being created, drawn in the overlay until the gesture ends.
  se.ShapeElement? get creatingShape => _creating;

  /// What the committed layer shows: the preview during a resize or rotate, otherwise the scene.
  se.Scene get committedScene => _preview ?? scene;

  /// Temporary transform of dragged elements, applied while drawing (no scene change until the drag ends).
  se.Affine? Function(String id)? get dragTransform {
    if (_gesture != _Gesture.dragging || _dragIds.isEmpty) return null;
    final off = se.Affine.translation(_dragDx, _dragDy);
    final ids = _dragIds;
    return (id) => ids.contains(id) ? off : null;
  }

  /// The latest decision made by the arbiter, for diagnostics.
  String lastInputDecision = '';

  void handlePointer(se.PointerSample s) {
    if (_routeWhileEditing(s)) return;
    for (final a in _arbiter.handle(s)) {
      lastInputDecision = a.toString();
      switch (a.type) {
        case se.ActionType.drawBegin:
          _begin(s, a.erase, interact: a.interact);
        case se.ActionType.drawSample:
          _move(s);
        case se.ActionType.drawEnd:
          _end(s);
        case se.ActionType.drawCancel:
          cancelGesture();
        case se.ActionType.pan:
          _gesture = _gesture == _Gesture.none ? _Gesture.panning : _gesture;
          _view = _view.panned(a.dx, a.dy);
          _bumpView(idle: false);
        case se.ActionType.pinch:
          _gesture = _gesture == _Gesture.none ? _Gesture.panning : _gesture;
          _view = _view.zoomedByAt(a.x, a.y, a.scale).panned(a.dx, a.dy);
          _bumpView(idle: false);
        case se.ActionType.gestureEnd:
          if (_gesture == _Gesture.panning) {
            _gesture = _Gesture.none;
            _bumpView(idle: true);
          }
        case se.ActionType.contextMenu:
          onContextMenu?.call(a.x, a.y);
        case se.ActionType.ignore:
          break;
      }
    }
  }

  /// Called with screen coordinates when the arbiter reports a context-menu request (secondary mouse button).
  void Function(double x, double y)? onContextMenu;

  EditorNotice? _drawableLayerProblem() {
    final l = scene.layerById(_activeLayerId);
    if (l == null) return const EditorNotice(EditorNoticeCode.activeLayerMissing, isError: true);
    if (l.locked) return EditorNotice(EditorNoticeCode.layerLocked, isError: true, args: {'layer': l.name});
    if (!l.visible) return EditorNotice(EditorNoticeCode.layerHidden, isError: true, args: {'layer': l.name});
    return null;
  }

  double _strokeScale = 1;
  (double, double)? _panLast;

  /// The view scale the current stroke started at (its width is fixed then).
  double get liveStrokeScale => _gesture == _Gesture.drawing ? _strokeScale : _view.scale;

  /// The tool a finger uses in whiteboard mode: the creation tools and pan when chosen explicitly, otherwise select (a finger never inks or erases).
  SketchTool get _fingerTool => switch (_tool) { SketchTool.shape || SketchTool.text || SketchTool.sticky || SketchTool.frame || SketchTool.connector || SketchTool.pan => _tool, _ => SketchTool.select };

  void _begin(se.PointerSample s, bool invertedPen, {bool interact = false}) {
    final doc = _view.toDocument(s.x, s.y);
    _lastDoc = doc;
    _gestureStartDoc = doc;
    final tool = invertedPen ? SketchTool.eraser : (interact ? _fingerTool : _tool);
    switch (tool) {
      case SketchTool.pen:
        final problem = _drawableLayerProblem();
        if (problem != null) {
          _notice(problem);
          _gesture = _Gesture.none;
          return;
        }
        _gesture = _Gesture.drawing;
        _recorder = se.StrokeRecorder(_view.toDocument)..add(s);
        _strokeScale = _view.scale;
        _bumpLive();
      case SketchTool.shape:
        final problem = _drawableLayerProblem();
        if (problem != null) {
          _notice(problem);
          _gesture = _Gesture.none;
          return;
        }
        _gesture = _Gesture.creatingShape;
        _strokeScale = _view.scale;
        _creating = _shapeAt(doc);
        _bumpOverlay();
      case SketchTool.frame:
        final problem = _drawableLayerProblem();
        if (problem != null) {
          _notice(problem);
          _gesture = _Gesture.none;
          return;
        }
        _gesture = _Gesture.creatingFrame;
        _creatingFrame = _frameBox(doc);
        _bumpOverlay();
      case SketchTool.connector:
        final problem = _drawableLayerProblem();
        if (problem != null) {
          _notice(problem);
          _gesture = _Gesture.none;
          return;
        }
        _gesture = _Gesture.creatingConnector;
        _strokeScale = _view.scale;
        _pressScreen = (s.x, s.y);
        _connStart = _endAt(doc, se.Frame.origin);
        _creatingConnector = _connectorTo(doc);
        _bumpOverlay();
      case SketchTool.text:
      case SketchTool.sticky:
        final problem = _drawableLayerProblem();
        if (problem != null) {
          _notice(problem);
          _gesture = _Gesture.none;
          return;
        }
        _gesture = _Gesture.creatingText;
      case SketchTool.eraser:
        _gesture = _Gesture.erasing;
        history.begin('Erase');
        _eraseAt(doc, doc);
      case SketchTool.select:
        _beginSelect(s, doc, interact: interact);
      case SketchTool.pan:
        _gesture = _Gesture.panning;
        _panLast = (s.x, s.y);
    }
  }

  /// Select tool, pointer down. Hit-test first:
  ///
  /// 1. A handle of the current selection: resize or rotate.
  /// 2. The topmost eligible object under the pointer (z-order, visible and unlocked layers, rotation and zoom are
  ///    handled by the hit tester): it becomes the *pending target*. Nothing is selected or moved yet. Past the movement
  ///    threshold ([dragSlopFor]) the gesture becomes a drag of that object (or of the current selection, if the target
  ///    was already part of it), in the same gesture. Released before that, it is a tap: the target is selected.
  /// 3. Empty canvas inside the selection's bounds: dragging moves the selection; a tap clears it. The union box never
  ///    takes a press away from an object that is actually under the pointer.
  /// 4. Other empty canvas: a box selection (mouse, pen), or a pan for a finger in whiteboard mode (a tap clears).
  ///
  /// With [additive], the selection is never discarded: a press on an unselected object adds it, a tap on a selected
  /// one removes it, a box adds to it.
  void _beginSelect(se.PointerSample s, (double, double) doc, {required bool interact}) {
    final kind = s.kind;
    final frame = selectionFrame;
    final hit = frame?.hitHandle(_view, s.x, s.y, touch: kind == se.InputKind.touch || kind == se.InputKind.stylus, viewport: _viewport);
    if (hit != null && frame != null) {
      if (frame.isConnector && hit.isRouteHandle && _isDoubleTap(frame.ids.single, s)) {
        // A double tap on a waypoint removes it; elsewhere on the connector it edits the label.
        _gesture = _Gesture.none;
        if (hit.waypoint case final w?) {
          removeWaypoint(w);
        } else {
          beginTextEdit(frame.ids.single);
        }
        return;
      }
      _handle = hit;
      _handleFrame = frame;
      _gesture = hit.isRotation ? _Gesture.rotating : _Gesture.resizing;
      _preview = null;
      _scheduleCapture(now: true);
      _bumpScene(keepCache: true);
      return;
    }
    final id = se.SceneHitTester(scene).hitPoint(doc.$1, doc.$2, radius: hitRadiusFor(kind) / _view.scale);
    if (id != null && _isDoubleTap(id, s)) {
      // Double tap on a text box or sticky note: edit its text.
      _gesture = _Gesture.none;
      beginTextEdit(id);
      return;
    }
    _pressScreen = (s.x, s.y);
    _pressSlop = dragSlopFor(kind);
    _pendingId = id;
    _pendingWasSelected = id != null && _selection.contains(id);
    _tapClears = false;
    if (id != null) {
      if (additive && !_pendingWasSelected) {
        _selection.add(id);
        _selectionChanged(urgent: true);
      }
      _gesture = _Gesture.pressing;
    } else if (frame != null && frame.contains(doc.$1, doc.$2, tolerance: 4 / _view.scale)) {
      _gesture = _Gesture.pressing;
    } else if (interact) {
      _gesture = _Gesture.panning;
      _panLast = (s.x, s.y);
      _tapClears = true;
    } else {
      _marqueeBase = additive ? Set.of(_selection) : {};
      if (!additive && _selection.isNotEmpty) {
        _selection.clear();
        _selectionChanged();
      }
      _gesture = _Gesture.marquee;
      _marquee = se.Rect(doc.$1, doc.$2, doc.$1, doc.$2);
    }
    // The cache must hold the object that is about to move in its live range before the first drag frame. Starting the
    // capture now, while the press is still pending, uses the time the pointer needs to cross the threshold.
    if (_gesture == _Gesture.pressing) _scheduleCapture(now: true);
    _bumpOverlay();
    notifyListeners();
  }

  /// The pending press crossed the movement threshold: it is a drag. An unselected target replaces the selection (an
  /// additive press already added it), and the drag starts at once, measured from the press point so nothing jumps.
  void _beginPressDrag((double, double) doc) {
    final id = _pendingId;
    if (id != null && !_selection.contains(id)) {
      _selection
        ..clear()
        ..add(id);
      _selectionChanged(urgent: true);
    }
    _clearPending();
    // Moving a frame moves its members in the same step (ADR-0014); locked members stay.
    _dragIds = {for (final id in se.Frames.withMembers(scene, _editable)) if (scene.element(id) case final e? when !e.locked) id};
    if (_dragIds.isEmpty) {
      _gesture = _Gesture.none;
      return;
    }
    _gesture = _Gesture.dragging;
    final st = _gestureStartDoc!;
    _dragDx = doc.$1 - st.$1;
    _dragDy = doc.$2 - st.$2;
    _scheduleCapture(now: true);
    _bumpScene(keepCache: true);
    _bumpOverlay();
    notifyListeners();
  }

  /// A press on the select tool ended without becoming a drag.
  void _finishPress() {
    final id = _pendingId;
    if (id != null) {
      if (additive) {
        if (_pendingWasSelected) _selection.remove(id);
      } else if (!(_selection.length == 1 && _selection.contains(id))) {
        _selection
          ..clear()
          ..add(id);
      }
    } else if (!additive && _selection.isNotEmpty) {
      _selection.clear();
    }
    _clearPending();
    _selectionChanged();
    notifyListeners();
  }

  void _clearPending() {
    _pendingId = null;
    _pendingWasSelected = false;
    _pressScreen = null;
  }
  se.Rect? _creatingFrame;

  /// The frame being drawn with the frame tool (document box), shown by the overlay.
  se.Rect? get creatingFrame => _creatingFrame;

  se.Rect _frameBox((double, double) cur) {
    final st = _gestureStartDoc!;
    return se.Rect(math.min(st.$1, cur.$1), math.min(st.$2, cur.$2), math.max(st.$1, cur.$1), math.max(st.$2, cur.$2));
  }

  String _nextFrameTitle() => localizations.defaultFrameTitle(scene.elements.values.whereType<se.FrameElement>().length + 1);

  bool _applyOrNoticeOk(se.Operation Function() build) {
    try {
      return _apply(build());
    } on se.OperationRejected catch (e) {
      _notice(EditorNotice.rejected(e));
      return false;
    }
  }

  /// The single frame among the selection, if exactly one is selected.
  se.FrameElement? get _selectedFrame {
    final fs = [for (final id in _editable) if (scene.element(id) case final se.FrameElement f) f];
    return fs.length == 1 ? fs.single : null;
  }

  /// True when the selection can be framed or added to a frame (some top-level non-frame elements are selected).
  bool get canFrameSelection => _editable.any((id) => scene.element(id) is! se.FrameElement);

  /// New frame around the selected elements, which become its members (one undo step). The frame is selected.
  void frameSelection() {
    final ids = [for (final id in _editable) if (scene.element(id) is! se.FrameElement) id];
    if (ids.isEmpty) return;
    final id = newId('frame');
    final layer = _layerOf(ids.first) ?? _activeLayerId;
    if (_applyOrNoticeOk(() => se.Frames.createFromSelection(scene, id, ids, layer, title: _nextFrameTitle()))) select([id]);
  }

  /// With one frame and other elements selected: the others join that frame.
  void addSelectionToFrame() {
    final f = _selectedFrame;
    if (f == null) {
      _notice(const EditorNotice(EditorNoticeCode.selectOneFrame, isError: true));
      return;
    }
    final others = [for (final id in _editable) if (id != f.id) id];
    if (others.isEmpty) return;
    _applyOrNoticeOk(() => se.Frames.addMembers(scene, f.id, others));
    notifyListeners();
  }

  /// The selected elements leave their frames (nothing moves).
  void removeSelectionFromFrame() {
    final ids = [for (final id in _editable) if (scene.element(id) is! se.FrameElement) id];
    if (ids.isEmpty) return;
    _applyOrNoticeOk(() => se.Frames.removeMembers(scene, ids));
    notifyListeners();
  }

  /// Deletes the selected frames together with their members (plain delete keeps the members).
  void deleteFramesWithContents() {
    final fs = [for (final id in _editable) if (scene.element(id) is se.FrameElement) id];
    if (fs.isEmpty) return;
    if (_applyOrNoticeOk(() => se.Frames.deleteWithContents(scene, fs))) {
      _selection.clear();
      _selectionChanged();
    }
  }

  /// The frame that lists [id], for the tool bar and diagnostics.
  se.FrameElement? frameOf(String id) => se.Frames.frameOf(scene, id);

  se.ShapeElement _shapeAt((double, double) cur) {
    final st = _gestureStartDoc!;
    return se.shapeFromDrag(
      'shape-preview',
      _shape.kind,
      st.$1,
      st.$2,
      cur.$1,
      cur.$2,
      constrain: constrain,
      fill: _shape.fillColor(_brush.color),
      stroke: _brush.color,
      strokeWidth: math.max(0.5, _brush.width / _strokeScale),
      polygonSides: _shape.polygonSides,
    );
  }

  void _move(se.PointerSample s) {
    final doc = _view.toDocument(s.x, s.y);
    switch (_gesture) {
      case _Gesture.drawing:
        _recorder?.add(s);
        _bumpLive();
      case _Gesture.creatingShape:
        _creating = _shapeAt(doc);
        _bumpOverlay();
      case _Gesture.creatingText:
        break;
      case _Gesture.creatingFrame:
        _creatingFrame = _frameBox(doc);
        _bumpOverlay();
      case _Gesture.creatingConnector:
        _creatingConnector = _connectorTo(doc);
        _bumpOverlay();
      case _Gesture.erasing:
        _eraseAt(_lastDoc ?? doc, doc);
      case _Gesture.marquee:
        final st = _gestureStartDoc!;
        _marquee = se.Rect(math.min(st.$1, doc.$1), math.min(st.$2, doc.$2), math.max(st.$1, doc.$1), math.max(st.$2, doc.$2));
        _bumpOverlay();
      case _Gesture.pressing:
        final p = _pressScreen!;
        final dx = s.x - p.$1, dy = s.y - p.$2;
        if (dx * dx + dy * dy >= _pressSlop * _pressSlop) _beginPressDrag(doc);
      case _Gesture.dragging:
        final st = _gestureStartDoc!;
        _dragDx = doc.$1 - st.$1;
        _dragDy = doc.$2 - st.$2;
        _bumpScene(keepCache: true);
        _bumpOverlay();
      case _Gesture.resizing:
      case _Gesture.rotating:
        _updateTransformPreview(doc);
      case _Gesture.panning:
        final press = _pressScreen;
        if (_tapClears && press != null && (s.x - press.$1) * (s.x - press.$1) + (s.y - press.$2) * (s.y - press.$2) >= _pressSlop * _pressSlop) _tapClears = false;
        final last = _panLast;
        if (last != null) {
          _view = _view.panned(s.x - last.$1, s.y - last.$2);
          _bumpView(idle: false);
        }
        _panLast = (s.x, s.y);
      case _Gesture.none:
        break;
    }
    _lastDoc = doc;
  }

  void _updateTransformPreview((double, double) doc) {
    final f = _handleFrame, h = _handle;
    if (f == null || h == null) return;
    try {
      final op = _gesture == _Gesture.rotating
          ? f.rotateOp(scene, h, _gestureStartDoc!, doc, snap: constrain)
          : f.isConnector
              // An end goes where the pointer is (that decides what it attaches to); a waypoint follows the pointer's travel.
              ? f.connectorOp(h, h.isEndpoint ? doc : _grabbed(f, h, doc), (d, c) => _endAt(d, c.frame))
              : h.isEndpoint
              ? f.endpointOp(scene, h, _grabbed(f, h, doc), snap: constrain)
              : f.resizeOp(scene, h, _grabbed(f, h, doc), proportional: _keepsAspect(f) ? !constrain : constrain);
      if (f.isConnector) {
        // Connector edits are previewed without building a new scene: the edited connector is drawn in place of the
        // scene's one (elementOverride), so nothing is copied or re-resolved per pointer move and the cache state
        // stays valid. The single operation is applied when the gesture ends.
        _previewOp = op;
        _connectorEdit = op is se.ReplaceElement ? op.element as se.ConnectorElement : null;
      } else {
        final fitted = op == null ? null : _refitText(op, h, f.oriented);
        _previewOp = fitted;
        _preview = fitted?.apply(scene).scene;
      }
    } on se.OperationRejected {
      // e.g. the box would flip: keep the last valid preview
    }
    _bumpScene(keepCache: true);
    _bumpOverlay();
  }

  /// A single image keeps its aspect ratio on a corner unless Shift is held (other objects: the reverse).
  bool _keepsAspect(SelectionFrame f) => f.oriented && scene.element(f.ids.single) is se.ImageElement;

  /// Where the handle should be: its start position moved by the pointer's travel. A touch that grabbed the handle a few
  /// pixels off its centre therefore does not make the box jump to the finger.
  (double, double) _grabbed(SelectionFrame f, HandleHit h, (double, double) doc) {
    final (hx, hy) = f.handlePoint(h);
    final st = _gestureStartDoc!;
    return (hx + doc.$1 - st.$1, hy + doc.$2 - st.$2);
  }

  void _end(se.PointerSample s) {
    switch (_gesture) {
      case _Gesture.drawing:
        _recorder?.add(s);
        final el = _recorder?.build(elementId: newId('ink'), brush: _brush.toBrush(_strokeScale), color: _brush.color, opacity: _brush.effectiveOpacity);
        _recorder = null;
        _gesture = _Gesture.none;
        if (el != null) _apply(se.Edits.add(_activeLayerId, el));
        _bumpLive();
      case _Gesture.creatingShape:
        final doc = _view.toDocument(s.x, s.y);
        final shape = _shapeAt(doc);
        _creating = null;
        _gesture = _Gesture.none;
        final b = se.geometryBox(shape); // without stroke width, so a click with a thick stroke is still tiny
        final tiny = b == null || (b.width * _view.scale < 4 && b.height * _view.scale < 4);
        if (!tiny) {
          final id = newId('shape');
          final created = se.ShapeElement(
            id: id,
            kind: shape.kind,
            width: shape.width,
            height: shape.height,
            cornerRadius: shape.cornerRadius,
            points: shape.points,
            fill: shape.fill,
            stroke: shape.stroke,
            strokeWidth: shape.strokeWidth,
            frame: shape.frame,
          );
          if (_apply(se.Edits.add(_activeLayerId, created)) && _mode == EditorMode.whiteboard) {
            // In whiteboard mode a new shape is selected so it can be adjusted at once.
            _tool = SketchTool.select;
            select([id]);
          }
        }
        _bumpOverlay();
      case _Gesture.creatingText:
        _gesture = _Gesture.none;
        _finishTextTap(s);
      case _Gesture.creatingFrame:
        _gesture = _Gesture.none;
        final box = _frameBox(_view.toDocument(s.x, s.y));
        _creatingFrame = null;
        if (box.width * _view.scale >= 12 && box.height * _view.scale >= 12) {
          final id = newId('frame');
          // An empty frame: membership is explicit (ADR-0014), so nothing joins it by being inside.
          if (_applyOrNoticeOk(() => se.Frames.create(scene, id, box, _activeLayerId, title: _nextFrameTitle())) && _mode == EditorMode.whiteboard) {
            _tool = SketchTool.select;
            select([id]);
          }
        }
        _bumpOverlay();
      case _Gesture.creatingConnector:
        _gesture = _Gesture.none;
        _finishConnector(s);
      case _Gesture.erasing:
        _gesture = _Gesture.none;
        history.end();
        _bumpScene();
      case _Gesture.marquee:
        final m = _marquee;
        _gesture = _Gesture.none;
        _marquee = null;
        if (m != null) {
          _selection
            ..clear()
            ..addAll(_marqueeBase)
            ..addAll(se.SceneHitTester(scene).idsInRect(m));
          _selectionChanged();
        }
        _bumpOverlay();
        notifyListeners();
      case _Gesture.pressing:
        _gesture = _Gesture.none;
        _finishPress();
      case _Gesture.dragging:
        _gesture = _Gesture.none;
        final ids = _dragIds.toList();
        _dragIds = {};
        final moved = _dragDx != 0 || _dragDy != 0;
        final dx = _dragDx, dy = _dragDy;
        _dragDx = 0;
        _dragDy = 0;
        if (moved && ids.isNotEmpty) {
          _apply(se.Edits.translate(scene, ids, dx, dy));
        } else {
          _bumpScene();
        }
        _bumpOverlay();
      case _Gesture.resizing:
      case _Gesture.rotating:
        _gesture = _Gesture.none;
        final op = _previewOp;
        _preview = null;
        _previewOp = null;
        _handle = null;
        _handleFrame = null;
        _connectTarget = null;
        _connectorEdit = null;
        if (op != null) {
          _apply(op);
        } else {
          _bumpScene();
        }
        _bumpOverlay();
      case _Gesture.panning:
        _gesture = _Gesture.none;
        _panLast = null;
        final tap = _tapClears;
        _tapClears = false;
        _clearPending();
        if (tap && _selection.isNotEmpty) {
          _selection.clear();
          _selectionChanged();
          notifyListeners();
        }
        _bumpView(idle: true);
      case _Gesture.none:
        break;
    }
  }

  void _eraseAt((double, double) a, (double, double) b) {
    final hits = se.SceneHitTester(scene).strokesAlongSegment(a.$1, a.$2, b.$1, b.$2, 8 / _view.scale);
    if (hits.isEmpty) return;
    try {
      history.apply(se.Edits.remove(scene, hits));
      _selection.removeAll(hits);
      _bumpScene();
    } on se.OperationRejected catch (e) {
      _notice(EditorNotice.rejected(e));
    }
  }

  /// Abandons whatever gesture is running: a stroke in progress is discarded, an erase is rolled back, a drag, resize,
  /// rotate or shape creation returns to where it was.
  void cancelGesture() {
    if (_gesture == _Gesture.erasing) history.rollback();
    _recorder = null;
    _marquee = null;
    _creating = null;
    _creatingFrame = null;
    _creatingConnector = null;
    _connStart = null;
    _connectTarget = null;
    _connectorEdit = null;
    _preview = null;
    _previewOp = null;
    _handle = null;
    _handleFrame = null;
    _dragIds = {};
    _dragDx = 0;
    _dragDy = 0;
    _tapClears = false;
    _clearPending();
    _gesture = _Gesture.none;
    _bumpScene();
    _bumpLive();
    _bumpOverlay();
  }

  // ---------------------------------------------------------------------------------------------------------------
  // Connectors (ADR-0015)

  ConnectorSettings _connector = const ConnectorSettings();

  /// Defaults for new connectors.
  ConnectorSettings get connectorSettings => _connector;

  /// Changes the defaults for new connectors and, in one undo step, the selected connectors.
  void setConnectorStyle({se.ConnectorRouting? routing, se.ArrowHead? startArrow, se.ArrowHead? endArrow, se.LineDash? dash}) {
    _connector = _connector.copyWith(routing: routing, startArrow: startArrow, endArrow: endArrow, dash: dash);
    final ops = [
      for (final id in _editable)
        if (scene.element(id) case final se.ConnectorElement c) se.ReplaceElement(c.copyWith(routing: routing, startArrow: startArrow, endArrow: endArrow, dash: dash), opLabel: 'Connector style')
    ];
    if (ops.isNotEmpty) _apply(se.Batch('Connector style', ops));
    notifyListeners();
  }

  /// The style of the first selected connector, or null when no connector is selected.
  ConnectorSettings? get selectedConnectorStyle {
    for (final id in _selection) {
      if (scene.element(id) case final se.ConnectorElement c) return ConnectorSettings(routing: c.routing, startArrow: c.startArrow, endArrow: c.endArrow, dash: c.dash);
    }
    return null;
  }

  /// Removes the waypoints of the selected connectors (one undo step).
  void clearWaypoints() {
    final ops = [
      for (final id in _editable)
        if (scene.element(id) case final se.ConnectorElement c when c.waypoints.isNotEmpty) se.ReplaceElement(c.copyWith(waypoints: const []), opLabel: 'Clear waypoints')
    ];
    if (ops.isNotEmpty) _apply(se.Batch('Clear waypoints', ops));
  }

  /// Removes waypoint [index] of the single selected connector.
  void removeWaypoint(int index) {
    final ids = _editable;
    if (ids.length != 1) return;
    final c = scene.element(ids.single);
    if (c is! se.ConnectorElement || index < 0 || 2 * index + 1 >= c.waypoints.length) return;
    _apply(se.ReplaceElement(c.copyWith(waypoints: List.of(c.waypoints)..removeRange(2 * index, 2 * index + 2)), opLabel: 'Remove waypoint'));
  }

  se.ConnectorEnd? _connStart;
  se.ConnectorElement? _creatingConnector;

  /// The connector being drawn with the connector tool, shown by the overlay until the gesture ends.
  se.ConnectorElement? get creatingConnector => _creatingConnector;

  String? _connectTarget;

  /// The object a connector end would attach to at the pointer (while drawing a connector or moving one of its ends).
  String? get connectTarget => _connectTarget;

  /// Screen distance in logical pixels within which an end snaps to a side midpoint. PROVISIONAL.
  static const double anchorSnap = 12;

  /// The end for the pointer at [doc]: attached to the object under it (at a side midpoint within [anchorSnap] screen
  /// pixels, otherwise at the boundary point towards the pointer), or free. Free ends are local to [frame].
  se.ConnectorEnd _endAt((double, double) doc, se.Frame frame) {
    // Indexed: one point query per pointer move against a scene that does not change during the gesture.
    final target = se.Connectors.targetAtIndexed(scene, doc.$1, doc.$2, tolerance: 4 / _view.scale);
    _connectTarget = target;
    if (target != null) {
      var (u, v) = se.Connectors.anchorToward(scene, target, doc.$1, doc.$2);
      final (px, py) = _view.toScreen(doc.$1, doc.$2);
      var best = anchorSnap * anchorSnap;
      for (final (mu, mv) in se.Connectors.sideMidpoints) {
        final r = se.Connectors.resolveAnchor(scene, target, mu, mv)!;
        final (sx, sy) = _view.toScreen(r.x, r.y);
        final d = (sx - px) * (sx - px) + (sy - py) * (sy - py);
        if (d <= best) {
          best = d;
          (u, v) = (mu, mv);
        }
      }
      return se.Connectors.attach(scene, target, u, v);
    }
    final (lx, ly) = (frame.toAffine().invert() ?? se.Affine.identity).apply(doc.$1, doc.$2);
    return se.FreeEnd(lx, ly);
  }

  se.ConnectorElement _connectorTo((double, double) cur) => se.ConnectorElement(
        id: 'connector-preview',
        start: _connStart!,
        end: _endAt(cur, se.Frame.origin),
        routing: _connector.routing,
        startArrow: _connector.startArrow,
        endArrow: _connector.endArrow,
        dash: _connector.dash,
        stroke: _brush.color,
        strokeWidth: math.max(0.5, _brush.width / _strokeScale),
      );

  void _finishConnector(se.PointerSample s) {
    final c = _connectorTo(_view.toDocument(s.x, s.y));
    final p = _pressScreen;
    _creatingConnector = null;
    _connStart = null;
    _connectTarget = null;
    _pressScreen = null;
    final moved = p != null && (s.x - p.$1) * (s.x - p.$1) + (s.y - p.$2) * (s.y - p.$2) >= 8 * 8;
    if (moved && c.endPoint(c.start) != c.endPoint(c.end)) {
      final id = newId('connector');
      // Just above the higher of the objects it connects (ADR-0015); nothing else changes place.
      if (_applyOrNoticeOk(() => se.Connectors.create(scene, c.copyWith(id: id), layerId: _activeLayerId)) && _mode == EditorMode.whiteboard) {
        _tool = SketchTool.select;
        select([id]);
      }
    }
    _bumpOverlay();
  }

  // ---------------------------------------------------------------------------------------------------------------
  // Text boxes and sticky notes (ADR-0012)
  //
  // An editing session shows a preview scene with the element as typed; nothing reaches the history until the session
  // ends, and then exactly one operation does (add, replace or remove). The text field itself lives in the canvas
  // widget; it reports every change through [updateEditingText].

  TextSettings _textSettings = const TextSettings();
  TextSettings get textSettings => _textSettings;
  set textSettings(TextSettings s) {
    _textSettings = s;
    notifyListeners();
  }

  se.Element? _editEl;
  se.Element? _editOriginal;
  bool _editIsNew = false;
  int _editSession = 0;
  final Set<int> _editorPointers = {}, _swallowed = {};
  (String, int, double, double)? _lastTap;

  bool get isEditingText => _editEl != null;

  /// The element being edited, with the text typed so far (not yet in the scene's history).
  se.Element? get editingElement => _editEl;

  /// Changes whenever a new editing session starts, so a text field knows to reset.
  int get editingSession => _editSession;

  /// The text of the field being edited: the body of a sticky note, the whole text of a text box.
  String get editingText => switch (_editEl) {
        se.TextElement(:final text) => text,
        se.StickyNoteElement(:final text) => text,
        se.ConnectorElement(:final label) => label?.text ?? '',
        _ => '',
      };

  /// The run the text field must overlay: same box, padding and style as the renderer draws.
  se.TextRun? get editingRun => switch (_editEl) {
        final se.TextElement e => se.textRunOf(e),
        final se.StickyNoteElement e => se.stickyTextRuns(e).last,
        final se.ConnectorElement e => se.connectorLabelRun(e, editing: true),
        _ => null,
      };

  /// Height a text box needs for its text at its width: whole lines (each `fontSize x lineHeight`) plus padding.
  static double fitTextHeight(se.TextElement e) {
    final run = se.textRunOf(e);
    final h = const FlutterTextLayouter().layout(e.text.isEmpty ? ' ' : e.text, run.style, run.innerWidth).height;
    return math.max(h, e.fontSize * e.lineHeight) + 2 * e.padding;
  }

  /// True when the text no longer fits the element's box (it is clipped, never deleted; the overlay marks it).
  static bool textOverflows(se.Element e) {
    final run = switch (e) { final se.TextElement t => se.textRunOf(t), final se.StickyNoteElement n => se.stickyTextRuns(n).last, _ => null };
    if (run == null || run.text.isEmpty) return false;
    return const FlutterTextLayouter().layout(run.text, run.style, run.innerWidth).overflows(run.height - 2 * run.padding);
  }

  se.Element _fitted(se.Element e) => e is se.TextElement && e.autoHeight ? e.copyWith(height: fitTextHeight(e)) : e;

  /// Starts editing the text of [id] (a text box, a sticky note, or a connector's label, that is not locked). Returns
  /// false if it cannot.
  bool beginTextEdit(String id) {
    final e = scene.element(id);
    if (e is! se.TextElement && e is! se.StickyNoteElement && e is! se.ConnectorElement) return false;
    if (e!.locked || _layerOf(id) == null || (scene.layerById(_layerOf(id)!)?.locked ?? true)) {
      _notice(const EditorNotice(EditorNoticeCode.elementLocked, isError: true));
      return false;
    }
    if (isEditingText) commitTextEdit();
    if (_gesture != _Gesture.none) cancelGesture();
    _selection
      ..clear()
      ..add(id);
    _editOriginal = e;
    _editIsNew = false;
    // A connector without a label gets an empty one while editing (dropped again if nothing is typed).
    _editEl = e is se.ConnectorElement && e.label == null ? e.copyWith(label: () => se.ConnectorLabel(text: '', fontSize: math.max(10, _textSettings.fontSize * 0.8), color: e.stroke)) : e;
    _editSession++;
    _refreshEditPreview();
    _selectionChanged();
    notifyListeners();
    return true;
  }

  void _beginNew(se.Element e) {
    _editOriginal = null;
    _editIsNew = true;
    _editEl = _fitted(e);
    _editSession++;
    _selection.clear();
    _refreshEditPreview();
    _selectionChanged();
    notifyListeners();
  }

  /// Creates a text box at document point ([x], [y]) (its top-left) and starts editing it. [width] defaults to twelve
  /// times the font size.
  void startNewText(double x, double y, {double? width}) {
    final ts = _textSettings;
    _beginNew(se.TextElement(
      id: newId('text'),
      text: '',
      fontSize: ts.fontSize,
      fontWeight: ts.fontWeight,
      align: ts.align,
      color: _brush.color,
      padding: 4,
      width: math.max(width ?? ts.fontSize * 12, ts.fontSize * 2),
      height: ts.fontSize * 1.25 + 8,
      autoHeight: true,
      frame: se.Frame(x, y),
    ));
  }

  /// Creates a sticky note centred on document point ([x], [y]) and starts editing it.
  void startNewSticky(double x, double y) {
    final ts = _textSettings;
    const size = 200.0;
    _beginNew(se.StickyNoteElement(
      id: newId('note'),
      text: '',
      color: ts.stickyColor,
      fontSize: ts.fontSize <= 24 ? 18 : ts.fontSize,
      fontWeight: ts.fontWeight,
      align: ts.align,
      width: size,
      height: size,
      frame: se.Frame(x - size / 2, y - size / 2),
    ));
  }

  /// The text field changed. Updates the preview only; nothing is committed.
  void updateEditingText(String text) {
    final e = _editEl;
    if (e == null || text == editingText) return;
    _editEl = _fitted(switch (e) {
      final se.TextElement t => t.copyWith(text: text),
      final se.StickyNoteElement n => n.copyWith(text: text),
      final se.ConnectorElement c => c.copyWith(
          label: () => se.ConnectorLabel(text: text, t: c.label?.t ?? 0.5, fontSize: c.label?.fontSize ?? 14, color: c.label?.color ?? c.stroke, extra: c.label?.extra ?? const {})),
      _ => e,
    });
    _refreshEditPreview();
  }

  void _refreshEditPreview() {
    final e = _editEl;
    if (e == null) return;
    try {
      _preview = (_editIsNew ? se.Edits.add(_activeLayerId, e) : se.ReplaceElement(e, opLabel: 'Edit text')).apply(scene).scene;
    } on se.OperationRejected catch (err) {
      _notice(EditorNotice.rejected(err));
    }
    _bumpScene(keepCache: true);
    _bumpOverlay();
  }

  /// Ends the editing session with one undoable operation: a new text box with text is added (an empty one is
  /// discarded), an edited one is replaced, and a text box edited down to nothing is removed. Sticky notes are kept
  /// even when empty.
  void commitTextEdit() {
    final e = _editEl;
    if (e == null) return;
    final isNew = _editIsNew, original = _editOriginal;
    _clearEditing();
    if (e is se.ConnectorElement) {
      // One step per session; an empty label is removed, the connector stays.
      final text = e.label?.text ?? '';
      final next = text.trim().isEmpty ? e.copyWith(label: () => null) : e;
      final before = original is se.ConnectorElement ? original.label?.text ?? '' : '';
      if ((next.label?.text ?? '') != before) _apply(se.ReplaceElement(next, opLabel: 'Edit label'));
      _bumpScene();
      _bumpOverlay();
      notifyListeners();
      return;
    }
    final empty = e is se.TextElement && e.text.trim().isEmpty;
    if (isNew) {
      if (!empty && _apply(se.Edits.add(_activeLayerId, e))) select([e.id]);
    } else if (empty) {
      _apply(se.Edits.remove(scene, [e.id]));
    } else if (!identical(e, original)) {
      _apply(se.ReplaceElement(e, opLabel: 'Edit text'));
    }
    _bumpScene();
    _bumpOverlay();
    notifyListeners();
  }

  /// Ends the editing session and throws away what was typed.
  void cancelTextEdit() {
    if (!isEditingText) return;
    _clearEditing();
    _bumpScene();
    _bumpOverlay();
    notifyListeners();
  }

  void _clearEditing() {
    if (_editEl != null) _preview = null;
    _editEl = null;
    _editOriginal = null;
    _editIsNew = false;
    _editorPointers.clear();
  }

  /// While a text field is open, pointers on its element belong to the field; a pointer down anywhere else ends the
  /// edit and is swallowed until it is released, so it does not also start a stroke or a selection. Returns true when
  /// [s] must not reach the arbiter.
  bool _routeWhileEditing(se.PointerSample s) {
    final done = s.phase == se.PointerPhase.up || s.phase == se.PointerPhase.cancel;
    if (_swallowed.contains(s.id)) {
      if (done) _swallowed.remove(s.id);
      return true;
    }
    if (_editorPointers.contains(s.id)) {
      if (done) _editorPointers.remove(s.id);
      return true;
    }
    final e = _editEl;
    if (e == null || s.phase != se.PointerPhase.down) return false;
    final doc = _view.toDocument(s.x, s.y);
    final inv = (_preview ?? scene).documentAffine(e.id).invert();
    final local = inv?.apply(doc.$1, doc.$2);
    final b = e.localBounds;
    if (local != null && b != null && b.containsPoint(local.$1, local.$2)) {
      _editorPointers.add(s.id);
      return true;
    }
    commitTextEdit();
    _swallowed.add(s.id);
    return true;
  }

  bool _isDoubleTap(String id, se.PointerSample s) {
    final e = scene.element(id);
    final last = _lastTap;
    _lastTap = (id, s.tMicros, s.x, s.y);
    if (e is! se.TextElement && e is! se.StickyNoteElement && e is! se.ConnectorElement) return false;
    if (last == null || last.$1 != id) return false;
    final dt = s.tMicros - last.$2;
    final dx = s.x - last.$3, dy = s.y - last.$4;
    return dt >= 0 && dt < 500000 && dx * dx + dy * dy < 15 * 15;
  }

  /// End of a tap or drag with the text or sticky tool. A tap on an existing text box or note edits it; otherwise a
  /// new one is created (a drag with the text tool sets the box width).
  void _finishTextTap(se.PointerSample s) {
    final start = _gestureStartDoc!;
    final end = _view.toDocument(s.x, s.y);
    final hit = se.SceneHitTester(scene).hitPoint(start.$1, start.$2, radius: 4 / _view.scale);
    final he = hit == null ? null : scene.element(hit);
    if (he is se.TextElement || he is se.StickyNoteElement) {
      beginTextEdit(hit!);
      return;
    }
    if (_tool == SketchTool.sticky) {
      startNewSticky(end.$1, end.$2);
      return;
    }
    final dragW = (end.$1 - start.$1).abs();
    final dragged = dragW * _view.scale >= 8;
    // A tap puts the first line's middle at the pointer; a drag starts the box at the drag's top-left.
    final lineMid = _textSettings.fontSize * 1.25 / 2 + 4;
    startNewText(dragged ? math.min(start.$1, end.$1) : start.$1, dragged ? math.min(start.$2, end.$2) : start.$2 - lineMid, width: dragged ? dragW : null);
  }

  /// Changes text style: of the text being edited (kept in the same session), otherwise of every selected text box and
  /// sticky note (one undo step). Also becomes the default for new text.
  void setTextStyle({double? fontSize, int? fontWeight, se.TextAlignment? align, int? color}) {
    _textSettings = _textSettings.copyWith(fontSize: fontSize, fontWeight: fontWeight, align: align);
    se.Element restyle(se.Element e) => _fitted(switch (e) {
          final se.TextElement t => t.copyWith(fontSize: fontSize, fontWeight: fontWeight, align: align, color: color),
          final se.StickyNoteElement n => n.copyWith(fontSize: fontSize, fontWeight: fontWeight, align: align, textColor: color),
          _ => e,
        });
    final e = _editEl;
    if (e != null) {
      _editEl = restyle(e);
      _refreshEditPreview();
      notifyListeners();
      return;
    }
    final ops = <se.Operation>[
      for (final id in _editable)
        if (scene.element(id) case final el? when el is se.TextElement || el is se.StickyNoteElement) se.ReplaceElement(restyle(el), opLabel: 'Text style'),
    ];
    if (ops.isNotEmpty) _apply(se.Batch('Text style', ops));
    notifyListeners();
  }

  /// Background color of new sticky notes and of the selected (or edited) ones.
  void setStickyColor(int color) {
    _textSettings = _textSettings.copyWith(stickyColor: color);
    final e = _editEl;
    if (e is se.StickyNoteElement) {
      _editEl = e.copyWith(color: color);
      _refreshEditPreview();
      notifyListeners();
      return;
    }
    final ops = <se.Operation>[
      for (final id in _editable)
        if (scene.element(id) case final se.StickyNoteElement n) se.ReplaceElement(n.copyWith(color: color), opLabel: 'Note color'),
    ];
    if (ops.isNotEmpty) _apply(se.Batch('Note color', ops));
    notifyListeners();
  }

  /// Text style of the edited element, or of the first selected text, for the tool bar.
  (double, int, se.TextAlignment)? get selectedTextStyle {
    se.Element? e = _editEl;
    if (e == null) {
      for (final id in _selection) {
        final el = scene.element(id);
        if (el is se.TextElement || el is se.StickyNoteElement) {
          e = el;
          break;
        }
      }
    }
    return switch (e) {
      final se.TextElement t => (t.fontSize, t.fontWeight, t.align),
      final se.StickyNoteElement n => (n.fontSize, n.fontWeight, n.align),
      _ => null,
    };
  }

  /// Text boxes in auto-height mode keep fitting their text when a transform changes their width or font size. A
  /// handle that changes the height of a single text box switches auto height off (the user chose a height).
  se.Operation _refitText(se.Operation op, HandleHit? h, bool single) {
    if (op is se.Batch) return se.Batch(op.label, [for (final o in op.ops) _refitText(o, h, single)]);
    if (op is se.ReplaceElement) {
      final e = op.element;
      if (e is se.TextElement && e.autoHeight) {
        final manual = single && h != null && !h.isRotation && h.hy != 0 && !(constrain && h.isCorner);
        return se.ReplaceElement(manual ? e.copyWith(autoHeight: false) : e.copyWith(height: fitTextHeight(e)), opLabel: op.opLabel);
      }
    }
    return op;
  }

  // ---------------------------------------------------------------------------------------------------------------
  // Rendering support

  /// Caches converted paths per element object (freed with the elements).
  PathCache paths = PathCache();

  /// Below/live/above bitmap cache (ADR-0016). Used only for scenes with at least `minElements` elements.
  final LayeredSceneCache cache;

  /// Use the layered cache. Off: always draw vectors.
  bool useProxy;

  /// EXPERIMENTAL level of detail; off by default and never used for export.
  LodPolicy lod;

  /// Repaint triggers, one per layer of the canvas.
  final ValueNotifier<int> committedTick = ValueNotifier(0), overlayTick = ValueNotifier(0), liveTick = ValueNotifier(0);

  /// Frames drawn from the cache and from vectors since the last [resetRenderStats].
  int proxyFrames = 0, vectorFrames = 0;
  void resetRenderStats() {
    proxyFrames = 0;
    vectorFrames = 0;
  }

  bool get _bigEnough => committedScene.elements.length >= cache.config.minElements;

  /// Paint-order indices of the current selection (top-level), used to keep it inside the cache's live range.
  /// Paint indices the cache must keep live. While a press is pending, they are those of the drag that may follow: the
  /// pressed object alone when it would replace the selection, otherwise the selection (with the object, if it was added).
  List<int> _selectionIndices() {
    final pending = _gesture == _Gesture.pressing ? _pendingId : null;
    final replaces = pending != null && !_pendingWasSelected && !additive;
    final picked = replaces ? {pending} : {..._selection, if (pending != null) pending};
    // Asked for on every frame of a gesture; the answer only changes with the scene, the picked ids or the drag set.
    final dragIds = _gesture == _Gesture.dragging ? _dragIds : null;
    final memo = _selIdxMemo;
    if (memo != null && identical(memo.scene, scene) && identical(memo.drag, dragIds) && memo.picked.length == picked.length && memo.picked.containsAll(picked)) {
      return memo.indices;
    }
    final indices = _computeSelectionIndices(picked);
    _selIdxMemo = (scene: scene, picked: picked, drag: dragIds, indices: indices);
    return indices;
  }

  ({se.Scene scene, Set<String> picked, Set<String>? drag, List<int> indices})? _selIdxMemo;

  List<int> _computeSelectionIndices(Set<String> picked) {
    // Members of a frame move with it, so they must be live too; during a drag, everything that moves.
    final moving = {...se.Frames.withMembers(scene, picked), if (_gesture == _Gesture.dragging) ..._dragIds};
    // Connectors attached to what moves are redrawn with it (ADR-0015), so they are live too.
    final ids = {...moving, ...se.Connectors.attachedTo(scene, moving)};
    if (ids.isEmpty) return const [];
    final order = paintOrder(scene);
    return [
      for (var i = 0; i < order.length; i++)
        if (ids.contains(order[i].element.id)) i
    ];
  }

  /// The live range the cache should be captured with: the selection span, or the end of the active layer.
  (int, int) _desiredSplit() {
    final idx = _selectionIndices();
    if (idx.isNotEmpty) return (idx.reduce(math.min), idx.reduce(math.max) + 1);
    var n = 0;
    for (final l in scene.layers) {
      n += l.elementIds.length;
      if (l.id == _activeLayerId) return (n, n);
    }
    return (n, n);
  }

  /// Whether the committed layer is drawn from the cache this frame.
  bool shouldServeProxy() {
    if (!useProxy || !_bigEnough) return false;
    final must = (_gesture == _Gesture.dragging || _gesture == _Gesture.resizing || _gesture == _Gesture.rotating) ? _selectionIndices() : const <int>[];
    return cache.canServe(committedScene, _view, _viewport, _pixelRatio, mustBeLive: must);
  }

  /// True when the stroke being drawn must be drawn inside the committed layer (content above the insertion point).
  bool get liveStrokeInCommitted {
    if (!shouldServeProxy() || _gesture != _Gesture.drawing) return false;
    final st = cache.stateFor(committedScene);
    return st != null && st.liveEnd < st.order.length;
  }

  final List<EditorNotice> _notices = [];

  /// Notices since the last call (lost-input messages, rejected operations). The host shows them.
  List<EditorNotice> takeNotices() {
    final out = List.of(_notices);
    _notices.clear();
    return out;
  }

  SketchLocalizations _localizations = const SketchLocalizationsEn();

  /// The strings used for content the editor names itself (new layers and frames) and for image placeholders. The
  /// canvas sets it from its widget tree ([SketchLocalizations.of]); English until then. Notices carry codes and are
  /// translated where they are shown.
  SketchLocalizations get localizations => _localizations;
  set localizations(SketchLocalizations l) {
    if (identical(l, _localizations)) return;
    _localizations = l;
    images.localizations = l;
    // Placeholder labels are part of the cached pictures. SketchCanvas sets this during build; that is safe because
    // committedTick only drives a painter's repaint (no notifyListeners, no rebuild).
    cache.invalidate();
    committedTick.value++;
  }

  void _notice(EditorNotice n) {
    _notices.add(n);
    notifyListeners();
  }

  void _selectionChanged({bool urgent = false}) {
    _bumpOverlay();
    _scheduleCapture(now: urgent);
  }

  void _bumpScene({bool keepCache = false}) {
    if (!keepCache) _scheduleCapture();
    committedTick.value++;
    notifyListeners();
  }

  void _bumpView({required bool idle}) {
    committedTick.value++;
    overlayTick.value++;
    liveTick.value++;
    if (idle) _scheduleCapture();
  }

  void _bumpOverlay() => overlayTick.value++;
  void _bumpLive() {
    liveTick.value++;
    if (liveStrokeInCommitted) committedTick.value++;
  }

  Timer? _captureTimer;
  bool _capturing = false;

  /// Captures the cache 250 ms after the view, scene or selection stop changing, only for scenes large enough. A capture
  /// is chunked while the current bitmap can still serve the view (frames stay cheap), and one-shot when it cannot
  /// (otherwise every frame between chunks would be a full vector frame; ADR-0016).
  ///
  /// With [now], the capture starts at the next event-loop turn instead: used when a press on an object may become a
  /// drag, so its bitmap is ready as early as possible.
  void _scheduleCapture({bool now = false}) {
    _captureTimer?.cancel();
    if (!useProxy || !_bigEnough || _viewport.isEmpty) return;
    _captureTimer = Timer(now ? Duration.zero : const Duration(milliseconds: 250), () {
      if (!_captureAllowed) {
        _scheduleCapture();
        return;
      }
      _captureIfNeeded();
    });
  }

  /// A capture may run during gestures that do not change the scene (a press, a drag, a resize, a rotate): their object
  /// has to be in the live range for those frames to come from the cache. It waits during drawing, erasing, creating
  /// and view gestures, whose scene or view is about to change.
  bool get _captureAllowed => switch (_gesture) {
        _Gesture.none || _Gesture.pressing || _Gesture.dragging || _Gesture.resizing || _Gesture.rotating => true,
        _ => false,
      };

  /// True while a gesture that needs its selection in the live range is running.
  bool get _urgentCapture => _gesture == _Gesture.pressing || _gesture == _Gesture.dragging || _gesture == _Gesture.resizing || _gesture == _Gesture.rotating;

  /// Runs the pending capture at once (cancelling the timer). For tests, which must run it outside fake time.
  @visibleForTesting
  Future<void> captureNow() {
    _captureTimer?.cancel();
    if (!useProxy || !_bigEnough || _viewport.isEmpty) return Future.value();
    return _captureIfNeeded();
  }

  /// True when the cache holds a sharp bitmap of the current scene and view, with the selection inside its live range:
  /// nothing is left to capture.
  bool get cacheUpToDate {
    final st = cache.stateFor(scene);
    final selectionLive = _selectionIndices().every((i) => st != null && i >= st.liveStart && i < st.liveEnd);
    return st != null && cache.isSharpAt(_view) && selectionLive && st.liveCount <= cache.maxLive ~/ 2 && cache.canServe(scene, _view, _viewport, _pixelRatio);
  }

  bool _captureAgain = false;

  Future<void> _captureIfNeeded() async {
    if (_capturing) {
      // A request made while a capture runs is not dropped: it is re-evaluated when that capture ends.
      _captureAgain = true;
      return;
    }
    _captureAgain = false;
    final (lo, hi) = _desiredSplit();
    if (cacheUpToDate) return;
    // A live range larger than the cache can serve (for example a frame whose members are spread through the z-order)
    // would only cost a capture: keep the current bitmap, and the gesture draws vectors.
    if (hi - lo > cache.maxLive && cache.hasImage) return;
    // Chunked while the current bitmap can serve the view and nothing is waiting for the new live range; one-shot otherwise
    // (a drag in progress would draw every chunk interval as vectors; ADR-0016).
    final servingNow = !_urgentCapture && cache.canServe(scene, _view, _viewport, _pixelRatio);
    _capturing = true;
    try {
      await cache.capture(
        scene: scene,
        view: _view,
        viewport: _viewport,
        pixelRatio: _pixelRatio,
        paths: paths,
        images: images,
        liveStart: lo,
        liveEnd: hi,
        chunkBudgetMicros: servingNow ? 6000 : 1 << 40,
        maxElementsPerChunk: servingNow ? 250 : 1 << 30,
      );
    } finally {
      _capturing = false;
    }
    if (_disposed) return;
    committedTick.value++;
    // The view, scene or selection changed while capturing (a request arrived meanwhile): look again.
    if (_captureAgain) _scheduleCapture();
  }

  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    images.dispose();
    _captureTimer?.cancel();
    cache.dispose();
    committedTick.dispose();
    overlayTick.dispose();
    liveTick.dispose();
    super.dispose();
  }
}

/// Paints the committed layer: the layered cache while the controller allows it, otherwise accurate vectors. Dragged
/// elements are drawn at their own z position through a temporary transform; resize and rotate show the preview scene.
class CommittedLayerPainter extends CustomPainter {
  CommittedLayerPainter(this.c, {this.background = const ui.Color(0xFFFFFFFF), this.images}) : super(repaint: c.committedTick);
  final SketchEditorController c;
  final ui.Color background;
  final SketchImageResolver? images;

  void _live(ui.Canvas canvas) {
    final s = c.liveSamples;
    if (s.isEmpty || !c.liveStrokeInCommitted) return;
    final el = se.inkElementFromDocumentSamples('live', s, brush: c.brush.toBrush(c.liveStrokeScale), color: c.brush.color, opacity: c.brush.effectiveOpacity);
    if (el == null) return;
    final sink = FlutterRenderSink(canvas, c.view);
    sink.beginElement(el.id, el.frame.toAffine());
    sink.drawPath(() => se.buildOutline(el.ink, el.brush), fill: el.color, alpha: el.opacity);
    sink.endElement();
  }

  @override
  void paint(ui.Canvas canvas, ui.Size size) {
    if (c.shouldServeProxy()) {
      c.cache.paint(canvas, size, c.committedScene, c.view,
          paths: c.paths, images: images ?? c.images, transformOf: c.dragTransform, elementOverride: c.elementOverride, live: _live, background: background);
      c.proxyFrames++;
      return;
    }
    canvas.drawRect(ui.Offset.zero & size, ui.Paint()..color = background);
    final v = c.view;
    final sink = FlutterRenderSink(canvas, v, paths: c.paths, images: images ?? c.images);
    se.walkScene(c.committedScene, sink,
        options:
            se.RenderOptions(
                viewRect: v.visibleDocument(size.width, size.height), lodTolerance: c.lod.toleranceFor(v.scale), transformOf: c.dragTransform, elementOverride: c.elementOverride));
    c.vectorFrames++;
  }

  @override
  bool shouldRepaint(covariant CommittedLayerPainter old) => !identical(old.c, c) || old.background != background;
}

/// Selection outline and handles, the marquee, and the shape being created.
class OverlayPainter extends CustomPainter {
  OverlayPainter(this.c, {this.accent = const ui.Color(0xFF3D5AFE)}) : super(repaint: c.overlayTick);
  final SketchEditorController c;
  final ui.Color accent;

  @override
  void paint(ui.Canvas canvas, ui.Size size) {
    final v = c.view;
    final creating = c.creatingShape;
    if (creating != null) {
      se.walkScene(
          se.Scene(layers: [
            se.Layer(id: 'tmp', elementIds: [creating.id])
          ], elements: {
            creating.id: creating
          }),
          FlutterRenderSink(canvas, v));
    }
    final conn = c.creatingConnector;
    if (conn != null) {
      se.walkScene(
          se.Scene(layers: [
            se.Layer(id: 'tmp', elementIds: [conn.id])
          ], elements: {
            conn.id: conn
          }),
          FlutterRenderSink(canvas, v));
    }
    // The object a connector end would attach to: its outline box and its side midpoints (the snapping targets).
    final target = c.connectTarget;
    if (target != null) {
      final s = c.committedScene;
      final te = s.element(target);
      final box = te == null ? null : se.geometryBox(te);
      if (box != null) {
        final m = s.documentAffine(target);
        ui.Offset scr(double x, double y) {
          final (dx, dy) = m.apply(x, y);
          final (sx, sy) = v.toScreen(dx, dy);
          return ui.Offset(sx, sy);
        }

        final hint = ui.Paint()
          ..style = ui.PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = accent.withValues(alpha: 0.7);
        canvas.drawPath(
            ui.Path()..addPolygon([scr(box.left, box.top), scr(box.right, box.top), scr(box.right, box.bottom), scr(box.left, box.bottom)], true), hint);
        for (final (u, w) in se.Connectors.sideMidpoints) {
          final r = se.Connectors.resolveAnchor(s, target, u, w);
          if (r == null) continue;
          final (sx, sy) = v.toScreen(r.x, r.y);
          canvas.drawCircle(ui.Offset(sx, sy), 4, ui.Paint()..color = accent);
        }
      }
    }
    final fb = c.creatingFrame;
    if (fb != null) {
      final (l, t) = v.toScreen(fb.left, fb.top);
      final (r, b) = v.toScreen(fb.right, fb.bottom);
      final rect = ui.Rect.fromLTRB(l, t, r, b);
      canvas.drawRect(rect, ui.Paint()..color = accent.withValues(alpha: 0.06));
      canvas.drawRect(
          rect,
          ui.Paint()
            ..style = ui.PaintingStyle.stroke
            ..strokeWidth = 1.5
            ..color = accent);
    }
    final f = c.selectionFrame;
    if (f != null) {
      final (dx, dy) = c.dragging ? c.dragOffset : (0.0, 0.0);
      f.paint(canvas, v, accent, dx: dx, dy: dy, showHandles: !c.dragging && !c.isEditingText, viewport: size);
      // Overflow marker: the text of this box or note does not fit and is clipped (it is kept, not lost).
      if (f.ids.length == 1 && !c.dragging) {
        final el = c.committedScene.element(f.ids.single);
        if (el != null && SketchEditorController.textOverflows(el)) {
          final (bx, by) = f.pointAt(0, 1);
          final (sx, sy) = v.toScreen(bx, by);
          final at = ui.Offset(sx, sy + 12);
          canvas.drawCircle(at, 8, ui.Paint()..color = const ui.Color(0xFFB3261E));
          final dot = ui.Paint()..color = const ui.Color(0xFFFFFFFF);
          for (final ox in const [-3.5, 0.0, 3.5]) {
            canvas.drawCircle(at + ui.Offset(ox, 0), 1.3, dot);
          }
        }
      }
    } else {
      // Locked selections: outline only.
      final b = c.selectionBounds;
      if (b != null && c.selection.isNotEmpty) {
        final (l, t) = v.toScreen(b.left, b.top);
        final (r, bt) = v.toScreen(b.right, b.bottom);
        canvas.drawRect(
          ui.Rect.fromLTRB(l, t, r, bt).inflate(4),
          ui.Paint()
            ..style = ui.PaintingStyle.stroke
            ..strokeWidth = 1
            ..color = accent.withValues(alpha: 0.6),
        );
      }
    }
    final m = c.marquee;
    if (m != null) {
      final (l, t) = v.toScreen(m.left, m.top);
      final (r, bt) = v.toScreen(m.right, m.bottom);
      final rect = ui.Rect.fromLTRB(l, t, r, bt);
      canvas.drawRect(rect, ui.Paint()..color = accent.withValues(alpha: 0.1));
      canvas.drawRect(
        rect,
        ui.Paint()
          ..style = ui.PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = accent,
      );
    }
  }

  @override
  bool shouldRepaint(covariant OverlayPainter old) => !identical(old.c, c);
}

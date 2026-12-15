import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:sketch_engine/sketch_engine.dart' as se;

import '../flutter_sink.dart';
import '../gesture_proxy.dart';
import '../scene_painter.dart';

enum SketchTool { pen, eraser, select, pan }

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

  BrushSettings copyWith({se.BrushType? type, int? color, double? width, double? opacity, se.SmoothingStrategy? smoothing, double? pressureGamma}) => BrushSettings(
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

/// Why an action did nothing. Shown to the user; never thrown.
class EditorNotice {
  const EditorNotice(this.message, {this.isError = false});
  final String message;
  final bool isError;
}

enum _Gesture { none, drawing, erasing, marquee, dragging, panning }

/// State and behavior of the freehand editor, independent of any widget. A [SketchCanvas] shows it and feeds it
/// pointer events; a host application owns persistence and passes documents in and out.
///
/// The scene in [history] is the only source of truth. The gesture proxy is a temporary rendering cache, used only
/// while a gesture runs and only when it was captured from the identical scene object (ADR-0011).
class SketchEditorController extends ChangeNotifier {
  SketchEditorController({
    se.SketchDocument? document,
    se.ArbitrationConfig arbitration = const se.ArbitrationConfig(),
    ProxyConfig proxyConfig = const ProxyConfig(),
    this.useProxy = true,
    this.lod = LodPolicy.off,
  })  : _arbitration = arbitration,
        proxy = GestureProxy(proxyConfig) {
    _arbiter = se.PointerArbiter(_arbitration);
    load(document ?? newDocument());
  }

  // ---------------------------------------------------------------------------------------------------------------
  // Document lifecycle

  static int _idCounter = 0;

  /// A unique id without a dependency: time in microseconds plus a counter, base 36.
  static String newId(String prefix) => '$prefix-${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}-${(_idCounter++).toRadixString(36)}';

  static se.SketchDocument newDocument({String title = 'Untitled sketch'}) {
    final now = DateTime.now().toUtc();
    return se.SketchDocument(id: newId('sketch'), title: title, createdAt: now, updatedAt: now, scene: se.Scene.empty());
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
    _arbiter = se.PointerArbiter(_arbitration);
    proxy.invalidate();
    paths = PathCache();
    _pendingFit = true;
    _bumpScene();
  }

  /// The document as it should be saved now (scene and metadata, updatedAt set to now).
  se.SketchDocument snapshot() => _document.copyWith(scene: scene, updatedAt: DateTime.now().toUtc());

  /// Encodes [snapshot] in the provisional SKCH container.
  Uint8List encode() => se.encodeDocumentBinary(snapshot());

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
  // View

  se.ViewTransform _view = const se.ViewTransform();
  ui.Size _viewport = ui.Size.zero;
  double _pixelRatio = 1;
  bool _pendingFit = false;

  se.ViewTransform get view => _view;
  ui.Size get viewport => _viewport;
  double get pixelRatio => _pixelRatio;

  /// Called by the canvas on layout.
  void setViewport(ui.Size size, double pixelRatio) {
    if (size == _viewport && pixelRatio == _pixelRatio) return;
    _viewport = size;
    _pixelRatio = pixelRatio;
    if (_pendingFit && !size.isEmpty) {
      _pendingFit = false;
      final b = scene.contentBounds;
      _view = b == null ? se.ViewTransform(ox: size.width / 2, oy: size.height / 2) : se.ViewTransform.fit(b, size.width, size.height);
    }
    proxy.invalidate();
    _bumpView(idle: true);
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
    _navigatingUntil = DateTime.now().add(const Duration(milliseconds: 200));
    _bumpView(idle: true);
  }

  void panBy(double dx, double dy) {
    _view = _view.panned(dx, dy);
    _navigatingUntil = DateTime.now().add(const Duration(milliseconds: 200));
    _bumpView(idle: true);
  }

  // ---------------------------------------------------------------------------------------------------------------
  // Tools, brush, layers

  SketchTool _tool = SketchTool.pen;
  BrushSettings _brush = const BrushSettings();
  String _activeLayerId = 'layer-1';

  SketchTool get tool => _tool;
  BrushSettings get brush => _brush;
  String get activeLayerId => _activeLayerId;

  set tool(SketchTool t) {
    if (_gesture != _Gesture.none) cancelGesture();
    _tool = t;
    if (t != SketchTool.select) _selection.clear();
    _bumpOverlay();
    notifyListeners();
  }

  set brush(BrushSettings b) {
    _brush = b;
    notifyListeners();
  }

  set activeLayerId(String id) {
    if (scene.layerById(id) == null) return;
    _activeLayerId = id;
    notifyListeners();
  }

  void setLayerVisible(String id, bool visible) => _apply(se.UpdateLayer(id, visible: visible));
  void setLayerLocked(String id, bool locked) {
    _apply(se.UpdateLayer(id, locked: locked));
    if (locked) _selection.removeWhere((e) => _layerOf(e) == id);
  }

  void addLayer() {
    final id = newId('layer');
    _apply(se.AddLayer(se.Layer(id: id, name: 'Layer ${scene.layers.length + 1}')));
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
  // Selection

  final Set<String> _selection = {};
  Set<String> get selection => Set.unmodifiable(_selection);

  /// Document bounds of the selection, or null.
  se.Rect? get selectionBounds => se.Rect.unionAll([for (final id in _selection) if (scene.documentBounds(id) case final b?) b]);

  void selectAll() {
    _selection
      ..clear()
      ..addAll(se.SceneHitTester(scene).idsInRect(const se.Rect(-1e12, -1e12, 1e12, 1e12)));
    _bumpOverlay();
    notifyListeners();
  }

  void clearSelection() {
    if (_selection.isEmpty) return;
    _selection.clear();
    _bumpOverlay();
    notifyListeners();
  }

  void deleteSelection() {
    if (_selection.isEmpty) return;
    _apply(se.Edits.remove(scene, _selection.toList()));
    _selection.clear();
    _bumpOverlay();
  }

  // ---------------------------------------------------------------------------------------------------------------
  // History

  bool get canUndo => history.canUndo && _gesture == _Gesture.none;
  bool get canRedo => history.canRedo && _gesture == _Gesture.none;

  void undo() {
    if (!canUndo) return;
    history.undo();
    _selection.removeWhere((id) => scene.element(id) == null);
    _bumpScene();
  }

  void redo() {
    if (!canRedo) return;
    history.redo();
    _selection.removeWhere((id) => scene.element(id) == null);
    _bumpScene();
  }

  /// Applies an operation, turning a rejection into a notice instead of an exception.
  bool _apply(se.Operation op) {
    try {
      history.apply(op);
      _bumpScene();
      return true;
    } on se.OperationRejected catch (e) {
      _notice(EditorNotice(e.message, isError: true));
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
    _arbiter = se.PointerArbiter(c);
    notifyListeners();
  }

  bool get penSeen => _arbiter.penSeen;

  _Gesture _gesture = _Gesture.none;
  se.StrokeRecorder? _recorder;
  (double, double)? _lastDoc;
  (double, double)? _gestureStartDoc;
  se.Rect? _marquee;
  double _dragDx = 0, _dragDy = 0;
  se.Scene? _dragBase;
  DateTime _navigatingUntil = DateTime.fromMillisecondsSinceEpoch(0);

  /// Document-space samples of the stroke being drawn (empty when none).
  List<se.StrokeSample> get liveSamples => _gesture == _Gesture.drawing ? (_recorder?.documentSamples ?? const []) : const [];
  se.Rect? get marquee => _marquee;
  bool get dragging => _gesture == _Gesture.dragging;
  (double, double) get dragOffset => (_dragDx, _dragDy);

  /// While dragging a selection, the committed layer shows the scene without the selected elements.
  se.Scene get committedScene => _dragBase ?? scene;

  /// The latest decision made by the arbiter, for diagnostics.
  String lastInputDecision = '';

  void handlePointer(se.PointerSample s) {
    for (final a in _arbiter.handle(s)) {
      lastInputDecision = a.toString();
      switch (a.type) {
        case se.ActionType.drawBegin:
          _begin(s, a.erase);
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

  String? _drawableLayerProblem() {
    final l = scene.layerById(_activeLayerId);
    if (l == null) return 'The active layer no longer exists.';
    if (l.locked) return 'Layer "${l.name}" is locked. Unlock it or choose another layer to draw.';
    if (!l.visible) return 'Layer "${l.name}" is hidden. Show it or choose another layer to draw.';
    return null;
  }

  void _begin(se.PointerSample s, bool invertedPen) {
    final doc = _view.toDocument(s.x, s.y);
    _lastDoc = doc;
    _gestureStartDoc = doc;
    final tool = invertedPen ? SketchTool.eraser : _tool;
    switch (tool) {
      case SketchTool.pen:
        final problem = _drawableLayerProblem();
        if (problem != null) {
          _notice(EditorNotice(problem, isError: true));
          _gesture = _Gesture.none;
          return;
        }
        _gesture = _Gesture.drawing;
        _recorder = se.StrokeRecorder(_view.toDocument)..add(s);
        _strokeScale = _view.scale;
        _bumpLive();
      case SketchTool.eraser:
        _gesture = _Gesture.erasing;
        history.begin('Erase');
        _eraseAlong(doc, doc);
      case SketchTool.select:
        final hit = se.SceneHitTester(scene).hitPoint(doc.$1, doc.$2, radius: 6 / _view.scale);
        if (hit != null) {
          if (!_selection.contains(hit)) {
            _selection
              ..clear()
              ..add(hit);
          }
          _gesture = _Gesture.dragging;
          _dragDx = 0;
          _dragDy = 0;
          try {
            _dragBase = se.Edits.remove(scene, _selection.toList()).apply(scene).scene;
          } on se.OperationRejected {
            _dragBase = null;
          }
        } else {
          _selection.clear();
          _gesture = _Gesture.marquee;
          _marquee = se.Rect(doc.$1, doc.$2, doc.$1, doc.$2);
        }
        _bumpOverlay();
        _bumpScene(keepProxy: true);
        notifyListeners();
      case SketchTool.pan:
        _gesture = _Gesture.panning;
        _panLast = (s.x, s.y);
    }
  }

  double _strokeScale = 1;

  /// The view scale the current stroke started at (its width is fixed then).
  double get liveStrokeScale => _gesture == _Gesture.drawing ? _strokeScale : _view.scale;
  (double, double)? _panLast;

  void _move(se.PointerSample s) {
    final doc = _view.toDocument(s.x, s.y);
    switch (_gesture) {
      case _Gesture.drawing:
        _recorder?.add(s);
        _bumpLive();
      case _Gesture.erasing:
        _eraseAlong(_lastDoc ?? doc, doc);
      case _Gesture.marquee:
        final st = _gestureStartDoc!;
        _marquee = se.Rect(math.min(st.$1, doc.$1), math.min(st.$2, doc.$2), math.max(st.$1, doc.$1), math.max(st.$2, doc.$2));
        _bumpOverlay();
      case _Gesture.dragging:
        final st = _gestureStartDoc!;
        _dragDx = doc.$1 - st.$1;
        _dragDy = doc.$2 - st.$2;
        _bumpOverlay();
      case _Gesture.panning:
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

  void _end(se.PointerSample s) {
    switch (_gesture) {
      case _Gesture.drawing:
        _recorder?.add(s);
        final el = _recorder?.build(elementId: newId('ink'), brush: _brush.toBrush(_strokeScale), color: _brush.color, opacity: _brush.effectiveOpacity);
        _recorder = null;
        _gesture = _Gesture.none;
        if (el != null) _apply(se.Edits.add(_activeLayerId, el));
        _bumpLive();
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
            ..addAll(se.SceneHitTester(scene).idsInRect(m));
        }
        _bumpOverlay();
        notifyListeners();
      case _Gesture.dragging:
        _gesture = _Gesture.none;
        _dragBase = null;
        final moved = _dragDx != 0 || _dragDy != 0;
        if (moved && _selection.isNotEmpty) {
          _apply(se.Edits.translate(scene, _selection.toList(), _dragDx, _dragDy));
        } else {
          _bumpScene();
        }
        _dragDx = 0;
        _dragDy = 0;
        _bumpOverlay();
      case _Gesture.panning:
        _gesture = _Gesture.none;
        _panLast = null;
        _bumpView(idle: true);
      case _Gesture.none:
        break;
    }
  }

  void _eraseAlong((double, double) a, (double, double) b) {
    final hits = se.SceneHitTester(scene).strokesAlongSegment(a.$1, a.$2, b.$1, b.$2, 8 / _view.scale);
    if (hits.isEmpty) return;
    try {
      history.apply(se.Edits.remove(scene, hits));
      _selection.removeAll(hits);
      _bumpScene();
    } on se.OperationRejected catch (e) {
      _notice(EditorNotice(e.message, isError: true));
    }
  }

  /// Abandons whatever gesture is running: a stroke in progress is discarded, an erase is rolled back, a drag returns.
  void cancelGesture() {
    switch (_gesture) {
      case _Gesture.erasing:
        history.rollback();
      case _Gesture.dragging:
        _dragBase = null;
        _dragDx = 0;
        _dragDy = 0;
      default:
        break;
    }
    _recorder = null;
    _marquee = null;
    _gesture = _Gesture.none;
    _bumpScene();
    _bumpLive();
    _bumpOverlay();
  }

  // ---------------------------------------------------------------------------------------------------------------
  // Rendering support

  /// Caches converted paths per element object (freed with the elements).
  PathCache paths = PathCache();
  final GestureProxy proxy;

  /// Use the gesture proxy (ADR-0011). Off: always draw vectors.
  bool useProxy;

  /// EXPERIMENTAL level of detail; off by default and never used for export.
  LodPolicy lod;

  /// Repaint triggers, one per layer of the canvas.
  final ValueNotifier<int> committedTick = ValueNotifier(0), overlayTick = ValueNotifier(0), liveTick = ValueNotifier(0);

  /// Frames drawn from the proxy and from vectors since the last [resetRenderStats].
  int proxyFrames = 0, vectorFrames = 0;
  void resetRenderStats() {
    proxyFrames = 0;
    vectorFrames = 0;
  }

  /// True while the user is moving the view or drawing over it: the only time the proxy may stand in.
  bool get _interactive => _gesture != _Gesture.none || DateTime.now().isBefore(_navigatingUntil);

  /// Whether the committed layer should be drawn from the bitmap for this frame.
  bool shouldServeProxy() => useProxy && _interactive && proxy.canServe(committedScene, _view, _viewport, _pixelRatio);

  final List<EditorNotice> _notices = [];

  /// Notices since the last call (lost-input messages, rejected operations). The host shows them.
  List<EditorNotice> takeNotices() {
    final out = List.of(_notices);
    _notices.clear();
    return out;
  }

  void _notice(EditorNotice n) {
    _notices.add(n);
    notifyListeners();
  }

  void _bumpScene({bool keepProxy = false}) {
    if (!keepProxy) _scheduleCapture();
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
  void _bumpLive() => liveTick.value++;

  Timer? _captureTimer;
  bool _capturing = false;

  /// Captures the proxy 250 ms after the view and scene stop changing, only for scenes large enough to need it.
  void _scheduleCapture() {
    _captureTimer?.cancel();
    if (!useProxy || committedScene.elements.length < proxy.config.minElements || _viewport.isEmpty) return;
    _captureTimer = Timer(const Duration(milliseconds: 250), () async {
      if (_capturing || _gesture == _Gesture.panning) return;
      if (proxy.canServe(committedScene, _view, _viewport, _pixelRatio) && proxy.coverage(_view, _viewport) >= 0.999) return;
      _capturing = true;
      try {
        await proxy.capture(scene: committedScene, view: _view, viewport: _viewport, pixelRatio: _pixelRatio, paths: paths, lod: lod);
      } finally {
        _capturing = false;
      }
      // A redraw is needed only if a gesture is waiting to use the new bitmap.
      if (_interactive) committedTick.value++;
    });
  }

  @override
  void dispose() {
    _captureTimer?.cancel();
    proxy.dispose();
    committedTick.dispose();
    overlayTick.dispose();
    liveTick.dispose();
    super.dispose();
  }
}

/// Paints the committed layer: the proxy bitmap while the controller allows it, otherwise the accurate vectors.
class CommittedLayerPainter extends CustomPainter {
  CommittedLayerPainter(this.c, {this.background = const ui.Color(0xFFFFFFFF), this.images}) : super(repaint: c.committedTick);
  final SketchEditorController c;
  final ui.Color background;
  final SketchImageResolver? images;

  @override
  void paint(ui.Canvas canvas, ui.Size size) {
    canvas.drawRect(ui.Offset.zero & size, ui.Paint()..color = background);
    if (c.shouldServeProxy()) {
      c.proxy.paint(canvas, c.view);
      c.proxyFrames++;
      return;
    }
    final v = c.view;
    final sink = FlutterRenderSink(canvas, v, paths: c.paths, images: images);
    se.walkScene(c.committedScene, sink, options: se.RenderOptions(viewRect: v.visibleDocument(size.width, size.height), lodTolerance: c.lod.toleranceFor(v.scale)));
    c.vectorFrames++;
  }

  @override
  bool shouldRepaint(covariant CommittedLayerPainter old) => !identical(old.c, c) || old.background != background;
}

/// Selection boxes, the marquee, and the selected elements while they are being dragged.
class OverlayPainter extends CustomPainter {
  OverlayPainter(this.c, {this.accent = const ui.Color(0xFF3D5AFE)}) : super(repaint: c.overlayTick);
  final SketchEditorController c;
  final ui.Color accent;

  @override
  void paint(ui.Canvas canvas, ui.Size size) {
    final v = c.view;
    if (c.dragging && c.selection.isNotEmpty) {
      final (dx, dy) = c.dragOffset;
      final moved = <String, se.Element>{};
      for (final id in c.selection) {
        final e = c.scene.element(id);
        if (e == null) continue;
        // Draw each selected top-level element at its document position plus the drag offset.
        final a = c.scene.documentAffine(id);
        moved[id] = e.withFrame(se.Frame(a.tx + dx, a.ty + dy, math.atan2(a.b, a.a)));
        _collectChildren(c.scene, e, moved);
      }
      final ids = [for (final id in c.selection) if (moved.containsKey(id)) id];
      se.walkScene(se.Scene(layers: [se.Layer(id: 'drag', elementIds: ids)], elements: moved), FlutterRenderSink(canvas, v, paths: c.paths));
    }
    final b = c.selectionBounds;
    if (b != null && c.selection.isNotEmpty) {
      final (dx, dy) = c.dragging ? c.dragOffset : (0.0, 0.0);
      final (l, t) = v.toScreen(b.left + dx, b.top + dy);
      final (r, bt) = v.toScreen(b.right + dx, b.bottom + dy);
      final rect = ui.Rect.fromLTRB(l, t, r, bt).inflate(4);
      canvas.drawRect(rect, ui.Paint()..color = accent.withValues(alpha: 0.08));
      canvas.drawRect(
        rect,
        ui.Paint()
          ..style = ui.PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = accent,
      );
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

  void _collectChildren(se.Scene s, se.Element e, Map<String, se.Element> out) {
    if (e is se.GroupElement) {
      for (final c in e.childIds) {
        final ce = s.element(c);
        if (ce != null) {
          out[c] = ce;
          _collectChildren(s, ce, out);
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant OverlayPainter old) => !identical(old.c, c);
}

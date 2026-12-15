import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:sketch_engine/sketch_engine.dart' as se;
import 'package:sketch_flutter/sketch_flutter.dart';

import 'probe.dart';

/// Manual-testing page: draw with a pen, mouse or finger, watch what the arbiter decides, copy a report of what the
/// platform actually delivered. It uses only the public APIs of sketch_engine and sketch_flutter.
///
/// Every arbitration setting here is provisional. Nothing is calibrated for a device until a real report exists.
class SketchPage extends StatefulWidget {
  const SketchPage({super.key});

  @override
  State<SketchPage> createState() => _SketchPageState();
}

class _SketchPageState extends State<SketchPage> {
  final _editor = se.SketchEditor(se.Scene.empty());
  final _paths = PathCache();
  final _probe = InputProbe();
  final _log = <String>[];
  var _view = const se.ViewTransform();
  final _viewTick = ValueNotifier<int>(0);
  final _liveTick = ValueNotifier<int>(0);
  late se.PointerArbiter _arbiter = se.PointerArbiter(_config);
  se.ArbitrationConfig _config = const se.ArbitrationConfig();
  se.StrokeRecorder? _recorder;
  List<se.StrokeSample> _live = const [];
  var _erasing = false;
  var _eraserTool = false;
  (double, double)? _lastDoc;
  var _counter = 0;
  Size _size = Size.zero;

  se.BrushType _brushType = se.BrushType.pen;
  double _width = 4;
  double _gamma = 1;
  se.SmoothingStrategy _smoothing = se.SmoothingStrategy.cornerPreserving;
  double? _palmRadius;
  int _grace = 0;
  bool _touchDraws = false;
  String _exportInfo = '';

  se.BrushConfig get _brush => se.BrushConfig.forType(_brushType, width: _width / _view.scale).copyWith(
        pressureResponse: se.PressureResponse(gamma: _gamma),
        smoothing: se.SmoothingConfig(strategy: _smoothing),
      );

  void _note(String s) {
    _log.insert(0, s);
    if (_log.length > 12) _log.removeLast();
  }

  void _event(PointerEvent e) {
    _probe.add(e);
    final s = toPointerSample(e);
    var scene = false, live = false, view = false;
    for (final a in _arbiter.handle(s)) {
      switch (a.type) {
        case se.ActionType.drawBegin:
          _erasing = a.erase || _eraserTool;
          _recorder = se.StrokeRecorder(_view.toDocument);
          _recorder!.add(s);
          _lastDoc = _view.toDocument(s.x, s.y);
          if (_erasing) _editor.begin('Erase');
          _note('${e.kind.name} #${e.pointer}: ${_erasing ? 'erase' : 'draw'} begin');
          live = true;
        case se.ActionType.drawSample:
          _recorder?.add(s);
          if (_erasing) {
            final (x, y) = _view.toDocument(s.x, s.y);
            final last = _lastDoc ?? (x, y);
            final hits = se.SceneHitTester(_editor.scene).strokesAlongSegment(last.$1, last.$2, x, y, 6 / _view.scale);
            if (hits.isNotEmpty) {
              _editor.apply(se.Edits.remove(_editor.scene, hits));
              scene = true;
            }
            _lastDoc = (x, y);
          }
          live = true;
        case se.ActionType.drawEnd:
          if (_erasing) {
            _editor.end();
          } else {
            final el = _recorder?.build(elementId: 's${_counter++}', brush: _brush, color: 0xFF1B1B1B);
            if (el != null) {
              _editor.apply(se.Edits.add('layer-1', el));
              scene = true;
            }
          }
          _recorder = null;
          _note('${e.kind.name} #${e.pointer}: end (${_editor.scene.elements.length} elements)');
          live = true;
        case se.ActionType.drawCancel:
          if (_erasing) _editor.rollback();
          _recorder = null;
          scene = true;
          live = true;
          _note('${e.kind.name} #${e.pointer}: cancel ${a.reason}');
        case se.ActionType.pan:
          _view = _view.panned(a.dx, a.dy);
          view = true;
        case se.ActionType.pinch:
          _view = _view.zoomedByAt(a.x, a.y, a.scale).panned(a.dx, a.dy);
          view = true;
        case se.ActionType.gestureEnd:
          break;
        case se.ActionType.contextMenu:
          _note('context menu requested');
        case se.ActionType.ignore:
          _note('${e.kind.name} #${e.pointer}: ignored (${a.reason})');
      }
    }
    _live = _recorder?.documentSamples ?? const [];
    if (view || scene) _viewTick.value++;
    if (live) _liveTick.value++;
    setState(() {});
  }

  void _wheel(PointerSignalEvent e) {
    if (e is PointerScrollEvent) {
      _view = _view.zoomedByAt(e.localPosition.dx, e.localPosition.dy, e.scrollDelta.dy < 0 ? 1.1 : 1 / 1.1);
      _viewTick.value++;
      setState(() {});
    }
  }

  void _applyConfig() {
    _config = se.ArbitrationConfig(palmGraceMicros: _grace, palmRadius: _palmRadius, touchDrawsWhenNoPen: _touchDraws);
    _arbiter = se.PointerArbiter(_config);
  }

  Map<String, Object?> _environment() {
    final v = View.of(context);
    return {
      'os': Platform.operatingSystem,
      'osVersion': Platform.operatingSystemVersion,
      'devicePixelRatio': v.devicePixelRatio,
      'physicalSize': [v.physicalSize.width, v.physicalSize.height],
      'arbitration': {'palmGraceMicros': _config.palmGraceMicros, 'palmRadius': _config.palmRadius, 'touchDrawsWhenNoPen': _config.touchDrawsWhenNoPen, 'ignoreTouchWhilePenDown': _config.ignoreTouchWhilePenDown},
      'note': 'Add device model and stylus model by hand. These settings are provisional, not calibrated.',
    };
  }

  se.SketchDocument get _doc => se.SketchDocument(id: 'example', title: 'Example', createdAt: DateTime.now().toUtc(), updatedAt: DateTime.now().toUtc(), scene: _editor.scene);

  Future<void> _export() async {
    final sw = Stopwatch()..start();
    final r = await renderScenePng(_editor.scene, scale: 2, background: const Color(0xFFFFFFFF));
    final png = sw.elapsedMilliseconds;
    final svg = se.exportSvg(_editor.scene, background: 0xFFFFFFFF);
    final bin = se.encodeDocumentBinary(_doc);
    setState(() => _exportInfo = 'PNG ${r.info.image.width}x${r.info.image.height} ${(r.png.length / 1024).toStringAsFixed(0)} KB in $png ms | SVG ${(svg.svg.length / 1024).toStringAsFixed(0)} KB | container ${(bin.length / 1024).toStringAsFixed(0)} KB (JSON ${(se.encodeDocumentJson(_doc).length / 1024).toStringAsFixed(0)} KB)');
    r.info.image.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final stats = _probe.byKind.entries.map((e) {
      final k = e.value;
      return '${e.key.name}: ${k.events} ev, ${k.rawPressures.length} distinct pressures, raw ${k.rawMin?.toStringAsFixed(4)}..${k.rawMax?.toStringAsFixed(4)}, '
          'range ${k.reportedMin}..${k.reportedMax}, ~${k.medianMoveIntervalMicros == null ? '?' : (1e6 / k.medianMoveIntervalMicros!).toStringAsFixed(0)} Hz'
          '${k.radiusMax == null ? '' : ', contact r ${k.radiusMin!.toStringAsFixed(1)}..${k.radiusMax!.toStringAsFixed(1)}'}';
    }).join('\n');
    return Scaffold(
      appBar: AppBar(title: const Text('Sketch engine example'), actions: [
        IconButton(tooltip: 'Undo', icon: const Icon(Icons.undo), onPressed: _editor.canUndo ? () => setState(() { _editor.undo(); _viewTick.value++; }) : null),
        IconButton(tooltip: 'Redo', icon: const Icon(Icons.redo), onPressed: _editor.canRedo ? () => setState(() { _editor.redo(); _viewTick.value++; }) : null),
        IconButton(tooltip: _eraserTool ? 'Eraser (the pen eraser end always erases)' : 'Pen', icon: Icon(_eraserTool ? Icons.auto_fix_off : Icons.edit), onPressed: () => setState(() => _eraserTool = !_eraserTool)),
        IconButton(
          tooltip: 'Fit',
          icon: const Icon(Icons.fit_screen),
          onPressed: () {
            final b = _editor.scene.contentBounds;
            if (b != null) setState(() => _view = se.ViewTransform.fit(b, _size.width, _size.height));
            _viewTick.value++;
          },
        ),
        IconButton(tooltip: 'Reset view', icon: const Icon(Icons.center_focus_strong), onPressed: () { setState(() => _view = const se.ViewTransform()); _viewTick.value++; }),
        IconButton(tooltip: 'Export PNG, SVG and container (sizes shown below)', icon: const Icon(Icons.image), onPressed: _export),
        IconButton(tooltip: 'Copy input report (pressure values, rates, contact sizes)', icon: const Icon(Icons.copy), onPressed: () => Clipboard.setData(ClipboardData(text: _probe.report(_environment())))),
        IconButton(tooltip: 'Copy document JSON (raw samples, for capture analysis)', icon: const Icon(Icons.data_object), onPressed: () => Clipboard.setData(ClipboardData(text: se.encodeDocumentJson(_doc)))),
      ]),
      body: Column(children: [
        Expanded(
          child: LayoutBuilder(builder: (context, c) {
            _size = c.biggest;
            return Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: _event,
              onPointerMove: _event,
              onPointerUp: _event,
              onPointerCancel: _event,
              onPointerSignal: _wheel,
              child: ClipRect(
                child: Stack(fit: StackFit.expand, children: [
                  RepaintBoundary(child: CustomPaint(painter: SketchScenePainter(scene: _editor.scene, view: () => _view, paths: _paths, background: const Color(0xFFFFFFFF), repaint: _viewTick))),
                  RepaintBoundary(child: CustomPaint(painter: LiveStrokePainter(samples: () => _erasing ? const [] : _live, view: () => _view, brush: () => _brush, color: () => 0xFF1B1B1B, repaint: _liveTick))),
                ]),
              ),
            );
          }),
        ),
        Container(
          color: Colors.black87,
          width: double.infinity,
          padding: const EdgeInsets.all(8),
          child: DefaultTextStyle(
            style: const TextStyle(color: Colors.white, fontSize: 12, fontFamily: 'monospace'),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('scale ${_view.scale.toStringAsFixed(3)}  elements ${_editor.scene.elements.length}  undo ${_editor.undoDepth}  history ~${(_editor.historyBytes / 1024).toStringAsFixed(0)} KB  pen seen=${_arbiter.penSeen}'),
              if (stats.isNotEmpty) Text(stats),
              if (_exportInfo.isNotEmpty) Text(_exportInfo),
              Text(_log.take(4).join('\n')),
              Wrap(spacing: 14, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                _dd<se.BrushType>('brush', _brushType, se.BrushType.values, (v) => _brushType = v),
                _dd<se.SmoothingStrategy>('smoothing', _smoothing, se.SmoothingStrategy.values, (v) => _smoothing = v),
                Row(mainAxisSize: MainAxisSize.min, children: [const Text('width'), Slider(min: 1, max: 24, value: _width, onChanged: (v) => setState(() => _width = v))]),
                Row(mainAxisSize: MainAxisSize.min, children: [const Text('pressure gamma'), Slider(min: 0.4, max: 3, value: _gamma, onChanged: (v) => setState(() => _gamma = v))]),
                Row(mainAxisSize: MainAxisSize.min, children: [
                  const Text('finger draws if no pen seen'),
                  Switch(value: _touchDraws, onChanged: (v) => setState(() { _touchDraws = v; _applyConfig(); })),
                ]),
                _dd<int>('palm grace (provisional)', _grace, const [0, 250000, 400000, 800000], (v) { _grace = v; _applyConfig(); }),
                _dd<double?>('reject contact radius >= (provisional)', _palmRadius, const [null, 15.0, 25.0, 40.0], (v) { _palmRadius = v; _applyConfig(); }),
              ]),
            ]),
          ),
        ),
      ]),
    );
  }

  Widget _dd<T>(String label, T value, List<T> items, void Function(T) set) => Row(mainAxisSize: MainAxisSize.min, children: [
        Text('$label '),
        DropdownButton<T>(
          dropdownColor: Colors.black87,
          value: value,
          style: const TextStyle(color: Colors.white),
          items: [for (final i in items) DropdownMenuItem(value: i, child: Text(i == null ? 'off' : (i is Enum ? i.name : '$i')))],
          onChanged: (v) => setState(() => set(v as T)),
        ),
      ]);
}

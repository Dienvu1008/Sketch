import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/arbitration.dart';
import '../core/hit.dart';
import '../core/outline.dart';
import '../core/sample.dart';
import '../core/scene.dart';
import '../core/view.dart';
import 'export.dart';
import 'input_adapter.dart';
import 'probe.dart';
import 'render.dart';

/// Hands-on page for the device checklist: draw with pen, mouse and fingers, watch the arbiter's
/// decisions, and copy a report of what the platform actually delivered (pressure values, rates).
class PlaygroundPage extends StatefulWidget {
  const PlaygroundPage({super.key});

  @override
  State<PlaygroundPage> createState() => _PlaygroundPageState();
}

class _PlaygroundPageState extends State<PlaygroundPage> {
  final _items = <SceneItem>[];
  var _scene = SpikeScene([]);
  final _cache = RenderCache();
  final _probe = InputProbe();
  final _log = <String>[];
  var _view = const ViewTransform();
  late PointerArbiter _arbiter = PointerArbiter(_config);
  ArbitrationConfig _config = const ArbitrationConfig();
  var _eraser = false;
  List<StrokeSample> _live = [];
  var _liveErase = false;
  InputKind _liveKind = InputKind.mouse;
  var _strokeCounter = 0;
  final _repaint = ValueNotifier<int>(0);
  double? _palmRadius;
  var _touchDraws = false;
  double _width = 5;
  Size _size = Size.zero;
  ({int w, int h, int bytes, double scale, String ms})? _lastExport;

  @override
  void dispose() {
    _cache.dispose();
    super.dispose();
  }

  void _note(String s) {
    _log.insert(0, s);
    if (_log.length > 14) _log.removeLast();
  }

  void _apply(PointerEvent e) {
    _probe.add(e);
    final pe = toPtrEvent(e);
    final actions = _arbiter.handle(pe);
    var dirty = false;
    for (final a in actions) {
      switch (a.type) {
        case ActionType.drawBegin:
          final (dx, dy) = _view.toDocument(a.x, a.y);
          _live = [sampleOf(e, dx, dy)];
          _liveErase = a.erase || _eraser;
          _liveKind = kindOf(e.kind);
          _note('${e.kind.name} #${e.pointer}: ${_liveErase ? 'erase' : 'draw'} begin');
          dirty = true;
        case ActionType.drawSample:
          final (dx, dy) = _view.toDocument(a.x, a.y);
          _live.add(sampleOf(e, dx, dy));
          if (_liveErase) _eraseAt(dx, dy);
          dirty = true;
        case ActionType.drawEnd:
          _commit();
          _note('${e.kind.name} #${e.pointer}: end (${_items.length} items)');
          dirty = true;
        case ActionType.drawCancel:
          _live = [];
          _note('${e.kind.name} #${e.pointer}: cancel ${a.reason}');
          dirty = true;
        case ActionType.pan:
          _view = _view.panned(a.dx, a.dy);
          dirty = true;
        case ActionType.pinch:
          _view = _view.zoomedByAt(a.x, a.y, a.scale).panned(a.dx, a.dy);
          dirty = true;
        case ActionType.gestureEnd:
          break;
        case ActionType.contextMenu:
          _note('context menu requested');
        case ActionType.ignore:
          _note('${e.kind.name} #${e.pointer}: ignored (${a.reason})');
      }
    }
    if (dirty) {
      _repaint.value++;
      setState(() {});
    } else if (e is PointerDownEvent || e is PointerUpEvent || e is PointerCancelEvent) {
      setState(() {});
    }
  }

  void _eraseAt(double x, double y) {
    final before = _items.length;
    final i = LinearIndex(_items).hitPoint(x, y, 8 / _view.scale);
    if (i >= 0) _items.removeAt(i);
    if (_items.length != before) _rebuildScene();
  }

  void _commit() {
    if (_live.isEmpty) return;
    if (!_liveErase) {
      _items.add(InkStroke(
        id: 'p${_strokeCounter++}',
        samples: _live,
        kind: _liveKind,
        baseWidth: _width / _view.scale,
        color: 0xFF1B1B1B,
      ).asItem);
      _rebuildScene();
    }
    _live = [];
  }

  void _rebuildScene() => _scene = SpikeScene(List.of(_items));

  void _signal(PointerSignalEvent e) {
    if (e is PointerScrollEvent) {
      final f = e.scrollDelta.dy < 0 ? 1.1 : 1 / 1.1;
      _view = _view.zoomedByAt(e.localPosition.dx, e.localPosition.dy, f);
      _repaint.value++;
      setState(() {});
    }
  }

  void _setConfig() {
    _config = ArbitrationConfig(palmRadius: _palmRadius, touchDrawsWhenNoPen: _touchDraws);
    _arbiter = PointerArbiter(_config);
  }

  Map<String, Object?> _environment() {
    final v = View.of(context);
    return {
      'os': Platform.operatingSystem,
      'osVersion': Platform.operatingSystemVersion,
      'devicePixelRatio': v.devicePixelRatio,
      'physicalSize': [v.physicalSize.width, v.physicalSize.height],
      'config': {'palmRadius': _palmRadius, 'touchDrawsWhenNoPen': _touchDraws, 'palmGraceMicros': _config.palmGraceMicros},
      'note': 'Fill in device model and stylus model by hand; Flutter does not expose them.',
    };
  }

  Future<void> _export() async {
    final sw = Stopwatch()..start();
    final r = await renderSceneImage(_scene, scale: 2, background: const ui.Color(0xFFFFFFFF));
    final data = await r.image.toByteData(format: ui.ImageByteFormat.png);
    final result = (w: r.image.width, h: r.image.height, bytes: data!.lengthInBytes, scale: r.scale, ms: sw.elapsedMilliseconds.toString());
    r.image.dispose();
    setState(() => _lastExport = result);
  }

  @override
  Widget build(BuildContext context) {
    final pressureKinds = _probe.byKind.entries.map((e) {
      final k = e.value;
      return '${e.key.name}: ${k.events} ev, ${k.rawPressures.length} distinct pressures, raw ${k.rawMin?.toStringAsFixed(4)}..${k.rawMax?.toStringAsFixed(4)}, '
          'range ${k.reportedMin}..${k.reportedMax}, ~${k.medianMoveIntervalMicros == null ? '?' : (1e6 / k.medianMoveIntervalMicros!).toStringAsFixed(0)} Hz'
          '${k.radiusMax == null ? '' : ', contact r ${k.radiusMin!.toStringAsFixed(1)}..${k.radiusMax!.toStringAsFixed(1)}'}';
    }).join('\n');
    return Scaffold(
      appBar: AppBar(title: const Text('S1 playground'), actions: [
        IconButton(
          tooltip: 'Eraser (for mouse/touch; the pen eraser end always erases)',
          icon: Icon(_eraser ? Icons.auto_fix_off : Icons.edit),
          onPressed: () => setState(() => _eraser = !_eraser),
        ),
        IconButton(tooltip: 'Fit', icon: const Icon(Icons.fit_screen), onPressed: () {
          final b = _scene.bounds;
          if (b != null) setState(() => _view = ViewTransform.fit(b.l, b.t, b.r, b.b, _size.width, _size.height));
          _repaint.value++;
        }),
        IconButton(tooltip: 'Reset view', icon: const Icon(Icons.center_focus_strong), onPressed: () {
          setState(() => _view = const ViewTransform());
          _repaint.value++;
        }),
        IconButton(tooltip: 'Clear', icon: const Icon(Icons.delete_outline), onPressed: () {
          _items.clear();
          _rebuildScene();
          _repaint.value++;
          setState(() {});
        }),
        IconButton(tooltip: 'Export PNG (renders without the UI)', icon: const Icon(Icons.image), onPressed: _export),
        IconButton(
          tooltip: 'Copy input report to clipboard',
          icon: const Icon(Icons.copy),
          onPressed: () => Clipboard.setData(ClipboardData(text: _probe.report(_environment()))),
        ),
      ]),
      body: Column(children: [
        Expanded(
          child: LayoutBuilder(builder: (context, c) {
            _size = c.biggest;
            return Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: _apply,
              onPointerMove: _apply,
              onPointerUp: _apply,
              onPointerCancel: _apply,
              onPointerSignal: _signal,
              child: ClipRect(
                child: Stack(fit: StackFit.expand, children: [
                  RepaintBoundary(child: CustomPaint(painter: _CommittedPainter(_scene, _cache, () => _view, _repaint))),
                  RepaintBoundary(child: CustomPaint(painter: _LivePainter(() => _live, () => _view, () => _width, () => _liveErase, _repaint))),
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
              Text('view scale ${_view.scale.toStringAsFixed(3)}  items ${_items.length}  live samples ${_live.length}  arbiter: drawing=${_arbiter.drawing} penDown=${_arbiter.penDown} penSeen=${_arbiter.penSeen}'),
              if (pressureKinds.isNotEmpty) Text(pressureKinds),
              if (_lastExport != null) Text('export: ${_lastExport!.w}x${_lastExport!.h}px, ${_lastExport!.bytes} bytes PNG, ${_lastExport!.ms} ms, scale ${_lastExport!.scale}'),
              Text(_log.take(5).join('\n')),
              Wrap(spacing: 12, children: [
                Row(mainAxisSize: MainAxisSize.min, children: [
                  const Text('finger draws if no pen seen'),
                  Switch(value: _touchDraws, onChanged: (v) => setState(() {
                        _touchDraws = v;
                        _setConfig();
                      })),
                ]),
                Row(mainAxisSize: MainAxisSize.min, children: [
                  const Text('reject contact radius >= '),
                  DropdownButton<double?>(
                    dropdownColor: Colors.black87,
                    value: _palmRadius,
                    style: const TextStyle(color: Colors.white),
                    items: const [
                      DropdownMenuItem(value: null, child: Text('off')),
                      DropdownMenuItem(value: 15.0, child: Text('15')),
                      DropdownMenuItem(value: 25.0, child: Text('25')),
                      DropdownMenuItem(value: 40.0, child: Text('40')),
                    ],
                    onChanged: (v) => setState(() {
                      _palmRadius = v;
                      _setConfig();
                    }),
                  ),
                ]),
                Row(mainAxisSize: MainAxisSize.min, children: [
                  const Text('width'),
                  Slider(min: 1, max: 24, value: _width, onChanged: (v) => setState(() => _width = v)),
                ]),
              ]),
            ]),
          ),
        ),
      ]),
    );
  }
}

class _CommittedPainter extends CustomPainter {
  _CommittedPainter(this.scene, this.cache, this.view, Listenable repaint) : super(repaint: repaint);
  final SpikeScene scene;
  final RenderCache cache;
  final ViewTransform Function() view;

  @override
  void paint(Canvas canvas, Size size) {
    paintScene(canvas, view(), size, scene, cache, background: const Color(0xFFFFFFFF));
  }

  @override
  bool shouldRepaint(covariant _CommittedPainter old) => true;
}

class _LivePainter extends CustomPainter {
  _LivePainter(this.samples, this.view, this.width, this.erasing, Listenable repaint) : super(repaint: repaint);
  final List<StrokeSample> Function() samples;
  final ViewTransform Function() view;
  final double Function() width;
  final bool Function() erasing;

  @override
  void paint(Canvas canvas, Size size) {
    final s = samples();
    if (s.isEmpty) return;
    final v = view();
    final o = buildOutline(s, width() / v.scale);
    final path = toUiPath(o, dx: s.first.x, dy: s.first.y);
    final (tx, ty) = v.elementTranslation(s.first.x, s.first.y);
    canvas.save();
    canvas.translate(tx, ty);
    canvas.scale(v.scale);
    canvas.drawPath(path, Paint()..color = erasing() ? const Color(0x44FF0000) : const Color(0xFF1B1B1B));
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _LivePainter old) => true;
}

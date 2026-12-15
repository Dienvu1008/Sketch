import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show FramePhase;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:sketch_engine/sketch_engine.dart' as se;
import 'package:sketch_flutter/sketch_flutter.dart';

import 'bench.dart' show summarize;
import 'bench_gen.dart';

/// Rounded value, or null when it is not a finite number (JSON cannot carry NaN; a missing value must stay missing).
double? _r(double v, [int d = 2]) => v.isFinite ? double.parse(v.toStringAsFixed(d)) : null;

const _part = String.fromEnvironment('PART');
const _ns = String.fromEnvironment('NS');
const _ss = String.fromEnvironment('SS');

enum _Mode { vector, proxy }

/// Gesture bitmap proxy experiments (S3 spike). Everything here measures the proxy as a temporary rendering cache:
/// the scene stays the source of truth and the proxy is dropped whenever the scene object changes.
class ProxyBenchPage extends StatefulWidget {
  const ProxyBenchPage({super.key, this.auto = false, this.outPath});
  final bool auto;
  final String? outPath;

  @override
  State<ProxyBenchPage> createState() => _ProxyBenchPageState();
}

class _ProxyBenchPageState extends State<ProxyBenchPage> {
  var _scene = se.Scene.empty();
  var _dragBase = se.Scene.empty();
  var _dragSelection = se.Scene.empty();
  var _useDrag = false;
  var _paths = PathCache();
  final _proxy = GestureProxy(const ProxyConfig(minElements: 0));
  var _view = const se.ViewTransform();
  var _mode = _Mode.vector;
  final _tick = ValueNotifier<int>(0);
  final _overlayTick = ValueNotifier<int>(0);
  final _timings = <FrameTiming>[];
  final _record = <double>[];
  final _results = <Map<String, Object?>>[];
  var _usedProxy = 0, _usedVector = 0;
  var _lastStamp = 0;
  List<se.StrokeSample> _live = const [];
  Size _size = Size.zero;
  double _pr = 1;
  var _status = 'idle';
  var _running = false;

  @override
  void initState() {
    super.initState();
    SchedulerBinding.instance.addTimingsCallback(_timings.addAll);
    FlutterError.onError = (d) => _log('FLUTTER ERROR: ${d.exceptionAsString()}');
    if (widget.auto) WidgetsBinding.instance.addPostFrameCallback((_) => _run());
  }

  void _log(String m) {
    final p = widget.outPath;
    if (p != null) File('$p.log').writeAsStringSync('${DateTime.now().toIso8601String()} $m\n', mode: FileMode.append);
  }

  Future<void> _frame() => WidgetsBinding.instance.endOfFrame;

  Future<void> _settle([int ms = 500]) async {
    await Future<void>.delayed(Duration(milliseconds: ms));
    await _frame();
  }

  void _reset() {
    _timings.clear();
    _record.clear();
    _usedProxy = 0;
    _usedVector = 0;
  }

  int get _rss => ProcessInfo.currentRss;

  Future<({int frames, double seconds})> _drive(Duration d, int minFrames, void Function(double t) step, {bool committed = true}) async {
    final sw = Stopwatch()..start();
    var f = 0;
    while (sw.elapsed < d || f < minFrames) {
      step(sw.elapsedMicroseconds / 1e6);
      if (committed) _tick.value++;
      _overlayTick.value++;
      await _frame();
      f++;
    }
    return (frames: f, seconds: sw.elapsedMicroseconds / 1e6);
  }

  Future<(double, double)> _oneFrame(void Function() action) async {
    _timings.clear();
    final sw = Stopwatch()..start();
    action();
    _tick.value++;
    await _frame();
    final wall = sw.elapsedMicroseconds / 1000;
    await Future<void>.delayed(const Duration(milliseconds: 300));
    // Pick the engine's timing for the frame we caused by matching its vsync time with the time the painter recorded.
    double span = double.nan;
    var bestGap = 1 << 60;
    for (final t in _timings) {
      final gap = (t.timestampInMicroseconds(FramePhase.vsyncStart) - _lastStamp).abs();
      if (gap < bestGap) {
        bestGap = gap;
        span = t.totalSpan.inMicroseconds / 1000;
      }
    }
    if (bestGap > 20000) span = double.nan; // clocks do not line up: refuse to report a number we cannot trust
    return (wall, span);
  }
  Map<String, Object?> _stats(String name, int frames, double seconds, {int skip = 2}) {
    final t = _timings.skip(math.min(skip, math.max(0, _timings.length - 1))).toList();
    final total = [for (final x in t) x.totalSpan.inMicroseconds / 1000.0];
    return {
      'scenario': name,
      'frames': frames,
      'fps': _r(frames / seconds, 1),
      'totalMs': summarize(total),
      'rasterMs': summarize([for (final x in t) x.rasterDuration.inMicroseconds / 1000.0]),
      'recordMs': summarize(_record.skip(math.min(skip, math.max(0, _record.length - 1))).map((e) => e / 1000).toList()),
      'over13_5ms': total.where((e) => e > 13.5).length,
      'framesFromProxy': _usedProxy,
      'framesFromVector': _usedVector,
    };
  }

  se.ViewTransform _centered(double side, double s) => se.ViewTransform(scale: s, ox: _size.width / 2 - side / 2 * s, oy: _size.height / 2 - side / 2 * s);

  Future<void> _run() async {
    if (_running) return;
    _running = true;
    setState(() => _status = 'running');
    final env = <String, Object?>{
      'when': DateTime.now().toIso8601String(),
      'os': Platform.operatingSystem,
      'osVersion': Platform.operatingSystemVersion,
      'cpus': Platform.numberOfProcessors,
      'buildMode': kReleaseMode ? 'release' : (kProfileMode ? 'profile' : 'debug'),
      'devicePixelRatio': View.of(context).devicePixelRatio,
      'logicalSize': [_size.width, _size.height],
      'displayRefreshHz': View.of(context).display.refreshRate,
    };
    try {
      await _suite();
    } catch (e, st) {
      _results.add({'error': '$e', 'stack': '$st'});
    }
    String report;
    try {
      report = const JsonEncoder.withIndent('  ').convert({'environment': env, 'results': _results});
    } catch (e) {
      _log('REPORT ENCODING FAILED: $e');
      report = jsonEncode({'environment': env, 'error': 'report encoding failed: $e', 'results': _results.map((r) => r.toString()).toList()});
    }
    if (widget.outPath != null) {
      File(widget.outPath!).createSync(recursive: true);
      File(widget.outPath!).writeAsStringSync(report);
    }
    setState(() => _status = 'done');
    _running = false;
    await Clipboard.setData(ClipboardData(text: report));
    if (widget.auto) exit(0);
  }

  Future<se.Scene> _load(int n) async => genScene(GenSpec(strokes: n, meanSamples: n >= 50000 ? 30 : 100));

  Future<void> _suite() async {
    for (final n in _part == 'late' ? <int>[] : (_ns.isEmpty ? [1000, 10000, 50000] : _ns.split(',').map(int.parse).toList())) {
      final scene = await _load(n);
      final side = GenSpec(strokes: n).side;
      _paths = PathCache();
      _proxy.invalidate();
      setState(() {
        _scene = scene;
        _useDrag = false;
        _mode = _Mode.vector;
      });
      for (final s in (_ss.isEmpty ? [1.0, 0.25, 0.05] : _ss.split(',').map(double.parse).toList())) {
        final v0 = _centered(side, s);
        final tag = 'n=$n scale=$s';
        setState(() {
          _view = v0;
          _status = 'warm $tag';
        });
        _log('warm $tag');
        // Warm the path cache with a few real frames so vector numbers are steady-state.
        for (var i = 0; i < 4; i++) {
          _tick.value++;
          await _frame();
        }
        await _settle();

        // Proxy creation and refresh.
        final rss0 = _rss;
        final cap1 = await _proxy.capture(scene: scene, view: v0, viewport: _size, pixelRatio: _pr, paths: _paths);
        final rssAfter = _rss;
        final cap2 = await _proxy.capture(scene: scene, view: v0, viewport: _size, pixelRatio: _pr, paths: _paths);
        _results.add({
          'scenario': 'capture $tag',
          'firstRecordMs': _r(cap1.recordMicros / 1000),
          'firstImageMs': _r(cap1.imageMicros / 1000),
          'secondRecordMs': _r(cap2.recordMicros / 1000),
          'secondImageMs': _r(cap2.imageMicros / 1000),
          'imageMB': _r(cap2.plan.bytes / 1048576, 1),
          'pixels': '${cap2.plan.pixelWidth}x${cap2.plan.pixelHeight}',
          'rssDeltaMB': ((rssAfter - rss0) / 1048576).round(),
        });

        // Gesture frames: pan and zoom, vector against proxy.
        Future<void> gesture(String kind, _Mode mode, void Function(double) step) async {
          _log('gesture $kind ${mode.name} $tag');
          setState(() {
            _mode = mode;
            _view = v0;
            _status = '$kind ${mode.name} $tag';
          });
          await _settle(300);
          _reset();
          final r = await _drive(const Duration(milliseconds: 2500), 12, step);
          await Future<void>.delayed(const Duration(milliseconds: 500));
          _results.add({..._stats('$kind ${mode.name} $tag', r.frames, r.seconds), 'kind': kind, 'mode': mode.name, 'n': n, 'scale': s});
        }

        void pan(double t) => _view = v0.panned(math.cos(t * 1.3) * _size.width * 0.4, math.sin(t * 1.3) * _size.height * 0.4);
        void zoom(double t) => _view = v0.zoomedByAt(_size.width / 2, _size.height / 2, math.exp(math.log(2) * math.sin(t * 1.2)));
        for (final mode in _Mode.values) {
          await gesture('pan', mode, pan);
        }
        for (final mode in _Mode.values) {
          await gesture('zoom 0.5-2x', mode, zoom);
        }

        _log('entry $tag');
        // First frame of a gesture and the return to accurate rendering, median of 5. "wall" ends when the UI thread
        // finishes the frame; "span" is the engine's build+raster time for that frame (what the user waits for).
        final keys = ['vector', 'proxy', 'captureOnDemand', 'returnToAccurate'];
        final wall = {for (final k in keys) k: <double>[]}, span = {for (final k in keys) k: <double>[]};
        for (var rep = 0; rep < 5; rep++) {
          _log('entry rep $rep: vector');
          setState(() {
            _mode = _Mode.vector;
            _view = v0;
          });
          _tick.value++;
          await _frame();
          await _settle(250);
          var r = await _oneFrame(() => setState(() => _view = v0.panned(20, 10)));
          wall['vector']!.add(r.$1);
          span['vector']!.add(r.$2);

          _log('entry rep $rep: proxy capture');
          await _proxy.capture(scene: scene, view: v0, viewport: _size, pixelRatio: _pr, paths: _paths);
          _log('entry rep $rep: proxy frame');
          setState(() {
            _mode = _Mode.proxy;
            _view = v0;
          });
          _tick.value++;
          await _frame();
          await _settle(250);
          r = await _oneFrame(() => setState(() => _view = v0.panned(20, 10)));
          wall['proxy']!.add(r.$1);
          span['proxy']!.add(r.$2);

          _log('entry rep $rep: on-demand');
          _proxy.invalidate();
          final sw = Stopwatch()..start();
          await _proxy.capture(scene: scene, view: v0, viewport: _size, pixelRatio: _pr, paths: _paths);
          final captureMs = sw.elapsedMicroseconds / 1000;
          r = await _oneFrame(() => setState(() => _view = v0.panned(20, 10)));
          wall['captureOnDemand']!.add(captureMs + r.$1);
          span['captureOnDemand']!.add(captureMs + r.$2);

          _log('entry rep $rep: return');
          setState(() => _view = v0.panned(120, -60));
          _tick.value++;
          await _frame();
          await _settle(250);
          r = await _oneFrame(() => setState(() => _mode = _Mode.vector));
          wall['returnToAccurate']!.add(r.$1);
          span['returnToAccurate']!.add(r.$2);
        }
        double med(List<double> l) {
          final f = l.where((v) => v.isFinite).toList()..sort();
          return f.isEmpty ? double.nan : f[f.length ~/ 2];
        }
        _results.add({
          'scenario': 'gesture entry $tag',
          'n': n,
          'scale': s,
          'trials': 5,
          for (final k in keys) '${k}WallMs': _r(med(wall[k]!)),
          for (final k in keys) '${k}SpanMs': _r(med(span[k]!)),
          for (final k in keys) '${k}SpanMatched': span[k]!.where((v) => v.isFinite).length,
        });
      }
    }
    if (_part == 'main') return;
    _log('memory configs');
    // Memory and cost at other viewport sizes and pixel ratios (10,000 strokes, scale 1).
    final scene = await _load(10000);
    final side = GenSpec(strokes: 10000).side;
    _paths = PathCache();
    for (final (name, w, h, pr) in [
      ('desktop 1264x625 @1', 1264.0, 625.0, 1.0),
      ('desktop 1920x1080 @1', 1920.0, 1080.0, 1.0),
      ('desktop 4k @1', 3840.0, 2160.0, 1.0),
      ('phone FHD+ @2.75', 1080 / 2.75, 2280 / 2.75, 2.75),
      ('phone QHD+ @3.5', 1440 / 3.5, 3040 / 3.5, 3.5),
      ('tablet @2', 1280.0, 800.0, 2.0),
    ]) {
      final p = GestureProxy(const ProxyConfig(minElements: 0));
      final view = se.ViewTransform(scale: 1, ox: w / 2 - side / 2, oy: h / 2 - side / 2);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      final before = _rss;
      final c1 = await p.capture(scene: scene, view: view, viewport: Size(w, h), pixelRatio: pr, paths: _paths);
      final after = _rss;
      final c2 = await p.capture(scene: scene, view: view, viewport: Size(w, h), pixelRatio: pr, paths: _paths);
      p.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 400));
      final emptyProxy = GestureProxy(const ProxyConfig(minElements: 0));
      final e0 = _rss;
      await emptyProxy.capture(scene: se.Scene.empty(), view: view, viewport: Size(w, h), pixelRatio: pr, paths: PathCache());
      final imageOnly = _rss - e0;
      emptyProxy.dispose();
      _results.add({
        'scenario': 'memory $name',
        'imageOnlyRssDeltaMB': (imageOnly / 1048576).round(),
        'plan': '${c2.plan.pixelWidth}x${c2.plan.pixelHeight} margin ${c2.plan.margin.toStringAsFixed(2)} quality ${c2.plan.quality.toStringAsFixed(2)}',
        'imageMB': _r(c2.plan.bytes / 1048576, 1),
        'firstCaptureMs': _r((c1.recordMicros + c1.imageMicros) / 1000),
        'secondCaptureMs': _r((c2.recordMicros + c2.imageMicros) / 1000),
        'rssDeltaMB': ((after - before) / 1048576).round(),
      });
    }

    _log('edit invalidation');
    // Edits while a proxy exists: a committed stroke invalidates it; cost of the next frame and of recapturing.
    setState(() {
      _scene = scene;
      _mode = _Mode.proxy;
      _view = _centered(side, 1);
      _status = 'edit invalidation';
    });
    _paths = PathCache();
    await _settle();
    await _proxy.capture(scene: scene, view: _view, viewport: _size, pixelRatio: _pr, paths: _paths);
    final editor = se.SketchEditor(scene);
    final stroke = se.inkElementFromDocumentSamples('new', [for (var i = 0; i < 80; i++) se.StrokeSample(side / 2 + i * 2.0, side / 2 + math.sin(i / 8) * 20, i * 8000, pressure: 0.5)], brush: const se.BrushConfig(), color: 0xFF000000)!;
    var sw = Stopwatch()..start();
    editor.apply(se.Edits.add('layer-1', stroke));
    final opMs = sw.elapsedMicroseconds / 1000;
    final stillValid = _proxy.canServe(editor.scene, _view, _size, _pr);
    sw = Stopwatch()..start();
    setState(() => _scene = editor.scene);
    _tick.value++;
    await _frame();
    final frameAfterCommit = sw.elapsedMicroseconds / 1000;
    sw = Stopwatch()..start();
    await _proxy.capture(scene: editor.scene, view: _view, viewport: _size, pixelRatio: _pr, paths: _paths);
    _results.add({'scenario': 'edit invalidation n=10000', 'commitOperationMs': _r(opMs), 'proxyStillValidAfterEdit': stillValid, 'firstFrameAfterCommitMs': _r(frameAfterCommit), 'recaptureMs': _r(sw.elapsedMicroseconds / 1000)});

    _log('selection drag');
    // Dragging a selection: edit the scene every frame, or keep the committed layer still and move only the selection.
    final ids = [for (var i = 0; i < 20; i++) 's${4000 + i * 7}'];
    for (final split in [false, true]) {
      final ed = se.SketchEditor(scene);
      _proxy.invalidate();
      setState(() {
        _mode = _Mode.vector;
        _useDrag = split;
        _scene = scene;
        _view = _centered(side, 1);
        _status = 'selection drag ${split ? 'split layers' : 'edit scene each frame'}';
      });
      if (split) {
        final removed = se.Edits.remove(scene, ids).apply(scene).scene;
        setState(() {
          _dragBase = removed;
          _dragSelection = se.Scene(layers: const [se.Layer(id: 'sel', elementIds: [])], elements: const {});
        });
      }
      await _settle();
      final selected = {for (final id in ids) id: scene.element(id)!};
      var edited = scene;
      _reset();
      final r = await _drive(const Duration(milliseconds: 2500), 12, (t) {
        final dx = math.sin(t * 2) * 80, dy = math.cos(t * 2) * 60;
        if (split) {
          final moved = {for (final e in selected.entries) e.key: e.value.withFrame(e.value.frame.translated(dx, dy))};
          _dragSelection = se.Scene(layers: [se.Layer(id: 'sel', elementIds: ids)], elements: moved);
        } else {
          ed.begin('drag');
          ed.apply(se.Edits.translate(scene, ids, dx, dy));
          edited = ed.scene;
          ed.rollback();
          _scene = edited;
        }
      }, committed: !split);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      _results.add({..._stats('selection drag n=10000, 20 strokes, ${split ? 'committed layer still + selection overlay' : 'scene edited every frame'}', r.frames, r.seconds), 'split': split});
    }
    // Drawing a stroke over a large scene: the committed layer is not repainted in either case, but a recorded layer is
    // replayed by the GPU every frame, whereas a bitmap is one image draw.
    _log('draw over committed layer');
    for (final asProxy in [false, true]) {
      _proxy.invalidate();
      setState(() {
        _scene = scene;
        _useDrag = false;
        _mode = asProxy ? _Mode.proxy : _Mode.vector;
        _view = _centered(side, 1);
        _live = const [];
        _status = 'drawing over ${asProxy ? 'bitmap' : 'recorded'} layer';
      });
      _tick.value++;
      await _frame();
      if (asProxy) {
        await _proxy.capture(scene: scene, view: _view, viewport: _size, pixelRatio: _pr, paths: _paths);
        _tick.value++;
        await _frame();
      }
      await _settle();
      final start = _view.toDocument(_size.width / 2, _size.height / 2);
      var t0 = 0;
      _reset();
      final r = await _drive(const Duration(seconds: 3), 20, (t) {
        for (var k = 0; k < 2; k++) {
          final i = _live.length;
          if (i >= 600) {
            _live = [];
            continue;
          }
          _live = [..._live, se.StrokeSample(start.$1 + i * 1.2, start.$2 + 40 * math.sin(i / 14), t0, pressure: 0.3 + 0.5 * (0.5 + 0.5 * math.sin(i / 30)))];
          t0 += 8333;
        }
      }, committed: false);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      _results.add({..._stats('draw live stroke over committed layer n=10000 (${asProxy ? 'bitmap' : 'recorded vector'})', r.frames, r.seconds), 'committedAsBitmap': asProxy});
      _live = const [];
    }

    // Selection drag with the unselected strokes held as a bitmap.
    _log('selection drag over bitmap');
    {
      final ids2 = [for (var i = 0; i < 20; i++) 's${4000 + i * 7}'];
      final removed = se.Edits.remove(scene, ids2).apply(scene).scene;
      _proxy.invalidate();
      setState(() {
        _useDrag = true;
        _dragBase = removed;
        _mode = _Mode.proxy;
        _view = _centered(side, 1);
        _status = 'selection drag over bitmap';
      });
      final sw2 = Stopwatch()..start();
      await _proxy.capture(scene: removed, view: _view, viewport: _size, pixelRatio: _pr, paths: _paths);
      final captureMs = sw2.elapsedMicroseconds / 1000;
      _tick.value++;
      await _frame();
      await _settle();
      final selected = {for (final id in ids2) id: scene.element(id)!};
      _reset();
      final r = await _drive(const Duration(milliseconds: 2500), 12, (t) {
        final dx = math.sin(t * 2) * 80, dy = math.cos(t * 2) * 60;
        _dragSelection = se.Scene(layers: [se.Layer(id: 'sel', elementIds: ids2)], elements: {for (final e in selected.entries) e.key: e.value.withFrame(e.value.frame.translated(dx, dy))});
      }, committed: false);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      _results.add({..._stats('selection drag n=10000, 20 strokes, unselected strokes as bitmap', r.frames, r.seconds), 'bitmapCaptureAtDragStartMs': _r(captureMs)});
    }
    setState(() {
      _useDrag = false;
      _scene = scene;
    });
  }

  @override
  Widget build(BuildContext context) {
    _pr = View.of(context).devicePixelRatio;
    return Scaffold(
      appBar: AppBar(title: Text('Proxy benchmark: $_status'), actions: [IconButton(icon: const Icon(Icons.play_arrow), onPressed: _running ? null : _run)]),
      body: LayoutBuilder(builder: (context, c) {
        _size = c.biggest;
        return ClipRect(
          child: Stack(fit: StackFit.expand, children: [
            RepaintBoundary(child: CustomPaint(painter: _CommittedPainter(this, _tick))),
            RepaintBoundary(child: CustomPaint(painter: _OverlayPainter(this, _overlayTick))),
            RepaintBoundary(child: CustomPaint(painter: LiveStrokePainter(samples: () => _live, view: () => _view, brush: () => const se.BrushConfig(width: 4), color: () => 0xFF000000, repaint: _overlayTick))),
          ]),
        );
      }),
    );
  }
}

class _CommittedPainter extends CustomPainter {
  _CommittedPainter(this.s, Listenable l) : super(repaint: l);
  final _ProxyBenchPageState s;

  @override
  void paint(Canvas canvas, Size size) {
    final sw = Stopwatch()..start();
    s._lastStamp = SchedulerBinding.instance.currentSystemFrameTimeStamp.inMicroseconds;
    canvas.drawRect(Offset.zero & size, Paint()..color = const Color(0xFFFFFFFF));
    final scene = s._useDrag ? s._dragBase : s._scene;
    if (s._mode == _Mode.proxy && s._proxy.canServe(scene, s._view, size, s._pr)) {
      s._proxy.paint(canvas, s._view);
      s._usedProxy++;
    } else {
      final sink = FlutterRenderSink(canvas, s._view, paths: s._paths);
      se.walkScene(scene, sink, options: se.RenderOptions(viewRect: s._view.visibleDocument(size.width, size.height)));
      s._usedVector++;
    }
    s._record.add(sw.elapsedMicroseconds.toDouble());
  }

  @override
  bool shouldRepaint(covariant CustomPainter old) => true;
}

class _OverlayPainter extends CustomPainter {
  _OverlayPainter(this.s, Listenable l) : super(repaint: l);
  final _ProxyBenchPageState s;

  @override
  void paint(Canvas canvas, Size size) {
    if (!s._useDrag) return;
    final sink = FlutterRenderSink(canvas, s._view, paths: PathCache());
    se.walkScene(s._dragSelection, sink);
  }

  @override
  bool shouldRepaint(covariant CustomPainter old) => true;
}

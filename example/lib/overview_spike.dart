import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:sketch_engine/sketch_engine.dart' as se;
import 'package:sketch_flutter/sketch_flutter.dart';

import 'bench.dart' show summarize;
import 'editor_bench.dart' show editorScene, sideOf;

// SPIKE (S4-3b), not a production feature: is a low-resolution overview bitmap worth adding to the layered cache for
// deep zoom-out and zoom-in? Three renderers are compared on the same scenes and scripts:
//
//   A layered:  the current editor policy. The layered cache when it can serve, otherwise vector frames; a one-shot
//               capture 250 ms after the view stops.
//   B overview: as A, but when the cache cannot serve and the view is at or below the overview's own scale, the overview
//               bitmap (all content, rendered once at a fit-to-content scale, longer side 2048 device px) is drawn
//               instead of vectors. Zoomed in past it, vectors as in A.
//   C progressive: as B, but the overview is also drawn upscaled (blurry) as a preview at any scale until the sharp
//               capture lands. Faster, less faithful.
//
// The overview is derived: valid only for the exact scene object it was rendered from (an edit makes it stale and it is
// regenerated at idle), and z-order and transparency are the vector walker's own, because it is a plain render.
//
//   flutter build windows --profile --dart-define=AUTO=bench --dart-define=SUITE=overview --dart-define=OUT=D:/path/result.json

double? _r(double v, [int d = 2]) => v.isFinite ? double.parse(v.toStringAsFixed(d)) : null;

enum _Mode { layered, overview, progressive }

class _Images implements SketchImageResolver {
  final Map<String, ui.Image> map = {};
  @override
  ui.Image? imageFor(se.AssetRef asset) => map[asset.id];
}

/// The spike's overview: all content of one scene at one low scale.
class OverviewBitmap {
  ui.Image? image;
  se.Scene? scene;
  se.Rect? bounds;
  double scale = 0; // document units -> logical px of the overview
  double pixelRatio = 1;
  int generationMicros = 0;
  int generations = 0;

  int get bytes => image == null ? 0 : image!.width * image!.height * 4;
  bool validFor(se.Scene s) => image != null && identical(s, scene);

  Future<void> generate(se.Scene s, PathCache paths, SketchImageResolver images, double pr, {int maxSidePx = 2048}) async {
    final b = s.contentBounds;
    if (b == null) return;
    final sw = Stopwatch()..start();
    final sc = maxSidePx / pr / math.max(b.width, b.height);
    final w = (b.width * sc * pr).ceil(), h = (b.height * sc * pr).ceil();
    final rec = ui.PictureRecorder();
    final c = Canvas(rec)..scale(pr);
    final v = se.ViewTransform(scale: sc, ox: -b.left * sc, oy: -b.top * sc);
    c.drawRect(Rect.fromLTWH(0, 0, w / pr, h / pr), Paint()..color = Colors.white);
    se.walkScene(s, FlutterRenderSink(c, v, paths: paths, images: images));
    final pic = rec.endRecording();
    final img = await pic.toImage(w, h);
    pic.dispose();
    image?.dispose();
    image = img;
    scene = s;
    bounds = b;
    scale = sc;
    pixelRatio = pr;
    generationMicros = sw.elapsedMicroseconds;
    generations++;
  }

  /// Draws the overview for [view]. [upscale] allows views more zoomed in than the overview's own scale.
  bool paint(Canvas canvas, Size size, se.ViewTransform view, {bool upscale = false}) {
    final img = image, b = bounds;
    if (img == null || b == null) return false;
    final k = view.scale / scale;
    if (k > 1.0001 && !upscale) return false;
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
    final (x, y) = view.toScreen(b.left, b.top);
    canvas.save();
    canvas.translate(x, y);
    canvas.scale(k / pixelRatio);
    canvas.drawImage(img, Offset.zero, Paint()..filterQuality = FilterQuality.medium);
    canvas.restore();
    return true;
  }

  void dispose() {
    image?.dispose();
    image = null;
  }
}

class OverviewSpikePage extends StatefulWidget {
  const OverviewSpikePage({super.key, this.auto = false, this.outPath, this.exitWhenDone = false});
  final bool auto;
  final String? outPath;
  final bool exitWhenDone;
  @override
  State<OverviewSpikePage> createState() => _OverviewSpikeState();
}

class _OverviewSpikeState extends State<OverviewSpikePage> {
  var _scene = se.Scene.empty();
  var _paths = PathCache();
  final _images = _Images();
  final _cache = LayeredSceneCache(const ProxyConfig(minElements: 0));
  final _overview = OverviewBitmap();
  var _view = const se.ViewTransform();
  var _mode = _Mode.layered;
  final _tick = ValueNotifier<int>(0);
  final _timings = <FrameTiming>[];
  final _results = <Map<String, Object?>>[];
  Size _size = Size.zero;
  double _pr = 1;
  var _status = 'idle';
  int _cacheFrames = 0, _overviewFrames = 0, _vectorFrames = 0;
  bool _capturing = false;
  DateTime _lastViewChange = DateTime.now();
  final List<List<se.StrokeSample>> _liveStroke = [];

  @override
  void initState() {
    super.initState();
    SchedulerBinding.instance.addTimingsCallback(_timings.addAll);
    if (widget.auto) WidgetsBinding.instance.addPostFrameCallback((_) => _run());
  }

  Future<void> _frame() {
    SchedulerBinding.instance.scheduleFrame();
    return WidgetsBinding.instance.endOfFrame;
  }

  void _setView(se.ViewTransform v) {
    _view = v;
    _lastViewChange = DateTime.now();
    _tick.value++;
  }

  void _reset() {
    _timings.clear();
    _cacheFrames = _overviewFrames = _vectorFrames = 0;
  }

  Map<String, Object?> _stats(String name) {
    final t = _timings.skip(math.min(2, math.max(0, _timings.length - 1))).toList();
    final total = [for (final x in t) x.totalSpan.inMicroseconds / 1000.0];
    return {
      'scenario': name,
      'mode': _mode.name,
      'frames': t.length,
      'totalMs': summarize(total),
      'over33ms': total.where((e) => e > 33.4).length,
      'framesFromCache': _cacheFrames,
      'framesFromOverview': _overviewFrames,
      'framesFromVector': _vectorFrames,
    };
  }

  /// The editor's idle rule, reproduced: 250 ms after the view stops, a one-shot capture when the cache cannot serve.
  Future<void> _idleCapture() async {
    if (_capturing) return;
    if (DateTime.now().difference(_lastViewChange).inMilliseconds < 250) return;
    if (_cache.canServe(_scene, _view, _size, _pr) && _cache.isSharpAt(_view)) return;
    _capturing = true;
    final order = paintOrder(_scene);
    await _cache.capture(scene: _scene, view: _view, viewport: _size, pixelRatio: _pr, paths: _paths, images: _images, liveStart: order.length, liveEnd: order.length, chunkBudgetMicros: 1 << 40, maxElementsPerChunk: 1 << 30);
    _capturing = false;
    _tick.value++;
  }

  Future<void> _idleOverview() async {
    if (_mode == _Mode.layered || _overview.validFor(_scene) || _capturing) return;
    if (DateTime.now().difference(_lastViewChange).inMilliseconds < 250) return;
    _capturing = true;
    await _overview.generate(_scene, _paths, _images, _pr);
    _capturing = false;
    _tick.value++;
  }

  Future<double?> _untilSharp(Duration limit, {void Function(double ms)? firstUsable}) async {
    final sw = Stopwatch()..start();
    var reported = false;
    while (sw.elapsed < limit) {
      await _frame();
      if (!reported && firstUsable != null && (_cacheFrames + _overviewFrames) > 0) {
        reported = true;
        firstUsable(sw.elapsedMicroseconds / 1000);
      }
      await _idleCapture();
      await _idleOverview();
      if (_cache.canServe(_scene, _view, _size, _pr) && _cache.isSharpAt(_view)) return sw.elapsedMicroseconds / 1000;
      await Future<void>.delayed(const Duration(milliseconds: 8));
    }
    return null;
  }

  Future<Uint8List> _shot(void Function(Canvas) draw) async {
    final rec = ui.PictureRecorder();
    final c = Canvas(rec)..scale(_pr);
    draw(c);
    final img = await rec.endRecording().toImage((_size.width * _pr).round(), (_size.height * _pr).round());
    final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
    img.dispose();
    return bd!.buffer.asUint8List();
  }

  void _vector(Canvas c, se.ViewTransform v) {
    c.drawRect(Offset.zero & _size, Paint()..color = Colors.white);
    se.walkScene(_scene, FlutterRenderSink(c, v, paths: _paths, images: _images), options: se.RenderOptions(viewRect: v.visibleDocument(_size.width, _size.height)));
  }

  /// Mean absolute channel difference and a sharpness ratio (mean horizontal gradient of the candidate over the
  /// reference; 1 = as crisp, below 1 = blurrier).
  Map<String, Object?> _compare(Uint8List ref, Uint8List cand) {
    var sum = 0, mx = 0;
    double gRef = 0, gCand = 0;
    final w = (_size.width * _pr).round();
    for (var i = 0; i < ref.length; i++) {
      final d = (ref[i] - cand[i]).abs();
      sum += d;
      if (d > mx) mx = d;
      if (i % 4 == 1 && (i ~/ 4) % w != 0) {
        gRef += (ref[i] - ref[i - 4]).abs();
        gCand += (cand[i] - cand[i - 4]).abs();
      }
    }
    return {'meanAbsDiff': _r(sum / ref.length, 3), 'maxDiff': mx, 'sharpnessRatio': _r(gRef == 0 ? 1 : gCand / gRef, 3)};
  }

  Future<void> _run() async {
    setState(() => _status = 'running');
    await Future<void>.delayed(const Duration(milliseconds: 500));
    if (!mounted) return;
    final view = View.of(context);
    _pr = view.devicePixelRatio;
    final env = <String, Object?>{
      'when': DateTime.now().toIso8601String(),
      'os': Platform.operatingSystem,
      'osVersion': Platform.operatingSystemVersion,
      'cpus': Platform.numberOfProcessors,
      'buildMode': kReleaseMode ? 'release' : (kProfileMode ? 'profile' : 'debug'),
      'devicePixelRatio': _pr,
      'logicalSize': [_size.width, _size.height],
      'displayRefreshHz': view.display.refreshRate,
      'spike': 'overview bitmap (S4-3b); not a production feature',
    };
    try {
      final pics = <se.StoredAsset>[];
      for (var k = 0; k < 4; k++) {
        pics.add(se.importImage(await _png(1024, 768, k)).asset!);
      }
      for (final a in pics) {
        final codec = await ui.instantiateImageCodec(a.bytes!);
        _images.map[a.ref.id] = (await codec.getNextFrame()).image;
      }
      for (final n in [2000, 10000]) {
        await _suite(n, [for (final a in pics) a.ref]);
      }
    } catch (e, st) {
      _results.add({'error': '$e', 'stack': '$st'});
    }
    final report = const JsonEncoder.withIndent('  ').convert({'environment': env, 'results': _results});
    if (widget.outPath != null) File(widget.outPath!).writeAsStringSync(report);
    if (mounted) setState(() => _status = 'done');
    await Clipboard.setData(ClipboardData(text: report));
    if (widget.exitWhenDone) exit(0);
  }

  Future<Uint8List> _png(int w, int h, int seed) async {
    final rng = math.Random(seed);
    final rec = ui.PictureRecorder();
    final cv = Canvas(rec);
    cv.drawRect(Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()), Paint()..shader = ui.Gradient.linear(Offset.zero, Offset(w.toDouble(), h.toDouble()), [Color(0xFF000000 | rng.nextInt(0xFFFFFF)), const Color(0xFFFFFFFF)]));
    for (var i = 0; i < 40; i++) {
      cv.drawCircle(Offset(rng.nextDouble() * w, rng.nextDouble() * h), 10 + rng.nextDouble() * 60, Paint()..color = Color(0x88000000 | rng.nextInt(0xFFFFFF)));
    }
    final img = await rec.endRecording().toImage(w, h);
    final bd = await img.toByteData(format: ui.ImageByteFormat.png);
    img.dispose();
    return bd!.buffer.asUint8List();
  }

  Future<void> _suite(int n, List<se.AssetRef> images) async {
    final tag = 'n=$n';
    final scene = editorScene(n, images: images, frames: true);
    final side = sideOf(n);
    final v0 = se.ViewTransform(scale: 1, ox: _size.width / 2 - side / 2, oy: _size.height / 2 - side / 2);
    for (final m in _Mode.values) {
      _scene = scene;
      _paths = PathCache();
      _cache.invalidate();
      _overview.dispose();
      _mode = m;
      _setView(v0);
      await _untilSharp(const Duration(seconds: 10));
      // Overview generation (B, C): measured once per scene.
      if (m != _Mode.layered) {
        await _overview.generate(_scene, _paths, _images, _pr);
        _results.add({'scenario': 'overview generation $tag', 'mode': m.name, 'ms': _r(_overview.generationMicros / 1000, 1), 'overviewMB': _r(_overview.bytes / 1048576, 1), 'overviewScale': _r(_overview.scale, 3), 'layeredCacheMB': _r(_cache.bytes / 1048576, 1)});
      }
      final mid = Offset(_size.width / 2, _size.height / 2);
      // Deep zoom-out over 1 s to 0.1, then stop.
      _reset();
      var sw = Stopwatch()..start();
      while (sw.elapsed < const Duration(seconds: 1)) {
        _setView(v0.zoomedAt(mid.dx, mid.dy, math.pow(0.1, math.min(1.0, sw.elapsedMicroseconds / 1e6)).toDouble()));
        await _frame();
      }
      _setView(v0.zoomedAt(mid.dx, mid.dy, 0.1));
      final zoomOut = _stats('zoom out to 0.1 $tag');
      _reset();
      double? firstUsable;
      final sharpOut = await _untilSharp(const Duration(seconds: 10), firstUsable: (ms) => firstUsable = ms);
      _results.add({...zoomOut, 'afterStop': _stats('stationary at 0.1 $tag'), 'msToFirstCachedOrOverviewFrame': _r(firstUsable ?? double.nan, 0), 'msToFullQuality': _r(sharpOut ?? double.nan, 0)});
      // Sharpness at 0.1 and 0.3 (no layered cache at those scales right after a zoom): what would be shown.
      if (m != _Mode.layered) {
        for (final s in [0.1, 0.3, 0.6]) {
          final v = v0.zoomedAt(mid.dx, mid.dy, s);
          final ref = await _shot((c) => _vector(c, v));
          final cand = await _shot((c) => _overview.paint(c, _size, v, upscale: true) ? null : _vector(c, v));
          _results.add({'scenario': 'overview fidelity at scale $s $tag', 'mode': m.name, 'overviewScale': _r(_overview.scale, 3), ..._compare(ref, cand)});
        }
      }
      // Zoom back in to 1 over 1 s, then stop.
      _reset();
      final vOut = _view;
      sw = Stopwatch()..start();
      while (sw.elapsed < const Duration(seconds: 1)) {
        _setView(vOut.zoomedAt(mid.dx, mid.dy, vOut.scale * math.pow(10, math.min(1.0, sw.elapsedMicroseconds / 1e6)).toDouble()));
        await _frame();
      }
      _setView(v0);
      final zoomIn = _stats('zoom in to 1 $tag');
      _reset();
      firstUsable = null;
      final sharpIn = await _untilSharp(const Duration(seconds: 10), firstUsable: (ms) => firstUsable = ms);
      _results.add({...zoomIn, 'afterStop': _stats('stationary at 1 $tag'), 'msToFirstCachedOrOverviewFrame': _r(firstUsable ?? double.nan, 0), 'msToFullQuality': _r(sharpIn ?? double.nan, 0)});
      // Editing while zoomed out: four strokes at 0.15; each commit makes the cache and the overview stale. The
      // overview (B, C) is regenerated at idle; frames during the strokes and during regeneration are measured.
      _setView(v0.zoomedAt(mid.dx, mid.dy, 0.15));
      await _untilSharp(const Duration(seconds: 10));
      if (m != _Mode.layered) await _overview.generate(_scene, _paths, _images, _pr);
      _reset();
      final gen0 = _overview.generations;
      for (var k = 0; k < 4; k++) {
        final pts = <se.StrokeSample>[];
        final start = _view.toDocument(_size.width * (0.2 + 0.15 * k), _size.height * 0.4);
        final sw2 = Stopwatch()..start();
        while (sw2.elapsed < const Duration(milliseconds: 400)) {
          final t = sw2.elapsedMicroseconds / 1e6;
          pts.add(se.StrokeSample(start.$1 + t * 600, start.$2 + math.sin(t * 15) * 80, sw2.elapsedMicroseconds));
          _liveStroke
            ..clear()
            ..add(pts);
          _tick.value++;
          await _frame();
        }
        _liveStroke.clear();
        final el = se.inkElementFromDocumentSamples('w$k-${DateTime.now().microsecondsSinceEpoch}', pts, brush: const se.BrushConfig(width: 20), color: 0xFFB3261E)!;
        _scene = se.Edits.add('layer-1', el).apply(_scene).scene;
        _tick.value++;
        final idle = Stopwatch()..start();
        while (idle.elapsed < const Duration(milliseconds: 400)) {
          await _frame();
          await _idleCapture();
          await _idleOverview();
        }
      }
      _results.add({..._stats('write 4 strokes at 0.15 with regeneration $tag'), 'overviewRegenerations': _overview.generations - gen0, 'lastOverviewGenerationMs': _r(_overview.generationMicros / 1000, 1)});
      _results.add({'scenario': 'memory $tag', 'mode': m.name, 'layeredCacheMB': _r(_cache.bytes / 1048576, 1), 'overviewMB': _r(_overview.bytes / 1048576, 1), 'rssMB': _r(ProcessInfo.currentRss / 1048576, 0)});
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Column(children: [
        Text('Overview spike: $_status'),
        Expanded(
          child: LayoutBuilder(builder: (context, cons) {
            _size = cons.biggest;
            return CustomPaint(size: cons.biggest, painter: _SpikePainter(this));
          }),
        ),
      ]),
    );
  }

  @override
  void dispose() {
    _cache.dispose();
    _overview.dispose();
    super.dispose();
  }
}

class _SpikePainter extends CustomPainter {
  _SpikePainter(this.s) : super(repaint: s._tick);
  final _OverviewSpikeState s;

  @override
  void paint(Canvas canvas, Size size) {
    final v = s._view;
    if (s._cache.canServe(s._scene, v, size, s._pr)) {
      s._cache.paint(canvas, size, s._scene, v, paths: s._paths, images: s._images, live: _live);
      s._cacheFrames++;
      return;
    }
    if (s._mode != _Mode.layered && s._overview.validFor(s._scene) && s._overview.paint(canvas, size, v, upscale: s._mode == _Mode.progressive)) {
      _live(canvas);
      s._overviewFrames++;
      return;
    }
    s._vector(canvas, v);
    _live(canvas);
    s._vectorFrames++;
  }

  void _live(Canvas canvas) {
    for (final pts in s._liveStroke) {
      final el = se.inkElementFromDocumentSamples('live', pts, brush: const se.BrushConfig(width: 20), color: 0xFFB3261E);
      if (el == null) continue;
      final sink = FlutterRenderSink(canvas, s._view);
      sink.beginElement(el.id, el.frame.toAffine());
      sink.drawPath(() => se.buildOutline(el.ink, el.brush), fill: el.color);
      sink.endElement();
    }
  }

  @override
  bool shouldRepaint(covariant _SpikePainter old) => true;
}

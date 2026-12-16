import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:sketch_engine/sketch_engine.dart' as se;
import 'package:sketch_flutter/sketch_flutter.dart';

import 'package:sketch_example/bench.dart' show summarize;
import 'package:sketch_example/editor_bench.dart' show connectorScene, editorScene;

// SPIKE (S4-4 B2), not a production feature: a banded layered cache.
//
// The production cache (ADR-0016) keeps one contiguous live range of the paint order between a "below" and an "above"
// bitmap. When what moves is spread across the z-order (a shape and connectors placed above distant objects), the range
// exceeds maxLive and every frame is drawn as vectors.
//
// Banded: the live elements stay where they are in the paint order; every run of non-live elements between two live
// ones (and before the first, after the last) is one bitmap band. A frame draws band 0, live 1, band 1, live 2, ...,
// band k, all source-over in sequence. Because source-over is associative, this equals drawing every element in order
// (up to 8-bit rounding of each band image): stacking order, transparency and alpha compositing are unchanged. A band
// with nothing on screen has no bitmap. The scene is not modified; the bands are derived and valid only for the exact
// scene object, view and live set they were captured for.
//
// Scenario: the S4-4 connector scene, a hub shape with five attached connectors (z span 1,419 at 10,000 elements),
// dragged for 2 s with one move per frame. Compared with vector frames of the same scene and drag, in the same harness.
//
//   See README.md for the build and run commands (Windows and Android).

double? _r(double v, [int d = 2]) => v.isFinite ? double.parse(v.toStringAsFixed(d)) : null;

class _Segment {
  _Segment.band(this.entries) : live = false;
  _Segment.live(this.entries) : live = true;
  final bool live;
  final List<PaintEntry> entries;
  ui.Image? image; // bands only; null when nothing of the band is on screen
}

/// The spike's banded cache.
class BandedCacheSpike {
  final List<_Segment> _segments = [];
  se.Scene? _scene;
  double _pr = 1;
  int captureMicros = 0;

  int get bands => _segments.where((s) => !s.live).length;
  int get bandsWithImage => _segments.where((s) => !s.live && s.image != null).length;
  int get liveSegments => _segments.where((s) => s.live).length;
  int get bytes => _segments.fold(0, (a, s) => a + (s.image == null ? 0 : s.image!.width * s.image!.height * 4));

  Future<void> capture(se.Scene scene, se.ViewTransform view, Size size, double pr, Set<String> liveIds, {required PathCache paths}) async {
    dispose();
    final sw = Stopwatch()..start();
    final order = paintOrder(scene);
    var band = <PaintEntry>[];
    var live = <PaintEntry>[];
    for (final e in order) {
      if (liveIds.contains(e.element.id)) {
        if (band.isNotEmpty || _segments.isEmpty) _segments.add(_Segment.band(band));
        band = [];
        live.add(e);
      } else {
        if (live.isNotEmpty) _segments.add(_Segment.live(live));
        live = [];
        band.add(e);
      }
    }
    if (live.isNotEmpty) _segments.add(_Segment.live(live));
    _segments.add(_Segment.band(band));
    final visible = view.visibleDocument(size.width, size.height);
    final w = (size.width * pr).ceil(), h = (size.height * pr).ceil();
    for (var i = 0; i < _segments.length; i++) {
      final s = _segments[i];
      if (s.live) continue;
      final onScreen = s.entries.any((e) => scene.documentBounds(e.element.id)?.overlaps(visible) ?? false);
      // The first band carries the background, so it is always drawn.
      if (!onScreen && i != 0) continue;
      final rec = ui.PictureRecorder();
      final c = Canvas(rec)..scale(pr);
      if (i == 0) c.drawRect(Offset.zero & size, Paint()..color = Colors.white);
      if (onScreen) se.walkScene(sliceScene(scene, s.entries), FlutterRenderSink(c, view, paths: paths), options: se.RenderOptions(viewRect: visible));
      final pic = rec.endRecording();
      s.image = await pic.toImage(w, h);
      pic.dispose();
    }
    _scene = scene;
    _pr = pr;
    captureMicros = sw.elapsedMicroseconds;
  }

  /// Draws the bands and, between them, the live elements as vectors with [transformOf].
  void paint(Canvas canvas, Size size, se.ViewTransform view, {required PathCache paths, se.Affine? Function(String id)? transformOf}) {
    final scene = _scene!;
    final visible = view.visibleDocument(size.width, size.height);
    for (final s in _segments) {
      if (s.live) {
        se.walkScene(sliceScene(scene, s.entries), FlutterRenderSink(canvas, view, paths: paths), options: se.RenderOptions(viewRect: visible, transformOf: transformOf));
      } else if (s.image != null) {
        canvas.save();
        canvas.scale(1 / _pr);
        canvas.drawImage(s.image!, Offset.zero, Paint()..filterQuality = FilterQuality.none);
        canvas.restore();
      }
    }
  }

  void dispose() {
    for (final s in _segments) {
      s.image?.dispose();
    }
    _segments.clear();
    _scene = null;
  }
}

enum _Mode { vector, banded }

class BandedSpikePage extends StatefulWidget {
  const BandedSpikePage({super.key, this.auto = false, this.outPath, this.exitWhenDone = false});
  final bool auto;
  final String? outPath;
  final bool exitWhenDone;
  @override
  State<BandedSpikePage> createState() => _BandedSpikeState();
}

class _BandedSpikeState extends State<BandedSpikePage> {
  var _scene = se.Scene.empty();
  var _paths = PathCache();
  final _cache = BandedCacheSpike();
  var _view = const se.ViewTransform();
  var _mode = _Mode.vector;
  String? _moving;
  Offset _offset = Offset.zero;
  final _tick = ValueNotifier<int>(0);
  final _timings = <FrameTiming>[];
  final _results = <Map<String, Object?>>[];
  var _status = 'idle';

  /// Four 1024 x 768 image references, as in the connector suite (only their identity and size matter here).
  static final _imageRefs = [for (var k = 0; k < 4; k++) se.AssetRef('sha256:${k.toRadixString(16).padLeft(64, '0')}', 'image/png', 1024, 768)];
  Size _size = Size.zero;

  @override
  void initState() {
    super.initState();
    SchedulerBinding.instance.addTimingsCallback(_timings.addAll);
    if (widget.auto) WidgetsBinding.instance.addPostFrameCallback((_) => _run());
  }

  @override
  void dispose() {
    _cache.dispose();
    super.dispose();
  }

  se.Affine? Function(String id)? get _transformOf {
    final id = _moving;
    if (id == null) return null;
    final m = se.Affine.translation(_offset.dx / _view.scale, _offset.dy / _view.scale);
    return (x) => x == id ? m : null;
  }

  void _paint(Canvas canvas, Size size) {
    if (_mode == _Mode.banded && identical(_cache._scene, _scene)) {
      _cache.paint(canvas, size, _view, paths: _paths, transformOf: _transformOf);
      return;
    }
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
    se.walkScene(_scene, FlutterRenderSink(canvas, _view, paths: _paths), options: se.RenderOptions(viewRect: _view.visibleDocument(size.width, size.height), transformOf: _transformOf));
  }

  Future<void> _frame() {
    SchedulerBinding.instance.scheduleFrame();
    return WidgetsBinding.instance.endOfFrame;
  }

  Future<void> _settle([int ms = 400]) async {
    final end = DateTime.now().add(Duration(milliseconds: ms));
    while (DateTime.now().isBefore(end)) {
      await Future<void>.delayed(const Duration(milliseconds: 16));
      await _frame();
    }
  }

  static double? _memAvailableMB() {
    try {
      final f = File('/proc/meminfo');
      if (!f.existsSync()) return null;
      final m = RegExp(r'MemAvailable:\s+(\d+) kB').firstMatch(f.readAsStringSync());
      return m == null ? null : int.parse(m.group(1)!) / 1024;
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, Object?>> _drag(String name) async {
    _timings.clear();
    final sw = Stopwatch()..start();
    var frames = 0;
    while (sw.elapsed < const Duration(seconds: 2)) {
      final t = sw.elapsedMicroseconds / 1e6;
      _offset = Offset(math.sin(t * 3) * 120, math.sin(t * 2) * 60);
      _tick.value++;
      await _frame();
      frames++;
    }
    final seconds = sw.elapsedMicroseconds / 1e6;
    final t = _timings.skip(math.min(2, math.max(0, _timings.length - 1))).toList();
    final total = [for (final x in t) x.totalSpan.inMicroseconds / 1000.0];
    return {
      'scenario': name,
      'frames': frames,
      'fps': _r(frames / seconds, 1),
      'totalMs': summarize(total),
      'rasterMs': summarize([for (final x in t) x.rasterDuration.inMicroseconds / 1000.0]),
      'buildMs': summarize([for (final x in t) x.buildDuration.inMicroseconds / 1000.0]),
      'over16_7ms': total.where((e) => e > 16.7).length,
      'over33ms': total.where((e) => e > 33.4).length,
      'rssMB': _r(ProcessInfo.currentRss / 1048576, 0),
      'memAvailableMB': _memAvailableMB() == null ? null : _r(_memAvailableMB()!, 0),
    };
  }

  Future<Uint8List> _pixels(Size size, double pr) async {
    final rec = ui.PictureRecorder();
    final c = Canvas(rec)..scale(pr);
    _paint(c, size);
    final img = await rec.endRecording().toImage((size.width * pr).ceil(), (size.height * pr).ceil());
    final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
    img.dispose();
    return bd!.buffer.asUint8List();
  }

  /// Largest channel difference, number of pixels differing by more than 8 in any channel, and their bounds.
  static Map<String, Object?> _diff(Uint8List a, Uint8List b, int width) {
    var m = 0, over = 0, l = 1 << 30, t = 1 << 30, r = -1, bt = -1;
    for (var i = 0; i < a.length; i += 4) {
      var d = 0;
      for (var k = 0; k < 4; k++) {
        d = math.max(d, (a[i + k] - b[i + k]).abs());
      }
      m = math.max(m, d);
      if (d > 8) {
        over++;
        final x = (i ~/ 4) % width, y = (i ~/ 4) ~/ width;
        l = math.min(l, x);
        r = math.max(r, x);
        t = math.min(t, y);
        bt = math.max(bt, y);
      }
    }
    return {'maxChannelDiffVsVector': m, 'pixelsDifferingOver8': over, 'diffBoundsPx': over == 0 ? null : [l, t, r, bt]};
  }

  Future<void> _run() async {
    final view = View.of(context);
    setState(() => _status = 'running');
    await _settle(500);
    final pr = view.devicePixelRatio;
    final env = <String, Object?>{
      'when': DateTime.now().toIso8601String(),
      'os': Platform.operatingSystem,
      'osVersion': Platform.operatingSystemVersion,
      'buildMode': kReleaseMode ? 'release' : (kProfileMode ? 'profile' : 'debug'),
      'devicePixelRatio': pr,
      'logicalSize': [_size.width, _size.height],
      'displayRefreshHz': view.display.refreshRate,
      'scene': 'S4-4 connector scene without images (editorScene: strokes, partly translucent, shapes, text, notes, frames) plus 2 % connectors and a hub with five; the hub is dragged',
      'driver': 'synthetic: the hub translation changes once per frame; no pointer events, no editor (committed layer only)',
    };
    try {
      for (final n in [2000, 10000]) {
        // The same scene as the connector suite (same generator sequence, so the same z spans). The image elements have no
        // decoded bitmaps here and draw as placeholders, so frames are somewhat cheaper than in the editor.
        final (s, hub, _) = connectorScene(editorScene(n, frames: true, images: _imageRefs), (n * 0.02).round());
        _scene = s;
        _paths = PathCache();
        final b = s.documentBounds(hub)!;
        _view = se.ViewTransform(scale: 1, ox: _size.width / 2 - b.centerX, oy: _size.height / 2 - b.centerY);
        final live = {hub, ...se.Connectors.attachedTo(s, {hub})};
        final order = paintOrder(s).map((p) => p.element.id).toList();
        final zs = [for (final id in live) order.indexOf(id)];
        _moving = null;
        _mode = _Mode.vector;
        _tick.value++;
        await _settle(300);
        _moving = hub;
        final vec = await _drag('vector frames, n=$n');
        _results.add(vec);
        _moving = null;
        _offset = Offset.zero;
        final rss0 = ProcessInfo.currentRss;
        await _cache.capture(s, _view, _size, pr, live, paths: _paths);
        final capture = {
          'scenario': 'banded capture, n=$n',
          'liveElements': live.length,
          'zSpan': zs.reduce(math.max) - zs.reduce(math.min) + 1,
          'segments': _cache._segments.length,
          'bands': _cache.bands,
          'bandsWithImage': _cache.bandsWithImage,
          'liveSegments': _cache.liveSegments,
          'captureMs': _r(_cache.captureMicros / 1000, 1),
          'bandMB': _r(_cache.bytes / 1048576, 1),
          'rssMBDelta': _r((ProcessInfo.currentRss - rss0) / 1048576, 0),
          'memAvailableMB': _memAvailableMB() == null ? null : _r(_memAvailableMB()!, 0),
        };
        _mode = _Mode.banded;
        _moving = hub;
        // Same pixels? One frame at a fixed offset, banded against vectors.
        _offset = const Offset(37, 23);
        final banded = await _pixels(_size, pr);
        _mode = _Mode.vector;
        final vector = await _pixels(_size, pr);
        _mode = _Mode.banded;
        _results.add({...capture, ..._diff(banded, vector, (_size.width * pr).ceil())});
        await _settle(300);
        final ban = await _drag('banded frames, n=$n');
        _results.add(ban);
        _cache.dispose();
        // Comparison only: the production structure (one contiguous live range from the lowest to the highest moving
        // element, below and above bitmaps), with maxLive ignored. Shows the rounding the current cache has at the same
        // place, and what simply raising maxLive would cost.
        final lo = zs.reduce(math.min), hi = zs.reduce(math.max);
        final span = {for (var i = lo; i <= hi; i++) order[i]};
        _moving = null;
        _offset = Offset.zero;
        await _cache.capture(s, _view, _size, pr, span, paths: _paths);
        _moving = hub;
        _offset = const Offset(37, 23);
        final contiguous = await _pixels(_size, pr);
        _mode = _Mode.vector;
        final vector2 = await _pixels(_size, pr);
        _mode = _Mode.banded;
        _results.add({'scenario': 'contiguous live range (production structure, maxLive ignored), n=$n', 'liveElements': span.length, 'bandMB': _r(_cache.bytes / 1048576, 1), ..._diff(contiguous, vector2, (_size.width * pr).ceil())});
        await _settle(300);
        _results.add(await _drag('contiguous live range frames, n=$n'));
        _moving = null;
        _cache.dispose();
        _mode = _Mode.vector;
        await _settle(300);
      }
    } catch (e, st) {
      _results.add({'error': '$e', 'stack': '$st'});
    }
    final report = const JsonEncoder.withIndent('  ').convert({'environment': env, 'results': _results});
    if (widget.outPath != null) {
      final f = File(widget.outPath!);
      f.parent.createSync(recursive: true);
      f.writeAsStringSync(report);
    }
    setState(() => _status = 'done');
    if (widget.exitWhenDone) exit(0);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Column(children: [
        Text('Banded cache spike: $_status'),
        Expanded(
          child: LayoutBuilder(builder: (context, c) {
            _size = Size(c.maxWidth, c.maxHeight);
            return CustomPaint(size: Size.infinite, painter: _Painter(this));
          }),
        ),
      ]),
    );
  }
}

class _Painter extends CustomPainter {
  _Painter(this.s) : super(repaint: s._tick);
  final _BandedSpikeState s;
  @override
  void paint(Canvas canvas, Size size) => s._paint(canvas, size);
  @override
  bool shouldRepaint(covariant _Painter old) => true;
}

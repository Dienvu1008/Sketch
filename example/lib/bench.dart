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

import 'bench_gen.dart';

double _pct(List<double> sorted, double p) => sorted.isEmpty ? double.nan : sorted[((sorted.length - 1) * p).round()];

double _r(double v, [int d = 2]) => double.parse(v.toStringAsFixed(d));

Map<String, Object?> summarize(List<double> ms) {
  if (ms.isEmpty) return {'n': 0};
  final s = [...ms]..sort();
  return {'n': s.length, 'avg': _r(s.reduce((a, b) => a + b) / s.length), 'p50': _r(_pct(s, .5)), 'p90': _r(_pct(s, .9)), 'p95': _r(_pct(s, .95)), 'p99': _r(_pct(s, .99)), 'max': _r(s.last)};
}

/// One render configuration under test.
enum RenderPath { normal, batch, proxy }

class Variant {
  const Variant(this.name, {this.lodPx = 0, this.minPx = 0, this.startBelow = 1, this.path = RenderPath.normal});
  final String name;

  /// Level-of-detail: minimum on-screen distance between kept stroke samples (0 = off).
  final double lodPx;

  /// Skip strokes whose on-screen bounding box is smaller than this many pixels in both directions (0 = off).
  final double minPx;
  final double startBelow;
  final RenderPath path;
}

class BenchPage extends StatefulWidget {
  const BenchPage({super.key, this.auto = false, this.outPath, this.suite = 'all'});
  final bool auto;
  final String? outPath;
  final String suite;

  @override
  State<BenchPage> createState() => _BenchPageState();
}

class _BenchPageState extends State<BenchPage> {
  var _scene = se.Scene.empty();
  var _paths = PathCache();
  var _view = const se.ViewTransform();
  var _variant = const Variant('base');
  List<se.StrokeSample> _live = const [];
  final _viewTick = ValueNotifier<int>(0);
  final _liveTick = ValueNotifier<int>(0);
  final _paintMicros = <double>[];
  final _timings = <FrameTiming>[];
  var _lastStats = se.WalkStats();
  var _paths_ = 0, _verbs = 0;
  var _status = 'idle';
  final _results = <Map<String, Object?>>[];
  Size _size = Size.zero;
  var _running = false;

  @override
  void initState() {
    super.initState();
    SchedulerBinding.instance.addTimingsCallback(_timings.addAll);
    if (widget.auto) WidgetsBinding.instance.addPostFrameCallback((_) => _runAll());
  }

  Future<void> _frame() => WidgetsBinding.instance.endOfFrame;

  Future<void> _settle([int ms = 700]) async {
    await Future<void>.delayed(Duration(milliseconds: ms));
    await _frame();
  }

  void _reset() {
    _timings.clear();
    _paintMicros.clear();
  }

  int get _rss => ProcessInfo.currentRss;

  Future<({int frames, double seconds})> _drive(Duration dur, int minFrames, void Function(double t) step, {required bool committed}) async {
    final sw = Stopwatch()..start();
    var f = 0;
    while (sw.elapsed < dur || f < minFrames) {
      step(sw.elapsedMicroseconds / 1e6);
      if (committed) _viewTick.value++;
      _liveTick.value++;
      await _frame();
      f++;
    }
    return (frames: f, seconds: sw.elapsedMicroseconds / 1e6);
  }

  Map<String, Object?> _collect(String name, int frames, double seconds, {int skip = 3}) {
    final t = _timings.skip(math.min(skip, math.max(0, _timings.length - 1))).toList();
    final total = [for (final x in t) x.totalSpan.inMicroseconds / 1000.0];
    return {
      'scenario': name,
      'frames': frames,
      'fps': _r(frames / seconds, 1),
      'totalMs': summarize(total),
      'buildMs': summarize([for (final x in t) x.buildDuration.inMicroseconds / 1000.0]),
      'rasterMs': summarize([for (final x in t) x.rasterDuration.inMicroseconds / 1000.0]),
      'recordMs': summarize(_paintMicros.skip(math.min(skip, math.max(0, _paintMicros.length - 1))).map((e) => e / 1000).toList()),
      'over13_5ms': total.where((e) => e > 13.5).length,
      'over16_7ms': total.where((e) => e > 16.7).length,
      'over33ms': total.where((e) => e > 33.4).length,
      'drawn': _lastStats.drawn,
      'culled': _lastStats.culled,
      'tiny': _lastStats.tiny,
      'pathsDrawn': _paths_,
      'verbsDrawn': _verbs,
    };
  }

  /// Sum of on-screen bounding-box areas of the strokes in view divided by the viewport area: how many layers of
  /// stroke bounding boxes cover a pixel on average. Above 1 means overdraw is possible.
  double _coverage(se.Scene scene, se.ViewTransform v, Size size) {
    var sum = 0.0;
    final vp = size.width * size.height;
    final vis = v.visibleDocument(size.width, size.height);
    for (final id in scene.topLevelPaintOrder) {
      final b = scene.documentBounds(id);
      if (b == null || !b.overlaps(vis)) continue;
      final w = (math.min(b.right, vis.right) - math.max(b.left, vis.left)) * v.scale;
      final h = (math.min(b.bottom, vis.bottom) - math.max(b.top, vis.top)) * v.scale;
      sum += math.max(0, w) * math.max(0, h);
    }
    return sum / vp;
  }

  Future<void> _runAll() async {
    if (_running) return;
    _running = true;
    setState(() => _status = 'running');
    final env = <String, Object?>{
      'when': DateTime.now().toIso8601String(),
      'os': Platform.operatingSystem,
      'osVersion': Platform.operatingSystemVersion,
      'cpus': Platform.numberOfProcessors,
      'buildMode': kReleaseMode ? 'release' : (kProfileMode ? 'profile' : 'debug'),
      'dart': Platform.version.split(' ').first,
      'devicePixelRatio': View.of(context).devicePixelRatio,
      'logicalSize': [_size.width, _size.height],
      'displayRefreshHz': View.of(context).display.refreshRate,
      'rendererBackend': const String.fromEnvironment('RENDERER', defaultValue: 'not recorded'),
    };
    final scenes = <Map<String, Object?>>[];
    try {
      final suite = widget.suite;
      if (suite == 'all' || suite == 'core') await _core(scenes);
      if (suite == 'all' || suite == 'zoom') await _zoomSuite(scenes);
      if (suite == 'all' || suite == 'zoom2') await _zoomSuite2(scenes);
      if (suite == 'all' || suite == 'precision') await _precision();
    } catch (e, st) {
      _results.add({'error': '$e', 'stack': '$st'});
    }
    final report = const JsonEncoder.withIndent('  ').convert({'environment': env, 'scenes': scenes, 'results': _results});
    if (widget.outPath != null) {
      File(widget.outPath!).createSync(recursive: true);
      File(widget.outPath!).writeAsStringSync(report);
    }
    setState(() => _status = 'done');
    _running = false;
    await Clipboard.setData(ClipboardData(text: report));
    if (widget.auto) exit(0);
  }

  Future<se.Scene> _load(int n, List<Map<String, Object?>> scenes, {int palette = 0}) async {
    final sw = Stopwatch()..start();
    final scene = genScene(GenSpec(strokes: n, shapes: n ~/ 20, paletteSize: palette));
    scenes.add({'strokes': n, 'palette': palette, 'elements': scene.elements.length, 'generateMs': sw.elapsedMilliseconds, 'sideDocUnits': GenSpec(strokes: n).side.round(), 'rssMB': (_rss / 1048576).round()});
    return scene;
  }

  se.ViewTransform _centered(double side, double scale) => se.ViewTransform(scale: scale, ox: _size.width / 2 - side / 2 * scale, oy: _size.height / 2 - side / 2 * scale);

  Future<void> _core(List<Map<String, Object?>> scenes) async {
    for (final n in [1000, 10000]) {
      final scene = await _load(n, scenes);
      final side = GenSpec(strokes: n).side;
      // Cold first frame.
      setState(() => _scene = se.Scene.empty());
      await _settle();
      _paths = PathCache();
      _reset();
      final sw = Stopwatch()..start();
      setState(() {
        _scene = scene;
        _variant = const Variant('base');
        _view = _centered(side, 1);
        _status = 'n=$n first frame';
      });
      await _frame();
      final wall = sw.elapsedMicroseconds / 1000.0;
      await Future<void>.delayed(const Duration(milliseconds: 400));
      _results.add({
        'scenario': 'firstFrame n=$n',
        'wallMsToFrameEnd': _r(wall),
        'buildPlusRasterMs': _timings.isEmpty ? null : _r(_timings.first.totalSpan.inMicroseconds / 1000),
        'recordMs': _paintMicros.isEmpty ? null : _r(_paintMicros.first / 1000),
        'cacheMisses': _paths.misses,
        'rssMB': (_rss / 1048576).round(),
      });

      final base = _centered(side, 1);
      _status = 'n=$n pan';
      setState(() {});
      await _settle();
      _reset();
      var r = await _drive(const Duration(seconds: 3), 8, (t) {
        _view = se.ViewTransform(scale: 1, ox: base.ox + math.cos(t * 1.3) * _size.width * 1.2, oy: base.oy + math.sin(t * 1.3) * _size.height * 1.2);
      }, committed: true);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      _results.add({..._collect('pan n=$n base', r.frames, r.seconds), 'rssMB': (_rss / 1048576).round()});

      _status = 'n=$n zoom';
      setState(() {});
      await _settle();
      _reset();
      r = await _drive(const Duration(seconds: 3), 8, (t) {
        final s = math.exp(math.log(0.15) + (math.log(4) - math.log(0.15)) * (0.5 + 0.5 * math.sin(t * 1.2)));
        _view = base.zoomedAt(_size.width / 2, _size.height / 2, s);
      }, committed: true);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      _results.add({..._collect('zoom 0.15..4 n=$n base', r.frames, r.seconds), 'rssMB': (_rss / 1048576).round()});

      for (final layered in [true, false]) {
        setState(() {
          _view = _centered(side, 1);
          _live = const [];
          _status = 'n=$n draw ${layered ? 'layered' : 'combined'}';
        });
        _viewTick.value++;
        await _settle();
        _reset();
        final start = _view.toDocument(_size.width / 2, _size.height / 2);
        var t0 = 0;
        r = await _drive(const Duration(seconds: 4), 20, (t) {
          for (var k = 0; k < 2; k++) {
            final i = _live.length;
            if (i >= 800) {
              _live = [];
              continue;
            }
            _live = [..._live, se.StrokeSample(start.$1 + i * 1.2, start.$2 + 40 * math.sin(i / 14), t0, pressure: 0.2 + 0.6 * (0.5 + 0.5 * math.sin(i / 30)))];
            t0 += 8333;
          }
        }, committed: !layered);
        await Future<void>.delayed(const Duration(milliseconds: 500));
        _results.add(_collect('draw ${layered ? 'layered' : 'combined'} n=$n', r.frames, r.seconds));
        _live = const [];
      }
    }
  }

  Future<void> _zoomSuite(List<Map<String, Object?>> scenes) async {
    const n = 10000;
    final scene = await _load(n, scenes);
    final side = GenSpec(strokes: n).side;
    const variants = [
      Variant('base'),
      Variant('lod1.5', lodPx: 1.5),
      Variant('tiny1', minPx: 1),
      Variant('lod1.5+tiny1', lodPx: 1.5, minPx: 1),
    ];
    setState(() {
      _scene = scene;
      _live = const [];
    });
    for (final v in variants) {
      for (final s in [4.0, 2.0, 1.0, 0.5, 0.25, 0.15, 0.1, 0.05]) {
        _paths = PathCache();
        setState(() {
          _variant = v;
          _view = _centered(side, s);
          _status = 'zoomsweep ${v.name} scale $s';
        });
        _reset();
        // Cold: the first frame at this scale builds every path it needs.
        final sw = Stopwatch()..start();
        _viewTick.value++;
        await _frame();
        final coldWall = sw.elapsedMicroseconds / 1000.0;
        final coldRecord = _paintMicros.isEmpty ? double.nan : _paintMicros.last / 1000;
        await Future<void>.delayed(const Duration(milliseconds: 300));
        for (var i = 0; i < 3; i++) {
          _viewTick.value++;
          await _frame();
        }
        await _settle(300);
        _reset();
        final r = await _drive(const Duration(milliseconds: 1500), 60, (_) {}, committed: true);
        await Future<void>.delayed(const Duration(milliseconds: 500));
        _results.add({
          ..._collect('static ${v.name} scale=$s', r.frames, r.seconds, skip: 2),
          'variant': v.name,
          'scale': s,
          'coldFrameWallMs': _r(coldWall),
          'coldRecordMs': _r(coldRecord),
          'bboxCoverage': _r(_coverage(scene, _view, _size)),
          'avgVerbsPerStroke': _lastStats.drawn == 0 ? 0 : _r(_verbs / math.max(1, _paths_), 1),
        });
      }
    }

    // Dynamic zoom out and in, cold cache and then warm cache, base versus the combined policy.
    for (final v in [variants.first, variants.last]) {
      _paths = PathCache();
      for (final pass in ['cold', 'warm']) {
        setState(() {
          _variant = v;
          _view = _centered(side, 1);
          _status = 'zoomrun ${v.name} $pass';
        });
        await _settle(500);
        _reset();
        final center = _centered(side, 1);
        final r = await _drive(const Duration(seconds: 4), 20, (t) {
          final s = math.exp(math.log(0.05) * (0.5 - 0.5 * math.cos(t * 1.5)));
          _view = center.zoomedAt(_size.width / 2, _size.height / 2, s);
        }, committed: true);
        await Future<void>.delayed(const Duration(milliseconds: 600));
        _results.add({..._collect('zoom 1..0.05..1 ${v.name} $pass cache', r.frames, r.seconds, skip: 1), 'variant': v.name, 'cache': pass, 'cacheMisses': _paths.misses});
      }
    }
  }

  /// Draws a thin vertical line at a far document coordinate with the production sink (per-element local frame) and
  /// with a naive root matrix, on the REAL rasterizer of this device, and reports the error of the pixel centroid.
  Future<void> _precision() async {
    for (final far in [1e4, 1e5, 1e6, 1e7]) {
      for (final zoom in [7.3, 47.3]) {
        final docX = far + 0.37;
        final samples = [for (var i = 0; i < 20; i++) se.StrokeSample(0, i * 6 / 19, i * 8000, pressure: 1)];
        final el = se.InkStrokeElement(id: 's', ink: se.InkData.fromSamples(samples), brush: const se.BrushConfig(width: 0.5), frame: se.Frame(docX, 1000));
        final view = se.ViewTransform(scale: zoom, ox: 400 - docX * zoom, oy: 300 - 1003 * zoom);
        Future<double> measure(void Function(Canvas) draw) async {
          final rec = ui.PictureRecorder();
          draw(Canvas(rec));
          final pic = rec.endRecording();
          final img = await pic.toImage(800, 600);
          final bd = (await img.toByteData(format: ui.ImageByteFormat.rawRgba))!;
          var m = 0.0, sx = 0.0;
          for (var y = 0; y < 600; y++) {
            for (var x = 0; x < 800; x++) {
              final a = bd.getUint8((y * 800 + x) * 4 + 3) / 255.0;
              m += a;
              sx += a * (x + 0.5);
            }
          }
          img.dispose();
          pic.dispose();
          return m == 0 ? double.nan : (sx / m - 400).abs();
        }
        final local = await measure((c) {
          final sink = FlutterRenderSink(c, view);
          se.walkScene(se.Scene(layers: [const se.Layer(id: 'L', elementIds: ['s'])], elements: {'s': el}), sink);
        });
        final outline = se.buildOutline(el.ink, el.brush);
        final root = await measure((c) {
          // Root-matrix strategy: one big translation, path in document coordinates.
          c.translate(view.ox, view.oy);
          c.scale(view.scale);
          final p = ui.Path();
          var i = 0;
          final co = outline.coords;
          for (final cmd in outline.cmds) {
            switch (cmd) {
              case 0:
                p.moveTo(co[i] + docX, co[i + 1] + 1000);
                i += 2;
              case 1:
                p.lineTo(co[i] + docX, co[i + 1] + 1000);
                i += 2;
              case 2:
                p.quadraticBezierTo(co[i] + docX, co[i + 1] + 1000, co[i + 2] + docX, co[i + 3] + 1000);
                i += 4;
              case 3:
                p.cubicTo(co[i] + docX, co[i + 1] + 1000, co[i + 2] + docX, co[i + 3] + 1000, co[i + 4] + docX, co[i + 5] + 1000);
                i += 6;
              case 4:
                p.close();
            }
          }
          c.drawPath(p, Paint()..color = const Color(0xFF000000));
        });
        _results.add({'scenario': 'precision far=$far zoom=$zoom', 'localFrameErrorPx': _r(local, 4), 'rootMatrixErrorPx': _r(root, 4)});
      }
    }
  }
  // ---- experiment support: tile+color batching and a bitmap proxy -------------------------------------------------

  final Map<double, Map<int, Map<int, ui.Path>>> _batch = {};
  double lastBatchBuildMs = 0;
  ui.Image? _proxy;
  se.ViewTransform? _proxyView;
  static const double _tile = 512;

  void _buildBatch(double lod) {
    final sw = Stopwatch()..start();
    final tiles = <int, Map<int, ui.Path>>{};
    for (final e in _scene.elements.values) {
      if (e is! se.InkStrokeElement) continue;
      final b = _scene.documentBounds(e.id)!;
      final key = (b.centerX / _tile).floor() * 100003 + (b.centerY / _tile).floor();
      final p = (tiles[key] ??= {})[e.color] ??= ui.Path();
      final lp = _paths.get(e, lod, () => se.buildOutline(e.ink, e.brush, lodTolerance: lod));
      p.addPath(lp, Offset(e.frame.x, e.frame.y));
    }
    _batch[lod] = tiles;
    lastBatchBuildMs = sw.elapsedMicroseconds / 1000.0;
  }

  void _paintNormal(Canvas canvas, Size size) {
    final v = _view;
    final sink = FlutterRenderSink(canvas, v, paths: _paths);
    final lod = LodPolicy(maxDeviationPx: _variant.lodPx, startBelowScale: _variant.startBelow);
    _lastStats = se.walkScene(_scene, sink,
        options: se.RenderOptions(viewRect: v.visibleDocument(size.width, size.height), lodTolerance: lod.toleranceFor(v.scale), minElementExtent: _variant.minPx > 0 ? _variant.minPx / v.scale : 0));
    _paths_ = sink.pathsDrawn;
    _verbs = sink.verbsDrawn;
  }

  void _paintBatch(Canvas canvas, Size size) {
    final v = _view;
    final lod = LodPolicy(maxDeviationPx: _variant.lodPx, startBelowScale: _variant.startBelow).toleranceFor(v.scale);
    if (!_batch.containsKey(lod)) _buildBatch(lod);
    final tiles = _batch[lod]!;
    final vis = v.visibleDocument(size.width, size.height).inflate(450);
    var draws = 0;
    canvas.save();
    canvas.translate(v.ox, v.oy); // experiment only: large offsets in the root matrix are acceptable at this scale
    canvas.scale(v.scale);
    for (var ty = (vis.top / _tile).floor(); ty <= (vis.bottom / _tile).floor(); ty++) {
      for (var tx = (vis.left / _tile).floor(); tx <= (vis.right / _tile).floor(); tx++) {
        final colors = tiles[tx * 100003 + ty];
        if (colors == null) continue;
        for (final c in colors.entries) {
          canvas.drawPath(c.value, Paint()..color = Color(c.key));
          draws++;
        }
      }
    }
    canvas.restore();
    _lastStats = se.WalkStats()..drawn = draws;
    _paths_ = draws;
    _verbs = 0;
  }

  void _paintProxy(Canvas canvas, Size size) {
    final img = _proxy, pv = _proxyView;
    if (img == null || pv == null) return _paintNormal(canvas, size);
    final k = _view.scale / pv.scale;
    canvas.save();
    canvas.translate(_view.ox - pv.ox * k, _view.oy - pv.oy * k);
    canvas.scale(k);
    canvas.drawImage(img, Offset.zero, Paint()..filterQuality = FilterQuality.low);
    canvas.restore();
    _lastStats = se.WalkStats()..drawn = 1;
    _paths_ = 1;
    _verbs = 0;
  }

  /// Renders the committed scene at the current view into an image, the way a "gesture proxy" would. Returns the
  /// time to record and rasterize it.
  Future<double> _renderProxy() async {
    final sw = Stopwatch()..start();
    final rec = ui.PictureRecorder();
    final c = Canvas(rec);
    c.drawRect(Offset.zero & _size, Paint()..color = const Color(0xFFFFFFFF));
    _paintNormal(c, _size);
    final pic = rec.endRecording();
    final img = await pic.toImage(_size.width.round(), _size.height.round());
    pic.dispose();
    _proxy?.dispose();
    _proxy = img;
    _proxyView = _view;
    return sw.elapsedMicroseconds / 1000.0;
  }

  Future<Map<String, Object?>> _measureStatic(Variant v, double s, se.Scene scene, double side, {String tag = ''}) async {
    _paths = PathCache();
    _batch.clear();
    setState(() {
      _scene = scene;
      _variant = v;
      _view = _centered(side, s);
      _status = 'static ${v.name} scale $s $tag';
    });
    _reset();
    final sw = Stopwatch()..start();
    _viewTick.value++;
    await _frame();
    final coldWall = sw.elapsedMicroseconds / 1000.0;
    await Future<void>.delayed(const Duration(milliseconds: 300));
    for (var i = 0; i < 3; i++) {
      _viewTick.value++;
      await _frame();
    }
    await _settle(300);
    _reset();
    final r = await _drive(const Duration(milliseconds: 1500), 40, (_) {}, committed: true);
    await Future<void>.delayed(const Duration(milliseconds: 500));
    return {
      ..._collect('static ${v.name} scale=$s $tag', r.frames, r.seconds, skip: 2),
      'variant': v.name,
      'scale': s,
      'coldFrameWallMs': _r(coldWall),
      'bboxCoverage': _r(_coverage(scene, _view, _size)),
      if (v.path == RenderPath.batch) 'batchBuildMs': _r(lastBatchBuildMs),
    };
  }

  Future<void> _zoomSuite2(List<Map<String, Object?>> scenes) async {
    const n = 10000;
    final side = GenSpec(strokes: n).side;
    final random = await _load(n, scenes);
    final palette = await _load(n, scenes, palette: 8);
    const base = Variant('base');
    const lod = Variant('lod1.5', lodPx: 1.5);
    const lodHard = Variant('lod3 below 2', lodPx: 3, startBelow: 2);
    const batch = Variant('batch', path: RenderPath.batch);
    const batchLod = Variant('batch+lod1.5', lodPx: 1.5, path: RenderPath.batch);

    // A. Does the number of distinct paints matter to the renderer? Same strokes, 8 colors instead of one per stroke.
    for (final s in [1.0, 0.25, 0.1]) {
      for (final v in [base, lod]) {
        _results.add({...await _measureStatic(v, s, random, side, tag: 'random-colors'), 'scene': 'random colors'});
        _results.add({...await _measureStatic(v, s, palette, side, tag: 'palette-8'), 'scene': 'palette 8'});
      }
    }
    // B. More aggressive simplification at normal zoom.
    for (final s in [2.0, 1.0, 0.5]) {
      _results.add({...await _measureStatic(lodHard, s, palette, side, tag: 'palette-8'), 'scene': 'palette 8'});
    }
    // C. Tile and color batching: one cached combined path per (tile, color).
    for (final s in [1.0, 0.5, 0.25, 0.15, 0.05]) {
      for (final v in [batch, batchLod]) {
        _results.add({...await _measureStatic(v, s, palette, side, tag: 'palette-8'), 'scene': 'palette 8'});
      }
    }
    _results.add({...await _measureStatic(batchLod, 0.15, random, side, tag: 'random-colors'), 'scene': 'random colors'});

    // D. A bitmap of the committed layer used while the view moves. Cost to make it, and cost of drawing it.
    _paths = PathCache();
    setState(() {
      _scene = palette;
      _variant = lod;
    });
    for (final s in [1.0, 0.5, 0.25, 0.15, 0.05]) {
      setState(() => _view = _centered(side, s));
      final ms = await _renderProxy();
      final ms2 = await _renderProxy();
      _results.add({'scenario': 'proxy render scale=$s (lod1.5, palette 8)', 'firstRenderMs': _r(ms), 'secondRenderMs': _r(ms2), 'rssMB': (_rss / 1048576).round()});
    }
    setState(() => _view = _centered(side, 1));
    await _renderProxy();
    final proxyVariant = const Variant('proxy', path: RenderPath.proxy);
    setState(() => _variant = proxyVariant);
    await _settle();
    _reset();
    final center = _centered(side, 1);
    final r = await _drive(const Duration(seconds: 4), 20, (t) {
      final s = math.exp(math.log(0.05) * (0.5 - 0.5 * math.cos(t * 1.5)));
      _view = center.zoomedAt(_size.width / 2, _size.height / 2, s);
    }, committed: true);
    await Future<void>.delayed(const Duration(milliseconds: 600));
    _results.add({..._collect('zoom 1..0.05..1 using a stale bitmap proxy', r.frames, r.seconds, skip: 1), 'variant': 'proxy'});
    _proxy?.dispose();
    _proxy = null;
    setState(() => _variant = base);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('Benchmark: $_status'), actions: [
        IconButton(icon: const Icon(Icons.play_arrow), tooltip: 'Run all (report goes to the clipboard)', onPressed: _running ? null : _runAll),
      ]),
      body: LayoutBuilder(builder: (context, c) {
        _size = c.biggest;
        return ClipRect(
          child: Stack(fit: StackFit.expand, children: [
            RepaintBoundary(child: CustomPaint(painter: _BenchPainter(this, _viewTick))),
            RepaintBoundary(child: CustomPaint(painter: LiveStrokePainter(samples: () => _live, view: () => _view, brush: () => const se.BrushConfig(width: 4), color: () => 0xFF000000, repaint: _liveTick))),
          ]),
        );
      }),
    );
  }
}

class _BenchPainter extends CustomPainter {
  _BenchPainter(this.s, Listenable l) : super(repaint: l);
  final _BenchPageState s;

  @override
  void paint(Canvas canvas, Size size) {
    final sw = Stopwatch()..start();
    canvas.drawRect(Offset.zero & size, Paint()..color = const Color(0xFFFFFFFF));
    switch (s._variant.path) {
      case RenderPath.normal:
        s._paintNormal(canvas, size);
      case RenderPath.batch:
        s._paintBatch(canvas, size);
      case RenderPath.proxy:
        s._paintProxy(canvas, size);
    }
    s._paintMicros.add(sw.elapsedMicroseconds.toDouble());
  }

  @override
  bool shouldRepaint(covariant CustomPainter old) => true;
}

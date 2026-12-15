import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../core/generator.dart';
import '../core/sample.dart';
import '../core/scene.dart';
import '../core/view.dart';
import 'render.dart';
import '../core/outline.dart';

double _pct(List<double> sorted, double p) => sorted.isEmpty ? double.nan : sorted[((sorted.length - 1) * p).round()];

Map<String, Object?> summarize(List<double> ms) {
  if (ms.isEmpty) return {'n': 0};
  final s = [...ms]..sort();
  return {
    'n': s.length,
    'avg': double.parse((s.reduce((a, b) => a + b) / s.length).toStringAsFixed(3)),
    'p50': double.parse(_pct(s, .5).toStringAsFixed(3)),
    'p90': double.parse(_pct(s, .9).toStringAsFixed(3)),
    'p99': double.parse(_pct(s, .99).toStringAsFixed(3)),
    'max': double.parse(s.last.toStringAsFixed(3)),
  };
}

class BenchPage extends StatefulWidget {
  const BenchPage({super.key, this.auto = false, this.outPath});
  final bool auto;
  final String? outPath;

  @override
  State<BenchPage> createState() => _BenchPageState();
}

class _BenchPageState extends State<BenchPage> {
  var _scene = SpikeScene([]);
  var _cache = RenderCache();
  var _mode = RenderMode.cachedCulled;
  var _view = const ViewTransform();
  var _live = <StrokeSample>[];
  final _viewTick = ValueNotifier<int>(0);
  final _liveTick = ValueNotifier<int>(0);
  final _paintMicros = <double>[];
  final _timings = <FrameTiming>[];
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

  Future<void> _settle() async {
    await Future<void>.delayed(const Duration(milliseconds: 700));
    await _frame();
  }

  /// Drives [step] once per frame for at least [dur] and at least [minFrames] frames.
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
    final build = [for (final x in t) x.buildDuration.inMicroseconds / 1000.0];
    final raster = [for (final x in t) x.rasterDuration.inMicroseconds / 1000.0];
    return {
      'scenario': name,
      'frames': frames,
      'seconds': double.parse(seconds.toStringAsFixed(2)),
      'fps': double.parse((frames / seconds).toStringAsFixed(1)),
      'frameTotalMs': summarize(total),
      'buildMs': summarize(build),
      'rasterMs': summarize(raster),
      'paintRecordMs': summarize(_paintMicros.skip(math.min(skip, math.max(0, _paintMicros.length - 1))).map((e) => e / 1000).toList()),
      'over16_7ms': total.where((e) => e > 16.7).length,
      'over33ms': total.where((e) => e > 33.4).length,
    };
  }

  void _resetCollectors() {
    _timings.clear();
    _paintMicros.clear();
  }

  int get _rss => ProcessInfo.currentRss;

  Future<void> _runAll() async {
    if (_running) return;
    _running = true;
    setState(() => _status = 'running');
    final env = <String, Object?>{
      'when': DateTime.now().toIso8601String(),
      'os': Platform.operatingSystem,
      'osVersion': Platform.operatingSystemVersion,
      'cpus': Platform.numberOfProcessors,
      'mode': kReleaseMode ? 'release' : (kProfileMode ? 'profile' : 'debug'),
      'dart': Platform.version.split(' ').first,
      'devicePixelRatio': View.of(context).devicePixelRatio,
      'logicalSize': [_size.width, _size.height],
      'note': 'Windows 11, Intel i5-12400F, 15.8 GB RAM, integrated or discrete GPU not recorded by Flutter; see report',
    };
    final scenes = <Map<String, Object?>>[];
    for (final n in [1000, 10000]) {
      final sceneInfo = <String, Object?>{'strokes': n};
      var sw = Stopwatch()..start();
      final spec = SceneSpec(strokes: n, rects: n ~/ 20, texts: n ~/ 20);
      final scene = generateScene(spec);
      sceneInfo['generateMs'] = sw.elapsedMilliseconds;
      sceneInfo['items'] = scene.items.length;
      sceneInfo['samples'] = scene.items.whereType<InkSceneItem>().fold<int>(0, (a, b) => a + b.stroke.samples.length);
      sceneInfo['sideDocUnits'] = spec.side.round();
      sw = Stopwatch()..start();
      final text = scene.encode();
      sceneInfo['encodeMs'] = sw.elapsedMilliseconds;
      sceneInfo['jsonMB'] = double.parse((text.length / 1048576).toStringAsFixed(2));
      sw = Stopwatch()..start();
      final decoded = jsonDecode(text) as Map<String, Object?>;
      var strokes = 0;
      for (final m in (decoded['items'] as List).cast<Map<String, Object?>>()) {
        if (m['type'] == 'ink') {
          InkStroke.fromJson(m);
          strokes++;
        }
      }
      sceneInfo['decodeMs'] = sw.elapsedMilliseconds;
      sceneInfo['decodedStrokes'] = strokes;
      sceneInfo['rssMBAfterGenerate'] = (_rss / 1048576).round();
      scenes.add(sceneInfo);

      for (final mode in RenderMode.values) {
        // Start from an empty scene so the next frame is the true first frame with a cold cache.
        setState(() {
          _scene = SpikeScene([]);
          _live = [];
        });
        await _settle();
        _cache.dispose();
        _cache = RenderCache();
        _resetCollectors();
        final rssBefore = _rss;
        sw = Stopwatch()..start();
        setState(() {
          _scene = scene;
          _mode = mode;
          _view = ViewTransform(scale: 1, ox: _size.width / 2 - spec.side / 2, oy: _size.height / 2 - spec.side / 2);
          _status = 'n=$n ${mode.name}: first frame';
        });
        await _frame();
        final firstMs = sw.elapsedMicroseconds / 1000.0;
        await Future<void>.delayed(const Duration(milliseconds: 400));
        final first = _timings.isEmpty ? null : _timings.first;
        _results.add({
          'scenario': 'firstFrame n=$n ${mode.name}',
          'wallMsToFrameEnd': double.parse(firstMs.toStringAsFixed(2)),
          'build+rasterMs': first == null ? null : double.parse((first.totalSpan.inMicroseconds / 1000).toStringAsFixed(2)),
          'paintRecordMs': _paintMicros.isEmpty ? null : double.parse((_paintMicros.first / 1000).toStringAsFixed(2)),
          'rssDeltaMB': ((_rss - rssBefore) / 1048576).round(),
          'cachedItems': _cache.length,
        });
        _results.last['rssMBTotal'] = (_rss / 1048576).round();

        // Pan: a circle of radius 40% of the window around the center, scale 1.
        _status = 'n=$n ${mode.name}: pan';
        setState(() {});
        await _settle();
        _resetCollectors();
        final cx = _view.ox, cy = _view.oy;
        var r = await _drive(const Duration(seconds: 3), 8, (t) {
          _view = ViewTransform(scale: 1, ox: cx + math.cos(t * 1.3) * _size.width * 0.4 * 3, oy: cy + math.sin(t * 1.3) * _size.height * 0.4 * 3);
        }, committed: true);
        await Future<void>.delayed(const Duration(milliseconds: 500));
        _results.add({..._collect('pan n=$n ${mode.name}', r.frames, r.seconds), 'rssMB': (_rss / 1048576).round()});

        // Zoom: logarithmic oscillation between 0.15 and 4 around the window center.
        _status = 'n=$n ${mode.name}: zoom';
        setState(() {});
        await _settle();
        _resetCollectors();
        final base = ViewTransform(scale: 1, ox: cx, oy: cy);
        r = await _drive(const Duration(seconds: 3), 8, (t) {
          final s = math.exp(math.log(0.15) + (math.log(4) - math.log(0.15)) * (0.5 + 0.5 * math.sin(t * 1.2)));
          _view = base.zoomedAt(_size.width / 2, _size.height / 2, s);
        }, committed: true);
        await Future<void>.delayed(const Duration(milliseconds: 500));
        _results.add({..._collect('zoom 0.15..4 n=$n ${mode.name}', r.frames, r.seconds), 'rssMB': (_rss / 1048576).round()});
      }

      // Continuous drawing on top of the committed scene (cachedCulled): live layer only vs everything.
      for (final layered in [true, false]) {
        _cache.dispose();
        _cache = RenderCache();
        setState(() {
          _scene = scene;
          _mode = RenderMode.cachedCulled;
          _status = 'n=$n draw ${layered ? 'layered' : 'combined'}';
          _view = ViewTransform(scale: 1, ox: _size.width / 2 - spec.side / 2, oy: _size.height / 2 - spec.side / 2);
          _live = [];
        });
        _viewTick.value++;
        await _settle();
        _resetCollectors();
        final start = _view.toDocument(_size.width / 2, _size.height / 2);
        var t0 = 0;
        // 2 samples per frame, 120 Hz timestamps, until 800 samples; a typical long handwriting stroke is under 300.
        final r = await _drive(const Duration(seconds: 4), 20, (t) {
          for (var k = 0; k < 2; k++) {
            final i = _live.length;
            if (i >= 800) {
              _live = [];
              continue;
            }
            _live.add(StrokeSample(start.$1 + i * 1.2, start.$2 + 40 * math.sin(i / 14), t0, pressure: 0.2 + 0.6 * (0.5 + 0.5 * math.sin(i / 30))));
            t0 += 8333;
          }
        }, committed: !layered);
        await Future<void>.delayed(const Duration(milliseconds: 500));
        _results.add({..._collect('draw ${layered ? 'layered' : 'combined'} n=$n cachedCulled', r.frames, r.seconds)});
        _live = [];
      }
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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('S1-4 benchmark: $_status'), actions: [
        IconButton(icon: const Icon(Icons.play_arrow), tooltip: 'Run all (report goes to clipboard)', onPressed: _running ? null : _runAll),
      ]),
      body: LayoutBuilder(builder: (context, c) {
        _size = c.biggest;
        return ClipRect(
          child: Stack(fit: StackFit.expand, children: [
            RepaintBoundary(
              child: CustomPaint(
                painter: _BenchCommitted(() => _scene, () => _cache, () => _view, () => _mode, _paintMicros, _viewTick),
              ),
            ),
            RepaintBoundary(child: CustomPaint(painter: _BenchLive(() => _live, () => _view, _liveTick))),
          ]),
        );
      }),
    );
  }
}

class _BenchCommitted extends CustomPainter {
  _BenchCommitted(this.scene, this.cache, this.view, this.mode, this.micros, Listenable l) : super(repaint: l);
  final SpikeScene Function() scene;
  final RenderCache Function() cache;
  final ViewTransform Function() view;
  final RenderMode Function() mode;
  final List<double> micros;

  @override
  void paint(Canvas canvas, Size size) {
    final sw = Stopwatch()..start();
    paintScene(canvas, view(), size, scene(), cache(), mode: mode(), background: const Color(0xFFFFFFFF));
    micros.add(sw.elapsedMicroseconds.toDouble());
  }

  @override
  bool shouldRepaint(covariant CustomPainter old) => true;
}

class _BenchLive extends CustomPainter {
  _BenchLive(this.samples, this.view, Listenable l) : super(repaint: l);
  final List<StrokeSample> Function() samples;
  final ViewTransform Function() view;

  @override
  void paint(Canvas canvas, Size size) {
    final s = samples();
    if (s.isEmpty) return;
    final v = view();
    final path = toUiPath(buildOutline(s, 4), dx: s.first.x, dy: s.first.y);
    final (tx, ty) = v.elementTranslation(s.first.x, s.first.y);
    canvas.save();
    canvas.translate(tx, ty);
    canvas.scale(v.scale);
    canvas.drawPath(path, ui.Paint()..color = const Color(0xFF000000));
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant CustomPainter old) => true;
}

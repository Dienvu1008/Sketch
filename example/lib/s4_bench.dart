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

double? _r(double v, [int d = 2]) => v.isFinite ? double.parse(v.toStringAsFixed(d)) : null;

enum _Mode { vector, proxy, layered }

class _Images implements SketchImageResolver {
  final Map<String, ui.Image> map = {};
  @override
  ui.Image? imageFor(se.AssetRef asset) => map[asset.id];
}

/// Mixed benchmark scene: overlapping translucent strokes (about 85 %), shapes (8 %), text labels (4 %), images (3 %).
/// [dense] packs everything into a quarter of the area so many elements overlap. Deterministic by seed.
se.Scene mixedScene(int n, {bool dense = false, int seed = 3}) {
  final rng = math.Random(seed);
  final side = math.sqrt(n / 0.0009) * (dense ? 0.5 : 1);
  final ids = <String>[];
  final els = <String, se.Element>{};
  const colors = [0xFF1B1B1B, 0xFFB3261E, 0xFF1E5AA8, 0xFF188038, 0xFFF9AB00];
  for (var i = 0; i < n; i++) {
    final x = rng.nextDouble() * side, y = rng.nextDouble() * side;
    final kind = rng.nextDouble();
    se.Element e;
    if (kind < 0.85) {
      final pts = <se.StrokeSample>[];
      var px = 0.0, py = 0.0, h = rng.nextDouble() * 6.28, c = 0.0;
      final len = 40 + rng.nextInt(120);
      for (var k = 0; k < len; k++) {
        pts.add(se.StrokeSample(px, py, k * 8333, pressure: 0.2 + 0.7 * math.sin(math.pi * k / len)));
        c = (c + (rng.nextDouble() - 0.5) * 0.05).clamp(-0.2, 0.2);
        h += c;
        px += math.cos(h) * 2.5;
        py += math.sin(h) * 2.5;
      }
      e = se.InkStrokeElement(id: 'e$i', ink: se.InkData.fromSamples(pts), brush: se.BrushConfig(width: 2 + rng.nextDouble() * 4), color: colors[i % 5], opacity: rng.nextDouble() < 0.3 ? 0.5 : 1, frame: se.Frame(x, y));
    } else if (kind < 0.93) {
      e = se.ShapeElement(id: 'e$i', kind: se.ShapeKind.values[rng.nextInt(4)], width: 40 + rng.nextDouble() * 120, height: 30 + rng.nextDouble() * 90, fill: rng.nextBool() ? 0x803D5AFE : 0xFFFFE08A, stroke: 0xFF202020, frame: se.Frame(x, y, rng.nextDouble() < 0.2 ? rng.nextDouble() : 0));
    } else if (kind < 0.97) {
      e = se.TextElement(id: 'e$i', text: 'Idea ${i % 97}: follow up with the team', width: 140, height: 44, fontSize: 14, frame: se.Frame(x, y));
    } else {
      e = se.ImageElement(id: 'e$i', asset: se.AssetRef('img${i % 4}', 'image/png', 256, 256), width: 120, height: 120, opacity: 0.9, frame: se.Frame(x, y));
    }
    els[e.id] = e;
    ids.add(e.id);
  }
  return se.Scene(layers: [se.Layer(id: 'layer-1', elementIds: ids)], elements: els);
}

double sideOf(int n, {bool dense = false}) => math.sqrt(n / 0.0009) * (dense ? 0.5 : 1);

class S4BenchPage extends StatefulWidget {
  const S4BenchPage({super.key, this.auto = false, this.outPath});
  final bool auto;
  final String? outPath;

  @override
  State<S4BenchPage> createState() => _S4BenchPageState();
}

class _S4BenchPageState extends State<S4BenchPage> {
  var _scene = se.Scene.empty();
  var _paths = PathCache();
  final _images = _Images();
  final _proxy = GestureProxy(const ProxyConfig(minElements: 0));
  final _cache = LayeredSceneCache(const ProxyConfig(minElements: 0));
  var _view = const se.ViewTransform();
  var _mode = _Mode.vector;
  se.Affine? Function(String)? _transformOf;
  List<se.StrokeSample> _live = const [];
  final _tick = ValueNotifier<int>(0);
  final _timings = <FrameTiming>[];
  final _results = <Map<String, Object?>>[];
  var _served = 0, _vectorFrames = 0;
  Size _size = Size.zero;
  double _pr = 1;
  var _status = 'idle';
  var _running = false;

  @override
  void initState() {
    super.initState();
    SchedulerBinding.instance.addTimingsCallback(_timings.addAll);
    FlutterError.onError = (d) => _log('FLUTTER ERROR ${d.exceptionAsString()}');
    if (widget.auto) WidgetsBinding.instance.addPostFrameCallback((_) => _run());
  }

  void _log(String m) {
    final p = widget.outPath;
    if (p != null) File('$p.log').writeAsStringSync('${DateTime.now().toIso8601String()} $m\n', mode: FileMode.append);
  }

  Future<void> _frame() => WidgetsBinding.instance.endOfFrame;
  Future<void> _settle([int ms = 400]) async {
    await Future<void>.delayed(Duration(milliseconds: ms));
    await _frame();
  }

  void _reset() {
    _timings.clear();
    _served = 0;
    _vectorFrames = 0;
  }

  Map<String, Object?> _stats(String name, int frames, double seconds) {
    final t = _timings.skip(math.min(2, math.max(0, _timings.length - 1))).toList();
    final total = [for (final x in t) x.totalSpan.inMicroseconds / 1000.0];
    return {
      'scenario': name,
      'frames': frames,
      'fps': _r(frames / seconds, 1),
      'totalMs': summarize(total),
      'rasterMs': summarize([for (final x in t) x.rasterDuration.inMicroseconds / 1000.0]),
      'buildMs': summarize([for (final x in t) x.buildDuration.inMicroseconds / 1000.0]),
      'over13_5ms': total.where((e) => e > 13.5).length,
      'over33ms': total.where((e) => e > 33.4).length,
      'framesFromCache': _served,
      'framesFromVector': _vectorFrames,
    };
  }

  Future<({int frames, double seconds})> _drive(Duration d, void Function(double t) step) async {
    final sw = Stopwatch()..start();
    var f = 0;
    while (sw.elapsed < d) {
      step(sw.elapsedMicroseconds / 1e6);
      _tick.value++;
      await _frame();
      f++;
    }
    return (frames: f, seconds: sw.elapsedMicroseconds / 1e6);
  }

  se.ViewTransform _centered(double side, double s) => se.ViewTransform(scale: s, ox: _size.width / 2 - side / 2 * s, oy: _size.height / 2 - side / 2 * s);

  Future<void> _makeImages() async {
    for (var k = 0; k < 4; k++) {
      final rec = ui.PictureRecorder();
      final c = Canvas(rec);
      c.drawRect(const Rect.fromLTWH(0, 0, 256, 256), Paint()..shader = ui.Gradient.linear(Offset.zero, const Offset(256, 256), [Color(0xFF000000 | (0x3355AA * (k + 1)) & 0xFFFFFF), const Color(0xFFFFFFFF)]));
      for (var i = 0; i < 12; i++) {
        c.drawCircle(Offset(20.0 + i * 19, 128 + 60 * math.sin(i + k)), 12, Paint()..color = const Color(0xAA000000));
      }
      final pic = rec.endRecording();
      _images.map['img$k'] = await pic.toImage(256, 256);
      pic.dispose();
    }
  }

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
      'scene': 'mixedScene: 85 % strokes (30 % at half opacity), 8 % shapes, 4 % text, 3 % images (4 shared 256x256 bitmaps)',
    };
    try {
      await _makeImages();
      await _textSuite();
      for (final (n, dense) in [(200, false), (2000, false), (2000, true), (10000, false)]) {
        await _sceneSuite(n, dense);
      }
      await _saveLoad();
    } catch (e, st) {
      _results.add({'error': '$e', 'stack': '$st'});
      _log('ERROR $e');
    }
    String report;
    try {
      report = const JsonEncoder.withIndent('  ').convert({'environment': env, 'results': _results});
    } catch (e) {
      report = jsonEncode({'environment': env, 'error': 'encoding failed: $e', 'results': _results.map((r) => '$r').toList()});
    }
    if (widget.outPath != null) File(widget.outPath!).writeAsStringSync(report);
    setState(() => _status = 'done');
    _running = false;
    await Clipboard.setData(ClipboardData(text: report));
    if (widget.auto) exit(0);
  }

  Future<void> _textSuite() async {
    _log('text');
    const corpus = [
      'Plan the sprint: tasks, owners, dates',
      'Một bản phác thảo có dấu tiếng Việt: chữ ế, ỗ, ặ và ừ trong ghi chú',
      'The quick brown fox jumps over the lazy dog near the riverbank at dawn',
      'Ideas: 1) shorter onboarding 2) offline sync 3) better search',
      'supercalifragilisticexpialidocious and a long URL https://example.org/path/to/page',
      'Meeting notes\n- decide on the API\n- review the storage format',
    ];
    var same = 0, total = 0, sameCount = 0;
    final examples = <String>[];
    for (final text in corpus) {
      for (final w in [90.0, 140.0, 220.0, 360.0]) {
        for (final size in [12.0, 16.0, 24.0]) {
          final s = se.TextStyleSpec(fontSize: size);
          final a = const se.EstimateTextLayouter().layout(text, s, w).lines.map((l) => l.text).toList();
          final b = const FlutterTextLayouter().layout(text, s, w).lines.map((l) => l.text).toList();
          total++;
          if (a.length == b.length) sameCount++;
          if (a.join('|') == b.join('|')) {
            same++;
          } else if (examples.length < 4) {
            examples.add('w=$w size=$size estimate=${a.length} lines, flutter=${b.length} lines');
          }
        }
      }
    }
    final sw = Stopwatch()..start();
    for (var i = 0; i < 1000; i++) {
      const FlutterTextLayouter().layout('Idea $i: follow up with the team about the next step', const se.TextStyleSpec(fontSize: 14), 140);
    }
    final perLayout = sw.elapsedMicroseconds / 1000;
    _results.add({
      'scenario': 'text layout: estimate versus Flutter on this platform\'s default font',
      'cases': total,
      'identicalLineBreaks': same,
      'sameLineCount': sameCount,
      'examplesOfDifferences': examples,
      'flutterLayoutMicrosPerTextElement': _r(perLayout, 1),
    });
  }

  Future<void> _sceneSuite(int n, bool dense) async {
    final tag = 'n=$n${dense ? ' dense' : ''}';
    _log('scene $tag');
    final scene = mixedScene(n, dense: dense);
    final side = sideOf(n, dense: dense);
    _paths = PathCache();
    _proxy.invalidate();
    _cache.invalidate();
    final order = paintOrder(scene);
    setState(() {
      _scene = scene;
      _mode = _Mode.vector;
      _view = _centered(side, 1);
      _transformOf = null;
      _live = const [];
    });
    for (var i = 0; i < 4; i++) {
      _tick.value++;
      await _frame();
    }
    await _settle();
    final v0 = _view;

    // A. Pan: vector, S3 proxy, layered cache (empty live range).
    await _proxy.capture(scene: scene, view: v0, viewport: _size, pixelRatio: _pr, paths: _paths, images: _images);
    final cap = await _cache.capture(scene: scene, view: v0, viewport: _size, pixelRatio: _pr, paths: _paths, images: _images, liveStart: order.length, liveEnd: order.length);
    _results.add({'scenario': 'layered capture $tag (split at the end)', 'chunks': cap?.chunks, 'maxChunkRecordMs': _r((cap?.maxChunkRecordMicros ?? 0) / 1000), 'maxChunkRasterMs': _r((cap?.maxChunkRasterMicros ?? 0) / 1000), 'totalMs': _r((cap?.totalMicros ?? 0) / 1000), 'imageMB': _r(_cache.bytes / 1048576, 1)});
    for (final m in _Mode.values) {
      setState(() {
        _mode = m;
        _view = v0;
      });
      await _settle(300);
      _reset();
      final r = await _drive(const Duration(milliseconds: 2000), (t) => _view = v0.panned(math.cos(t * 1.6) * _size.width * 0.35, math.sin(t * 1.6) * _size.height * 0.35));
      await Future<void>.delayed(const Duration(milliseconds: 400));
      _results.add({..._stats('pan $tag ${m.name}', r.frames, r.seconds), 'n': n, 'mode': m.name});
    }

    // B. Writing: 12 strokes, 300 ms apart, over the scene. S3 policy: the proxy is valid only for the identical scene,
    // recaptured 250 ms after each commit. Layered: valid across appends at the split, no recapture.
    for (final m in [_Mode.vector, _Mode.proxy, _Mode.layered]) {
      var s = scene;
      setState(() {
        _scene = s;
        _mode = m;
        _view = v0;
      });
      if (m == _Mode.proxy) await _proxy.capture(scene: s, view: v0, viewport: _size, pixelRatio: _pr, paths: _paths, images: _images);
      if (m == _Mode.layered) await _cache.capture(scene: s, view: v0, viewport: _size, pixelRatio: _pr, paths: _paths, images: _images, liveStart: order.length, liveEnd: order.length);
      await _settle(300);
      _reset();
      var recaptures = 0;
      final sw = Stopwatch()..start();
      var frames = 0;
      final start = v0.toDocument(_size.width * 0.3, _size.height * 0.4);
      for (var k = 0; k < 12; k++) {
        final pts = <se.StrokeSample>[];
        for (var i = 0; i < 36; i++) {
          pts.add(se.StrokeSample(start.$1 + k * 30 + i * 1.5, start.$2 + 20 * math.sin(i / 5) + (k % 3) * 40, i * 8333, pressure: 0.5));
          if (i % 2 == 1) {
            _live = List.of(pts);
            _tick.value++;
            await _frame();
            frames++;
          }
        }
        final el = se.inkElementFromDocumentSamples('w$k', pts, brush: const se.BrushConfig(width: 4), color: 0xFF000000)!;
        s = (se.SketchEditor(s)..apply(se.Edits.add('layer-1', el))).scene;
        _live = const [];
        setState(() => _scene = s);
        _tick.value++;
        await _frame();
        frames++;
        // the pause between strokes; S3 recaptures once the view has been idle for 250 ms
        final pause = Stopwatch()..start();
        var recaptured = false;
        while (pause.elapsedMilliseconds < 300) {
          if (m == _Mode.proxy && !recaptured && pause.elapsedMilliseconds >= 250) {
            await _proxy.capture(scene: s, view: v0, viewport: _size, pixelRatio: _pr, paths: _paths, images: _images);
            recaptured = true;
            recaptures++;
          }
          _tick.value++;
          await _frame();
          frames++;
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 400));
      _results.add({..._stats('writing 12 strokes $tag ${m.name}', frames, sw.elapsedMicroseconds / 1e6), 'n': n, 'mode': m.name, 'recaptures': recaptures, 'liveAtEnd': _cache.stateFor(s)?.liveCount});
      setState(() => _scene = scene);
    }

    // C. Drag 20 elements from the middle of the z order.
    final mid = order.length ~/ 2;
    final sel = [for (var i = mid; i < mid + 40 && i < order.length; i += 2) order[i].element.id];
    final selIdx = [for (var i = mid; i < mid + 40 && i < order.length; i += 2) i];
    await _cache.capture(scene: scene, view: v0, viewport: _size, pixelRatio: _pr, paths: _paths, images: _images, liveStart: selIdx.first, liveEnd: selIdx.last + 1);
    for (final m in [_Mode.vector, _Mode.layered]) {
      setState(() {
        _scene = scene;
        _mode = m;
        _view = v0;
      });
      await _settle(300);
      _reset();
      final set = sel.toSet();
      final r = await _drive(const Duration(milliseconds: 2000), (t) {
        final off = se.Affine.translation(math.sin(t * 2) * 80, math.cos(t * 2) * 50);
        _transformOf = (id) => set.contains(id) ? off : null;
      });
      _transformOf = null;
      await Future<void>.delayed(const Duration(milliseconds: 400));
      _results.add({..._stats('drag 20 mid-z elements $tag ${m.name}', r.frames, r.seconds), 'n': n, 'mode': m.name, 'liveRange': selIdx.last + 1 - selIdx.first});
    }

    if (n < 2000) return;
    // D. Zoom out to 0.1 and rest. S3: at rest the next frame is vectors, then an idle capture. Layered: keep drawing the
    // stale bitmap while a chunked capture runs; measure every frame from the stop to the moment the view is sharp.
    for (final m in [_Mode.proxy, _Mode.layered]) {
      setState(() {
        _mode = m;
        _view = v0;
      });
      if (m == _Mode.proxy) await _proxy.capture(scene: scene, view: v0, viewport: _size, pixelRatio: _pr, paths: _paths, images: _images);
      if (m == _Mode.layered) await _cache.capture(scene: scene, view: v0, viewport: _size, pixelRatio: _pr, paths: _paths, images: _images, liveStart: order.length, liveEnd: order.length);
      await _settle(300);
      await _drive(const Duration(milliseconds: 600), (t) => _view = v0.zoomedAt(_size.width / 2, _size.height / 2, math.max(0.1, 1 - t * 1.5)));
      _view = v0.zoomedAt(_size.width / 2, _size.height / 2, 0.1);
      final restView = _view;
      _reset();
      final sw = Stopwatch()..start();
      var frames = 0;
      double? sharpAtMs;
      if (m == _Mode.proxy) {
        _restVector = true; // S3: at rest, draw vectors
        _tick.value++;
        await _frame();
        frames++;
        await _proxy.capture(scene: scene, view: restView, viewport: _size, pixelRatio: _pr, paths: _paths, images: _images);
        sharpAtMs = sw.elapsedMicroseconds / 1000;
        _restVector = false;
      } else {
        final fut = _cache.capture(scene: scene, view: restView, viewport: _size, pixelRatio: _pr, paths: _paths, images: _images, liveStart: order.length, liveEnd: order.length, chunkBudgetMicros: 6000, yieldBetweenChunks: () async {
          _tick.value++;
          await _frame();
          frames++;
        });
        await fut;
        sharpAtMs = sw.elapsedMicroseconds / 1000;
      }
      for (var i = 0; i < 10; i++) {
        _tick.value++;
        await _frame();
        frames++;
      }
      await Future<void>.delayed(const Duration(milliseconds: 400));
      _results.add({..._stats('zoom out to 0.1 and rest $tag ${m.name}', frames, sw.elapsedMicroseconds / 1e6), 'n': n, 'mode': m.name, 'msUntilSharp': _r(sharpAtMs)});
    }

    // E. Capture while panning: does a capture stall frames? S3 single shot versus layered chunked.
    for (final m in [_Mode.proxy, _Mode.layered]) {
      setState(() {
        _mode = m;
        _view = v0;
      });
      if (m == _Mode.proxy) await _proxy.capture(scene: scene, view: v0, viewport: _size, pixelRatio: _pr, paths: _paths, images: _images);
      if (m == _Mode.layered) await _cache.capture(scene: scene, view: v0, viewport: _size, pixelRatio: _pr, paths: _paths, images: _images, liveStart: order.length, liveEnd: order.length);
      await _settle(300);
      _reset();
      final sw = Stopwatch()..start();
      var frames = 0;
      final fut = m == _Mode.proxy
          ? _proxy.capture(scene: scene, view: v0.zoomedAt(_size.width / 2, _size.height / 2, 0.25), viewport: _size, pixelRatio: _pr, paths: _paths, images: _images)
          : _cache.capture(scene: scene, view: v0.zoomedAt(_size.width / 2, _size.height / 2, 0.25), viewport: _size, pixelRatio: _pr, paths: _paths, images: _images, liveStart: order.length, liveEnd: order.length);
      var done = false;
      fut.whenComplete(() => done = true);
      // keep panning with the previous bitmap (captured at v0) while the new capture runs
      while (!done || frames < 30) {
        _view = v0.panned(math.sin(sw.elapsedMicroseconds / 3e5) * 60, 0);
        _tick.value++;
        await _frame();
        frames++;
        if (frames > 600) break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 400));
      _results.add({..._stats('pan while capturing at 0.25 $tag ${m.name}', frames, sw.elapsedMicroseconds / 1e6), 'n': n, 'mode': m.name});
    }
  }

  bool _restVector = false;

  Future<void> _saveLoad() async {
    _log('save/load');
    for (final n in [200, 2000, 10000]) {
      final scene = mixedScene(n);
      final doc = se.SketchDocument(id: 'b', createdAt: DateTime.utc(2026), updatedAt: DateTime.utc(2026), scene: scene);
      var enc = double.infinity, dec = double.infinity;
      late Uint8List bytes;
      for (var i = 0; i < 3; i++) {
        final sw = Stopwatch()..start();
        bytes = se.encodeDocumentBinary(doc);
        enc = math.min(enc, sw.elapsedMicroseconds / 1000);
        sw
          ..reset()
          ..start();
        se.decodeDocumentBinary(bytes);
        dec = math.min(dec, sw.elapsedMicroseconds / 1000);
      }
      _results.add({'scenario': 'save/load mixed n=$n (profile app, JIT-free AOT)', 'containerMB': _r(bytes.length / 1048576), 'encodeMs': _r(enc), 'decodeMs': _r(dec)});
    }
  }

  @override
  Widget build(BuildContext context) {
    _pr = View.of(context).devicePixelRatio;
    return Scaffold(
      appBar: AppBar(title: Text('S4 benchmark: $_status'), actions: [IconButton(icon: const Icon(Icons.play_arrow), onPressed: _running ? null : _run)]),
      body: LayoutBuilder(builder: (context, c) {
        _size = c.biggest;
        return ClipRect(child: RepaintBoundary(child: CustomPaint(painter: _Painter(this, _tick), size: Size.infinite)));
      }),
    );
  }
}

class _Painter extends CustomPainter {
  _Painter(this.s, Listenable l) : super(repaint: l);
  final _S4BenchPageState s;

  void _drawLive(Canvas canvas) {
    final pts = s._live;
    if (pts.isEmpty) return;
    final el = se.inkElementFromDocumentSamples('live', pts, brush: const se.BrushConfig(width: 4), color: 0xFF000000)!;
    final sink = FlutterRenderSink(canvas, s._view);
    sink.beginElement('live', el.frame.toAffine());
    sink.drawPath(() => se.buildOutline(el.ink, el.brush), fill: el.color);
    sink.endElement();
  }

  @override
  void paint(Canvas canvas, Size size) {
    final v = s._view;
    if (s._mode == _Mode.layered && s._cache.canServe(s._scene, v, size, s._pr)) {
      s._cache.paint(canvas, size, s._scene, v, paths: s._paths, images: s._images, transformOf: s._transformOf, live: _drawLive);
      s._served++;
      return;
    }
    if (s._mode == _Mode.proxy && !s._restVector && s._proxy.canServe(s._scene, v, size, s._pr)) {
      s._proxy.paint(canvas, v);
      _drawLive(canvas);
      s._served++;
      return;
    }
    canvas.drawRect(Offset.zero & size, Paint()..color = const Color(0xFFFFFFFF));
    se.walkScene(s._scene, FlutterRenderSink(canvas, v, paths: s._paths, images: s._images), options: se.RenderOptions(viewRect: v.visibleDocument(size.width, size.height), transformOf: s._transformOf));
    _drawLive(canvas);
    s._vectorFrames++;
  }

  @override
  bool shouldRepaint(covariant CustomPainter old) => true;
}

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:sketch_engine/sketch_engine.dart' as se;
import 'package:sketch_flutter/sketch_flutter.dart';

import 'bench.dart' show summarize;

// Full-editor benchmark (S4-2): the real SketchCanvas, toolbar and controller (layered cache on, default config), driven
// by synthetic pointer events through Flutter's gesture binding, on mixed scenes with strokes, shapes, text boxes and
// sticky notes. Reproducible: deterministic scenes, fixed scripts and durations.
//
//   flutter build windows --profile --dart-define=AUTO=bench --dart-define=SUITE=editor --dart-define=OUT=D:/path/result.json

double? _r(double v, [int d = 2]) => v.isFinite ? double.parse(v.toStringAsFixed(d)) : null;

const _words = [
  'Kế hoạch tuần tới',
  'Ý tưởng: gom nhóm công việc theo mức ưu tiên',
  'Plan the sprint: tasks, owners, dates',
  'Ghi chú họp\n- quyết định API\n- xem lại định dạng lưu trữ',
  'Đường đi tới mục tiêu',
  'Follow up with the team about the next step',
];

/// Mixed editor scene: about 80 % strokes (30 % at half opacity), 8 % shapes, 7 % text boxes (one to three lines,
/// Vietnamese and English, some bold or rotated), 5 % sticky notes. [dense] packs everything into a quarter of the area.
se.Scene editorScene(int n, {bool dense = false, int seed = 5, List<se.AssetRef> images = const [], bool frames = false}) {
  final rng = math.Random(seed);
  final side = sideOf(n, dense: dense);
  final ids = <String>[];
  final els = <String, se.Element>{};
  const colors = [0xFF1B1B1B, 0xFFB3261E, 0xFF1E5AA8, 0xFF188038, 0xFFF9AB00];
  for (var i = 0; i < n; i++) {
    final x = rng.nextDouble() * side, y = rng.nextDouble() * side;
    final k = rng.nextDouble();
    se.Element e;
    if (k < 0.78) {
      final pts = <se.StrokeSample>[];
      var px = 0.0, py = 0.0, h = rng.nextDouble() * 6.28, c = 0.0;
      final len = 40 + rng.nextInt(120);
      for (var j = 0; j < len; j++) {
        pts.add(se.StrokeSample(px, py, j * 8333, pressure: 0.2 + 0.7 * math.sin(math.pi * j / len)));
        c = (c + (rng.nextDouble() - 0.5) * 0.05).clamp(-0.2, 0.2);
        h += c;
        px += math.cos(h) * 2.5;
        py += math.sin(h) * 2.5;
      }
      e = se.InkStrokeElement(id: 'e$i', ink: se.InkData.fromSamples(pts), brush: se.BrushConfig(width: 2 + rng.nextDouble() * 4), color: colors[i % 5], opacity: rng.nextDouble() < 0.3 ? 0.5 : 1, frame: se.Frame(x, y));
    } else if (k < 0.86) {
      e = se.ShapeElement(id: 'e$i', kind: se.ShapeKind.values[rng.nextInt(4)], width: 40 + rng.nextDouble() * 120, height: 30 + rng.nextDouble() * 90, fill: rng.nextBool() ? 0x803D5AFE : 0xFFFFE08A, stroke: 0xFF202020, frame: se.Frame(x, y, rng.nextDouble() < 0.2 ? rng.nextDouble() : 0));
    } else if (k < 0.92) {
      final t = se.TextElement(id: 'e$i', text: _words[i % _words.length], fontSize: 14 + rng.nextInt(3) * 4.0, fontWeight: rng.nextDouble() < 0.3 ? 700 : 400, width: 150, height: 40, padding: 4, autoHeight: true, frame: se.Frame(x, y, rng.nextDouble() < 0.15 ? (rng.nextDouble() - 0.5) * 0.6 : 0));
      e = t.copyWith(height: SketchEditorController.fitTextHeight(t));
    } else if (k < 0.96 || images.isEmpty) {
      e = se.StickyNoteElement(id: 'e$i', title: rng.nextBool() ? 'Việc cần làm' : null, text: _words[(i + 1) % _words.length], color: const [0xFFFFE08A, 0xFFB5E3FF, 0xFFC8F2C2, 0xFFFFC1CC][i % 4], width: 160, height: 140, fontSize: 15, frame: se.Frame(x, y));
    } else {
      final a = images[i % images.length];
      e = se.ImageElement(id: 'e$i', asset: a, width: 180, height: 180 * a.pixelHeight / a.pixelWidth, opacity: rng.nextDouble() < 0.3 ? 0.8 : 1, frame: se.Frame(x, y));
    }
    els[e.id] = e;
    ids.add(e.id);
  }
  var scene = se.Scene(layers: [se.Layer(id: 'layer-1', elementIds: ids)], elements: els);
  if (frames) {
    // One frame per 250 elements, around ten consecutive elements (explicit members), at the back of the layer.
    // Members are the seed element and its nine nearest neighbours, so a frame is a local region as on a real board.
    final pos = {for (final e in els.values) e.id: (e.frame.x, e.frame.y)};
    final taken = <String>{};
    for (var f = 0; f * 250 < n; f++) {
      final seed = pos['e${f * 250}']!;
      final near = (pos.entries.where((p) => !taken.contains(p.key)).toList()
            ..sort((a, b) => ((a.value.$1 - seed.$1) * (a.value.$1 - seed.$1) + (a.value.$2 - seed.$2) * (a.value.$2 - seed.$2))
                .compareTo((b.value.$1 - seed.$1) * (b.value.$1 - seed.$1) + (b.value.$2 - seed.$2) * (b.value.$2 - seed.$2))))
          .take(10)
          .map((p) => p.key)
          .toList();
      taken.addAll(near);
      scene = se.Frames.createFromSelection(scene, 'frame$f', near, 'layer-1', title: 'Khung $f').apply(scene).scene;
    }
  }
  return scene;
}

double sideOf(int n, {bool dense = false}) => math.sqrt(n / 0.0009) * (dense ? 0.5 : 1);

/// [scene] with [count] connectors between neighbouring eligible elements (each placed just above the higher of its two
/// objects), and a mid-z shape with five connectors. Returns the scene, the hub id and the number of connectors.
(se.Scene, String, int) connectorScene(se.Scene scene, int count) {
  final ed = se.SketchEditor(scene, maxSteps: 1);
  final order = paintOrder(scene).map((p) => p.element.id).toList();
  final eligible = [for (final id in order) if (se.Connectors.isEligibleTarget(scene.element(id)) && scene.placementOf(id)!.isLayer) id];
  final pos = {for (final id in eligible) id: (scene.element(id)!.frame.x, scene.element(id)!.frame.y)};
  final hub = [for (final id in eligible.sublist(eligible.length ~/ 2)) if (scene.element(id) is se.ShapeElement) id].first;
  String nearest(String from, Set<String> not) {
    final p = pos[from]!;
    String? best;
    var bd = double.infinity;
    for (final id in eligible) {
      if (id == from || not.contains(id)) continue;
      final q = pos[id]!;
      final d = (q.$1 - p.$1) * (q.$1 - p.$1) + (q.$2 - p.$2) * (q.$2 - p.$2);
      if (d < bd) {
        bd = d;
        best = id;
      }
    }
    return best!;
  }

  var made = 0;
  void connect(String a, String b, int i) {
    final s = ed.scene;
    final (ua, va) = se.Connectors.sideMidpoints[i % 4];
    final (ub, vb) = se.Connectors.sideMidpoints[(i + 2) % 4];
    ed.apply(se.Connectors.create(
        s,
        se.ConnectorElement(
            id: 'conn$made',
            start: se.Connectors.attach(s, a, ua, va),
            end: se.Connectors.attach(s, b, ub, vb),
            endArrow: i % 4 == 1 ? se.ArrowHead.arrow : se.ArrowHead.none,
            dash: i % 4 == 2 ? se.LineDash.dashed : se.LineDash.solid,
            stroke: 0xFF5F6368),
        layerId: 'layer-1'));
    made++;
  }

  final used = <String>{hub};
  for (var i = 0; i < 5; i++) {
    final b = nearest(hub, used);
    used.add(b);
    connect(hub, b, i);
  }
  final step = math.max(1, eligible.length ~/ math.max(1, count - 5));
  for (var i = 0; made < count && i < eligible.length; i += step) {
    final a = eligible[i];
    if (a == hub) continue;
    connect(a, nearest(a, {hub}), made);
  }
  return (ed.scene, hub, made);
}

class EditorBenchPage extends StatefulWidget {
  const EditorBenchPage({super.key, this.auto = false, this.outPath, this.exitWhenDone = false, this.connectors = false});
  final bool auto;

  /// Run the connector suite (S4-4d) instead of the editor suite.
  final bool connectors;

  /// Quit the process when the run is done (unattended desktop runs only).
  final bool exitWhenDone;
  final String? outPath;
  @override
  State<EditorBenchPage> createState() => _EditorBenchPageState();
}

class _EditorBenchPageState extends State<EditorBenchPage> {
  final c = SketchEditorController(mode: EditorMode.whiteboard);
  final _canvasKey = GlobalKey();
  final _timings = <FrameTiming>[];
  final _results = <Map<String, Object?>>[];
  final _clock = Stopwatch()..start();
  var _status = 'idle';
  var _pointer = 1000;

  @override
  void initState() {
    super.initState();
    SchedulerBinding.instance.addTimingsCallback(_timings.addAll);
    FlutterError.onError = (d) => _log('FLUTTER ERROR ${d.exceptionAsString()}');
    if (widget.auto) WidgetsBinding.instance.addPostFrameCallback((_) => _run());
  }

  @override
  void dispose() {
    c.dispose();
    super.dispose();
  }

  void _log(String m) {
    final p = widget.outPath;
    if (p != null) File('$p.log').writeAsStringSync('${DateTime.now().toIso8601String()} $m\n', mode: FileMode.append);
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

  Offset get _origin => (_canvasKey.currentContext!.findRenderObject()! as RenderBox).localToGlobal(Offset.zero);
  Size get _size => c.viewport;

  void _pe(PointerEvent e) => GestureBinding.instance.handlePointerEvent(e);
  Duration get _now => _clock.elapsed;

  void _down(int id, Offset p, PointerDeviceKind kind) => _pe(PointerDownEvent(pointer: id, kind: kind, position: _origin + p, pressure: 0.5, pressureMin: 0, pressureMax: 1, timeStamp: _now));
  void _move(int id, Offset p, PointerDeviceKind kind) => _pe(PointerMoveEvent(pointer: id, kind: kind, position: _origin + p, pressure: 0.5, pressureMin: 0, pressureMax: 1, timeStamp: _now));
  void _up(int id, Offset p, PointerDeviceKind kind) => _pe(PointerUpEvent(pointer: id, kind: kind, position: _origin + p, timeStamp: _now));

  /// Drives a pointer along [path] (t in seconds -> canvas point) for [d], one move per frame.
  Future<({int frames, double seconds})> _drag(Duration d, Offset Function(double t) path, {PointerDeviceKind kind = PointerDeviceKind.mouse}) async {
    final id = _pointer++;
    _down(id, path(0), kind);
    final sw = Stopwatch()..start();
    var f = 0;
    _firstCachedMs = null;
    _firstCachedFrame = null;
    final served0 = c.proxyFrames;
    while (sw.elapsed < d) {
      await _frame();
      if (_firstCachedMs == null && c.proxyFrames > served0) {
        _firstCachedMs = sw.elapsedMicroseconds / 1000;
        _firstCachedFrame = f;
      }
      _move(id, path(sw.elapsedMicroseconds / 1e6), kind);
      f++;
    }
    _up(id, path(sw.elapsedMicroseconds / 1e6), kind);
    await _frame();
    return (frames: f, seconds: sw.elapsedMicroseconds / 1e6);
  }

  Future<({int frames, double seconds})> _drive(Duration d, void Function(double t) step) async {
    final sw = Stopwatch()..start();
    var f = 0;
    while (sw.elapsed < d) {
      step(sw.elapsedMicroseconds / 1e6);
      await _frame();
      f++;
    }
    return (frames: f, seconds: sw.elapsedMicroseconds / 1e6);
  }

  int _captures0 = 0;
  double? _firstCachedMs;
  int? _firstCachedFrame;

  /// Of the last [_drag]: milliseconds and frames from the press until the first frame drawn from the cache.
  Map<String, Object?> get _firstCached => {'msUntilFirstCachedFrame': _firstCachedMs == null ? null : _r(_firstCachedMs!, 0), 'framesBeforeFirstCachedFrame': _firstCachedFrame};
  void _reset() {
    _timings.clear();
    c.resetRenderStats();
    _captures0 = c.cache.captures;
  }

  /// MemAvailable from /proc/meminfo (Android, Linux) in MB, or null where there is none (Windows).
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

  Map<String, Object?> _stats(String name, int frames, double seconds, [Map<String, Object?> extra = const {}]) {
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
      'framesFromCache': c.proxyFrames,
      'framesFromVector': c.vectorFrames,
      'cacheCaptures': c.cache.captures - _captures0,
      'cacheMB': _r(c.cache.bytes / 1048576, 1),
      'rssMB': _r(ProcessInfo.currentRss / 1048576, 0),
      'memAvailableMB': _memAvailableMB() == null ? null : _r(_memAvailableMB()!, 0),
      ...extra,
    };
  }

  /// Waits until the cache is up to date for the current view, scene and selection (capture done) and serves the view,
  /// up to [limit]. Milliseconds, or null.
  Future<double?> _untilSharp(Duration limit) async {
    final sw = Stopwatch()..start();
    while (sw.elapsed < limit) {
      await _frame();
      if (c.cacheUpToDate && c.shouldServeProxy()) return sw.elapsedMicroseconds / 1000;
      await Future<void>.delayed(const Duration(milliseconds: 8));
    }
    return null;
  }

  Future<void> _run() async {
    setState(() => _status = 'running');
    final view = View.of(context);
    await _settle(500);
    final env = <String, Object?>{
      'when': DateTime.now().toIso8601String(),
      'os': Platform.operatingSystem,
      'osVersion': Platform.operatingSystemVersion,
      'cpus': Platform.numberOfProcessors,
      'buildMode': kReleaseMode ? 'release' : (kProfileMode ? 'profile' : 'debug'),
      'devicePixelRatio': view.devicePixelRatio,
      'logicalSize': [_size.width, _size.height],
      'displayRefreshHz': view.display.refreshRate,
      'font': bundledFontFamily,
      'cacheConfig': {'minElements': c.cache.config.minElements, 'maxBytes': c.cache.config.maxBytes, 'overscan': c.cache.config.overscan, 'maxLive': c.cache.maxLive},
      'scene': 'editorScene: 78 % strokes (30 % at half opacity), 8 % shapes, 6 % text boxes, 4 % sticky notes, 4 % images (4 shared 1024x768 PNGs, 30 % translucent), one frame per 250 elements with 10 members; one layer',
      'driver': 'synthetic pointer events through GestureBinding into the real SketchCanvas; one move per frame',
    };
    try {
      if (widget.connectors) {
        env['scene'] = '${env['scene']} (overlapping, part translucent); plus connectors between neighbouring shapes, text, notes and images (2 % of n, straight, a quarter with end arrows, a quarter dashed), and a hub shape with five connectors';
        for (var k = 0; k < 4; k++) {
          _images.add(se.importImage(await _png(1024, 768, k)).asset!);
        }
        for (final n in [2000, 10000]) {
          await _connectorSuite(n);
        }
      } else {
        await _imageSuite();
        for (final (n, dense) in [(2000, false), (2000, true), (10000, false)]) {
          await _sceneSuite(n, dense);
        }
      }
    } catch (e, st) {
      _results.add({'error': '$e', 'stack': '$st'});
      _log('ERROR $e\n$st');
    }
    final report = const JsonEncoder.withIndent('  ').convert({'environment': env, 'results': _results});
    if (widget.outPath != null) File(widget.outPath!).writeAsStringSync(report);
    setState(() => _status = 'done');
    await Clipboard.setData(ClipboardData(text: report));
    if (widget.exitWhenDone) exit(0);
  }

  /// The topmost element under the viewport centre of [kind] near the middle of the z-order, and a view centred on it.
  (String, int)? _pickMidZ(se.Scene s, bool Function(se.Element) want) {
    final order = paintOrder(s);
    for (var k = order.length ~/ 2; k < order.length; k++) {
      final e = order[k].element;
      if (want(e)) return (e.id, k);
    }
    return null;
  }

  /// A screen point where [id] is the topmost hit, scanning its bounds, or null.
  Offset? _pointOn(String id) {
    final b = c.scene.documentBounds(id)!;
    final hit = se.SceneHitTester(c.scene);
    for (var gy = 1; gy < 24; gy++) {
      for (var gx = 1; gx < 24; gx++) {
        final x = b.left + b.width * gx / 24, y = b.top + b.height * gy / 24;
        if (hit.hitPoint(x, y, radius: 6 / c.view.scale) == id) {
          final (sx, sy) = c.view.toScreen(x, y);
          return Offset(sx, sy);
        }
      }
    }
    return null;
  }

  void _centreOn(String id, {double scale = 1}) {
    final b = c.scene.documentBounds(id)!;
    c.setView(se.ViewTransform(scale: scale, ox: _size.width / 2 - b.centerX * scale, oy: _size.height / 2 - b.centerY * scale));
  }

  final _images = <se.StoredAsset>[];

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

  /// Import (type check + SHA-256) and decode cost of inserting one image, measured in the real editor.
  Future<void> _imageSuite() async {
    for (var k = 0; k < 4; k++) {
      _images.add(se.importImage(await _png(1024, 768, k)).asset!);
    }
    final big = await _png(3000, 2000, 99);
    c.load(SketchEditorController.newDocument());
    await _settle(300);
    _reset();
    final decodes0 = c.images.decodes;
    final sw = Stopwatch()..start();
    final id = c.insertImage(big);
    final importMs = sw.elapsedMicroseconds / 1000;
    var decodedMs = double.nan;
    while (sw.elapsed < const Duration(seconds: 5)) {
      await _frame();
      if (c.images.decodes > decodes0) {
        decodedMs = sw.elapsedMicroseconds / 1000;
        break;
      }
    }
    await _settle(300);
    _results.add({..._stats('insert a 3000x2000 PNG (${(big.length / 1048576).toStringAsFixed(1)} MB)', 0, 1), 'inserted': id != null, 'importMs': _r(importMs, 1), 'msUntilDecoded': _r(decodedMs, 0), 'decodedImageMB': _r(c.images.bytes / 1048576, 1)});
  }

  Future<void> _sceneSuite(int n, bool dense) async {
    final tag = 'n=$n${dense ? ' dense' : ''}';
    _log('scene $tag');
    final rss0 = ProcessInfo.currentRss;
    final scene = editorScene(n, dense: dense, images: [for (final a in _images) a.ref], frames: true);
    var store = se.AssetStore.empty;
    for (final a in _images) {
      store = store.put(a);
    }
    c.load(SketchEditorController.newDocument().copyWith(scene: scene, assets: store));
    await c.images.preload([for (final a in _images) a.ref.id]);
    c.tool = SketchTool.select;
    await _settle(300);
    c.fitToContent();
    await _settle(300);
    final side = sideOf(n, dense: dense);
    c.setView(se.ViewTransform(scale: 1, ox: _size.width / 2 - side / 2, oy: _size.height / 2 - side / 2));
    _reset();
    final firstSharp = await _untilSharp(const Duration(seconds: 6));
    _results.add({'scenario': 'first capture $tag', 'msUntilSharp': firstSharp == null ? null : _r(firstSharp, 0), 'cacheMB': _r(c.cache.bytes / 1048576, 1), 'rssMBDelta': _r((ProcessInfo.currentRss - rss0) / 1048576, 0)});

    // 1. Pan (trackpad/wheel path), cache valid.
    _reset();
    final v0 = c.view;
    var r = await _drive(const Duration(seconds: 2), (t) => c.setView(v0.panned(math.cos(t * 1.6) * _size.width * 0.3, math.sin(t * 1.6) * _size.height * 0.3)));
    c.setView(v0);
    _results.add(_stats('pan $tag', r.frames, r.seconds));

    // 2. Drag a mid-z shape (select tool, mouse), 3. resize it by a corner handle, 4. rotate it.
    final shape = _pickMidZ(c.scene, (e) => e is se.ShapeElement && e.frame.rotation == 0);
    if (shape != null) {
      final (id, z) = shape;
      _centreOn(id);
      c.select([id]);
      await _untilSharp(const Duration(seconds: 6));
      final centre = Offset(_size.width / 2, _size.height / 2);
      var hit = se.SceneHitTester(c.scene).hitPoint(c.view.toDocument(centre.dx, centre.dy).$1, c.view.toDocument(centre.dx, centre.dy).$2, radius: 6);
      // Press on a point where the selected object itself is the topmost hit, so the selection is what moves.
      final on = _pointOn(id) ?? centre;
      _reset();
      r = await _drag(const Duration(seconds: 2), (t) => on + Offset(math.sin(t * 3) * 120, math.sin(t * 2) * 60));
      final pressedSelf = se.SceneHitTester(c.scene).hitPoint(c.view.toDocument(on.dx, on.dy).$1, c.view.toDocument(on.dx, on.dy).$2, radius: 6) == id;
      c.undo();
      _results.add(_stats('drag mid-z selection $tag', r.frames, r.seconds, {'zIndex': z, 'zFraction': _r(z / n, 2), 'pressedOn': pressedSelf ? 'the selected object' : 'not found: no point where the selection is topmost', ..._firstCached}));
      // Press on an element that is not selected and drag at once: it is selected at the press, before any capture. If a
      // frame title lies at the centre, press on the shape itself instead (frame drags are measured separately).
      var pressAt = centre;
      if (c.scene.element(hit ?? '') is se.FrameElement) {
        pressAt = _pointOn(id) ?? centre;
        hit = se.SceneHitTester(c.scene).hitPoint(c.view.toDocument(pressAt.dx, pressAt.dy).$1, c.view.toDocument(pressAt.dx, pressAt.dy).$2, radius: 6);
      }
      c.clearSelection();
      await _untilSharp(const Duration(seconds: 6));
      _reset();
      r = await _drag(const Duration(seconds: 2), (t) => pressAt + Offset(math.sin(t * 3) * 120, math.sin(t * 2) * 60));
      _results.add(_stats('press-and-drag an unselected element $tag', r.frames, r.seconds, {'pressedOn': hit, ..._firstCached}));
      c.undo();
      // The same, with a 150 ms hold before moving (a deliberate press): the capture started at the press has time to land.
      c.clearSelection();
      await _untilSharp(const Duration(seconds: 6));
      _reset();
      r = await _drag(const Duration(milliseconds: 2150), (t) => t < 0.15 ? pressAt : pressAt + Offset(math.sin((t - 0.15) * 3) * 120, math.sin((t - 0.15) * 2) * 60));
      _results.add(_stats('press, hold 150 ms, drag an unselected element $tag', r.frames, r.seconds, {'pressedOn': hit, ..._firstCached}));
      c.undo();
      c.select([id]);
      await _untilSharp(const Duration(seconds: 6));
      final f = c.selectionFrame!;
      final (bx, by) = c.view.toScreen(f.pointAt(1, 1).$1, f.pointAt(1, 1).$2);
      _reset();
      r = await _drag(const Duration(seconds: 2), (t) => Offset(bx, by) + Offset(math.sin(t * 3) * 60, math.sin(t * 3) * 40));
      _results.add(_stats('resize handle mid-z $tag', r.frames, r.seconds, {'zIndex': z, 'handleHit': c.canUndo}));
      await _untilSharp(const Duration(seconds: 6));
      final f2 = c.selectionFrame!;
      final (rx, ry) = f2.rotationHandleScreen(c.view, viewport: _size);
      final (cx, cy) = c.view.toScreen(f2.center.$1, f2.center.$2);
      final rr = Offset(rx - cx, ry - cy).distance, a0 = math.atan2(ry - cy, rx - cx);
      _reset();
      r = await _drag(const Duration(seconds: 2), (t) => Offset(cx, cy) + Offset.fromDirection(a0 + math.sin(t * 2) * 1.2, rr));
      _results.add(_stats('rotate handle mid-z $tag', r.frames, r.seconds, {'zIndex': z}));
    }

    // Drag a frame (by its title bar) with its ten members: the frame and the members move live, everything else is cached.
    final frameIds = [for (final e in c.scene.elements.values) if (e is se.FrameElement) e.id];
    if (frameIds.isNotEmpty) {
      final fid = frameIds[frameIds.length ~/ 2];
      _centreOn(fid);
      c.select([fid]);
      await _untilSharp(const Duration(seconds: 6));
      final f = c.scene.element(fid)! as se.FrameElement;
      final (tx, ty) = c.view.toScreen(f.frame.x + 30, f.frame.y - 10);
      _reset();
      r = await _drag(const Duration(seconds: 2), (t) => Offset(tx, ty) + Offset(math.sin(t * 3) * 120, math.sin(t * 2) * 60));
      final moved = c.scene.element(fid)!.frame.x != f.frame.x;
      final order = paintOrder(c.scene).map((p) => p.element.id).toList();
      final zs = [for (final m in [fid, ...f.memberIds]) order.indexOf(m)];
      _results.add(_stats('drag a frame with 10 members $tag', r.frames, r.seconds, {'members': f.memberIds.length, 'frameMoved': moved, 'zSpanOfFrameAndMembers': zs.reduce(math.max) - zs.reduce(math.min) + 1, 'maxLive': c.cache.maxLive, ..._firstCached}));
      c.undo();
      await _settle(300);
    }

    // 5. Typing into a mid-z sticky note: one preview per character (about 30 per second), one commit at the end.
    final note = _pickMidZ(c.scene, (e) => e is se.StickyNoteElement);
    if (note != null) {
      final (id, z) = note;
      _centreOn(id);
      c.select([id]);
      await _untilSharp(const Duration(seconds: 6));
      c.beginTextEdit(id);
      final base = c.editingText;
      const typed = ' thêm nội dung mới cho ghi chú này, gõ từng chữ một để đo độ trễ';
      _reset();
      var i = 0;
      r = await _drive(const Duration(seconds: 2), (t) {
        final want = (t * 30).floor().clamp(0, typed.length);
        if (want != i) {
          i = want;
          c.updateEditingText(base + typed.substring(0, i));
        }
      });
      final served = c.proxyFrames;
      c.commitTextEdit();
      _results.add(_stats('typing in a mid-z sticky note $tag', r.frames, r.seconds, {'zIndex': z, 'characters': i, 'framesFromCacheWhileTyping': served}));
      await _settle(300);
    }

    // 6. Writing with the pen (stylus events) over the content: 8 strokes of 500 ms.
    c.tool = SketchTool.pen;
    c.setView(v0);
    await _untilSharp(const Duration(seconds: 6));
    _reset();
    var frames = 0;
    final sw = Stopwatch()..start();
    for (var k = 0; k < 8; k++) {
      final s0 = Offset(_size.width * (0.2 + 0.07 * k), _size.height * 0.3);
      final d = await _drag(const Duration(milliseconds: 500), (t) => s0 + Offset(t * 200, math.sin(t * 12) * 40), kind: PointerDeviceKind.stylus);
      frames += d.frames;
      await _settle(150);
    }
    _results.add(_stats('writing 8 strokes $tag', frames, sw.elapsedMicroseconds / 1e6));
    c.tool = SketchTool.select;

    // 7. Deep zoom-out to 0.1, stop, then back to 1, stop: frame times while zooming and time until sharp again.
    c.setView(v0);
    await _untilSharp(const Duration(seconds: 6));
    final mid = Offset(_size.width / 2, _size.height / 2);
    _reset();
    final vz = c.view;
    r = await _drive(const Duration(seconds: 1), (t) => c.setView(vz.zoomedAt(mid.dx, mid.dy, vz.scale * math.pow(0.1, math.min(1.0, t)).toDouble())));
    c.setView(vz.zoomedAt(mid.dx, mid.dy, vz.scale * 0.1));
    final zoomOut = _stats('zoom out to ${c.view.scale.toStringAsFixed(2)} $tag', r.frames, r.seconds);
    _reset();
    final outSharp = await _untilSharp(const Duration(seconds: 8));
    _results.add({...zoomOut, 'stationaryAfter': _stats('stationary after zoom-out $tag', 0, 1), 'msUntilSharpAfterStop': outSharp == null ? null : _r(outSharp, 0)});
    _reset();
    final vo = c.view;
    r = await _drive(const Duration(seconds: 1), (t) => c.setView(vo.zoomedAt(mid.dx, mid.dy, vo.scale * math.pow(10, math.min(1.0, t)).toDouble())));
    c.setView(vo.zoomedAt(mid.dx, mid.dy, vo.scale * 10));
    final zoomIn = _stats('zoom back in to ${c.view.scale.toStringAsFixed(2)} $tag', r.frames, r.seconds);
    _reset();
    final inSharp = await _untilSharp(const Duration(seconds: 8));
    _results.add({...zoomIn, 'stationaryAfter': _stats('stationary after zoom-in $tag', 0, 1), 'msUntilSharpAfterStop': inSharp == null ? null : _r(inSharp, 0)});
    _results.add({'scenario': 'memory $tag', 'rssMBDeltaSinceLoad': _r((ProcessInfo.currentRss - rss0) / 1048576, 0), 'cacheMB': _r(c.cache.bytes / 1048576, 1), 'totalCaptures': c.cache.captures});
  }

  /// S4-4d: the mixed scene with about 2 % connectors. Drags, resizes and connector edits where connectors must follow.
  Future<void> _connectorSuite(int n) async {
    final tag = 'n=$n';
    _log('connectors $tag');
    final rss0 = ProcessInfo.currentRss;
    var scene = editorScene(n, images: [for (final a in _images) a.ref], frames: true);
    final (withConnectors, hub, count) = connectorScene(scene, (n * 0.02).round());
    scene = withConnectors;
    var store = se.AssetStore.empty;
    for (final a in _images) {
      store = store.put(a);
    }
    c.load(SketchEditorController.newDocument().copyWith(scene: scene, assets: store));
    await c.images.preload([for (final a in _images) a.ref.id]);
    c.tool = SketchTool.select;
    await _settle(300);
    _centreOn(hub);
    _reset();
    final firstSharp = await _untilSharp(const Duration(seconds: 6));
    _results.add({'scenario': 'first capture $tag', 'connectors': count, 'msUntilSharp': firstSharp == null ? null : _r(firstSharp, 0), 'cacheMB': _r(c.cache.bytes / 1048576, 1)});

    final v0 = c.view;
    _reset();
    var r = await _drive(const Duration(seconds: 2), (t) => c.setView(v0.panned(math.cos(t * 1.6) * _size.width * 0.3, math.sin(t * 1.6) * _size.height * 0.3)));
    c.setView(v0);
    _results.add(_stats('pan $tag', r.frames, r.seconds));

    // Drag the hub with its five connectors (they are live with it; the rest comes from the cache).
    c.select([hub]);
    await _untilSharp(const Duration(seconds: 6));
    final on = _pointOn(hub) ?? Offset(_size.width / 2, _size.height / 2);
    final before = c.scene.element(hub);
    final order = paintOrder(c.scene).map((p) => p.element.id).toList();
    final attached = se.Connectors.attachedTo(c.scene, {hub});
    final zs = [order.indexOf(hub), for (final k in attached) order.indexOf(k)];
    final live = {'liveElements': 1 + attached.length, 'zSpanOfShapeAndConnectors': zs.reduce(math.max) - zs.reduce(math.min) + 1, 'maxLive': c.cache.maxLive};
    _reset();
    r = await _drag(const Duration(seconds: 2), (t) => on + Offset(math.sin(t * 3) * 120, math.sin(t * 2) * 60));
    final dragStats = _stats('drag a shape with 5 connectors $tag', r.frames, r.seconds, {'moved': !identical(c.scene.element(hub), before), 'attachedConnectors': attached.length, ...live, ..._firstCached});
    // Invalidation: the commit changes the shape and its connectors; time until the cache serves sharp again.
    final recapture = await _untilSharp(const Duration(seconds: 6));
    _results.add({...dragStats, 'msUntilSharpAfterCommit': recapture == null ? null : _r(recapture, 0)});
    c.undo();

    // Resize it by a corner handle: the connectors follow in the preview of every frame.
    c.select([hub]);
    await _untilSharp(const Duration(seconds: 6));
    final f = c.selectionFrame!;
    final (bx, by) = c.view.toScreen(f.pointAt(1, 1).$1, f.pointAt(1, 1).$2);
    _reset();
    r = await _drag(const Duration(seconds: 2), (t) => Offset(bx, by) + Offset(math.sin(t * 3) * 60, math.sin(t * 3) * 40));
    _results.add(_stats('resize a shape with 5 connectors $tag', r.frames, r.seconds, live));
    c.undo();

    // Drag one connector end around the board (target lookup and re-attachment preview every frame).
    final k = attached.first;
    _centreOn(k);
    c.select([k]);
    await _untilSharp(const Duration(seconds: 6));
    final kf = c.selectionFrame!;
    final (ex, ey) = c.view.toScreen(kf.endpoints!.$2.$1, kf.endpoints!.$2.$2);
    final kBefore = c.scene.element(k);
    final onScreen = ex >= 0 && ey >= 0 && ex <= _size.width && ey <= _size.height;
    final grabbed = kf.hitHandle(c.view, ex, ey) != null;
    _reset();
    r = await _drag(const Duration(seconds: 2), (t) => Offset(ex, ey) + Offset(math.sin(t * 2.5) * 200, (1 - math.cos(t * 2)) * 120));
    _results.add(_stats('drag a connector end $tag', r.frames, r.seconds, {'endOnScreen': onScreen, 'handleHit': grabbed, 'changed': !identical(c.scene.element(k), kBefore)}));
    c.undo();

    // Waypoint editing: drag the insert handle of the first segment (adds a waypoint and moves it every frame).
    _centreOn(k);
    c.select([k]);
    await _untilSharp(const Duration(seconds: 6));
    final wf = c.selectionFrame!;
    final inserts = wf.insertHandles(c.view);
    if (inserts.isEmpty) {
      _results.add({'scenario': 'drag a new waypoint $tag', 'skipped': 'no insert handle at this zoom (segment shorter than 48 px)'});
    } else {
      final q = wf.handlePoint(HandleHit.insert(inserts.first));
      final (wx, wy) = c.view.toScreen(q.$1, q.$2);
      final kb = c.scene.element(k);
      _reset();
      r = await _drag(const Duration(seconds: 2), (t) => Offset(wx, wy) + Offset(math.sin(t * 2.5) * 120, (1 - math.cos(t * 2)) * 80));
      final kn = c.scene.element(k);
      _results.add(_stats('drag a new waypoint $tag', r.frames, r.seconds, {'changed': !identical(kn, kb), 'waypoints': kn is se.ConnectorElement ? kn.waypoints.length ~/ 2 : null}));
      c.undo();
    }

    // Draw a new connector with the tool from the hub across the view.
    c.tool = SketchTool.connector;
    await _untilSharp(const Duration(seconds: 6));
    final count0 = c.scene.elements.values.whereType<se.ConnectorElement>().length;
    _reset();
    r = await _drag(const Duration(seconds: 2), (t) => on + Offset(t * 120, math.sin(t * 3) * 80));
    final created = c.scene.elements.values.whereType<se.ConnectorElement>().length - count0;
    _results.add(_stats('draw a connector with the tool $tag', r.frames, r.seconds, {'created': created}));
    c.tool = SketchTool.select;
    if (created > 0) c.undo();
    await _settle(300);
    _results.add({'scenario': 'memory $tag', 'rssMBDeltaSinceLoad': _r((ProcessInfo.currentRss - rss0) / 1048576, 0), 'cacheMB': _r(c.cache.bytes / 1048576, 1), 'totalCaptures': c.cache.captures});
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Column(children: [
        SketchToolbar(controller: c),
        Text('Editor benchmark: $_status'),
        Expanded(child: SketchCanvas(key: _canvasKey, controller: c)),
      ]),
    );
  }
}

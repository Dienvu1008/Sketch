import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:sketch_engine/sketch_engine.dart' as se;
import 'package:sketch_flutter/sketch_flutter.dart';

/// Synthetic stand-ins for the handwriting hazards named in the S3 brief. They are NOT real handwriting; the real
/// evaluation waits for S Pen captures (device checklist step 7).
se.Scene hazards() {
  final els = <se.Element>[];
  var id = 0;
  final rng = math.Random(11);
  void add(List<se.StrokeSample> s, double x, double y, {double w = 2.2}) => els.add(se.InkStrokeElement(
        id: 'h${id++}',
        ink: se.InkData.fromSamples(s),
        brush: se.BrushConfig(width: w),
        color: 0xFF1B1B1B,
        frame: se.Frame(x, y),
        inputKind: se.InputKind.stylus,
      ));
  List<se.StrokeSample> path(List<(double, double)> pts) {
    final out = <se.StrokeSample>[];
    var t = 0;
    for (var i = 0; i + 1 < pts.length; i++) {
      final (ax, ay) = pts[i];
      final (bx, by) = pts[i + 1];
      final n = math.max(2, (math.sqrt(math.pow(bx - ax, 2) + math.pow(by - ay, 2)) / 0.8).round());
      for (var k = 0; k < n; k++) {
        out.add(se.StrokeSample(ax + (bx - ax) * k / n + (rng.nextDouble() - 0.5) * 0.15, ay + (by - ay) * k / n + (rng.nextDouble() - 0.5) * 0.15, t += 8333, pressure: 0.3 + 0.5 * math.sin(math.pi * out.length / 60).abs()));
      }
    }
    out.add(se.StrokeSample(pts.last.$1, pts.last.$2, t + 8333, pressure: 0.4));
    return out;
  }

  List<se.StrokeSample> arc(double r, double a0, double a1, {int n = 60}) => [for (var i = 0; i <= n; i++) se.StrokeSample(r * math.cos(a0 + (a1 - a0) * i / n), r * math.sin(a0 + (a1 - a0) * i / n), i * 8333, pressure: 0.5)];

  // Letters with diacritics: an "e" loop with an acute accent, an "a" with a dot-like ring, an "o" with a hook.
  for (var k = 0; k < 6; k++) {
    final x = 20.0 + k * 40;
    add(arc(9, 0.3, 2 * math.pi + 0.6), x, 60); // e-like loop
    add(path([(-2, -18), (4, -26)]), x, 60, w: 1.8); // acute accent, about 10 units long
    add([const se.StrokeSample(0, 0, 0, pressure: 0.7), const se.StrokeSample(0.3, 0.2, 8333, pressure: 0.7)], x + 14, 38, w: 2.6); // dot (i/j dot, diacritic)
  }
  // Tight curves: small loops of radius 3 to 5.
  for (var k = 0; k < 6; k++) {
    add(arc(3 + k * 0.4, 0, 4 * math.pi, n: 120), 30 + k * 35.0, 120);
  }
  // Close parallel strokes 3.5 units apart (hatching).
  for (var k = 0; k < 8; k++) {
    add(path([(0, 0), (60, 4), (120, 0), (180, 4)]), 20, 170 + k * 3.5, w: 1.4);
  }
  // Sharp direction changes: zigzags and a check mark.
  add(path([(0, 30), (12, 0), (24, 30), (36, 0), (48, 30), (60, 0)]), 30, 230);
  add(path([(0, 12), (8, 24), (34, 0)]), 130, 236);
  // Short marks: commas and tiny ticks.
  for (var k = 0; k < 8; k++) {
    add(path([(0, 0), (1.2, 2.5), (-0.4, 4.5)]), 30.0 + k * 22, 290, w: 2);
  }
  return se.Scene(layers: [se.Layer(id: 'L', elementIds: [for (final e in els) e.id])], elements: {for (final e in els) e.id: e});
}

Future<Uint8List> rgba(WidgetTester t, se.Scene scene, se.ViewTransform v, double tol, int w, int h) async {
  return (await t.runAsync(() async {
    final rec = ui.PictureRecorder();
    final c = ui.Canvas(rec);
    c.drawRect(ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()), ui.Paint()..color = const ui.Color(0xFFFFFFFF));
    se.walkScene(scene, FlutterRenderSink(c, v), options: se.RenderOptions(lodTolerance: tol));
    final pic = rec.endRecording();
    final img = await pic.toImage(w, h);
    final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
    img.dispose();
    pic.dispose();
    return bd!.buffer.asUint8List();
  }))!;
}

/// Darkness lost or gained relative to the reference: (mean abs diff, share of pixels off by > 32, ink coverage ratio).
(double, double, double) diff(Uint8List a, Uint8List b) {
  var sum = 0.0, big = 0, inkA = 0.0, inkB = 0.0;
  final n = a.length ~/ 4;
  for (var i = 0; i < n; i++) {
    final da = 255 - a[i * 4], db = 255 - b[i * 4];
    inkA += da;
    inkB += db;
    final d = (da - db).abs();
    sum += d;
    if (d > 32) big++;
  }
  return (sum / n, big / n, inkB / inkA);
}

Future<void> writePng(WidgetTester t, String name, List<Uint8List> panels, int w, int h) async {
  final both = Uint8List(w * panels.length * h * 4);
  for (var p = 0; p < panels.length; p++) {
    for (var y = 0; y < h; y++) {
      both.setRange((y * w * panels.length + p * w) * 4, (y * w * panels.length + p * w + w) * 4, panels[p], y * w * 4);
    }
  }
  final png = await t.runAsync(() async {
    final buf = await ui.ImmutableBuffer.fromUint8List(both);
    final desc = ui.ImageDescriptor.raw(buf, width: w * panels.length, height: h, pixelFormat: ui.PixelFormat.rgba8888);
    final codec = await desc.instantiateCodec();
    final fr = await codec.getNextFrame();
    final bytes = await fr.image.toByteData(format: ui.ImageByteFormat.png);
    return bytes!.buffer.asUint8List();
  });
  File('../../docs/sketch/results/$name')
    ..createSync(recursive: true)
    ..writeAsBytesSync(png!);
}

void main() {
  testWidgets('LOD versus full fidelity on handwriting hazards: numbers per deviation and zoom, images for review', (t) async {
    final scene = hazards();
    final inkRatios = <double>[];
    final rows = <String>['scale  maxDevPx  tolDoc  verbs(full->lod)   meanAbsDiff  pixels>32   inkRatio   (synthetic hazards; software rasterizer)'];
    for (final scale in [2.0, 1.0, 0.5, 0.25]) {
      final w = (280 * scale).ceil().clamp(80, 700), h = (320 * scale).ceil().clamp(80, 700);
      final v = se.ViewTransform(scale: scale);
      final full = await rgba(t, scene, v, 0, w, h);
      final panels = <Uint8List>[full];
      for (final dev in [0.5, 1.0, 1.5]) {
        final tol = LodPolicy(maxDeviationPx: dev, startBelowScale: 4).toleranceFor(scale);
        var vf = 0, vl = 0;
        for (final e in scene.elements.values.whereType<se.InkStrokeElement>()) {
          vf += se.buildOutline(e.ink, e.brush).verbCount;
          vl += se.buildOutline(e.ink, e.brush, lodTolerance: tol).verbCount;
        }
        final lod = await rgba(t, scene, v, tol, w, h);
        panels.add(lod);
        final (m, big, ink) = diff(full, lod);
        rows.add('${scale.toString().padRight(6)} ${dev.toString().padRight(9)} ${tol.toString().padRight(7)} ${'$vf->$vl'.padRight(18)} ${m.toStringAsFixed(3).padLeft(11)} ${(big * 100).toStringAsFixed(3).padLeft(8)} %  ${ink.toStringAsFixed(4).padLeft(8)}');
        inkRatios.add(ink);
      }
      await writePng(t, 's3-lod-hazards-scale-$scale.png', panels, w, h);
    }
    // ignore: avoid_print
    print(rows.join('\n'));
    File('../../docs/sketch/results/s3-lod-visual.txt').writeAsStringSync('${rows.join('\n')}\n');
    // No setting may make strokes disappear wholesale. Losses above a few percent are reported, not hidden (ADR-0010).
    for (final r in inkRatios) {
      expect(r, inInclusiveRange(0.75, 1.1));
    }
  });

  testWidgets('the editor painter draws exactly what export draws at the same view', (t) async {
    final scene = hazards();
    final c = SketchEditorController(document: SketchEditorController.newDocument(), useProxy: false);
    c.history.reset(scene);
    const w = 400, h = 360;
    c.setViewport(const ui.Size(400, 360), 1);
    final b = scene.contentBounds!.inflate(16);
    c.setView(se.ViewTransform(scale: 1, ox: -b.left, oy: -b.top));
    final painted = await t.runAsync(() async {
      final rec = ui.PictureRecorder();
      CommittedLayerPainter(c).paint(ui.Canvas(rec), const ui.Size(400, 360));
      final pic = rec.endRecording();
      final img = await pic.toImage(w, h);
      return (await img.toByteData(format: ui.ImageByteFormat.rawRgba))!.buffer.asUint8List();
    });
    final exported = await t.runAsync(() async {
      final r = await renderSceneImage(scene, scale: 1, padding: 16, background: const ui.Color(0xFFFFFFFF));
      final img = r.image;
      final rec = ui.PictureRecorder();
      final cv = ui.Canvas(rec);
      cv.drawRect(const ui.Rect.fromLTWH(0, 0, 400, 360), ui.Paint()..color = const ui.Color(0xFFFFFFFF));
      cv.drawImage(img, ui.Offset.zero, ui.Paint());
      final pic = rec.endRecording();
      final out = await pic.toImage(w, h);
      return (await out.toByteData(format: ui.ImageByteFormat.rawRgba))!.buffer.asUint8List();
    });
    final (m, big, _) = diff(painted!, exported!);
    expect(m, lessThan(0.01));
    expect(big, 0);
    c.dispose();
  });

  testWidgets('export ignores the editor LOD flag: full fidelity unless asked', (t) async {
    final scene = hazards();
    final full = await t.runAsync(() => renderSceneImage(scene, scale: 0.5));
    final again = await t.runAsync(() => renderSceneImage(scene, scale: 0.5, options: const se.RenderOptions()));
    final a = (await t.runAsync(() => full!.image.toByteData(format: ui.ImageByteFormat.rawRgba)))!.buffer.asUint8List();
    final b = (await t.runAsync(() => again!.image.toByteData(format: ui.ImageByteFormat.rawRgba)))!.buffer.asUint8List();
    expect(a, b);
    expect(const se.RenderOptions().lodTolerance, 0);
  });
}

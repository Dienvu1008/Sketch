import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:sketch_engine/sketch_engine.dart' as se;
import 'package:sketch_flutter/sketch_flutter.dart';

const size = ui.Size(360, 280);

/// Overlapping translucent strokes in several colors, opaque and translucent shapes, rotated text, and a second layer
/// at 60 % opacity: the cases where a wrong compositing order would show.
se.Scene overlapping({int strokes = 120, int seed = 7}) {
  final rng = math.Random(seed);
  final l1 = <String>[], l2 = <String>[];
  final els = <String, se.Element>{};
  for (var i = 0; i < strokes; i++) {
    final pts = <se.StrokeSample>[];
    var x = 0.0, y = 0.0, h = rng.nextDouble() * 6.28;
    for (var k = 0; k < 40; k++) {
      pts.add(se.StrokeSample(x, y, k * 8333, pressure: 0.3 + 0.6 * rng.nextDouble()));
      h += (rng.nextDouble() - 0.5) * 0.4;
      x += math.cos(h) * 4;
      y += math.sin(h) * 4;
    }
    final colors = [0xFFB3261E, 0xFF1E5AA8, 0xFF188038, 0xFFF9AB00];
    final e = se.InkStrokeElement(
      id: 's$i',
      ink: se.InkData.fromSamples(pts),
      brush: se.BrushConfig(width: 3 + rng.nextDouble() * 9),
      color: colors[i % 4],
      opacity: 0.35 + 0.5 * rng.nextDouble(),
      frame: se.Frame(30 + rng.nextDouble() * 300, 30 + rng.nextDouble() * 220),
    );
    els[e.id] = e;
    (i % 5 == 4 ? l2 : l1).add(e.id);
    if (i % 17 == 0) {
      final sh = se.ShapeElement(id: 'r$i', kind: se.ShapeKind.values[i % 4], width: 60, height: 40, fill: i % 2 == 0 ? 0x803D5AFE : 0xFFFFE08A, stroke: 0xFF202020, strokeWidth: 2, frame: se.Frame(rng.nextDouble() * 300, rng.nextDouble() * 220, rng.nextDouble()));
      els[sh.id] = sh;
      l1.add(sh.id);
    }
  }
  const t = se.TextElement(id: 'txt', text: 'Overlap test\nsecond line', width: 160, height: 60, fontSize: 18, color: 0xCC000000, frame: se.Frame(80, 90, 0.2));
  els[t.id] = t;
  l1.add(t.id);
  return se.Scene(layers: [se.Layer(id: 'L1', elementIds: l1), se.Layer(id: 'L2', opacity: 0.6, elementIds: l2)], elements: els);
}

Future<Uint8List> pixels(WidgetTester t, void Function(ui.Canvas) draw) async => (await t.runAsync(() async {
      final rec = ui.PictureRecorder();
      draw(ui.Canvas(rec));
      final pic = rec.endRecording();
      final img = await pic.toImage(size.width.toInt(), size.height.toInt());
      final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
      img.dispose();
      pic.dispose();
      return bd!.buffer.asUint8List();
    }))!;

Future<Uint8List> vector(WidgetTester t, se.Scene s, se.ViewTransform v, {se.Affine? Function(String)? transformOf}) => pixels(t, (c) {
      c.drawRect(ui.Offset.zero & size, ui.Paint()..color = const ui.Color(0xFFFFFFFF));
      se.walkScene(s, FlutterRenderSink(c, v), options: se.RenderOptions(viewRect: v.visibleDocument(size.width, size.height), transformOf: transformOf));
    });

/// (largest per-channel difference, mean per-channel difference)
(int, double) compare(Uint8List a, Uint8List b) {
  var mx = 0, sum = 0;
  for (var i = 0; i < a.length; i++) {
    final d = (a[i] - b[i]).abs();
    if (d > mx) mx = d;
    sum += d;
  }
  return (mx, sum / a.length);
}

void main() {
  const v = se.ViewTransform(scale: 1, ox: 0, oy: 0);

  Future<LayeredSceneCache> captured(WidgetTester t, se.Scene s, int lo, int hi, {int budget = 6000, double overscan = 0}) async {
    // Zero margin: the bitmap is rasterized at the same device positions as the reference, so any difference left is
    // compositing, which is what these tests prove. The margin's own effect is measured in raster_offset_test.dart.
    final c = LayeredSceneCache(ProxyConfig(minElements: 0, overscan: overscan));
    final r = await t.runAsync(() => c.capture(scene: s, view: v, viewport: size, pixelRatio: 1, paths: PathCache(), liveStart: lo, liveEnd: hi, chunkBudgetMicros: budget));
    expect(r, isNotNull);
    return c;
  }

  group('equivalence with vector rendering at the capture view', () {
    for (final (lo, hi) in [(0, 0), (40, 60), (70, 70), (0, 40), (100, 128)]) {
      testWidgets('live range [$lo, $hi)', (t) async {
        final s = overlapping();
        final n = paintOrder(s).length;
        final c = await captured(t, s, math.min(lo, n), math.min(hi, n));
        expect(c.canServe(s, v, size, 1), isTrue);
        final a = await vector(t, s, v);
        final b = await pixels(t, (cv) => c.paint(cv, size, s, v, paths: PathCache()));
        final (mx, mean) = compare(a, b);
        // ignore: avoid_print
        print('live [$lo,$hi): max channel diff $mx, mean $mean');
        expect(mx, lessThanOrEqualTo(4), reason: 'only 8-bit rounding of the intermediate images');
        expect(mean, lessThan(0.1));
      });
    }

    testWidgets('chunked capture (tiny time budget, many chunks) gives the same pixels', (t) async {
      final s = overlapping();
      final c = LayeredSceneCache(const ProxyConfig(minElements: 0, overscan: 0));
      final r = await t.runAsync(() => c.capture(scene: s, view: v, viewport: size, pixelRatio: 1, paths: PathCache(), liveStart: 50, liveEnd: 60, chunkBudgetMicros: 0));
      expect(r!.chunks, greaterThan(4));
      final (mx, _) = compare(await vector(t, s, v), await pixels(t, (cv) => c.paint(cv, size, s, v, paths: PathCache())));
      expect(mx, lessThanOrEqualTo(6), reason: 'each chunk adds at most one rounding step: ${r.chunks} chunks');
    });
  });

  group('validity follows actual scene changes', () {
    testWidgets('appending strokes at the split keeps the cache valid and correct (writing)', (t) async {
      final s = overlapping();
      final order = paintOrder(s);
      final l1Count = s.layerById('L1')!.elementIds.length;
      final c = await captured(t, s, l1Count, l1Count); // split at the end of L1
      final ed = se.SketchEditor(s);
      for (var k = 0; k < 5; k++) {
        ed.apply(se.Edits.add('L1', se.InkStrokeElement(id: 'w$k', ink: se.InkData.fromSamples([for (var i = 0; i < 30; i++) se.StrokeSample(i * 5.0, math.sin(i / 3) * 10, i * 8333, pressure: 0.6)]), brush: const se.BrushConfig(width: 6), color: 0xFF000000, frame: se.Frame(40, 40.0 + k * 30))));
      }
      final st = c.stateFor(ed.scene)!;
      expect(st.liveCount, 5, reason: 'the five new strokes are drawn live');
      expect(order.length + 5, st.order.length);
      expect(c.canServe(ed.scene, v, size, 1), isTrue);
      final (mx, _) = compare(await vector(t, ed.scene, v), await pixels(t, (cv) => c.paint(cv, size, ed.scene, v, paths: PathCache())));
      expect(mx, lessThanOrEqualTo(4), reason: 'new strokes sit below layer L2, exactly as in the vector render');
    });

    testWidgets('editing inside the live range keeps it valid; outside, layer opacity or visibility invalidates', (t) async {
      final s = overlapping();
      final order = paintOrder(s);
      final c = await captured(t, s, 40, 60);
      final inside = order[50].element.id, outside = order[10].element.id, after = order[90].element.id;
      se.Scene moved(String id) => (se.SketchEditor(s)..apply(se.Edits.translate(s, [id], 7, 3))).scene;
      expect(c.stateFor(moved(inside)), isNotNull);
      expect(c.stateFor(moved(outside)), isNull);
      expect(c.stateFor(moved(after)), isNull);
      expect(c.stateFor((se.SketchEditor(s)..apply(const se.UpdateLayer('L2', opacity: 0.5))).scene), isNull);
      expect(c.stateFor((se.SketchEditor(s)..apply(const se.UpdateLayer('L1', visible: false))).scene), isNull);
      final (mx, _) = compare(await vector(t, moved(inside), v), await pixels(t, (cv) => c.paint(cv, size, moved(inside), v, paths: PathCache())));
      expect(mx, lessThanOrEqualTo(4));
    });

    testWidgets('a drag drawn through transformOf keeps the dragged elements at their own z position', (t) async {
      final s = overlapping();
      final order = paintOrder(s);
      final c = await captured(t, s, 45, 55);
      final ids = {for (var i = 46; i < 54; i += 2) order[i].element.id};
      se.Affine? off(String id) => ids.contains(id) ? se.Affine.translation(25, -15) : null;
      expect(c.canServe(s, v, size, 1, mustBeLive: [46, 48, 50, 52]), isTrue);
      expect(c.canServe(s, v, size, 1, mustBeLive: [10]), isFalse, reason: 'selection outside the live range cannot use this cache');
      final (mx, _) = compare(await vector(t, s, v, transformOf: off), await pixels(t, (cv) => c.paint(cv, size, s, v, paths: PathCache(), transformOf: off)));
      expect(mx, lessThanOrEqualTo(4));
    });

    testWidgets('a live callback draws between the slices (the stroke being drawn stays under higher layers)', (t) async {
      final s = overlapping();
      final split = s.layerById('L1')!.elementIds.length;
      final c = await captured(t, s, split, split);
      final stroke = se.InkStrokeElement(id: 'live', ink: se.InkData.fromSamples([for (var i = 0; i < 60; i++) se.StrokeSample(i * 5.0, math.sin(i / 4) * 20, i * 8333, pressure: 0.7)]), brush: const se.BrushConfig(width: 10), color: 0xFF000000, frame: const se.Frame(20, 140));
      final withStroke = (se.SketchEditor(s)..apply(se.Edits.add('L1', stroke))).scene;
      final b = await pixels(t, (cv) => c.paint(cv, size, s, v, paths: PathCache(), live: (canvas) {
            final sink = FlutterRenderSink(canvas, v);
            sink.beginElement('live', stroke.frame.toAffine());
            sink.drawPath(() => se.buildOutline(stroke.ink, stroke.brush), fill: stroke.color);
            sink.endElement();
          }));
      final (mx, _) = compare(await vector(t, withStroke, v), b);
      expect(mx, lessThanOrEqualTo(4));
    });

    testWidgets('a newer capture supersedes an older one; invalidate frees the images', (t) async {
      final s = overlapping();
      final c = LayeredSceneCache(const ProxyConfig(minElements: 0));
      final results = await t.runAsync(() => Future.wait([
            c.capture(scene: s, view: v, viewport: size, pixelRatio: 1, paths: PathCache(), liveStart: 0, liveEnd: 0, chunkBudgetMicros: 0),
            c.capture(scene: s, view: v, viewport: size, pixelRatio: 1, paths: PathCache(), liveStart: 10, liveEnd: 20, chunkBudgetMicros: 0),
          ]));
      expect(results![0], isNull, reason: 'the first was superseded');
      expect(results[1], isNotNull);
      expect(c.stateFor(s)!.liveStart, 10);
      c.invalidate();
      expect(c.hasImage, isFalse);
      expect(c.stateFor(s), isNull);
    });

    testWidgets('zoom ratio, coverage and viewport limits; isSharpAt only at the capture view', (t) async {
      final s = overlapping();
      final c = await captured(t, s, 0, 0, overscan: 0.5);
      expect(c.isSharpAt(v), isTrue);
      expect(c.isSharpAt(v.panned(1, 0)), isFalse);
      expect(c.canServe(s, v.zoomedAt(180, 140, 3), size, 1), isFalse);
      expect(c.canServe(s, v.zoomedAt(180, 140, 0.5), size, 1), isTrue);
      // S4-3b: a smaller viewport inside the bitmaps is served (a soft keyboard); a larger one that they do not cover is not;
      // a different pixel ratio never is.
      expect(c.canServe(s, v, const ui.Size(100, 100), 1), isTrue);
      expect(c.canServe(s, v, ui.Size(size.width * 3, size.height * 3), 1), isFalse);
      expect(c.canServe(s, v, size, 2), isFalse);
      expect(c.bytes, lessThanOrEqualTo(const ProxyConfig().maxBytes));
    });
  });
}

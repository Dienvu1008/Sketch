import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:sketch_engine/sketch_engine.dart' as se;
import 'package:sketch_flutter/sketch_flutter.dart';

import 'font_support.dart';

/// Regression tests for scenes that mix translucent strokes, shapes, text boxes and sticky notes over two layers (one at
/// 60 % opacity), with the bundled font: cache compositing, an edit preview inside the cache, codecs, SVG line
/// agreement, PNG export and hit testing.
const size = ui.Size(480, 360);
const v = se.ViewTransform(scale: 1, ox: 0, oy: 0);

se.Scene mixedScene({int seed = 11}) {
  final rng = math.Random(seed);
  final l1 = <String>[], l2 = <String>[];
  final els = <String, se.Element>{};
  void add(se.Element e, {bool top = false}) {
    els[e.id] = e;
    (top ? l2 : l1).add(e.id);
  }

  const words = ['Kế hoạch', 'Ý tưởng mới', 'Việc cần làm', 'Ghi chú: họp lúc 9 giờ', 'Đường đi', 'Ưu tiên cao', 'Mixed 漢字 😀'];
  for (var i = 0; i < 90; i++) {
    final pts = <se.StrokeSample>[];
    var x = 0.0, y = 0.0, h = rng.nextDouble() * 6.28;
    for (var k = 0; k < 30; k++) {
      pts.add(se.StrokeSample(x, y, k * 8333, pressure: 0.3 + 0.6 * rng.nextDouble()));
      h += (rng.nextDouble() - 0.5) * 0.5;
      x += math.cos(h) * 4;
      y += math.sin(h) * 4;
    }
    add(
        se.InkStrokeElement(
            id: 's$i',
            ink: se.InkData.fromSamples(pts),
            brush: se.BrushConfig(width: 2 + rng.nextDouble() * 6),
            color: const [0xFFB3261E, 0xFF1E5AA8, 0xFF188038][i % 3],
            opacity: 0.4 + 0.5 * rng.nextDouble(),
            frame: se.Frame(rng.nextDouble() * 440, rng.nextDouble() * 320)),
        top: i % 6 == 5);
    if (i % 9 == 0) {
      add(se.ShapeElement(
          id: 'r$i',
          kind: se.ShapeKind.values[i % 4],
          width: 70,
          height: 46,
          fill: i % 2 == 0 ? 0x803D5AFE : 0xFFFFE08A,
          stroke: 0xFF202020,
          strokeWidth: 2,
          frame: se.Frame(rng.nextDouble() * 400, rng.nextDouble() * 300, rng.nextDouble() * 0.6)));
    }
    if (i % 13 == 0) {
      add(se.TextElement(
        id: 't$i',
        text: words[i % words.length],
        fontSize: 14 + (i % 3) * 6,
        fontWeight: i % 2 == 0 ? 700 : 400,
        italic: i % 4 == 1,
        align: se.TextAlignment.values[i % 3],
        width: 130,
        height: 60,
        padding: 4,
        background: i % 3 == 0 ? 0x33FFFFFF : null,
        color: 0xDD101010,
        frame: se.Frame(rng.nextDouble() * 360, rng.nextDouble() * 300, (rng.nextDouble() - 0.5) * 0.5),
      ));
    }
    if (i % 17 == 3) {
      add(se.StickyNoteElement(
          id: 'n$i',
          title: i % 2 == 0 ? 'Tiêu đề' : null,
          text: '${words[(i + 2) % words.length]}\nnội dung ghi chú',
          color: const [0xFFFFE08A, 0xFFB5E3FF, 0xFFC8F2C2][i % 3],
          width: 120,
          height: 110,
          frame: se.Frame(rng.nextDouble() * 360, rng.nextDouble() * 250, (rng.nextDouble() - 0.5) * 0.3)));
    }
  }
  return se.Scene(layers: [se.Layer(id: 'L1', elementIds: l1), se.Layer(id: 'L2', opacity: 0.6, elementIds: l2)], elements: els);
}

Future<Uint8List> pixels(WidgetTester t, void Function(ui.Canvas) draw) async => (await t.runAsync(() async {
      final rec = ui.PictureRecorder();
      draw(ui.Canvas(rec));
      final img = await rec.endRecording().toImage(size.width.toInt(), size.height.toInt());
      final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
      img.dispose();
      return bd!.buffer.asUint8List();
    }))!;

Future<Uint8List> vector(WidgetTester t, se.Scene s) => pixels(t, (c) {
      c.drawRect(ui.Offset.zero & size, ui.Paint()..color = const ui.Color(0xFFFFFFFF));
      se.walkScene(s, FlutterRenderSink(c, v));
    });

int maxDiff(Uint8List a, Uint8List b) {
  var m = 0;
  for (var i = 0; i < a.length; i++) {
    m = math.max(m, (a[i] - b[i]).abs());
  }
  return m;
}

void main() {
  setUpAll(loadBundledFonts);

  test('the mixed scene has every kind it claims and validates', () {
    final s = mixedScene();
    final kinds = s.elements.values.map((e) => e.type).toSet();
    expect(kinds, containsAll(['ink', 'shape', 'text', 'sticky']));
    expect(se.validateScene(s).where((d) => d.isError), isEmpty);
  });

  group('layered cache with text and notes', () {
    for (final (lo, hi) in [(0, 0), (20, 40), (60, 60), (0, 80)]) {
      testWidgets('live range [$lo, $hi) composites like vector rendering', (t) async {
        final s = mixedScene();
        final n = paintOrder(s).length;
        final c = LayeredSceneCache(const ProxyConfig(minElements: 0, overscan: 0));
        await t.runAsync(
            () => c.capture(scene: s, view: v, viewport: size, pixelRatio: 1, paths: PathCache(), liveStart: math.min(lo, n), liveEnd: math.min(hi, n)));
        expect(c.canServe(s, v, size, 1), isTrue);
        final d = maxDiff(await vector(t, s), await pixels(t, (cv) => c.paint(cv, size, s, v, paths: PathCache())));
        expect(d, lessThanOrEqualTo(4));
        c.dispose();
      });
    }

    testWidgets('a text edit preview of a mid-z note is served from the same bitmap and matches vectors', (t) async {
      final s = mixedScene();
      final order = paintOrder(s);
      final i = order.indexWhere((e) => e.element is se.StickyNoteElement);
      final note = order[i].element as se.StickyNoteElement;
      final c = LayeredSceneCache(const ProxyConfig(minElements: 0, overscan: 0));
      await t.runAsync(() => c.capture(scene: s, view: v, viewport: size, pixelRatio: 1, paths: PathCache(), liveStart: i, liveEnd: i + 1));
      final preview = se.ReplaceElement(note.copyWith(text: 'Đã sửa: thêm dòng mới\nvà một dòng nữa')).apply(s).scene;
      expect(c.stateFor(preview), isNotNull, reason: 'only the live entry changed');
      expect(c.canServe(preview, v, size, 1, mustBeLive: [i]), isTrue);
      final d = maxDiff(await vector(t, preview), await pixels(t, (cv) => c.paint(cv, size, preview, v, paths: PathCache())));
      expect(d, lessThanOrEqualTo(4));
      c.dispose();
    });
  });

  test('JSON and SKCH round trips of the mixed scene are exact', () {
    final when = DateTime.utc(2026, 12, 16);
    final d = se.SketchDocument(id: 'm', title: 'Bảng hỗn hợp', createdAt: when, updatedAt: when, scene: mixedScene());
    final json = se.encodeDocumentJson(d);
    expect(se.encodeDocumentJson(se.decodeDocumentJson(json)), json);
    expect(se.encodeDocumentJson(se.decodeDocumentBinary(se.encodeDocumentBinary(d))), json);
  });

  test('SVG with the Flutter layouter writes exactly the laid-out lines of every text run', () {
    final s = mixedScene();
    const layouter = FlutterTextLayouter();
    var expected = 0;
    for (final e in s.elements.values) {
      final runs = switch (e) { final se.TextElement t => [se.textRunOf(t)], final se.StickyNoteElement n => se.stickyTextRuns(n), _ => const <se.TextRun>[] };
      for (final r in runs) {
        if (r.text.isNotEmpty) expected += layouter.layout(r.text, r.style, r.innerWidth).lines.length;
      }
    }
    final svg = se.exportSvg(s, layouter: layouter);
    expect(RegExp('<tspan').allMatches(svg.svg).length, expected);
    expect(svg.warnings.where((w) => w.contains('estimated')), isEmpty);
  });

  testWidgets('PNG export of the mixed scene draws text (pixels differ from the scene without text)', (t) async {
    final s = mixedScene();
    final noText = se.Scene(
      layers: [
        for (final l in s.layers)
          se.Layer(id: l.id, opacity: l.opacity, elementIds: [
            for (final id in l.elementIds)
              if (s.elements[id] is! se.TextElement) id
          ])
      ],
      elements: {
        for (final e in s.elements.entries)
          if (e.value is! se.TextElement) e.key: e.value
      },
    );
    final a = await t.runAsync(() => renderScenePng(s, scale: 1, background: const ui.Color(0xFFFFFFFF)));
    final b = await t.runAsync(() => renderScenePng(noText, scale: 1, background: const ui.Color(0xFFFFFFFF)));
    expect(a!.png.length, greaterThan(1000));
    expect(a.png, isNot(equals(b!.png)));
  });

  test('hit testing finds text boxes and notes in z-order', () {
    final s = mixedScene();
    final hit = se.SceneHitTester(s);
    for (final e in s.elements.values.where((e) => e is se.TextElement || e is se.StickyNoteElement)) {
      final b = e.localBounds!;
      final (x, y) = s.documentAffine(e.id).apply(b.centerX, b.centerY);
      final id = hit.hitPoint(x, y, radius: 1);
      expect(id, isNotNull);
      // Whatever is hit is the topmost element there; it is either this one or something painted above it.
      final order = paintOrder(s).map((p) => p.element.id).toList();
      expect(order.indexOf(id!), greaterThanOrEqualTo(order.indexOf(e.id)), reason: '${e.id} at its centre');
    }
  });
}

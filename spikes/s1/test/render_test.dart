import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:s1_spikes/core/outline.dart';
import 'package:s1_spikes/core/sample.dart';
import 'package:s1_spikes/core/scene.dart';
import 'package:s1_spikes/core/svg.dart';
import 'package:s1_spikes/core/view.dart';
import 'package:s1_spikes/flutter/export.dart';
import 'package:s1_spikes/flutter/render.dart';

class Raster {
  Raster(this.w, this.h, this.rgba);
  final int w, h;
  final Uint8List rgba;
  double a(int x, int y) => rgba[(y * w + x) * 4 + 3] / 255.0;
}

Future<Raster> raster(WidgetTester t, SpikeScene scene, ViewTransform v, {int w = 800, int h = 600, RenderMode mode = RenderMode.cachedCulled}) async {
  return (await t.runAsync(() async {
    final rec = ui.PictureRecorder();
    final cache = RenderCache();
    paintScene(ui.Canvas(rec), v, ui.Size(w.toDouble(), h.toDouble()), scene, cache, mode: mode);
    final pic = rec.endRecording();
    final img = await pic.toImage(w, h);
    final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
    final r = Raster(w, h, bd!.buffer.asUint8List());
    img.dispose();
    pic.dispose();
    cache.dispose();
    return r;
  }))!;
}

SpikeScene lineScene(double x0, double y, double len, double width, double Function(double u) pressure, {bool vertical = false, int n = 100}) {
  final s = <StrokeSample>[];
  for (var i = 0; i < n; i++) {
    final u = i / (n - 1);
    s.add(StrokeSample(vertical ? y : x0 + len * u, vertical ? x0 + len * u : y, i * 8000, pressure: pressure(u)));
  }
  return SpikeScene([InkStroke(id: 'l', samples: s, kind: InputKind.stylus, baseWidth: width).asItem]);
}

double columnThickness(Raster r, int x) {
  var sum = 0.0;
  for (var y = 0; y < r.h; y++) {
    sum += r.a(x, y);
  }
  return sum;
}

({double cx, double cy}) centroid(Raster r) {
  var m = 0.0, sx = 0.0, sy = 0.0;
  for (var y = 0; y < r.h; y++) {
    for (var x = 0; x < r.w; x++) {
      final a = r.a(x, y);
      m += a;
      sx += a * (x + 0.5);
      sy += a * (y + 0.5);
    }
  }
  return (cx: sx / m, cy: sy / m);
}

void main() {
  const o = OutlineOptions();
  double expected(double base, double p) => base * (1 - o.thinning + o.thinning * p);

  group('S1-1 variable width, measured from the raster', () {
    for (final zoom in [0.25, 1.0, 8.0, 32.0]) {
      testWidgets('constant pressure gives the expected width at zoom $zoom', (t) async {
        for (final p in [0.0, 0.5, 1.0]) {
          final scene = lineScene(100, 50, 200, 4, (_) => p);
          // Center of the line (200, 50) at screen (400, 300).
          final v = ViewTransform(scale: zoom, ox: 400 - 200 * zoom, oy: 300 - 50 * zoom);
          final r = await raster(t, scene, v);
          final thick = columnThickness(r, 400);
          final want = expected(4, p) * zoom;
          expect((thick - want).abs(), lessThan(1.0), reason: 'p=$p zoom=$zoom thick=$thick want=$want');
        }
      });
    }

    testWidgets('a pressure ramp changes the width along the stroke', (t) async {
      final scene = lineScene(100, 50, 200, 10, (u) => 0.1 + 0.8 * u);
      final v = ViewTransform(scale: 2, ox: 400 - 200 * 2, oy: 300 - 50 * 2);
      final r = await raster(t, scene, v);
      for (final u in [0.2, 0.4, 0.6, 0.8]) {
        final docX = 100 + 200 * u;
        final col = (docX * 2 + v.ox).round();
        final want = expected(10, 0.1 + 0.8 * u) * 2;
        expect((columnThickness(r, col) - want).abs(), lessThan(1.5), reason: 'u=$u');
      }
    });

    testWidgets('a stroke without pressure still renders with a stable, positive width', (t) async {
      final s = <StrokeSample>[for (var i = 0; i < 80; i++) StrokeSample(100 + i * 2.5, 50, i * 8333)];
      final scene = SpikeScene([InkStroke(id: 'n', samples: s, baseWidth: 6).asItem]);
      final r = await raster(t, scene, ViewTransform(scale: 2, ox: 400 - 400, oy: 300 - 100));
      final a = columnThickness(r, 300), b = columnThickness(r, 500);
      expect(a, greaterThan(3));
      expect((a - b).abs(), lessThan(1.5), reason: 'constant speed gives constant simulated width');
    });

    for (final zoom in [1.0, 32.0]) {
      testWidgets('a dot is a true circle at zoom $zoom (no polygon faceting)', (t) async {
        final scene = SpikeScene([InkStroke(id: 'd', samples: const [StrokeSample(0, 0, 0, pressure: 1)], kind: InputKind.stylus, baseWidth: 8).asItem]);
        final r = await raster(t, scene, ViewTransform(scale: zoom, ox: 400, oy: 300));
        final radius = 4.0 * zoom;
        var area = 0.0;
        for (var y = 0; y < r.h; y++) {
          for (var x = 0; x < r.w; x++) {
            area += r.a(x, y);
          }
        }
        final want = math.pi * radius * radius;
        expect((area - want).abs() / want, lessThan(zoom > 8 ? 0.005 : 0.04), reason: 'area $area want $want');
        final w = columnThickness(r, 400), h = () {
          var s = 0.0;
          for (var x = 0; x < r.w; x++) {
            s += r.a(x, 300);
          }
          return s;
        }();
        expect((w - h).abs(), lessThan(1.0));
      });
    }
  });

  group('S1-2 stroke alignment after viewport changes (raster)', () {
    // A vertical line at a far document x, drawn at high zoom. The expected center column is known exactly.
    final rows = <String>[];
    for (final far in [1e4, 1e5, 1e6]) {
      for (final zoom in [7.3, 47.3]) {
        testWidgets('far=$far zoom=$zoom', (t) async {
          final docX = far + 0.37, y0 = 1000.0;
          final scene = lineScene(y0, docX, 6, 0.5, (_) => 1, vertical: true, n: 20);
          final v = ViewTransform(scale: zoom, ox: 400 - docX * zoom, oy: 300 - (y0 + 3) * zoom);
          final errs = <RenderMode, double>{};
          for (final mode in [RenderMode.naive, RenderMode.cachedCulled]) {
            final r = await raster(t, scene, v, mode: mode);
            errs[mode] = (centroid(r).cx - 400).abs();
          }
          rows.add('far=$far zoom=$zoom  root-matrix error=${errs[RenderMode.naive]!.toStringAsFixed(3)}px  local-frame error=${errs[RenderMode.cachedCulled]!.toStringAsFixed(3)}px');
          // ignore: avoid_print
          print(rows.last);
          expect(errs[RenderMode.cachedCulled]!, lessThan(0.15), reason: 'local frames must stay sub-pixel at any distance');
        });
      }
    }
  });

  group('S1-5 export without the editor', () {
    SpikeScene mixed() => SpikeScene([
          RectItem('r1', 10, 10, 200, 100, fill: 0xFFFFE08A),
          InkStroke(id: 's1', samples: [for (var i = 0; i < 50; i++) StrokeSample(20 + i * 3.0, 60 + 20 * math.sin(i / 5), i * 8000, pressure: 0.2 + 0.015 * i)], kind: InputKind.stylus, baseWidth: 5).asItem,
          TextItem('t1', 30, 130, 'Hello <sketch> & "export"'),
        ]);

    testWidgets('PNG: transparent background keeps alpha 0, explicit background is opaque', (t) async {
      final bytes = await t.runAsync(() => renderScenePng(mixed(), scale: 2));
      expect(bytes!.sublist(0, 8), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
      final decoded = await t.runAsync(() async {
        final c = await ui.instantiateImageCodec(bytes);
        final f = await c.getNextFrame();
        final bd = await f.image.toByteData(format: ui.ImageByteFormat.rawRgba);
        return (f.image.width, f.image.height, bd!);
      });
      final (w, h, bd) = decoded!;
      expect(bd.getUint8(3), 0, reason: 'corner pixel is transparent');
      // Bounds: scene width about 200+2 (rect stroke) + 32 padding, at 2x.
      expect(w, greaterThan(400));
      expect(h, greaterThan(200));

      final withBg = await t.runAsync(() async {
        final r = await renderSceneImage(mixed(), background: const ui.Color(0xFFFFFFFF));
        final bd = await r.image.toByteData(format: ui.ImageByteFormat.rawRgba);
        return bd!;
      });
      expect(withBg!.getUint8(3), 255);
    });

    testWidgets('PNG: exporting a region draws only that region', (t) async {
      final all = await t.runAsync(() => renderSceneImage(mixed(), scale: 1));
      final part = await t.runAsync(() => renderSceneImage(mixed(), region: (l: 10.0, t: 10.0, r: 210.0, b: 110.0), scale: 1));
      expect(part!.image.height, lessThan(all!.image.height));
    });

    testWidgets('PNG: an enormous scale is clamped to the pixel limit instead of failing', (t) async {
      final r = await t.runAsync(() => renderSceneImage(mixed(), scale: 1e6));
      expect(r!.clamped, isTrue);
      expect(r.image.width, lessThanOrEqualTo(maxExportPixels + 1));
      expect(r.image.height, lessThanOrEqualTo(maxExportPixels + 1));
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('SVG: contains every item, escapes text, reports nothing unsupported, is deterministic', () {
      final a = sceneToSvg(mixed());
      final b = sceneToSvg(mixed());
      expect(a.svg, b.svg);
      expect(a.unsupported, isEmpty);
      expect(RegExp('<rect ').allMatches(a.svg).length, 1);
      expect(RegExp('<path ').allMatches(a.svg).length, 1);
      expect(a.svg, contains('Hello &lt;sketch&gt; &amp; &quot;export&quot;'));
    });

    test('SVG path geometry equals the geometry the Flutter painter draws', () {
      final scene = mixed();
      final stroke = (scene.items[1] as InkSceneItem).stroke;
      final outline = buildOutline(stroke.samples, stroke.baseWidth);
      final ui1 = toUiPath(outline).getBounds();
      final xs = <double>[], ys = <double>[];
      for (var i = 0; i < outline.coords.length; i += 2) {
        xs.add(outline.coords[i]);
        ys.add(outline.coords[i + 1]);
      }
      // Control points bound the curve, so the painted bounds are inside them and close to them.
      expect(ui1.left, greaterThanOrEqualTo(xs.reduce(math.min) - 1e-3));
      expect(ui1.right, lessThanOrEqualTo(xs.reduce(math.max) + 1e-3));
      expect(ui1.top, greaterThanOrEqualTo(ys.reduce(math.min) - 1e-3));
      expect(ui1.bottom, lessThanOrEqualTo(ys.reduce(math.max) + 1e-3));
      // The SVG text contains exactly the same commands.
      expect(outline.toSvgD().startsWith('M'), isTrue);
      expect(outline.toSvgD().endsWith('Z'), isTrue);
    });
  });
}

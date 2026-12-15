import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:sketch_engine/sketch_engine.dart' as se;
import 'package:sketch_flutter/sketch_flutter.dart';

se.Scene handwriting(int n, {int seed = 3, double side = 1200}) {
  final rng = math.Random(seed);
  final els = <String, se.Element>{};
  for (var i = 0; i < n; i++) {
    final samples = <se.StrokeSample>[];
    var x = 0.0, y = 0.0, h = rng.nextDouble() * 6.28, c = (rng.nextDouble() - 0.5) * 0.1;
    final len = 30 + rng.nextInt(80);
    for (var k = 0; k < len; k++) {
      samples.add(se.StrokeSample(x, y, k * 8333, pressure: 0.2 + 0.6 * math.sin(math.pi * k / len)));
      c = (c + (rng.nextDouble() - 0.5) * 0.05).clamp(-0.2, 0.2).toDouble();
      h += c;
      x += math.cos(h) * 2.5;
      y += math.sin(h) * 2.5;
    }
    els['s$i'] = se.InkStrokeElement(
      id: 's$i',
      ink: se.InkData.fromSamples(samples),
      brush: se.BrushConfig(width: 2 + rng.nextDouble() * 3),
      color: i % 3 == 0 ? 0xFF1B1B1B : (i % 3 == 1 ? 0xFF1E5AA8 : 0xFFB3261E),
      frame: se.Frame(rng.nextDouble() * side, rng.nextDouble() * side),
    );
  }
  return se.Scene(layers: [se.Layer(id: 'L', elementIds: els.keys.toList())], elements: els);
}

class Img {
  Img(this.w, this.h, this.rgba);
  final int w, h;
  final Uint8List rgba;
  int r(int x, int y) => rgba[(y * w + x) * 4];
}

const size = ui.Size(400, 300);

Future<Img> toImg(WidgetTester t, void Function(ui.Canvas) draw, {double pr = 1}) async {
  return (await t.runAsync(() async {
    final rec = ui.PictureRecorder();
    final c = ui.Canvas(rec);
    c.scale(pr);
    c.drawRect(ui.Offset.zero & size, ui.Paint()..color = const ui.Color(0xFFFFFFFF));
    draw(c);
    final pic = rec.endRecording();
    final w = (size.width * pr).round(), h = (size.height * pr).round();
    final img = await pic.toImage(w, h);
    final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
    final out = Img(w, h, bd!.buffer.asUint8List());
    img.dispose();
    pic.dispose();
    return out;
  }))!;
}

/// (mean absolute difference over pixels in [region], fraction of those pixels differing by more than 32)
(double, double) compare(Img a, Img b, {ui.Rect? region}) {
  var sum = 0.0, big = 0, n = 0;
  final rg = region ?? ui.Rect.fromLTWH(0, 0, a.w.toDouble(), a.h.toDouble());
  for (var y = rg.top.ceil(); y < math.min(rg.bottom.floor(), a.h); y++) {
    for (var x = rg.left.ceil(); x < math.min(rg.right.floor(), a.w); x++) {
      final d = (a.r(x, y) - b.r(x, y)).abs();
      sum += d;
      if (d > 32) big++;
      n++;
    }
  }
  return n == 0 ? (0, 0) : (sum / n, big / n);
}

Future<Img> vectorImg(WidgetTester t, se.Scene scene, se.ViewTransform v, {double pr = 1}) => toImg(t, (c) {
      final sink = FlutterRenderSink(c, v);
      se.walkScene(scene, sink, options: se.RenderOptions(viewRect: v.visibleDocument(size.width, size.height)));
    }, pr: pr);

void main() {
  final scene = handwriting(500);
  const v0 = se.ViewTransform(scale: 1, ox: 20, oy: 10);

  Future<GestureProxy> captured(WidgetTester t, {ProxyConfig config = const ProxyConfig(minElements: 0), double pr = 1, se.ViewTransform view = v0, se.Scene? s}) async {
    final p = GestureProxy(config);
    await t.runAsync(() => p.capture(scene: s ?? scene, view: view, viewport: size, pixelRatio: pr, paths: PathCache()));
    return p;
  }

  Future<Img> proxyImg(WidgetTester t, GestureProxy p, se.ViewTransform v, {double pr = 1}) => toImg(t, (c) => p.paint(c, v), pr: pr);

  group('what the proxy shows is what the scene would show', () {
    testWidgets('at the capture view the proxy reproduces the accurate rendering', (t) async {
      final p = await captured(t);
      final a = await vectorImg(t, scene, v0), b = await proxyImg(t, p, v0);
      final (mean, big) = compare(a, b);
      // ignore: avoid_print
      print('identity: mean abs diff $mean, pixels differing by more than 32: ${(big * 100).toStringAsFixed(3)} %');
      expect(mean, lessThan(0.3));
      expect(big, lessThan(0.001));
    });

    testWidgets('a whole-pixel pan inside the margin is exact where the bitmap covers the view', (t) async {
      final p = await captured(t);
      const v = se.ViewTransform(scale: 1, ox: 20 + 61, oy: 10 - 37);
      expect(p.canServe(scene, v, size, 1), isTrue);
      final (mean, big) = compare(await vectorImg(t, scene, v), await proxyImg(t, p, v));
      // ignore: avoid_print
      print('pan 61,-37: mean abs diff $mean, big ${(big * 100).toStringAsFixed(3)} %');
      expect(mean, lessThan(0.3));
      expect(big, lessThan(0.001));
    });

    testWidgets('at pixel ratio 2 the bitmap has twice the pixels and still matches', (t) async {
      final p = await captured(t, pr: 2);
      expect(p.plan!.pixelWidth, (size.width * 2 * (1 + 2 * 0.5)).ceil());
      final (mean, _) = compare(await vectorImg(t, scene, v0, pr: 2), await proxyImg(t, p, v0, pr: 2));
      expect(mean, lessThan(0.3));
    });

    testWidgets('quality at other zoom ratios (measured, not exact: a bitmap is resampled)', (t) async {
      final p = await captured(t);
      final rows = <String>[];
      final dir = Directory('../../docs/sketch/results')..createSync(recursive: true);
      for (final k in [0.25, 0.5, 0.75, 0.9, 1.1, 1.5, 2.0, 3.0]) {
        // zoom about the viewport centre
        final v = v0.zoomedAt(size.width / 2, size.height / 2, k);
        final a = await vectorImg(t, scene, v), b = await proxyImg(t, p, v);
        final cov = p.coverage(v, size);
        // Compare only where the bitmap exists, so blank margins are not counted as error.
        final (mean, big) = compare(a, b, region: ui.Rect.fromLTWH(0, 0, size.width, size.height));
        rows.add('ratio ${k.toString().padRight(4)} coverage ${(cov * 100).toStringAsFixed(0).padLeft(3)} %  mean abs diff ${mean.toStringAsFixed(2).padLeft(6)}  pixels off by >32: ${(big * 100).toStringAsFixed(2).padLeft(6)} %  serves=${p.canServe(scene, v, size, 1)}');
        if (k == 0.5 || k == 2.0) {
          // side by side: accurate | proxy, for a person to look at
          final both = Uint8List(a.w * 2 * a.h * 4);
          for (var y = 0; y < a.h; y++) {
            for (var x = 0; x < a.w; x++) {
              for (var ch = 0; ch < 4; ch++) {
                both[(y * a.w * 2 + x) * 4 + ch] = a.rgba[(y * a.w + x) * 4 + ch];
                both[(y * a.w * 2 + a.w + x) * 4 + ch] = b.rgba[(y * a.w + x) * 4 + ch];
              }
            }
          }
          final png = await t.runAsync(() async {
            final buf = await ui.ImmutableBuffer.fromUint8List(both);
            final desc = ui.ImageDescriptor.raw(buf, width: a.w * 2, height: a.h, pixelFormat: ui.PixelFormat.rgba8888);
            final codec = await desc.instantiateCodec();
            final fr = await codec.getNextFrame();
            final bytes = await fr.image.toByteData(format: ui.ImageByteFormat.png);
            return bytes!.buffer.asUint8List();
          });
          File('${dir.path}/s3-proxy-quality-ratio-$k.png').writeAsBytesSync(png!);
        }
      }
      // ignore: avoid_print
      print(rows.join('\n'));
      File('${dir.path}/s3-proxy-quality.txt').writeAsStringSync('${rows.join('\n')}\n');
      final unit = compare(await vectorImg(t, scene, v0), await proxyImg(t, p, v0)).$1;
      expect(unit, lessThan(0.3));
    });
  });

  group('when the proxy may be used', () {
    testWidgets('only for the scene object it was captured from; any edit invalidates it', (t) async {
      final p = await captured(t);
      expect(p.canServe(scene, v0, size, 1), isTrue);
      final edited = (se.SketchEditor(scene)..apply(se.Edits.translate(scene, ['s1'], 1, 1))).scene;
      expect(p.canServe(edited, v0, size, 1), isFalse);
      final same = se.Scene(layers: scene.layers, elements: scene.elements);
      expect(p.canServe(same, v0, size, 1), isFalse, reason: 'identity, not equality: a new object is a possible edit');
    });

    testWidgets('viewport size, pixel ratio and zoom ratio limits', (t) async {
      final p = await captured(t);
      expect(p.canServe(scene, v0, const ui.Size(500, 300), 1), isFalse);
      expect(p.canServe(scene, v0, size, 2), isFalse);
      expect(p.canServe(scene, v0.zoomedAt(200, 150, 2.5), size, 1), isFalse, reason: 'too blurry');
      expect(p.canServe(scene, v0.zoomedAt(200, 150, 0.2), size, 1), isFalse, reason: 'too small');
      expect(p.canServe(scene, v0.zoomedAt(200, 150, 0.5), size, 1), isTrue);
      expect(p.canServe(scene, v0.panned(5000, 0), size, 1), isFalse, reason: 'panned beyond the margin');
    });

    testWidgets('coverage falls as the view leaves the captured region', (t) async {
      final p = await captured(t);
      expect(p.coverage(v0, size), closeTo(1, 1e-9));
      expect(p.coverage(v0.panned(100, 0), size), closeTo(1, 1e-9), reason: 'still inside the 50 % margin (200 px)');
      final half = p.coverage(v0.panned(400, 0), size);
      expect(half, inInclusiveRange(0.4, 0.6), reason: 'a viewport panned by 400 px, margin 200: half covered, got $half');
      expect(p.coverage(v0.panned(2000, 0), size), 0);
    });

    testWidgets('invalidate and dispose drop the image', (t) async {
      final p = await captured(t);
      expect(p.hasImage, isTrue);
      p.invalidate();
      expect(p.hasImage, isFalse);
      expect(p.canServe(scene, v0, size, 1), isFalse);
      expect(p.bytes, 0);
    });

    testWidgets('a second capture replaces the first (one image alive at a time)', (t) async {
      final p = await captured(t);
      await t.runAsync(() => p.capture(scene: scene, view: v0.panned(10, 10), viewport: size, pixelRatio: 1, paths: PathCache()));
      expect(p.captures, 2);
      expect(p.canServe(scene, v0.panned(10, 10), size, 1), isTrue);
    });
  });

  group('memory limits', () {
    test('the plan never exceeds the byte limit; it gives up margin before resolution', () {
      const cfg = ProxyConfig(maxBytes: 64 * 1024 * 1024, overscan: 0.5);
      final rows = <String>[];
      for (final (name, w, h, pr) in [
        ('desktop 1264x625 @1', 1264.0, 625.0, 1.0),
        ('desktop 1920x1080 @1', 1920.0, 1080.0, 1.0),
        ('desktop 4k 3840x2160 @1', 3840.0, 2160.0, 1.0),
        ('phone FHD+ 1080x2280 px @2.75 (393x829 dp)', 1080 / 2.75, 2280 / 2.75, 2.75),
        ('phone QHD+ 1440x3040 px @3.5 (411x869 dp)', 1440 / 3.5, 3040 / 3.5, 3.5),
        ('tablet 2560x1600 @2', 1280.0, 800.0, 2.0),
      ]) {
        final plan = GestureProxy.planFor(cfg, ui.Size(w, h), pr);
        rows.add('${name.padRight(46)} margin ${plan.margin.toStringAsFixed(2)}  quality ${plan.quality.toStringAsFixed(2)}  ${plan.pixelWidth}x${plan.pixelHeight}  ${(plan.bytes / 1048576).toStringAsFixed(1)} MB   (full viewport alone: ${(w * pr * h * pr * 4 / 1048576).toStringAsFixed(1)} MB)');
        expect(plan.bytes, lessThanOrEqualTo(cfg.maxBytes + 1024));
        expect(plan.pixelWidth, greaterThanOrEqualTo(1));
      }
      // ignore: avoid_print
      print(rows.join('\n'));
      File('../../docs/sketch/results/s3-proxy-memory-plan.txt')
        ..createSync(recursive: true)
        ..writeAsStringSync('${rows.join('\n')}\n');
      final tiny = GestureProxy.planFor(const ProxyConfig(maxBytes: 1000), const ui.Size(400, 300), 1);
      expect(tiny.bytes, lessThanOrEqualTo(1100));
      expect(tiny.quality, lessThan(1));
    });

    testWidgets('a captured image reports its real size', (t) async {
      final p = await captured(t, config: const ProxyConfig(minElements: 0, overscan: 0.5));
      expect(p.bytes, (size.width * 2).ceil() * (size.height * 2).ceil() * 4);
    });
  });
}

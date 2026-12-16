import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sketch_engine/sketch_engine.dart' as se;
import 'package:sketch_flutter/sketch_flutter.dart';

import 'raster_helpers.dart';

se.Scene mixed() {
  final els = <se.Element>[
    const se.ShapeElement(id: 'r', kind: se.ShapeKind.rectangle, width: 100, height: 50, fill: 0xFFFFE08A, frame: se.Frame(10, 10)),
    straight('s', length: 90, width: 5, ramp: (u) => 0.2 + 0.7 * u, frame: const se.Frame(20, 40, 0.2)),
    const se.TextElement(id: 't', text: 'Hello <sketch> & "export"', width: 200, height: 30, frame: se.Frame(10, 100)),
    const se.ImageElement(id: 'i', asset: se.AssetRef('missing-asset', 'image/png', 4, 4), width: 20, height: 20, frame: se.Frame(150, 10)),
    const se.FrameElement(id: 'f', title: 'Frame A', width: 160, height: 120, frame: se.Frame(300, 40)),
  ];
  return sceneOf(els);
}

Future<Uint8List> pixels(ui.Image img) async => (await img.toByteData(format: ui.ImageByteFormat.rawRgba))!.buffer.asUint8List();

void main() {
  group('export without any widget', () {
    testWidgets('PNG: valid signature, decodes, transparent background keeps alpha 0, explicit background is opaque', (t) async {
      final r = await t.runAsync(() => renderScenePng(mixed(), scale: 2));
      expect(r!.png.sublist(0, 8), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
      final px = await t.runAsync(() async {
        final c = await ui.instantiateImageCodec(r.png);
        final f = await c.getNextFrame();
        return (f.image.width, f.image.height, await pixels(f.image));
      });
      expect(px!.$3[3], 0, reason: 'corner pixel is transparent');
      expect(px.$1, r.info.image.width);

      final withBg = await t.runAsync(() async => pixels((await renderSceneImage(mixed(), background: const ui.Color(0xFFFFFFFF))).image));
      expect(withBg![3], 255);
    });

    testWidgets('export equals what the editor painter draws at the same transform (one code path)', (t) async {
      final scene = mixed();
      final exp = await t.runAsync(() => renderSceneImage(scene, scale: 1.5, padding: 10));
      final img = exp!.image;
      final bounds = scene.contentBounds!.inflate(10);
      final view = se.ViewTransform(scale: 1.5, ox: -bounds.left * 1.5, oy: -bounds.top * 1.5);
      final painted = await t.runAsync(() async {
        final rec = ui.PictureRecorder();
        final canvas = ui.Canvas(rec);
        SketchScenePainter(scene: scene, view: () => view, paths: PathCache()).paint(canvas, ui.Size(img.width.toDouble(), img.height.toDouble()));
        final pic = rec.endRecording();
        final out = await pic.toImage(img.width, img.height);
        return pixels(out);
      });
      final a = await t.runAsync(() => pixels(img));
      expect(painted, a, reason: 'identical pixels');
    });

    testWidgets('a region exports only that region; a frame exports as its own image', (t) async {
      final scene = mixed();
      final all = await t.runAsync(() => renderSceneImage(scene));
      final part = await t.runAsync(() => renderSceneImage(scene, region: const se.Rect(10, 10, 110, 60), scale: 1));
      expect(part!.image.width, 100);
      expect(part.image.height, 50);
      expect(all!.image.width, greaterThan(part.image.width));
      final region = scene.frameRegion('f')!;
      expect(region, const se.Rect(300, 40, 460, 160));
      final frameImg = await t.runAsync(() => renderSceneImage(scene, region: region, scale: 2));
      expect(frameImg!.image.width, 320);
      expect(frameImg.image.height, 240);
    });

    testWidgets('huge scale requests are lowered to the limits, not failed', (t) async {
      final r = await t.runAsync(() => renderSceneImage(mixed(), scale: 1e6));
      expect(r!.clamped, isTrue);
      expect(r.image.width, lessThanOrEqualTo(maxExportSide + 1));
      expect(r.image.height, lessThanOrEqualTo(maxExportSide + 1));
      expect(r.image.width * r.image.height * 4, lessThanOrEqualTo(maxExportBytes * 1.02));
    }, timeout: const Timeout(Duration(minutes: 3)));

    testWidgets('missing images are reported, never silently dropped', (t) async {
      final r = await t.runAsync(() => renderSceneImage(mixed()));
      expect(r!.warnings.any((w) => w.code == SketchRenderWarningCode.imageUnavailable && w.assetId.contains('missing-asset')), isTrue);
    });

    testWidgets('export is independent of the interactive viewport (no widget tree is involved)', (t) async {
      // Run twice with different surrounding widget state; the output must not change.
      final a = await t.runAsync(() async => pixels((await renderSceneImage(mixed(), scale: 1)).image));
      await t.pumpWidget(const SizedBox(width: 50, height: 50));
      final b = await t.runAsync(() async => pixels((await renderSceneImage(mixed(), scale: 1)).image));
      expect(b, a);
    });

    test('SVG and Flutter use the same outline geometry', () {
      final scene = mixed();
      final s = scene.element('s')! as se.InkStrokeElement;
      final outline = se.buildOutline(s.ink, s.brush);
      final svg = se.exportSvg(scene).svg;
      final d = RegExp(r'<g id="s"[^>]*><path d="([^"]+)"').firstMatch(svg)!.group(1)!;
      final nums = RegExp(r'-?\d+(\.\d+)?').allMatches(d).map((m) => double.parse(m.group(0)!)).toList();
      expect(nums.length, outline.coords.length);
      for (var i = 0; i < nums.length; i++) {
        expect(nums[i], closeTo(outline.coords[i], 0.0006));
      }
    });
  });

  group('pointer adapter', () {
    test('raw pressure and its range travel together; the engine normalizes once', () {
      final e = PointerMoveEvent(
        pointer: 3,
        kind: PointerDeviceKind.stylus,
        timeStamp: const Duration(microseconds: 123456),
        position: const Offset(10, 20),
        pressure: 333,
        pressureMin: 0,
        pressureMax: 1024,
        tilt: 0.4,
        orientation: 1.2,
        radiusMajor: 0,
        buttons: kPrimaryStylusButton,
      );
      final s = toPointerSample(e);
      expect(s.kind, se.InputKind.stylus);
      expect(s.phase, se.PointerPhase.move);
      expect(s.tMicros, 123456);
      expect(s.pressure, 333 / 1024);
      expect(s.contactRadius, isNull, reason: 'a zero radius means the platform does not report one');
      expect(s.buttons, kPrimaryStylusButton);
      final stored = s.toStrokeSample(5, 6);
      expect(stored.pressure, 333 / 1024);
      expect(stored.tilt, 0.4);
      expect(stored.azimuth, 1.2);
    });

    test('mouse events yield no pressure and no tilt', () {
      final s = toPointerSample(const PointerDownEvent(pointer: 1, kind: PointerDeviceKind.mouse, position: Offset(1, 2), pressure: 1, pressureMin: 1, pressureMax: 1, buttons: kPrimaryButton));
      expect(s.pressure, isNull);
      expect(s.toStrokeSample(0, 0).tilt, isNull);
    });

    test('phases', () {
      expect(pointerPhaseOf(const PointerDownEvent()), se.PointerPhase.down);
      expect(pointerPhaseOf(const PointerUpEvent()), se.PointerPhase.up);
      expect(pointerPhaseOf(const PointerCancelEvent()), se.PointerPhase.cancel);
      expect(pointerPhaseOf(const PointerMoveEvent()), se.PointerPhase.move);
      expect(pointerPhaseOf(const PointerHoverEvent()), se.PointerPhase.move);
    });

    test('a stylus stream through arbiter and recorder produces a stroke whose samples match the events', () {
      final arb = se.PointerArbiter();
      final rec = se.StrokeRecorder((x, y) => (x, y));
      final events = <PointerEvent>[
        const PointerDownEvent(pointer: 1, kind: PointerDeviceKind.stylus, position: Offset(100, 100), pressure: 0.1, pressureMin: 0, pressureMax: 1, timeStamp: Duration(milliseconds: 1)),
        for (var i = 1; i <= 20; i++)
          PointerMoveEvent(pointer: 1, kind: PointerDeviceKind.stylus, position: Offset(100.0 + i * 3, 100.0 + math.sin(i / 3) * 10), pressure: 0.1 + i * 0.04, pressureMin: 0, pressureMax: 1, timeStamp: Duration(milliseconds: 1 + i * 8)),
        const PointerUpEvent(pointer: 1, kind: PointerDeviceKind.stylus, position: Offset(160, 100), pressure: 0.9, pressureMin: 0, pressureMax: 1, timeStamp: Duration(milliseconds: 200)),
      ];
      var begun = false, ended = false;
      for (final e in events) {
        final s = toPointerSample(e);
        for (final a in arb.handle(s)) {
          if (a.type == se.ActionType.drawBegin || a.type == se.ActionType.drawSample) {
            rec.add(s);
            begun = true;
          }
          if (a.type == se.ActionType.drawEnd) ended = true;
        }
      }
      expect(begun && ended, isTrue);
      final el = rec.build(elementId: 's', brush: const se.BrushConfig(), color: 0xFF000000)!;
      expect(el.ink.length, 21);
      expect(el.ink.pressureAt(5), closeTo(0.1 + 5 * 0.04, 1e-6));
      expect(el.inputKind, se.InputKind.stylus);
    });
  });

  group('painter widgets', () {
    testWidgets('scene painter reports what it drew and repaints when the view changes', (t) async {
      final scene = mixed();
      var view = const se.ViewTransform();
      final tick = ValueNotifier<int>(0);
      se.WalkStats? last;
      await t.pumpWidget(Directionality(
        textDirection: TextDirection.ltr,
        child: SizedBox(width: 400, height: 300, child: CustomPaint(painter: SketchScenePainter(scene: scene, view: () => view, paths: PathCache(), repaint: tick, onStats: (s, _) => last = s))),
      ));
      expect(last!.drawn, greaterThan(0));
      final before = last!.drawn;
      view = const se.ViewTransform(ox: -5000);
      tick.value++;
      await t.pump();
      expect(last!.drawn, lessThan(before));
      expect(last!.culled, greaterThan(0));
    });

    testWidgets('live stroke painter draws through the same sink', (t) async {
      final samples = [for (var i = 0; i < 30; i++) se.StrokeSample(10.0 + i * 4, 50 + math.sin(i / 4) * 10, i * 8000, pressure: 0.5)];
      await t.pumpWidget(Directionality(
        textDirection: TextDirection.ltr,
        child: SizedBox(width: 200, height: 100, child: CustomPaint(painter: LiveStrokePainter(samples: () => samples, view: () => const se.ViewTransform(), brush: () => const se.BrushConfig(), color: () => 0xFF000000))),
      ));
      expect(t.takeException(), isNull);
    });

    test('path cache keeps one converted path per element and level of detail', () {
      final cache = PathCache();
      final el = straight('s');
      var built = 0;
      for (var i = 0; i < 5; i++) {
        cache.get(el, 0, () {
          built++;
          return se.buildOutline(el.ink, el.brush);
        });
      }
      cache.get(el, 4, () {
        built++;
        return se.buildOutline(el.ink, el.brush, lodTolerance: 4);
      });
      expect(built, 2);
      expect(cache.hits, 4);
      // An edited element is a new object and is not served stale geometry.
      final edited = el.copyWith(color: 0xFFFF0000);
      cache.get(edited, 0, () {
        built++;
        return se.buildOutline(edited.ink, edited.brush);
      });
      expect(built, 3);
    });

    test('lod policy rounds the tolerance down to a power of two (never above the request) and is off by default', () {
      expect(LodPolicy.off.toleranceFor(0.1), 0);
      const p = LodPolicy(maxDeviationPx: 1.5);
      expect(p.toleranceFor(1), 0, reason: 'only below startBelowScale');
      expect(p.toleranceFor(0.5), 2, reason: '3 document units requested, 2 used');
      expect(p.toleranceFor(0.15), 8);
      expect(p.toleranceFor(0.02), 64);
      for (final s in [0.9, 0.5, 0.3, 0.15, 0.07, 0.02]) {
        expect(p.toleranceFor(s) * s, lessThanOrEqualTo(1.5 + 1e-9), reason: 'screen deviation at scale $s');
      }
    });
  });
}

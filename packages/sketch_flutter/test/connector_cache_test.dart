import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sketch_engine/sketch_engine.dart' as se;
import 'package:sketch_flutter/sketch_flutter.dart';

/// S4-4d regression: connectors and the layered cache. Several translucent connectors attached to one object, placed in
/// z-order below, between and above other translucent content. While that object is dragged or resized from the cache,
/// every frame must match vector rendering; after the change is committed, the cache must not show the connectors where
/// they were. Real pointer events; device pixel ratio 1; zero cache margin.
void main() {
  late SketchEditorController c;

  /// Ten overlapping translucent rectangles and strokes (as in the drag compositing test), plus three hubs connected
  /// to rectangles at the bottom, the middle and the top of the stack.
  se.Scene scene() {
    final els = <se.Element>[];
    for (var i = 0; i < 10; i++) {
      els.add(se.ShapeElement(
          id: 'r$i',
          kind: se.ShapeKind.rectangle,
          width: 140,
          height: 90,
          fill: [0x80B3261E, 0x801E5AA8, 0x80188038, 0xA0F9AB00][i % 4],
          stroke: 0xFF202020,
          strokeWidth: 2,
          frame: se.Frame(60.0 + i * 18, 60.0 + i * 12)));
      els.add(se.InkStrokeElement(
        id: 's$i',
        ink: se.InkData.fromSamples([for (var k = 0; k < 30; k++) se.StrokeSample(k * 8.0, 20 * math.sin(k / 4), k * 8000, pressure: 0.6)]),
        brush: const se.BrushConfig(width: 8),
        color: 0xFF8430CE,
        opacity: 0.45,
        frame: se.Frame(40.0 + i * 20, 100.0 + i * 10),
      ));
    }
    for (var h = 0; h < 3; h++) {
      els.add(se.ShapeElement(id: 'hub$h', kind: se.ShapeKind.ellipse, width: 60, height: 40, fill: 0x90E8710A, stroke: 0xFF202020, frame: se.Frame(480.0, 60.0 + h * 130)));
    }
    final ids = [for (final e in els) e.id];
    var s = se.Scene(
      layers: [se.Layer(id: 'L1', elementIds: [...ids.sublist(0, 14), 'hub0']), se.Layer(id: 'L2', opacity: 0.7, elementIds: [...ids.sublist(14, 20), 'hub1', 'hub2'])],
      elements: {for (final e in els) e.id: e},
    );
    final ed = se.SketchEditor(s);
    var n = 0;
    void connect(String a, String b, {se.ArrowHead head = se.ArrowHead.none, se.LineDash dash = se.LineDash.solid}) {
      final sc = ed.scene;
      final k = se.ConnectorElement(
          id: 'k${n++}', start: se.Connectors.attach(sc, a, 0.5, 0), end: se.Connectors.attach(sc, b, 0, 0.5), endArrow: head, dash: dash, stroke: 0xB0202080, strokeWidth: 5, opacity: 0.8);
      ed.apply(se.Connectors.create(sc, k, layerId: 'L1'));
    }

    // Each of r0 (bottom), r5 (middle) and r9 (top) gets connectors to two hubs.
    for (final r in ['r0', 'r5', 'r9']) {
      connect(r, 'hub0', head: se.ArrowHead.triangle);
      connect(r, 'hub2', dash: se.LineDash.dashed);
    }
    s = ed.scene;
    return s;
  }

  Future<Uint8List> pixels(WidgetTester t, ui.Size size, void Function(ui.Canvas) draw) async => (await t.runAsync(() async {
        final rec = ui.PictureRecorder();
        draw(ui.Canvas(rec));
        final img = await rec.endRecording().toImage(size.width.toInt(), size.height.toInt());
        final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
        img.dispose();
        return bd!.buffer.asUint8List();
      }))!;

  int maxDiff(Uint8List a, Uint8List b) {
    var m = 0;
    for (var i = 0; i < a.length; i++) {
      m = math.max(m, (a[i] - b[i]).abs());
    }
    return m;
  }

  Future<Offset> setUp(WidgetTester t) async {
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetDevicePixelRatio);
    c = SketchEditorController(mode: EditorMode.whiteboard, proxyConfig: const ProxyConfig(minElements: 1, overscan: 0));
    addTearDown(c.dispose);
    await t.binding.setSurfaceSize(const Size(700, 560));
    await t.pumpWidget(MaterialApp(home: Scaffold(body: SketchCanvas(controller: c))));
    await t.pump();
    c.load(SketchEditorController.newDocument().copyWith(scene: scene()));
    c.setView(const se.ViewTransform());
    c.tool = SketchTool.select;
    await t.runAsync(c.captureNow);
    return t.getTopLeft(find.byType(SketchCanvas));
  }

  Future<void> expectLikeVectors(WidgetTester t, String why, {bool mustServe = true}) async {
    final size = c.viewport;
    if (mustServe) expect(c.shouldServeProxy(), isTrue, reason: '$why: served from the cache');
    final viaCache = await pixels(t, size, (cv) => CommittedLayerPainter(c).paint(cv, size));
    final viaVector = await pixels(t, size, (cv) {
      cv.drawRect(Offset.zero & size, Paint()..color = const Color(0xFFFFFFFF));
      se.walkScene(c.committedScene, FlutterRenderSink(cv, c.view), options: se.RenderOptions(transformOf: c.dragTransform, elementOverride: c.elementOverride));
    });
    expect(maxDiff(viaCache, viaVector), lessThanOrEqualTo(4), reason: why);
  }

  test('placement in the fixture: each connector just above the higher of its two objects, nothing else moved', () {
    final s = scene();
    // L1: r0..r6 with their strokes, then hub0. L2: r7..r9 with their strokes, hub1, hub2.
    expect(s.layers[0].elementIds.sublist(14), ['hub0', 'k2', 'k0']);
    expect(s.layers[1].elementIds, ['r7', 's7', 'r8', 's8', 'r9', 'k4', 's9', 'hub1', 'hub2', 'k5', 'k3', 'k1']);
  });

  for (final (target, where) in [('r0', 'below'), ('r5', 'between'), ('r9', 'above')]) {
    testWidgets('dragging the object $where with two attached connectors composites like vectors', (t) async {
      final o = await setUp(t);
      final f = c.scene.element(target)!.frame;
      final p = Offset(f.x + 6, f.y + 4);
      expect(se.SceneHitTester(c.scene).hitPoint(p.dx, p.dy, radius: 6), target);
      t.binding.handlePointerEvent(PointerDownEvent(pointer: 1, kind: PointerDeviceKind.mouse, position: o + p, timeStamp: const Duration(milliseconds: 10)));
      await t.runAsync(c.captureNow);
      for (final (i, d) in [(1, const Offset(30, 20)), (2, const Offset(120, 70)), (3, const Offset(-40, 150))]) {
        t.binding.handlePointerEvent(PointerMoveEvent(pointer: 1, kind: PointerDeviceKind.mouse, position: o + p + d, timeStamp: Duration(milliseconds: 10 + i * 16)));
        await t.pump();
        expect(c.dragging, isTrue);
        await expectLikeVectors(t, '$where, move $i');
      }
      t.binding.handlePointerEvent(PointerUpEvent(pointer: 1, kind: PointerDeviceKind.mouse, position: o + p + const Offset(-40, 150), timeStamp: const Duration(milliseconds: 100)));
      await t.pump();
      // Committed: the connectors moved with it. Whatever the cache does now, it must not show them where they were.
      final k = c.scene.elements.values.whereType<se.ConnectorElement>().firstWhere((k) => (k.start as se.AttachedEnd).elementId == target);
      expect(k.endPoint(k.start).$1, closeTo(f.x + 70 - 40, 1e-9));
      await expectLikeVectors(t, '$where, after the drag, before a new capture', mustServe: false);
      await t.runAsync(c.captureNow);
      await expectLikeVectors(t, '$where, after the new capture');
      expect(c.scene.layers.expand((l) => l.elementIds).toList(), scene().layers.expand((l) => l.elementIds).toList(), reason: 'z-order unchanged');
    });
  }

  testWidgets('resizing a connected object from the cache composites like vectors; undo restores the pixels', (t) async {
    final o = await setUp(t);
    c.select(['r5']);
    await t.pump();
    await t.runAsync(c.captureNow);
    final before = await pixels(t, c.viewport, (cv) => CommittedLayerPainter(c).paint(cv, c.viewport));
    final fr = c.selectionFrame!;
    final (hx, hy) = fr.pointAt(1, 1);
    final at = Offset(hx, hy);
    t.binding.handlePointerEvent(PointerDownEvent(pointer: 1, kind: PointerDeviceKind.mouse, position: o + at, timeStamp: const Duration(milliseconds: 10)));
    await t.runAsync(c.captureNow);
    for (final (i, d) in [(1, const Offset(40, 30)), (2, const Offset(90, 60))]) {
      t.binding.handlePointerEvent(PointerMoveEvent(pointer: 1, kind: PointerDeviceKind.mouse, position: o + at + d, timeStamp: Duration(milliseconds: 10 + i * 16)));
      await t.pump();
      await expectLikeVectors(t, 'resize, move $i');
    }
    t.binding.handlePointerEvent(PointerUpEvent(pointer: 1, kind: PointerDeviceKind.mouse, position: o + at + const Offset(90, 60), timeStamp: const Duration(milliseconds: 80)));
    await t.pump();
    await expectLikeVectors(t, 'after the resize', mustServe: false);
    c.undo();
    await t.pump();
    await expectLikeVectors(t, 'after undo', mustServe: false);
    await t.runAsync(c.captureNow);
    final after = await pixels(t, c.viewport, (cv) => CommittedLayerPainter(c).paint(cv, c.viewport));
    expect(maxDiff(before, after), lessThanOrEqualTo(4));
  });

  testWidgets('dragging a connector end: the scene is untouched until release, frames come from the cache and match vectors, one undo step', (t) async {
    final o = await setUp(t);
    final k = c.scene.element('k2')! as se.ConnectorElement; // r5 -> hub0, in the middle of the stack
    c.select([k.id]);
    await t.pump();
    await t.runAsync(c.captureNow);
    final scene0 = c.scene;
    final depth = c.history.undoDepth;
    final (ex, ey) = k.endPoint(k.end);
    final at = Offset(ex, ey);
    t.binding.handlePointerEvent(PointerDownEvent(pointer: 1, kind: PointerDeviceKind.mouse, position: o + at, timeStamp: const Duration(milliseconds: 10)));
    await t.runAsync(c.captureNow);
    // Over empty canvas, then over hub1 (an attachment target in the other layer).
    final hub1 = c.scene.element('hub1')!.frame;
    for (final (i, to) in [(1, at + const Offset(-60, 120)), (2, Offset(hub1.x + 5, hub1.y + 20))]) {
      t.binding.handlePointerEvent(PointerMoveEvent(pointer: 1, kind: PointerDeviceKind.mouse, position: o + to, timeStamp: Duration(milliseconds: 10 + i * 16)));
      await t.pump();
      expect(c.scene, same(scene0), reason: 'no scene change per pointer move');
      expect(c.elementOverride?.call(k.id), isNotNull);
      await expectLikeVectors(t, 'end drag, move $i');
    }
    final size = c.viewport;
    final drawn = await pixels(t, size, (cv) => CommittedLayerPainter(c).paint(cv, size));
    final unedited = await pixels(t, size, (cv) {
      cv.drawRect(Offset.zero & size, Paint()..color = const Color(0xFFFFFFFF));
      se.walkScene(c.scene, FlutterRenderSink(cv, c.view));
    });
    expect(maxDiff(drawn, unedited), greaterThan(40), reason: 'the preview shows the moved end');
    t.binding.handlePointerEvent(PointerUpEvent(pointer: 1, kind: PointerDeviceKind.mouse, position: o + Offset(hub1.x + 5, hub1.y + 20), timeStamp: const Duration(milliseconds: 80)));
    await t.pump();
    expect(c.history.undoDepth, depth + 1);
    expect((c.scene.element(k.id)! as se.ConnectorElement).end, isA<se.AttachedEnd>().having((e) => e.elementId, 'target', 'hub1'));
    expect(c.elementOverride, isNull);
    await expectLikeVectors(t, 'after the end drag', mustServe: false);
    c.undo();
    expect(c.scene.element(k.id), same(k));

    // A cancelled drag leaves nothing behind.
    final scene1 = c.scene;
    t.binding.handlePointerEvent(PointerDownEvent(pointer: 2, kind: PointerDeviceKind.mouse, position: o + at, timeStamp: const Duration(milliseconds: 200)));
    t.binding.handlePointerEvent(PointerMoveEvent(pointer: 2, kind: PointerDeviceKind.mouse, position: o + at + const Offset(80, 80), timeStamp: const Duration(milliseconds: 216)));
    await t.pump();
    c.cancelGesture();
    t.binding.handlePointerEvent(PointerUpEvent(pointer: 2, kind: PointerDeviceKind.mouse, position: o + at + const Offset(80, 80), timeStamp: const Duration(milliseconds: 232)));
    await t.pump();
    expect(c.scene, same(scene1));
    expect(c.elementOverride, isNull);
    await t.runAsync(c.captureNow);
  });

  testWidgets('deleting a connected object leaves its connectors where they were, from the cache or not', (t) async {
    await setUp(t);
    c.select(['hub0']);
    c.deleteSelection();
    await t.pump();
    final freed = c.scene.elements.values.whereType<se.ConnectorElement>().where((k) => k.end is se.FreeEnd).length;
    expect(freed, 3);
    await expectLikeVectors(t, 'after delete', mustServe: false);
    await t.runAsync(c.captureNow);
    await expectLikeVectors(t, 'after delete and capture');
  });
}

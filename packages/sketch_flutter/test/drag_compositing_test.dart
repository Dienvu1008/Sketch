import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sketch_engine/sketch_engine.dart' as se;
import 'package:sketch_flutter/sketch_flutter.dart';

/// Regression: while an object is dragged with the layered cache, the frame must composite exactly like vector
/// rendering, whether the object sits below, between or above the objects it overlaps. Objects and a layer are
/// translucent, so a wrong order would change the colors. Real pointer events; device pixel ratio 1; zero cache margin.
void main() {
  late SketchEditorController c;

  se.Scene scene() {
    final els = <se.Element>[];
    // Ten overlapping translucent rectangles in a stack, and translucent strokes woven between them.
    for (var i = 0; i < 10; i++) {
      els.add(se.ShapeElement(id: 'r$i', kind: se.ShapeKind.rectangle, width: 140, height: 90, fill: [0x80B3261E, 0x801E5AA8, 0x80188038, 0xA0F9AB00][i % 4], stroke: 0xFF202020, strokeWidth: 2, frame: se.Frame(60.0 + i * 18, 60.0 + i * 12)));
      els.add(se.InkStrokeElement(
        id: 's$i',
        ink: se.InkData.fromSamples([for (var k = 0; k < 30; k++) se.StrokeSample(k * 8.0, 20 * math.sin(k / 4), k * 8000, pressure: 0.6)]),
        brush: const se.BrushConfig(width: 8),
        color: 0xFF8430CE,
        opacity: 0.45,
        frame: se.Frame(40.0 + i * 20, 100.0 + i * 10),
      ));
    }
    final ids = [for (final e in els) e.id];
    return se.Scene(
      layers: [se.Layer(id: 'L1', elementIds: ids.sublist(0, 14)), se.Layer(id: 'L2', opacity: 0.7, elementIds: ids.sublist(14))],
      elements: {for (final e in els) e.id: e},
    );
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

  // r0 is at the bottom, r5 in the middle of the stack (and of layer L1), r9 on top (in the translucent layer L2).
  for (final (target, where) in [('r0', 'below'), ('r5', 'between'), ('r9', 'above')]) {
    testWidgets('dragging the object $where the others composites like vectors, at the press and during the drag', (t) async {
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetDevicePixelRatio);
      c = SketchEditorController(mode: EditorMode.whiteboard, proxyConfig: const ProxyConfig(minElements: 1, overscan: 0));
      addTearDown(c.dispose);
      await t.binding.setSurfaceSize(const Size(700, 520));
      await t.pumpWidget(MaterialApp(home: Scaffold(body: SketchCanvas(controller: c))));
      await t.pump();
      c.load(SketchEditorController.newDocument().copyWith(scene: scene()));
      c.setView(const se.ViewTransform());
      c.tool = SketchTool.select;
      await t.runAsync(c.captureNow);
      final o = t.getTopLeft(find.byType(SketchCanvas));
      // Press on a point of the target that no object above it covers: its top-left corner area.
      final f = c.scene.element(target)!.frame;
      final p = Offset(f.x + 6, f.y + 4);
      expect(se.SceneHitTester(c.scene).hitPoint(p.dx, p.dy, radius: 6), target);
      t.binding.handlePointerEvent(PointerDownEvent(pointer: 1, kind: PointerDeviceKind.mouse, position: o + p, timeStamp: const Duration(milliseconds: 10)));
      await t.runAsync(c.captureNow); // the capture started at the press
      final size = c.viewport;
      for (final (i, d) in [(1, const Offset(30, 20)), (2, const Offset(120, 70)), (3, const Offset(-40, 150))]) {
        t.binding.handlePointerEvent(PointerMoveEvent(pointer: 1, kind: PointerDeviceKind.mouse, position: o + p + d, timeStamp: Duration(milliseconds: 10 + i * 16)));
        await t.pump();
        expect(c.dragging, isTrue);
        expect(c.shouldServeProxy(), isTrue, reason: '$where: served from the cache');
        final viaCache = await pixels(t, size, (cv) => CommittedLayerPainter(c).paint(cv, size));
        final viaVector = await pixels(t, size, (cv) {
          cv.drawRect(Offset.zero & size, Paint()..color = const Color(0xFFFFFFFF));
          se.walkScene(c.scene, FlutterRenderSink(cv, c.view), options: se.RenderOptions(transformOf: c.dragTransform));
        });
        expect(maxDiff(viaCache, viaVector), lessThanOrEqualTo(4), reason: '$where, move $i');
      }
      t.binding.handlePointerEvent(PointerUpEvent(pointer: 1, kind: PointerDeviceKind.mouse, position: o + p + const Offset(-40, 150), timeStamp: const Duration(milliseconds: 100)));
      await t.pump();
      expect(c.scene.element(target)!.frame.x, closeTo(f.x - 40, 1e-9));
      expect(c.scene.layers.expand((l) => l.elementIds).toList(), scene().layers.expand((l) => l.elementIds).toList(), reason: 'z-order unchanged');
      await t.runAsync(c.captureNow);
    });
  }
}

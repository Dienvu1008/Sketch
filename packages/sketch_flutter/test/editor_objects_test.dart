import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sketch_engine/sketch_engine.dart' as se;
import 'package:sketch_flutter/sketch_flutter.dart';

/// S4-1 object editing through the real widget and pointer pipeline: shape creation, tap and box selection, move,
/// handle resize and rotate (at several zoom levels and far from the origin), multi-selection scaling, duplicate,
/// z-order, alignment, undo and redo, and the layered cache during a drag. Synthetic events, Windows test runner only.
void main() {
  late SketchEditorController c;

  Future<void> pumpEditor(WidgetTester t, {SketchEditorController? controller}) async {
    c = controller ?? SketchEditorController(useProxy: false, mode: EditorMode.whiteboard);
    await t.binding.setSurfaceSize(const Size(900, 700));
    await t.pumpWidget(MaterialApp(
      home: Scaffold(body: Column(children: [SketchToolbar(controller: c), Expanded(child: SketchCanvas(controller: c))])),
    ));
    await t.pump();
  }

  tearDown(() => c.dispose());

  Offset origin(WidgetTester t) => t.getTopLeft(find.byType(SketchCanvas));

  int stamp = 0;

  /// A pointer drag along [pts] (canvas coordinates). With [release] false the pointer stays down.
  void drag(WidgetTester t, int id, List<Offset> pts, {PointerDeviceKind kind = PointerDeviceKind.mouse, bool release = true}) {
    final o = origin(t);
    final b = t.binding;
    final pr = kind == PointerDeviceKind.stylus ? 0.5 : 0.0;
    b.handlePointerEvent(PointerDownEvent(
        pointer: id, kind: kind, position: o + pts.first, pressure: pr, pressureMin: 0, pressureMax: 1, timeStamp: Duration(milliseconds: stamp += 10)));
    for (final q in pts.skip(1)) {
      b.handlePointerEvent(PointerMoveEvent(
          pointer: id, kind: kind, position: o + q, pressure: pr, pressureMin: 0, pressureMax: 1, timeStamp: Duration(milliseconds: stamp += 8)));
    }
    if (release) b.handlePointerEvent(PointerUpEvent(pointer: id, kind: kind, position: o + pts.last, timeStamp: Duration(milliseconds: stamp += 8)));
  }

  void release(WidgetTester t, int id, Offset at, {PointerDeviceKind kind = PointerDeviceKind.mouse}) =>
      t.binding.handlePointerEvent(PointerUpEvent(pointer: id, kind: kind, position: origin(t) + at, timeStamp: Duration(milliseconds: stamp += 8)));

  List<Offset> line(Offset a, Offset b, [int n = 8]) => [for (var i = 0; i <= n; i++) Offset.lerp(a, b, i / n)!];

  Offset scr((double, double) doc) {
    final (x, y) = c.view.toScreen(doc.$1, doc.$2);
    return Offset(x, y);
  }

  se.ShapeElement shape(String id) => c.scene.element(id)! as se.ShapeElement;

  se.ShapeElement rect(String id, double x, double y, {double w = 100, double h = 60, double rotation = 0, int? fill}) => se.ShapeElement(
      id: id, kind: se.ShapeKind.rectangle, width: w, height: h, fill: fill, stroke: 0xFF202020, strokeWidth: 2, frame: se.Frame(x, y, rotation));

  void loadShapes(List<se.ShapeElement> shapes) {
    final s = se.Scene(layers: [
      se.Layer(id: 'L', elementIds: [for (final e in shapes) e.id])
    ], elements: {
      for (final e in shapes) e.id: e
    });
    c.load(SketchEditorController.newDocument().copyWith(scene: s));
  }

  /// A view where document point ([x], [y]) is at screen (300, 250) at [scale].
  void viewAt(double x, double y, double scale) => c.setView(se.ViewTransform(scale: scale, ox: 300 - x * scale, oy: 250 - y * scale));

  group('shape creation', () {
    const box = [se.ShapeKind.rectangle, se.ShapeKind.roundedRectangle, se.ShapeKind.ellipse, se.ShapeKind.triangle];
    for (final k in [...box, se.ShapeKind.polygon, se.ShapeKind.line, se.ShapeKind.arrow]) {
      testWidgets('${k.name}: drag creates it in document space; whiteboard mode selects it', (t) async {
        await pumpEditor(t);
        c.setView(const se.ViewTransform(scale: 2, ox: 0, oy: 0));
        c.shape = c.shape.copyWith(kind: k);
        c.tool = SketchTool.shape;
        drag(t, 1, line(const Offset(100, 100), const Offset(400, 260)));
        await t.pump();
        final e = c.scene.elements.values.whereType<se.ShapeElement>().single;
        expect(e.kind, k);
        expect(e.frame.x, closeTo(50, 1e-9));
        expect(e.frame.y, closeTo(50, 1e-9));
        expect(e.strokeWidth, closeTo(c.brush.width / 2, 1e-9), reason: 'stroke width is screen width / zoom');
        final g = se.geometryBox(e)!;
        if (box.contains(k)) {
          expect((e.width, e.height), (150, 80));
        } else if (k == se.ShapeKind.polygon) {
          expect(g.left, greaterThanOrEqualTo(-1e-9));
          expect(g.right, lessThanOrEqualTo(150 + 1e-9));
          expect(g.bottom, lessThanOrEqualTo(80 + 1e-9));
          expect(e.points.length, 2 * c.shape.polygonSides);
        } else {
          expect(e.points, [0, 0, 150, 80]);
        }
        expect(c.selection, {e.id});
        expect(c.tool, SketchTool.select);
        c.undo();
        expect(c.scene.elements, isEmpty);
      });
    }

    testWidgets('Shift makes a square; sketch mode keeps the shape tool and selects nothing; tiny drags create nothing', (t) async {
      await pumpEditor(t, controller: SketchEditorController(useProxy: false));
      c.setView(const se.ViewTransform());
      c.tool = SketchTool.shape;
      await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      drag(t, 1, line(const Offset(100, 100), const Offset(160, 300)));
      await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await t.pump();
      final e = c.scene.elements.values.single as se.ShapeElement;
      expect((e.width, e.height), (200, 200));
      expect(c.tool, SketchTool.shape);
      expect(c.selection, isEmpty);
      drag(t, 2, line(const Offset(500, 500), const Offset(502, 501)));
      await t.pump();
      expect(c.scene.elements.length, 1);
    });

    testWidgets('keyboard shortcuts choose shape kinds', (t) async {
      await pumpEditor(t);
      await t.sendKeyEvent(LogicalKeyboardKey.keyO);
      expect((c.tool, c.shape.kind), (SketchTool.shape, se.ShapeKind.ellipse));
      await t.sendKeyEvent(LogicalKeyboardKey.keyA);
      expect(c.shape.kind, se.ShapeKind.arrow);
      await t.sendKeyEvent(LogicalKeyboardKey.keyR);
      expect(c.shape.kind, se.ShapeKind.rectangle);
    });
  });

  group('selection and move', () {
    testWidgets('tap selects the topmost hit; box selection takes enclosed elements; drag moves; undo and redo', (t) async {
      await pumpEditor(t);
      loadShapes([rect('a', 0, 0, fill: 0xFFFFE08A), rect('b', 50, 30, fill: 0xFF8AB4F8), rect('c', 400, 300, fill: 0xFFA8DAB5)]);
      c.setView(const se.ViewTransform(ox: 100, oy: 100));
      c.tool = SketchTool.select;
      drag(t, 1, [const Offset(170, 150)]); // (70, 50) is inside a and b; b is on top
      await t.pump();
      expect(c.selection, {'b'});
      drag(t, 2, line(const Offset(60, 60), const Offset(300, 250))); // empty start: marquee around a and b
      await t.pump();
      expect(c.selection, {'a', 'b'});

      // Drag the selection: the scene does not change until release; the drag is a temporary transform.
      drag(t, 3, line(const Offset(110, 110), const Offset(140, 120)), release: false);
      await t.pump();
      expect(c.dragging, isTrue);
      expect(shape('a').frame.x, 0);
      expect(c.dragTransform!('a'), isNotNull);
      expect(c.dragTransform!('c'), isNull);
      release(t, 3, const Offset(140, 120));
      await t.pump();
      expect((shape('a').frame.x, shape('a').frame.y), (30, 10));
      expect((shape('b').frame.x, shape('b').frame.y), (80, 40));
      expect(shape('c').frame.x, 400);
      c.undo();
      expect(shape('a').frame.x, 0);
      c.redo();
      expect(shape('a').frame.x, 30);
    });
  });

  testWidgets('a press inside the selection frame drags the selection even over another element; a tap there selects that element', (t) async {
    await pumpEditor(t);
    loadShapes([rect('big', 0, 0, w: 300, h: 200, fill: 0xFFFFE08A), rect('top', 100, 50, w: 60, h: 40, fill: 0xFF8AB4F8)]);
    c.setView(const se.ViewTransform(ox: 50, oy: 50));
    c.tool = SketchTool.select;
    c.select(['big']);
    // (130, 70) is on 'top', which is above 'big' and inside big's frame.
    drag(t, 1, line(const Offset(180, 120), const Offset(220, 150)));
    await t.pump();
    expect(c.selection, {'big'});
    expect((shape('big').frame.x, shape('big').frame.y), (40, 30));
    expect(shape('top').frame.x, 100, reason: 'only the selection moved');
    drag(t, 2, [const Offset(180, 120)]);
    await t.pump();
    expect(c.selection, {'top'}, reason: 'a tap without movement selects what is under the pointer');
  });

  group('handles', () {
    for (final (scale, x0, y0) in [(0.5, 0.0, 0.0), (1.0, 0.0, 0.0), (4.0, 0.0, 0.0), (1.0, 1e6, -1e6), (4.0, 1e6, 1e6)]) {
      testWidgets('resize by corner and edge handles at zoom $scale, origin ($x0, $y0)', (t) async {
        await pumpEditor(t);
        loadShapes([rect('r', x0, y0)]);
        viewAt(x0 + 50, y0 + 30, scale);
        c.select(['r']);
        await t.pump();
        // Bottom-right corner by (+40, +20) screen pixels: the top-left stays, the size grows by 40/scale, 20/scale.
        final br = scr((x0 + 100, y0 + 60));
        drag(t, 1, line(br, br + const Offset(40, 20)));
        await t.pump();
        var e = shape('r');
        expect(e.frame.x, closeTo(x0, 1e-6));
        expect(e.frame.y, closeTo(y0, 1e-6));
        expect(e.width, closeTo(100 + 40 / scale, 1e-6));
        expect(e.height, closeTo(60 + 20 / scale, 1e-6));
        // Left edge by -30 px: x moves, width grows, height unchanged.
        final lm = scr((x0, y0 + e.height / 2));
        drag(t, 2, line(lm, lm - const Offset(30, 0)));
        await t.pump();
        e = shape('r');
        expect(e.frame.x, closeTo(x0 - 30 / scale, 1e-6));
        expect(e.width, closeTo(100 + 70 / scale, 1e-6));
        expect(e.height, closeTo(60 + 20 / scale, 1e-6));
        c.undo();
        c.undo();
        expect((shape('r').width, shape('r').height), (100, 60));
        c.redo();
        expect(shape('r').width, closeTo(100 + 40 / scale, 1e-6));
      });
    }

    testWidgets('a stylus gets a larger handle target than a mouse', (t) async {
      await pumpEditor(t);
      loadShapes([rect('r', 0, 0)]);
      viewAt(50, 30, 1);
      c.select(['r']);
      final br = scr((100, 60)) + const Offset(12, 12); // outside the mouse radius, inside the touch radius
      expect(c.selectionFrame!.hitHandle(c.view, br.dx, br.dy), isNull);
      expect(c.selectionFrame!.hitHandle(c.view, br.dx, br.dy, touch: true)?.hx, 1);
      drag(t, 1, line(br, br + const Offset(20, 0)), kind: PointerDeviceKind.stylus);
      await t.pump();
      expect(shape('r').width, closeTo(120, 1e-9));
    });

    testWidgets('Shift keeps the aspect ratio on a corner; flipping past the opposite edge is refused', (t) async {
      await pumpEditor(t);
      loadShapes([rect('r', 0, 0)]);
      viewAt(50, 30, 1);
      c.select(['r']);
      final br = scr((100, 60));
      await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      drag(t, 1, line(br, br + const Offset(100, 0)));
      await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await t.pump();
      expect((shape('r').width, shape('r').height), (200, 120));
      final br2 = scr((200, 120));
      drag(t, 2, line(br2, br2 - const Offset(300, 0)));
      await t.pump();
      expect(shape('r').width, greaterThan(0), reason: 'the last valid preview is kept');
      expect(shape('r').frame.x, 0);
    });

    for (final scale in [0.5, 1.0, 4.0]) {
      testWidgets('rotate about the centre at zoom $scale; Shift snaps to 15 degrees', (t) async {
        await pumpEditor(t);
        loadShapes([rect('r', 1e6, 1e6)]);
        viewAt(1e6 + 50, 1e6 + 30, scale);
        c.select(['r']);
        final centre = scr((1e6 + 50, 1e6 + 30));
        final (hx, hy) = c.selectionFrame!.rotationHandleScreen(c.view);
        final start = Offset(hx, hy);
        final r = (start - centre).distance;
        List<Offset> arc(double from, double to) => [for (var i = 0; i <= 12; i++) centre + Offset.fromDirection(from + (to - from) * i / 12, r)];
        drag(t, 1, arc(-math.pi / 2, 0)); // a quarter turn clockwise on screen
        await t.pump();
        var e = shape('r');
        expect(e.frame.rotation, closeTo(math.pi / 2, 1e-6));
        final b = c.scene.documentBounds('r')!;
        expect(b.centerX, closeTo(1e6 + 50, 1e-6));
        expect(b.centerY, closeTo(1e6 + 30, 1e-6));

        final (h2x, h2y) = c.selectionFrame!.rotationHandleScreen(c.view);
        final a0 = math.atan2(h2y - centre.dy, h2x - centre.dx);
        await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        drag(t, 2, arc(a0, a0 + 0.3)); // about 17 degrees
        await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await t.pump();
        e = shape('r');
        expect(e.frame.rotation, closeTo(math.pi / 2 + math.pi / 12, 1e-6), reason: '90 + 17 snaps to 105 degrees');
        c.undo();
        expect(shape('r').frame.rotation, closeTo(math.pi / 2, 1e-6));
      });
    }

    testWidgets('a rotated element resizes along its own axes; the opposite edge stays put', (t) async {
      await pumpEditor(t);
      loadShapes([rect('r', 200, 100, rotation: math.pi / 2)]);
      viewAt(170, 150, 2);
      c.select(['r']);
      final f = c.selectionFrame!;
      expect(f.oriented, isTrue);
      final leftMid = c.scene.documentAffine('r').apply(0, 30);
      final rightMid = scr(f.pointAt(1, 0));
      // Local +x is document +y after a 90 degree rotation: drag the right-middle handle 40 px down.
      drag(t, 1, line(rightMid, rightMid + const Offset(0, 40)));
      await t.pump();
      final e = shape('r');
      expect(e.width, closeTo(120, 1e-9));
      expect(e.height, closeTo(60, 1e-9));
      expect(e.frame.rotation, closeTo(math.pi / 2, 1e-12));
      final after = c.scene.documentAffine('r').apply(0, 30);
      expect(after.$1, closeTo(leftMid.$1, 1e-9));
      expect(after.$2, closeTo(leftMid.$2, 1e-9));
    });

    testWidgets('multi-selection scales about the opposite corner; uniformly when something is rotated', (t) async {
      await pumpEditor(t);
      loadShapes([rect('a', 0, 0), rect('b', 200, 100, w: 50, h: 50)]);
      viewAt(125, 75, 1);
      c.select(['a', 'b']);
      final f = c.selectionFrame!;
      expect(f.oriented, isFalse);
      final box = f.box; // union of document bounds, including the 1 unit stroke half-width
      final br = scr((box.right, box.bottom));
      drag(t, 1, line(br, br + Offset(box.width, 0)));
      await t.pump();
      expect(shape('a').width, closeTo(200, 1e-9));
      expect(shape('a').height, closeTo(60, 1e-9), reason: 'non-uniform: only x changes');
      expect(shape('b').frame.x, closeTo(box.left + (200 - box.left) * 2, 1e-9));
      c.undo();

      loadShapes([rect('a', 0, 0), rect('b', 200, 100, w: 50, h: 50, rotation: 0.3)]);
      viewAt(125, 75, 1);
      c.select(['a', 'b']);
      final f2 = c.selectionFrame!;
      final br2 = scr((f2.box.right, f2.box.bottom));
      drag(t, 2, line(br2, br2 + Offset(f2.box.width, 0)));
      await t.pump();
      expect(shape('a').width, closeTo(200, 1e-9));
      expect(shape('a').height, closeTo(120, 1e-9), reason: 'uniform because b is rotated');
      expect(shape('b').frame.rotation, 0.3);
    });
  });

  group('object commands', () {
    testWidgets('Ctrl+D duplicates above the original and selects the copy; undo removes it', (t) async {
      await pumpEditor(t);
      loadShapes([rect('a', 0, 0), rect('b', 300, 0)]);
      c.setView(const se.ViewTransform(scale: 2));
      c.select(['a']);
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.keyD);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await t.pump();
      final ids = c.scene.layers.single.elementIds;
      expect(ids.length, 3);
      expect(ids[0], 'a');
      expect(ids[2], 'b');
      final copy = shape(ids[1]);
      expect(c.selection, {copy.id});
      expect((copy.frame.x, copy.frame.y), (8, 8), reason: '16 screen px at zoom 2');
      expect((copy.width, copy.kind), (100, se.ShapeKind.rectangle));
      c.undo();
      expect(c.scene.layers.single.elementIds, ['a', 'b']);
      expect(c.selection, isEmpty);
    });

    testWidgets('z-order keys keep the relative order of a multi-selection', (t) async {
      await pumpEditor(t);
      loadShapes([rect('a', 0, 0), rect('b', 10, 0), rect('c', 20, 0), rect('d', 30, 0)]);
      List<String> order() => c.scene.layers.single.elementIds;
      c.select(['a', 'b']);
      await t.sendKeyEvent(LogicalKeyboardKey.bracketRight);
      expect(order(), ['c', 'a', 'b', 'd']);
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.bracketRight);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      expect(order(), ['c', 'd', 'a', 'b']);
      await t.sendKeyEvent(LogicalKeyboardKey.bracketLeft);
      expect(order(), ['c', 'a', 'b', 'd']);
      c.zOrder(se.ZOrder.toBack);
      expect(order(), ['a', 'b', 'c', 'd']);
      c.undo();
      expect(order(), ['c', 'a', 'b', 'd'], reason: 'one undo step per command');
    });

    testWidgets('align and distribute through the controller', (t) async {
      await pumpEditor(t);
      loadShapes([rect('a', 0, 0), rect('b', 130, 40, w: 50), rect('c', 400, 90, w: 20)]);
      c.select(['a', 'b', 'c']);
      c.align(se.AlignMode.top);
      for (final id in ['a', 'b', 'c']) {
        expect(c.scene.documentBounds(id)!.top, closeTo(-1, 1e-9));
      }
      c.distribute(horizontal: true);
      final bs = [
        for (final id in ['a', 'b', 'c']) c.scene.documentBounds(id)!
      ];
      expect(bs[1].left - bs[0].right, closeTo(bs[2].left - bs[1].right, 1e-9));
      c.select(['a']);
      c.align(se.AlignMode.left);
      expect(c.takeNotices().single.isError, isTrue, reason: 'align needs two elements: a notice, not an exception');
      c.undo();
      c.undo();
      expect(shape('b').frame.y, 40);
    });
  });

  group('layered cache while editing a mid-z selection', () {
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

    testWidgets('dragging and resizing element 16 of 30 keep the bitmap; the frames match vector rendering', (t) async {
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetDevicePixelRatio);
      await pumpEditor(t, controller: SketchEditorController(mode: EditorMode.whiteboard, proxyConfig: const ProxyConfig(minElements: 1, overscan: 0)));
      final colors = [0x80B3261E, 0x801E5AA8, 0xFF188038, 0xC0F9AB00];
      loadShapes([for (var i = 0; i < 30; i++) rect('r$i', i * 20.0, i * 12.0, w: 60, h: 40, fill: colors[i % 4], rotation: i % 3 == 0 ? 0.2 : 0)]);
      c.setView(const se.ViewTransform(ox: 40, oy: 40));
      c.tool = SketchTool.select;
      c.select(['r16']);
      await t.runAsync(c.captureNow);
      final st = c.cache.stateFor(c.scene)!;
      expect(st.liveStart <= 16 && 16 < st.liveEnd, isTrue);
      expect(st.liveEnd, lessThan(30), reason: 'content above the selection is in the above bitmap');
      final captures = c.cache.captures;

      // r16 is not rotated; its top-left corner area is not covered by r17.
      final p = scr((16 * 20.0 + 5, 16 * 12.0 + 5));
      drag(t, 1, line(p, p + const Offset(40, 25)), release: false);
      await t.pump();
      expect(c.dragging, isTrue);
      expect(c.shouldServeProxy(), isTrue);
      final size = c.viewport;
      final viaCache = await pixels(t, size, (cv) => CommittedLayerPainter(c).paint(cv, size));
      final viaVector = await pixels(t, size, (cv) {
        cv.drawRect(Offset.zero & size, Paint()..color = const Color(0xFFFFFFFF));
        se.walkScene(c.scene, FlutterRenderSink(cv, c.view), options: se.RenderOptions(transformOf: c.dragTransform));
      });
      expect(maxDiff(viaCache, viaVector), lessThanOrEqualTo(4));
      release(t, 1, p + const Offset(40, 25));
      await t.pump();
      expect(shape('r16').frame.x, closeTo(360, 1e-9));
      expect(c.shouldServeProxy(), isTrue, reason: 'the moved element is inside the live range');

      // Resize through a handle: the preview scene is served from the same bitmap.
      final br = scr(c.selectionFrame!.pointAt(1, 1));
      drag(t, 2, line(br, br + const Offset(30, 30)), release: false);
      await t.pump();
      expect(c.shouldServeProxy(), isTrue);
      final s2 = c.committedScene;
      expect(identical(s2, c.scene), isFalse, reason: 'a preview scene during resize');
      final viaCache2 = await pixels(t, size, (cv) => CommittedLayerPainter(c).paint(cv, size));
      final viaVector2 = await pixels(t, size, (cv) {
        cv.drawRect(Offset.zero & size, Paint()..color = const Color(0xFFFFFFFF));
        se.walkScene(s2, FlutterRenderSink(cv, c.view));
      });
      expect(maxDiff(viaCache2, viaVector2), lessThanOrEqualTo(4));
      release(t, 2, br + const Offset(30, 30));
      await t.pump();
      expect(shape('r16').width, closeTo(90, 1e-9));
      expect(c.cache.captures, captures, reason: 'no capture during or after the edits until the timer runs');
      await t.runAsync(c.captureNow);
    });
  });
}

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sketch_engine/sketch_engine.dart' as se;
import 'package:sketch_flutter/sketch_flutter.dart';

/// Widget-level tests of the editor through Flutter's pointer pipeline. Synthetic events only: these prove the wiring
/// and the editing rules, not behavior with real stylus hardware.
void main() {
  late SketchEditorController c;

  Future<void> pumpEditor(WidgetTester t, {SketchEditorController? controller}) async {
    c = controller ?? SketchEditorController(useProxy: false);
    await t.binding.setSurfaceSize(const Size(900, 700));
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(children: [SketchToolbar(controller: c), Expanded(child: SketchCanvas(controller: c))]),
      ),
    ));
    await t.pump();
  }

  Offset canvasOrigin(WidgetTester t) => t.getTopLeft(find.byType(SketchCanvas));

  int stamp = 0;
  void pen(WidgetTester t, int id, List<Offset> pts, {double p = 0.5, PointerDeviceKind kind = PointerDeviceKind.stylus, bool cancel = false}) {
    final o = canvasOrigin(t);
    final b = t.binding;
    b.handlePointerEvent(PointerDownEvent(
        pointer: id, kind: kind, position: o + pts.first, pressure: p, pressureMin: 0, pressureMax: 1, timeStamp: Duration(milliseconds: stamp += 10)));
    for (final q in pts.skip(1)) {
      b.handlePointerEvent(PointerMoveEvent(
          pointer: id, kind: kind, position: o + q, pressure: p, pressureMin: 0, pressureMax: 1, timeStamp: Duration(milliseconds: stamp += 8)));
    }
    if (cancel) {
      b.handlePointerEvent(PointerCancelEvent(pointer: id, kind: kind, position: o + pts.last, timeStamp: Duration(milliseconds: stamp += 8)));
    } else {
      b.handlePointerEvent(PointerUpEvent(pointer: id, kind: kind, position: o + pts.last, timeStamp: Duration(milliseconds: stamp += 8)));
    }
  }

  List<Offset> line(Offset a, Offset b, [int n = 12]) => [for (var i = 0; i <= n; i++) Offset.lerp(a, b, i / n)!];

  List<se.InkStrokeElement> strokes() => c.scene.elements.values.whereType<se.InkStrokeElement>().toList();

  tearDown(() => c.dispose());

  group('drawing', () {
    testWidgets('a pen stroke is committed with the brush settings; its width is screen width divided by zoom', (t) async {
      await pumpEditor(t);
      c.brush = c.brush.copyWith(color: 0xFF1E5AA8, width: 6, opacity: 0.8);
      c.setView(const se.ViewTransform(scale: 2, ox: 0, oy: 0));
      pen(t, 1, line(const Offset(100, 100), const Offset(300, 160)), p: 0.7);
      await t.pump();
      final s = strokes().single;
      expect(s.color, 0xFF1E5AA8);
      expect(s.opacity, 0.8);
      expect(s.brush.width, 3, reason: '6 screen px at zoom 2');
      expect(s.ink.pressureAt(3), closeTo(0.7, 1e-6));
      expect(s.frame.x, closeTo(50, 1e-9), reason: 'stored in document space (screen 100 / zoom 2)');
      expect(s.inputKind, se.InputKind.stylus);
      expect(c.isDirty, isTrue);
    });

    testWidgets('a mouse drag draws; a finger pans and never draws; a palm during a pen stroke is ignored', (t) async {
      await pumpEditor(t);
      pen(t, 1, line(const Offset(50, 50), const Offset(200, 80)), kind: PointerDeviceKind.mouse);
      await t.pump();
      expect(strokes().length, 1);
      final before = c.view;
      pen(t, 2, line(const Offset(300, 300), const Offset(360, 330)), kind: PointerDeviceKind.touch);
      await t.pump();
      expect(strokes().length, 1);
      expect(c.view.ox, closeTo(before.ox + 60, 1e-9));

      final o = canvasOrigin(t);
      final b = t.binding;
      b.handlePointerEvent(PointerDownEvent(
          pointer: 5,
          kind: PointerDeviceKind.stylus,
          position: o + const Offset(400, 100),
          pressure: 0.5,
          pressureMin: 0,
          pressureMax: 1,
          timeStamp: const Duration(seconds: 5)));
      b.handlePointerEvent(PointerDownEvent(
          pointer: 6, kind: PointerDeviceKind.touch, position: o + const Offset(500, 400), timeStamp: const Duration(seconds: 5, milliseconds: 4)));
      b.handlePointerEvent(PointerMoveEvent(
          pointer: 6, kind: PointerDeviceKind.touch, position: o + const Offset(540, 420), timeStamp: const Duration(seconds: 5, milliseconds: 8)));
      b.handlePointerEvent(PointerMoveEvent(
          pointer: 5,
          kind: PointerDeviceKind.stylus,
          position: o + const Offset(450, 120),
          pressure: 0.5,
          pressureMin: 0,
          pressureMax: 1,
          timeStamp: const Duration(seconds: 5, milliseconds: 12)));
      b.handlePointerEvent(PointerUpEvent(
          pointer: 6, kind: PointerDeviceKind.touch, position: o + const Offset(540, 420), timeStamp: const Duration(seconds: 5, milliseconds: 16)));
      b.handlePointerEvent(PointerUpEvent(
          pointer: 5, kind: PointerDeviceKind.stylus, position: o + const Offset(460, 125), timeStamp: const Duration(seconds: 5, milliseconds: 20)));
      await t.pump();
      expect(strokes().length, 2);
      expect(c.view.ox, closeTo(before.ox + 60, 1e-9), reason: 'the palm did not pan');
    });

    testWidgets('a system cancel discards the stroke in progress', (t) async {
      await pumpEditor(t);
      pen(t, 1, line(const Offset(50, 50), const Offset(200, 80)), cancel: true);
      await t.pump();
      expect(strokes(), isEmpty);
      expect(c.canUndo, isFalse);
    });

    testWidgets('drawing on a locked or hidden layer is refused with a notice, nothing is added', (t) async {
      await pumpEditor(t);
      c.setLayerLocked(c.activeLayerId, true);
      c.takeNotices();
      pen(t, 1, line(const Offset(50, 50), const Offset(200, 80)));
      await t.pump();
      expect(strokes(), isEmpty);
      final n = c.takeNotices();
      expect(n.single.isError, isTrue);
      expect(n.single.message, contains('locked'));
      c.setLayerLocked(c.activeLayerId, false);
      c.setLayerVisible(c.activeLayerId, false);
      pen(t, 2, line(const Offset(50, 50), const Offset(200, 80)));
      await t.pump();
      expect(strokes(), isEmpty);
      expect(c.takeNotices().single.message, contains('hidden'));
    });

    testWidgets('new strokes go to the active layer', (t) async {
      await pumpEditor(t);
      c.addLayer();
      final l2 = c.activeLayerId;
      pen(t, 1, line(const Offset(50, 50), const Offset(200, 80)));
      await t.pump();
      expect(c.scene.layerById(l2)!.elementIds.length, 1);
      expect(c.scene.layers.first.elementIds, isEmpty);
    });
  });

  group('erasing, selection, history', () {
    testWidgets('stroke eraser removes every stroke it crosses in one undo step; cancel restores them', (t) async {
      await pumpEditor(t);
      pen(t, 1, line(const Offset(100, 100), const Offset(400, 100)));
      pen(t, 2, line(const Offset(100, 200), const Offset(400, 200)));
      pen(t, 3, line(const Offset(100, 400), const Offset(400, 400)));
      await t.pump();
      expect(strokes().length, 3);
      c.tool = SketchTool.eraser;
      pen(t, 4, line(const Offset(250, 50), const Offset(250, 250), 20), kind: PointerDeviceKind.mouse);
      await t.pump();
      expect(strokes().length, 1);
      c.undo();
      expect(strokes().length, 3, reason: 'one undo restores both');
      pen(t, 5, line(const Offset(250, 50), const Offset(250, 250), 20), kind: PointerDeviceKind.mouse, cancel: true);
      await t.pump();
      expect(strokes().length, 3, reason: 'a cancelled erase is rolled back');
    });

    testWidgets('the pen eraser end erases even while the pen tool is chosen', (t) async {
      await pumpEditor(t);
      pen(t, 1, line(const Offset(100, 100), const Offset(400, 100)));
      await t.pump();
      pen(t, 2, line(const Offset(250, 50), const Offset(250, 150)), kind: PointerDeviceKind.invertedStylus);
      await t.pump();
      expect(strokes(), isEmpty);
      expect(c.tool, SketchTool.pen);
    });

    testWidgets('select by tap, move by drag as one undo step without touching samples, delete', (t) async {
      await pumpEditor(t);
      pen(t, 1, line(const Offset(100, 100), const Offset(300, 100)));
      await t.pump();
      final s0 = strokes().single;
      c.tool = SketchTool.select;
      pen(t, 2, line(const Offset(200, 101), const Offset(260, 141), 6), kind: PointerDeviceKind.mouse);
      await t.pump();
      expect(c.selection, {s0.id});
      final moved = strokes().single;
      expect(moved.frame.x - s0.frame.x, closeTo(60, 1e-9));
      expect(moved.frame.y - s0.frame.y, closeTo(40, 1e-9));
      expect(identical(moved.ink, s0.ink), isTrue, reason: 'moving changes the frame only');
      c.undo();
      expect(strokes().single.frame, s0.frame);
      c.redo();
      c.deleteSelection();
      expect(strokes(), isEmpty);
      c.undo();
      expect(strokes().length, 1);
    });

    testWidgets('marquee selects strokes whose bounds meet the rectangle; tapping empty space clears', (t) async {
      await pumpEditor(t);
      pen(t, 1, line(const Offset(100, 100), const Offset(150, 110)));
      pen(t, 2, line(const Offset(400, 400), const Offset(450, 410)));
      await t.pump();
      c.tool = SketchTool.select;
      pen(t, 3, line(const Offset(60, 60), const Offset(200, 200), 6), kind: PointerDeviceKind.mouse);
      await t.pump();
      expect(c.selection.length, 1);
      pen(t, 4, [const Offset(700, 50), const Offset(701, 50)], kind: PointerDeviceKind.mouse);
      await t.pump();
      expect(c.selection, isEmpty);
    });

    testWidgets('locked layers cannot be selected or erased', (t) async {
      await pumpEditor(t);
      pen(t, 1, line(const Offset(100, 100), const Offset(300, 100)));
      await t.pump();
      c.setLayerLocked(c.activeLayerId, true);
      c.tool = SketchTool.select;
      pen(t, 2, [const Offset(200, 100), const Offset(201, 100)], kind: PointerDeviceKind.mouse);
      await t.pump();
      expect(c.selection, isEmpty);
      c.tool = SketchTool.eraser;
      pen(t, 3, line(const Offset(200, 50), const Offset(200, 150)), kind: PointerDeviceKind.mouse);
      await t.pump();
      expect(strokes().length, 1);
    });

    testWidgets('keyboard: Ctrl+Z, Ctrl+Y, Delete, tool keys; toolbar buttons do the same', (t) async {
      await pumpEditor(t);
      pen(t, 1, line(const Offset(100, 100), const Offset(300, 100)));
      await t.pump();
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.keyZ);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await t.pump();
      expect(strokes(), isEmpty);
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.keyY);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await t.pump();
      expect(strokes().length, 1);
      await t.sendKeyEvent(LogicalKeyboardKey.keyV);
      expect(c.tool, SketchTool.select);
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.keyA);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      expect(c.selection.length, 1);
      await t.sendKeyEvent(LogicalKeyboardKey.delete);
      await t.pump();
      expect(strokes(), isEmpty);
      // The tool bar scrolls horizontally; bring the button into view first.
      await t.ensureVisible(find.byKey(const ValueKey('undo')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('undo')));
      await t.pump();
      expect(strokes().length, 1);
      await t.ensureVisible(find.byKey(const ValueKey('tool-pen')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('tool-pen')));
      expect(c.tool, SketchTool.pen);
    });
  });

  group('navigation', () {
    testWidgets('mouse wheel zooms around the pointer; fit shows all content; pan tool pans', (t) async {
      await pumpEditor(t);
      pen(t, 1, line(const Offset(100, 100), const Offset(300, 200)));
      await t.pump();
      final o = canvasOrigin(t);
      final docUnderPointer = c.view.toDocument(250, 150);
      t.binding.handlePointerEvent(PointerScrollEvent(position: o + const Offset(250, 150), scrollDelta: const Offset(0, -100), kind: PointerDeviceKind.mouse));
      await t.pump();
      expect(c.view.scale, closeTo(1.1, 1e-9));
      final after = c.view.toDocument(250, 150);
      expect(after.$1, closeTo(docUnderPointer.$1, 1e-9));
      expect(after.$2, closeTo(docUnderPointer.$2, 1e-9));

      c.setView(const se.ViewTransform(scale: 0.05, ox: 5000, oy: 5000));
      c.fitToContent();
      final b = c.scene.contentBounds!;
      final (l, tp) = c.view.toScreen(b.left, b.top);
      final (r, bt) = c.view.toScreen(b.right, b.bottom);
      expect(l, greaterThanOrEqualTo(0));
      expect(tp, greaterThanOrEqualTo(0));
      expect(r, lessThanOrEqualTo(c.viewport.width));
      expect(bt, lessThanOrEqualTo(c.viewport.height));

      c.tool = SketchTool.pan;
      final v0 = c.view;
      pen(t, 2, line(const Offset(400, 400), const Offset(450, 380)), kind: PointerDeviceKind.mouse);
      await t.pump();
      expect(c.view.ox, closeTo(v0.ox + 50, 1e-9));
      expect(c.view.oy, closeTo(v0.oy - 20, 1e-9));
      expect(strokes().length, 1);
    });

    testWidgets('two fingers pinch-zoom', (t) async {
      await pumpEditor(t);
      final o = canvasOrigin(t);
      final b = t.binding;
      b.handlePointerEvent(PointerDownEvent(pointer: 1, kind: PointerDeviceKind.touch, position: o + const Offset(300, 300)));
      b.handlePointerEvent(PointerDownEvent(pointer: 2, kind: PointerDeviceKind.touch, position: o + const Offset(400, 300)));
      b.handlePointerEvent(PointerMoveEvent(pointer: 2, kind: PointerDeviceKind.touch, position: o + const Offset(500, 300)));
      b.handlePointerEvent(PointerUpEvent(pointer: 2, kind: PointerDeviceKind.touch, position: o + const Offset(500, 300)));
      b.handlePointerEvent(PointerUpEvent(pointer: 1, kind: PointerDeviceKind.touch, position: o + const Offset(300, 300)));
      await t.pump();
      expect(c.view.scale, closeTo(2, 1e-9));
    });
  });

  group('document lifecycle', () {
    testWidgets('dirty after edits, clean after markSaved; save and reopen through SKCH gives the same scene', (t) async {
      await pumpEditor(t);
      expect(c.isDirty, isFalse);
      pen(t, 1, line(const Offset(100, 100), const Offset(300, 160)), p: 0.33);
      pen(t, 2, line(const Offset(100, 300), const Offset(300, 260)), p: 0.81);
      await t.pump();
      expect(c.isDirty, isTrue);
      final snap = c.snapshot();
      final bytes = se.encodeDocumentBinary(snap);
      c.markSaved(snap);
      expect(c.isDirty, isFalse);

      final reopened = se.decodeDocumentBinary(bytes);
      final c2 = SketchEditorController(document: reopened, useProxy: false);
      expect(se.encodeDocumentJson(c2.snapshot().copyWith(updatedAt: snap.updatedAt)), se.encodeDocumentJson(snap));
      for (final s in strokes()) {
        expect((c2.scene.element(s.id)! as se.InkStrokeElement).ink.contentEquals(s.ink), isTrue);
      }
      expect(c2.isDirty, isFalse);
      expect(c2.canUndo, isFalse, reason: 'history starts empty after opening');
      c2.dispose();

      c.rename('Renamed');
      expect(c.isDirty, isTrue, reason: 'a title change is unsaved too');
    });

    testWidgets('undoing back to the saved state still counts as unsaved (conservative, by identity)', (t) async {
      await pumpEditor(t);
      pen(t, 1, line(const Offset(100, 100), const Offset(300, 160)));
      await t.pump();
      c.markSaved(c.snapshot());
      pen(t, 2, line(const Offset(100, 300), const Offset(300, 260)));
      await t.pump();
      c.undo();
      expect(c.isDirty, isTrue);
    });

    testWidgets('load replaces document, history and selection', (t) async {
      await pumpEditor(t);
      pen(t, 1, line(const Offset(100, 100), const Offset(300, 160)));
      await t.pump();
      c.load(SketchEditorController.newDocument(title: 'Fresh'));
      await t.pump();
      expect(c.scene.elements, isEmpty);
      expect(c.canUndo, isFalse);
      expect(c.documentInfo.title, 'Fresh');
      expect(c.isDirty, isFalse);
    });
  });

  group('layered cache inside the editor', () {
    testWidgets('serves once captured; additions at the live range keep it; edits outside invalidate it; the scene stays the truth', (t) async {
      await pumpEditor(t, controller: SketchEditorController(proxyConfig: const ProxyConfig(minElements: 1, overscan: 0)));
      pen(t, 1, line(const Offset(100, 100), const Offset(300, 160)));
      await t.pump();
      expect(c.shouldServeProxy(), isFalse, reason: 'nothing captured yet');
      await t.runAsync(c.captureNow);
      expect(c.cache.hasImage, isTrue);
      expect(c.shouldServeProxy(), isTrue);
      c.resetRenderStats();
      c.panBy(1, 0);
      await t.pump();
      expect(c.proxyFrames, 1);
      expect(c.vectorFrames, 0);

      // A new stroke goes to the end of the active layer, which is the live range: the bitmap stays valid and the new
      // stroke is drawn as a vector on top of it.
      pen(t, 2, line(const Offset(100, 300), const Offset(300, 260)));
      await t.pump();
      expect(c.shouldServeProxy(), isTrue);
      expect(c.cache.stateFor(c.scene)!.liveCount, 1);

      // Removing the first stroke changes content inside the below bitmap: refused at once.
      c.select([strokes().first.id]);
      c.deleteSelection();
      expect(c.shouldServeProxy(), isFalse);
      c.resetRenderStats();
      await t.pump();
      expect(c.vectorFrames, 1);
      expect(strokes().length, 1);
      expect(se.decodeDocumentBinary(c.encode()).scene.elements.length, 1);
      await t.runAsync(c.captureNow);
    });

    testWidgets('no bitmap is ever captured for small scenes (below minElements)', (t) async {
      await pumpEditor(t, controller: SketchEditorController());
      for (var i = 0; i < 5; i++) {
        pen(t, i + 1, line(Offset(100, 100.0 + i * 20), Offset(300, 100.0 + i * 20)));
      }
      await t.pump(const Duration(milliseconds: 400));
      expect(c.cache.captures, 0);
      expect(c.cache.hasImage, isFalse);
    });
  });
}

import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sketch_engine/sketch_engine.dart' as se;
import 'package:sketch_flutter/sketch_flutter.dart';

/// S4-4a: a selected straight line or arrow has two endpoint handles. Each moves on its own (one undo step per drag),
/// the body still moves the whole line, there is no rotation handle, and a multi-selection keeps the box handles.
/// Synthetic events through the real widget and pointer pipeline, Windows test runner only.
void main() {
  late SketchEditorController c;

  Future<void> pumpEditor(WidgetTester t) async {
    c = SketchEditorController(useProxy: false, mode: EditorMode.whiteboard);
    await t.binding.setSurfaceSize(const Size(900, 700));
    await t.pumpWidget(MaterialApp(home: Scaffold(body: Column(children: [SketchToolbar(controller: c), Expanded(child: SketchCanvas(controller: c))]))));
    await t.pump();
  }

  tearDown(() => c.dispose());

  Offset origin(WidgetTester t) => t.getTopLeft(find.byType(SketchCanvas));
  int stamp = 0;

  void drag(WidgetTester t, int id, List<Offset> pts, {PointerDeviceKind kind = PointerDeviceKind.mouse}) {
    final o = origin(t);
    final b = t.binding;
    b.handlePointerEvent(PointerDownEvent(pointer: id, kind: kind, position: o + pts.first, timeStamp: Duration(milliseconds: stamp += 10)));
    for (final q in pts.skip(1)) {
      b.handlePointerEvent(PointerMoveEvent(pointer: id, kind: kind, position: o + q, timeStamp: Duration(milliseconds: stamp += 8)));
    }
    b.handlePointerEvent(PointerUpEvent(pointer: id, kind: kind, position: o + pts.last, timeStamp: Duration(milliseconds: stamp += 8)));
  }

  List<Offset> path(Offset a, Offset b, [int n = 8]) => [for (var i = 0; i <= n; i++) Offset.lerp(a, b, i / n)!];

  Offset scr((double, double) doc) {
    final (x, y) = c.view.toScreen(doc.$1, doc.$2);
    return Offset(x, y);
  }

  void load(List<se.ShapeElement> shapes) {
    final s = se.Scene(layers: [
      se.Layer(id: 'L', elementIds: [for (final e in shapes) e.id])
    ], elements: {
      for (final e in shapes) e.id: e
    });
    c.load(SketchEditorController.newDocument().copyWith(scene: s));
  }

  se.ShapeElement seg(String id, double x, double y, double dx, double dy, {double rot = 0, se.ShapeKind kind = se.ShapeKind.line}) =>
      se.ShapeElement(id: id, kind: kind, points: [0, 0, dx, dy], stroke: 0xFF202020, strokeWidth: 2, frame: se.Frame(x, y, rot));

  void viewAt(double x, double y, double scale) => c.setView(se.ViewTransform(scale: scale, ox: 300 - x * scale, oy: 250 - y * scale));

  ((double, double), (double, double)) ends() => se.Transforms.endpoints(c.scene, 'l');

  void near((double, double) a, (double, double) b, double tol) {
    expect(a.$1, closeTo(b.$1, tol));
    expect(a.$2, closeTo(b.$2, tol));
  }

  for (final o in [0.0, 1e6 + 0.37]) {
    for (final z in [0.5, 1.0, 4.0]) {
      testWidgets('origin $o, zoom $z: each endpoint moves alone, one undo step each', (t) async {
        await pumpEditor(t);
        final orig = seg('l', o, o, 100, 40, rot: 0.3);
        load([orig]);
        viewAt(o, o, z);
        c.select(['l']);
        await t.pump();
        final (a0, b0) = ends();
        expect(c.selectionFrame!.isLine, isTrue);

        // End handle: the pointer's travel moves the end; the start does not move at all.
        final pb = scr(b0);
        drag(t, 1, path(pb, pb + const Offset(40, -60)));
        await t.pump();
        var (a, b) = ends();
        expect(a, a0, reason: 'the fixed endpoint keeps its exact coordinates');
        near(b, (b0.$1 + 40 / z, b0.$2 - 60 / z), 1e-6);
        final afterEnd = c.scene.element('l');

        // Start handle.
        final pa = scr(a0);
        drag(t, 2, path(pa, pa + const Offset(-30, 20)));
        await t.pump();
        (a, b) = ends();
        near(a, (a0.$1 - 30 / z, a0.$2 + 20 / z), 1e-6);
        near(b, (b0.$1 + 40 / z, b0.$2 - 60 / z), 1e-6);
        expect((c.scene.element('l')! as se.ShapeElement).frame.rotation, 0.3);

        c.undo();
        expect(c.scene.element('l'), same(afterEnd));
        c.undo();
        expect(c.scene.element('l'), same(orig));
        c.redo();
        expect(c.scene.element('l'), same(afterEnd));
        expect(c.selection, {'l'});
      });
    }
  }

  testWidgets('dragging the body moves the whole line; a press on an endpoint never does', (t) async {
    await pumpEditor(t);
    load([seg('l', 100, 100, 200, 0)]);
    viewAt(200, 100, 1);
    c.select(['l']);
    await t.pump();
    final (a0, b0) = ends();
    final mid = scr((200, 100));
    drag(t, 1, path(mid, mid + const Offset(30, 50)));
    await t.pump();
    final (a, b) = ends();
    near(a, (a0.$1 + 30, a0.$2 + 50), 1e-9);
    near(b, (b0.$1 + 30, b0.$2 + 50), 1e-9);

    // A press exactly on the end handle and a move: only the end moves.
    final pe = scr(b);
    drag(t, 2, path(pe, pe + const Offset(0, 40)));
    await t.pump();
    final (a2, b2) = ends();
    expect(a2, a);
    near(b2, (b.$1, b.$2 + 40), 1e-9);
  });

  testWidgets('no rotation handle and no box handles; a multi-selection keeps the box handles', (t) async {
    await pumpEditor(t);
    final r = se.ShapeElement(id: 'r', kind: se.ShapeKind.rectangle, width: 80, height: 50, stroke: 0xFF202020, frame: const se.Frame(400, 300));
    load([seg('l', 100, 200, 150, 0, kind: se.ShapeKind.arrow), r]);
    c.setView(const se.ViewTransform());
    c.select(['l']);
    await t.pump();
    final f = c.selectionFrame!;
    expect(f.rotatable, isFalse);
    expect(f.handles(c.view), isEmpty);
    // Where the rotation handle of a box would be (28 px above the middle of the top edge): nothing.
    expect(f.hitHandle(c.view, 175, 200 - SelectionFrame.rotationOffset), isNull);
    expect(f.hitHandle(c.view, 100, 200), const HandleHit.endpoint(0));
    expect(f.hitHandle(c.view, 250, 200), const HandleHit.endpoint(1));

    c.select(['l', 'r']);
    await t.pump();
    final m = c.selectionFrame!;
    expect(m.isLine, isFalse);
    expect(m.rotatable, isTrue);
    expect(m.handles(c.view), isNotEmpty);
  });

  testWidgets('Shift snaps the moved endpoint to 15 degree steps about the fixed one', (t) async {
    await pumpEditor(t);
    load([seg('l', 100, 300, 200, 0)]);
    c.setView(const se.ViewTransform());
    c.select(['l']);
    await t.pump();
    final (a0, b0) = ends();
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    // About 20 degrees above the horizontal: snaps to 15.
    final target = Offset(a0.$1 + 200 * math.cos(-0.35), a0.$2 + 200 * math.sin(-0.35));
    drag(t, 1, path(scr(b0), target));
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await t.pump();
    final (a, b) = ends();
    expect(a, a0);
    final angle = math.atan2(b.$2 - a.$2, b.$1 - a.$1);
    expect(angle, closeTo(-math.pi / 12, 1e-9));

    // Straight down snaps to exactly vertical.
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    drag(t, 2, path(scr(b), Offset(a.$1 + 3, a.$2 + 150)));
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await t.pump();
    final (a2, b2) = ends();
    expect(b2.$1, closeTo(a2.$1, 1e-9));
    expect(b2.$2, greaterThan(a2.$2));
  });

  testWidgets('touch: a press 14 px off the endpoint grabs it (mouse would not); the line does not jump to the finger', (t) async {
    await pumpEditor(t);
    load([seg('l', 100, 300, 300, 0)]);
    c.setView(const se.ViewTransform());
    c.select(['l']);
    await t.pump();
    final f = c.selectionFrame!;
    expect(f.hitHandle(c.view, 400, 314, touch: true), const HandleHit.endpoint(1));
    expect(f.hitHandle(c.view, 400, 314), isNull);
    final (a0, b0) = ends();
    drag(t, 1, path(const Offset(400, 314), const Offset(440, 314)), kind: PointerDeviceKind.touch);
    await t.pump();
    final (a, b) = ends();
    expect(a, a0);
    near(b, (b0.$1 + 40, b0.$2), 1e-9);
  });

  testWidgets('a drag that would make both endpoints coincide keeps the last valid position', (t) async {
    await pumpEditor(t);
    load([seg('l', 100, 300, 100, 0)]);
    c.setView(const se.ViewTransform());
    c.select(['l']);
    await t.pump();
    final (a0, _) = ends();
    drag(t, 1, [const Offset(200, 300), const Offset(150, 300), scr(a0)]);
    await t.pump();
    final (a, b) = ends();
    expect(a, a0);
    expect(b.$1, closeTo(150, 1e-9));
  });

  testWidgets('a locked line shows no endpoint handles and cannot be changed', (t) async {
    await pumpEditor(t);
    load([seg('l', 100, 300, 100, 0).copyWith(locked: true)]);
    c.setView(const se.ViewTransform());
    c.select(['l']);
    await t.pump();
    expect(c.selectionFrame, isNull);
    final before = c.scene.element('l');
    drag(t, 1, path(const Offset(200, 300), const Offset(250, 350)));
    await t.pump();
    expect(c.scene.element('l'), same(before));
  });
}

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sketch_engine/sketch_engine.dart' as se;
import 'package:sketch_flutter/sketch_flutter.dart';

/// S4-4c: the connector tool, attaching and detaching ends, waypoints, labels, following moved and deleted objects,
/// style commands and undo, through the real widget and pointer pipeline. Synthetic events, Windows test runner only.
void main() {
  late SketchEditorController c;

  Future<void> pumpEditor(WidgetTester t, {EditorMode mode = EditorMode.whiteboard}) async {
    c = SketchEditorController(useProxy: false, mode: mode);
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
    final pr = kind == PointerDeviceKind.stylus ? 0.5 : 0.0;
    b.handlePointerEvent(PointerDownEvent(pointer: id, kind: kind, position: o + pts.first, pressure: pr, pressureMin: 0, pressureMax: 1, timeStamp: Duration(milliseconds: stamp += 10)));
    for (final q in pts.skip(1)) {
      b.handlePointerEvent(PointerMoveEvent(pointer: id, kind: kind, position: o + q, pressure: pr, pressureMin: 0, pressureMax: 1, timeStamp: Duration(milliseconds: stamp += 8)));
    }
    b.handlePointerEvent(PointerUpEvent(pointer: id, kind: kind, position: o + pts.last, timeStamp: Duration(milliseconds: stamp += 8)));
  }

  void tap(WidgetTester t, int id, Offset at) => drag(t, id, [at]);

  List<Offset> path(Offset a, Offset b, [int n = 8]) => [for (var i = 0; i <= n; i++) Offset.lerp(a, b, i / n)!];

  Offset scr((double, double) doc) {
    final (x, y) = c.view.toScreen(doc.$1, doc.$2);
    return Offset(x, y);
  }

  se.ShapeElement rect(String id, double x, double y) =>
      se.ShapeElement(id: id, kind: se.ShapeKind.rectangle, width: 100, height: 60, fill: 0xFFEEEEEE, stroke: 0xFF202020, frame: se.Frame(x, y));

  void load(List<se.Element> els) {
    final s = se.Scene(layers: [
      se.Layer(id: 'L', elementIds: [for (final e in els) e.id])
    ], elements: {
      for (final e in els) e.id: e
    });
    c.load(SketchEditorController.newDocument().copyWith(scene: s));
  }

  se.ConnectorElement only() => c.scene.elements.values.whereType<se.ConnectorElement>().single;
  (double, double) at(se.ConnectorEnd e) => only().endPoint(e);

  void near((double, double) a, (double, double) b, [double tol = 1e-6]) {
    expect(a.$1, closeTo(b.$1, tol), reason: '$a vs $b');
    expect(a.$2, closeTo(b.$2, tol), reason: '$a vs $b');
  }

  for (final (o, z) in [(0.0, 1.0), (1e6 + 0.37, 0.5), (1e6 + 0.37, 4.0)]) {
    testWidgets('origin $o, zoom $z: dragging between two objects attaches both ends at side midpoints, above the higher one', (t) async {
      await pumpEditor(t);
      load([rect('a', o, o), rect('x', o, o + 200), rect('b', o + 160, o), rect('y', o, o + 400)]);
      c.setView(se.ViewTransform(scale: z, ox: 100 - o * z, oy: 100 - o * z));
      c.tool = SketchTool.connector;
      await t.pump();
      drag(t, 1, path(scr((o + 100, o + 30)) + const Offset(-3, 2), scr((o + 160, o + 30)) + const Offset(4, -3)));
      await t.pump();
      final k = only();
      expect(k.start, isA<se.AttachedEnd>().having((e) => (e.elementId, e.u, e.v), 'anchor', ('a', 1.0, 0.5)));
      expect(k.end, isA<se.AttachedEnd>().having((e) => (e.elementId, e.u, e.v), 'anchor', ('b', 0.0, 0.5)));
      near(at(k.start), (o + 100, o + 30));
      expect(c.scene.layers.single.elementIds, ['a', 'x', 'b', k.id, 'y']);
      expect((k.routing, k.startArrow, k.endArrow), (se.ConnectorRouting.straight, se.ArrowHead.none, se.ArrowHead.none), reason: 'defaults');
      expect(c.selection, {k.id});
      expect(c.tool, SketchTool.select);
      c.undo();
      expect(c.scene.elements.values.whereType<se.ConnectorElement>(), isEmpty);
    });
  }

  testWidgets('free ends, and attachment anywhere on the boundary', (t) async {
    await pumpEditor(t);
    load([rect('b', 400, 100)]);
    c.setView(const se.ViewTransform());
    c.tool = SketchTool.connector;
    drag(t, 1, path(const Offset(100, 400), const Offset(200, 450)));
    await t.pump();
    expect((only().start, only().end), (const se.FreeEnd(100, 400), const se.FreeEnd(200, 450)));
    c.undo();
    c.tool = SketchTool.connector;
    // Dropped inside b, far from the midpoints: the anchor is on b's boundary, towards the pointer.
    drag(t, 2, path(const Offset(100, 300), const Offset(480, 150)));
    await t.pump();
    final e = only().end as se.AttachedEnd;
    expect(e.elementId, 'b');
    expect(e.v, 1.0, reason: 'on the bottom edge');
    expect(e.u, isNot(0.5));
    expect(e.atY, 160);
  });

  testWidgets('a tap with the connector tool, or a tiny drag, creates nothing', (t) async {
    await pumpEditor(t);
    load([rect('a', 100, 100)]);
    c.setView(const se.ViewTransform());
    c.tool = SketchTool.connector;
    tap(t, 1, const Offset(150, 130));
    drag(t, 2, path(const Offset(500, 500), const Offset(503, 502)));
    await t.pump();
    expect(c.scene.elements.values.whereType<se.ConnectorElement>(), isEmpty);
  });

  group('editing an existing connector', () {
    Future<void> setUpConnector(WidgetTester t) async {
      await pumpEditor(t);
      load([rect('a', 100, 100), rect('b', 400, 100), rect('cc', 250, 350)]);
      c.setView(const se.ViewTransform());
      c.tool = SketchTool.connector;
      drag(t, 1, path(const Offset(200, 130), const Offset(400, 130)));
      await t.pump();
    }

    testWidgets('moving an attached object moves the end; one undo step restores both', (t) async {
      await setUpConnector(t);
      final before = only();
      c.clearSelection();
      drag(t, 2, path(const Offset(150, 120), const Offset(150, 170)));
      await t.pump();
      expect((c.scene.element('a')! as se.ShapeElement).frame.y, 150);
      near(at(only().start), (200, 180));
      c.undo();
      expect(only(), same(before));
      expect((c.scene.element('a')! as se.ShapeElement).frame.y, 100);
    });

    testWidgets('an end dragged off detaches to a free point, and dropped on another object re-attaches', (t) async {
      await setUpConnector(t);
      drag(t, 2, path(const Offset(400, 130), const Offset(650, 450)));
      await t.pump();
      expect(only().end, const se.FreeEnd(650, 450));
      expect(c.connectTarget, isNull);
      drag(t, 3, path(const Offset(650, 450), const Offset(301, 352)));
      await t.pump();
      expect(only().end, isA<se.AttachedEnd>().having((e) => (e.elementId, e.u, e.v), 'anchor', ('cc', 0.5, 0.0)));
      c.undo();
      expect(only().end, const se.FreeEnd(650, 450));
      c.undo();
      expect((only().end as se.AttachedEnd).elementId, 'b');
    });

    testWidgets('waypoints: drag the insert handle to add one, drag it, double tap removes it', (t) async {
      await setUpConnector(t);
      drag(t, 2, path(const Offset(300, 130), const Offset(300, 60)));
      await t.pump();
      expect(only().waypoints, [300, 60]);
      expect(only().routeDocument, [(200.0, 130.0), (300.0, 60.0), (400.0, 130.0)]);
      drag(t, 3, path(const Offset(300, 60), const Offset(320, 40)));
      await t.pump();
      expect(only().waypoints, [320, 40]);
      tap(t, 4, const Offset(320, 40));
      tap(t, 5, const Offset(320, 40));
      await t.pump();
      expect(only().waypoints, isEmpty);
      c.undo();
      expect(only().waypoints, [320, 40]);
    });

    testWidgets('orthogonal routing: axis-aligned segments that leave each object through its side', (t) async {
      await setUpConnector(t);
      c.setConnectorStyle(routing: se.ConnectorRouting.orthogonal);
      final k = only();
      expect(k.routing, se.ConnectorRouting.orthogonal);
      drag(t, 2, path(const Offset(400, 130), const Offset(301, 351)));
      await t.pump();
      final r = only().routeDocument;
      for (var i = 1; i < r.length; i++) {
        expect(r[i - 1].$1 == r[i].$1 || r[i - 1].$2 == r[i].$2, isTrue, reason: 'segment $i of $r');
      }
      // Right out of a, then down into cc from above (collinear stub points are merged).
      expect(r, [(200.0, 130.0), (300.0, 130.0), (300.0, 350.0)]);
    });

    testWidgets('deleting an attached object frees the end where it was; undo re-attaches', (t) async {
      await setUpConnector(t);
      c.select(['b']);
      c.deleteSelection();
      await t.pump();
      expect(only().end, const se.FreeEnd(400, 130));
      c.undo();
      expect((only().end as se.AttachedEnd).elementId, 'b');
    });

    testWidgets('label: double tap edits it, one undo step per session; an emptied label is removed', (t) async {
      await setUpConnector(t);
      tap(t, 2, const Offset(250, 130));
      tap(t, 3, const Offset(250, 130));
      await t.pump();
      expect(c.isEditingText, isTrue);
      c.updateEditingText('Bước tiếp');
      c.commitTextEdit();
      await t.pump();
      expect(only().label!.text, 'Bước tiếp');
      final run = se.connectorLabelRun(only())!;
      expect(run.dx + run.width / 2, closeTo(300, 1e-9), reason: 'centred on the route');
      expect(c.scene.element(only().id), isNotNull);
      expect(se.SceneHitTester(c.scene).hitPoint(300 + run.width / 2 - 2, 130 + run.height / 2 - 2), only().id, reason: 'the label box is part of it');
      c.undo();
      expect(only().label, isNull);
      c.redo();
      expect(c.beginTextEdit(only().id), isTrue);
      c.updateEditingText('');
      c.commitTextEdit();
      expect(only().label, isNull);
    });

    testWidgets('style commands change the selected connector in one step and become the defaults', (t) async {
      await setUpConnector(t);
      final depth = c.history.undoDepth;
      c.setConnectorStyle(endArrow: se.ArrowHead.triangle, dash: se.LineDash.dashed);
      expect((only().endArrow, only().dash, only().startArrow), (se.ArrowHead.triangle, se.LineDash.dashed, se.ArrowHead.none));
      expect(c.history.undoDepth, depth + 1);
      expect(c.connectorSettings.endArrow, se.ArrowHead.triangle);
      c.undo();
      expect(only().endArrow, se.ArrowHead.none);
    });
  });

  testWidgets('finger in whiteboard mode and stylus in sketch mode draw connectors; a finger in sketch mode does not', (t) async {
    await pumpEditor(t);
    load([rect('a', 100, 100), rect('b', 400, 100)]);
    c.setView(const se.ViewTransform());
    c.tool = SketchTool.connector;
    drag(t, 1, path(const Offset(200, 130), const Offset(400, 130)), kind: PointerDeviceKind.touch);
    await t.pump();
    expect(c.scene.elements.values.whereType<se.ConnectorElement>().length, 1);
    c.mode = EditorMode.sketch;
    c.tool = SketchTool.connector;
    drag(t, 2, path(const Offset(150, 160), const Offset(450, 160)), kind: PointerDeviceKind.stylus);
    await t.pump();
    expect(c.scene.elements.values.whereType<se.ConnectorElement>().length, 2);
    drag(t, 3, path(const Offset(150, 100), const Offset(450, 100)), kind: PointerDeviceKind.touch);
    await t.pump();
    expect(c.scene.elements.values.whereType<se.ConnectorElement>().length, 2);
  });

  testWidgets('C chooses the connector tool; the toolbar shows connector options for it', (t) async {
    await pumpEditor(t);
    load([rect('a', 100, 100)]);
    await t.tap(find.byType(SketchCanvas));
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.keyC);
    await t.pump();
    expect(c.tool, SketchTool.connector);
    expect(find.byKey(const ValueKey('connector-routing')), findsOneWidget);
    expect(find.byKey(const ValueKey('connector-end-arrow')), findsOneWidget);
  });

  testWidgets('a load with a connector attached to a missing object keeps it and says so', (t) async {
    await pumpEditor(t);
    final k = se.ConnectorElement(id: 'k', start: const se.AttachedEnd('gone', 1, 0.5, 10, 20), end: const se.FreeEnd(100, 100));
    load([k]);
    final notes = c.takeNotices();
    expect(notes.map((n) => n.code), [EditorNoticeCode.connectorEndsDangling]);
    expect(notes.single.args['count'], 1);
    expect(notes.single.message, contains('last known position and kept'));
    expect(c.scene.element('k'), isNotNull);
  });
}

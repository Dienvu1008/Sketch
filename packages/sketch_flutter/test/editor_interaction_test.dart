import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sketch_engine/sketch_engine.dart' as se;
import 'package:sketch_flutter/sketch_flutter.dart';

import 'font_support.dart';

/// The hit-test-first select and drag policy and the mode-aware finger policy, through the real widget and pointer
/// pipeline. Synthetic events on the Windows test runner: they prove the rules, not behavior on a device.
void main() {
  setUpAll(loadBundledFonts);
  late SketchEditorController c;

  Future<void> pumpEditor(WidgetTester t, {EditorMode mode = EditorMode.whiteboard, SketchEditorController? controller}) async {
    c = controller ?? SketchEditorController(useProxy: false, mode: mode);
    await t.binding.setSurfaceSize(const Size(900, 700));
    await t.pumpWidget(MaterialApp(home: Scaffold(body: Column(children: [SketchToolbar(controller: c), Expanded(child: SketchCanvas(controller: c))]))));
    await t.pump();
    c.setView(const se.ViewTransform());
  }

  tearDown(() => c.dispose());

  int ids = 1;

  /// One pointer, driven by hand so a test can stop between events.
  P ptr(WidgetTester t, {PointerDeviceKind kind = PointerDeviceKind.mouse}) => P(t, kind, ids++);

  void load(List<se.Element> els, {List<se.Layer>? layers}) {
    final ls = layers ??
        [
          se.Layer(id: 'L', elementIds: [for (final e in els) e.id])
        ];
    c.load(SketchEditorController.newDocument().copyWith(scene: se.Scene(layers: ls, elements: {for (final e in els) e.id: e})));
    c.setView(const se.ViewTransform());
    c.tool = SketchTool.select;
  }

  se.ShapeElement rect(String id, double x, double y, {double w = 100, double h = 60, double rotation = 0, bool locked = false}) => se.ShapeElement(
      id: id,
      kind: se.ShapeKind.rectangle,
      width: w,
      height: h,
      fill: 0xFF8AB4F8,
      stroke: 0xFF202020,
      strokeWidth: 2,
      frame: se.Frame(x, y, rotation),
      locked: locked);

  Offset at(double x, double y) => Offset(x, y);
  se.Frame frameOf(String id) => c.scene.element(id)!.frame;

  Future<void> shift(WidgetTester t, Future<void> Function() body, {LogicalKeyboardKey key = LogicalKeyboardKey.shiftLeft}) async {
    await t.sendKeyDownEvent(key);
    await body();
    await t.sendKeyUpEvent(key);
  }

  group('pointer down on an unselected object', () {
    testWidgets('a tap selects the topmost object at that point; where only a lower one exists, that one', (t) async {
      await pumpEditor(t);
      load([rect('low', 0, 0, w: 300, h: 200), rect('top', 100, 50, w: 60, h: 40)]);
      final before = c.scene;
      ptr(t).tap(at(130, 70)); // both; 'top' is above
      expect(c.selection, {'top'});
      ptr(t).tap(at(20, 20)); // only 'low'
      expect(c.selection, {'low'});
      expect(identical(c.scene, before), isTrue, reason: 'a tap changes nothing in the document');
      expect(c.canUndo, isFalse);
    });

    testWidgets('movement below the threshold is still a tap; the threshold is in screen pixels at every zoom and far from the origin', (t) async {
      for (final (scale, x0) in [(0.5, 0.0), (1.0, 0.0), (4.0, 0.0), (1.0, 1e6), (4.0, -1e6)]) {
        await pumpEditor(t);
        load([rect('a', x0, x0, w: 400 / scale, h: 300 / scale)]);
        c.setView(se.ViewTransform(scale: scale, ox: 100 - x0 * scale, oy: 100 - x0 * scale));
        final before = c.scene;
        final p = ptr(t)..down(at(200, 200));
        p.move(at(203, 200)); // 3 px: below the mouse threshold of 4
        expect(c.dragging, isFalse, reason: 'scale $scale');
        p.up();
        expect(c.selection, {'a'});
        expect(identical(c.scene, before), isTrue);
        // 12 px: a drag, by 12 screen pixels = 12 / scale document units, from the press point (no jump by the threshold).
        final q = ptr(t)..down(at(200, 200));
        q.move(at(206, 200));
        q.move(at(212, 200));
        expect(c.dragging, isTrue);
        q.up();
        expect(frameOf('a').x, closeTo(x0 + 12 / scale, 1e-6), reason: 'scale $scale, origin $x0');
        expect(frameOf('a').y, closeTo(x0, 1e-6));
        c.undo();
        expect(frameOf('a').x, x0);
      }
    });

    testWidgets('press on an unselected object that overlaps the current selection drags that object, not the selection', (t) async {
      await pumpEditor(t);
      load([rect('big', 0, 0, w: 300, h: 200), rect('top', 100, 50, w: 60, h: 40)]);
      c.select(['big']);
      final p = ptr(t)..down(at(130, 70));
      p.move(at(133, 70));
      expect(c.selection, {'big'}, reason: 'still pending below the threshold');
      expect(c.dragging, isFalse);
      p.move(at(150, 80));
      expect(c.dragging, isTrue);
      expect(c.selection, {'top'}, reason: 'the pressed object replaced the selection in the same gesture');
      p.up();
      expect((frameOf('top').x, frameOf('top').y), (120, 60), reason: 'moved by the full displacement from the press point');
      expect((frameOf('big').x, frameOf('big').y), (0, 0));
      c.undo();
      expect((frameOf('top').x, frameOf('top').y), (100, 50));
      c.redo();
      expect(frameOf('top').x, 120);
    });

    testWidgets('the union box of a multi-selection does not take a press from an object under the pointer', (t) async {
      await pumpEditor(t);
      load([rect('a', 0, 0, w: 50, h: 50), rect('c', 300, 0, w: 50, h: 50), rect('m', 150, 0, w: 50, h: 50)]);
      c.select(['a', 'c']);
      final p = ptr(t)..down(at(170, 25)); // on 'm', which lies inside the selection's bounds
      p.move(at(170, 60));
      p.up();
      expect(c.selection, {'m'});
      expect(frameOf('m').y, 35);
      expect((frameOf('a').y, frameOf('c').y), (0, 0));
    });

    testWidgets('locked objects and hidden layers are not hit; the object below is', (t) async {
      await pumpEditor(t);
      final low = rect('low', 0, 0, w: 300, h: 200);
      load([
        low,
        rect('lockedTop', 100, 50, w: 60, h: 40, locked: true),
        rect('hiddenTop', 100, 50, w: 60, h: 40)
      ], layers: [
        const se.Layer(id: 'L', elementIds: ['low', 'lockedTop']),
        const se.Layer(id: 'H', visible: false, elementIds: ['hiddenTop'])
      ]);
      ptr(t).tap(at(130, 70));
      expect(c.selection, {'low'});
    });

    testWidgets('a rotated object is hit where it is, not where its unrotated box was', (t) async {
      await pumpEditor(t);
      load([rect('r', 200, 100, rotation: 3.141592653589793 / 2)]); // occupies x 140..200, y 100..200
      ptr(t).tap(at(250, 130));
      expect(c.selection, isEmpty);
      ptr(t).tap(at(170, 150));
      expect(c.selection, {'r'});
    });

    testWidgets('the stylus uses its own threshold (6 px) and works like the mouse', (t) async {
      await pumpEditor(t);
      load([rect('a', 0, 0)]);
      final p = ptr(t, kind: PointerDeviceKind.stylus)..down(at(50, 30));
      p.move(at(55, 30));
      expect(c.dragging, isFalse);
      p.move(at(70, 30));
      expect(c.dragging, isTrue);
      p.up();
      expect(frameOf('a').x, 20);
    });
  });

  group('selected objects, multi-selection and empty areas', () {
    testWidgets('press on a selected object drags the whole selection; a tap on it reduces the selection to that object', (t) async {
      await pumpEditor(t);
      load([rect('a', 0, 0), rect('b', 200, 0)]);
      c.select(['a', 'b']);
      final p = ptr(t)..down(at(50, 30));
      p.move(at(80, 50));
      p.up();
      expect((frameOf('a').x, frameOf('a').y, frameOf('b').x, frameOf('b').y), (30, 20, 230, 20));
      expect(c.selection, {'a', 'b'});
      ptr(t).tap(at(80, 50));
      expect(c.selection, {'a'});
      c.undo();
      expect(frameOf('a').x, 0);
      expect(frameOf('b').x, 200);
    });

    testWidgets('empty canvas inside the selection bounds: dragging moves the selection, a tap clears it, a tap with a modifier keeps it', (t) async {
      await pumpEditor(t);
      load([rect('a', 0, 0, w: 50, h: 50), rect('c', 300, 0, w: 50, h: 50)]);
      c.select(['a', 'c']);
      final p = ptr(t)..down(at(150, 25));
      p.move(at(150, 60));
      p.up();
      expect((frameOf('a').y, frameOf('c').y), (35, 35));
      await shift(t, () async => ptr(t).tap(at(150, 60)));
      expect(c.selection, {'a', 'c'}, reason: 'an additive tap on nothing keeps the selection');
      ptr(t).tap(at(150, 60));
      expect(c.selection, isEmpty);
    });

    testWidgets('empty canvas outside the selection: a box selects (replacing), a box with a modifier adds', (t) async {
      await pumpEditor(t);
      load([rect('a', 0, 0, w: 50, h: 50), rect('c', 300, 300, w: 50, h: 50)]);
      c.select(['a']);
      ptr(t).drag(at(250, 250), at(400, 400));
      expect(c.selection, {'c'});
      c.select(['a']);
      await shift(t, () async => ptr(t).drag(at(250, 250), at(400, 400)));
      expect(c.selection, {'a', 'c'});
    });
  });

  group('modifiers', () {
    testWidgets('additive press on an unselected object keeps the selection and drags all of it', (t) async {
      for (final key in [LogicalKeyboardKey.shiftLeft, LogicalKeyboardKey.controlLeft]) {
        await pumpEditor(t);
        load([rect('a', 0, 0), rect('c', 300, 0)]);
        c.select(['a']);
        await shift(t, () async {
          final p = ptr(t)..down(at(350, 30));
          expect(c.selection, {'a', 'c'}, reason: 'added at the press');
          p.move(at(380, 30));
          p.up();
        }, key: key);
        expect((frameOf('a').x, frameOf('c').x), (30, 330), reason: '$key');
        expect(c.selection, {'a', 'c'});
      }
    });

    testWidgets('additive tap on an unselected object adds it; on a selected one removes it; a plain tap replaces', (t) async {
      await pumpEditor(t);
      load([rect('a', 0, 0), rect('b', 200, 0), rect('c', 400, 0)]);
      c.select(['a']);
      await shift(t, () async => ptr(t).tap(at(250, 30)));
      expect(c.selection, {'a', 'b'});
      await shift(t, () async => ptr(t).tap(at(50, 30)));
      expect(c.selection, {'b'});
      ptr(t).tap(at(450, 30));
      expect(c.selection, {'c'});
    });
  });

  group('undo and redo', () {
    testWidgets('an immediate drag of an unselected object is one undo step and redo restores it; selection is not history', (t) async {
      await pumpEditor(t);
      load([rect('a', 0, 0), rect('b', 300, 0)]);
      c.select(['a']);
      final p = ptr(t)..down(at(350, 30));
      p.move(at(360, 30));
      p.move(at(400, 80));
      p.up();
      expect((frameOf('b').x, frameOf('b').y), (350, 50));
      expect(c.selection, {'b'});
      c.undo();
      expect((frameOf('b').x, frameOf('b').y), (300, 0));
      expect(c.canUndo, isFalse, reason: 'exactly one step');
      c.redo();
      expect(frameOf('b').x, 350);
    });
  });

  group('finger policy by mode', () {
    testWidgets('whiteboard: a finger selects, moves (threshold 10 px) and never inks', (t) async {
      await pumpEditor(t);
      load([rect('a', 0, 0)]);
      ptr(t, kind: PointerDeviceKind.touch).tap(at(50, 30));
      expect(c.selection, {'a'});
      final p = ptr(t, kind: PointerDeviceKind.touch)..down(at(50, 30));
      p.move(at(58, 30));
      expect(c.dragging, isFalse, reason: '8 px is below the touch threshold');
      p.move(at(80, 50));
      expect(c.dragging, isTrue);
      p.up();
      expect((frameOf('a').x, frameOf('a').y), (30, 20));
      expect(c.scene.elements.length, 1, reason: 'no ink');
      c.tool = SketchTool.pen;
      ptr(t, kind: PointerDeviceKind.touch).drag(at(500, 400), at(600, 450));
      expect(c.scene.elements.length, 1, reason: 'even with the pen tool selected a finger does not ink');
    });

    testWidgets('whiteboard: a finger resizes with a handle (touch-sized target)', (t) async {
      await pumpEditor(t);
      load([rect('a', 100, 100)]);
      c.select(['a']);
      final br = const Offset(200, 160) + const Offset(12, 12); // outside the mouse radius, inside the touch radius
      ptr(t, kind: PointerDeviceKind.touch).drag(br, br + const Offset(40, 0));
      expect((c.scene.element('a')! as se.ShapeElement).width, closeTo(140, 1e-9));
    });

    testWidgets('whiteboard: a finger pans the empty canvas, a tap on empty canvas clears the selection, two fingers pinch', (t) async {
      await pumpEditor(t);
      load([rect('a', 0, 0)]);
      c.select(['a']);
      ptr(t, kind: PointerDeviceKind.touch).drag(at(500, 500), at(540, 520));
      expect((c.view.ox, c.view.oy), (40, 20));
      expect(c.selection, {'a'}, reason: 'a pan does not clear the selection');
      ptr(t, kind: PointerDeviceKind.touch).tap(at(600, 600));
      expect(c.selection, isEmpty);
      final f1 = ptr(t, kind: PointerDeviceKind.touch)..down(at(300, 300));
      final f2 = ptr(t, kind: PointerDeviceKind.touch)..down(at(400, 300));
      f2.move(at(500, 300));
      f2.up();
      f1.up();
      expect(c.view.scale, closeTo(2, 1e-9));
      expect(c.scene.elements.length, 1);
      expect(c.canUndo, isFalse);
    });

    testWidgets('whiteboard: a second finger while one drags an object cancels the drag and pinches', (t) async {
      await pumpEditor(t);
      load([rect('a', 0, 0)]);
      final f1 = ptr(t, kind: PointerDeviceKind.touch)..down(at(50, 30));
      f1.move(at(120, 30));
      expect(c.dragging, isTrue);
      final f2 = ptr(t, kind: PointerDeviceKind.touch)..down(at(400, 300));
      expect(c.dragging, isFalse);
      f2.up();
      f1.up();
      expect(frameOf('a').x, 0, reason: 'the cancelled drag changed nothing');
    });

    testWidgets('whiteboard: a finger with the shape tool creates the shape (an explicit creation tool)', (t) async {
      await pumpEditor(t);
      c.tool = SketchTool.shape;
      ptr(t, kind: PointerDeviceKind.touch).drag(at(100, 100), at(250, 200));
      expect(c.scene.elements.values.whereType<se.ShapeElement>().length, 1);
    });

    testWidgets('sketch mode: a finger only pans and zooms; it does not select, move, or ink', (t) async {
      await pumpEditor(t, mode: EditorMode.sketch);
      load([rect('a', 0, 0)]);
      ptr(t, kind: PointerDeviceKind.touch).tap(at(50, 30));
      expect(c.selection, isEmpty);
      ptr(t, kind: PointerDeviceKind.touch).drag(at(50, 30), at(110, 80));
      expect(frameOf('a').x, 0);
      expect(c.view.ox, 60);
      c.tool = SketchTool.pen;
      ptr(t, kind: PointerDeviceKind.touch).drag(at(300, 300), at(360, 340));
      expect(c.scene.elements.length, 1, reason: 'no ink from a finger by default');
    });

    testWidgets('sketch mode: the pen draws and, with the select tool, interacts with objects', (t) async {
      await pumpEditor(t, mode: EditorMode.sketch);
      load([rect('a', 0, 0)]);
      ptr(t, kind: PointerDeviceKind.stylus).drag(at(50, 30), at(90, 30));
      expect(frameOf('a').x, 40);
      c.tool = SketchTool.pen;
      ptr(t, kind: PointerDeviceKind.stylus).drag(at(300, 300), at(360, 340));
      expect(c.scene.elements.length, 2);
    });

    testWidgets('switching mode switches the finger policy at once, and a pen that was seen stays seen', (t) async {
      await pumpEditor(t, mode: EditorMode.sketch);
      load([rect('a', 0, 0)]);
      ptr(t, kind: PointerDeviceKind.stylus).tap(at(500, 500));
      expect(c.penSeen, isTrue);
      expect(c.effectiveArbitration.touchInteracts, isFalse);
      c.mode = EditorMode.whiteboard;
      expect(c.effectiveArbitration.touchInteracts, isTrue);
      expect(c.penSeen, isTrue);
      ptr(t, kind: PointerDeviceKind.touch).tap(at(50, 30));
      expect(c.selection, {'a'});
      c.mode = EditorMode.sketch; // switches to the pen tool, which clears the selection
      c.tool = SketchTool.select;
      c.select(['a']);
      ptr(t, kind: PointerDeviceKind.touch).tap(at(600, 600));
      expect(c.selection, {'a'}, reason: 'a finger in sketch mode does not touch the selection');
    });

    testWidgets('a pen that arrives cancels a finger gesture, and the finger cannot disturb the pen afterwards', (t) async {
      await pumpEditor(t);
      load([rect('a', 0, 0), rect('b', 300, 0)]);
      final f = ptr(t, kind: PointerDeviceKind.touch)..down(at(50, 30));
      f.move(at(100, 30));
      expect(c.dragging, isTrue);
      final pen = ptr(t, kind: PointerDeviceKind.stylus)..down(at(350, 30));
      expect(c.dragging, isFalse);
      f.move(at(120, 30));
      f.up();
      pen.move(at(390, 30));
      pen.up();
      expect((frameOf('a').x, frameOf('b').x), (0, 340));
    });
  });

  group('text editing and the finger', () {
    testWidgets('while a field is open, a finger inside the element belongs to the field; outside it ends the edit without selecting or panning', (t) async {
      await pumpEditor(t);
      load([const se.TextElement(id: 't', text: 'Xin chào', width: 200, height: 40, frame: se.Frame(100, 100)), rect('a', 400, 300)]);
      expect(c.beginTextEdit('t'), isTrue);
      await t.pump();
      ptr(t, kind: PointerDeviceKind.touch).tap(at(150, 120));
      expect(c.isEditingText, isTrue, reason: 'a finger on the text places the cursor; it does not end the edit');
      ptr(t, kind: PointerDeviceKind.stylus).tap(at(160, 120));
      expect(c.isEditingText, isTrue, reason: 'the pen may position the cursor too');
      final f = ptr(t, kind: PointerDeviceKind.touch)..down(at(450, 330));
      expect(c.isEditingText, isFalse, reason: 'a press outside commits');
      f.move(at(500, 380));
      f.up();
      expect(c.selection, {'t'}, reason: 'the press that ended the edit was swallowed: it did not select or move a');
      expect(c.view.ox, 0);
      expect(frameOf('a').x, 400);
    });
  });

  group('the cache is made ready while the press is pending', () {
    testWidgets('after the press on an unselected object a capture puts it in the live range, and the drag is served from the cache', (t) async {
      await pumpEditor(t, controller: SketchEditorController(mode: EditorMode.whiteboard, proxyConfig: const ProxyConfig(minElements: 1, overscan: 0)));
      load([for (var i = 0; i < 40; i++) rect('r$i', i * 22.0, i * 8.0, w: 60, h: 40)]);
      c.tool = SketchTool.select;
      await t.runAsync(c.captureNow); // the settled state: live range at the end of the layer
      expect(c.shouldServeProxy(), isTrue);
      final p = ptr(t)..down(at(10 * 22.0 + 5, 10 * 8.0 + 5)); // r10 only (r9 and r11 do not reach this point)
      expect(c.selection, isEmpty, reason: 'pending: nothing is selected until the press is a tap or a drag');
      await t.runAsync(c.captureNow);
      final st = c.cache.stateFor(c.scene)!;
      expect(st.liveStart <= 10 && 10 < st.liveEnd, isTrue, reason: 'live range ${st.liveStart}..${st.liveEnd}');
      p.move(at(10 * 22.0 + 30, 10 * 8.0 + 20));
      expect(c.dragging, isTrue);
      expect(c.selection, {'r10'});
      expect(c.shouldServeProxy(), isTrue);
      p.up();
      expect(frameOf('r10').x, 220 + 25);
      await t.runAsync(c.captureNow);
    });
  });
}

int _stamp = 0;

/// A single pointer for a test: down, move, up with increasing time stamps, in canvas coordinates.
class P {
  P(this.t, this.kind, this.id);
  final WidgetTester t;
  final PointerDeviceKind kind;
  final int id;
  Offset _last = Offset.zero;

  Offset _abs(Offset p) => t.getTopLeft(find.byType(SketchCanvas)) + p;
  Duration get _now => Duration(milliseconds: _stamp += 10);

  void down(Offset p) {
    _last = p;
    final pressure = kind == PointerDeviceKind.stylus ? 0.5 : 0.0;
    t.binding
        .handlePointerEvent(PointerDownEvent(pointer: id, kind: kind, position: _abs(p), pressure: pressure, pressureMin: 0, pressureMax: 1, timeStamp: _now));
  }

  void move(Offset p) {
    _last = p;
    final pressure = kind == PointerDeviceKind.stylus ? 0.5 : 0.0;
    t.binding
        .handlePointerEvent(PointerMoveEvent(pointer: id, kind: kind, position: _abs(p), pressure: pressure, pressureMin: 0, pressureMax: 1, timeStamp: _now));
  }

  void up() => t.binding.handlePointerEvent(PointerUpEvent(pointer: id, kind: kind, position: _abs(_last), timeStamp: _now));

  void tap(Offset p) {
    down(p);
    up();
  }

  void drag(Offset from, Offset to, {int steps = 8}) {
    down(from);
    for (var i = 1; i <= steps; i++) {
      move(Offset.lerp(from, to, i / steps)!);
    }
    up();
  }
}

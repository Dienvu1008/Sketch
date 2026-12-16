import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sketch_engine/sketch_engine.dart' as se;
import 'package:sketch_flutter/sketch_flutter.dart';

import 'font_support.dart';

/// S4-2 text boxes and sticky notes through the real widget tree: creation, typing, multi-line input, commit rules,
/// one undo step per editing session, styles, resizing with auto height, keyboard routing while typing, save and
/// reopen through SKCH, and the rotation handle staying reachable. Synthetic events and the bundled font, Windows test
/// runner only.
void main() {
  setUpAll(loadBundledFonts);
  late SketchEditorController c;

  Future<void> pumpEditor(WidgetTester t, {EditorMode mode = EditorMode.whiteboard}) async {
    c = SketchEditorController(useProxy: false, mode: mode);
    await t.binding.setSurfaceSize(const Size(1000, 700));
    await t.pumpWidget(MaterialApp(home: Scaffold(body: Column(children: [SketchToolbar(controller: c), Expanded(child: SketchCanvas(controller: c))]))));
    await t.pump();
    c.setView(const se.ViewTransform());
  }

  tearDown(() => c.dispose());

  Offset origin(WidgetTester t) => t.getTopLeft(find.byType(SketchCanvas));
  int stamp = 0;
  void tap(WidgetTester t, int id, Offset at, {PointerDeviceKind kind = PointerDeviceKind.mouse, Offset? to}) {
    final o = origin(t);
    t.binding.handlePointerEvent(PointerDownEvent(pointer: id, kind: kind, position: o + at, timeStamp: Duration(milliseconds: stamp += 10)));
    if (to != null) {
      for (var i = 1; i <= 6; i++) {
        t.binding.handlePointerEvent(
            PointerMoveEvent(pointer: id, kind: kind, position: o + Offset.lerp(at, to, i / 6)!, timeStamp: Duration(milliseconds: stamp += 8)));
      }
    }
    t.binding.handlePointerEvent(PointerUpEvent(pointer: id, kind: kind, position: o + (to ?? at), timeStamp: Duration(milliseconds: stamp += 8)));
  }

  Future<void> type(WidgetTester t, String s) async {
    await t.pump();
    await t.enterText(find.byType(TextField), s);
    await t.pump();
  }

  Future<void> key(WidgetTester t, LogicalKeyboardKey k, {bool ctrl = false}) async {
    if (ctrl) await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(k);
    if (ctrl) await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.pump();
  }

  List<se.TextElement> texts() => c.scene.elements.values.whereType<se.TextElement>().toList();
  List<se.StickyNoteElement> notes() => c.scene.elements.values.whereType<se.StickyNoteElement>().toList();

  void load(List<se.Element> els) {
    c.load(SketchEditorController.newDocument().copyWith(
        scene: se.Scene(layers: [
      se.Layer(id: 'L', elementIds: [for (final e in els) e.id])
    ], elements: {
      for (final e in els) e.id: e
    })));
    c.setView(const se.ViewTransform());
  }

  group('text boxes', () {
    testWidgets('tap with the text tool, type, Escape: one text box, one undo step; nothing is in history while typing', (t) async {
      await pumpEditor(t);
      c.tool = SketchTool.text;
      tap(t, 1, const Offset(200, 150));
      await t.pump();
      expect(c.isEditingText, isTrue);
      expect(find.byType(TextField), findsOneWidget);
      await type(t, 'Xin chào thế giới');
      expect(texts(), isEmpty, reason: 'the preview is not committed');
      expect(c.committedScene.elements.values.whereType<se.TextElement>().single.text, 'Xin chào thế giới');
      expect(c.canUndo, isFalse, reason: 'history is closed while a field is open');
      await key(t, LogicalKeyboardKey.escape);
      expect(c.isEditingText, isFalse);
      final e = texts().single;
      expect(e.text, 'Xin chào thế giới');
      expect(e.autoHeight, isTrue);
      expect((e.fontSize, e.fontWeight, e.padding), (20, 400, 4));
      expect(e.frame.x, 200);
      expect(c.selection, {e.id});
      c.undo();
      expect(texts(), isEmpty);
      c.redo();
      expect(texts().single.text, 'Xin chào thế giới');
    });

    testWidgets('an empty new text box is discarded; editing an existing box down to nothing removes it (undoable)', (t) async {
      await pumpEditor(t);
      c.tool = SketchTool.text;
      tap(t, 1, const Offset(200, 150));
      await t.pump();
      await key(t, LogicalKeyboardKey.escape);
      expect(texts(), isEmpty);
      expect(c.canUndo, isFalse, reason: 'nothing was added to history');

      load([const se.TextElement(id: 'a', text: 'Bỏ đi', width: 200, height: 40, frame: se.Frame(100, 100))]);
      expect(c.beginTextEdit('a'), isTrue);
      await type(t, '   ');
      c.commitTextEdit();
      expect(texts(), isEmpty);
      c.undo();
      expect(texts().single.text, 'Bỏ đi');
    });

    testWidgets('multi-line input grows an auto-height box by whole lines; Enter in the field is a new line', (t) async {
      await pumpEditor(t);
      c.tool = SketchTool.text;
      tap(t, 1, const Offset(100, 100));
      await type(t, 'một\nhai\nba');
      c.commitTextEdit();
      final e = texts().single;
      expect(e.height, closeTo(3 * 20 * 1.25 + 8, 1e-6));
    });

    testWidgets('double tap with the select tool edits; the session is one Replace step; click outside commits without drawing', (t) async {
      await pumpEditor(t);
      load([const se.TextElement(id: 'a', text: 'Cũ', width: 200, height: 40, autoHeight: true, padding: 4, frame: se.Frame(100, 100))]);
      c.tool = SketchTool.select;
      tap(t, 1, const Offset(150, 120));
      tap(t, 2, const Offset(151, 121));
      await t.pump();
      expect(c.isEditingText, isTrue);
      await type(t, 'Mới hơn');
      // Pen tool: a press outside the box ends the edit and is swallowed, so no stroke is drawn.
      tap(t, 3, const Offset(600, 500), to: const Offset(700, 560));
      await t.pump();
      expect(c.isEditingText, isFalse);
      expect(c.scene.elements.length, 1, reason: 'the press that ended the edit did not draw or select');
      expect(texts().single.text, 'Mới hơn');
      c.undo();
      expect(texts().single.text, 'Cũ');
    });

    testWidgets('keys go to the field while typing: Delete and Ctrl+Z do not touch the scene; Enter on a selection starts editing', (t) async {
      await pumpEditor(t);
      load([
        const se.TextElement(id: 'a', text: 'abc', width: 200, height: 40, frame: se.Frame(100, 100)),
        se.ShapeElement(id: 's', kind: se.ShapeKind.rectangle, width: 50, height: 50, stroke: 0xFF000000, frame: const se.Frame(400, 100))
      ]);
      c.select(['a']);
      await key(t, LogicalKeyboardKey.enter);
      expect(c.isEditingText, isTrue);
      await key(t, LogicalKeyboardKey.delete);
      await key(t, LogicalKeyboardKey.keyZ, ctrl: true);
      expect(c.scene.elements.length, 2);
      await key(t, LogicalKeyboardKey.keyB, ctrl: true);
      expect((c.editingElement! as se.TextElement).fontWeight, 700, reason: 'Ctrl+B applies to the edited text');
      await key(t, LogicalKeyboardKey.escape);
      expect((c.scene.element('a')! as se.TextElement).fontWeight, 700);
      await key(t, LogicalKeyboardKey.keyT);
      expect(c.tool, SketchTool.text);
      await key(t, LogicalKeyboardKey.keyN);
      expect(c.tool, SketchTool.sticky);
    });

    testWidgets('the text field sits on the element text area at zoom 2 (padding included)', (t) async {
      await pumpEditor(t);
      load([const se.TextElement(id: 'a', text: 'x', width: 200, height: 40, padding: 6, frame: se.Frame(100, 50))]);
      c.setView(const se.ViewTransform(scale: 2, ox: 10, oy: 20));
      c.beginTextEdit('a');
      await t.pump();
      await t.pump();
      final box = t.renderObject<RenderBox>(find.byKey(const ValueKey('sketch-text-field')));
      final topLeft = box.localToGlobal(Offset.zero) - origin(t);
      expect(topLeft.dx, closeTo(10 + (100 + 6) * 2, 1e-6));
      expect(topLeft.dy, closeTo(20 + (50 + 6) * 2, 1e-6));
      expect(box.size.width, closeTo(200 - 12, 1e-6), reason: 'local width; the transform scales it');
    });

    testWidgets('style commands: on a selection one undo step; on an edit, part of the session; defaults follow', (t) async {
      await pumpEditor(t);
      load([
        const se.TextElement(id: 'a', text: 'Một hai ba bốn năm sáu', width: 120, height: 40, autoHeight: true, frame: se.Frame(100, 100)),
        const se.StickyNoteElement(id: 'n', text: 'x', frame: se.Frame(400, 100))
      ]);
      c.select(['a', 'n']);
      c.setTextStyle(fontSize: 32, align: se.TextAlignment.center, color: 0xFFB3261E);
      final a = c.scene.element('a')! as se.TextElement, n = c.scene.element('n')! as se.StickyNoteElement;
      expect((a.fontSize, a.align, a.color), (32, se.TextAlignment.center, 0xFFB3261E));
      expect((n.fontSize, n.textColor), (32, 0xFFB3261E));
      expect(a.height, closeTo(SketchEditorController.fitTextHeight(a), 1e-9), reason: 'auto height refits after a style change');
      expect(c.textSettings.fontSize, 32);
      c.setStickyColor(0xFFB5E3FF);
      expect((c.scene.element('n')! as se.StickyNoteElement).color, 0xFFB5E3FF);
      c.undo();
      c.undo();
      expect((c.scene.element('a')! as se.TextElement).fontSize, 20);
    });
  });

  group('sticky notes', () {
    testWidgets('tap with the sticky tool creates a centred note, kept even if empty; text survives SKCH save and reopen', (t) async {
      await pumpEditor(t);
      c.tool = SketchTool.sticky;
      tap(t, 1, const Offset(300, 300));
      await t.pump();
      c.commitTextEdit();
      final empty = notes().single;
      expect((empty.frame.x, empty.frame.y, empty.width), (200, 200, 200));
      expect(empty.padding, 12);
      c.beginTextEdit(empty.id);
      await type(t, 'Họp nhóm thứ Hai\n• chuẩn bị tài liệu 📄');
      await key(t, LogicalKeyboardKey.escape);
      final reopened = se.decodeDocumentBinary(c.encode());
      final n = reopened.scene.element(empty.id)! as se.StickyNoteElement;
      expect(n.text, 'Họp nhóm thứ Hai\n• chuẩn bị tài liệu 📄');
      expect(n.color, c.textSettings.stickyColor);
    });

    testWidgets('a note whose text does not fit is clipped, kept, and flagged', (t) async {
      await pumpEditor(t);
      load([se.StickyNoteElement(id: 'n', text: List.filled(60, 'chữ').join(' '), width: 120, height: 120, frame: const se.Frame(100, 100))]);
      expect(SketchEditorController.textOverflows(c.scene.element('n')!), isTrue);
      expect(SketchEditorController.textOverflows(const se.StickyNoteElement(id: 'm', text: 'ngắn')), isFalse);
    });
  });

  group('transforming text', () {
    testWidgets('narrowing an auto-height box re-wraps and grows it; a vertical handle fixes the height; Shift corner scales the type', (t) async {
      await pumpEditor(t);
      const text = 'Ý tưởng cho buổi họp: sắp xếp lại bảng công việc theo mức ưu tiên';
      final e0 = const se.TextElement(id: 'a', text: text, width: 400, height: 40, autoHeight: true, padding: 4, frame: se.Frame(100, 100));
      load([e0.copyWith(height: SketchEditorController.fitTextHeight(e0))]);
      c.tool = SketchTool.select;
      c.select(['a']);
      final h0 = (c.scene.element('a')! as se.TextElement).height;
      final rm = c.selectionFrame!.pointAt(1, 0);
      tap(t, 1, Offset(rm.$1, rm.$2), to: Offset(rm.$1 - 250, rm.$2));
      await t.pump();
      var e = c.scene.element('a')! as se.TextElement;
      expect(e.width, closeTo(150, 1e-6));
      expect(e.height, greaterThan(h0 + 20), reason: 'more lines');
      expect(e.height, closeTo(SketchEditorController.fitTextHeight(e), 1e-9));
      expect(e.fontSize, 20, reason: 'a width change does not scale the font');

      final bm = c.selectionFrame!.pointAt(0, 1);
      tap(t, 2, Offset(bm.$1, bm.$2), to: Offset(bm.$1, bm.$2 + 60));
      await t.pump();
      e = c.scene.element('a')! as se.TextElement;
      expect(e.autoHeight, isFalse);

      final br = c.selectionFrame!.pointAt(1, 1);
      await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      tap(t, 3, Offset(br.$1, br.$2), to: Offset(br.$1 + e.width, br.$2));
      await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await t.pump();
      final big = c.scene.element('a')! as se.TextElement;
      expect(big.fontSize, closeTo(40, 1e-6));
      expect(big.padding, closeTo(8, 1e-6));
    });

    testWidgets('the rotation handle stays inside the view when the selection touches the top edge, and it works', (t) async {
      await pumpEditor(t);
      load([se.ShapeElement(id: 's', kind: se.ShapeKind.rectangle, width: 200, height: 100, fill: 0xFF8AB4F8, frame: const se.Frame(300, 2))]);
      c.tool = SketchTool.select;
      c.select(['s']);
      final f = c.selectionFrame!;
      final (ax, ay) = f.rotationHandleScreen(c.view);
      expect(ay, lessThan(0), reason: 'above the top edge would be off screen');
      final (rx, ry) = f.rotationHandleScreen(c.view, viewport: c.viewport);
      expect(ry, greaterThan(0));
      expect(ry, lessThan(c.viewport.height));
      expect(f.hitHandle(c.view, rx, ry, viewport: c.viewport)?.isRotation, isTrue);
      final centre = Offset(400, 52);
      final start = Offset(rx, ry);
      final r = (start - centre).distance;
      final a0 = math.atan2(start.dy - centre.dy, start.dx - centre.dx);
      final o = origin(t);
      t.binding
          .handlePointerEvent(PointerDownEvent(pointer: 9, kind: PointerDeviceKind.mouse, position: o + start, timeStamp: Duration(milliseconds: stamp += 10)));
      for (var i = 1; i <= 8; i++) {
        t.binding.handlePointerEvent(PointerMoveEvent(
            pointer: 9,
            kind: PointerDeviceKind.mouse,
            position: o + centre + Offset.fromDirection(a0 + math.pi / 4 * i / 8, r),
            timeStamp: Duration(milliseconds: stamp += 8)));
      }
      t.binding.handlePointerEvent(PointerUpEvent(
          pointer: 9,
          kind: PointerDeviceKind.mouse,
          position: o + centre + Offset.fromDirection(a0 + math.pi / 4, r),
          timeStamp: Duration(milliseconds: stamp += 8)));
      await t.pump();
      expect(c.scene.element('s')!.frame.rotation, closeTo(math.pi / 4, 1e-6));
    });
  });

  testWidgets('toolbar: every menu opens without duplicate keys; text controls appear for text', (t) async {
    await pumpEditor(t);
    load([const se.TextElement(id: 'a', text: 'abc', width: 200, height: 40, frame: se.Frame(100, 100))]);
    c.shape = c.shape.copyWith(kind: se.ShapeKind.polygon);
    c.select(['a']);
    await t.pump();
    for (final k in ['tool-shape', 'shape-fill', 'polygon-sides', 'text-size', 'text-align', 'sticky-color', 'z-order']) {
      await t.ensureVisible(find.byKey(ValueKey(k)));
      await t.pumpAndSettle();
      await t.tap(find.byKey(ValueKey(k)));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull, reason: k);
      await t.tapAt(const Offset(5, 690));
      await t.pumpAndSettle();
    }
    expect(find.byKey(const ValueKey('text-size-label')), findsOneWidget);
    await t.ensureVisible(find.byKey(const ValueKey('text-bold')));
    await t.tap(find.byKey(const ValueKey('text-bold')));
    await t.pumpAndSettle();
    expect((c.scene.element('a')! as se.TextElement).fontWeight, 700);
  });
}

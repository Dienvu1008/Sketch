import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sketch_engine/sketch_engine.dart' as se;
import 'package:sketch_flutter/sketch_flutter.dart';

import 'font_support.dart';

/// A soft keyboard shrinks the canvas (the Scaffold resizes its body by the bottom inset). The cache must survive that
/// size change, the edited text must stay visible, and the field's text, selection and composing state must be kept.
/// The keyboard is simulated with view insets on the Windows test runner; real Android behavior is unverified.
void main() {
  setUpAll(loadBundledFonts);
  late SketchEditorController c;

  se.Scene scene() {
    final els = <se.Element>[
      for (var i = 0; i < 40; i++)
        se.ShapeElement(id: 'r$i', kind: se.ShapeKind.rectangle, width: 90, height: 60, fill: [0x80B3261E, 0x801E5AA8, 0x80188038][i % 3], frame: se.Frame(20.0 + (i % 8) * 100, 20.0 + (i ~/ 8) * 120)),
      const se.StickyNoteElement(id: 'note', text: 'Ghi chú ở cuối màn hình', width: 220, height: 120, frame: se.Frame(300, 520)),
    ];
    return se.Scene(layers: [se.Layer(id: 'L', elementIds: [for (final e in els) e.id])], elements: {for (final e in els) e.id: e});
  }

  Future<void> pumpEditor(WidgetTester t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(900, 700);
    addTearDown(t.view.reset);
    c = SketchEditorController(mode: EditorMode.whiteboard, proxyConfig: const ProxyConfig(minElements: 1, overscan: 0));
    addTearDown(c.dispose);
    await t.pumpWidget(MaterialApp(home: Scaffold(body: SketchCanvas(controller: c))));
    await t.pump();
    c.load(SketchEditorController.newDocument().copyWith(scene: scene()));
    c.setView(const se.ViewTransform());
    c.tool = SketchTool.select;
    await t.runAsync(c.captureNow);
  }

  Future<void> keyboard(WidgetTester t, double bottom) async {
    t.view.viewInsets = FakeViewPadding(bottom: bottom);
    await t.pump();
  }

  Future<Uint8List> pixels(WidgetTester t, void Function(ui.Canvas) draw) async => (await t.runAsync(() async {
        final size = c.viewport;
        final rec = ui.PictureRecorder();
        draw(ui.Canvas(rec));
        final img = await rec.endRecording().toImage(size.width.toInt(), size.height.toInt());
        final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
        img.dispose();
        return bd!.buffer.asUint8List();
      }))!;

  testWidgets('keyboard open: the canvas shrinks, nothing is recaptured, frames still come from the cache and match vectors', (t) async {
    await pumpEditor(t);
    final captures = c.cache.captures;
    expect(c.viewport, const Size(900, 700));
    await keyboard(t, 300);
    expect(c.viewport, const Size(900, 400));
    expect(c.cache.hasImage, isTrue, reason: 'a size change alone does not invalidate');
    expect(c.shouldServeProxy(), isTrue);
    expect(c.cacheUpToDate, isTrue, reason: 'the bitmaps cover the smaller viewport, so no capture is scheduled');
    final viaCache = await pixels(t, (cv) => CommittedLayerPainter(c).paint(cv, c.viewport));
    final viaVector = await pixels(t, (cv) {
      cv.drawRect(Offset.zero & c.viewport, Paint()..color = const Color(0xFFFFFFFF));
      se.walkScene(c.scene, FlutterRenderSink(cv, c.view));
    });
    var mx = 0;
    for (var i = 0; i < viaCache.length; i++) {
      mx = math.max(mx, (viaCache[i] - viaVector[i]).abs());
    }
    expect(mx, lessThanOrEqualTo(4));
    await keyboard(t, 0);
    expect(c.shouldServeProxy(), isTrue, reason: 'back to the captured size');
    expect(c.cache.captures, captures);
    await t.runAsync(c.captureNow);
    expect(c.cache.captures, captures, reason: 'nothing to do: the cache is up to date');
  });

  testWidgets('a viewport larger than the bitmaps is not served (no blank strip) and is recaptured; a new pixel ratio invalidates', (t) async {
    await pumpEditor(t);
    t.view.physicalSize = const Size(900, 900);
    await t.pump();
    expect(c.shouldServeProxy(), isFalse, reason: 'the bitmaps do not cover the bottom 200 px');
    await t.runAsync(c.captureNow);
    expect(c.shouldServeProxy(), isTrue);
    t.view.devicePixelRatio = 2;
    await t.pump();
    expect(c.cache.hasImage, isFalse);
    await t.runAsync(c.captureNow);
  });

  testWidgets('editing a note near the bottom: opening the keyboard pans it into view; text, selection and composing survive; cycles cost no capture', (t) async {
    await pumpEditor(t);
    c.beginTextEdit('note');
    await t.pump();
    await t.pump();
    await t.runAsync(c.captureNow); // the note is selected: it becomes the live range (250 ms after selection in real time)
    final field = find.byType(EditableText);
    final state = t.state<EditableTextState>(field);
    // A composing (IME) value: "Tiếng Việ" with the last two characters still being composed, caret at the end.
    const composing = TextEditingValue(text: 'Tiếng Việ', selection: TextSelection.collapsed(offset: 9), composing: TextRange(start: 7, end: 9));
    state.updateEditingValue(composing);
    await t.pump();
    final captures = c.cache.captures;
    for (var cycle = 0; cycle < 5; cycle++) {
      await keyboard(t, 320);
      final b = c.committedScene.documentBounds('note')!;
      final (_, bottom) = c.view.toScreen(b.left, b.bottom);
      expect(bottom, lessThanOrEqualTo(c.viewport.height - 16 + 1e-9), reason: 'cycle $cycle: the note is above the keyboard');
      expect(state.textEditingValue, composing, reason: 'cycle $cycle: text, selection and composing range unchanged');
      expect(c.isEditingText, isTrue);
      // The field follows the element: its top-left is the note's text area on screen.
      final box = t.renderObject<RenderBox>(find.byKey(const ValueKey('sketch-text-field')));
      final run = c.editingRun!;
      final (sx, sy) = c.view.toScreen(300 + run.dx + run.padding, 520 + run.dy + run.padding);
      final tl = box.localToGlobal(Offset.zero) - t.getTopLeft(find.byType(SketchCanvas));
      expect((tl.dx - sx).abs() < 1e-6 && (tl.dy - sy).abs() < 1e-6, isTrue, reason: 'cycle $cycle');
      expect(c.shouldServeProxy(), isTrue);
      await keyboard(t, 0);
      expect(state.textEditingValue, composing);
    }
    expect(c.cache.captures, captures, reason: 'opening and closing the keyboard five times needs no capture');
    // Composition finishes; the session commits as one step with the composed text.
    state.updateEditingValue(const TextEditingValue(text: 'Tiếng Việt', selection: TextSelection.collapsed(offset: 10)));
    await t.pump();
    c.commitTextEdit();
    expect((c.scene.element('note')! as se.StickyNoteElement).text, 'Tiếng Việt');
    c.undo();
    expect((c.scene.element('note')! as se.StickyNoteElement).text, 'Ghi chú ở cuối màn hình');
    await t.runAsync(c.captureNow);
  });

  testWidgets('multi-line typing above the keyboard: the view follows the growing box so the caret line stays visible', (t) async {
    await pumpEditor(t);
    await keyboard(t, 300);
    c.load(SketchEditorController.newDocument().copyWith(scene: scene()));
    c.setView(const se.ViewTransform());
    c.tool = SketchTool.text;
    c.startNewText(100, 330, width: 200);
    await t.pump();
    await t.pump();
    final state = t.state<EditableTextState>(find.byType(EditableText));
    var text = '';
    for (var i = 1; i <= 6; i++) {
      text += '${i == 1 ? '' : '\n'}dòng $i';
      state.updateEditingValue(TextEditingValue(text: text, selection: TextSelection.collapsed(offset: text.length)));
      await t.pump();
      final b = c.committedScene.documentBounds(c.editingElement!.id)!;
      final (_, bottom) = c.view.toScreen(b.left, b.bottom);
      expect(bottom, lessThanOrEqualTo(c.viewport.height - 16 + 1e-9), reason: 'line $i');
    }
    // Moving the cursor and selecting inside the field does not touch the canvas.
    final view = c.view;
    state.updateEditingValue(TextEditingValue(text: text, selection: const TextSelection(baseOffset: 0, extentOffset: 6)));
    await t.pump();
    expect(identical(c.view, view) || c.view.oy == view.oy, isTrue);
    c.commitTextEdit();
    expect((c.scene.elements.values.whereType<se.TextElement>().single).text.split('\n').length, 6);
    await t.runAsync(c.captureNow);
  });
}

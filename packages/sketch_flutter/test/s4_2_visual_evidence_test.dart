import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sketch_engine/sketch_engine.dart' as se;
import 'package:sketch_flutter/sketch_flutter.dart';

import 'font_support.dart';

/// Writes review images for S4-2 (not assertions about looks), with the bundled Noto Sans:
/// - `s4-2-text-and-notes.png`: text boxes (weights, italic, alignments, Vietnamese, rotated, background), sticky
///   notes with and without titles, and a selected note whose text overflows (marker below it);
/// - `s4-2-editing.png`: the editor widget during an editing session (the field over a rotated sticky note, caret
///   visible), captured from the widget tree.
void main() {
  setUpAll(loadBundledFonts);

  se.Scene scene() {
    final els = <se.Element>[
      const se.TextElement(
          id: 'h', text: 'Bảng trắng — Whiteboard', fontSize: 30, fontWeight: 700, width: 520, height: 46, padding: 4, frame: se.Frame(30, 20)),
      const se.TextElement(
          id: 'p',
          text: 'Tiếng Việt có đủ dấu: ă â đ ê ô ơ ư, thanh huyền, sắc, hỏi, ngã, nặng.\nDòng mới sau một dấu xuống dòng.',
          fontSize: 16,
          width: 300,
          height: 90,
          padding: 4,
          frame: se.Frame(30, 80)),
      const se.TextElement(
          id: 'c',
          text: 'Căn giữa\nCentered',
          fontSize: 18,
          align: se.TextAlignment.center,
          width: 160,
          height: 56,
          padding: 4,
          background: 0x22188038,
          frame: se.Frame(360, 80)),
      const se.TextElement(
          id: 'r',
          text: 'Căn phải\nRight',
          fontSize: 18,
          italic: true,
          align: se.TextAlignment.end,
          width: 160,
          height: 56,
          padding: 4,
          frame: se.Frame(360, 150)),
      se.TextElement(
          id: 'rot',
          text: 'Xoay 12°',
          fontSize: 22,
          fontWeight: 700,
          color: 0xFFB3261E,
          width: 150,
          height: 34,
          padding: 4,
          frame: se.Frame(560, 40, 12 * math.pi / 180)),
      const se.StickyNoteElement(
          id: 'n1',
          title: 'Việc cần làm',
          text: '• Chuẩn bị tài liệu\n• Gọi cho nhóm\n• Đặt phòng họp',
          width: 180,
          height: 170,
          fontSize: 15,
          frame: se.Frame(30, 200)),
      const se.StickyNoteElement(
          id: 'n2',
          text: 'Ý tưởng: dùng ghi chú dán để gom nhóm công việc',
          color: 0xFFB5E3FF,
          width: 170,
          height: 150,
          fontSize: 18,
          frame: se.Frame(230, 220, -0.05)),
      se.StickyNoteElement(
          id: 'n3', title: 'Quá dài', text: List.filled(30, 'nội dung').join(' '), color: 0xFFFFC1CC, width: 150, height: 130, frame: const se.Frame(430, 230)),
      const se.StickyNoteElement(id: 'n4', text: 'Mixed 漢字 😀 Ελληνικά', color: 0xFFC8F2C2, width: 150, height: 90, fontSize: 16, frame: se.Frame(620, 230)),
      se.ShapeElement(id: 'arrow', kind: se.ShapeKind.arrow, points: const [0, 0, 60, 30], stroke: 0xFF5F6368, strokeWidth: 2, frame: const se.Frame(200, 300)),
    ];
    return se.Scene(layers: [
      se.Layer(id: 'L', elementIds: [for (final e in els) e.id])
    ], elements: {
      for (final e in els) e.id: e
    });
  }

  Future<void> save(String name, List<int> png) async {
    final dir = Directory('../../docs/sketch/results')..createSync(recursive: true);
    File('${dir.path}/$name').writeAsBytesSync(png);
  }

  testWidgets('write S4-2 text and notes image', (t) async {
    const size = ui.Size(800, 400);
    final c = SketchEditorController(useProxy: false, mode: EditorMode.whiteboard);
    c.load(SketchEditorController.newDocument().copyWith(scene: scene()));
    c.setViewport(size, 2);
    c.setView(const se.ViewTransform());
    c.select(['n3']);
    final png = await t.runAsync(() async {
      final rec = ui.PictureRecorder();
      final canvas = ui.Canvas(rec)..scale(2);
      CommittedLayerPainter(c).paint(canvas, size);
      OverlayPainter(c).paint(canvas, size);
      final img = await rec.endRecording().toImage(1600, 800);
      final bd = await img.toByteData(format: ui.ImageByteFormat.png);
      img.dispose();
      return bd!.buffer.asUint8List();
    });
    c.dispose();
    await save('s4-2-text-and-notes.png', png!);
    expect(png.length, greaterThan(1000));
  });

  testWidgets('write S4-2 editing session image', (t) async {
    t.view.devicePixelRatio = 2;
    addTearDown(t.view.resetDevicePixelRatio);
    await t.binding.setSurfaceSize(const Size(800, 460));
    final c = SketchEditorController(useProxy: false, mode: EditorMode.whiteboard);
    addTearDown(c.dispose);
    final key = GlobalKey();
    await t.pumpWidget(MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(body: RepaintBoundary(key: key, child: Column(children: [SketchToolbar(controller: c), Expanded(child: SketchCanvas(controller: c))]))),
    ));
    await t.pump();
    c.load(SketchEditorController.newDocument().copyWith(scene: scene()));
    c.setView(const se.ViewTransform(scale: 1.2, ox: 0, oy: -150));
    c.beginTextEdit('n2');
    await t.pump();
    await t.pump();
    await t.enterText(find.byType(TextField), 'Ý tưởng: dùng ghi chú dán để gom nhóm công việc\nđang gõ thêm');
    await t.pump();
    final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final png = await t.runAsync(() async {
      final img = await boundary.toImage(pixelRatio: 2);
      final bd = await img.toByteData(format: ui.ImageByteFormat.png);
      img.dispose();
      return bd!.buffer.asUint8List();
    });
    c.commitTextEdit();
    await save('s4-2-editing.png', png!);
    expect(png.length, greaterThan(1000));
  });
}

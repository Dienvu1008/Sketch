import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:sketch_engine/sketch_engine.dart' as se;
import 'package:sketch_flutter/sketch_flutter.dart';

import 'font_support.dart';

/// Writes review images for S4-3 (not assertions about looks), with the editor's own painters at pixel ratio 2:
/// - `s4-3-images-and-frames.png`: two frames with titles and members, decoded images (one translucent, one rotated),
///   a missing and a damaged image with their labelled placeholders, and a selected frame (no rotation handle);
/// - `s4-3-image-selected.png`: a selected image with its handles.
void main() {
  setUpAll(loadBundledFonts);

  Future<Uint8List> picture(int w, int h, int seed) async {
    final rng = math.Random(seed);
    final rec = ui.PictureRecorder();
    final cv = ui.Canvas(rec);
    cv.drawRect(ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
        ui.Paint()..shader = ui.Gradient.linear(ui.Offset.zero, ui.Offset(w.toDouble(), h.toDouble()), [ui.Color(0xFF000000 | rng.nextInt(0xFFFFFF)), const ui.Color(0xFFFFFFFF)]));
    for (var i = 0; i < 25; i++) {
      cv.drawCircle(ui.Offset(rng.nextDouble() * w, rng.nextDouble() * h), 8 + rng.nextDouble() * w / 6, ui.Paint()..color = ui.Color(0x99000000 | rng.nextInt(0xFFFFFF)));
    }
    final img = await rec.endRecording().toImage(w, h);
    final bd = await img.toByteData(format: ui.ImageByteFormat.png);
    img.dispose();
    return bd!.buffer.asUint8List();
  }

  testWidgets('write S4-3 images and frames review images', (t) async {
    const size = ui.Size(820, 460);
    final pics = (await t.runAsync(() async => [await picture(640, 420, 1), await picture(400, 400, 2), await picture(300, 200, 3)]))!;
    final a = [for (final p in pics) se.importImage(p).asset!];
    final damaged = se.StoredAsset(a[2].ref, Uint8List.fromList(pics[2])..[200] ^= 0xFF, se.AssetStatus.damaged, problem: 'content hash mismatch');
    final store = se.AssetStore.empty.put(a[0]).put(a[1]).put(damaged);
    const missing = se.AssetRef('sha256:00000000000000000000000000000000000000000000000000000000deadbeef', 'image/jpeg', 800, 600, byteLength: 120000);
    final els = <se.Element>[
      se.ImageElement(id: 'photo', asset: a[0].ref, width: 240, height: 157.5, frame: const se.Frame(50, 60)),
      se.ImageElement(id: 'square', asset: a[1].ref, width: 120, height: 120, opacity: 0.6, frame: const se.Frame(230, 150, -0.12)),
      const se.TextElement(id: 'cap', text: 'Ảnh chụp buổi họp (hình vuông mờ 60 %, xoay)', fontSize: 13, width: 300, height: 22, frame: se.Frame(50, 280)),
      se.ImageElement(id: 'lost', asset: missing, width: 150, height: 112.5, frame: const se.Frame(470, 70)),
      se.ImageElement(id: 'broken', asset: a[2].ref, width: 150, height: 100, frame: const se.Frame(640, 70)),
      const se.StickyNoteElement(id: 'note', text: 'Ảnh thiếu và ảnh hỏng vẫn được giữ lại, có nhãn rõ ràng', width: 300, height: 110, fontSize: 15, frame: se.Frame(480, 260)),
    ];
    var scene = se.Scene(layers: [se.Layer(id: 'L', elementIds: [for (final e in els) e.id])], elements: {for (final e in els) e.id: e});
    scene = se.Frames.createFromSelection(scene, 'f1', ['photo', 'square', 'cap'], 'L', title: 'Khung 1: Ảnh', background: 0x0F1E5AA8).apply(scene).scene;
    scene = se.Frames.createFromSelection(scene, 'f2', ['lost', 'broken', 'note'], 'L', title: 'Khung 2: Kiểm tra', background: 0x10B3261E).apply(scene).scene;

    Future<void> write(String name, List<String> selection) async {
      final c = SketchEditorController(useProxy: false, mode: EditorMode.whiteboard);
      c.load(SketchEditorController.newDocument().copyWith(scene: scene, assets: store));
      c.setViewport(size, 2);
      c.setView(const se.ViewTransform());
      await t.runAsync(() => c.images.preload([a[0].ref.id, a[1].ref.id]));
      c.select(selection);
      final png = await t.runAsync(() async {
        final rec = ui.PictureRecorder();
        final canvas = ui.Canvas(rec)..scale(2);
        CommittedLayerPainter(c).paint(canvas, size);
        OverlayPainter(c).paint(canvas, size);
        final img = await rec.endRecording().toImage(1640, 920);
        final bd = await img.toByteData(format: ui.ImageByteFormat.png);
        img.dispose();
        return bd!.buffer.asUint8List();
      });
      c.dispose();
      final dir = Directory('../../docs/sketch/results')..createSync(recursive: true);
      File('${dir.path}/$name').writeAsBytesSync(png!);
      expect(png.length, greaterThan(1000));
    }

    await write('s4-3-images-and-frames.png', ['f2']);
    await write('s4-3-image-selected.png', ['photo']);
  });
}

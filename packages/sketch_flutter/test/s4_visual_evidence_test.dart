import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:sketch_engine/sketch_engine.dart' as se;
import 'package:sketch_flutter/sketch_flutter.dart';

/// Writes review images for S4-1 (not assertions about looks): every shape kind with outline and fill variants, and the
/// selection frame with handles for a rotated single element and for a multi-selection. Drawn with the editor's own
/// committed-layer and overlay painters at device pixel ratio 2.
void main() {
  const size = ui.Size(820, 420);

  se.Scene scene() {
    final els = <se.Element>[];
    var x = 30.0;
    final kinds = [
      se.ShapeKind.rectangle,
      se.ShapeKind.roundedRectangle,
      se.ShapeKind.ellipse,
      se.ShapeKind.triangle,
      se.ShapeKind.polygon,
      se.ShapeKind.line,
      se.ShapeKind.arrow
    ];
    for (final k in kinds) {
      for (final (row, fill) in [(0, null), (1, 0x331E5AA8), (2, 0xFF1E5AA8)]) {
        if ((k == se.ShapeKind.line || k == se.ShapeKind.arrow) && row > 0) {
          continue;
        }
        els.add(se.shapeFromDrag('${k.name}-$row', k, x, 30 + row * 110.0, x + 90, 30 + row * 110.0 + 70,
            fill: fill, stroke: 0xFF1B1B1B, strokeWidth: 2, polygonSides: 6));
      }
      x += 110;
    }
    final rotated = se.ShapeElement(
        id: 'rot',
        kind: se.ShapeKind.roundedRectangle,
        width: 110,
        height: 60,
        cornerRadius: 12,
        fill: 0xFFFFE08A,
        stroke: 0xFFB3261E,
        strokeWidth: 3,
        frame: se.Frame(620, 250, math.pi / 9));
    els.add(rotated);
    return se.Scene(layers: [
      se.Layer(id: 'L', elementIds: [for (final e in els) e.id])
    ], elements: {
      for (final e in els) e.id: e
    });
  }

  Future<void> write(WidgetTester t, String name, List<String> selection) async {
    final c = SketchEditorController(useProxy: false, mode: EditorMode.whiteboard);
    c.load(SketchEditorController.newDocument().copyWith(scene: scene()));
    c.setViewport(size, 2);
    c.setView(const se.ViewTransform());
    c.select(selection);
    final png = await t.runAsync(() async {
      final rec = ui.PictureRecorder();
      final canvas = ui.Canvas(rec)..scale(2);
      CommittedLayerPainter(c).paint(canvas, size);
      OverlayPainter(c).paint(canvas, size);
      final img = await rec.endRecording().toImage((size.width * 2).toInt(), (size.height * 2).toInt());
      final bd = await img.toByteData(format: ui.ImageByteFormat.png);
      img.dispose();
      return bd!.buffer.asUint8List();
    });
    c.dispose();
    final dir = Directory('../../docs/sketch/results')..createSync(recursive: true);
    File('${dir.path}/$name').writeAsBytesSync(png!);
    expect(png.length, greaterThan(1000));
  }

  testWidgets('write S4-1 shapes and handles images for visual review', (t) async {
    await write(t, 's4-1-shapes-rotated-selection.png', ['rot']);
    await write(t, 's4-1-shapes-multi-selection.png', ['rectangle-1', 'ellipse-2', 'arrow-0']);
    await write(t, 's4-1-shapes-line-selection.png', ['line-0']);
  });
}

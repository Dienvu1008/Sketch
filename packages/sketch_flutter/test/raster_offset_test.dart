import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:sketch_engine/sketch_engine.dart' as se;
import 'package:sketch_flutter/sketch_flutter.dart';

import 'layered_cache_test.dart' show overlapping, compare;

/// Pure vector rendering of the same strokes, once directly and once into a larger image offset by (180, 140) and read
/// back at the matching window: isolates the rasterizer's sensitivity to absolute device position.
void main() {
  testWidgets('offset sensitivity of plain vector rendering', (t) async {
    final s = overlapping();
    Future<Uint8List> render(int w, int h, double dx, double dy) async => (await t.runAsync(() async {
          final rec = ui.PictureRecorder();
          final c = ui.Canvas(rec);
          c.drawRect(ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()), ui.Paint()..color = const ui.Color(0xFFFFFFFF));
          final v = se.ViewTransform(ox: dx, oy: dy);
          se.walkScene(s, FlutterRenderSink(c, v));
          final pic = rec.endRecording();
          final img = await pic.toImage(w, h);
          return (await img.toByteData(format: ui.ImageByteFormat.rawRgba))!.buffer.asUint8List();
        }))!;
    final a = await render(360, 280, 0, 0);
    final big = await render(720, 560, 180, 140);
    final b = Uint8List(a.length);
    for (var y = 0; y < 280; y++) {
      b.setRange(y * 360 * 4, (y + 1) * 360 * 4, big, ((y + 140) * 720 + 180) * 4);
    }
    final (mx, mean) = compare(a, b);
    // ignore: avoid_print
    print('plain vector, shifted by (180,140): max $mx mean ${mean.toStringAsFixed(4)}');
    // Recorded, not asserted to be zero: this is a property of the rasterizer, and it applies to any bitmap cache with
    // a margin (S3 proxy and the layered cache alike). It must stay small on average.
    expect(mean, lessThan(0.05));
    expect(mx, lessThan(64));
  });
}

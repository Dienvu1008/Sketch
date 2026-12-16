import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:banded_cache_spike/banded_spike.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sketch_engine/sketch_engine.dart' as se;
import 'package:sketch_flutter/sketch_flutter.dart';

/// SPIKE checks: bands split around non-adjacent live elements, and on a simple translucent fixture the banded drawing
/// equals vector drawing (the associativity argument). The edge-pixel differences of dense translucent strokes are a
/// measured finding (README), not covered here.
void main() {
  se.Scene fixture() {
    final els = <se.Element>[
      for (var i = 0; i < 12; i++)
        se.ShapeElement(
            id: 'r$i',
            kind: se.ShapeKind.rectangle,
            width: 120,
            height: 80,
            fill: [0x80B3261E, 0x801E5AA8, 0x80188038][i % 3],
            stroke: 0xFF202020,
            frame: se.Frame(20.0 + i * 15, 20.0 + i * 10)),
    ];
    return se.Scene(layers: [
      se.Layer(id: 'L', elementIds: [for (final e in els) e.id])
    ], elements: {
      for (final e in els) e.id: e
    });
  }

  Future<List<int>> pixels(WidgetTester t, Size size, void Function(Canvas) draw) async => (await t.runAsync(() async {
        final rec = ui.PictureRecorder();
        draw(Canvas(rec));
        final img = await rec.endRecording().toImage(size.width.toInt(), size.height.toInt());
        final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
        img.dispose();
        return bd!.buffer.asUint8List().toList();
      }))!;

  testWidgets('live elements 2 and 7 give bands [0-1], [3-6], [8-11]; the drawing equals vectors', (t) async {
    final s = fixture();
    const size = Size(400, 300);
    const view = se.ViewTransform();
    final paths = PathCache();
    final cache = BandedCacheSpike();
    await t.runAsync(() => cache.capture(s, view, size, 1, {'r2', 'r7'}, paths: paths));
    expect(cache.bands, 3);
    expect(cache.liveSegments, 2);
    expect(cache.bandsWithImage, 3);
    final move = se.Affine.translation(30, 20);
    se.Affine? tf(String id) => id == 'r2' || id == 'r7' ? move : null;
    final banded = await pixels(t, size, (c) => cache.paint(c, size, view, paths: paths, transformOf: tf));
    final vector = await pixels(t, size, (c) {
      c.drawRect(Offset.zero & size, Paint()..color = Colors.white);
      se.walkScene(s, FlutterRenderSink(c, view, paths: paths), options: se.RenderOptions(transformOf: tf));
    });
    var m = 0;
    for (var i = 0; i < banded.length; i++) {
      m = math.max(m, (banded[i] - vector[i]).abs());
    }
    expect(m, lessThanOrEqualTo(4));
    await t.runAsync(() async => cache.dispose());
  });
}

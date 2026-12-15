import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:sketch_engine/sketch_engine.dart' as se;
import 'package:sketch_flutter/sketch_flutter.dart';

class Raster {
  Raster(this.w, this.h, this.rgba);
  final int w, h;
  final Uint8List rgba;
  double a(int x, int y) => rgba[(y * w + x) * 4 + 3] / 255.0;

  double columnSum(int x) {
    var s = 0.0;
    for (var y = 0; y < h; y++) {
      s += a(x, y);
    }
    return s;
  }

  double rowSum(int y) {
    var s = 0.0;
    for (var x = 0; x < w; x++) {
      s += a(x, y);
    }
    return s;
  }

  double get area {
    var s = 0.0;
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        s += a(x, y);
      }
    }
    return s;
  }

  ({double cx, double cy}) get centroid {
    var m = 0.0, sx = 0.0, sy = 0.0;
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final v = a(x, y);
        m += v;
        sx += v * (x + 0.5);
        sy += v * (y + 0.5);
      }
    }
    return (cx: sx / m, cy: sy / m);
  }
}

/// Paints [scene] with [view] into an RGBA raster through the production sink.
Future<Raster> rasterize(WidgetTester t, se.Scene scene, se.ViewTransform view, {int w = 800, int h = 600, se.RenderOptions? options}) async {
  return (await t.runAsync(() async {
    final rec = ui.PictureRecorder();
    final canvas = ui.Canvas(rec);
    final sink = FlutterRenderSink(canvas, view);
    se.walkScene(scene, sink, options: options ?? se.RenderOptions(viewRect: view.visibleDocument(w.toDouble(), h.toDouble())));
    final pic = rec.endRecording();
    final img = await pic.toImage(w, h);
    final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
    final r = Raster(w, h, bd!.buffer.asUint8List());
    img.dispose();
    pic.dispose();
    return r;
  }))!;
}

se.Scene sceneOf(List<se.Element> els) => se.Scene(layers: [se.Layer(id: 'L', elementIds: [for (final e in els) e.id])], elements: {for (final e in els) e.id: e});

se.InkStrokeElement straight(String id, {double length = 200, double width = 4, double? pressure, double Function(double u)? ramp, se.Frame frame = se.Frame.origin, bool vertical = false, int n = 100}) {
  final s = <se.StrokeSample>[];
  for (var i = 0; i < n; i++) {
    final u = i / (n - 1);
    final p = ramp != null ? ramp(u) : pressure;
    s.add(se.StrokeSample(vertical ? 0 : length * u, vertical ? length * u : 0, i * 8000, pressure: p));
  }
  return se.InkStrokeElement(id: id, ink: se.InkData.fromSamples(s), brush: se.BrushConfig(width: width), frame: frame, inputKind: se.InputKind.stylus);
}

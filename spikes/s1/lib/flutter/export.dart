import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import '../core/outline.dart';
import '../core/scene.dart';
import '../core/view.dart';
import 'render.dart';

const int maxExportPixels = 16000;

class ExportResult {
  ExportResult(this.image, this.scale, this.clamped);
  final ui.Image image;

  /// Pixels per document unit actually used.
  final double scale;

  /// True when the requested scale was lowered to respect [maxExportPixels].
  final bool clamped;
}

/// Renders [scene] (or [region] of it) with the same [paintScene] routine as the editor.
/// No widget, no RenderRepaintBoundary, no screenshot. It does need the Flutter engine
/// (dart:ui `PictureRecorder` and `Picture.toImage`), so it cannot run in plain `dart test`.
Future<ExportResult> renderSceneImage(
  SpikeScene scene, {
  Bounds? region,
  double scale = 1,
  double padding = 16,
  ui.Color? background,
  OutlineOptions options = const OutlineOptions(),
}) async {
  final b = region ?? scene.bounds ?? (l: 0.0, t: 0.0, r: 100.0, b: 100.0);
  final l = b.l - padding, t = b.t - padding;
  final w = b.r - b.l + 2 * padding, h = b.b - b.t + 2 * padding;
  final s = math.min(scale, maxExportPixels / math.max(w, h));
  final size = ui.Size((w * s).ceilToDouble(), (h * s).ceilToDouble());
  final cache = RenderCache(options: options);
  final rec = ui.PictureRecorder();
  final canvas = ui.Canvas(rec);
  paintScene(canvas, ViewTransform(scale: s, ox: -l * s, oy: -t * s), size, scene, cache, background: background);
  final pic = rec.endRecording();
  final img = await pic.toImage(size.width.toInt(), size.height.toInt());
  pic.dispose();
  cache.dispose();
  return ExportResult(img, s, s < scale);
}

Future<Uint8List> renderScenePng(SpikeScene scene, {Bounds? region, double scale = 1, ui.Color? background}) async {
  final r = await renderSceneImage(scene, region: region, scale: scale, background: background);
  final data = await r.image.toByteData(format: ui.ImageByteFormat.png);
  r.image.dispose();
  return data!.buffer.asUint8List();
}

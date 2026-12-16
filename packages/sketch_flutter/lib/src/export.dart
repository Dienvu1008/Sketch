import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:sketch_engine/sketch_engine.dart' as se;

import 'flutter_sink.dart';
import 'render_warning.dart';

/// Largest side of an exported image, in pixels.
const int maxExportSide = 16000;

/// Largest exported image, in bytes of RGBA pixels. A larger request is rendered at a lower scale.
const int maxExportBytes = 256 * 1024 * 1024;

class SketchImageExport {
  SketchImageExport(this.image, this.scale, this.clamped, this.warnings);
  final ui.Image image;

  /// Pixels per document unit actually used.
  final double scale;

  /// True when the requested scale was lowered to respect the size limits.
  final bool clamped;

  /// What could not be drawn faithfully (missing images, ...).
  /// What could not be drawn faithfully, as typed warnings (SketchLocalizations.renderWarning turns them into text).
  final List<SketchRenderWarning> warnings;
}

/// Renders [scene], or [region] of it, to an image with the same walker and sink as the editor.
/// No widget, no `RepaintBoundary`, no screenshot, and no dependence on the current viewport.
///
/// It needs the Flutter engine (`PictureRecorder` and `Picture.toImage` live in `dart:ui`), so it runs inside a Flutter
/// app or `flutter test`, not in a plain Dart process.
Future<SketchImageExport> renderSceneImage(
  se.Scene scene, {
  se.Rect? region,
  double scale = 1,
  double padding = 16,
  ui.Color? background,
  SketchImageResolver? images,
  se.RenderOptions options = const se.RenderOptions(),
}) async {
  final content = region ?? scene.contentBounds ?? const se.Rect(0, 0, 100, 100);
  final r = region == null ? content.inflate(padding) : content;
  final w = math.max(r.width, 1e-6), h = math.max(r.height, 1e-6);
  var s = scale;
  s = math.min(s, maxExportSide / math.max(w, h));
  s = math.min(s, math.sqrt(maxExportBytes / 4 / (w * h)));
  final pw = math.max(1, (w * s).ceil()), ph = math.max(1, (h * s).ceil());
  final view = se.ViewTransform(scale: s, ox: -r.left * s, oy: -r.top * s);
  // ViewTransform clamps zoom only through its helpers; construct directly so export can exceed the editor's range.
  final rec = ui.PictureRecorder();
  final canvas = ui.Canvas(rec);
  if (background != null) canvas.drawRect(ui.Rect.fromLTWH(0, 0, pw.toDouble(), ph.toDouble()), ui.Paint()..color = background);
  final warnings = <SketchRenderWarning>[];
  final sink = FlutterRenderSink(canvas, view, images: images, warnings: warnings);
  se.walkScene(scene, sink, options: se.RenderOptions(viewRect: r, lodTolerance: options.lodTolerance, includeHiddenLayers: options.includeHiddenLayers));
  final pic = rec.endRecording();
  final img = await pic.toImage(pw, ph);
  pic.dispose();
  return SketchImageExport(img, s, s < scale, warnings);
}

/// [renderSceneImage] encoded as PNG.
Future<({Uint8List png, SketchImageExport info})> renderScenePng(
  se.Scene scene, {
  se.Rect? region,
  double scale = 1,
  double padding = 16,
  ui.Color? background,
  SketchImageResolver? images,
}) async {
  final info = await renderSceneImage(scene, region: region, scale: scale, padding: padding, background: background, images: images);
  final data = await info.image.toByteData(format: ui.ImageByteFormat.png);
  return (png: data!.buffer.asUint8List(), info: info);
}

import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:sketch_engine/sketch_engine.dart' as se;

import 'flutter_sink.dart';

/// Chooses how aggressively strokes are simplified at low zoom.
///
/// The spacing is quantized to powers of two (in document units) so only a handful of simplified paths are cached per
/// stroke. [screenPixels] is the minimum distance between kept samples on screen; 0 disables simplification.
class LodPolicy {
  const LodPolicy({this.screenPixels = 0, this.startBelowScale = 1});
  static const off = LodPolicy();

  final double screenPixels;

  /// Simplification applies only at zoom levels below this scale.
  final double startBelowScale;

  double spacingFor(double scale) {
    if (screenPixels <= 0 || scale >= startBelowScale) return 0;
    final raw = screenPixels / scale;
    return math.pow(2, (math.log(raw) / math.ln2).ceil()).toDouble();
  }
}

/// Paints committed scene content. Everything it needs to repaint is in [scene], the view and [paths]; repaint it by
/// notifying [repaint] when the view changes, and give it a new [scene] object when the document changes.
class SketchScenePainter extends CustomPainter {
  SketchScenePainter({
    required this.scene,
    required this.view,
    required this.paths,
    this.images,
    this.background,
    this.lod = LodPolicy.off,
    this.onStats,
    super.repaint,
  });

  final se.Scene scene;
  final se.ViewTransform Function() view;
  final PathCache paths;
  final SketchImageResolver? images;
  final Color? background;
  final LodPolicy lod;

  /// Called after each paint with what was drawn and how long the recording took (microseconds).
  final void Function(se.WalkStats stats, int recordMicros)? onStats;

  @override
  void paint(Canvas canvas, Size size) {
    final sw = Stopwatch()..start();
    final v = view();
    if (background != null) canvas.drawRect(Offset.zero & size, Paint()..color = background!);
    final sink = FlutterRenderSink(canvas, v, paths: paths, images: images);
    final stats = se.walkScene(scene, sink, options: se.RenderOptions(viewRect: v.visibleDocument(size.width, size.height), lodSpacing: lod.spacingFor(v.scale)));
    onStats?.call(stats, sw.elapsedMicroseconds);
  }

  @override
  bool shouldRepaint(covariant SketchScenePainter old) => !identical(old.scene, scene) || old.lod.screenPixels != lod.screenPixels || old.background != background;
}

/// Paints the stroke being drawn, from document-space samples, through the same sink and outline code as committed
/// strokes, so what you see while drawing is what gets committed.
class LiveStrokePainter extends CustomPainter {
  LiveStrokePainter({required this.samples, required this.view, required this.brush, required this.color, this.opacity = 1, super.repaint});

  final List<se.StrokeSample> Function() samples;
  final se.ViewTransform Function() view;
  final se.BrushConfig Function() brush;
  final int Function() color;
  final double opacity;

  @override
  void paint(Canvas canvas, Size size) {
    final s = samples();
    if (s.isEmpty) return;
    final el = se.inkElementFromDocumentSamples('live', s, brush: brush(), color: color(), opacity: opacity);
    if (el == null) return;
    final sink = FlutterRenderSink(canvas, view());
    sink.beginElement(el.id, el.frame.toAffine());
    sink.drawPath(() => se.buildOutline(el.ink, el.brush), fill: el.color, alpha: el.opacity);
    sink.endElement();
  }

  @override
  bool shouldRepaint(covariant LiveStrokePainter old) => true;
}

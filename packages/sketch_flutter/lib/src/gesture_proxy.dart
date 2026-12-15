import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:sketch_engine/sketch_engine.dart' as se;

import 'flutter_sink.dart';
import 'scene_painter.dart';

/// Settings of the gesture bitmap proxy. Every number is a starting point to be tuned with device measurements.
class ProxyConfig {
  const ProxyConfig({
    this.overscan = 0.5,
    this.maxBytes = 64 * 1024 * 1024,
    this.minScaleRatio = 0.25,
    this.maxScaleRatio = 2.0,
    this.minCoverage = 0.4,
    this.minElements = 1500,
  });

  /// Extra area captured around the viewport, as a fraction of its width and height on each side.
  final double overscan;

  /// Upper limit for the image. When the viewport at this overscan would need more, the overscan is reduced first and
  /// then the image resolution.
  final int maxBytes;

  /// Current scale divided by the capture scale must stay inside this range for the proxy to be used. Zooming in too far
  /// makes the bitmap blurry; zooming out too far shrinks it so much that most of the viewport would be uncovered.
  final double minScaleRatio, maxScaleRatio;

  /// Minimum fraction of the viewport the bitmap must cover; below it the accurate renderer is used instead.
  final double minCoverage;

  /// Scenes with fewer elements are cheap enough to draw directly, so no proxy is made for them.
  final int minElements;
}

/// How a capture fits the memory limit.
class ProxyPlan {
  const ProxyPlan(this.margin, this.logicalWidth, this.logicalHeight, this.quality, this.pixelWidth, this.pixelHeight);
  final double margin; // fraction of the viewport size on each side, after any reduction
  final double logicalWidth, logicalHeight; // viewport plus margins, in logical pixels
  final double quality; // 1 = full device resolution
  final int pixelWidth, pixelHeight;
  int get bytes => pixelWidth * pixelHeight * 4;
}

class ProxyCaptureStats {
  ProxyCaptureStats(this.recordMicros, this.imageMicros, this.plan);
  final int recordMicros, imageMicros;
  final ProxyPlan plan;
}

/// A temporary bitmap of the committed scene, used only to move the view smoothly while a pan or zoom gesture is in
/// progress. It is never the source of truth: hit testing, selection, editing and export always use the scene, the proxy
/// is dropped whenever the scene object changes, and nothing here is serialized.
class GestureProxy {
  GestureProxy([this.config = const ProxyConfig()]);

  final ProxyConfig config;
  ui.Image? _image;
  se.Scene? _scene;
  se.ViewTransform? _view;
  ui.Size _viewport = ui.Size.zero;
  double _pixelRatio = 1;
  ProxyPlan? _plan;
  int captures = 0;

  bool get hasImage => _image != null;
  int get bytes => _plan?.bytes ?? 0;
  ProxyPlan? get plan => _plan;

  /// Chooses margin and resolution so the image fits [ProxyConfig.maxBytes]. Pure arithmetic, no allocation.
  static ProxyPlan planFor(ProxyConfig c, ui.Size viewport, double pixelRatio) {
    ProxyPlan make(double m, double q) {
      final lw = viewport.width * (1 + 2 * m), lh = viewport.height * (1 + 2 * m);
      return ProxyPlan(m, lw, lh, q, math.max(1, (lw * pixelRatio * q).ceil()), math.max(1, (lh * pixelRatio * q).ceil()));
    }

    for (final m in [c.overscan, c.overscan / 2, 0.1, 0.0]) {
      final p = make(m, 1);
      if (p.bytes <= c.maxBytes) return p;
    }
    final base = make(0, 1);
    final q = math.sqrt(c.maxBytes / base.bytes);
    return make(0, q);
  }

  /// Captures [scene] as seen through [view] in a viewport of [viewport] logical pixels. The image covers the viewport
  /// plus a margin. Returns what it cost. [lod] applies the same experimental simplification as the live renderer.
  Future<ProxyCaptureStats> capture({
    required se.Scene scene,
    required se.ViewTransform view,
    required ui.Size viewport,
    required double pixelRatio,
    required PathCache paths,
    LodPolicy lod = LodPolicy.off,
    ui.Color background = const ui.Color(0xFFFFFFFF),
    SketchImageResolver? images,
  }) async {
    final plan = planFor(config, viewport, pixelRatio);
    final sw = Stopwatch()..start();
    final rec = ui.PictureRecorder();
    final canvas = ui.Canvas(rec);
    canvas.scale(pixelRatio * plan.quality);
    final mx = viewport.width * plan.margin, my = viewport.height * plan.margin;
    canvas.translate(mx, my);
    canvas.drawRect(ui.Rect.fromLTWH(-mx, -my, plan.logicalWidth, plan.logicalHeight), ui.Paint()..color = background);
    final (l, t) = view.toDocument(-mx, -my);
    final (r, b) = view.toDocument(viewport.width + mx, viewport.height + my);
    final sink = FlutterRenderSink(canvas, view, paths: paths, images: images);
    se.walkScene(scene, sink, options: se.RenderOptions(viewRect: se.Rect(l, t, r, b), lodTolerance: lod.toleranceFor(view.scale)));
    final pic = rec.endRecording();
    final recordMicros = sw.elapsedMicroseconds;
    sw
      ..reset()
      ..start();
    final img = await pic.toImage(plan.pixelWidth, plan.pixelHeight);
    pic.dispose();
    _image?.dispose();
    _image = img;
    _scene = scene;
    _view = view;
    _viewport = viewport;
    _pixelRatio = pixelRatio;
    _plan = plan;
    captures++;
    return ProxyCaptureStats(recordMicros, sw.elapsedMicroseconds, plan);
  }

  /// Screen-space rectangle of the bitmap at [view]: left, top, width, height.
  (double, double, double, double)? _screenRect(se.ViewTransform view) {
    final v0 = _view, plan = _plan;
    if (v0 == null || plan == null) return null;
    final k = view.scale / v0.scale;
    final tx = view.ox - k * v0.ox - k * _viewport.width * plan.margin;
    final ty = view.oy - k * v0.oy - k * _viewport.height * plan.margin;
    return (tx, ty, k * plan.logicalWidth, k * plan.logicalHeight);
  }

  /// Fraction (0..1) of the viewport that the bitmap covers at [view].
  double coverage(se.ViewTransform view, ui.Size viewport) {
    final r = _screenRect(view);
    if (r == null || viewport.isEmpty) return 0;
    final w = math.max(0.0, math.min(r.$1 + r.$3, viewport.width) - math.max(r.$1, 0));
    final h = math.max(0.0, math.min(r.$2 + r.$4, viewport.height) - math.max(r.$2, 0));
    return (w * h) / (viewport.width * viewport.height);
  }

  /// Whether the bitmap may stand in for the real drawing right now. False when the scene object differs from the one
  /// captured (any edit, however small, invalidates), the viewport or pixel ratio changed, the zoom ratio is out of range,
  /// or too little of the viewport would be covered.
  bool canServe(se.Scene scene, se.ViewTransform view, ui.Size viewport, double pixelRatio) {
    if (_image == null || !identical(scene, _scene) || viewport != _viewport || pixelRatio != _pixelRatio) return false;
    final k = view.scale / _view!.scale;
    if (k < config.minScaleRatio || k > config.maxScaleRatio) return false;
    return coverage(view, viewport) >= config.minCoverage;
  }

  /// Draws the bitmap transformed to [view]. Call only when [canServe] is true.
  void paint(ui.Canvas canvas, se.ViewTransform view) {
    final img = _image, plan = _plan;
    final r = _screenRect(view);
    if (img == null || plan == null || r == null) return;
    final k = view.scale / _view!.scale;
    canvas.save();
    canvas.translate(r.$1, r.$2);
    canvas.scale(k / (_pixelRatio * plan.quality));
    canvas.drawImage(img, ui.Offset.zero, ui.Paint()..filterQuality = k < 1 ? ui.FilterQuality.medium : ui.FilterQuality.low);
    canvas.restore();
  }

  /// Drops the bitmap (for example after an edit or when the app goes to the background).
  void invalidate() {
    _image?.dispose();
    _image = null;
    _scene = null;
    _view = null;
    _plan = null;
  }

  void dispose() => invalidate();
}

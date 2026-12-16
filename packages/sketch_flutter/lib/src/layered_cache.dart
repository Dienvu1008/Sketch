import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:sketch_engine/sketch_engine.dart' as se;

import 'flutter_sink.dart';
import 'gesture_proxy.dart' show ProxyConfig, ProxyPlan, GestureProxy;

/// One top-level element in paint order, with the layer state that affects how it is drawn.
class PaintEntry {
  PaintEntry(this.layer, this.element);
  final se.Layer layer;
  final se.Element element;

  /// Same drawing as [o]: the identical element object on a layer with the same id, visibility and opacity.
  bool sameAs(PaintEntry o) => identical(element, o.element) && layer.id == o.layer.id && layer.visible == o.layer.visible && layer.opacity == o.layer.opacity;
}

/// Top-level elements back to front across layers. Hidden layers are included (so toggling one changes the entries).
List<PaintEntry> paintOrder(se.Scene s) => [
      for (final l in s.layers)
        for (final id in l.elementIds)
          if (s.elements[id] case final e?) PaintEntry(l, e),
    ];

/// A scene restricted to [entries] (a contiguous range of [paintOrder]), sharing the element map.
se.Scene sliceScene(se.Scene s, Iterable<PaintEntry> entries) {
  final byLayer = <String, List<String>>{};
  for (final e in entries) {
    (byLayer[e.layer.id] ??= []).add(e.element.id);
  }
  return se.Scene.unsafeOwn([for (final l in s.layers) l.copyWith(elementIds: byLayer[l.id] ?? const [])], s.elements);
}

class _Slice {
  _Slice(this.image, this.entries, this.opaque);
  final ui.Image? image; // null when the slice is empty
  final List<PaintEntry> entries;
  final bool opaque; // the below slice carries the background
}

/// Where the cache stands relative to a scene: valid, and which paint-order range must be drawn live.
class CacheState {
  const CacheState(this.liveStart, this.liveEnd, this.order);
  final int liveStart, liveEnd;
  final List<PaintEntry> order;
  int get liveCount => liveEnd - liveStart;
}

class LayeredCaptureReport {
  LayeredCaptureReport(this.chunks, this.maxChunkRecordMicros, this.maxChunkRasterMicros, this.totalMicros, this.belowEntries, this.aboveEntries, this.bytes);
  final int chunks, maxChunkRecordMicros, maxChunkRasterMicros, totalMicros, belowEntries, aboveEntries, bytes;
}

/// EXPERIMENTAL (S4-0 spike): bitmaps of the content below and above a "live" range of the paint order.
///
/// Drawing = below bitmap, then the live elements as vectors (in their real z position), then the above bitmap. Because
/// every element is composited source-over in sequence, and source-over is associative, this equals drawing all
/// elements as vectors (up to 8-bit rounding of the intermediate images); the tests check it pixel by pixel.
///
/// The cache stays valid for any scene whose entries before the live range and after it are the same objects as when it
/// was captured. So appending strokes at the split while writing, or changing the selected elements inside the live
/// range, does not invalidate it. Anything else (an edit outside the live range, layer visibility or opacity) does.
///
/// Captures are recorded and rasterized in chunks, yielding between chunks, so no single frame pays for the whole scene.
/// The vector scene stays the source of truth; nothing here is ever saved.
class LayeredSceneCache {
  LayeredSceneCache([this.config = const ProxyConfig(), this.maxLive = 400]);

  final ProxyConfig config;

  /// More live elements than this and the cache is not worth using; the caller draws vectors.
  final int maxLive;

  _Slice? _below, _above;
  se.ViewTransform? _view;
  ui.Size _viewport = ui.Size.zero;
  double _pixelRatio = 1;
  ProxyPlan? _plan;
  int _generation = 0;
  int captures = 0;

  se.Scene? _memoScene;
  CacheState? _memoState;

  bool get hasImage => _below != null;
  int get bytes => (_below?.image == null ? 0 : _plan!.bytes) + (_above?.image == null ? 0 : _plan!.bytes);
  se.ViewTransform? get capturedView => _view;

  /// Validity for [scene]: null when the cached slices no longer match it. O(n) identity checks, memoized per scene.
  CacheState? stateFor(se.Scene scene) {
    if (identical(scene, _memoScene)) return _memoState;
    _memoScene = scene;
    return _memoState = _computeState(scene);
  }

  CacheState? _computeState(se.Scene scene) {
    final b = _below, a = _above;
    if (b == null || a == null) return null;
    final p = paintOrder(scene);
    final nb = b.entries.length, na = a.entries.length;
    if (nb + na > p.length) return null;
    for (var i = 0; i < nb; i++) {
      if (!p[i].sameAs(b.entries[i])) return null;
    }
    final off = p.length - na;
    for (var j = 0; j < na; j++) {
      if (!p[off + j].sameAs(a.entries[j])) return null;
    }
    // Layer visibility and opacity of every layer must also be unchanged (a hidden layer's elements are entries too).
    return CacheState(nb, off, p);
  }

  /// Whether the cache can stand in for the scene at [view]: valid slices, live range small enough and containing
  /// every index in [mustBeLive], same pixel ratio, zoom ratio and coverage within limits.
  ///
  /// The viewport may differ from the captured one (a soft keyboard shrinks the canvas, rotating the device changes it):
  /// the bitmaps are positioned in document space, so they still serve as long as they cover the whole new viewport.
  /// A different pixel ratio always needs a new capture (the resolution would be wrong).
  bool canServe(se.Scene scene, se.ViewTransform view, ui.Size viewport, double pixelRatio, {Iterable<int> mustBeLive = const []}) {
    if (_view == null || pixelRatio != _pixelRatio) return false;
    final s = stateFor(scene);
    if (s == null || s.liveCount > maxLive) return false;
    for (final i in mustBeLive) {
      if (i < s.liveStart || i >= s.liveEnd) return false;
    }
    final k = view.scale / _view!.scale;
    if (k < config.minScaleRatio || k > config.maxScaleRatio) return false;
    final cov = coverage(view, viewport);
    return viewport == _viewport ? cov >= config.minCoverage : cov >= 0.999;
  }

  /// The viewport the bitmaps were captured for.
  ui.Size get capturedViewport => _viewport;
  double get capturedPixelRatio => _pixelRatio;

  /// True when the cache was captured at exactly [view] (drawing it is then pixel-equivalent to vectors).
  bool isSharpAt(se.ViewTransform view) => _view != null && _view!.scale == view.scale && _view!.ox == view.ox && _view!.oy == view.oy;

  (double, double, double, double)? _screenRect(se.ViewTransform view) {
    final v0 = _view, plan = _plan;
    if (v0 == null || plan == null) return null;
    final k = view.scale / v0.scale;
    return (
      view.ox - k * v0.ox - k * _viewport.width * plan.margin,
      view.oy - k * v0.oy - k * _viewport.height * plan.margin,
      k * plan.logicalWidth,
      k * plan.logicalHeight
    );
  }

  double coverage(se.ViewTransform view, ui.Size viewport) {
    final r = _screenRect(view);
    if (r == null || viewport.isEmpty) return 0;
    final w = math.max(0.0, math.min(r.$1 + r.$3, viewport.width) - math.max(r.$1, 0));
    final h = math.max(0.0, math.min(r.$2 + r.$4, viewport.height) - math.max(r.$2, 0));
    return (w * h) / (viewport.width * viewport.height);
  }

  /// Captures the slices around the live range `[liveStart, liveEnd)` of [scene]'s paint order. Returns null when a
  /// newer capture superseded this one (the older one stops between chunks and frees its images).
  Future<LayeredCaptureReport?> capture({
    required se.Scene scene,
    required se.ViewTransform view,
    required ui.Size viewport,
    required double pixelRatio,
    required PathCache paths,
    required int liveStart,
    required int liveEnd,
    ui.Color background = const ui.Color(0xFFFFFFFF),
    SketchImageResolver? images,
    int chunkBudgetMicros = 6000,
    int maxElementsPerChunk = 250,
    Future<void> Function()? yieldBetweenChunks,
  }) async {
    final gen = ++_generation;
    final order = paintOrder(scene);
    final lo = liveStart.clamp(0, order.length), hi = liveEnd.clamp(lo, order.length);
    final half = ProxyConfig(
        overscan: config.overscan,
        maxBytes: config.maxBytes ~/ 2,
        minScaleRatio: config.minScaleRatio,
        maxScaleRatio: config.maxScaleRatio,
        minCoverage: config.minCoverage,
        minElements: config.minElements);
    final plan = GestureProxy.planFor(half, viewport, pixelRatio);
    final yielder = yieldBetweenChunks ?? () => Future<void>.delayed(Duration.zero);
    final total = Stopwatch()..start();
    var chunks = 0, maxRec = 0, maxRas = 0;

    Future<ui.Image?> render(List<PaintEntry> entries, bool opaque) async {
      if (entries.isEmpty && !opaque) return null;
      ui.Image? acc;
      var i = 0;
      do {
        if (gen != _generation) {
          acc?.dispose();
          return null;
        }
        final sw = Stopwatch()..start();
        final rec = ui.PictureRecorder();
        final c = ui.Canvas(rec);
        if (acc != null) {
          c.drawImage(acc, ui.Offset.zero, ui.Paint());
        } else if (opaque) {
          c.drawRect(ui.Rect.fromLTWH(0, 0, plan.pixelWidth.toDouble(), plan.pixelHeight.toDouble()), ui.Paint()..color = background);
        }
        c.scale(pixelRatio * plan.quality);
        final mx = viewport.width * plan.margin, my = viewport.height * plan.margin;
        c.translate(mx, my);
        final (l, t) = view.toDocument(-mx, -my);
        final (r, b) = view.toDocument(viewport.width + mx, viewport.height + my);
        final sink = FlutterRenderSink(c, view, paths: paths, images: images);
        final start = i;
        var n = 0;
        while (i < entries.length) {
          i++;
          n++;
          // Recording is cheap next to rasterizing, so time alone lets a chunk grow to thousands of paths that then
          // stall the raster thread (measured: 170 ms). Cap the element count too.
          if (n >= maxElementsPerChunk || (n % 16 == 0 && sw.elapsedMicroseconds > chunkBudgetMicros)) break;
        }
        se.walkScene(sliceScene(scene, entries.sublist(start, i)), sink, options: se.RenderOptions(viewRect: se.Rect(l, t, r, b)));
        final pic = rec.endRecording();
        maxRec = math.max(maxRec, sw.elapsedMicroseconds);
        final rs = Stopwatch()..start();
        final img = await pic.toImage(plan.pixelWidth, plan.pixelHeight);
        maxRas = math.max(maxRas, rs.elapsedMicroseconds);
        pic.dispose();
        acc?.dispose();
        acc = img;
        chunks++;
        if (i < entries.length) await yielder();
      } while (i < entries.length);
      return acc;
    }

    final belowEntries = order.sublist(0, lo), aboveEntries = order.sublist(hi);
    final belowImg = await render(belowEntries, true);
    if (gen != _generation) {
      belowImg?.dispose();
      return null;
    }
    final aboveImg = await render(aboveEntries, false);
    if (gen != _generation) {
      belowImg?.dispose();
      aboveImg?.dispose();
      return null;
    }
    invalidate(keepGeneration: true);
    _below = _Slice(belowImg, belowEntries, true);
    _above = _Slice(aboveImg, aboveEntries, false);
    _view = view;
    _viewport = viewport;
    _pixelRatio = pixelRatio;
    _plan = plan;
    _memoScene = null;
    captures++;
    return LayeredCaptureReport(chunks, maxRec, maxRas, total.elapsedMicroseconds, belowEntries.length, aboveEntries.length, bytes);
  }

  void _drawImage(ui.Canvas canvas, ui.Image img, se.ViewTransform view) {
    final r = _screenRect(view)!;
    final k = view.scale / _view!.scale;
    canvas.save();
    canvas.translate(r.$1, r.$2);
    canvas.scale(k / (_pixelRatio * _plan!.quality));
    canvas.drawImage(
        img, ui.Offset.zero, ui.Paint()..filterQuality = k == 1 ? ui.FilterQuality.none : (k < 1 ? ui.FilterQuality.medium : ui.FilterQuality.low));
    canvas.restore();
  }

  /// Draws below, the live range of [scene] as vectors, then above. [live] lets the caller add content in the live
  /// position (for example the stroke being drawn). Call only when [canServe] is true.
  void paint(ui.Canvas canvas, ui.Size size, se.Scene scene, se.ViewTransform view,
      {required PathCache paths,
      SketchImageResolver? images,
      se.Affine? Function(String id)? transformOf,
      se.Element? Function(String id)? elementOverride,
      void Function(ui.Canvas)? live,
      ui.Color background = const ui.Color(0xFFFFFFFF)}) {
    final s = stateFor(scene)!;
    final b = _below!.image;
    if (b != null) {
      _drawImage(canvas, b, view);
    } else {
      canvas.drawRect(ui.Offset.zero & size, ui.Paint()..color = background);
    }
    if (s.liveCount > 0) {
      se.walkScene(sliceScene(scene, s.order.sublist(s.liveStart, s.liveEnd)), FlutterRenderSink(canvas, view, paths: paths, images: images),
          options: se.RenderOptions(viewRect: view.visibleDocument(size.width, size.height), transformOf: transformOf, elementOverride: elementOverride));
    }
    live?.call(canvas);
    final a = _above!.image;
    if (a != null) _drawImage(canvas, a, view);
  }

  void invalidate({bool keepGeneration = false}) {
    if (!keepGeneration) _generation++;
    _below?.image?.dispose();
    _above?.image?.dispose();
    _below = null;
    _above = null;
    _view = null;
    _plan = null;
    _memoScene = null;
  }

  void dispose() => invalidate();
}

# ADR-0006: Render boundary, walker and path caching

- Status: **Proposed (evidence complete for Windows, ready for owner review; Android not measured)**
- Evidence: `render.dart`, `svg.dart` (engine), `flutter_sink.dart`, `export.dart`, `scene_painter.dart` (sketch_flutter); tests `scene_render_test.dart`, `render_test.dart`, `export_input_test.dart`; S1 report S1-4

## Decision

1. **One scene walker, many sinks.** `walkScene(scene, sink, options)` in the engine visits layers and elements in paint order, applies layer visibility, layer and element opacity, culls by view rectangle, and calls a `RenderSink`: `beginElement(id, toDocument)`, `drawPath(lazy build, cacheKey, fill, stroke, ...)`, `drawText`, `drawImage`, `endElement`. Sinks exist for Flutter (`FlutterRenderSink`), SVG (engine, pure Dart) and testing (`RecordingSink`). Editor painting, PNG export and SVG export therefore share traversal, culling, opacity and geometry.
2. **Export never touches the editor.** `renderSceneImage` records the same walk into a `PictureRecorder` with its own view transform. Tested: pixels are identical to what `SketchScenePainter` paints at the same transform, the result is unchanged by the surrounding widget tree, and huge scales are lowered to a 16,000 px side / 256 MB limit with a flag, not failed.
3. **Boundary of responsibility.** `sketch_engine` owns scene data, deterministic geometry, the walker and the SVG writer. `sketch_flutter` owns everything that needs `dart:ui`: `Canvas`, `Path`, `PictureRecorder`, `Picture.toImage`, text layout, images. PNG export needs the Flutter engine and cannot run in a plain Dart process; SVG export can. PDF will be a third sink (`pdf` package, Apache-2.0, already used by LifeFlow) in S6.
4. **Lazy geometry and a cache keyed by element identity.** `drawPath` receives a builder closure. The Flutter sink caches `ui.Path` per (element object, level of detail) in an `Expando`. Elements are immutable, so an edit creates a new object and nothing needs invalidating; cache entries die with their elements. A culled element's path is never built (tested).
5. **Local-frame matrices per element** (ADR-0004).
6. **Level of detail and tiny-element skipping are render options, off by default.** `lodSpacing` drops samples closer than a distance for drawing only; `minElementExtent` skips elements smaller than a size. Their benefit is measured in ADR-0007.

## Known limits (documented, not hidden)

- Opacity is multiplied into each draw call. Overlapping children of a translucent group do not composite as one layer.
- A stroke's translucent color is applied to the unioned outline in a single fill, so a self-overlapping translucent stroke does not double-darken. A corner is a join between several subpaths in the same path, so it does not either.
- SVG text is plain `<text>` with line breaks as `tspan`; Flutter lays text out with its own metrics. Fonts are referenced by name, never embedded; the export reports this as a warning, as it does for images without data and for image crops.
- No SVG rasterizer is in the dependency set, so SVG fidelity is verified structurally (identical path numbers, element counts, escaping, matrices at 1e-9) and not by pixel comparison.

## Rejected

Taking a widget screenshot for export (viewport dependent, resolution capped by the screen); one set of draw code per format (drift between PNG and SVG); building all paths eagerly (10,000 strokes cost 285 ms cold, S1).

## S3 update

The editor's committed layer (CommittedLayerPainter) uses the same walker and sink. A test checks that its pixels equal enderSceneImage at the same view (mean difference below 0.01, no pixel off by more than 32). Two render-only caches now exist: the path cache (per element object) and the gesture proxy bitmap (per scene object, ADR-0011). Neither is reachable from hit testing, editing, saving or export, and neither is serialized.

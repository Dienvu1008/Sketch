# S4-0 and S4-1 milestone report

Scope: S4-0 (architecture spikes and decisions for text, assets, frames, connectors and rendering) and S4-1 (shapes and object transformation in the editor). S4-2 to S4-4 have not started.

Environment for every result below: the S3 machine (Windows 11 Pro build 26300, Intel i5-12400F, 12 logical CPUs, NVIDIA RTX 5060, 75 Hz display), Flutter 3.47.2, Dart 3.13.2. Rendering benchmarks use Flutter **profile** builds; the renderer recorded in S3 was Impeller (OpenGLES). Engine benchmarks are AOT. Widget tests run under `flutter test`, the software test renderer. Nothing here was measured on Android. The Note10+ checklist (`docs/sketch/device-checklist.md`) is still pending, and Android compatibility is not claimed.

State of the repository: S3 is committed locally as `c4ff50d`. S4-0 is committed as `38e0461` (`refactor(sketch): introduce layered scene cache`) and S4-1 as the commit that adds this report (`feat(sketch): add shapes and object transformation`). Nothing is pushed. LifeFlow is untouched (`D:\Workspace\LifeFlow`, HEAD `172dd76`, clean working tree).

## 1. S4-0 decisions

| ADR | Subject | Status | Needs owner approval |
|---|---|---|---|
| 0012 | Text layout and export fidelity | Proposed, implemented as interfaces | Font bundling only |
| 0013 | Image assets | Proposed, not implemented | **Yes**, before S4-3 |
| 0014 | Frames versus groups | Proposed, not implemented | **Yes**, before S4-3 |
| 0015 | Connectors | Proposed; routing functions implemented | **Yes**, before S4-4 |
| 0016 | Layered scene cache | Proposed; integrated in the S4-1 editor | Overview bitmap (follow-up) |

### ADR-0012 text (C1)

- The engine defines `TextLayouter` and ships `EstimateTextLayouter` (character-width estimate, no Flutter). `sketch_flutter` provides `FlutterTextLayouter`, built on `TextPainter`. The engine does not use `TextPainter`.
- Persisted content (text, font family, size, weight, alignment, box) is separate from layout, which is never stored.
- SVG export takes a `layouter:` parameter. It writes one `tspan` per laid-out line with explicit baselines and a `clipPath` to the text box. It records a warning when the estimate layouter is used or when text overflows its box.
- Fidelity contract: PNG export uses Flutter layout and matches the screen. SVG uses the line breaks of the layouter it was given, but the viewer's font rendering can differ. Pixel identity between PNG and SVG is not claimed.
- Measured: the estimate layouter matched Flutter's line breaks in 8 of 72 cases and the line count in 23 of 72. It is a fallback only. Flutter layout costs 45 to 57 µs per label.
- No font is bundled. OFL is not on the ADR-0018 accepted license list, so bundling a font is an owner decision.

### ADR-0013 image assets (C2)

- `AssetReference`: `id = sha256:<hex>`, MIME type sniffed from the bytes, pixel size, `byteLength`, and a storage reference. The JSON never holds binaries or absolute paths.
- Storage: embedded asset blocks in SKCH container v2 (typed blocks), or a host store with `embedAssets: false` and an `AssetSource` interface. Platform file access stays in adapters.
- Dedupe by hash. Missing or corrupt assets render as a placeholder and are reported, never thrown.
- Limits: 25 MB and 8192 px per side. Unreferenced assets are dropped at save.
- Pure-Dart SHA-256 measured at 124 to 126 MB/s (AOT, `docs/sketch/results/s4-0-hash-bench-windows.txt`), so hashing a 25 MB image takes about 0.2 s.

### ADR-0014 frames (C3)

- A frame is a region with an explicit `memberIds` list. It is not a container and not a group.
- Members move with the frame. They are not scaled or clipped, and frames do not nest.
- Membership is decided by the element's centre on drop; the topmost frame wins. New frames are created at the back of the layer.
- Rejected alternative: a frame implemented as a group, which would rewrite members' z-order and coordinates.

### ADR-0015 connectors (C4)

- A connector is its own element type, separate from line and arrow shapes. Each endpoint is either attached (`elementId` plus anchor top, right, bottom, left, center or auto) or a free point.
- Geometry is derived at render time and not stored. Moving an attached element therefore needs no connector edit, and undo stays consistent.
- Deleting an attached element turns the endpoint into a free point at its last position, in the same undo batch.
- Routing: `routeStraight` and `routeOrthogonal` (a 16-unit stub, then an L or Z path). Routing is deterministic, with no obstacle avoidance. Both functions and their tests exist in `routing.dart`.

### ADR-0016 layered scene cache (Part H)

- The scene is cut into a below bitmap, a live range drawn as vectors, and an above bitmap. The cache stays valid while every entry outside the live range is the identical object. Z-order, layer opacity and transparency are preserved because the paint order never changes. Tile batching was rejected because it would change compositing order.
- Capture is chunked (at most 250 elements or 6 ms per chunk) while a valid bitmap is on screen, and one-shot when no bitmap can serve the view.
- Compositing equivalence with vector rendering: at most 4 levels per channel difference at the capture view (12 tests). A separate finding is that plain vector rendering shifted by an integer pixel offset already differs by up to 19 levels (mean 0.012). The tests therefore use a zero margin, and `raster_offset_test.dart` records this.

Benchmark, frame time p50 (build plus raster), two runs, Windows profile build (`docs/sketch/results/s4-0-bench-windows-run1.json`, `-run2.json`):

| Scenario | Vector | S3 proxy | Layered cache |
|---|---|---|---|
| Pan, 10,000 | 27.2 / 21.9 ms | 9.4 / 1.6 | 9.5 / 9.2 |
| Writing, 2,000 dense | 53 / 50, 361 / 364 frames > 33 ms | 13.7 / 2.6, 129 / 133 frames > 33 ms | 9.6 / 1.8, 0 frames > 33 ms |
| Writing, 10,000 | 26.5 / 28.8 | 14.6 / 14.5 | 9.7 / 10.0, max 18 ms |
| Drag 20 mid-z elements, 10,000 | 26.5 / 26.6 | not possible | 10.0 / 9.4, max 17 ms |

The full table is in ADR-0016. The numbers are from one Windows machine and are not targets. Known weak case: after a zoom-out by more than 4x, the bitmap is refused and frames are vectors until a new capture exists. The proposed fix is an overview bitmap, which is not implemented.

## 2. S4-1 implementation

### Engine (`sketch_engine/lib/src/transform.dart`)

- `Transforms.rotate`, `scaleAbout`, `resizeLocal`, `duplicate`, `align`, `distribute`, `shapeFromDrag`, `geometryBox`, `scaleGeometry`.
- Every result is a batch of `ReplaceElement` or `AddElement` operations. Undo is exact, and element ids and z-order do not change.
- Frames stay rigid (position plus rotation). A non-uniform scale of rotated content is rejected because rigid frames cannot represent the resulting shear; the editor then scales uniformly. Scale factors must be positive, so there is no flipping.
- Resizing a stroke changes its `scaleX` and `scaleY` and never rewrites samples. Brush and stroke widths are not scaled.

### Editor (`sketch_flutter/lib/src/editor/`)

- **Modes:** `EditorMode.sketch` starts on the pen and `EditorMode.whiteboard` starts on select. Both modes edit the same scene and data. In whiteboard mode a new shape is selected right away. The toolbar has a mode switch and puts select and shapes first in whiteboard mode.
- **Shapes:** rectangle, rounded rectangle, ellipse, triangle, polygon (3 to 12 sides), line and arrow. Each is created by dragging, with fill none, light or solid. Shift makes a square or snaps a line to 45°. Stroke width is in screen pixels, like the brush. A drag smaller than 4 px creates nothing.
- **Selection:** tap selects the topmost hit and dragging on empty space draws a selection box. Dragging a selection moves it through a temporary transform, so the scene changes only on release.
- **Handles** (`selection_handles.dart`): eight resize handles and a rotation handle.
  - A single element gets an oriented box that follows its rotation and resizes along its own axes.
  - A multi-selection or a group gets the union of the bounds and scales about the opposite handle. The scale is uniform when anything in the selection is rotated.
  - Shift keeps the aspect ratio when resizing and snaps rotation to 15° steps.
  - Hit radius is 7 px for a mouse and 18 px for touch and stylus. A resize follows the pointer's travel, so a handle grabbed off-centre does not jump to the finger.
  - A resize past the opposite edge is refused and the last valid preview is kept.
- **Preview:** during a resize or rotate, the real operation is applied to a preview scene that is drawn instead of the scene. One undo step is committed on release.
- **Commands:** duplicate (Ctrl+D; copies go directly above their originals and are selected), bring forward and send backward (`]` and `[`), to front and to back (Ctrl+`]` and Ctrl+`[`). Z-order commands keep the relative order of a multi-selection. Align (six modes) and distribute (horizontal and vertical) are in the toolbar. Delete and undo/redo work as before.
- **Shortcuts:** R rectangle, O ellipse, L line, A arrow. The other shapes are in the toolbar menu.
- **Rendering:** the editor now uses the layered cache (ADR-0016) instead of the S3 gesture proxy. The live range is the selection span when the select tool is active, otherwise the end of the active layer. Drags, resizes and rotates of a mid-z selection keep the bitmap, and so do new strokes and shapes. The cache is used only for scenes of at least `minElements` elements (default as in S3) and can be switched off in settings.

### Changed API

- `SketchEditorController.proxy` was removed and replaced by `cache` (`LayeredSceneCache`). `GestureProxy` stays in the package for tests and benchmarks.
- Added: `mode`, `shape`, `SketchTool.shape`, `constrain`, `selectionFrame`, `committedScene`, `duplicateSelection`, `zOrder`, `align`, `distribute`, `select`, and `captureNow` (marked `@visibleForTesting`).
- The example app's diagnostics export now reports `cacheCaptures`, `cacheBytes` and `mode` in place of `proxyCaptures`.

## 3. Verification

`tools/check_all.ps1`, all green:

| Check | Result |
|---|---|
| Engine purity, package boundaries | OK (engine has no dependencies; `sketch_flutter` depends on flutter and sketch_engine only) |
| sketch_engine analyze / test | no issues / 159 passed (146 + 13 transform) |
| sketch_flutter analyze / test | no issues / 116 passed (89 before S4-1, 26 S4-1 widget tests, 1 visual evidence writer) |
| example analyze / test | no issues / 10 passed |
| spikes/s1 test (historical) | 49 passed |

The S4-1 widget tests (`editor_objects_test.dart`) drive the real widget tree with synthetic pointer and key events:

- Creating each of the seven shape kinds at zoom 2. Shift square, sketch mode behavior and tiny drags.
- Tap selection of the topmost element, box selection, a move with undo and redo.
- Corner and edge resize at zoom 0.5, 1 and 4, and at origins (1e6, -1e6) and (1e6, 1e6).
- Stylus handle target, Shift aspect ratio, refused flip.
- Rotation at zoom 0.5, 1 and 4 at origin 1e6, with 15° snap. Resize of a rotated element along its own axes, with the opposite edge fixed to 1e-9.
- Multi-selection scaling, non-uniform and uniform.
- Duplicate placement, z-order with a multi-selection, align and distribute, and a rejected align shown as a notice.
- Layered cache: while dragging and resizing element 16 of 30 (overlapping translucent shapes), the bitmap stays valid, no capture runs, and the frame matches vector rendering within 4 levels per channel.

These are synthetic events on Windows. They prove wiring and editing rules, not stylus or touch behavior on a device.

Visual evidence (`docs/sketch/results/`, written by `s4_visual_evidence_test.dart` with the editor's own painters at pixel ratio 2):

- `s4-1-shapes-rotated-selection.png`: all kinds in outline, light and solid fill, plus a rotated selection with oriented handles.
- `s4-1-shapes-multi-selection.png`: union frame for a multi-selection.
- `s4-1-shapes-line-selection.png`: a line with box handles.

Benchmarks: none were rerun for S4-1. The code measured in S4-0 (`LayeredSceneCache`) did not change. Frame timing of the full editor with shapes and handles has not been measured; that is a gap, not a result.

## 4. Limitations

- Lines and arrows get box handles, not endpoint handles. A horizontal or vertical line cannot be resized across its zero-length side.
- The rotation handle sits 28 px above the top edge. It can fall outside the viewport when the selection touches the top, as in the multi-selection image. Scrolling or zooming out brings it back.
- A multi-selection shows only the union frame, without an outline per element.
- No flipping, no shear and no non-uniform scaling of rotated content (by design for the MVP).
- No arrow-key nudge, snapping to other objects, or smart guides.
- The handle radius (7 px mouse, 18 px touch) is a provisional choice and has not been checked on the Note10+.
- If the controller is disposed while a capture is running, that capture finishes and its images are freed only by garbage collection.
- The layered cache's deep zoom-out weakness remains (ADR-0016).
- An APK for S4 has not been built. The existing APK is the S3 build.

## 5. Decisions needed from the owner

1. **ADR-0013 image assets:** approve, or change the limits or the embedded versus host-store choice. This blocks S4-3.
2. **ADR-0014 frames:** approve explicit membership, no clipping and no nesting. This blocks S4-3.
3. **ADR-0015 connectors:** approve derived geometry and the delete-to-free-point rule. This blocks S4-4.
4. **Font bundling** for text (ADR-0012): bundle an OFL font (needs an ADR-0018 license change) or use system fonts only.
5. **Overview bitmap** for deep zoom-out (ADR-0016): implement in S4 or defer.
6. **Committing S4-0 and S4-1 locally:** approved by the owner after this report; done in two commits.

Next, if approved: S4-2 text and sticky notes per ADR-0012. That means adding padding, line height and weight to the model, an `EditableText` overlay, and one `ReplaceElement` per editing session.

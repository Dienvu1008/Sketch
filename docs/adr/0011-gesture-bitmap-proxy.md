# ADR-0011: Gesture bitmap proxy for navigation and overlay interactions

- Status: **Proposed (Windows evidence complete; Android unmeasured)**. The decision to integrate it into the S3 editor is taken on the Windows evidence below; it is a rendering cache only and can be switched off (`SketchEditorController.useProxy`), so no data or format depends on it.
- Evidence: `packages/sketch_flutter/lib/src/gesture_proxy.dart`, `test/gesture_proxy_test.dart` (11 tests), `example/lib/proxy_bench.dart`; raw results `docs/sketch/results/s3-proxy-windows-run1.json`, `s3-proxy-windows-run2.json`, `s3-proxy-quality.txt`, `s3-proxy-quality-ratio-*.png`, `s3-proxy-memory-plan.txt`

## What it is

A bitmap of the committed scene at a known view, plus a margin (overscan) around the viewport. While a pan or zoom gesture runs, or while an overlay interaction runs (drawing a live stroke, dragging a selection), the committed layer is drawn as that bitmap transformed to the current view instead of replaying every path.

It is never the source of truth:

- hit testing, selection, editing, saving and export always use the `Scene`; the proxy is not reachable from any of them and is never serialized;
- it is valid only for the **identical** `Scene` object it was captured from (`identical`, not equality), so any edit, however small, makes it unusable at once (tested);
- it is also refused when the viewport size or pixel ratio changed, when the zoom ratio leaves 0.25 to 2.0, or when it would cover less than 40 % of the viewport. The accurate renderer is then used;
- when the gesture ends, the accurate renderer draws the next frame and a new bitmap is captured after the view settles.

## Measurements

Windows 11, i5-12400F, RTX 5060, Impeller (OpenGLES), profile build, window 1264x625 logical px at DPR 1.0, display 75 Hz. Synthetic scenes: 1,000 and 10,000 strokes of about 100 samples, 50,000 strokes of about 30 samples. Two process runs; numbers are run 1 / run 2.

**Frame cost during gestures** (total frame time p50, ms; raster p50 in brackets):

| Scene, scale | Pan, vector | Pan, proxy | Zoom 0.5x-2x, vector | Zoom 0.5x-2x, proxy |
|---|---|---|---|---|
| 1,000, scale 1 | 19.4 / 20.2 (9.2) | 9.5 / 10.2 (0.7) | 17.3 / 18.1 (8.1) | 10.0 / 9.5 (0.8) |
| 10,000, scale 1 | 25.2 / 27.7 (11.3) | 9.1 / 9.7 (0.7) | 19.8 / 20.1 (7.5) | 9.6 / 9.4 (0.7) |
| 10,000, scale 0.25 | 152 / 166 (75) | 9.5 / 9.2 (0.7) | 114 / 132 (57) | 9.9 / 10.2 (0.7) |
| 10,000, scale 0.05 | 261 / 270 (128) | 9.6 / 9.6 (0.7) | 269 / 276 (130) | 9.5 / 9.9 (0.7) |
| 50,000, scale 1 | 32.1 / 33.0 (8.3) | 10.0 / 10.0 (0.7) | 29.5 / 28.6 (4.4) | 9.8 / 9.4 (0.7) |
| 50,000, scale 0.25 | 251 / 237 (123) | 10.1 / 9.6 (0.7) | 77 / 77 (39) | 9.4 / 9.3 (0.7) |
| 50,000, scale 0.05 | 949 / 904 (496) | 9.8 / 9.7 (0.7) | 1,101 / 1,102 (537) | 9.5 / 10.1 (0.7) |

With the proxy, every frame of every gesture came from the bitmap (about 160 of 160 frames per run). Its cost does not depend on scene size: raster 0.6 to 0.8 ms; the remaining 9 to 10 ms of total frame time is UI-thread work common to both paths (the vector p50 at 1,000 strokes is 19 ms, so it is not driven by the scene). About 34 of 160 proxy frames were over the 13.5 ms budget, against nearly all vector frames.

**Entering a gesture** (engine build+raster time of the first gesture frame, median of 5, ms; matched to the frame by vsync time, 5 of 5 matched unless noted):

| Scene, scale | Vector | Proxy already captured | Proxy captured on demand at gesture start | Back to accurate after the gesture |
|---|---|---|---|---|
| 1,000, scale 1 | 22 / 25 | 9.5 / 6.9 | 32 / 35 | 28 / 30 |
| 10,000, scale 1 | 29 / 33 | 9.1 / 10.6 | 61 / 55 | 33 / 31 |
| 10,000, scale 0.25 | 246 / 236 | 20 / 17 | 167 / 165 | 142 / 145 |
| 50,000, scale 1 | 39 / 35 | 10 / 6.7 | 67 / 63 | 42 / 44 |
| 50,000, scale 0.25 | 247 / 262 | 15 / 16 | 464 / 411 | 172 / 173 |
| 50,000, scale 0.05 | not matched (0 of 5) | 29 / 25 | 628 / 615 | not matched (0 of 5) |

Capturing on demand when the gesture starts is worse than not using a proxy for large scenes. **The proxy must be captured while the view is idle**, before the next gesture. Returning to accurate rendering costs one ordinary frame at the new view (unchanged by the proxy). At 50,000 strokes and scale 0.05 frames took about a second, and the frame-matching rule (vsync within 20 ms) failed, so no number is reported rather than a wrong one.

**Capture cost** (record on the UI thread + rasterize on the raster thread, ms, second capture with warm path cache; first capture in brackets): 1,000 strokes: 1.5 + 15 (19 + 13); 10,000 at scale 1: 6 + 50 to 57 (139 + 56); 10,000 at 0.25: 17 to 19 + 160 to 173; 50,000 at 0.25: 65 to 75 + 386 to 410 (487 + 384); 50,000 at 0.05: 86 to 91 + 542 to 594 (131 + 1,413 to 1,422). The record part blocks the UI thread; the raster part runs on the raster thread and competes with frames.

**Edits while a proxy exists** (10,000 strokes): committing a stroke 1.5 to 1.8 ms; the proxy is invalid at once (tested and measured: `proxyStillValidAfterEdit: false`); next frame (accurate) 17 to 19 ms; recapture 72 to 75 ms.

**Overlay interactions over a large scene** (10,000 strokes, scale 1, total p50 ms): drawing a live stroke over the committed layer: 24.0 / 22.7 with the committed layer as recorded vectors, 9.8 / 10.3 as the bitmap. Dragging 20 selected strokes: 26.1 / 25.6 editing the scene each frame, 24.1 / 23.2 with the committed layer still and the selection in an overlay, 10.6 / 10.3 with the unselected strokes as the bitmap. A recorded layer that is not repainted is still rasterized every frame on this backend; only a bitmap removes that cost.

**Memory.** The bitmap is a GPU texture. It does not show in process RSS (an empty-scene capture changed RSS by 0 MB in every configuration), so the memory figures are computed sizes, `width x height x 4` bytes. Plans for the 64 MB default limit (overscan 50 % on each side, reduced first, then resolution):

| Viewport | Bitmap | Size |
|---|---|---|
| Desktop 1264x625 at DPR 1 (measured) | 2528x1250 | 12.1 MB |
| Desktop 1920x1080 at 1 | 3840x2160 | 31.6 MB |
| Desktop 3840x2160 at 1 (margin reduced to 10 %) | 4608x2592 | 45.6 MB |
| Phone 1080x2280 px at 2.75 | 2160x4560 | 37.6 MB |
| Phone 1440x3040 px at 3.5 (margin reduced to 25 %) | 2160x4560 | 37.6 MB |
| Tablet 2560x1600 px at 2 | 5120x3200 | 62.5 MB |

Only one image exists at a time; a new capture disposes the previous one, and `invalidate` frees it. The phone figures are plans, not measurements on a phone. GPU memory on Android was not measured.

**Visual quality** (software rasterizer in `flutter test`, 500 handwriting-like strokes; mean absolute difference per pixel of the red channel against the accurate rendering, and share of pixels off by more than 32 of 255):

| Zoom ratio | 0.25 (refused) | 0.5 | 0.75 | 0.9 | 1.0 | 1.1 | 1.5 | 2.0 | 3.0 (refused) |
|---|---|---|---|---|---|---|---|---|---|
| Mean difference | 6.65 | 0.77 | 1.57 | 2.04 | 0.005 | 2.79 | 3.84 | 4.28 | 5.76 |
| Pixels off by >32 | 5.9 % | 0.16 % | 0.63 % | 1.5 % | 0.002 % | 2.8 % | 4.2 % | 5.0 % | 7.1 % |

At the capture view (ratio 1, also after whole-pixel pans) the bitmap matches the accurate rendering. Strokes are visibly softer at ratio 2 (`s3-proxy-quality-ratio-2.0.png`), which is acceptable only while moving. The proxy is therefore never left on screen when the view stops.

## Decision

1. Use the proxy in the editor for pan, zoom, live drawing and selection drags. Capture it at idle, 250 ms after the last view or scene change, and only when the scene has at least 1,500 elements (`ProxyConfig.minElements`). Below that size the accurate renderer is used throughout. 1,500 is a judgement from the Windows numbers (1,000 strokes already cost 19 ms per frame of panning here), to be re-measured on Android.
2. Never capture at gesture start. If no valid bitmap exists when a gesture starts, draw vectors until the next idle capture.
3. Keep the 64 MB, 0.25 to 2.0 ratio, 40 % coverage defaults until Android numbers exist.
4. Tile batching stays a fallback experiment and is **not** implemented in S3. If it is taken up, it must keep z-order exactly and be checked pixel-for-pixel against the unbatched renderer with overlapping translucent strokes of different colors.

## Not known

- Android frame cost, capture cost, texture limits and GPU memory pressure (Note10+).
- Whether a 250 ms idle capture that takes 0.5 s on the raster thread at 50,000 strokes causes visible stutter when the user starts the next gesture immediately (the capture would still be running).
- Visual quality on the real GPU (the quality table is from the software rasterizer).

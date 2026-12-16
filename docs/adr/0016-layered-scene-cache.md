# ADR-0016: Z-sliced layered scene cache (replaces the S3 single-bitmap proxy in the editor)

- Status: **Proposed. Windows evidence; Android unmeasured.** Integration in the S4-1 editor is decided on this evidence; it can be switched off, and nothing is persisted.
- Evidence: `sketch_flutter/lib/src/layered_cache.dart`; tests `layered_cache_test.dart` (12) and `raster_offset_test.dart`; benchmark `example/lib/s4_bench.dart`, results `docs/sketch/results/s4-0-bench-windows-run1.json` and `-run2.json`
- Builds on ADR-0011 (S3 gesture proxy), whose limits it addresses.

## Design

The scene's top-level elements in paint order are split into **below**, a **live range**, and **above**.

- below and above are bitmaps of the current view plus a margin;
- the live range is drawn as vectors in its real z position;
- the stroke being drawn can be inserted at the live position, so it stays under higher layers.

Source-over compositing is associative and every element is composited in sequence (no group compositing). So below + live + above equals the all-vector rendering, except for 8-bit rounding.

The cache is **valid for any scene whose entries before and after the live range are the same objects** (same layer id, visibility and opacity). Validity is an O(n) identity check, memoized per scene object. Consequences:

- **Writing:** strokes appended at the split land in the live range; no recapture.
- **Editing or dragging the selection:** the live range spans the selection, so its elements change without invalidating anything. Dragging draws the selection through `RenderOptions.transformOf` at its own z position; the S3 approach drew it on top, which was wrong for z-order.
- **Any change outside the live range** (or to layer visibility or opacity) invalidates, and the cache is recaptured at idle.

**Chunked capture.** A capture records and rasterizes at most 250 elements (or 6 ms of recording) per chunk. Each chunk composites onto the previous chunk image, and the capture yields between chunks. A newer capture supersedes an older one, which frees its images.

## Correctness evidence (software rasterizer)

- Below + live + above against all vectors, at the capture view: 120 overlapping translucent strokes in 4 colors, shapes, rotated text, and a second layer at 60 % opacity. Live range at the start, middle, end, empty and large: **maximum channel difference 2, mean ≤ 0.08**.
- The same bound holds after appending 5 strokes at the split, after moving an element inside the range, with a drag through `transformOf`, and with a live stroke between the slices.
- Chunked capture with 5+ chunks: maximum difference ≤ 6 (one rounding per chunk; measured ≤ 2).
- **Margin effect (applies to the S3 proxy too):** plain vector rendering of the same scene shifted by an integer offset of (180, 140) pixels already differs by up to 19 levels, mean 0.012. The rasterizer's antialiasing depends on absolute device position. A cache with a margin therefore shows small edge differences against an unshifted vector frame. This is not a compositing error, and it is measured, not hidden. The compositing tests use a zero margin so that only compositing is measured.

## Performance (Windows 11, i5-12400F, RTX 5060, Impeller OpenGLES, profile build, 1264x625 at DPR 1, 75 Hz)

Mixed scenes from `mixedScene`: 85 % strokes (30 % of them at half opacity), 8 % shapes, 4 % text labels, 3 % images (four shared 256x256 bitmaps). "Dense" packs 2,000 elements into a quarter of the area. Two process runs; numbers are run 1 / run 2; frame time is build+raster p50, and the worst frame is the max.

| Scenario | Vector | S3 proxy | Layered cache |
|---|---|---|---|
| Pan, 2,000 | 11.5 / 15.0 ms, max 19 / 26 | 1.5 / 7.2 | 1.5 / 1.5 |
| Pan, 10,000 | 27.2 / 21.9, max 56 / 34 | 9.4 / 1.6 | 9.5 / 9.2 |
| Writing 12 strokes (300 ms apart), 2,000 dense | 53 / 50, 361 / 364 frames > 33 ms | 13.7 / 2.6, 129 / 133 frames > 33 ms, 12 recaptures | 9.6 / 1.8, **0 frames > 33 ms, 0 recaptures** |
| Writing, 10,000 | 26.5 / 28.8, max 53 / 59 | 14.6 / 14.5, max 45 / 49, 28 / 41 frames > 33 ms | 9.7 / 10.0, **max 18 / 18, 0 frames > 33 ms** |
| Drag 20 elements from mid z-order, 2,000 dense | 50 / 46, max 78 / 58 | n/a (drew the selection on top) | 9.9 / 2.5, max 20 / 10 |
| Drag 20 mid-z, 10,000 | 26.5 / 26.6, max 45 / 41 | n/a | 10.0 / 9.4, max 17 / 17 |
| Capture of 10,000 at scale 1 | n/a | one shot | 40 chunks, worst chunk raster 3.6 to 4.2 ms, 110 ms total |
| Pan while a new capture runs, 10,000 | n/a | p50 27 / 29, max 134 / 162 | p50 5.1 / 3.4, max 39 / 31 |
| Pan while a new capture runs, 2,000 dense | n/a | max 64 / 60 | max 63 / 62 (no gain) |

The p50 values near 9 to 10 ms in some runs and 1.5 ms in others for the same configuration are pacing variance between runs, as seen in S2. The ordering between columns held in both runs.

## What it does not solve (measured)

**Zooming out by more than 4x and stopping.** The bitmap may only be stretched within 0.25x to 2x, so after a zoom from 1 to 0.1 it is refused and frames are vectors until a new capture exists. With chunked capture those vector frames repeat between chunks: 10,000 elements took **7.5 / 8.8 s** until sharp at about 170 ms per frame, against 0.54 / 0.60 s for the S3 approach (one vector frame, then a single-shot capture). So chunking must not run while vector frames are being drawn. The editor integration therefore captures in one shot when the current bitmap cannot serve the view, and in chunks only while a valid bitmap is on screen. The structural fix is a second, low-resolution **overview bitmap** of all content at fit-to-screen scale, which covers deep zoom-outs. It is proposed, not implemented.

## Memory

Two bitmaps at most, each limited to half of the 64 MB budget: 12.1 MB total on this window. The above bitmap is often empty, and then no image exists. A capture briefly holds two chunk images of one slice. These are GPU textures, invisible to process RSS (S3 finding), so they are reported as computed sizes.

## Decision

1. Replace the S3 single bitmap in the editor with this cache. Keep `GestureProxy` as a class (tests and benchmarks), but the editor no longer uses it.
2. Live-range policy:
   - nothing selected: split at the end of the active layer;
   - selection: the span of the selected elements, plus connectors attached to them later (ADR-0015);
   - a live range of more than 400 elements falls back to vectors.
3. Recapture at idle, 250 ms after a change outside the live range or a view change; at most once per change.
4. Never tile-batch or reorder; correctness is checked by the pixel tests above.
5. Next: the overview bitmap for deep zoom-out (requires measurement), and Android measurements.

## Owner decision on the overview bitmap (S4-2 review)

Deferred. The overview bitmap is not implemented until S4-2 has produced a new full-editor, mixed-scene baseline covering:

- deep zoom-out and the return to a stationary view;
- large scenes with many strokes, and mixed scenes with shapes, text and sticky notes;
- memory;
- cache generation and invalidation counts.

Another cache layer is added only if that evidence shows a meaningful user-visible benefit. The cache keeps its extension point: `canServe` already refuses a view it cannot serve, and a second bitmap would be consulted there.

## S4-2b update: capture at the press

- No new cache layer was added for press-and-drag. When the select tool presses an object, the editor starts a capture at once (a zero-delay timer), with that object as the live range, while the press is still below the drag threshold.
- The drag that follows draws the stable below and above bitmaps and the moved object as vectors in its own z position, so compositing order is unchanged.
- Captures may now run during press, drag, resize and rotate gestures (they do not change the scene). They are one-shot while a gesture waits for its live range, because chunks would mean vector frames in between.
- Measured with the same harness as S4-2 (`s4-2b-interaction-bench-windows-run*.json`): dragging an unselected element right after the press went from all-vector frames to cache frames. The cost is a few long frames at the press on 10,000 elements (the one-shot recording). See the S4-2b report.

## S4-3 update: images and frames

- Images are drawn from a decoded, size-bounded copy (`AssetImageCache`). When an image finishes decoding, the cache is invalidated and recaptured, because its bitmaps would still show the loading placeholder.
- A live range that is larger than `maxLive` is no longer captured (it could not serve anyway). Frames whose members are spread through the z-order are dragged as vector frames. See ADR-0014.
- **Note10+ evidence (S4-2b build, one run, `s4-2b-editor-bench-note10plus-run1.json`):**
  - Cache-served drags, resizes and rotates ran at p50 12 to 24 ms.
  - Deep zoom-out and return at 10,000 elements took **2.1 to 2.7 s** until sharp, with worst frames of 196 to 470 ms (Windows: 0.7 to 1.1 s).
  - Opening a text field showed the soft keyboard, which resized the canvas; the cache was invalidated (cache 0 MB, p50 31 ms while typing at 10,000 elements).
  - The overview bitmap is still not implemented, as decided. This device data is the stronger evidence the owner asked for, and is reported for the next decision.

## S4-3b: viewport changes and the overview spike (status unchanged: Proposed)

- **Viewport:** a size change alone no longer invalidates the cache; it serves while its bitmaps cover the new viewport. A new pixel ratio still invalidates. On the Note10+ (one run), typing with the soft keyboard open went from 8 to 15 vector frames and a 0 MB cache to all frames from the cache. See `docs/sketch/S4-3b-report.md`.
- **Overview bitmap:** spiked only (`example/lib/overview_spike.dart`); no production code.
  - A progressive overview (drawn upscaled as a preview until the sharp capture lands) removed most deep-zoom stutter on the Note10+ (worst frame 99 to 118 ms against up to 371 ms) and halved the time to full quality (about 1.15 s against 1.9 to 2.4 s).
  - Costs: a blurry preview above about 0.25 zoom (sharpness 0.65), 0.74 s regeneration at 10,000 elements on the device, and hitches if it is regenerated on every edit.
  - A production design needs a resolution and memory budget decision for DPR 4 and deferred, chunked regeneration. It will be proposed separately; no ADR is accepted yet.

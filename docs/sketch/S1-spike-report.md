# Phase S1: technical spikes

Code: `spikes/s1` (throwaway, never imported by `packages/`). Raw results: `spikes/s1/results`.
Tests: `cd spikes/s1 && flutter test` gives **48 passed, 0 failed** (pressure 8, viewport 4, arbitration 14, render/export 19, widget wiring 3). `flutter analyze`: no issues.

## Environment of every measurement

| Item | Value |
|---|---|
| Machine | Windows 11 Pro build 26300, Intel i5-12400F (6 cores, 12 threads), 15.8 GB RAM |
| GPU / display | NVIDIA GeForce RTX 5060, driver 32.0.16.1088, 1920x1080 at **74 Hz** (frame budget 13.5 ms, not 16.7 ms) |
| Toolchain | Flutter 3.47.2, Dart 3.13.2 |
| Benchmark build | `flutter build windows --profile`, window 1264x625 logical px, DPR 1.0 |
| Raster backend | Not recorded (Skia vs Impeller was not checked). Stated as an open item. |
| Headless tests | `flutter test` engine (software rasterizer). Used for geometry and pixel-accuracy tests only, never for timing. |
| Android | **Not run.** No device was connected (`flutter devices` lists Windows, Chrome, Edge). A profile APK builds (`build/app/outputs/flutter-apk/app-profile.apk`, 60.5 MB), ready for the Note10+. |
| Windows pen | Not run. No pressure-capable pen hardware. |

What counts as evidence below: "automated" means executed here; "device pending" means nothing is claimed.

---

## S1-1 Pressure-sensitive stroke

**Implementation.** `core/sample.dart`: `StrokeSample` (x, y in document space, `tMicros`, nullable pressure, tilt, azimuth), `normalizePressure`, `InkStroke` with strict JSON codec. `core/outline.dart`: pure-Dart outline builder (render-time only: decimation, 1-2-1 smoothing, per-sample radius from pressure, round caps from cubic arcs), output is flat path commands usable by Flutter and SVG. `flutter/input_adapter.dart` maps Flutter `PointerEvent` to samples. `flutter/probe.dart` records raw platform values per pointer kind.

**Normalization rule (documented source of each value).**

| Field | Source | Stored value |
|---|---|---|
| `pressure` | `PointerEvent.pressure`, `pressureMin`, `pressureMax` of the same event | `(raw - min) / (max - min)`, clamped to 0..1, full double, **not rounded**. `null` when the kind is not stylus/inverted stylus, when `max <= min` (what Flutter reports for a mouse), or when not finite |
| `tilt`, `azimuth` | `PointerEvent.tilt`, `PointerEvent.orientation`, stylus kinds only | as reported, else `null` |
| `x`, `y` | `PointerEvent.localPosition` through `ViewTransform.toDocument` | float64 document units |
| `tMicros` | `PointerEvent.timeStamp.inMicroseconds` | integer microseconds, platform monotonic clock |

**Tests and results (automated).**

| Test | Result |
|---|---|
| mouse, touch, unknown never carry pressure; `max <= min` gives null; clamp and non-finite handling | pass |
| value equals `(raw-min)/(max-min)` exactly, including a 0..1024 range and float32-origin values | pass |
| 10,003 random samples (float32-origin pressures, extreme magnitudes, `-0.0`, `5e-324`, `1.79e308`) serialize and parse back with identical values; re-encoding gives identical text | pass |
| missing pressure stays `null`; `0.0` stays `0.0` | pass |
| malformed samples (wrong arity, wrong type, fractional timestamp, bad kind, negative width) are rejected, not repaired | pass |
| Raster width measured from pixels, constant pressure p = 0, 0.5, 1 at zoom 0.25, 1, 8, 32: within 1 px of `base * (0.4 + 0.6 p) * zoom` | pass |
| Pressure ramp: width at four positions within 1.5 px of expectation | pass |
| Stroke without pressure: stable positive width at constant speed | pass |
| Dot area within 0.5 % of the circle area at zoom 32 (a 12-gon would be 2.3 % off); 4 % at zoom 1 where antialiasing dominates | pass |

**Visual check** (`results/sample-x6.png`, `sample.svg`, viewed): the pen loop thickens and thins smoothly with pressure and has round ends; the mouse loop (no pressure) has a nearly constant width from the speed heuristic; no polygon corners at 6x. Two limitations seen: (1) a synthetic sample-by-sample alternating zigzag is flattened by the two smoothing passes, so **corner preservation is needed** for sharp turns; (2) at 6x the outer edge of the pen loop shows faint unevenness from midpoint-quadratic smoothing over decimated samples.

**What this does not show.** The values a real S Pen delivers. The playground ("Copy input report") records, per pointer kind, event count, number of distinct raw pressure values, raw min/max, reported range, tilt and orientation ranges, hover distance, contact radius, buttons, device ids and median interval between moves. Do not assume 4096 levels; the report will show what Flutter receives.

**Decision.** Accept the sample model and the raw-values-in-document-space rule. Accept render-time outline generation in **pure Dart** (not in Flutter) because SVG export needs the same geometry; this revises ADR-0003 point 3. Revise: add corner-preserving smoothing before S3. Device evidence pending.

---

## S1-2 Pan/zoom coordinate stability

**Implementation.** `core/view.dart`, `ViewTransform`: `screen = doc * scale + offset` in float64, zoom range 0.01 to 64 (Flowchart's 0.05 to 8 is too narrow for ink), focal-point-preserving `zoomedAt`, `fit`.

**Results (automated).**

| Test | Result |
|---|---|
| 20,000 random view/points: `toDocument(toScreen(p))` within 1e-6 over scale 0.01..64 | pass |
| 1,000 random zoom and pan steps: worst focal drift **3.6e-12** document units | pass |
| 100,000 zoom-in/zoom-out pairs: accumulated drift **1.4e-11** px | pass |
| Clamping and `fit` centering | pass |

**Finding that changes the rendering design (measured on pixels).** A vertical line at far document x, drawn with the scene's offset in the root canvas matrix versus per-element float64 translation. Error is the distance of the stroke's pixel centroid from its exact position (software rasterizer in `flutter test`):

| Document x | Zoom | Root matrix error | Local frame error |
|---|---|---|---|
| 10,000 | 7.3 | 0.000 px | 0.002 px |
| 10,000 | 47.3 | 0.000 px | 0.002 px |
| 100,000 | 7.3 | 0.001 px | 0.002 px |
| 100,000 | 47.3 | **0.240 px** | 0.002 px |
| 1,000,000 | 7.3 | **0.500 px** | 0.002 px |
| 1,000,000 | 47.3 | 0.022 px (by chance) | 0.002 px |

Power-of-two zooms hid the problem; non-power-of-two zooms exposed it. Cause: the engine stores matrices and path coordinates as float32, so a large translation or large absolute coordinate loses sub-pixel accuracy. Fix, applied in `paintScene`: each element's path is stored in a local frame, and its translation is computed in float64 per frame (`elementTranslation`). The same-error table on the real GPU rasterizer was not collected; the Windows playground can be used to look for shimmer by zooming at a far coordinate.

**Decision.** Accept the transform and the local-frame rule (S2 spec: elements render in their own local frame; the canonical scene stays in document space). Clamp the supported document range and document it (the test covers 1e6).

---

## S1-3 Pointer arbitration

**Implementation.** `core/arbitration.dart`: pure `PointerArbiter` (no Flutter), turns `PtrEvent` into actions. Rules: pen contact draws, inverted pen erases, and cancels touch gestures already active; touch is ignored while the pen is down and for 400 ms after it lifts; optional contact-radius threshold (off by default); one finger pans, two pan and zoom, a third is ignored; mouse primary draws, middle pans, secondary opens a context menu; a system cancel of the pen discards the stroke; an unidentifiable pointer acts as a mouse only when alone and no pen was seen; finger drawing is opt-in and only if no pen was seen in the session.

**Results (automated).** 14 policy tests pass (all rules above, third finger, lift-one-finger without jump, never-accepted pointer events, determinism). 3 widget tests drive the real playground through Flutter's pointer pipeline: a pen stroke with pressure commits one stroke while a simulated palm is ignored (`ignored (pen down)`); one touch pans and does not draw; a mouse drag draws.

**Limits, stated plainly.**
- The policy cannot detect a palm. It applies rules to what the platform reports. On Android the OS may cancel touches itself when a pen approaches (the rule "system cancel discards the stroke" covers pen cancels), but whether and when depends on the device and firmware.
- `palmRadius` is off by default because no contact-size values from a real device exist yet. Flutter reports `radiusMajor` in logical pixels where the platform provides it.
- The 400 ms grace time is a design guess, not a measured value.
- Two-finger gestures, hover, S Pen button behavior and side-button erase are untested on hardware. Windows pen input is unverified.

**Decision.** Accept the architecture (pure, deterministic, testable policy; Flutter adapter). Thresholds are **not accepted** until the Note10+ run supplies contact sizes and cancel behavior. No palm-rejection claim is made.

---

## S1-4 Large-scene rendering

**Benchmark scene** (`core/generator.dart`, seed 1, deterministic): handwriting-like strokes, mean 100 samples (uniform 40 to 160), timestamps at an assumed 120 Hz, pressure on every sample, density 0.0009 strokes per square unit, plus 5 % rectangles and 5 % text. 1,000 strokes: 1,100 items, 99,819 samples, 1,054 units wide. 10,000 strokes: 11,000 items, 998,457 samples, 3,333 units wide. 100 samples at 120 Hz is 0.83 s, about one handwritten word. The 120 Hz rate is an assumption until the probe reports the real S Pen rate.

Strategies: **naive** (rebuild every outline every frame, root matrix), **cachedCulled** (cached local-frame paths, viewport bounds culling), **picture** (whole scene recorded once as a `Picture`, replayed). Scenarios: pan (3 s, circular path, scale 1), zoom (3 s, 0.15 to 4), continuous drawing (a growing live stroke, 2 samples per frame up to 800) either on its own layer or repainting everything.

**Frame results** (`results/bench-windows-profile.json`, run twice; the second run, after fixing the first-frame measurement, is shown; the first run's steady-state numbers agree within about 2 %). Times are ms of build plus raster per frame from `FrameTiming`; "record" is the time spent inside our `paint`.

| Scenario | Frames | p50 | p90 | p99 | max | Frames > 16.7 ms |
|---|---|---|---|---|---|---|
| 1k pan, naive | 87 | 28.4 | 30.3 | 32.1 | 33.8 | 85 |
| 1k pan, cachedCulled | 235 | 3.1 | 4.9 | 6.7 | 9.3 | 0 |
| 1k pan, picture | 233 | 3.0 | 5.5 | 9.1 | 11.2 | 0 |
| 1k zoom, cachedCulled | 227 | 8.0 | 24.8 | 33.8 | 39.0 | 39 |
| 10k pan, naive | 12 | 273.8 | 281.7 | 285.1 | 285.1 | 10 |
| 10k pan, cachedCulled | 218 | 18.0 | 20.1 | 25.4 | 28.9 | 148 |
| 10k pan, picture | 223 | 15.7 | 17.8 | 20.2 | 22.1 | 73 |
| 10k zoom, cachedCulled | 199 | 13.6 | 30.2 | 89.5 | 123.4 | 60 |
| 10k zoom, picture | 200 | 13.7 | 31.1 | 91.7 | 131.5 | 54 |
| 1k draw, live layer only | 309 | 9.1 | 10.5 | 12.9 | 13.5 | 0 |
| 1k draw, everything repainted | 306 | 10.5 | 11.7 | 14.8 | 15.2 | 0 |
| 10k draw, live layer only | 307 | 11.1 | 13.0 | 17.1 | 18.7 | 6 |
| 10k draw, everything repainted | 298 | 18.2 | 19.5 | 21.1 | 22.6 | 295 |

Load, serialization, memory:

| | 1,000 strokes | 10,000 strokes |
|---|---|---|
| Generate scene | 7 ms | 120 ms |
| JSON encode / decode (1M samples at 10k) | 91 ms / 71 ms | 960 ms / 596 ms |
| JSON size | 7.5 MB | **76.3 MB** |
| JSON + gzip (AOT, 1.7 s to compress at 10k) | 2.8 MB | 27.8 MB |
| Packed float64 columns, lossless | 2.5 MB | 24.8 MB |
| Packed + gzip | 1.9 MB | 18.8 MB |
| First frame, cold cache: cachedCulled (visible only) | 38 ms | 49 ms |
| First frame, cold cache: picture (all items) | 48 ms | 330 ms |
| First frame, naive | 49 ms | 300 ms |
| Process RSS after a cachedCulled run | about 185 MB | about 340 MB |
| Process RSS after a picture run | about 190 MB | about 430 to 520 MB (80 to 100 MB above cachedCulled) |

RSS includes garbage from the preceding JSON encode/decode and runtime baseline; treat it as an upper bound. No separate idle-app baseline was recorded.

**Index need (pure Dart, AOT, `results/index_bench.txt`; 1000x700 viewport, hit radius 6, eraser sweep 30 units):**

| Strokes | Cull linear | Cull grid | Hit linear | Hit grid | Erase linear | Erase grid |
|---|---|---|---|---|---|---|
| 1,000 | 6 us | 33 us | 4 us | 12 us | 29 us | 41 us |
| 10,000 | 86 us | 125 us | 37 us | 25 us | 114 us | 34 us |
| 30,000 | 252 us | 137 us | 97 us | 30 us | 267 us | 49 us |

**Interpretation.**
1. Caching and culling are required: 277 ms per frame (naive) versus 18 ms at 10k strokes; 28 ms versus 3 ms at 1k.
2. A separate live layer is required for large scenes: at 10k, repainting everything per input sample costs 18.2 ms (295 of 298 frames over 16.7 ms) versus 11.1 ms for the live layer alone.
3. A `Picture` cache gives about 13 % lower pan time at 10k but no culling, 11,000 cached items at the first frame (330 ms) and about 80 to 100 MB more RSS. Not worth it as the default. The picture and cachedCulled zoom results are the same, so zoom cost at 10k is raster-bound, not recording-bound.
4. 10k strokes at 74 Hz is **not smooth**: 18 ms per frame while panning, and 89 to 123 ms spikes when zooming out so that everything is visible. Needed later: level-of-detail at low zoom and possibly a raster tile cache. These are S3 work items and must be re-measured on Android.
5. A live stroke of 800 samples costs about 8 to 10 ms of raster per frame regardless of scene size. Typical strokes are shorter, but incremental live rendering (committing finished segments) is a candidate optimization.
6. Query cost does not justify a spatial index at this scale. On this CPU, linear viewport culling, hit testing and eraser sweeps take 37 to 267 us at 10k to 30k strokes, 1 to 2 % of a frame. A grid index only wins from about 10k (hit, erase) and 30k (cull). **Decision: no R-tree.** Revisit when Android numbers exist (a phone CPU is plausibly several times slower, which would put 30k strokes near 1 ms) and when 50k+ element scenes become a requirement.
7. **Storage is the largest finding.** Raw samples at 100 per stroke make a 10,000-stroke scene 76 MB of JSON, 1 second to encode. LifeFlow stores whole bodies per revision, so this would write that much on every save. The format must use a compact lossless sample encoding (packed binary or columnar, optionally compressed) and chunking or per-stroke storage must be evaluated in S2. The synthetic coordinates are full-entropy doubles, so gzip ratios are pessimistic for real data but not verified.

**What was not measured.** Input-to-photon latency (needs a camera or a high-speed capture; not available). Android and mobile GPU numbers. Mixed scenes with large images (no image rendering in the spike). Memory per element type.

**Decision.** Accept: cached local-frame paths, bounds culling, a separate live layer, per-element float64 translation. Reject for now: spatial index, whole-scene `Picture`. Revise: the format (compact sample encoding), plus add LOD and tile-cache evaluation to S3. The 10k-stroke scene is a stress case, not a smoothness guarantee.

---

## S1-5 Export without the visible UI

**Boundary.** `sketch_engine` owns scene data and everything pure, including outline geometry and the SVG writer. `sketch_flutter` owns `paintScene`, `PictureRecorder`, PNG, and (later) the PDF backend. `PictureRecorder`, `Picture.toImage` and `ui.Image` come from `dart:ui`: they need the Flutter engine, so PNG export **cannot** run in a plain Dart process, only in a Flutter app or `flutter test`. SVG can.

**Implementation.** `paintScene` is the one drawing routine; the editor painters and `renderSceneImage` both call it. The exporter builds its own cache and view transform from a region and a scale. No `RepaintBoundary`, widget, or screenshot. Scale is lowered to keep the longer side under 16,000 px. `core/svg.dart` writes SVG from the same `buildOutline` output and returns a list of unsupported items.

**Results (automated).**

| Test | Result |
|---|---|
| PNG bytes start with the PNG signature and decode; transparent export has alpha 0 in the corner; explicit background is opaque | pass |
| Exporting a region yields a smaller image than the whole scene | pass |
| Scale 1e6 is clamped, `clamped` flag set, both sides within the limit | pass |
| SVG contains one `rect` and one `path`, text is XML-escaped, output is byte-identical on repeat, nothing reported unsupported | pass |
| SVG path commands bound the painted Flutter path | pass |
| Playground export button calls the same code at 2x | not run on a device |

**Limits.** No SVG-to-raster comparison (no SVG rasterizer is in the dependency set), so SVG fidelity is checked structurally, not by pixel. No PDF backend yet. Fonts: text export uses the system default font in PNG and a font-size attribute in SVG, so text layout will differ between the two. Not tested with images, clipping or frames.

**Decision.** Accept. Add PDF (`pdf` 3.13.1, Apache-2.0, already used by LifeFlow `infrastructure`) in S6. Text layout parity between PNG, SVG and PDF is a known risk to be handled with explicit font metrics.

---

## Summary of decisions

| Spike | Result |
|---|---|
| S1-1 | Accept sample model and render-time pure-Dart outline. Revise: corner-preserving smoothing. Device pressure evidence pending. |
| S1-2 | Accept. Local-frame rendering is mandatory (measured 0.24 to 0.5 px error otherwise). |
| S1-3 | Accept the architecture. Thresholds and palm behavior pending device evidence. |
| S1-4 | Accept cache, cull, live layer. No spatial index. No whole-scene `Picture`. Revise format for size. LOD/tiles to evaluate. |
| S1-5 | Accept. PNG needs the Flutter engine, SVG does not. |

## Known gaps before ADRs can become Accepted

1. Android Note10+ run (pressure values, rates, contact radius, cancel behavior, performance).
2. Android performance numbers for the benchmark scenes.
3. Raster backend of the Windows run and the same alignment measurement on the real GPU rasterizer.
4. Format size strategy for large scenes.

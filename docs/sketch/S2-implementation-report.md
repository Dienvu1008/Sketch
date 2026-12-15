# Phase S2: Sketch engine foundation, implementation report

Date: 2026-12. Windows 11 Pro (build 26300), Intel i5-12400F (6 cores, 12 threads), 15.8 GB RAM, NVIDIA RTX 5060, 1920x1080 at 74 to 75 Hz. Flutter 3.47.2, Dart 3.13.2. Windows rendering backend: **Impeller (OpenGLES)**, read from the engine's startup log. Android: nothing measured, no device was connected. Windows pressure pen: unverified.

Nothing was committed, pushed or published. LifeFlow was not touched. `git init` was run only in `D:\Workspace\Sketch`.

## 1. What was built

| Package | Role | Size (lines of Dart, lib only) |
|---|---|---|
| `packages/sketch_engine` | pure Dart engine, no dependencies | about 4363 |
| `packages/sketch_flutter` | Flutter renderer, painters, export, pointer adapter | about 401 |
| `example` | manual-testing app and benchmark runner | about 1117 |
| `spikes/s1` | S1 prototypes, untouched except for the S1 results; not imported | n/a |

Engine modules: `geometry` (Rect, Affine, rigid Frame, ViewTransform), `samples` (StrokeSample, columnar immutable InkData, pressure normalization), `brush` (BrushConfig, SmoothingConfig, PressureResponse), `outline` (path commands, corner detection, outline builder), `model` (AssetRef, ResourceRef, seven element types, Layer, Scene, CanvasSettings), `document`, `ops` (operations, working copy, edit builders, SketchEditor), `validate`, `codec_json`, `codec_binary`, `render` (walker, sinks, shape geometry), `svg`, `input` (raw events, arbiter, stroke recorder), `hit`.

Element types: ink stroke, shape (rectangle, rounded rectangle, ellipse, triangle, polygon, line, arrow, freeform), text, sticky note, image (asset reference with crop), frame, group. **Connectors are not implemented** (listed in the original brief; deferred, see section 13). Layers carry name, visibility, lock, opacity, order.

Not built, by scope: any editor UI beyond the example, text editing, image loading and insertion, PDF export, templates, search, LifeFlow integration, partial stroke erase.

## 2. Quality gates

| Gate | Evidence |
|---|---|
| Deterministic scene serialization | Tests: encode, decode, encode gives identical JSON text; container bytes identical on repeat and after a decode/re-encode round trip; generator and benchmark scenes deterministic by seed |
| Exact preservation of raw samples | 10,003 random samples (float32-origin pressure, sparse tilt and azimuth, `-0.0`, `5e-324`, `1.8e308`, int64 extremes) identical bit for bit through the binary block; JSON round trip compares `toString` and values; 1,001 moves leave the sample columns the same object |
| Stable local-frame transformations | Software rasterizer: error 0.002 px at 1e4 to 1e7. Real Windows GPU (Impeller): 0.0 px, where a root matrix gives up to 34.6 px (ADR-0004) |
| Corner-preserving geometry | Apex test: -4.0 vs ideal -4.0 (uniform -2.2); recall 98 to 100 % at 55 degrees; 0 false corners in 3,000 smooth strokes (ADR-0009) |
| Undo/redo | 18 operation tests plus a randomized property test: 25 seeds x 60 random operations, scene valid after every step, undo-all returns the exact initial scene text, redo-all the exact final text |
| Validation and errors | 8 validation tests; every decode failure carries path, code and message; truncation, bit-flip and header-corruption fuzz tests only ever raise `SketchFormatException` or `UnsupportedFormatVersion` |
| Benchmarks | Storage, memory, operations, smoothing (AOT), rendering (Windows profile, 10,000 strokes), sections 8 to 10 |
| Storage comparison | ADR-0005 |
| Tests and analyzers | Section 12 |

## 3. Decisions adopted from S1, as implementation

- Raw samples preserved; outlines derived at render time (`InkData` holds float64 columns; `buildOutline` is a function of samples + brush).
- Local-frame rendering: `FlutterRenderSink.beginElement` computes each element's matrix in float64; no root translation. Regression tests at 1e4, 1e5, 1e6, 1e7 and zooms 7.3 and 47.3, plus rotation, plus group moves.
- Outline generation in pure Dart; SVG uses the same numbers as Flutter (tested to 0.0006).
- Corner-preserving smoothing implemented and compared with two alternatives (ADR-0009). In S2 the detector gained a scale-consistency test after the first benchmark showed 12.3 % of smooth tight strokes with a false corner.

Design change made during S2 for a measured reason: the first `Batch` applied operations to immutable scenes one at a time, copying the element map per operation; moving 100 of 1,000 elements took 6.9 ms. Operations now run on a `SceneWorkingCopy` created once per batch (0.125 ms for the same case) and a failed operation discards it, so batches stay atomic.

## 4. Input pipeline (device-dependent behavior kept provisional)

Raw events, normalization, pressure response and arbitration are four separate pieces (ADR-0008). Nothing time-based or size-based is on by default: `palmGraceMicros = 0`, `palmRadius = null`. The 400 ms value exists only as a named, labelled-provisional constructor. The engine does not detect palms and no palm-rejection claim is made. Everything depending on Note10+ behavior is listed in section 14.

## 5. Tests (all executed; commands in `tools/check_all.ps1`, log in `docs/sketch/results/s2-checks.txt`)

| Suite | Tests | Result |
|---|---|---|
| `sketch_engine` (`dart test`) | 116 | all passed |
| `sketch_flutter` (`flutter test`) | 36 | all passed |
| `example` (`flutter test`) | 4 | all passed |
| `spikes/s1` (historical) | 49 | all passed |
| Analyzers (`dart analyze`, `flutter analyze` x3) | n/a | no issues |
| `tools/check_engine_purity.dart` | 15 files | OK |

What these cover: geometry; samples and normalization; outline (determinism, widths from pixels at four zooms, dots, tapers, LOD, scale, property test that outlines stay inside element bounds for random strokes and brushes); corner detection; smoothing comparison; scene operations (add, remove, replace, z-order, layers, groups, nested groups, rotated ungroup, transactions, rollback, history bounds, random sequences); validation; JSON and binary codecs (exactness, determinism, unknown fields, version refusal, migration mechanism, malformed input, fuzz); walker and SVG export; arbitration; recorder rebasing; hit testing; Flutter raster accuracy; export (signature, alpha, background, region, frame region, clamp, missing images, identical to editor pixels); painters; adapter; example pages driven through the pointer pipeline.

What they do not cover: any real stylus, any Android behavior, any GPU other than the Windows one in the benchmark, text and font fidelity across PNG/SVG, image decoding, large-image limits.

## 6. Element model and operations in numbers

Operations are primitives (`AddElement`, `RemoveElement`, `ReplaceElement`, `MoveElement`, layer operations) composed into `Batch`es by builders (`Edits.remove`, `translate`, `zOrder`, `moveToLayer`, `group`, `ungroup`, `deleteLayer`). Each returns its exact inverse, so undo restores identities, z-positions and the same element objects (tested with `same`). `SketchEditor` adds transactions (one gesture is one step), rollback, a step limit (500) and a byte budget (128 MB) for history.

Costs (AOT, 30-sample strokes, microseconds): add one stroke 134 / 1,451 / 9,744 at 1,000 / 10,000 / 50,000 elements; delete one 150 / 2,247 / 14,852; move 100 elements 125 / 1,439 / 9,916; group 50: 627 / 8,206 / 47,813; full validation 573 / 5,896 / 35,762 (`docs/sketch/results/ops_bench.txt`). Cost grows linearly because each edit copies the element map. At 10,000 elements every edit is under 10 ms; at 50,000, a single delete or add approaches 10 to 15 ms. A persistent map is the remedy if needed (ADR-0007).

## 7. Rendering

See ADR-0006 and ADR-0007. In short: one walker and three sinks (Flutter, SVG, recorder); lazy cached paths; element-local matrices; LOD and tiny-element skipping implemented as options, off by default.

## 8. Storage encoding

See ADR-0005. Recommendation: SKCH container (canonical structure JSON + per-stroke columnar blocks + CRC-32), compression left to the persistence layer. Not declared stable. On 10,000 strokes (998,231 samples): JSON 80.0 MB, container 30.2 MB (18.4 MB gzipped), fixed-width float64 records 45.7 MB. Container encode 189 ms and decode 240 ms against JSON 1,020 and 694 ms. Loaded: +97 MB (columnar) versus +151 MB (objects) versus +188 MB (JSON). One stroke is readable in about 100 us after a 130 ms open; a revision after a move needs 0 new sample bytes.

## 9. Smoothing

See ADR-0009. Visual review of `docs/sketch/results/s2-smoothing-compare.png` (rows: none, uniform, corner-preserving; columns: zigzag, check mark, loop with tail, noisy square, 3x): the noisy square is visibly wobbly with `none` and clean with both smoothing modes; the zigzag apexes and the check mark's vertex are slightly blunter in the uniform row than in the corner-preserving row, a difference of about 1.8 units on a 6-unit pen that is small at this zoom. Smooth shapes look the same in all rows. Real handwriting was not available.

## 10. Performance investigation (zoom-out), measured

Full analysis in ADR-0007. Reproduce:

```
cd example
flutter build windows --profile --dart-define=AUTO=bench --dart-define=SUITE=zoom2 --dart-define=OUT=D:/path/result.json
build\windows\x64\runner\Profile\sketch_example.exe
```
Suites: `core` (first frame, pan, zoom, drawing over 1,000 and 10,000 strokes), `zoom` (static sweeps over 8 scales and 4 render variants, dynamic zoom cold and warm cache), `zoom2` (palette test, harder LOD, tile-and-color batching, bitmap proxy), `precision` (GPU alignment), `all` (all but `precision` is included in `all`? no: `all` runs core, zoom, zoom2 and precision). Engine-side: `dart compile exe packages/sketch_engine/benchmark/<name>.dart` for `storage_bench`, `memory_bench` (run `prepare` first), `ops_bench`, `smoothing_bench`.

Headline results (10,000 strokes, 74 Hz display, 13.5 ms budget, run 1):

- Pan at scale 1: 18.6 ms p50 (about 900 strokes visible). Over budget in every run (18.6 and 32.9 ms).
- Static scale 0.15, all strokes visible: 344 ms per frame. 2 million path verbs. The cost is per path drawn and tracks raster time; a warm path cache does not help; overdraw is low; paint diversity does not matter.
- Level of detail removes 2.4 to 11x verbs but only 20 to 45 % of raster time.
- Tile-and-color batching: 25 ms (run 1) or 11 ms (run 2) at scale 0.15; with semantic costs (z-order across colors, translucent merging, build time).
- Gesture bitmap proxy: 0.5 to 0.7 ms raster per frame while zooming; re-render 22 to 256 ms after the gesture.

Run-to-run variance on this machine reached 2x (same binary), so the conclusions are the ratios, which were stable. Android is unmeasured.

## 11. Dependency and license report

| Package | Runtime dependencies | Dev dependencies |
|---|---|---|
| `sketch_engine` | none | `test` ^1.25, `lints` ^5 |
| `sketch_flutter` | `flutter`, `sketch_engine` (path) | `flutter_test`, `flutter_lints` ^5 |
| `example` | `flutter`, `sketch_engine`, `sketch_flutter` (paths), `cupertino_icons` (generated) | `flutter_test`, `flutter_lints` |

No third-party runtime package was added. `test`, `lints`, `flutter_lints` are BSD-3-Clause. `cupertino_icons` is MIT and comes from the Flutter template; the engine and renderer do not use it, and it can be dropped from the example. No new license-policy question arises for LifeFlow from S2. `pdf` (Apache-2.0) will be needed for PDF export in S6; `dart:io` gzip is used only in benchmarks, never in the engine.

## 12. Verification record

`powershell -File tools/check_all.ps1` (log: `docs/sketch/results/s2-checks.txt`):

```
engine purity                      OK    engine purity OK (15 files)
sketch_engine analyze              OK    No issues found!
sketch_engine test                 OK    00:00 +116: All tests passed!
sketch_flutter analyze             OK    No issues found!
sketch_flutter test                OK    00:00 +36: All tests passed!
example analyze                    OK    No issues found!
example test                       OK    00:03 +4: All tests passed!
spike s1 test (historical)         OK    00:05 +49: All tests passed!
```
Later additions after that log (benchmarks, the smoothing image test) were run individually; rerun `check_all.ps1` after any change.

Android: `flutter build apk --profile` for `example` succeeds (61.0 MB). Not installed anywhere.

## 13. Known limitations

- Connectors, partial stroke erase, text editing, image loading, PDF, templates, search not implemented.
- `Int64List` makes the engine native-only (not Flutter web); acceptable for the Windows and Android targets.
- Scene edits are O(n) (map copy) and the per-frame walker traversal is 1.5 ms at 10,000 elements and 8 ms at 50,000 (ADR-0007).
- Group opacity is per-leaf, not composited.
- SVG fidelity is verified structurally, not by pixels; text layout will differ between PNG and SVG.
- The benchmark scene is synthetic: handwriting-like strokes at an assumed 120 Hz.
- Run-to-run variance up to 2x on Windows.
- The structure part of the container repeats the brush per stroke (445 bytes per element).
- Only the Windows Impeller/OpenGLES backend has been exercised on a real GPU.

## 14. Status of decisions

| Decision | ADR | Status | Waiting for |
|---|---|---|---|
| Repository layout | 0001 | Accepted (owner) | n/a |
| No shared canvas core now | 0002 | Accepted (owner); Mindmap NOT INSPECTED | Mindmap source |
| Native engine, raw samples, pure-Dart outline | 0003 | Proposed, evidence complete | owner review |
| Element-local samples, rigid frames, local-frame rendering | 0004 | Proposed, evidence complete (Windows GPU + software) | owner review; Android GPU check |
| Canonical storage encoding | 0005 | Proposed, **not stable** | real S Pen captures, LifeFlow revision design, shared style table, Android decode times |
| Render boundary and caching | 0006 | Proposed, ready | owner review |
| Large scenes and zoom-out | 0007 | Proposed, blocked | Android numbers; gesture-proxy spike |
| Input pipeline and arbitration | 0008 | Proposed, architecture only | Note10+ data for every threshold |
| Corner-preserving smoothing | 0009 | Proposed | real handwriting |

## 15. Unresolved decisions for the owner or for later phases

1. Is the recommended container acceptable as the canonical form, or does LifeFlow prefer per-stroke storage (S5)? Freeze nothing until real captures exist.
2. Gesture bitmap proxy as the first S3 spike, versus batching, versus accepting current performance for scenes under 1,000 visible strokes.
3. Default LOD policy (1.5 px below scale 1): enable after a visual check on real handwriting.
4. Persistent map and a cached bounds table for very large scenes (above about 20,000 elements): only if the product needs them.
5. All device thresholds (grace, contact radius, gamma) after the Note10+ run.
6. Connectors: in S4 with the whiteboard work, or earlier.
7. Fresh LifeFlow test baseline before any S5 change (the numbers in S0 are historical, from the Flowchart F0 report).
8. A benchmark protocol (dedicated state, at least three process runs, median and range) before performance targets are written down.
9. Whether `cupertino_icons` stays in the example.

# Phase S3: gesture bitmap proxy and the Freehand Editor

Date: 2026-12. Machine for every number here: Windows 11 Pro build 26300, Intel i5-12400F, 15.8 GB RAM, NVIDIA RTX 5060, display 75 Hz (13.5 ms budget), Flutter 3.47.2, Dart 3.13.2. Rendering backend **Impeller (OpenGLES)**, read from the engine log. Builds: AOT for engine benchmarks, Flutter **profile** for rendering benchmarks, window 1264x625 logical px at DPR 1.0.

**Android: nothing measured. No device input has been validated.** A profile APK is ready for the Note10+ (section 9).

Not committed or pushed. LifeFlow unchanged (`172dd76`, clean working tree).

## 1. Order of work, as instructed

1. Storage improvements to SKCH and their measurements (owner point 1).
2. The gesture bitmap proxy spike, measured, and the decision (ADR-0011), before integrating it.
3. Level of detail redefined and evaluated visually (ADR-0010).
4. The Freehand Editor on the engine (controller and canvas in `sketch_flutter`, host page in `example`).

## 2. Storage (ADR-0005, still Proposed and not frozen)

- **Style table:** `brushes` holds each distinct brush once. Strokes refer to it by index, with width as the only override. The structure shrank from 4,458 KB to 2,495 KB at 10,000 strokes, and the container from 30.2 to 28.3 MB.
- **Per-block CRC-32** in the block table. A damaged block is reported on its own, with its index, even when the whole-file CRC is skipped.
- **`requires` feature list:** unknown features are refused with `UnsupportedFeature` and never loaded partly.
- **Validation:** lying lengths, blocks past the end and missing block references each fail with a code and a path.
- **Open versus decode, measured separately:** at 10,000 strokes, opening takes 103 ms (86 of them the whole-file CRC) or 19 ms without the whole-file CRC. One stroke then decodes in 31 µs. The whole document decodes in 305 ms and encodes in 284 ms.
- **Parts API:** `encodeDocumentParts` and `assembleContainer` let a host replace one block and keep the others byte-identical (tested).
- **Cost of the changes:** container encode went from 189 to 281 ms, because of block hashing and style keying.
- **Compression:** gzip stays outside the codec, as decided.

## 3. Gesture bitmap proxy (ADR-0011)

Measured at 1,000, 10,000 and 50,000 strokes and at scales 1, 0.25 and 0.05, in two process runs. The full tables are in the ADR.

| | Vector | Proxy |
|---|---|---|
| Pan, total frame p50 | 19 ms (1k) to 949 ms (50k, scale 0.05) | 9.1 to 10.1 ms at every size |
| Raster p50 during pan or zoom | 4 to 537 ms | 0.6 to 0.8 ms |
| First gesture frame (engine span, median of 5) | 22 to 262 ms; not measurable at 50k/0.05 | 6.7 to 29 ms when the bitmap already exists |
| Bitmap captured on demand at gesture start | n/a | 25 to 628 ms, worse than vectors for large scenes, **so it is never done** |
| Back to accurate rendering | one ordinary frame at the new view | same |
| Capture at idle (warm path cache) | n/a | 16 ms (1k) to 680 ms (50k, scale 0.05) |
| Drawing a live stroke over 10k strokes | 24.0 / 22.7 ms | 9.8 / 10.3 ms |
| Dragging 20 selected strokes over 10k | 26.1 / 25.6 ms | 10.6 / 10.3 ms (unselected strokes as bitmap) |

- **Memory:** the bitmap is a GPU texture and process RSS does not see it (0 MB change in every configuration). The sizes reported are therefore computed: 12.1 MB for this window, 37.6 MB for a Note10+-class phone plan, 62.5 MB for a 2560x1600 tablet. The limit is 64 MB and only one image exists at a time.
- **Quality:** at the capture view the bitmap matches vectors (mean difference 0.005). At zoom ratio 2 it is visibly softer (`s3-proxy-quality-ratio-2.0.png`), so it is used only while moving.
- **Invalidation:** any change to the scene object invalidates the bitmap, as does a change of viewport, pixel ratio, zoom ratio outside 0.25 to 2, or coverage under 40 %. Tested.

**Decision:** integrate it, captured 250 ms after the view settles, only for scenes of 1,500 or more elements, and never captured at gesture start. Tile batching is not implemented and remains a fallback under the owner's z-order rule.

**Benchmark harness bug found and fixed during the spike:** a first version measured zoom with an absolute scale, which defeated the proxy's ratio check. Frames with unmatched timings produced NaN, which made the JSON report fail and the app hang. Unmatched values are now reported as `null`.

## 4. Level of detail (ADR-0010)

- **Definition:** LOD now has exactly one meaning, a maximum screen-space deviation of the centerline (Douglas-Peucker). It keeps corners, pressure changes and end points, and never removes a stroke. It is tested in 14 property and hazard tests.
- **Visual check on synthetic hazards:** from 1 px, small loops collapse into dots, e-loops dent and commas lose their curve. Ink kept is 88.9 % at scale 1 and 76.8 % at scale 0.25.
- **Cause:** the bound holds for the centerline, not for the rendered outline.
- **Decision:** no default is proposed. LOD stays an experimental flag, off. Export always uses full fidelity (tested).

## 5. Freehand Editor (scope as approved)

**`sketch_flutter`** gains `SketchEditorController`, `SketchCanvas` and `SketchToolbar`.

- **Document lifecycle:** `newDocument`, `load`, `snapshot`, `encode`, `markSaved` and `rename`. The dirty flag compares scene identity and title.
- **Navigation:** pan (finger, middle mouse, pan tool, trackpad), pinch, wheel zoom around the pointer, fit to content, 100 %.
- **Input:** mouse, touch and stylus through the existing adapter and arbiter, with defaults unchanged. A system cancel discards the stroke in progress.
- **Brush:** type, color, width (screen pixels, converted to document units when the stroke starts), opacity, plus provisional smoothing and pressure gamma.
- **Drawing:** strokes are committed as one undo step when the gesture ends. Drawing on a locked or hidden layer is refused with a notice.
- **Selection:** tap, marquee, drag-move (one translate operation on release, samples untouched), delete, select all.
- **Erasing:** the whole-stroke eraser and the pen's eraser end, in one undo step per gesture; a cancel rolls back.
- **History:** undo and redo through the buttons and Ctrl+Z, Ctrl+Y and Ctrl+Shift+Z.
- **Keyboard:** tool keys P, E, V and H; Delete, Escape, 0 and 1. Keys go only to the focused canvas.
- **Layers:** visibility, lock and active layer, plus add layer, in a sheet.

**Example app** gains `EditorPage` and `DocumentStore`.

- **Save, Save as, Open and Rename** on `.skch` files. On Android files go to app-specific external storage, so they can be pulled over USB.
- **Atomic save:** the bytes are written to a temporary file, read back and verified, then renamed over the target. A failed save leaves the previous file (tested).
- **Unsaved changes:** the guard covers New, Open and leaving the page, with Save, Discard and Cancel.
- **Errors:** damaged, newer-version and unknown-feature files are refused with an explanation and left unchanged (tested).
- **Diagnostics export:** writes `environment.json` (app version, commit marker, OS, screen, refresh rate, active provisional settings), `input-report.json` (raw pressure statistics per pointer kind), `capture.json` (raw samples) and `capture.skch`.
- **Provisional settings sheet:** smoothing, gamma, arbitration rules, proxy on or off, and experimental LOD.

Left out, as instructed: partial erasing, text, images, PDF, templates, search, connectors and whiteboard features.

## 6. Test evidence (executed; log `docs/sketch/results/s3-checks.txt`)

| Step | Result |
|---|---|
| Engine purity (imports) | OK, 15 files |
| Package boundaries (new `tools/check_boundaries.dart`) | OK: `sketch_flutter` imports only Flutter, engine and itself, and depends on `flutter` and `sketch_engine`; the engine has no runtime dependencies; no LifeFlow references |
| `sketch_engine` analyze / test | clean / **140 passed** (S2: 116; new: storage 11, LOD 14, arc test kept) |
| `sketch_flutter` analyze / test | clean / **68 passed** (S2: 36; new: editor 18, proxy 11, visual 3) |
| `example` analyze / test | clean / **10 passed** (S2: 4; new: host page 6) |
| `spikes/s1` (historical) | 49 passed |

The editor tests drive synthetic pointer events through Flutter's pipeline. They prove the wiring and the editing rules, not real stylus behavior.

## 7. Visual regression results

| Check | Result | Artifact |
|---|---|---|
| Editor painter versus export at the same view | identical: mean difference < 0.01, no pixel off by > 32 | test only |
| Export with and without the editor LOD flag | byte-identical pixels | test only |
| Proxy versus vector, zoom ratios 0.25 to 3 | table in ADR-0011 | `s3-proxy-quality.txt`, `s3-proxy-quality-ratio-0.5.png`, `-2.0.png` |
| LOD versus full on handwriting hazards | table in ADR-0010; small loops fail from 1 px | `s3-lod-visual.txt`, `s3-lod-hazards-scale-*.png` |

These use the software rasterizer of `flutter test`. No GPU-side visual comparison was made, apart from the S2 alignment measurement.

## 8. Dependencies

`path_provider` ^2.1.5 (resolved 2.1.6) was added to the **example app only**, for the app documents and external files directories. It pulled in **23 new hosted packages** compared with the S2 commit, as read from `example/pubspec.lock`. An earlier draft of this report listed only 11 and missed the FFI and JNI chain; this list is the corrected one:

| Packages | License | Publisher |
|---|---|---|
| `path_provider` 2.1.6, `path_provider_android` 2.3.1, `path_provider_foundation` 2.6.0, `path_provider_linux` 2.2.2, `path_provider_platform_interface` 2.1.3, `path_provider_windows` 2.3.0, `plugin_platform_interface` 2.1.8, `xdg_directories` 1.1.0 | BSD-3-Clause | flutter.dev |
| `jni` 1.2.1, `jni_flutter` 1.1.0, `jni_util` 1.0.0, `objective_c` 9.5.0, `ffi` 2.2.0, `hooks` 2.0.2, `code_assets` 1.2.1, `record_use` 0.6.0, `crypto` 3.0.8, `logging` 1.3.0, `args` 2.7.0, `platform` 3.2.0 | BSD-3-Clause | dart.dev |
| `package_config` 3.0.0, `pub_semver` 2.2.1 | BSD-3-Clause | tools.dart.dev |
| `yaml` 3.1.4 | MIT | tools.dart.dev |

`jni` is registered as an FFI plugin in `example/windows/flutter/generated_plugins.cmake`, a generated file. It probably explains part of the APK size growth (section 9; not investigated). `sketch_engine` and `sketch_flutter` still have no third-party runtime dependencies (enforced by `tools/check_boundaries.dart`). LifeFlow does not consume the example app, so none of this reaches LifeFlow's FF-ARCH-07 inventory. If LifeFlow later needs a file directory, it already has its own.
## 9. Android build for the owner

`example/build/app/outputs/flutter-apk/app-profile.apk`, profile mode, 83.9 MB, SHA-256 prefix `0253B7A0ADD05FE9`, application id `dev.sketch.sketch_example`. It is stamped `fb55095-uncommitted-S3`: built from the uncommitted S3 tree, so that stamp identifies it in reports. A size of 67.1 MB was seen on the previous identical build; the difference was not investigated. Steps 7 to 13 are mapped to the editor in `docs/sketch/device-checklist.md`, section "S3 build".

## 10. ADR status after S3

| ADR | Status | Why |
|---|---|---|
| 0001 layout, 0002 no shared canvas core | Accepted (owner) | unchanged |
| 0003 native engine, 0004 local frames, 0006 render boundary | Proposed, evidence complete, ready for review | not accepted only because the owner has not reviewed them; nothing device-dependent |
| 0005 SKCH | Proposed, **not frozen** | waits for real S Pen captures and contract review |
| 0007 zoom-out performance | Proposed | Windows only; static rendering of a zoomed-out large scene is still slow |
| 0008 input and arbitration | Proposed | no physical input evidence |
| 0009 smoothing | Proposed | no real handwriting |
| 0010 LOD | Proposed, recommendation: keep off | fails the visual check |
| 0011 gesture proxy | Proposed | Windows evidence complete; Android unmeasured |

## 11. Known limitations

- The first accurate frame after a large zoom-out is still slow (Windows: 140 to 180 ms at 10,000 strokes, scale 0.25). The proxy hides motion, not rest.
- An idle capture at 50,000 strokes takes about 0.5 s on the raster thread. A gesture started during it may stutter (not measured).
- While a user writes continuously, each committed stroke invalidates the bitmap, and a recapture of about 70 ms at 10,000 strokes can fall between strokes. Its effect on the next stroke's first frames was not measured.
- A selection drag draws vectors unless a bitmap of the unselected strokes already exists, which it never does at drag start (by design: no capture at gesture start).
- Dirty tracking is by identity: undoing back to the saved state still counts as unsaved (conservative, tested).
- The width slider is in screen pixels, so the same setting gives thinner strokes in document units when zoomed in. This is intentional and documented in the code.
- No text editing, images, PDF or templates (scope).
- All storage and smoothing data is synthetic.

## 12. Remaining risks and open decisions

1. Android performance and GPU memory for the proxy (texture size limits on the Note10+ are unknown).
2. Real S Pen data for SKCH, normalization, smoothing and corner detection.
3. Whether a compact binary structure is needed for very large documents (155 ms JSON parse at 50,000 strokes).
4. A rendered-outline bound if LOD is ever resumed.
5. Rest-state rendering of very large zoomed-out scenes (tile cache or batching under the z-order rule), if the product needs scenes of that size.
6. Before S5: a fresh LifeFlow baseline (not run in S3, as instructed).

## 13. Proposal for S4 (for your review, not started)

The whiteboard layer on the same editor: shapes, text and sticky notes with inline editing, images through the host asset resolver, transform handles (resize, rotate), group and ungroup in the UI, copy and paste, z-order commands, frames, and true connectors (endpoints attached to elements, routing, labels) as distinct from lines and arrows. I'd fold the Note10+ results in first if they arrive before S4 starts.

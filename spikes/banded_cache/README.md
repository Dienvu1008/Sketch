# SPIKE (S4-4 B2): banded layered scene cache

Status: **experimental, isolated, not production.**
- Nothing here is used by `sketch_engine` or `sketch_flutter`.
- ADR-0016 is unchanged; a change to it is not accepted yet.
- The owner reviewed the first results, and the spike stays separate.

## Question
The production cache (ADR-0016) keeps one contiguous live range between a "below" and an "above" bitmap. When what moves is spread across the z-order, for example a shape and its connectors, each placed just above a distant object, the range exceeds `maxLive` (400). Every frame is then drawn as vectors: 40–61 ms p50 on the Note10+ at 10,000 elements (S4-4 report).

Can several bands fix that, without changing the stacking order?

## Design (`lib/banded_spike.dart`, `BandedCacheSpike`)
- **Bands:** the paint order is split into segments. The live elements stay at their positions. Every run of non-live elements between two live ones, and before the first and after the last, is one bitmap band.
- **Drawing:** a frame draws band 0, the live run, band 1, and so on, all source-over in sequence. Source-over is associative, so this equals drawing every element in order, up to the rounding of each band image. Global stacking order, transparency and alpha compositing are unchanged.
- **Off-screen bands:** a band with nothing on screen gets no bitmap. The first band always carries the background.
- **Scope:** the bands are derived, valid only for the exact scene and view they were captured for. The scene is not modified. Connector attachment and undo/redo are not involved; the live elements are drawn by the scene walker with the same `transformOf` the editor uses.

## Harness
- **Scene:** the same as the S4-4 connector suite, using `editorScene` and `connectorScene` from `example/lib/editor_bench.dart` with the same generator sequence. The hub shape with five attached connectors therefore spans 1,419 z positions at 10,000 elements and 117 at 2,000. The four image elements have no decoded bitmaps here and draw as placeholders, so frames are somewhat cheaper than in the editor.
- **Drive:** the committed layer only (no editor overlay), with the hub's translation changed once per frame for 2 s.
- **Modes compared in the same process:**
  - **vector:** what production does now at this span;
  - **banded;**
  - **contiguous:** the production below/above structure with one range from the lowest to the highest moving element, `maxLive` ignored. This shows what raising `maxLive` would do, and the rounding the current cache has at the same place.
- **Pixel check:** one frame at a fixed drag offset, banded and contiguous each against vectors, compared per channel.

### Reproduce
- **Windows:**

  ```
  cd spikes/banded_cache
  flutter build windows --profile --dart-define=OUT=<absolute path>/result.json
  build/windows/x64/runner/Profile/banded_cache_spike.exe
  ```

- **Android** (phone unlocked and idle):

  ```
  adb shell mkdir -p /sdcard/Android/data/dev.sketch.banded_cache_spike/files
  flutter build apk --profile --dart-define=OUT=/sdcard/Android/data/dev.sketch.banded_cache_spike/files/result.json
  adb install -r build/app/outputs/flutter-apk/app-profile.apk
  adb shell monkey -p dev.sketch.banded_cache_spike -c android.intent.category.LAUNCHER 1
  adb pull /sdcard/Android/data/dev.sketch.banded_cache_spike/files/result.json
  ```

- **Test:** `flutter test` (band segmentation, and banded equal to vectors on a simple translucent fixture).

## Results
`results/note10plus-run{1,2,3}.json` and `results/windows-run{1,2}.json` were produced by this project, as committed. The runs were synthetic and automated, with no physical input.
- **Note10+:** SM-N975F, Android 12, 60 Hz, DPR 4. Each run started unlocked and idle on the launcher; the spike app was uninstalled afterwards.
- **Windows:** RTX 5060, 75 Hz, DPR 1.

`results/earlier-in-example-app/` holds the first runs, made with the same code inside the example app before the move: Windows ×2, Note10+ ×3. They agree with the results below.

### Note10+, n = 10,000 (z span 1,419, 6 live elements)
fps; p50 / p95 / worst ms

| Mode | run 1 | run 2 | run 3 |
|---|---|---|---|
| vector (current fallback) | 29.2; 43.8 / 58.4 / 61.3 | 29.2; 45.3 / 58.5 / 76.6 | 28.8; 48.1 / 60.9 / 67.8 |
| **banded** | **57.2; 10.1 / 42.5 / 72.5** | **59.9; 11.2 / 19.3 / 29.9** | **59.8; 11.5 / 18.3 / 28.2** |
| contiguous (1,419 live) | 58.7; 14.0 / 23.4 / 25.8 | 58.1; 14.3 / 23.0 / 62.0 | 57.8; 15.0 / 29.9 / 34.4 |

### Note10+, n = 2,000 (z span 117)

| Mode | run 1 | run 2 | run 3 |
|---|---|---|---|
| vector | 54.8; 21.3 / 44.9 / 107.5 | 54.7; 16.3 / 44.8 / 73.6 | 54.2; 15.0 / 49.2 / 92.9 |
| banded | 59.8; **23.4** / 25.1 / 30.4 | 59.8; 7.0 / 10.9 / 18.0 | 59.8; 7.6 / 10.7 / 19.8 |
| contiguous | 59.9; 8.1 / 12.2 / 15.8 | 59.9; 8.5 / 12.7 / 16.2 | 59.9; 9.1 / 13.1 / 15.2 |

### Windows, n = 10,000
- vector: 11.5–11.7 ms p50;
- banded: 1.8–2.0 ms p50, about 3.0 ms p95;
- contiguous: 3.3–3.6 ms p50.

### Memory and capture

| | Note10+ (DPR 4) | Windows (DPR 1) |
|---|---|---|
| Banded: 3 bands, all with a bitmap | 47.8 MB (15.9 MB per full-screen band); RSS +87–88 MB | 9.6 MB |
| Contiguous: 2 bitmaps | 31.9 MB | 6.4 MB |
| Banded capture | 53–81 ms | 12–17 ms |
| MemAvailable during the runs | 2.4–2.8 GB | (none on Windows) |

### Pixel fidelity
Compared with vectors, at one frame:

| | banded | contiguous |
|---|---|---|
| Note10+, n = 10,000: pixels differing by more than 8 (out of 3.9 million) | 664 | 635 |
| Note10+, n = 2,000 | 332 | 333 |
| Windows, n = 10,000 (out of 0.8 million) | 948 | 937 |
| Largest channel difference | 64 | 64 |

- **Where:** the differences are isolated anti-aliased edge pixels where several translucent strokes cross. They appear at the same places in banded and contiguous frames.
- **Cause:** they come from caching translucent content in bitmaps at all, so **the production below/above cache has them too**.
- **What the existing tests miss:** the production cache tests (up to 4 per channel) use simpler fixtures, and so does this spike's own test.
- **Next step:** the underlying raster compositing fidelity must be investigated on its own before any production cache change is proposed. A likely cause is anti-aliasing differences between offscreen and onscreen rasterization, but it is not confirmed.

## Findings
1. **Meaningful improvement on the phone at 10,000 elements:** about 57–60 fps, against about 29 fps for vectors, and 10–12 ms p50 against 44–48 ms.
2. **The first banded measurement in each process is slow.** Run 1 of this set at n = 2,000 (23.4 ms p50), and run 1 of the earlier set at n = 10,000 (23.8 ms). It looks like first-use warm-up, not banding itself, but that is unconfirmed.
3. **Memory grows with the number of bands:** about 16 MB per full-screen band at DPR 4. This scene needs 3 bands; a scene whose moving objects interleave with on-screen content at k places needs k + 1.
4. **Contiguous (raising `maxLive`) is not a substitute.** It draws 1,419 elements as vectors every frame, is slower than banded in most runs, and its cost grows with the span.

## Limitations
- The committed layer only: no editor overlay, no pointer events, no capture during the gesture, no chunked capture.
- No band cap, no reduced band resolution, no reuse of bands across views.
- Images draw as placeholders.
- The live set is the hub and its connectors only.
- One scene and three device runs.

## What a production version would need
- A band cap and a fallback above it (vectors or contiguous).
- Band resolution following the capture-quality plan.
- Chunked capture as in ADR-0016.
- The pixel-fidelity investigation above.
- Measurement in the editor on the Note10+, including the first-use outlier.

None of this is done.

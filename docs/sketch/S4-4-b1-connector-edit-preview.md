# S4-4 B1: connector-edit preview optimization

Status: committed with this report (`perf(sketch): optimize connector edit previews`). Accepted by the owner on the Note10+ evidence below: endpoint drag 13.6–13.9 ms p50, 20.6–23.6 ms p95, about 55–58 fps at 10,000 elements.

All device numbers come from automated runs with synthetic input on the Note10+ (SM-N975F, Android 12, 60 Hz, DPR 4). Each run started with the phone unlocked and idle on the launcher. This is not physical S Pen or finger validation.

## What changed

### Before
Each pointer move while dragging a connector end or waypoint did three things:
1. **Copied the scene:** it applied the edit to the whole scene (a 10,000-entry map copy plus the follow step) to build a preview scene.
2. **Rebuilt the cache state:** the new scene object made the layered cache rebuild its paint-order state.
3. **Searched every element:** it looked through all elements for the attachment target.

The selection's live indices (a full paint-order rebuild) were also recomputed on every frame.

### Now
- **Draw-time override:** the scene is not changed until the gesture ends. The edited connector is drawn in place of the scene's one through a new `RenderOptions.elementOverride` (same id, same z position, drawing only). The layered cache passes it to its live range, so cache state, exact z-order and compositing are unchanged.
- **One operation at release:** the single `ReplaceElement` is applied when the gesture ends. Cancel restores the original by dropping the preview.
- **Grid index for targets:** attachment targets come from `ConnectorTargetIndex`, a uniform grid with 256-unit cells over the eligible top-level elements in visible layers. Objects covering more than 256 cells go in a short list that every query checks. The index is built once per scene object; it is kept in an `Expando`, so it is freed with the scene. A grid suits the measured pattern: one point query per pointer move against an unchanged scene, with similar-sized, spread-out objects. It needs no dependency.
- **Memoized live indices:** the selection's live indices are memoized on scene identity, the picked ids and the drag set.

### Tests
- **Engine:** the index gives the same answer as the linear search in 4,000 random queries. The scene mixes rotation, overlap, a hidden layer, a 9,000-unit object and tolerances of 0, 4 and 30.
- **Engine:** `elementOverride` draws the replacement at the same z position and leaves the scene untouched.
- **Widget:** during a connector-end drag the canonical scene is identical on every move. Frames are served from the cache and match vectors with the override. Release adds one undo step and re-attaches to the target, and undo restores the identical connector. A cancelled drag leaves the scene identical.
- **Totals:** engine 240, sketch_flutter 229.

### Engine microbenchmark
Windows, `packages/sketch_engine/results/connectors_bench.txt`, µs per call. About ten Dart analysis-server processes ran at the same time, so absolute numbers are noisy.

| n | target, linear | target, indexed | index build | old per-move preview apply |
|---|---|---|---|---|
| 2,000 | 40–64 | 0.1 | 0.1 ms | 68 |
| 10,000 | 162–236 | 0.1 | 0.7–0.9 ms | 820 |
| 50,000 | 1,518–1,682 | 0.1–0.8 | 4.4–4.6 ms | 4,823 |

### Note10+, connector suite
Files: before, `s4-4-connector-bench-note10plus-run{1,2}.json` (committed in `5de948c`); after, `s4-4-b1-connector-bench-note10plus-run{1,2}.json`.

| n = 10,000 | before: fps, p50 / p95 / worst ms | after: fps, p50 / p95 / worst ms |
|---|---|---|
| drag a connector end | 28.9 and 41.8; 23.6 / 32.0 / 34.4 and 16.7 / 33.8 / 45.0 | **55.3 and 57.7; 13.9 / 23.6 / 43.7 and 13.6 / 20.6 / 53.2** |
| add and drag a waypoint | 28.5 and 42.7; 27.2 / 32.9 / 39.5 and 16.8 / 33.2 / 44.1 | **57.3 and 57.7; 14.0 / 23.6 / 44.9 and 13.7 / 19.2 / 43.8** |
| draw a connector with the tool | 56.1 and 56.9; 8.4 / 15.0 / 49.7 and 10.5 / 17.6 / 35.0 | 58.7 and 58.1; 9.6 / 12.4 / 22.9 and 8.2 / 11.8 / 28.1 |

- **Frame counts:** all edit frames came from the cache, 113 to 118 in 2 s (before: 60 to 88).
- **At 2,000 elements:** 13 to 14 ms p50 before and after; that path was not CPU-bound.
- **Memory:** MemAvailable was about 2.3 to 2.5 GB during the after runs and about 3.2 GB during the before runs. The phone's state differed between sessions; the app's cache stayed at 42.8 MB.
- **Unaffected scenarios:** the hub drag and resize at 10,000 elements still fall back to vectors (53–61 and 39–46 ms p50 across the four runs). B1 does not touch that path.

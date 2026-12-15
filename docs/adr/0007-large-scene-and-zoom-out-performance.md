# ADR-0007: Large scenes and zoom-out performance

- Status: **Proposed (investigation done on Windows; blocked: Android measurements and a decision on the gesture bitmap)**
- Evidence: `example/lib/bench.dart` (suites `core`, `zoom`, `zoom2`, `precision`); raw results in `docs/sketch/results/s2-bench-windows-*.json`; engine query costs in `docs/sketch/results/ops_bench.txt`

## Setting

Windows 11, i5-12400F, RTX 5060, 1264x625 logical px window at DPR 1.0, display 74 to 75 Hz (13.5 ms budget), Flutter 3.47.2 **profile** build, renderer **Impeller (OpenGLES)**, read from the engine's startup log. Scenes: 1,000 and 10,000 generated strokes (about 100 samples each, 190 path verbs per stroke) plus 5 % shapes. Android: not measured.

## What limits zoom-out

Static view, repainting every frame, 10,000-stroke scene, all strokes cached (so no outline building in the measured frames). Run 1, total frame ms (p50) and raster ms:

| Scale | Strokes drawn | Verbs drawn | Frame p50 | Raster p50 |
|---|---|---|---|---|
| 4 | 85 | 17 k | 6 | 1.8 |
| 1 | 893 | 169 k | 18.6 | 11.7 |
| 0.5 | 3,259 | 622 k | 75.6 | 40.9 |
| 0.25 | 8,098 | 1,537 k | 200.9 | 105.3 |
| 0.15 | 10,500 | 1,992 k | 343.7 | 173.7 |
| 0.05 | 10,500 | 1,992 k | 346.5 | 175.5 |

Findings, each tied to an experiment:

1. **The cost is raster time and it tracks the number of paths and verbs drawn**, not outline building. A cold cache (first frame at a scale: 17 ms at scale 4 up to 667 ms at 0.1) is a one-off; a warm cache gave the same steady frame time (zoom 1 to 0.05 and back: p50 34.4 ms cold, 34.0 ms warm; p90 about 250 ms either way).
2. **Culling is effective.** At scale 1, 893 of 10,500 elements are drawn. It cannot help once everything is visible (scale below 0.2).
3. **Tiny-element skipping did nothing here**: at scale 0.05 a stroke still spans 12 px, so none is under the 1 px threshold (tiny = 0 in every run).
4. **Paint diversity does not matter**: the same strokes with 8 colors instead of 10,000 distinct ones cost the same (26.4 vs 26.7 ms at scale 1; 272 vs 256 at 0.25; both in run 1).
5. **Overdraw is low.** Summed bounding-box area divided by viewport area is 7.7 at scale 1, 5.1 at 0.25, 1.1 at 0.1, 0.28 at 0.05. The bounding boxes overlap little at the scales that hurt, so fill rate is not the explanation at 0.05.
6. **Level of detail (1.5 px sample spacing, applied below scale 1)** cuts verbs 2.4 to 11x (622 k to 258 k at 0.5; 1,992 k to 296 k at 0.15; 1,992 k to 177 k at 0.05) but raster only 20 to 45 % (at 0.1: 175 to 96 ms in the zoom suite, 175 to 117 ms and 181 to 134 ms in zoom2, all run 1). Raster cost is mostly per path, not per verb.
7. **Combining strokes into one path per (tile, color)** with LOD: 24.95 ms p50 at scale 0.15 (run 1; 10.9 ms in run 2) versus 344 ms for the base renderer, 19 ms at 0.05, 20 ms at scale 1 versus 26. Costs: a 0.24 to 3.1 s build per level of detail (also variable); it **reorders overlapping strokes of different colors within a tile** and merges translucent overlaps; it only helps when few colors exist (10,000 random colors: 233 ms, no gain); the experiment used a root matrix, so a production version needs tile-local frames (ADR-0004).
8. **A bitmap of the committed layer drawn while the view moves (a gesture proxy)**: 0.52 to 0.73 ms raster per frame while zooming 1 to 0.05 to 1 (p50 total 1.6 ms in run 2, 9.4 ms in run 1) against 34 ms for the base renderer. Re-rendering the bitmap costs 22 to 256 ms (scale 1 to 0.05, second render; first renders 53 to 421 ms, across two runs) and the image is one viewport, 3 MB. Content outside the bitmap during a pan needs an overscan margin, and the bitmap is blurry until refreshed.
9. **Pan at scale 1** at 10,000 strokes is 18 to 33 ms (about 900 strokes visible), above the 13.5 ms budget in every run. Batching reduces it (19 vs 26 ms in run 1; 9.2 vs 14.9 ms in run 2).
10. **Live stroke**: with the committed layer on its own layer, drawing over 10,000 strokes costs 14 ms p50 (run 1), against 20.6 ms when everything repaints on each sample. At 1,000 strokes the two are 11.6 and 11.6. The live path itself costs about 10 to 12 ms of raster for an 800-sample stroke whatever the scene size; incremental live rendering is a candidate.

## Repeatability warning

Absolute numbers on this machine varied up to 2x between process runs (static base, scale 1: 26.7 ms in one run, 14.9 ms in another run of the same binary; pan at 10,000 strokes: 18.6 vs 32.9 ms in a run where all suites ran in one process). Causes not isolated (power state, background load, memory growth across suites). **Conclusions rely on ratios within a run, which were stable across runs** (LOD about 0.75 of base at 0.25 in both; batching and bitmap order-of-magnitude in both). The S1 numbers were single runs and must be read the same way. A benchmark protocol is needed: dedicated machine state, at least 3 process runs, report the median and range.

## Spatial index

No R-tree yet. Costs of the engine's own linear queries (AOT, `ops_bench`, 30-sample strokes, microseconds per call):

| Elements | Point hit | Eraser sweep | Marquee 400x300 | Walker traversal with view cull (no drawing) |
|---|---|---|---|---|
| 1,000 | 37 | 60 | 138 | 132 |
| 10,000 | 360 | 814 | 1,661 | 1,479 |
| 50,000 | 2,320 | 4,080 | 9,101 | 7,970 |

At 10,000 elements every interactive query is under 2 ms. The one that matters is the **walker traversal, which runs every frame**: 1.5 ms at 10,000 elements (11 % of the 13.5 ms budget) and 8 ms at 50,000 (59 %). It is slower than the S1 spike's bounds-array scan (86 us at 10,000) because it does a map lookup, an affine multiply and a rectangle transform per element. The first remedy is not a tree: a flat bounds table built lazily per `Scene` instance would bring traversal to the S1 figure. That is justified only for scenes above roughly 20,000 elements, and its build cost (about one traversal) is paid after each edit, so it needs measuring with Android numbers before it is added.

The copy-on-write scene costs more than queries: adding one stroke takes 1.5 ms at 10,000 elements and 9.7 ms at 50,000, deleting one 2.2 and 14.9 ms, because the element map is copied per operation. A batch of 100 moves copies once: 1.4 ms at 10,000. Before the working-copy rewrite described in the S2 report the same batch cost 6.9 ms at only 1,000 elements (measured then; now 0.125 ms). A persistent map is the candidate if 50,000-element scenes become a requirement.
## Recommendation (not yet implemented; to be confirmed with Android numbers)

1. Keep the culling, cached local-frame paths and separate live layer (done).
2. Keep `LodPolicy` available; enable a default of about 1.5 px below scale 1 only after a visual check of simplified strokes on real handwriting (S3).
3. **First S3 spike: a gesture bitmap proxy** for pan and zoom of the committed layer, refreshed when the gesture settles. It is the only measured option that makes interaction independent of scene size. It is not a whole-scene `Picture` (that was rejected in S1: 13 % faster, 100 MB more memory). It adds one viewport-sized image, not scene-sized state.
4. Second spike if needed: tile-and-color batching with tile-local frames and a z-order-preserving rule (merge only runs without overlapping other colors, or only below a zoom threshold), because of the semantic costs above.
5. Do not add an R-tree.

## Open

Android numbers (Note10+); the Windows raster backend is Impeller, Android may differ; proxy quality and memory under overscan; the persistent-map question for very large scenes.

## S3 update (status unchanged: Proposed)

- Recommendation 3 was carried out: the gesture bitmap proxy was measured (ADR-0011) and integrated into the editor. On Windows, pan and zoom frames cost the same at every tested scene size (about 0.7 ms raster, 9 to 10 ms total p50, from 1,000 to 50,000 strokes), against 19 ms to 1.1 s for vectors.
- Recommendation 2 is withdrawn. A tolerance-based LOD replaced the spacing-based one, and the visual check showed small loops collapsing at 1 px (ADR-0010). LOD stays off.
- Recommendation 4 (tile batching) is not implemented. It remains a fallback that must keep z-order and pass a pixel comparison.
- Still open: accurate rendering when the view is still is unchanged (for example 152 to 166 ms per frame at 10,000 strokes, scale 0.25, Windows), so the first frame after a large zoom-out is slow. Android numbers are missing entirely.

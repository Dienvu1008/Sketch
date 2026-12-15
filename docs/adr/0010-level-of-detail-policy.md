# ADR-0010: Level of detail is experimental and off; no default is proposed

- Status: **Proposed. Recommendation: keep it off.** Not a default, not enabled anywhere but the explicit experimental flag.
- Evidence: `outline.dart` (`simplifyPolyline`, `buildOutline(lodTolerance:)`), `lod_test.dart` (14 tests), `visual_regression_test.dart`; results `docs/sketch/results/s3-lod-visual.txt`, `s3-lod-hazards-scale-*.png`
- Replaces the S2 `lodSpacing` / `LodPolicy(screenPixels:)` experiment, which dropped samples by spacing and mixed two concepts.

## Definition (one concept only)

`LodPolicy.maxDeviationPx` is a **maximum screen-space geometric deviation of the stroke centerline**. It is not a minimum feature size: nothing is removed because it is small. The document tolerance is `maxDeviationPx / scale`, rounded **down** to a power of two (so the bound is never exceeded and only a few simplified paths are cached per stroke).

Simplification is Douglas-Peucker on the decimated centerline:

- end points and detected corners are always kept (corners are found on the raw samples);
- a point is also kept when its effective pressure differs from the value interpolated along the simplified line by more than 0.06, so width changes survive;
- the result always has at least two points (or one for a dot), so a stroke never disappears;
- it changes only drawing geometry. Raw samples and persisted data are untouched (tested), and `RenderOptions` defaults to tolerance 0, which is what PNG, SVG and the proxy capture use unless they ask otherwise (tested: export pixels are identical with and without the editor flag).

Tested properties: every dropped centerline point is within the tolerance of the simplified polyline (150 random polylines); vertex count never grows with tolerance; outline stays inside the element bounds; corners, dots, short strokes and close parallel lines survive the synthetic hazard tests.

## Visual evaluation (synthetic hazards, software rasterizer)

Scene: e-like loops with acute accents and i-dots, loops of radius 3 to 5, eight hatching strokes 3.5 units apart, zigzags and a check mark, commas. Full fidelity against LOD, same view:

| Scale | Max deviation | Tolerance (doc) | Path verbs | Mean abs difference | Pixels off by >32 | Ink kept |
|---|---|---|---|---|---|---|
| 2 | 0.5 px | 0.25 | 6,350 to 1,114 | 2.8 | 2.2 % | 97.4 % |
| 1 | 0.5 px | 0.5 | 6,350 to 1,054 | 3.1 | 2.8 % | 95.5 % |
| 1 | 1.0 px | 1.0 | 6,350 to 872 | 4.2 | 3.3 % | **88.9 %** |
| 0.5 | 1.0 px | 2.0 | 6,350 to 828 | 4.1 | 4.0 % | 93.3 % |
| 0.25 | 1.0 px | 4.0 | 6,350 to 720 | 2.8 | 2.7 % | **76.8 %** |

The 1.5 px rows equal the 1.0 px rows because of power-of-two rounding.

Looking at `s3-lod-hazards-scale-1.0.png` (panels: full, 0.5 px, 1 px, 1.5 px): from 1 px, **the small loops collapse into dots, the e-loops are visibly dented and the commas lose their curve.** Hatching, zigzags, the check mark, accents and dots are kept.

## Why the bound did not protect the small curves

The tolerance bounds the simplified **centerline polyline**. The rendered outline is then built from that polyline with midpoint quadratic curves and smoothing, which cut corners. On a loop of radius 3 simplified to a handful of points, that cut is several times the tolerance. The S2 unit test had already measured 2.7 times on a radius-6 loop. So `maxDeviationPx` is not a bound on what the user sees, and calling it one would be wrong.

## Decision

1. LOD stays behind `LodPolicy` (default `LodPolicy.off`), exposed only in the example app's "provisional settings" as EXPERIMENTAL.
2. No default is proposed. In particular the S2 suggestion "1.5 px below scale 1" is withdrawn.
3. The gesture proxy (ADR-0011) is what fixes zoom-out cost for navigation, so LOD is not needed for that.
4. If LOD is resumed, the bound must apply to the **rendered outline**: simplify, build the outline, measure its distance to the full-fidelity outline, and refine where it exceeds the bound. It must also be judged on real S Pen handwriting (diacritics, tight loops), not only on these stand-ins.

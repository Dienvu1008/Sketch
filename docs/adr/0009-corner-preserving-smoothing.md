# ADR-0009: Corner-preserving smoothing

- Status: **Proposed (algorithm implemented and measured on synthetic data; needs real handwriting before the defaults are final)**
- Evidence: `outline.dart` (`detectCorners`, `buildOutline`), `outline_test.dart`, `benchmark/smoothing_bench.dart`, `docs/sketch/results/smoothing_bench.txt`

## Decision

Smoothing is a render-time property of the brush (`SmoothingConfig`), never applied to stored samples. Three strategies are implemented and kept so they can be compared:

- `none`: raw positions with midpoint quadratic curves only.
- `uniform`: two 1-2-1 passes over positions. Rounds every turn.
- `cornerPreserving` (default): corners are detected on the **raw** samples, held fixed during smoothing, and the stroke is emitted as one closed subpath per corner-free run with round ends, so each corner is a round join. All subpaths are in one path, so a translucent stroke is filled once.

## Corner detection

For each point, the turn is the angle between the chords to the points one window of **path length** before and after it (window = 1.5 x brush width), so it does not depend on the sampling rate. A point is a corner when the turn is at least 55 degrees **and** the turn measured over half the window is still at least 70 % of it. A real corner turns by the same angle at every scale; a tight smooth arc turns less when looked at more closely. Candidates within one window are reduced to the sharpest; points within one window of either end are never corners. Corners are found before samples are thinned out for rendering, so thinning cannot cut a corner off.

## Measurements (synthetic data; `smoothing_bench.txt`)

Apex of a 90-degree "V" drawn with a 8-unit round pen (ideal tip -4.0): `cornerPreserving` -4.0, `none` -3.2, `uniform` -2.2. The result of `cornerPreserving` does not change with sampling spacing 0.5 to 4 units (test). Edge jitter on a noisy straight line (amplitude 0.6): `none` 0.257, `uniform` 0.158, `cornerPreserving` 0.158 (the same, since a straight line has no corners).

3,000 generated smooth strokes with tight curvature: **0 false corners** at thresholds 40, 55, 70 and 90 degrees with the scale check. Without the scale check, the same strokes gave 12.3 % of strokes with a false corner at 55 degrees (first version; test `a tight smooth arc is not a corner`).

Recall on polylines with known corners (turns 60 to 120 degrees, 1 to 4 corners, noise 0 to 0.6 units, sample spacing 1 to 5 units): threshold 40: 100 %; threshold 55: 98.0 to 100 %; threshold 70: 80 to 85 % (turns of 60 to 70 degrees are below the threshold by design). False positives per stroke: 0.000 in all 27 configurations.

Cost: 22.7 us per stroke for `cornerPreserving`, 15.2 for `uniform`, 15.1 for `none` (100 samples).

## Limits

- All data is synthetic. Real handwriting has hooks, dwell points and tremor that the generator lacks. The threshold, the window factor and the scale-consistency ratio must be re-checked on captured strokes.
- A corner below the window size (1.5 x brush width) is not detected; at large brush widths small features are smoothed.
- Pressure is not smoothed.
- Visual quality (not just geometry) is unreviewed: the S1 sample image showed faint edge unevenness at 6x for midpoint curves, unchanged here.

## S3 update (status unchanged: Proposed)

The editor uses corner-preserving smoothing by default. The other strategies can be chosen under the example app's provisional settings, for device checklist step 8. No real handwriting has been evaluated yet.

# ADR-0004: Element-local samples and rigid frames

- Status: **Proposed (evidence complete, ready for owner review)**
- Evidence: S2 report sections 3 and 6; `packages/sketch_engine/test/ops_test.dart`, `outline_test.dart`; `packages/sketch_flutter/test/render_test.dart`; `docs/sketch/results/s2-precision-windows-gpu.json`

## Decision

Every element has a **frame** (origin x, y in its parent's space, and a rotation about that origin) and its geometry is expressed in the element's own local coordinates. A stroke's samples are stored relative to its frame origin (the first sample's document position at capture). Frames are rigid: no scale or shear. Resizing a stroke uses explicit `scaleX/scaleY` on the element that apply to sample positions at render time, never to the stored samples or the brush width.

Consequences:

- Moving, rotating and grouping change frames only. Stored samples, and therefore their binary blocks, are untouched (tested: 1,001 moves, sample object identical; block bytes identical between two document versions that differ by a move).
- Frame composition stays rigid, so ungrouping composes frames exactly (tested with a rotated group).
- Numbers stored in samples stay small whatever the distance from the document origin.
- Capture rebases `document - origin` in float64. `frame + stored` reproduces the document position to within one rounding of the larger magnitude (the test asserts error <= |origin| * 4e-16 + 1e-9 for origins up to 3e6). This is a representation choice, stated here and not hidden; stored values themselves are exact.

## Rendering rule that goes with it

Each element is drawn with its own matrix, whose translation is computed in float64 per element (`documentOrigin * scale + viewOffset`). A root-canvas translation holding the large offset is not used.

Measured centroid error of a thin vertical line, on the real Windows GPU backend (Impeller, OpenGLES; profile build; `s2-precision-windows-gpu.json`):

| Document x | Zoom | Root-matrix error | Local-frame error |
|---|---|---|---|
| 1e4 | 47.3 | 0.0008 px | 0.0 px |
| 1e5 | 47.3 | 0.37 px | 0.0 px |
| 1e6 | 7.3 | 0.37 px | 0.0 px |
| 1e6 | 47.3 | 1.6 px | 0.0 px |
| 1e7 | 7.3 | 5.3 px | 0.0 px |
| 1e7 | 47.3 | 34.6 px | 0.0 px |

The software rasterizer used by `flutter test` gives the same picture (local frame 0.002 px at every distance tested). Android GPU behavior is not measured.

## Limits

`SceneLimits.maxCoordinate` defaults to 1e9. Beyond it validation rejects the scene. The tests cover up to 1e7 on the GPU and 1e8 for bounds arithmetic.

## Rejected

Storing samples in document coordinates (every move rewrites the samples and accumulates rounding; blob dedupe for revisions is lost); frames with scale (compositions stop being rigid; ungroup could not be exact).

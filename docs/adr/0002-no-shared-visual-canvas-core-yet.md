# ADR-0002: No shared `visual_canvas_core` at this stage

- Status: **Accepted** (owner: the current decision not to introduce isual_canvas_core is accepted). Revisit when the Mindmap source is available: do a focused comparison, share nothing that is not genuinely identical. Mindmap remains NOT INSPECTED.
- Evidence: S0 audit sections 3 to 5

## Decision

Do not create `visual_canvas_core` now. Sketch implements its own viewport, geometry, hit testing, selection and history inside `sketch_engine` and `sketch_flutter`.

## Reasons

- The only inspectable sibling, Flowchart, offers a 57-line viewport, graph-specific hit testing, a 1,206-line controller that mixes concerns, and typed operations. Extracting any of it is more work than rewriting it.
- Sketch's needs differ: stylus input with pressure and palm policy, a spatial index over thousands of strokes, a zoom range wider than 0.05 to 8, matrix transforms.
- The Mindmap package could not be inspected, so "proven reusable by two or more packages" cannot be shown.

## Revisit when

Mindmap source is available and shows duplicated viewport, geometry or history code. Extract only what is identical in at least two packages, with its own tests.

## Patterns carried over from Flowchart (design only, no code dependency)

Inverse-operation history with transactions and rollback; deterministic JSON with path-tracked format errors; export through the scene painter into a `PictureRecorder`; engine purity script.

## S1 status

Owner accepted this decision. Status stays Proposed until the Mindmap source is available. Then run a focused comparison for genuinely identical low-level code; do not force sharing. S1 produced one new data point: the S1-2 float32 finding (render each element in a local frame) is a rendering rule of Sketch and needs no shared package.

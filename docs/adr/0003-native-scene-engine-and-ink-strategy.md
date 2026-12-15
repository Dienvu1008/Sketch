# ADR-0003: Native scene engine; raw samples are the source of truth

- Status: **Proposed (evidence complete, ready for owner review)**
- Evidence: [S0 audit](../sketch/S0-audit-report.md) section 6, [S1 report](../sketch/S1-spike-report.md), [S2 report](../sketch/S2-implementation-report.md)
- History: first written in S1 as one ADR covering engine, ink, rendering and input. Split in S2 so decisions that are fully evidenced do not wait for the ones that depend on devices. Siblings: 0004 to 0009.

## Decision

1. `sketch_engine` is a native pure-Dart vector scene: elements, layers, groups, frames, operations with undo/redo, validation, canonical codecs, hit testing. It imports only `dart:core`, `dart:math`, `dart:convert`, `dart:typed_data`, `dart:collection`; `tools/check_engine_purity.dart` enforces this.
2. Raw samples are stored exactly as captured (float64 coordinates, normalized pressure unrounded, tilt, azimuth, int64 microsecond timestamps). Every outline is a render-time function of the stored samples and a brush configuration. Nothing derived (smoothing, polygons, pressure response, level of detail) is ever written into a stroke.
3. Outline generation is pure Dart and produces flat path commands, so Flutter rendering and SVG export share one geometry (verified: SVG path numbers equal the Flutter path coordinates within 0.0006).
4. No drawing library is adopted (`flutter_drawing_board`, `scribble`, `scribe_canvas`, `perfect_freehand` rejected for the reasons in the S1 report). The outline algorithm is original code; `perfect_freehand` is not a dependency.
5. Runtime dependencies of the engine: none. Test dependencies: `test`, `lints`.

## Evidence

- 116 engine tests, 36 Flutter package tests, 4 example tests, all executed and passing; analyzers clean (S2 report, section 12).
- Exact preservation: 10,000+ random samples including float32-origin pressures, `-0.0`, `5e-324` and int64 extremes round-trip bit-for-bit through JSON and through the binary block; re-encoding gives identical bytes.
- Moving or rotating a stroke 1,001 times leaves its sample columns the same object (`identical`), so no drift can accumulate.

## Not covered here

Storage format (0005), rendering and performance (0006, 0007), input policy (0008), smoothing (0009).

## Rejected

Adopting any of the three drawing packages as the base (no pressure, no timestamps, no object model, or stale or heavy); storing outlines as the source of truth (irreversible, loses pressure, breaks re-smoothing and SVG parity).

# ADR-0001: Repository and package layout

- Status: **Accepted** (owner approved the layout; see the owner decision at the end)
- Evidence: [S0 audit](../sketch/S0-audit-report.md) findings 2 and 5

## Decision

```
packages/
  sketch_engine/    pure Dart. Dart SDK libraries only. No Flutter, Drift, Supabase, Riverpod, LifeFlow.
  sketch_flutter/   Flutter. Depends on sketch_engine and Flutter.
apps/
  sketch_demo/      standalone app (Windows, Android)
docs/  spikes/  tools/
```

- Develop in this repository. LifeFlow consumes the packages by a git dependency pinned to a commit, as it will for Flowchart. LifeFlow-specific code (aggregate, handlers, tables, AI purposes, reference resolution) stays in LifeFlow.
- `tools/check_engine_purity.dart` (adapted from the Flowchart script) fails CI if `sketch_engine/lib` imports anything outside `dart:core`, `dart:math`, `dart:convert`, `dart:typed_data`, `dart:collection` or itself.
- SDK `>=3.5.0 <4.0.0` for the engine, matching the Flowchart engine. The Flutter package follows Flutter 3.47.2.
- Versions stay `0.x` until the S8 gate.

## Rejected

- Copy into `LifeFlow/packages`: breaks independence.
- Single package: would force Flutter into the engine's dependency tree.

## Owner decision (recorded)

Approved by the owner: Sketch is developed in D:\Workspace\Sketch (target Dienvu1008/Sketch). Layout: packages/sketch_engine, packages/sketch_flutter, example, docs. Throwaway experiments live in spikes/ and are never imported by packages. LifeFlow consumes the packages by a git dependency pinned to an immutable commit; machine-specific paths must never be committed to LifeFlow's main dependency configuration (use a local override during development). Nothing is pushed or published without explicit approval. Status stays Proposed until S2 starts; the pps/sketch_demo entry above is replaced by example.

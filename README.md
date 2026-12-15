# Sketch

Local-first vector sketch and whiteboard engine for Flutter: a pure Dart engine and a Flutter renderer. Status: phases S0 to S2 done (audit, spikes, engine foundation). Not a finished editor: no toolbar, no text editing UI, no LifeFlow integration.

| Path | What |
|---|---|
| `packages/sketch_engine` | Pure Dart. Scene model, raw stroke samples, outline geometry and corner-preserving smoothing, operations with undo/redo, validation, JSON and binary codecs, SVG export, hit testing, input policy. Imports only `dart:core/math/convert/typed_data/collection`. |
| `packages/sketch_flutter` | Flutter. Render sink, scene and live-stroke painters, PNG export, pointer adapter. |
| `example` | Manual-testing app (Windows, Android) and the benchmark runner. |
| `spikes/s1` | Throwaway S1 spike code. Never imported by packages. |
| `tools` | `check_engine_purity.dart`, `check_all.ps1` (analyzers + tests + purity). |
| `docs` | `sketch/` reports and results, `adr/` decisions. |

Read next: `docs/sketch/S2-implementation-report.md`.

Checks: `powershell -File tools/check_all.ps1`. Benchmarks: see the report, section 10.

LifeFlow test numbers quoted in S0 come from the Flowchart F0 report. They are historical, not a new baseline. A fresh baseline must be run and recorded before LifeFlow is modified for Sketch integration. LifeFlow is not touched during S1 or S2. Nothing is committed, pushed or published.

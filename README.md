# Sketch

Local-first vector sketch and whiteboard engine for Flutter: a pure Dart engine and a Flutter renderer. Status: phases S0 to S3 done (audit, spikes, engine foundation, gesture proxy, first Freehand Editor); S4-0 (decisions for text, assets, frames, connectors, layered cache) and S4-1 (shapes, selection handles, move, resize, rotate, duplicate, z-order, align; Sketch and Whiteboard modes) done and committed locally. S4-2 (text boxes and sticky notes, bundled Noto Sans font) is committed; S4-2b (hit-test-first drag, mode-aware finger input) is committed; S4-3 (image assets in SKCH v2, frames with explicit membership) is committed; S4-3b (keyboard-safe cache `77afa73`, overview spike `2db08ee`, off by default) is committed; S4-4 (line and arrow endpoint editing `f1e5531`; attached connectors and routing, committed after it) is done (`docs/sketch/S4-4-report.md`; ADR-0015 accepted for the standalone editor). The Note10+ connector benchmark is recorded (automated, simulated pointers); connector-specific physical S Pen, finger and keyboard checks are still open. Not yet: LifeFlow integration (it needs its own review of assets, backup, sync, conflicts, fonts and unknown-feature preservation). Device behavior (pressure, palm, Android performance) is unvalidated.

| Path | What |
|---|---|
| `packages/sketch_engine` | Pure Dart. Scene model, raw stroke samples, outline geometry and corner-preserving smoothing, operations with undo/redo, validation, JSON and binary codecs, SVG export, hit testing, input policy. Imports only `dart:core/math/convert/typed_data/collection`. |
| `packages/sketch_flutter` | Flutter. Render sink, painters, PNG export, pointer adapter, gesture bitmap proxy, and the editor: `SketchEditorController`, `SketchCanvas`, `SketchToolbar`. |
| `example` | Freehand editor host (save and open SKCH, unsaved-change guard, diagnostics export), input lab, benchmark runners. Uses `path_provider` (example only). |
| `spikes/s1` | Throwaway S1 spike code. Never imported by packages. |
| `tools` | `check_engine_purity.dart`, `check_boundaries.dart`, `check_all.ps1` (purity, boundaries, analyzers, tests). |
| `docs` | `sketch/` reports and results, `adr/` decisions. |

Read next: `docs/sketch/S4-4-report.md`, `S4-4-connectors-proposal.md`, `S4-3b-report.md`, `S4-3-report.md`, `S4-2b-interaction-report.md`, `S4-2-report.md`, then `S4-0-and-S4-1-report.md` (then S3, S2, S1, S0).

Checks: `powershell -File tools/check_all.ps1`. Benchmarks: see the report, section 10.

LifeFlow test numbers quoted in S0 come from the Flowchart F0 report. They are historical, not a new baseline. A fresh baseline must be run and recorded before LifeFlow is modified for Sketch integration. LifeFlow is not touched during S1 to S4. S3 (`c4ff50d`), S4-0 (`38e0461`), S4-1 (`90324b4`), S4-2 (`4099599`) and S4-2b (`c5243ef`), S4-3 (`0b4c87c`), S4-3b (`77afa73`, `2db08ee`) and S4-4 (`f1e5531` and the connectors commit after it) are committed locally; nothing is pushed or published. Bundled font: Noto Sans 2.015 under OFL-1.1 (ADR-0017, `packages/sketch_flutter/assets/fonts/noto_sans/FONTS.md`).

## License
The project-authored code is licensed under the **Apache License 2.0** (LICENSE; each package carries its own copy). The bundled Noto Sans 2.015 font files in packages/sketch_flutter/assets/fonts/noto_sans/ are **not** Apache-2.0: they are third-party files under the SIL Open Font License 1.1, unmodified, with their license (OFL.txt), provenance and SHA-256 hashes (FONTS.md). See NOTICE. 	ools/check_licenses.dart (part of check_all) verifies all of this.

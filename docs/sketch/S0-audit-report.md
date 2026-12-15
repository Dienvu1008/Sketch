# Phase S0: Repository audit and baseline

- Date: 2026-12 (Windows, Flutter 3.47.2, Dart 3.13.2)
- Workspace: `D:\Workspace\Sketch` (empty, not a git repository, no remote configured)
- Audited read-only: `D:\Workspace\LifeFlow` (branch `main`, `172dd76`, clean, equals `origin/main`) and `D:\Workspace\Flowchart` (branch `main`, `fc3c5a2`, clean, equals `origin/main`, only branch)
- No file outside `D:\Workspace\Sketch\docs` was modified.

## 1. Findings that change the plan

| # | Finding | Evidence | Consequence |
|---|---|---|---|
| 1 | **The Mindmap package does not exist on this machine.** | No directory, pubspec or branch named mindmap/mind map under `D:\Workspace` (searched to depth 6). LifeFlow has no `mind` branch, and `git grep -i "mind ?map"` in `*.dart` finds nothing. The only trace is a "coming soon" placeholder noted in the Flowchart F0 report. | Mindmap columns of the reuse matrix are **not inspected**. Nothing below is inferred about it. Owner must supply its location (see section 8). |
| 2 | Flowchart lives in its own repo, not in LifeFlow. | `D:\Workspace\Flowchart`, ADR-0002 there: reusable packages in their own repo, LifeFlow consumes by git dependency pinned to a commit. | Sketch follows the same layout (ADR-S0001). |
| 3 | LifeFlow already reserves a "New sketch" entry. | `packages/ui/lib/src/documents/documents_screen.dart:239`, key `fab-new-sketch`, string `docNewSketch`. | Integration (S5) replaces that placeholder. Nothing changes before S5. |
| 4 | LifeFlow has no canvas, whiteboard or ink code. | `CustomPaint` only in the calendar grid, `InteractiveViewer` only in the item-file viewer (Flowchart F0 section 3.7; sketch grep above finds only strings and a BIP39 word). | Nothing in LifeFlow to reuse for rendering. |
| 5 | Flowchart's visual infrastructure is small and tied to its own model. | See section 3. | A shared `visual_canvas_core` is not justified now (ADR-S0002). |

## 2. LifeFlow foundation (what Sketch integrates with)

Taken from the Flowchart F0 audit, re-checked against the current tree (HEAD `172dd76` is the same commit that audit used). Items marked "verified now" I confirmed in this session; the rest I did not re-read and rely on that report.

| Area | State |
|---|---|
| Packages | `foundation`, `time_kernel`, `domain`, `application`, `infrastructure`, `ui`, `testing`, `apps/lifeflow_app` (verified now: directory listing). |
| Mutation path | `CommandGateway.execute`: idempotency, authorize before domain, one Drift transaction with `expectedVersion`, audit, outbox, event log. |
| Closest analogue | `DocumentService`/`DocumentQueries`, immutable `document_revisions`, `DocumentBody.encode/decode` rejecting newer formats. |
| Records | `RecordKind` registry in `infrastructure/record_kinds.dart`: export, restore, trash, sync iterate it. A new kind raises `recordSchemaVersion` (27 at the F0 audit) and older builds say "update needed". |
| Conflicts | `domain/sync_merge.dart`, per-kind pure merge, whole-body review field for documents, never global last-writer-wins. |
| Attachments | `application/attachments.dart`, `infrastructure/attachment_store.dart`, ADR-0072 encrypted attachments (verified now: files exist). |
| AI | `AiContextBuilder`, proposals, egress checkpoint (FF-ARCH-08), `aiProvenance` in audit. No new provider abstraction allowed. |
| Dependency policy | ADR-0018, enforced by FF-ARCH-07 against `tools/fitness/license_inventory.txt` (195 lines; verified now). Accepted: MIT, Apache-2.0, BSD, MPL-2.0 with conditions. |
| Fitness functions | FF-ARCH-01 has a hard-coded list of pure packages. FF-ARCH-04: `ui` must not import `domain`/`infrastructure`/Drift. FF-ARCH-06/09: handler atomic set and authorize-before-domain. A new package needs a CI step and an inventory row. |
| Baseline tests | From the F0 report (not re-run here): foundation 18, time_kernel 94, domain 189, application 22, infrastructure 856 (+5 skipped), ui 869 (+1 skipped), app 72 with one known order-dependent failure (`assistant_integration_test.dart`, passes alone). Re-run before S5 touches LifeFlow. |

## 3. Flowchart package inventory

Packages: `flowchart_engine` (pure Dart, about 4,600 lines in `lib`) and `flowchart_flutter` (about 5,200 lines). Engine imports only `dart:` core libraries, checked by `tools/check_engine_purity.dart`.

| Concern | Where | Size | Reusable for Sketch? |
|---|---|---|---|
| Viewport | `flowchart_flutter/src/view_transform.dart` | 57 lines, `screen = doc*scale + offset`, `zoomedAt`, `fit`, `centeredOn`, scale 0.05 to 8 | The math is correct and simple. It is trivially re-derivable; copying is cheaper than a package. Scale limit 8 is low for ink detail. |
| Pointer input | `canvas.dart` | One `Listener` handling down/move/up/cancel/hover/signal/panZoom; branches on `PointerDeviceKind`, middle and secondary buttons, space-to-pan | Kind handling is mouse/touch only. **No stylus branch, no pressure, no palm policy.** Sketch needs its own arbitration. |
| Hit testing | `hit_test.dart` (302) and `controller.dart` | Linear scan, tied to nodes, ports, edges, handles | No. Domain-specific and not indexed. |
| Spatial index | none | grep for quadtree/spatial/cull finds only a bounds comment | Sketch must build one (benchmark first). |
| Selection | `controller.dart` (1,206) | Selection of node/edge/group ids inside a god controller | No. Controller mixes selection, view, tools and editing. |
| Undo/redo | `engine/history/editor.dart` (143) + `ops/operations.dart` | Inverse-operation steps, transactions, rollback, history limit 200, labels | **Good pattern.** Inverse-op, transaction and rollback semantics match Sketch's gesture needs. Reuse the design, not the code, because ops are typed to `FlowchartDocument`. |
| Canonical JSON | `engine/util/json.dart`, `codec/codec.dart` | `canonicalNumber` (3 decimals, ints when whole), `JsonReader` with path-tracked `FormatProblem` | **Good pattern.** 3-decimal rounding is too coarse for pressure (0..1) and stroke samples; Sketch needs its own precision rules. |
| Geometry | `engine/model/geometry.dart` (97) | `Point`, `Size`, `Rect` own types, y grows down | Reusable idea (engine free of `dart:ui`). Sketch needs more (transform matrices, segment distance). |
| Export | `flowchart_flutter/src/export.dart` | Renders with the scene painter into `PictureRecorder`, not a screenshot, caps side at 16,000 px | **Good pattern**, directly matches Sketch requirement S10. PNG only; no SVG or PDF. |
| Rendering | `painters.dart` (643) | `CustomPainter` per scene, `RepaintBoundary`, overview cache | Pattern only. Not designed for thousands of strokes. |
| Purity check | `tools/check_engine_purity.dart` | Import allow-list for engine `lib/` | Reusable as a script template. |

Conclusion: Flowchart has three transferable **patterns** (inverse-op history with transactions, deterministic path-tracked JSON codec, painter-based export) and no transferable **component** that Sketch cannot rewrite in less time than it would take to extract and generalize.

## 4. Mindmap inventory

Not performed. The package is not present (finding 1). No claim about its coordinate system, undo, hit testing or API is made.

## 5. Reuse matrix

| Component | Mindmap | Flowchart | Sketch | Reuse decision |
|---|---|---|---|---|
| Canvas viewport | not inspected | 57-line `ViewTransform`, correct | Required, wider zoom range | Re-implement (about 60 lines). Re-evaluate extraction if Mindmap source shows the same code. |
| Pointer handling | not inspected | Mouse/touch only | Required, with pen, pressure, palm | New. Nothing to reuse. |
| Hit testing | not inspected | Linear, graph-specific | Required, indexed, stroke-aware | New. |
| Selection | not inspected | Inside a 1,206-line controller | Required | New, separate from controller. |
| Geometry | not inspected | Own `Point`/`Size`/`Rect`, no matrices | Required, with transforms | New in `sketch_engine`, same convention (y down, no `dart:ui`). |
| Undo/redo | not inspected | Inverse-op editor with transactions | Required | Reuse the design; implement for the Sketch scene. |
| Scene model | not inspected | Directed graph | Separate | Do not unify. |
| Export | not inspected | Painter into `PictureRecorder`, PNG, size cap | Required: PNG, SVG, PDF | Reuse the approach; add SVG and PDF writers. |
| Canonical JSON | not inspected | Deterministic, path-tracked errors | Required | Reuse the approach; own number precision. |

## 6. Drawing library research

Sources were downloaded from pub.dev (latest versions) and read. "NONE" means a case-insensitive search of `lib/` found no match.

| Package | Version, published | License | Dependencies | What the source shows |
|---|---|---|---|---|
| `flutter_drawing_board` | 1.0.1+2, 2026-01-20 | MIT | flutter only | Immutable-ish `PaintContent` classes (simple line, smooth line, straight line, rectangle, circle, eraser) rendered by painters; JSON export; undo/redo in `DrawingController` (740 lines); `InteractiveViewer` for pan/zoom; touch-area and timing based `enablePalmRejection`. **No pressure, no `PointerDeviceKind` use, no text, no objects, no selection or transform, no spatial index.** Raster `getImageData` for export. |
| `scribble` | 0.10.0+1, **2024-04-06** | MIT | flutter, perfect_freehand, freezed_annotation, value_notifier_tools | Vector `Sketch` of `SketchLine` of `Point(x, y, pressure=0.5)`; pressure normalized from `pressureMin/Max`; pressure curve; `PointerDeviceKind` allow-list; stroke eraser; undo/redo; JSON via freezed. Two years without a release; no timestamps, tilt, objects or text. |
| `scribe_canvas` | 0.6.3, 2026-04-24 | MIT | pdf, meta, **pdfx, printing, file_picker**, flutter; SDK `^3.11.0` | One 2,017-line widget, 7 files. Strokes, eraser, JSON, PDF pages. No pressure, no pointer-kind handling, no palm logic, no spatial index. 4 likes. Heavy dependency set and a notebook/page model that does not fit an infinite canvas. |
| `perfect_freehand` | 2.5.2+1, 2026-01-26 | MIT | flutter only (imports `dart:ui` for `Offset`, `lerpDouble`) | Ports Steve Ruiz's pressure-aware outline algorithm (about 600 lines). Dart port of an MIT algorithm; usable from Flutter code only because of `dart:ui`. |
| `flutter_painter_v2` | 2.1.1, 2026-07-28 | MIT | flutter, collection | Image-annotation painter (not studied in depth). Object-oriented drawables, but an annotation tool rather than a scene engine. |
| Excalidraw | web (React/TypeScript) | MIT | n/a | Benchmark only. Not integrable in Dart. Informs the element list, grouping, frames and the JSON shape (flat element array with z-order, `version`/`versionNonce` for merge). |

Not yet evaluated in depth: `flutter_painter_v2` internals, `pdf` export path (3.13.1, Apache-2.0, already a LifeFlow dev dependency), SVG import options.

### Dependency and license candidates (pub.dev metadata, verified in this session)

| Package | Version | License | SDK | Platforms | Note |
|---|---|---|---|---|---|
| `perfect_freehand` | 2.5.2+1 | MIT | >=3.1.3 | all | Flutter-only. |
| `pdf` | 3.13.1 | Apache-2.0 | >=3.12.0 | all | Already in LifeFlow (dev dep of `infrastructure`). |
| `vector_math` | 2.4.4 | BSD-3-Clause | ^3.10.0 | all | Optional. |
| `rbush` | 1.1.1 | ISC | >=2.12 | all | R-tree. Last release 2023-09. ISC is not in the ADR-0018 accepted list as written in the F0 summary, so it needs an owner decision. Own implementation is the default. |
| `xml` | 7.2.0 | MIT | **^3.14.0** | all | **Does not resolve on Dart 3.13.2** (SDK `^3.14.0`). Pick an older line or avoid. Needed only for SVG import. |
| `image` | 4.13.1 | MIT | ^3.0.0 | all | Candidate for image decoding limits; Flutter's `ui.instantiateImageCodec` may suffice. |
| `scribble`, `flutter_drawing_board`, `scribe_canvas` | see above | MIT | | | Each passes the license test. None is adopted (ADR-S0003). |

## 7. Technical risks

| Risk | Evidence | Mitigation |
|---|---|---|
| Stylus, pressure and palm behavior varies by device and cannot be shown headlessly | No Android device was attached during the Flowchart F0 audit; this session has not checked `flutter devices` | Device checklist, owner tests on hardware; claim nothing until then. |
| Rendering thousands of variable-width strokes on every pointer sample | Flowchart painter redraws the full scene | Spike with committed-layer `Picture` cache plus live-stroke layer, then measure (S1). |
| `perfect_freehand` imports `dart:ui`, so the pure engine cannot use it | Source imports above | Engine stores raw samples only. Outline generation lives in `sketch_flutter` (or a port to pure Dart, license MIT with attribution). |
| Record schema bump hits older LifeFlow builds | ADR-0135 reasoning in the F0 report | Owner decision at S5. |
| Large scene as one JSON body | Document revisions store whole bodies | Benchmark size and save time before choosing chunking (S1/S5). |
| `xml` and newest Vyuh packages need Dart 3.14 | pub.dev SDK constraints | Avoid, or pin older. |
| Mindmap not available | Finding 1 | Owner input. |

## 8. Open points for the owner

1. **Where is the Mindmap package?** Without it the Mindmap column stays uninspected. It does not block Sketch, because the engine models are independent. It only affects whether a later `visual_canvas_core` is justified.
2. **Home repository.** Default, following Flowchart ADR-0002: develop in `D:\Workspace\Sketch` (`github.com/Dienvu1008/Sketch`), LifeFlow consumes by git dependency pinned to a commit. I have not run `git init` here. Say so if you want me to.
3. **Android hardware.** For S1 spike 3 and the S8 gate, a device with a pressure-capable stylus is needed. Which devices are available?

## 9. S0 exit gate

| Criterion | Status |
|---|---|
| Actual repository and branch audit | Done (LifeFlow, Flowchart). Sketch workspace is empty. |
| Mindmap architecture audit | **Not possible**, package absent. Open point 1. |
| Flowchart architecture audit | Done (section 3). |
| Canvas infrastructure inventory | Done. |
| Reuse matrix | Done, Mindmap column marked not inspected. |
| Test baseline | Taken from the F0 report; not re-run in this session. |
| Drawing library research | Done from source for four packages; two more only by metadata. |
| Dependency and license report | Candidate table above; the final report comes with S1. |
| Technical risks | Done. |
| Unrelated modifications | None. |

# S5-0: Sketch integration contract (Sketch side)

Status: **approved by the owner (S5-0 review).** This document records what the Sketch packages promise a host application, what a host must do, and the owner's architectural decisions for the first host, LifeFlow. It describes only interfaces and decisions. The LifeFlow-specific audit, the LifeFlow baseline and the draft LifeFlow license amendment are kept with the LifeFlow integration work, not in this repository.

## 1. Responsibilities

| The host (LifeFlow) owns | Sketch owns |
|---|---|
| Document identity | The scene and element models |
| Workspace ownership and authorization | Editing operations |
| Lifecycle (create, trash, archive, purge) | Undo and redo within an editing session |
| Revision orchestration and retention | Geometry and connector calculations |
| Audit and events | SKCH serialization, validation and the unknown-value policy |
| Synchronization state | Rendering, input arbitration and export |
| Backup and restore coordination | |
| File storage and encryption at rest | |
| Localization catalogs | |

- **No knowledge of the host:** the Sketch packages know nothing about the host's database, server, command pipeline, workspace policy or file layout.
- **No direct persistence:** the Flutter editor never reaches host persistence. It hands content out at save boundaries and receives content and asset bytes through interfaces.
- **No pointer traffic to the host:** the host is not called per pointer sample. It persists at meaningful document operations or save boundaries:
  - explicit save;
  - autosave a short time after the last change;
  - tab or pane switch;
  - app pause or exit;
  - editor close;
  - the end of a text-edit session.

## 2. Packaging and pinning
- **Dependencies:** a host depends on `sketch_engine` (pure Dart, no dependencies) and `sketch_flutter` (Flutter and `sketch_engine` only), as git dependencies. Each is pinned to **an immutable full commit hash**, never a branch or a moving tag.
- **One ref for both:** `sketch_flutter` reaches `sketch_engine` by relative path, so every host package that names either one uses the same ref.
- **No copying:** no Sketch source is copied into the host.
- **Release:** no release is published to pub.dev without explicit approval.
- **Licenses:**
  - **Code:** Apache-2.0 (owner decision, S5-1a).
  - **Bundled Noto Sans 2.015 font files:** SIL OFL-1.1, unchanged upstream files with their notice and provenance. They are not Apache-2.0. A host ships them because `sketch_flutter` declares them as a package font, so it must show their OFL notice. The font category is a separate, narrow exception, never part of a general code license allowlist.

## 3. The SketchDocument aggregate in the host (Documents entry)
- **Placement:** a sketch appears as a normal entry in the host's Documents, reusing folders, trash, tabs, links and workspace navigation.
- **Content:** a **separate SketchDocument aggregate** with dedicated persistence tables. Its identity, lifecycle and revisions are distinct from the host's rich documents.
- **No content in the document body:** SKCH scene or stroke data is **never** stored in the host's document body.
- **Ids:** the host's id is authoritative, and Sketch's `SketchDocument.id` is set to it. Sketch's `title` is not authoritative; the host's entry title is.

## 4. Content and assets
- **Files:**
  - A saved state is one SKCH file written with `embedAssets: false`: the scene and an asset manifest, **without image bytes**.
  - Each image is a separate immutable file.
  - Sketch asset ids are `sha256:<64 lowercase hex>` of the original bytes (Sketch ADR-0013), so a content-addressed host store deduplicates images across revisions and documents.
- **Loading:** the host implements Sketch's `AssetSource`, which looks up bytes by asset id or by the host's opaque key. A missing or damaged image shows Sketch's placeholder and is kept, never dropped.
- **Saving:** the host saves through `encodeDocumentBinaryWithReport`. If the report is **lossy** (missing or damaged images), the host asks before saving over the previous revision (Sketch ADR-0013).
- **Version checks:** Sketch refuses newer container and format versions and unknown required features (`UnsupportedFormatVersion`, `UnsupportedFeature`). The host shows "update needed" and never writes over such a revision.

## 5. Revision retention (owner decision)

| Class | Retention |
|---|---|
| Current revision | Never pruned |
| Manual or user-named checkpoints | Kept indefinitely |
| Conflict recovery copies | Kept until explicitly resolved |
| Autosave revisions | By default the latest 20 per SketchDocument, at most 30 days old |

- **Pruning conditions:** autosaves are pruned only after a newer revision has been committed successfully.
- **What is never pruned:** data referenced by a retained revision, a backup, a restore, an active operation or a pending recovery.
- **Protected classes:** autosave pruning never deletes checkpoints or conflict copies.
- **Configuration:** the policy is a configurable value (count, age), not an architectural constant.

## 6. Personal and local only until binary sync (owner decision)
- Until binary synchronization (S5-4) is implemented and tested, sketches are **personal and local only**.
- The UI shows **"This device only"**. It never claims that a sketch is synced, backed up remotely or available on another device.
- There is no cross-device sharing before binary sync and recovery are in place.
- Concurrent edits from two devices never use byte-level or scene-level merging. Conflicting revisions are kept as recoverable copies until a reliable merge model exists.

## 7. Restore order (owner decision)
1. Stage the required SKCH and image blobs.
2. Verify size, content hash, checksums and document validity (Sketch decode and validation).
3. Install the immutable blobs into the file store.
4. Commit the database records that reference them in one transaction.
5. Finalize the restore only after that transaction succeeds.
6. Schedule safe cleanup for newly installed blobs that remain unreferenced after a failure.

Old files are never deleted before a successful database commit. A crash between steps 3 and 4 leaves only collectable orphan blobs, never records that name missing files.

## 8. File garbage collection (mandatory S5-3 gate)
The host's file collector must discover every reference to Sketch files:
- Sketch documents and their revisions, including retained autosaves and conflict copies;
- the image asset references of each revision;
- active backup or restore operations;
- pending operations that still own file references.

Regression tests must prove that:
- a file referenced only by a sketch revision or an image asset is not deleted;
- soft-deleted sketches, trash restore, expired autosaves, failed restores and duplicate image references behave correctly;
- files are collected once no retention window keeps them.

S5-3 does not ship without these tests.

## 9. Export, import and resource limits
Owner requirements (Part F), and what Sketch provides today.

### Import (decoding SKCH)
- **Validated today** (`SketchBinaryReader.open`):
  - the magic number and the container version (newer versions are refused);
  - reserved flags;
  - structure and block-table bounds, checked **before** any allocation that depends on them;
  - CRC-32 of the header, structure and table, plus a CRC-32 per block;
  - the exact total length;
  - JSON structure, then `validateScene`.
- **No integer overflow:** Dart integers are 64-bit, so sums of u32 lengths cannot overflow.
- **Original kept on failure:** decoding never modifies its input, so the host's original file is preserved when validation fails.
- **Per-element limits** (`SceneLimits`, all configurable):

| Limit | Default |
|---|---|
| Coordinates (absolute) | 1e9 |
| Elements | 1,000,000 |
| Samples per stroke | 2,000,000 |
| Text length | 200,000 |
| Points | 100,000 |
| Layers | 1,000 |
| Group depth | 64 |

- **Images** (`AssetLimits`, configurable): 25 MB per image and 8,192 px per side, checked at import before decoding.
- **No container compression:** SKCH is not compressed, so there are no decompression bombs in the container. Image decoding is bounded by the pixel-side limit.
- **Gap:** decoding reads the whole SKCH into memory. With assets stored separately, SKCH files are small, so this is acceptable for S5-2/S5-3. A streaming reader is needed only for bundles with embedded assets (§9 export).

### Native export (SKCH bundle)
Owner requirements:
- streaming I/O;
- a warning above 100 MB;
- a check of the available storage against the estimated output size;
- the whole document is not loaded into memory unnecessarily.

**Gap:** Sketch's encoder builds the container in memory. A streaming encoder that writes asset blocks from the host store one at a time is S5-3 work in Sketch.

### Raster export
Owner requirements:
- preflight of the dimensions and total pixel count;
- an estimate of the peak memory before rendering;
- tiling where supported;
- refusal of unsafe operations with a clear explanation;
- **no silent quality reduction or dropped content**.

**Gap:** today `renderSceneImage` caps the output at 16,000 px per side and 256 MB of RGBA. Above that, it **lowers the scale itself** and reports it only through the `clamped` flag in its result. A host that ignores the flag would reduce quality silently. Planned for S5-3, in Sketch:
- a preflight call that returns the dimensions, the pixel count, the estimated peak memory and a refusal reason;
- downscaling made explicit opt-in, so the default is refusal with an explanation;
- tiled rendering for large outputs where the platform supports it.

### Hard limits and their evidence
| Limit | Value | Evidence |
|---|---|---|
| Image bytes | 25 MB | ADR-0013 import limit, marked **provisional** there; the host's store has the same cap. Not measured on devices. |
| Image side | 8,192 px | ADR-0013, **provisional**. It bounds a decoded image to 8,192² × 4 ≈ 256 MB of RGBA (arithmetic, not a measurement). |
| Raster export side | 16,000 px | Taken from the owner's flowchart exporter pattern (S0 audit). **Not measured**; to be measured in S5-3. |
| Raster export RGBA | 256 MB | A chosen bound with **no recorded evidence**; to be replaced by the preflight peak-memory estimate in S5-3. |
| Scene limits | as listed above | ADR-0005 and the validation tests |

None of these limits is validated on devices yet. They stay configurable where they protect memory, and S5-3 must measure them before relying on them. No low arbitrary global limit is set for native SKCH documents.

## 10. Localization (S5-1a)
- **Contract:** `sketch_flutter` exposes a typed localization contract (`SketchLocalizations`) for every user-facing string:
  - toolbar and menus;
  - tooltips and shortcuts;
  - dialogs and confirmations;
  - errors and status messages;
  - image missing or damaged messages;
  - frame and connector messages;
  - accessibility labels.
- **English and the host:** the standalone example uses the English implementation. A host supplies its own adapter built from its own catalogs (LifeFlow: 14 languages). Sketch neither depends on the host nor duplicates its catalogs.
- **Engine:** `sketch_engine` stays free of UI strings. Its domain and codec errors carry typed codes and structured details, and the UI layer turns them into text.
- **Implemented in S5-1a:**
  - `SketchLocalizations` (75 members) with `SketchLocalizationsEn` as the English implementation and the fallback when no delegate is installed. A host registers `SketchLocalizationsDelegate((locale) => MyAdapter(...))`. Extending `SketchLocalizationsEn` keeps English for any member the host has not translated yet.
  - Typed codes: `RejectionCode` with `OperationRejected.details`, `ImportRefusal` with `AssetImport.details`, `AssetProblemCodes` on `StoredAsset` and `AssetProblem`, `Diagnostic.details` for the connector diagnostics, `EditorNotice(EditorNoticeCode, args)` for editor notices and `SketchRenderWarning` for render warnings. The English `message`/`reason` strings remain for logs only.
  - `SketchCanvas` passes the current localization to the controller, which names new layers and frames and labels image placeholders in the current language. Names already stored in a document are content and are not translated.
  - Tests (`packages/sketch_flutter/test/localization_test.dart`) cover the English fallback, partial adapters, a locale change, a source scan for literal user text, an adapter that marks every string, three-times-longer labels at 360 and 1400 px, plurals and parameters, notices and accessibility labels.
- **Not yet localized:** the warnings returned by the engine's `exportSvg` are still English strings. S5-3 converts them to codes together with the other export work.

## 11. Host-side milestones (for reference)
- **S5-1:** pin and integrate the packages.
- **S5-2:** the SketchDocument lifecycle and UI entry points (personal, "This device only").
- **S5-3:** local persistence, images, backup and restore (§7), retention (§5), the garbage-collection gate (§8), and the export and import requirements (§9).
- **S5-4:** binary sync and conflicts.
- **S5-5:** full integration and cross-platform regression.

Each stage has its own evidence and acceptance gates. Physical device checks for connectors stay open until they are done by hand:
- attach, detach and re-attach;
- endpoint drag;
- waypoint editing;
- moving and resizing connected objects;
- undo and redo;
- finger input;
- Samsung Keyboard behaviour.

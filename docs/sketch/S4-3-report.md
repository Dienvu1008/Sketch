# S4-3 report: images and frames

Scope: the owner's S4-3 instructions:
- commit S4-2b;
- regression coverage for drag compositing;
- images per ADR-0013;
- frames per ADR-0014;
- mixed-scene performance and regression testing.

Connectors (S4-4) are not started.

Environment:
- Windows 11 Pro build 26300, i5-12400F, RTX 5060, Flutter 3.47.2, Dart 3.13.2, profile builds at DPR 1.0.
- Samsung Galaxy Note10+ (SM-N975F, Exynos 9825, Android 12 / One UI 4.1, 60 Hz), reached over the Wi-Fi debugging connection the owner opened (`192.168.1.78:43091`). One unattended benchmark run of the S4-2b build ran on it, and the S4-3 app is installed. No manual or interactive device testing was done.

## 1. Commits, regression coverage, policies

- **S4-2b:** committed as `c5243ef` (`fix(sketch): hit-test-first drag and mode-aware finger input`) after `check_all` and a review of the staged diff. Not pushed.
- **S4-3:** the work in this report is **uncommitted**.
- **Movement thresholds** (mouse 4, stylus 6, touch 10 px) stay provisional. The device run below drove the editor with synthetic events, so it says nothing about thresholds.
- **New `drag_compositing_test.dart`:** dragging an object that sits **below**, **between** or **above** overlapping translucent rectangles and translucent strokes, across two layers (the top layer at 70 % opacity). The cache must serve each frame of the drag, which must match vector rendering within 4 levels per channel. The test drives real pointer events, checks three positions during the drag and confirms z-order is unchanged afterwards.

## 2. Images (ADR-0013, now Accepted for the standalone editor)

Implemented in order:

1. **AssetReference and block storage.**
   - `AssetRef` carries id `sha256:<hex>`, MIME type, pixel size, SHA-256 and byte length.
   - The asset store sits on the document (`SketchDocument.assets`), never in the scene or its history.
   - SKCH **container version 2** has typed blocks (samples, asset) and an asset manifest in the structure JSON. It is written only when a document has images; documents without images are still version 1, byte for byte. Image bytes never enter the JSON.
2. **Validation, integrity and deduplication.**
   - `importImage` checks magic bytes, reads header dimensions (PNG, JPEG, GIF, WebP) and enforces provisional limits of 25 MB and 8192 px.
   - `verifyAsset` runs on every load: hash, length, type, header.
   - The same content is stored once.
   - In v2 the trailing CRC covers header, structure and table, and every block has its own CRC, so **one damaged image does not stop a document from opening**.
   - Damaged bytes are kept and **written back unchanged**. Missing assets keep their manifest entries. Unresolved assets are never dropped; only unreferenced verified assets are.
   - `encodeDocumentBinaryWithReport` returns `embedded`, `carriedDamaged`, `missing`, `dropped`, `external` and `lossy`. The example app asks before saving a lossy document.
3. **Rendering and editing.**
   - `AssetImageCache` decodes once and asynchronously, at most 2048 px on the longer side (at most 16 MB per image), within a 192 MB LRU budget.
   - Labelled placeholders show "Image missing", "Image damaged" or "Image unreadable".
   - When an image finishes decoding, the layered cache is invalidated and recaptured.
   - `insertImage` places the image at one unit per pixel, scaled to fit half the view. It is one undo step, and the image is selected in whiteboard mode.
   - Corner resize keeps the aspect ratio (Shift frees it); move, rotate and delete work as for other objects.
   - The toolbar shows an Insert image button when the host supplies a callback. File picking stays in the host: the example app reads an import folder or a typed path, so no plugin was added.
4. **Save, reopen, portable export and import.**
   - Embedded by default, so a file stands alone. `embedAssets: false` writes host keys for a host store (`AssetSource`).
   - A document read through a host store and saved standalone embeds the bytes.
   - No paths are written.
   - SVG embeds verified images as `data:` URIs.

**Storage measurements** (pure Dart AOT, Windows, `docs/sketch/results/s4-3-asset-bench-windows.txt`):

| Assets | Import (type + SHA-256) | Write | Read + verify | Overhead |
|---|---|---|---|---|
| 1 x 1 MB | 9.4 ms | 3.3 ms | 11.4 ms | 1.7 KB |
| 1 x 5 MB | 41 ms | 16 ms | 58 ms | 1.7 KB |
| 1 x 25 MB | 211 ms | 77 ms | 272 ms | 1.7 KB |
| 100 x 100 KB | 85 ms | 31 ms | 112 ms | 133 KB (1.3 %) |

Notes on the numbers:
- Most of the read time is hash verification (about 125 MB/s).
- With one damaged block, reading took the same time, kept every element and flagged one asset.
- In the editor, inserting a 3000 x 2000 PNG (0.7 MB) took 7 to 8 ms to check and hash, and was decoded and on screen 56 to 69 ms later (Windows).
- The decoded copy takes 10.7 MB (2048 x 1365).

## 3. Frames (ADR-0014, implemented)

- **Model and operations:**
  - `memberIds` (JSON `members`).
  - `Frames.create` (empty, at the back of the layer), `createFromSelection`, `addMembers`, `removeMembers`, `deleteWithContents`, `duplicate` (copies its members and lists the copies), `withMembers`, `membersOutside`, `region`.
  - `Edits.remove` takes deleted elements out of kept frames in the same step.
  - Every command is one undo step.
- **Semantics, as approved:**
  - Moving a frame moves its unlocked members.
  - Resizing changes only the frame box.
  - Moving a member alone keeps it a member.
  - Deleting a frame keeps its members at their positions and z-order.
  - Membership never changes because of geometry.
  - No clipping, no nesting.
- **Decisions made in S4-3** (recorded in ADR-0014):
  - Frames do not rotate.
  - Membership problems are **warnings**, so a document with a bad member list still opens and nothing is dropped.
  - The **title bar takes hit priority** over content drawn on top of it. Frames sit at the back, and the benchmark showed that covered titles could not be grabbed.
  - The frame interior does not select the frame.
  - A selection box selects a frame only when it encloses it.
- **Editor:**
  - frame tool (`F`, toolbar);
  - Frames menu: frame selection, add to the selected frame, remove from frame, delete with contents;
  - a frame selection has no rotation handle.
- **Not done:** editing frame titles (they are "Frame N"), and exporting a frame region from the UI (`Frames.region` exists).

## 4. Tests

| Package | Result |
|---|---|
| sketch_engine | **207** passed (175 + 16 asset + 16 frame) |
| sketch_flutter | **191** passed (173 + 3 drag compositing + 14 image and frame widget tests + 1 evidence writer) |
| example | 10 passed |
| spikes/s1 | 49 passed |
| analyzers, purity, boundaries | clean (`sketch_flutter` still depends only on flutter and sketch_engine) |

The ADR-0013 verification list maps to named tests: round trip, duplicates, corrupt (flipped byte, swapped blocks), missing, header damage, large images and memory bounds, undo/redo, save/reopen, host-store portability. The ADR-0014 list is covered: creation and deletion, membership, moving, resizing, member moves, undo/redo, JSON and SKCH round trips, selection (title, border, interior, box), z-order, duplication, warnings.

Visual evidence (`docs/sketch/results/`):
- `s4-3-images-and-frames.png`: two frames with titles and members, decoded images (one translucent and rotated), "Image missing" and "Image damaged" placeholders, and a selected frame without a rotation handle.
- `s4-3-image-selected.png`: a selected image with its handles.

## 5. Mixed-scene performance

The full-editor benchmark (`editor` suite) now uses scenes of:
- 78 % strokes (30 % translucent);
- 8 % shapes, 6 % text, 4 % notes;
- 4 % images (four shared 1024 x 768 PNGs, 30 % translucent);
- one frame per 250 elements, with ten spatially neighbouring members.

New scenarios: inserting a large image, and dragging a frame by its title.

Windows, two runs (`s4-3-editor-bench-windows-run1.json`, `-run2.json`); p50 frame time in ms (build plus raster), run 1 / run 2:

| Scenario | 2,000 | 2,000 dense | 10,000 |
|---|---|---|---|
| Pan | 2.1 / 2.0, cache | 2.0 / 1.8, cache | 1.9 / 2.0, cache |
| Press-and-drag an unselected element | 4.0 / 3.4, cache (one 123 ms frame in run 1) | 3.8 / 3.4, cache | 3.6 / 3.9, cache |
| Resize / rotate mid-z | 3.4 to 4.3, cache | 3.4 to 4.1, cache | 5.0 to 6.1, cache |
| **Drag a frame with 10 members** | 11.3 / 9.5, **vector**, 0 frames > 33 ms | 32.8 / 28.7, **vector**, 45 / 19 > 33 ms | 12.5 / 13.9, **vector**, 0 > 33 ms |
| Typing in a mid-z note | 3.0 / 2.9 | 2.8 / 2.7 | 2.8 / 2.7 |
| Zoom out to 0.1, until sharp | 378 / 348 ms | 380 / 334 ms | 670 / 788 ms |
| RSS growth over the script | 99 / 111 MB | 28 / 21 MB | 187 / 190 MB |

How to read the table:
- **Frame drags are drawn as vectors** because the frame (at the back) and its members (anywhere in z) span 1,809 or 9,208 positions, more than the cache's `maxLive` of 400. Any cached composite would break z-order. The editor now skips captures it could not use. On the dense 2,000 scene this is the slowest common interaction measured.
- **Images do not change the cached interactions.** Their decoded copies are drawn like any other element.

**Note10+ (one run, S4-2b build, before images and frames)**, `s4-2b-editor-bench-note10plus-run1.json`:
- **Cache-served interactions:** pan 6 to 11 ms; press-and-drag 12 to 16 ms with 0 to 3 vector frames; resize and rotate 14 to 24 ms; writing 7 to 9 ms.
- **First capture** after opening: 0.4 s (2,000), 0.8 s (dense), 1.4 s (10,000).
- **Deep zoom-out and return at 10,000 elements:** 2.1 to 2.7 s until sharp, with frames up to 0.47 s. This is about 2.5x Windows, and it is the stronger evidence the owner asked for before reassessing the overview bitmap. The overview bitmap is still not implemented.
- **Typing in a note:** p50 20 to 59 ms with long frames (up to 1.26 s at 10,000). The likely cause is the soft keyboard: opening the field resized the canvas, which invalidated the cache (cache size 0 MB during the 10,000 run). On Windows the same script is 2.7 ms. A fix would keep the cache valid when the viewport only shrinks, or would not resize the canvas for the keyboard. **Not fixed yet; it needs a decision.**
- **Recording artifact:** that build recorded the environment before the first layout (`devicePixelRatio 1.0`, size 0 x 0). This is fixed in the S4-3 benchmark.
- **S4-3 benchmark on the device:** not run. The phone was locked during the first attempt, and then in use, so I did not take over the screen.

## 6. Platform limitations and unverified items

- Unverified on the Note10+: all S4-2b and S4-3 interaction by hand (pen, finger, Samsung Keyboard with Vietnamese IME, text cursor and selection), image insert, decode time and memory with real camera photos, and frame dragging.
- **Installed on the device now:** the normal S4-3 app (`0.5.0+6 (S4-3)`) and a sample image in its import folder. Checklist steps 20 to 23 are added.
- **Image limits** (25 MB, 8192 px, 2048 px decode, 192 MB decoded budget) are provisional.
- **Memory:** original image bytes stay in memory for the session, and nothing has been measured on Android.
- **Not verified:** the LifeFlow host-store path (`AssetSource`) has only been exercised by tests with an in-memory host.
- **Open frame limitations:** titles cannot be renamed in the editor, and frame drags with widely spread members are drawn as vectors.
- **Still open from earlier:** endpoint handles for lines and arrows are needed before connectors; the overview bitmap remains deferred.

## 7. Decisions needed before S4-4

1. **S4-3 commit:** authorize a local commit, suggested as `feat(sketch): add image assets and frames`.
2. **Soft keyboard:** keep the cache valid when the canvas only shrinks, or stop resizing the canvas for the keyboard (Android typing evidence above).
3. **Overview bitmap:** the device zoom-out data (2.1 to 2.7 s until sharp at 10,000) is now available for the decision.
4. **Frame drags with spread members:** accept vector frames, or move members next to their frame in z-order when they join. That would change z-order and needs approval.
5. **S4-4 connectors per ADR-0015,** after line and arrow endpoint handles. Proposed only after this review.

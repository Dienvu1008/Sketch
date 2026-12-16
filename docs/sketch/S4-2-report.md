# S4-2 milestone report: text and sticky notes

Scope: the owner's S4-2 review decisions: commits, ADR updates, the font-license category, follow-ups from S4-1, S4-2 itself, and the full-editor benchmark.

Environment for every result here: the same Windows machine as S3 and S4-0 (Windows 11 Pro build 26300, i5-12400F, RTX 5060, 75 Hz display), Flutter 3.47.2, Dart 3.13.2.
- Benchmarks: Flutter profile builds at device pixel ratio 1.0, in a window of 1264 x 615 logical px.
- Widget tests: `flutter test`, with the bundled font loaded.
- Android, the Note10+, pressure, palm handling and the Samsung keyboard are **unverified**. A new APK is built for the device checklist (section 7), but it has not been installed.

## 1. Commits (done before S4-2)

| Commit | Message | Content |
|---|---|---|
| `c4ff50d` | feat(sketch): add first usable freehand editor | S3, unchanged |
| `38e0461` | refactor(sketch): introduce layered scene cache | S4-0: layered cache, text layout boundary, routing, SHA-256, ADRs 0012 to 0016, S4-0 benchmarks |
| `90324b4` | feat(sketch): add shapes and object transformation | S4-1: transforms, shapes, handles, commands, modes, S4-0/S4-1 report |

- The two S4 commits were separated with an index built for S4-0 alone. That tree was exported and verified on its own: `check_all` passed, with 146 engine tests and 89 Flutter tests.
- That verification found that `check_all` failed on a fresh checkout, because the engine analyzer ran before `pub get`. The script now runs `pub get` first; this fix is in `38e0461`.
- Nothing is pushed. S4-2 is **not committed**: it waits for the owner's review.

## 2. ADR updates

| ADR | Change |
|---|---|
| 0012 text | Accepted for S4-2. Records the bundled font, strut line boxes, auto height, editing rules, the uniform-scale typography rule, and the updated fidelity contract. |
| 0013 image assets | Approved in principle. Adds the owner's requirements: block identity, portability, no silent loss, no destructive overwrite of unresolved assets (damaged blocks are carried through byte for byte; overwriting a file that would lose bytes asks first). Adds the seven-point verification list that must pass in S4-3 before acceptance. |
| 0014 frames | Approved. Membership changes **only through explicit actions** (create from selection, add, remove); the proposed centre-on-drop rule is withdrawn. Deleting a frame keeps its members. Lists the tests S4-3 needs. |
| 0015 connectors | Approved for S4-4. Adds local port coordinates `(u, v)`, optional waypoints for both routings, per-end arrowheads and optional labels. Detaching on delete uses the last resolved position, in the same batch. Endpoint handles for lines are a prerequisite. |
| 0016 layered cache | Overview bitmap deferred, per the owner. Section 6 has the evidence asked for. |
| **0017 (new)** | Font-asset license category. OFL-1.1 is allowed for font files only, under recorded conditions. The general dependency allowlist is unchanged. |

- **ADR-0018 is a LifeFlow document.** LifeFlow is not modified, so the amendment is ADR-0017 in this repository, scoped to Sketch.
- **Needed before LifeFlow integration:** LifeFlow's ADR-0018 and its license inventory must get the same category.

## 3. Font (ADR-0017)

- **Bundled font:** Noto Sans 2.015, four static faces, about 1.75 MB, the unchanged upstream files.
- **Manifest:** `packages/sketch_flutter/assets/fonts/noto_sans/FONTS.md` records name, version, source (pinned to a commit), sizes, SHA-256, copyright, the absence of a Reserved Font Name, and the trademark notice.
- **License:** the full OFL text ships as an asset. `registerSketchFontLicenses()` adds it to the app's license page, and the example app calls it at startup.
- **Vietnamese coverage:** checked from the files themselves, in all four faces, by `tools/font_info.dart` and `font_test.dart`.
- **Default:** the persisted family `default` maps to Noto Sans. CJK and emoji fall back to platform fonts.
- **Test-environment fallback:** the test environment has no fallback fonts, so CJK and emoji appear as boxes in the review images. That is expected, not a defect.

## 4. S4-1 follow-ups

| Item | Status |
|---|---|
| Rotation handle out of reach at the viewport edge (high priority) | **Fixed.** The handle goes above the top edge, below the bottom edge if that is off screen, and is clamped inside the view if both are. Hit testing uses the same position. Tested, and the S4-1 multi-selection image now shows it below the selection. |
| Endpoint handles for lines and arrows | Open. A prerequisite for completing connectors (S4-4). |
| Outlines per element in a multi-selection | Deferred, as allowed. |
| Flipping, arrow-key nudge | Deferred; not S4-2 blockers. |

The S4-2 work also found and fixed these defects in committed S4-1 code:
- **Broken toolbar strings.** A PowerShell editing step had removed string interpolations in the S4-1 toolbar. The shape, fill and align menus therefore had duplicate widget keys, which is an error when the menu opens. Tooltips and the polygon sides label were wrong too. The toolbar is rewritten. A new test opens every menu.
- **Dropped capture requests.** A capture requested while another capture was running was dropped, and never retried. On 10,000-element scenes this could leave the cache stale indefinitely; the first S4-2 benchmark run showed the 10,000 pan entirely as vector frames. Requests made during a capture are now re-evaluated when it ends.
- **Selection drag.** A press inside the selection frame now drags the selection, even where another element is on top. Releasing without moving selects the element under the pointer (Figma-like). Before this change, a press on an overlapping stroke took over the drag.

## 5. S4-2 implementation

**Engine (pure Dart, no Flutter):**
- **TextElement** gains:
  - weight (replaces the bold flag, which old files still map to 700), line height and padding;
  - `autoHeight`;
  - a full `copyWith`, including id and extra members.
- **StickyNoteElement** gains family, weight, alignment, line height and padding (default 12).
- **JSON and SKCH:** both write the new fields. Files from before S4-2 load with their old defaults, and unknown members survive.
- **`textRunOf` and `stickyTextRuns`** turn persisted style into runs. Rendering, SVG export and the editor field share them.
- **SVG export** writes numeric weights and `Noto Sans, sans-serif`.
- **Validation** covers weight, line height and padding.
- **Uniform scaling** scales font size and padding; non-uniform scaling re-wraps.

**Flutter package:**
- **Shared style:** `sketchTextStyle`, `sketchStrutStyle` (every line exactly font size x line height) and `buildTextPainter` serve the renderer, the layouter and the field. `FlutterTextLayouter` now reports the empty line after a trailing newline.
- **Editor:**
  - text and sticky tools, double tap or Enter to edit, and a `TextEditOverlay` (a field with transparent glyphs over the renderer's preview);
  - one operation per session, empty boxes discarded, a box edited to nothing removed;
  - style commands for size, bold, alignment, color and note color;
  - the overflow marker, and auto-height refitting on edits, style changes and resizes;
  - keyboard routing: while typing, keys belong to the field, except Escape, Ctrl+Enter and Ctrl+B. T and N select the tools.
- **Autosave safety:** `snapshot()` commits an open edit first, so typed text is never lost.
- **Toolbar:** text and note tools, plus font size, bold, alignment and note color.
- **Kept intentionally small:** no rich text, no per-character styles, no lists, no links, no font picker.

**PNG and SVG:** PNG is Flutter's rendering. SVG has exactly the same lines and baselines when it is exported with `FlutterTextLayouter`. Glyphs depend on the SVG viewer, because the font is named, not embedded. Pixel identity is not claimed (ADR-0012).

## 6. Verification

`tools/check_all.ps1`: all steps OK (the final run is after this report was written; see section 9).

| Check | Result |
|---|---|
| Engine purity, boundaries | OK. Engine has no dependencies; `sketch_flutter` depends on flutter and sketch_engine (fonts are assets, not dependencies). |
| sketch_engine analyze / test | no issues / **166** passed (159 + 7 text model) |
| sketch_flutter analyze / test | no issues / **150** passed (116 + 34) |
| example analyze / test | no issues / 10 passed |
| spikes/s1 (historical) | 49 passed |

New tests:
- **`text_model_test.dart` (engine, 7):**
  - JSON and SKCH round trips of every field, with Vietnamese, decomposed (NFD) marks, a surrogate pair and CJK kept exactly;
  - legacy files;
  - uniform and non-uniform scaling;
  - duplicate;
  - validation;
  - sticky runs;
  - SVG family and weights.
- **`font_test.dart` (9):**
  - Vietnamese coverage of all four faces, from the character maps;
  - checksums against the manifest;
  - composed and decomposed Vietnamese giving the same width;
  - bold and italic faces;
  - wrapping at four widths with no lost characters, no line starting with a combining mark, and exact line heights;
  - fallback text (CJK, emoji, Greek, Cyrillic) keeping exact line heights;
  - hard and trailing breaks;
  - renderer, layouter and SVG giving the same lines.
- **`editor_text_test.dart` (12):**
  - create, type, commit, undo and redo;
  - an empty box discarded, a box edited to empty removed;
  - multi-line auto height;
  - double tap to edit, with the outside press swallowed and no stroke drawn;
  - keys routed to the field (Delete and Ctrl+Z leave the scene alone), Ctrl+B, T and N;
  - the field's position at zoom 2;
  - style commands as one step;
  - sticky creation and an SKCH save and reopen with Vietnamese and emoji;
  - overflow detection;
  - resizing: re-wrap, a manual height, Shift scaling the type;
  - the rotation handle at the top edge, driven by pointer events;
  - every toolbar menu opening without errors.
- **`mixed_scene_test.dart` (10):**
  - layered cache equals vector rendering (within 4 levels) for four live ranges on scenes with strokes, shapes, text and notes over two layers;
  - an edit preview of a mid-z note served from the same bitmap and matching vectors;
  - exact JSON and SKCH round trips;
  - SVG `tspan` count equal to the laid-out lines;
  - PNG export draws the text;
  - hit testing in z-order.
- **`editor_objects_test.dart` (+1):** dragging from inside the selection frame.

Visual evidence (`docs/sketch/results/`):
- `s4-2-text-and-notes.png`: weights, italic, alignment, background, rotation, Vietnamese, notes with and without a title, a selected overflowing note with its marker.
- `s4-2-editing.png`: the real editor widget during an editing session on a rotated note. The caret is at the end of the rendered text.
- `s4-1-shapes-*.png`: regenerated; the multi-selection image shows the moved rotation handle.

## 7. Full-editor benchmark (new baseline)

`example/lib/editor_bench.dart` (suite `editor`) drives the real `SketchCanvas`, toolbar and controller with synthetic pointer events through Flutter's gesture binding. The layered cache is on, with the default configuration. Scenes:
- 80 % strokes, 30 % of them translucent;
- 8 % shapes;
- 7 % text boxes in Vietnamese and English;
- 5 % sticky notes.

Two runs: `s4-2-editor-bench-windows-run1.json` and `-run2.json`. Each cell is run 1 / run 2: frame time p50 in ms (build plus raster), then the worst frame, and the source of the frames (cache or vector).

| Scenario | 2,000 | 2,000 dense | 10,000 |
|---|---|---|---|
| First capture after load, until sharp | 330 / 307 ms | 363 / 334 ms | 382 / 444 ms |
| Pan | 9.9 / 1.7, max 16 / 3.4, cache | 9.5 / 1.8, max 17 / 3.5, cache | 9.6 / 2.0, max 32 / 9, cache |
| Drag a mid-z selection (press inside its frame) | 11.0 / 2.9, max 33 / 7, cache | 10.5 / 2.8, max 19 / 30, cache | 10.9 / 3.6, max 25 / 5.5, cache |
| Press on an unselected element and drag at once | 23.5 / 13.6, max 76 / 30, **vector** | 37.2 / 25.3, 64 / 0 frames > 33 ms, **vector** | 32.6 / 25.8, 34 / 19 frames > 33 ms, **vector** |
| Resize by a corner handle, mid-z | 11.2 / 3.4, cache | 11.5 / 3.3, cache | 13.2 / 5.5, cache |
| Rotate by the handle, mid-z | 9.7 / 3.7, cache | 10.7 / 3.4, cache | 13.9 / 5.3, cache |
| Typing in a mid-z sticky note (30 chars/s) | 10.7 / 3.0, max **611** / 150 | 10.8 / 2.7, max 55 / 6 | 13.5 / 2.6, max 27 / 8 |
| Writing 8 pen strokes | 9.9 / 2.2 | 10.3 / 1.9 | 10.1 / 1.9 |
| Zoom out to 0.1 over 1 s | 12.1 / 2.3, max 157 / 94, 8 / 9 frames > 33 ms | 12.5 / 2.6, max 125 / 97 | 11.7 / 2.7, max **299 / 205** |
| Until sharp after stopping at 0.1 | 361 / 354 ms | 346 / 352 ms | **951 / 762 ms** |
| Zoom back to 1 over 1 s; until sharp | max 121 / 96; 309 / 315 ms | max 108 / 104; 398 / 354 ms | max 302 / 299; 353 / 340 ms |
| Cache images | 11.9 MB at the layer end, 23.7 MB with a mid-z selection (two slices) | same | same |
| Process RSS growth over the scene's script | 131 / 122 MB | 21 / 36 MB | 201 / 193 MB (peak RSS about 580 MB after the zooms) |

Reading the table:
- The p50 values near 10 ms in run 1 and about 2 to 3 ms in run 2 are display-pacing variance between runs, as in S2 and S4-0. Compare columns within a run.
- **Cache-served interactions** (pan, dragging a selection, resize, rotate, typing, writing) stay at 2 to 6 ms p50 in run 2, with no frames over 33 ms at 10,000 elements.
- **Pressing an unselected element and dragging it at once** is drawn as vectors. The element is inside a bitmap, and no capture can happen between the press and the first move. This is the slowest common interaction: 25 to 37 ms p50 on the dense and 10,000 scenes. It is the main candidate for the next rendering improvement, ahead of the overview bitmap.
- **Typing:** the first editing session after start had one long frame (611 ms in run 1, 150 ms in run 2). It is probably first-use setup of the text field and the font, and was not investigated further.
- **RSS** includes engine caches: decoded pictures and glyph atlases. The cache's own images are the computed 11.9 to 23.7 MB.

**Overview bitmap: the evidence the owner asked for.**
- **What deep zoom-out costs:**
  - a few long frames while zooming out past the cache's 0.25x limit: 2 to 9 frames over 33 ms per second of zooming, worst 94 to 157 ms at 2,000 elements and 205 to 299 ms at 10,000;
  - 0.35 s (2,000) to 0.76 to 0.95 s (10,000) until the view is sharp again after stopping.
- **What an overview bitmap would remove:** most of those long frames during the zoom. It would not remove the time to sharpness, because a sharp capture at the new scale is still needed.
- **User-visible size:** a stutter while zooming out over large boards. Zooming back in is already partly covered: the time to sharpness is similar, and the worst frames are 96 to 302 ms.
- **Recommendation:** keep it deferred until the Note10+ runs the same `editor` suite. If Android shows the same pattern with longer frames, the overview bitmap is justified for 10,000-element boards. Fixing press-and-drag is the more frequent win either way.

## 8. Limitations and unresolved issues

- Everything is Windows-measured. Android, Note10+, S Pen, the Samsung keyboard (Vietnamese Telex and VNI composition), handwriting-to-text and palm behavior are **unverified**. Steps 14 to 19 are added to `docs/sketch/device-checklist.md`, and the S4-2 APK is built (`example/build/app/outputs/flutter-apk/app-profile.apk`, 68.8 MB, contains the fonts and license).
- A finger pans and never selects or edits (S3 arbitration, unchanged). On a phone, text and notes are created and edited with the pen. Whether that is acceptable needs the owner's device check.
- Pressing an unselected element and dragging it at once falls back to vector frames (section 7).
- Line breaks across platforms are expected to match for text the bundled font covers. This is unverified. Text that needs fallback fonts (CJK, emoji) can differ.
- SVG names Noto Sans but does not embed it.
- The caret sits a few pixels right of the last glyph in `s4-2-editing.png`. Alignment is otherwise exact (tested at zoom 2). This needs a look on the device.
- Editing text inside a group is not tested; a tap probably selects the group, not the text in it.
- Notes have a fixed size; their text is clipped and marked, not auto-grown.
- Bold and italic apply to the whole element.
- Line and arrow endpoint handles, flipping and arrow-key nudge are still open (section 4).

## 9. State and next steps

- **Working tree:** S4-2 is uncommitted on top of `90324b4`. LifeFlow is untouched (`172dd76`, clean).
- **Owner decisions needed:**
  1. Review S4-2, then authorize a local commit. Suggested message: `feat(sketch): add text boxes and sticky notes`.
  2. Run the Note10+ checklist steps 14 to 19, including the `editor` benchmark, and decide on the overview bitmap from that data.
  3. Whether to address press-and-drag of unselected elements before S4-3. One option: pre-capture the element under a hovering pen or mouse. Another: accept vector frames.
  4. Amend LifeFlow's ADR-0018 at integration time (ADR-0017).
- **S4-3 proposal (after review):** images per ADR-0013 with its verification list, and frames per ADR-0014 with explicit membership.

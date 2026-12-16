# S4-2b report: press-and-drag and the mode-aware finger policy

Scope: the two interaction corrections the owner asked for before S4-3, plus the text-portability documentation.

Environment: Windows only, the same machine and toolchain as S4-2. Profile builds ran at device pixel ratio 1.0 in a 1264 x 615 window. Nothing here was run on Android.

## 1. Commit and documentation

- **S4-2:** committed as `4099599` (`feat(sketch): add text boxes and sticky notes`) on top of `90324b4`, `38e0461` and `c4ff50d`. No APKs and no build output were included. Nothing is pushed.
- **S4-2b:** the work in this report is **uncommitted**.
- **ADR-0012:** a new section, "SVG export limitation", states that text stays text, the family is named but not embedded, glyphs can differ when the font is missing or substituted, there is no pixel-identity claim, and CJK and emoji fallback is platform-dependent until tested.
- **Font files:** the Noto Sans files and `FONTS.md` are unchanged (checksums are verified by `font_test.dart`).

## 2. Hit-test-first selection and drag

Select tool, every pointer kind:

| Pointer down on | Tap (no movement past the threshold) | Movement past the threshold |
|---|---|---|
| A handle | (none) | resize or rotate, as before |
| A selected object | the selection becomes that object | drag the whole selection |
| An unselected object (the topmost eligible one) | select it | it replaces the selection and is dragged at once, in the same gesture, from the press point |
| Empty canvas inside the selection bounds | clear the selection | drag the selection |
| Empty canvas elsewhere | clear the selection | box selection (mouse, pen); pan (finger in whiteboard mode) |

Notes on the policy:
- **The object under the pointer wins.** The union box of a multi-selection no longer takes a press from an object that is under the pointer. This replaces the S4-2 behavior, where any press inside the selection frame dragged the selection.
- **Eligibility** is the existing hit tester: z-order, visible and unlocked layers, unlocked elements, rotation, and zoom.
- **Modifiers:** Shift, Ctrl or Command are additive. A press on an unselected object adds it and drags the whole selection. A tap on a selected object removes it. A box adds to the selection. A tap on nothing keeps the selection.
- **Thresholds** (logical screen pixels, provisional): drag threshold mouse 4, stylus 6, touch 10; hit radius mouse 6, stylus 8, touch 12.
- **The drag measures from the press point**, so nothing jumps by the threshold.
- **History:** a tap changes only the selection, which is not in history. A drag is one undo step.

**Rendering (no new cache subsystem):** at the press, the editor starts a capture with the pressed object as the live range. The stable below and above bitmaps stay, and the dragged object is drawn as a vector at its own z position, so compositing order is unchanged. Captures may now run during press, drag, resize and rotate gestures; those gestures do not change the scene.

## 3. Mode-aware finger policy

| | Sketch | Whiteboard |
|---|---|---|
| S Pen | draws; select tool edits objects | same |
| One finger | pans | selects, moves, resizes by handle (touch-sized target); pans empty canvas; a tap on empty canvas clears; creates objects with the shape, text or sticky tool; **never inks or erases** |
| Two fingers | pinch and pan | pinch and pan; the second finger cancels the first finger's gesture without changing anything |
| Open text field | a finger or the pen inside the element places the cursor and selects text; the keyboard and IME never pass through canvas arbitration; a press outside ends the edit and is swallowed | same |

- **Implementation:**
  - one arbiter flag, `ArbitrationConfig.touchInteracts`, which the controller sets from the mode;
  - `copyWith` on the configuration;
  - a pen arriving cancels an interacting finger, and that finger can no longer reset the pen's state;
  - the diagnostics export records the flag.
- **The S4-2 APK is rebuilt** with these changes: `example/build/app/outputs/flutter-apk/app-profile.apk`, version `0.4.1+5 (S4-2b)`. The device checklist describes the new behavior.

## 4. Tests

| Package | Result |
|---|---|
| sketch_engine | **175** passed (166, plus 9 arbiter policy tests) |
| sketch_flutter | **173** passed (150, plus 24 interaction tests, minus 1 S4-2 test that encoded the replaced rule) |
| example | 10 passed |
| spikes/s1 | 49 passed |
| Analyzers, purity, boundaries | clean |

**`editor_interaction_test.dart`** covers:
- the topmost of overlapping objects;
- a tap without movement leaving the document unchanged;
- the threshold in screen pixels at zoom 0.5, 1 and 4 and at origins of plus or minus 1e6;
- an immediate drag of an unselected object that overlaps the selection;
- the union box not stealing a press;
- locked objects and hidden layers;
- rotated hit areas;
- the stylus threshold;
- multi-selection drag, and a tap reducing the selection;
- empty areas inside the bounds;
- box selection, plain and additive;
- additive press and tap with Shift and Ctrl;
- undo and redo of an immediate drag being exactly one step;
- the finger policy in both modes: select, move, a touch-sized handle, pan, tap-to-clear, pinch, a second finger cancelling a drag, creation tools, no ink in either mode;
- the mode switch;
- a pen cancelling a finger;
- finger and pen inside an open text field;
- the cache being ready for a pending press, with the drag then served from the cache.

**`touch_interact_test.dart`** (engine) covers the arbiter rules.

All of these are synthetic events on Windows.

## 5. Benchmark: press on an unselected element and drag at once

The harness and script are the same as S4-2: a press at the viewport centre on a mid-z object, then a move every frame. Before: S4-2 `s4-2-editor-bench-windows-run1.json` and `-run2.json`. After: `s4-2b-interaction-bench-windows-run1.json` and `-run2.json`. Each cell gives run 1 / run 2.

| Scene | Before: frames from cache / vector | Before: p50, max, frames > 33 ms | After: frames from cache / vector | After: p50, max, frames > 33 ms |
|---|---|---|---|---|
| 2,000 | 0 / 103, 0 / 148 | 23.5 / 13.6 ms, max 76 / 30, 5 / 0 | 119 / 0, 116 / 0 | 10.7 / 12.8 ms, max 22 / 27, 0 / 0 |
| 2,000 dense | 0 / 89, 0 / 131 | 37.2 / 25.3 ms, max 58 / 33, **64 / 0** | 119 / 0, 127 / 0 | 11.4 / 10.5 ms, max 26 / 23, 0 / 0 |
| 10,000 | 0 / 81, 0 / 119 | 32.6 / 25.8 ms, max 60 / 43, **34 / 19** | 112 / 2, 116 / 2 | 11.7 / 12.0 ms, max 61 / 50, 3 / 2 |

How to read the table:
- **Frame source is the reproducible signal.** In both runs, the drag that was drawn entirely as vectors is now drawn from the cache. The only exception is 2 frames at 10,000 elements, drawn before the capture started at the press lands.
- **p50 values** are about 10 to 12 ms in both after-runs, which is the 75 Hz display pacing seen before. Before-run 1 was in the same pacing mode (p50 23.5 to 37.2 ms), so the p50 comparison is like for like: about 2x to 3x lower.
- **Remaining cost:** at 10,000 elements, 2 to 3 long frames (max 50 to 61 ms) remain at the press. They come from the one-shot capture recording on the UI thread. At 2,000 elements no frame exceeds 33 ms.
- **Holding 150 ms before moving:** every frame comes from the cache at all sizes, with 0 to 1 frames over 33 ms.
- **The `msUntilFirstCachedFrame` field** in these files also counts cache frames from before the drag began, during the pending press. It is not a measure of drag latency; use the vector-frame counts.
- **"drag mid-z selection" lost its meaning.** With the hit-test-first rule, pressing at a point where another object is on top drags that object. The benchmark searched for a point where the selected object itself is topmost and found none in these dense scenes, so this scenario measured another press-and-drag. Selection drags are covered by the tests and by the S4-2 numbers.
- **Other scenarios** (pan, resize, rotate, typing, writing, zoom) are unchanged within run-to-run variance. Time until sharp after zooming out at 10,000 elements was about 1.03 s in both runs, against 0.76 to 0.95 s in S4-2. That is not investigated; the zoom path did not change.

## 6. Unverified until the Note10+ run

- Samsung Keyboard Vietnamese input.
- Real cursor and selection behavior in the text field, with a finger and with the S Pen.
- Finger interaction on the canvas and the provisional thresholds.
- Line breaks and font fallback on Android.
- Cache and rendering behavior on Android.

The diagnostics export is unchanged except for the added policy flag.

## 7. Next

- **Commit:** S4-2b is uncommitted. With approval I commit it locally as `fix(sketch): hit-test-first drag and mode-aware finger input`, then start S4-3 (images per ADR-0013, frames per ADR-0014) on top of it.
- **Overview bitmap:** stays deferred.

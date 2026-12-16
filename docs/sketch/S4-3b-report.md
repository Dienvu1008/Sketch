# S4-3b report: keyboard and cache, device benchmarks

Scope: the owner's instructions after the S4-3 review:
- commit S4-3;
- keep the cache when the Android soft keyboard shrinks the canvas;
- an overview-bitmap spike (no production feature, no ADR);
- record the frame-drag limitation;
- prepare the S4-4 proposal (reviewed separately).

## 1. Commit

S4-3 is committed as `0b4c87c` (`feat(sketch): add image assets and frames`).
- `check_all` passed and the staged diff was reviewed before committing.
- The staged changes contained only S4-3 work. `s4-2-editing.png`, which the evidence test rewrites on every run, was restored and left out.
- No APKs, build output or temporary files are included. Nothing is pushed.
- LifeFlow is unchanged at `172dd76`.
- ADR-0013 and ADR-0014 are accepted **for the standalone Sketch editor only**. That is not approval of LifeFlow integration or synchronization behavior.

This work is committed as the production fix `fix(sketch): preserve canvas cache across viewport resize`; the overview spike is a separate commit.

## 2. Soft keyboard and the cache

The changes are now told apart:

| Change | Before | Now |
|---|---|---|
| Scene | identity check per entry (unchanged) | unchanged |
| Viewport size (keyboard, window, rotation) | cache invalidated | kept; served while its bitmaps cover the whole new viewport. A larger viewport they do not cover is not served (no blank strip) and is recaptured at idle |
| Viewport origin (the canvas moves on screen) | not relevant: canvas coordinates | unchanged |
| Scale | zoom-ratio rule | unchanged |
| Device pixel ratio | invalidated | invalidated (resolution) |

Keeping the editor usable:
- While a text field is open and the canvas shrinks, the view pans just enough to keep the edited element above the keyboard, with a 16 px margin. It also follows the box as typed lines make it grow (`ensureEditingVisible`).
- The field moves with the element. Its text, selection and IME composing range are untouched; tested over five open and close cycles with a composing value.
- **Fixed a related bug:** after `load` on an already laid-out canvas, the fit-to-content was left pending until the next resize. The view then jumped when the keyboard first opened. The fit now happens at load.

Tests (`keyboard_viewport_test.dart`, with simulated view insets):
- the cache survives keyboard open, and its frames match vector rendering within 4 levels;
- a larger viewport is refused and recaptured, and a new pixel ratio invalidates;
- five keyboard cycles while editing: the note stays above the keyboard, the composing value and field position are correct, and no capture is needed;
- multi-line typing above the keyboard: the view follows the box line by line;
- selection changes do not move the view.

One S4-0 cache test encoded "any viewport change refuses" and was updated to the new rule.

Note10+ evidence (`s4-3b-editor-bench-note10plus-run1.json` against the S4-3 build `s4-3-editor-bench-note10plus-run1.json`, one run each). The typing scenario opens the real soft keyboard, because it focuses the text field.

| Typing in a mid-z note | S4-3 | S4-3b |
|---|---|---|
| 2,000 | p50 25.7 ms, max 366 ms, 11 frames > 33 ms, cache 15 / vector 8 | p50 16.5 ms, max 104 ms, 2 > 33 ms, cache 58 / vector 0 |
| 2,000 dense | p50 29.3, max 352, 12 > 33, cache 22 / vector 8 | p50 18.1, max 43, 2 > 33, cache 64 / vector 0 |
| 10,000 | p50 41.6, max 1,250, 6 > 33, cache 8 / vector 5 (cache 0 MB) | p50 27.1, max 46, 7 > 33, cache 54 / vector 0 |

- **Verified on the device:** the keyboard no longer invalidates the cache.
- **What remains:** about 16 to 27 ms p50 per frame while typing. That is the cost of text layout and the preview per character on this device, and it is not investigated.
- **Still to test by hand (provisional until then):** Vietnamese composition with the Samsung Keyboard, multiline input, cursor movement and selection with finger and pen, scrolling while editing, and repeated keyboard cycles. Steps are in the device checklist.

## 3. Overview-bitmap spike

Reported separately in `S4-3b-overview-spike-report.md` (experimental; committed on its own).

## 4. Frame dragging (owner decision recorded)

The current behavior is kept: frame members keep their global z-order, and the drag is drawn as vectors when the frame and its members span more than `maxLive` (400) z positions.
- **Windows:** 10 to 14 ms per frame on normal scenes, 29 to 33 ms on dense scenes.
- **Note10+:** 51 ms p50 at 10,000 elements (one run). In the 2,000 runs the frame title was outside the 360 px wide phone view, so that scenario did not move a frame.

This is a known limitation. It will be reassessed after S4-4. Any optimization must preserve interleaved z-order and transparency exactly (ADR-0014).

## 5. Other Note10+ numbers (S4-3b build, one run)

| | 2,000 | 2,000 dense | 10,000 |
|---|---|---|---|
| Pan p50 | 9.0 ms, cache | 8.3 ms, cache | 8.7 ms, cache |
| Press-and-drag an unselected element p50 | 14.4 ms, 1 vector frame | 14.6 ms, cache | 15.3 ms, cache |
| Resize / rotate p50 | 14.8 / 12.9 ms | 14.7 / 14.3 ms | 23.6 / 24.5 ms |
| Zoom out to 0.1, until sharp | 750 ms | 777 ms | 2,236 ms |
| First capture after opening | 383 ms | 653 ms | 1,727 ms |

Inserting a 3000 x 2000 PNG took 37 ms to check and hash, and it was decoded after 173 ms. These are synthetic in-app images, not camera photos. Process RSS reached 880 MB after the 10,000-element zooms.

## 6. Unverified, as instructed

- Real image import from the camera.
- Image decoding and memory with real photos.
- Image transforms with the S Pen and a finger.
- Frame membership and movement by hand.
- Vietnamese editing with the Samsung Keyboard.
- Rendering and cache behavior under real interaction.

Checklist steps 14 to 23 remain for the owner. The device runs above are automated: synthetic events, no touch or pen.

## 7. Device use

All runs used the Wi-Fi debugging connection while the phone was on its home screen:
- 12:31 to 12:33: S4-3b editor benchmark;
- 12:35 to 12:38: two overview-spike runs.

The S4-3 benchmark build had started earlier, at 11:37, when the phone was unlocked; that run is kept as `s4-3-editor-bench-note10plus-run1.json`. Its frame-drag scenario predates the generator fix and is not valid.

The normal app (`0.5.0+6`, commit stamp `0b4c87c-uncommitted-S4-3b`) is installed again. The sample image is in `Sketch/import`. Battery went from 48 % to 45 % and temperature from 30 to 33 °C.

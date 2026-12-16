# S4-3b experimental report: progressive overview rendering spike

Status: **experiment only.** The spike code lives in the example app (`example/lib/overview_spike.dart`, benchmark suite `overview`) and is not used by `sketch_flutter` or the editor. Nothing changes in production behavior, and no ADR is accepted. The vector scene remains the only source of truth; every overview is a derived cache.

Environment: as in `S4-3b-report.md` (Windows profile builds; Note10+ over Wi-Fi debugging, automated, synthetic input).

## Design and results

`example/lib/overview_spike.dart` (suite `overview`) compares, on the same mixed scenes (strokes, shapes, text, notes, images, frames) and scripts:
- **A, layered:** the current policy. The cache when it can serve, otherwise vector frames; a one-shot capture 250 ms after the view stops.
- **B, overview:** as A, plus a low-resolution bitmap of all content (2048 device px on the longer side, rendered once by the same vector walker) drawn when the cache cannot serve and the view is at or below the overview's scale.
- **C, progressive:** as B, but the overview is also drawn **upscaled** as a preview at any scale until the sharp capture lands.

Both overviews are derived: they are valid only for the exact scene object, so an edit makes them stale until regenerated at idle. The vector scene remains the source.

Results: Windows two runs, Note10+ two runs (`s4-3b-overview-spike-*-run*.json`). Each cell gives run 1 / run 2.

| 10,000 elements | A layered | B overview | C progressive |
|---|---|---|---|
| Zoom out to 0.1: worst frame, Windows | 219 / 302 ms | 8 / 8 ms | 8 / 7 ms |
| Zoom out to 0.1: worst frame, Note10+ | 371 / 26 ms | 233 / 387 ms | 99 / 118 ms |
| First cached or overview frame after stop, Note10+ | none until sharp | 214 / 180 ms | 17 / 17 ms |
| Full quality after stop, Windows | 774 / 646 ms | 425 / 417 ms | 430 / 428 ms |
| Full quality after stop, Note10+ | 2,393 / 1,941 ms | 1,565 / 1,506 ms | 1,169 / 1,147 ms |
| Zoom in to 1: worst frame, Note10+ | 109 / 127 ms | 53 / 15 ms | 23 / 26 ms |
| Overview generation, Windows / Note10+ | (none) | 155 / 737 ms | 159 / 769 ms |
| Overview memory | 0 | 15.9 MB | 15.9 MB |
| Writing 4 strokes at 0.15 (regeneration after each), Note10+ | max 124 / 100 ms, 1 / 3 frames > 33 | max 172 / 167, 10 / 9 > 33 | max 171 / 169, 10 / 10 > 33 |

| Fidelity of the overview against vectors (10,000 elements) | at 0.1 | at 0.3 | at 0.6 |
|---|---|---|---|
| Windows: mean abs diff / sharpness ratio | 1.8 / 0.78 | 5.5 / 0.85 | 7.3 / 0.75 |
| Note10+ (DPR 4): mean abs diff / sharpness ratio | 2.6 / 0.92 | 10.5 / 0.66 | 11.7 / 0.65 |

- At 2,000 elements the pattern is the same, with smaller numbers (`s4-3b-overview-spike-*`).
- The sharpness ratio is the gradient energy of the overview frame over that of the vector frame. 1 is as crisp; 0.65 is visibly soft. Text in the overview is legible at 0.1 and soft at 0.3 and above.

Findings:
1. **Deep zoom-out stutter:** the overview removes it on Windows (B and C). On the Note10+, **only C** removes most of it, because at DPR 4 a 2048-device-px overview is only 512 logical px, and B can rarely use it without upscaling.
2. **Time to full quality:** C halves it on the device (about 1.15 s against 1.9 to 2.4 s). Vector frames no longer compete with the capture.
3. **Preview quality:** C's preview is clearly blurry above about 0.25 zoom on the device (sharpness 0.65). It is acceptable as a transient preview of less than about 1.2 s, not as a resting state.
4. **Editing cost:** regenerating the overview after every edit causes hitches, 10 frames over 33 ms and worst frames of about 170 ms on the device. Regeneration (0.74 s at 10,000 on the device) must not run on every edit while the user works.
5. **Memory:** about 16 MB on top of the layered cache (21 to 43 MB on the device).
6. **Fidelity:** z-order, transparency and images are correct in the overview, because it is a plain render of the same walker. It is only lower resolution.

**Recommendation:** pursue C (progressive) as the production design, with two changes before an ADR:
- **Resolution:** size the overview in logical pixels, not device pixels (for example 2048 logical px, about 64 MB at DPR 4), or as a two-level pyramid. This needs a memory budget decision for Android.
- **Regeneration:** do not regenerate on every edit. Regenerate in chunks, deferred until the user has been idle for longer (for example 2 s) and never while a gesture runs. Show the stale overview only if fidelity allows that (it does not as written). Otherwise fall back to the current behavior until it is regenerated.

This should be decided with the owner after review. **No production code was added for the overview.**


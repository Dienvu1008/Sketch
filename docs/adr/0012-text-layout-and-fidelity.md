# ADR-0012: Text layout, editing and the PNG/SVG fidelity contract

- Status: **Accepted for S4-2** (implemented). The fidelity contract is Windows-verified only; cross-platform behavior is unverified until the Note10+ run.
- Evidence:
  - Code: `sketch_engine/lib/src/text.dart`, `render.dart` (`textRunOf`, `stickyTextRuns`), `sketch_flutter/lib/src/text_layout.dart`, `editor/text_edit_overlay.dart`.
  - Tests: `test/text_model_test.dart` (engine), and `font_test.dart`, `editor_text_test.dart`, `mixed_scene_test.dart`, `text_layout_test.dart` (Flutter).
  - Measurement: `docs/sketch/results/s4-0-bench-windows-run*.json` (text layout) and `s4-2-editor-bench-windows-run*.json` (full editor).

## Separation of concerns

| Concern | Where | Notes |
|---|---|---|
| Persisted content and style | `TextElement` / `StickyNoteElement` in the engine | text; font family name; size; weight (100 to 900); italic (text boxes); line height (multiple of size); alignment; box width and height; padding; colors; `autoHeight` (text boxes); title (notes) |
| Text runs | `textRunOf` and `stickyTextRuns` in the engine | the one place where a box, its padding and its style become a run; the renderer, SVG export and the editor's text field all use it |
| Measurement and layout | `TextLayouter` interface in the engine; `FlutterTextLayouter` in `sketch_flutter` | the engine never imports Flutter or `TextPainter` |
| Interactive editing | `TextEditOverlay` in `sketch_flutter`: a `TextField` with transparent glyphs, transformed onto the run's text area | each change updates a preview scene; one operation (add, replace or remove) per editing session |
| Flutter rendering | `FlutterRenderSink.drawText` paints `buildTextPainter(...)` | `sketchTextStyle` and `sketchStrutStyle` are shared by the painter, the layouter and the text field |
| SVG export | `exportSvg(..., layouter:)` writes one `<tspan>` per laid-out line with explicit x and baseline, clipped to the box | the host passes `FlutterTextLayouter` to get Flutter's line breaks |

## Rules

- **Font (ADR-0017):** the persisted family `default` is the bundled **Noto Sans 2.015** (Regular, Bold, Italic, Bold Italic). Other family names are platform fonts. Characters Noto Sans does not map, such as CJK and emoji, fall back to platform fonts. SVG names `Noto Sans, sans-serif` and does not embed the font.
- **Weights:** stored as 100 to 900. The bundled faces are 400 and 700; other weights show the nearest face. The tool bar offers regular and bold.
- **Wrapping:** at the box width minus padding. Words longer than a line break at the character level. `\n` is a hard break, and a trailing `\n` makes an empty last line, where the caret can sit.
- **Line boxes:** every line is exactly `fontSize x lineHeight` tall, forced by a strut. The extra space is split evenly above and below, so a taller fallback glyph does not change line heights. The height of a text is therefore `lines x line height` (tested).
- **Bounding box:** the persisted width and height are the element's bounds. Hit testing and culling use them without any layout. Nothing is laid out at load.
- **Auto height (text boxes):** with `autoHeight`, the editor sets the height to the laid-out height plus padding after each edit, style change or width change. It is part of the same operation. Moving a handle that changes the height of a single box turns auto height off.
- **Overflow:** text is **clipped to the box** in PNG and SVG alike, so both show the same region. The editor marks a selected box or note whose text overflows. SVG export lists overflowing text in its warnings. Overflowing content is never deleted.
- **Resizing:** a non-uniform scale changes only the box, and the text re-wraps at its own size. A uniform scale (a corner with Shift, or a multi-selection containing rotated content) also scales the font size and padding.
- **Editing:**
  - The text tool creates a box (tap: width 12 x font size; drag: the dragged width). The sticky tool creates a 200 x 200 note centred on the tap. A double tap with the select tool, Enter on a selection, or a tap with either tool on an existing box edits it.
  - Escape or Ctrl+Enter ends the session, and so does a press outside the element; that press is swallowed and does not draw or select.
  - While the field is open, every other key goes to it (Delete, Ctrl+Z and so on are the field's). Ctrl+B toggles bold for the whole element. There is no per-character styling.
  - An empty new text box is discarded. A text box edited down to nothing is removed (one undoable step). Notes are kept even when empty.
- **Font sizes** are document units: they zoom with the document, unlike brush and stroke widths, which are set in screen pixels.

## Fidelity contract

1. With `FlutterTextLayouter`, the SVG contains **exactly the lines and baselines Flutter lays out**. This is tested on mixed scenes: the number of `tspan` elements equals the laid-out lines of every run.
2. **The glyphs are not guaranteed identical.** An SVG viewer draws them with whatever font it resolves for `Noto Sans, sans-serif`; Noto Sans is not embedded. Pixel identity between PNG and SVG is not claimed and not tested.
3. Without a Flutter layouter (pure Dart export), line breaks come from `EstimateTextLayouter`, and the export says so in its warnings. On the S4-0 platform-default font, the estimate matched Flutter's line breaks in 8 of 72 cases. It is only a fallback.
4. **Across platforms:** with the bundled font, Latin, Vietnamese, Greek and Cyrillic text uses the same font file and the same Flutter shaper on every platform, so line breaks are expected to match. That is **unverified** until the Note10+ run. Text that needs fallback fonts (CJK, emoji) can still wrap differently, because those glyphs come from the platform.
5. **Editing view:** while typing, the user sees the renderer's own drawing of the preview element. The text field contributes only the caret, the selection and input, so the look does not change at the commit.

## SVG export limitation (explicit)

- Text stays text in the SVG. It is never converted to paths or raster content.
- The SVG names the intended family (`Noto Sans, sans-serif`) and does **not** embed the font.
- Where the font is unavailable or substituted, glyph shapes and widths can differ from the PNG. Lines are placed explicitly, so line breaks do not move, but a wider substitute font can overflow its box and is then clipped.
- Pixel-identical output across renderers is not claimed.
- CJK and emoji fallback is platform-dependent in both PNG and SVG until tested on devices. The bundled font set is not expanded without a specific product requirement.
## Cost

- `FlutterTextLayouter.layout` costs 45 to 57 µs per short label (S4-0).
- Typing into a mid-z sticky note in the full editor: 30 characters per second, every frame served from the layered cache, p50 2.6 to 13 ms, on 2,000 to 10,000 element mixed scenes (`s4-2-editor-bench-windows-run*.json`).
- The first editing session after start had one long frame (610 ms in run 1, 150 ms in run 2, 2,000 elements). It is probably first-use setup of the text field and the font; this is not investigated further.
- The sink still re-lays out visible text every frame. A per-element painter cache is the next step only if text shows up as dominant in a profile; it has not so far.

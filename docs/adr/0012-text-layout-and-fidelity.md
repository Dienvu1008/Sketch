# ADR-0012: Text layout, editing and the PNG/SVG fidelity contract

- Status: **Proposed** (spike done; model changes land in S4-2)
- Evidence: `sketch_engine/lib/src/text.dart`, `sketch_flutter/lib/src/text_layout.dart`, `test/text_layout_test.dart` (8 tests); real-font measurement in `docs/sketch/results/s4-0-bench-windows-run1.json` and `-run2.json` (scenario "text layout")

## Separation of concerns

| Concern | Where | Notes |
|---|---|---|
| Persisted content and style | `TextElement` / `StickyNoteElement` in the engine | text, font family name, fallback names, size, weight (100 to 900), italic, line height (multiple of size), alignment, box width and height, padding, colors |
| Measurement and layout | `TextLayouter` interface in the engine; `FlutterTextLayouter` in `sketch_flutter` | the engine never imports Flutter or `TextPainter` |
| Interactive editing | `sketch_flutter` editor (S4-2): a Flutter `EditableText` overlaid on the element | editing never writes per keystroke; it commits one `ReplaceElement` per editing session |
| Flutter rendering | `FlutterRenderSink.drawText` paints `buildTextPainter(...)` | the same function `FlutterTextLayouter` uses |
| SVG export | `exportSvg(..., layouter:)` writes one `<tspan>` per laid-out line with explicit x and baseline, clipped to the box | the host passes `FlutterTextLayouter` to get Flutter's line breaks |

## Rules (MVP)

- **Font:** the family is a name; `default` is the platform's default sans-serif. Fallback names are passed to Flutter and listed in the SVG `font-family`. **No font is bundled.** A bundled font would make layout identical across Windows and Android, but open fonts are typically OFL-1.1, which is not on LifeFlow's ADR-0018 accepted list. That is an owner decision.
- **Wrapping:** at the box width minus padding. Words longer than a line break at the character level. `\n` is a hard break.
- **Line spacing:** `lineHeight` times font size, with the extra space split evenly above and below (`TextLeadingDistribution.even`).
- **Bounding box:** the persisted width and height are the element's bounds. Hit testing and culling use them without any layout.
- **Overflow:** text is **clipped to the box** in PNG and SVG alike, so both show the same region. The editor shows an overflow marker. For text boxes in auto-height mode, the editor grows the height after each edit (one undoable change). SVG export lists overflowing text in its warnings. Overflowing content is never deleted.
- **Resizing:** changing the width re-wraps; the font size does not change. Uniform corner scaling may scale the font size (S4-2 decision).

## Fidelity contract

1. With `FlutterTextLayouter`, the SVG contains **exactly the lines and baselines Flutter lays out** (tested: one `tspan` per line, same text, baselines within 0.001).
2. **The glyphs are not guaranteed identical.** The SVG viewer draws them with whatever font it resolves for the named family. Pixel identity between PNG and SVG is not claimed and not tested.
3. Without a Flutter layouter (pure Dart export), line breaks come from `EstimateTextLayouter`, and the export says so in its warnings. On this machine's default font the estimate matched Flutter's line breaks in **8 of 72** cases and the line count in **23 of 72** (corpus of 6 texts including Vietnamese diacritics, 4 widths, 3 sizes). The estimate is only a fallback.
4. Across platforms (Windows against Android), layout can differ because the default fonts differ. A document laid out on one device can wrap differently on another. This is clipped and flagged, never silently lost, and is to be checked on the Note10+.

## Cost

`FlutterTextLayouter.layout` costs 45 to 57 µs per short label on this machine (1,000 layouts, profile build). The Flutter sink caches one `TextPainter` per (text, style, width, color) within a paint, and the path cache does not cover text, so every frame re-lays out visible text. That is acceptable at hundreds of labels. A per-element painter cache keyed by element identity is the next step if mixed-scene benchmarks show text dominating.

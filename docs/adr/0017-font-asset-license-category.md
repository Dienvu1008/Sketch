# ADR-0017: Font-asset license category (OFL-1.1) and the bundled default font

- Status: **Accepted** (owner decision, S4-2). It amends the dependency license policy of LifeFlow ADR-0018 for the Sketch repository only. LifeFlow's own ADR-0018 and `tools/fitness/license_inventory.txt` are not changed here (LifeFlow is not modified in S4). The same amendment must be made there, and reviewed, before Sketch is integrated into LifeFlow.
- Evidence: `packages/sketch_flutter/assets/fonts/noto_sans/FONTS.md`, `tools/font_info.dart`, `packages/sketch_flutter/test/font_test.dart`

## Decision

1. ADR-0018's accepted list for **packages and dependencies** (MIT, Apache-2.0, BSD, MPL-2.0 with conditions) is unchanged. OFL-1.1 is **not** added to it. A Dart or Flutter package under OFL-1.1 is still rejected.
2. A separate category, **font assets**, is introduced. It permits font files (TTF or OTF) under SIL Open Font License 1.1 only, and only when all of the following hold:
   - The license is verified to be OFL-1.1 from the upstream source. The full license text ships next to the font files (`OFL.txt`) and is registered with the application's license page (`registerSketchFontLicenses()`).
   - The font name, version, upstream source (pinned to a commit or tag), byte size and SHA-256 of every file are recorded in a `FONTS.md` manifest in the font directory.
   - Reserved Font Name declarations are checked and recorded. If a font declares one and is modified, it must be renamed. The preferred practice is to ship the upstream files **unchanged**, so no renaming question arises.
   - Fonts are distributed only as part of the application, never sold on their own.
   - The font author's or a trademark owner's name is never used to suggest endorsement.
3. Adding another font, or a new version of this one, means a new `FONTS.md` entry and review under these rules. It is not automatic.

## Bundled default font

- **Noto Sans 2.015**, four static faces (Regular, Bold, Italic, Bold Italic), about 1.75 MB in total, unchanged upstream files. No Reserved Font Name. The name table carries a trademark notice for "Noto", which is recorded.
- **Why Noto Sans:** it maps every Vietnamese letter (precomposed, both cases) and the combining tone marks in all four faces, which is verified by `font_test.dart` from the files' character maps. It also covers Latin, Greek and Cyrillic, so fewer characters need fallback. It is maintained upstream with pinned releases. Be Vietnam Pro was considered; it is designed for Vietnamese but covers fewer scripts.
- **Use:** the persisted family name `default` means "the editor's controlled default font". `sketch_flutter` maps it to the bundled Noto Sans, and layout is then the same font on every platform. Weights other than 400 and 700 are shown with the nearest bundled face. Characters the font does not map, such as CJK or emoji, fall back to platform fonts. That is the only platform dependence left in default text, and it is noted in the fidelity contract (ADR-0012).
- **SVG:** text in the `default` family is written as `font-family="Noto Sans, sans-serif"`. The font is not embedded, so the viewer shows Noto Sans only if it is installed, and otherwise a sans-serif. This is reported in the export warnings.
- **Scope:** there is no font picker and no font management. A host may still persist and render other family names, which then depend on the platform.

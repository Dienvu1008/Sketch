# Bundled font: Noto Sans 2.015

These files are distributed under the font-asset license category of ADR-0017 (SIL Open Font License 1.1). They are
the upstream files, unchanged. The full license is in `OFL.txt` in this directory and must ship with the fonts.

| File | Bytes | SHA-256 |
|---|---|---|
| NotoSans-Regular.ttf | 431364 | f3961a9cde016d41a4879aecda1474d3a36d6bf54fa0e4643de029cc2248b0e8 |
| NotoSans-Bold.ttf | 432376 | 87cb2d84472a7d66da659ee47b6cdb9552326e8c128245231f191b6ac72529d9 |
| NotoSans-Italic.ttf | 446880 | 678288f868807d4d64a6f3b51466871d117d915780381ce9d0ed4b3bcbd06d37 |
| NotoSans-BoldItalic.ttf | 441936 | 3d367743f371f28671d2764e911a53d7c20ec9b6aa8791d059e7090389fc52a5 |

- **Name and version:** Noto Sans, `Version 2.015` (name table id 5), static unhinted TTF.
- **Copyright:** Copyright 2022 The Noto Project Authors (https://github.com/notofonts/latin-greek-cyrillic).
- **License:** SIL Open Font License 1.1. `OFL.txt` was taken from the upstream source repository at tag `NotoSans-v2.015` (commit `0aabc14885f9edaf467f05a2499a1a00c09f0b56`).
- **Reserved Font Name:** none. The copyright line in `OFL.txt` and the font name tables declare no Reserved Font Name.
- **Trademark:** the name table says "Noto is a trademark of Google LLC." The application must not suggest that Google or the Noto authors endorse it.
- **Font files source:** `https://raw.githubusercontent.com/notofonts/notofonts.github.io/0e03236297f1d4827976821753e93efc2bce365a/fonts/NotoSans/unhinted/ttf/<file>`. That repository is the Noto project's official distribution of built fonts. The URL is pinned to a commit.
- **Coverage:** 2,962 to 2,965 code points per file, Latin, Greek and Cyrillic. Every precomposed Vietnamese letter in both cases, plus the five combining tone marks, is mapped in all four files. Check with `dart run tools/font_info.dart packages/sketch_flutter/assets/fonts/noto_sans/*.ttf`.
- **Not covered:** CJK, emoji and other scripts. Flutter falls back to platform fonts for those characters.

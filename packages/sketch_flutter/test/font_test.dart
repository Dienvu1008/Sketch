import 'dart:io';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sketch_engine/sketch_engine.dart' as se;
import 'package:sketch_flutter/sketch_flutter.dart';

import '../../../tools/font_info.dart' as info;
import 'font_support.dart';

/// The bundled default font (ADR-0017) and text layout with it: Vietnamese coverage from the font files themselves,
/// diacritics, Unicode, wrapping, fallback, and line heights. Runs with the real font files under the Windows test
/// runner. Fallback glyphs come from whatever the test environment provides, so only structural facts are asserted.
void main() {
  setUpAll(loadBundledFonts);

  const files = ['NotoSans-Regular.ttf', 'NotoSans-Bold.ttf', 'NotoSans-Italic.ttf', 'NotoSans-BoldItalic.ttf'];
  const layouter = FlutterTextLayouter();
  se.TextStyleSpec spec({double size = 20, int weight = 400, bool italic = false, double lh = 1.25}) =>
      se.TextStyleSpec(fontSize: size, weight: weight, italic: italic, lineHeight: lh);

  group('font files', () {
    test('every Vietnamese letter (both cases) and the five combining tone marks are mapped in all four faces', () {
      for (final f in files) {
        final cps = info.FontFile(File('assets/fonts/noto_sans/$f').readAsBytesSync()).codePoints();
        final missing = info.vietnameseLetters.runes.where((r) => !cps.contains(r)).map(String.fromCharCode).toList();
        expect(missing, isEmpty, reason: f);
        expect(cps.contains(0x4E00), isFalse, reason: 'CJK is not covered: it needs platform fallback');
      }
    });

    test('the files are the recorded upstream files (FONTS.md)', () {
      final manifest = File('assets/fonts/noto_sans/FONTS.md').readAsStringSync();
      for (final f in files) {
        final bytes = File('assets/fonts/noto_sans/$f').readAsBytesSync();
        expect(manifest, contains(se.sha256Hex(bytes)), reason: '$f checksum must match the manifest');
        expect(info.FontFile(bytes).names()[5], 'Version 2.015');
      }
      expect(File('assets/fonts/noto_sans/OFL.txt').readAsStringSync(), contains('SIL OPEN FONT LICENSE Version 1.1'));
    });
  });

  group('layout with the bundled font', () {
    test('precomposed and decomposed Vietnamese lay out to the same width (marks are positioned, not appended)', () {
      const nfc = 'Tiếng Việt: ặ ẫ ỗ ự ỹ Ệ Ở';
      const nfd = 'Tie\u0302\u0301ng Vie\u0323\u0302t: a\u0306\u0323 a\u0302\u0303 o\u0302\u0303 u\u031B\u0323 y\u0303 E\u0323\u0302 O\u031B\u0309';
      final a = layouter.layout(nfc, spec(), 1000), b = layouter.layout(nfd, spec(), 1000);
      expect(a.lines.single.width, closeTo(b.lines.single.width, 0.5));
    });

    test('bold and italic use their own faces (different widths from regular)', () {
      const s = 'Những người hướng dẫn';
      final r = layouter.layout(s, spec(), 1000).lines.single.width;
      expect(layouter.layout(s, spec(weight: 700), 1000).lines.single.width, greaterThan(r + 5));
      expect(layouter.layout(s, spec(italic: true), 1000).lines.single.width, isNot(closeTo(r, 0.5)));
    });

    test('wrapping keeps every character, never starts a line with a combining mark, and line height is exact', () {
      const text = 'Ở đây, những người hướng dẫn ưu tú giúp đỡ các em học sinh tiến bộ mỗi ngày. '
          'Tie\u0302\u0301ng Vie\u0323\u0302t pha\u0309i đươ\u0323c giư\u0303 nguyên.';
      for (final w in [90.0, 140.0, 220.0, 400.0]) {
        final r = layouter.layout(text, spec(lh: 1.4), w);
        expect(r.lines.length, greaterThan(1), reason: 'width $w wraps');
        for (final l in r.lines) {
          expect(l.text.isEmpty || !RegExp('^[\u0300-\u036F]').hasMatch(l.text), isTrue, reason: 'line "${l.text}" at width $w');
          expect(l.width, lessThanOrEqualTo(w + 0.5));
        }
        expect(r.lines.map((l) => l.text).join(' ').replaceAll(RegExp(r'\s+'), ' '), text.trim(), reason: 'no character lost at $w');
        expect(r.height, closeTo(r.lines.length * 20 * 1.4, 1e-6), reason: 'strut: every line is fontSize x lineHeight');
      }
    });

    test('fallback text (CJK, emoji, Greek, Cyrillic) is kept and measured; line height stays exact', () {
      const text = 'Mixed 漢字 and 😀 with Ελληνικά, Кириллица and Tiếng Việt';
      final r = layouter.layout(text, spec(), 160);
      expect(r.lines.map((l) => l.text).join(' ').replaceAll(RegExp(r'\s+'), ' '), text);
      expect(r.height, closeTo(r.lines.length * 25, 1e-6), reason: 'a taller fallback glyph does not change the line box');
      final cjk = layouter.layout('漢字漢字', spec(), 1000).lines.single.width;
      expect(cjk, greaterThan(0));
    });

    test('hard breaks and empty lines are lines; a trailing newline adds a line (the caret can go there)', () {
      final r = layouter.layout('a\n\nb\n', spec(), 200);
      expect(r.lines.map((l) => l.text).toList(), ['a', '', 'b', '']);
      expect(r.height, closeTo(4 * 25, 1e-6));
    });

    test('line breaks are deterministic: the renderer, the layouter and SVG export give the same lines', () {
      const text = 'Bảng trắng: ghi chú nhanh, ý tưởng và kế hoạch cho tuần tới.';
      final s = spec(size: 18);
      final a = layouter.layout(text, s, 150), b = layouter.layout(text, s, 150);
      expect(a.lines.map((l) => (l.text, l.baseline)).toList(), b.lines.map((l) => (l.text, l.baseline)).toList());
      final tp = buildTextPainter(text, s, 150);
      expect(tp.computeLineMetrics().length, a.lines.length);
      tp.dispose();
      final el = se.TextElement(id: 't', text: text, fontSize: 18, width: 150, height: 200);
      final svg = se
          .exportSvg(
              se.Scene(layers: [
                const se.Layer(id: 'L', elementIds: ['t'])
              ], elements: {
                't': el
              }),
              layouter: layouter)
          .svg;
      final tspans = RegExp(r'<tspan[^>]*>([^<]*)</tspan>').allMatches(svg).map((m) => m.group(1)).toList();
      expect(tspans, a.lines.map((l) => l.text).toList());
    });
  });

  test('the default family resolves to the bundled font in the text style', () {
    final st = sketchTextStyle(spec());
    expect(st.fontFamily, bundledFontFamily);
    expect(sketchStrutStyle(spec()).forceStrutHeight, isTrue);
    expect(sketchTextStyle(const se.TextStyleSpec(fontFamily: 'Arial')).fontFamily, 'Arial');
    expect(TextPainter(text: TextSpan(text: 'x', style: st), textDirection: TextDirection.ltr).text, isNotNull);
  });
}

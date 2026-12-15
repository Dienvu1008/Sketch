import 'package:flutter_test/flutter_test.dart';
import 'package:sketch_engine/sketch_engine.dart' as se;
import 'package:sketch_flutter/sketch_flutter.dart';

/// Structural checks of the text contract. `flutter test` uses its own test font (square glyphs), so these say nothing
/// about how real fonts break lines; that is measured in the example app on the real platform (ADR-0012).
const corpus = [
  'Plan the sprint: tasks, owners, dates',
  'Một bản phác thảo có dấu tiếng Việt: chữ ế, ỗ, ặ và ừ',
  'supercalifragilisticexpialidocious is a long word that must break',
  'Line one\nLine two\n\nLine four after an empty line',
  'https://example.org/a/very/long/path/without/any/spaces/at/all',
  'Trailing spaces   ',
  '',
];

String squash(String s) => s.replaceAll(RegExp(r'\s+'), '');

void main() {
  const layouters = <se.TextLayouter>[se.EstimateTextLayouter(), FlutterTextLayouter()];

  for (final l in layouters) {
    test('${l.id}: no characters are lost or invented; lines fit the width; deterministic', () {
      for (final text in corpus) {
        for (final w in [60.0, 120.0, 300.0]) {
          for (final size in [12.0, 20.0]) {
            final s = se.TextStyleSpec(fontSize: size);
            final r = l.layout(text, s, w);
            expect(squash(r.lines.map((x) => x.text).join()), squash(text), reason: '${l.id} "$text" w=$w');
            for (final line in r.lines) {
              expect(line.width, lessThanOrEqualTo(w + size), reason: 'a single unbreakable glyph may exceed by less than one em');
            }
            final again = l.layout(text, s, w);
            expect(again.lines.map((x) => '${x.text}@${x.baseline}').toList(), r.lines.map((x) => '${x.text}@${x.baseline}').toList());
          }
        }
      }
    });

    test('${l.id}: hard line breaks are honored and baselines increase by the line height', () {
      final r = l.layout('a\nb\nc', const se.TextStyleSpec(fontSize: 20, lineHeight: 1.5), 400);
      expect(r.lines.map((x) => x.text).toList(), ['a', 'b', 'c']);
      expect(r.lines[1].baseline - r.lines[0].baseline, closeTo(30, 0.5));
      expect(r.height, closeTo(90, 1));
    });

    test('${l.id}: alignment moves lines inside the box', () {
      final start = l.layout('hi', const se.TextStyleSpec(fontSize: 20), 300).lines.single;
      final center = l.layout('hi', const se.TextStyleSpec(fontSize: 20, align: se.TextAlignment.center), 300).lines.single;
      final end = l.layout('hi', const se.TextStyleSpec(fontSize: 20, align: se.TextAlignment.end), 300).lines.single;
      expect(start.left, closeTo(0, 0.5));
      expect(center.left, closeTo((300 - center.width) / 2, 0.5));
      expect(end.left, closeTo(300 - end.width, 0.5));
    });
  }

  test('SVG export with the Flutter layouter places exactly the lines Flutter lays out', () {
    const el = se.TextElement(id: 't', text: 'Plan the sprint: tasks, owners, dates and a long tail of words', width: 140, height: 200, fontSize: 16);
    final scene = se.Scene(layers: const [se.Layer(id: 'L', elementIds: ['t'])], elements: const {'t': el});
    final svg = se.exportSvg(scene, layouter: const FlutterTextLayouter()).svg;
    final lines = const FlutterTextLayouter().layout(el.text, const se.TextStyleSpec(fontSize: 16), 140).lines;
    final tspans = RegExp(r'<tspan x="([^"]+)" y="([^"]+)">([^<]*)</tspan>').allMatches(svg).toList();
    expect(tspans.length, lines.length);
    for (var i = 0; i < lines.length; i++) {
      expect(tspans[i].group(3), lines[i].text);
      expect(double.parse(tspans[i].group(2)!), closeTo(lines[i].baseline, 0.001));
    }
    expect(svg, contains('clip-path='), reason: 'text is clipped to its box, as in PNG');
  });

  test('overflow is reported, not silently dropped', () {
    const el = se.TextElement(id: 't', text: 'one two three four five six seven eight nine ten', width: 60, height: 20, fontSize: 16);
    final scene = se.Scene(layers: const [se.Layer(id: 'L', elementIds: ['t'])], elements: const {'t': el});
    expect(se.exportSvg(scene).warnings.any((w) => w.contains('does not fit')), isTrue);
  });
}

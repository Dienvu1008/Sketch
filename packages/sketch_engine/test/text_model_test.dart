import 'package:sketch_engine/sketch_engine.dart';
import 'package:test/test.dart';

/// S4-2 text and sticky-note model: persisted content and style, codecs, legacy files, transforms, validation, SVG.
void main() {
  final when = DateTime.utc(2026, 12, 16);
  SketchDocument doc(List<Element> els) => SketchDocument(
        id: 'd',
        title: 't',
        createdAt: when,
        updatedAt: when,
        scene: Scene(layers: [Layer(id: 'L', elementIds: [for (final e in els) e.id])], elements: {for (final e in els) e.id: e}),
      );

  // Precomposed Vietnamese, the same words decomposed (NFD: base letter + combining marks), a surrogate pair, CJK.
  const vietnamese = 'Tiếng Việt có dấu: Ở đây, những người hướng dẫn ưu tú.\nDòng thứ hai';
  const decomposed = 'Tie\u0302\u0301ng Vie\u0323\u0302t';
  const mixed = 'Emoji 😀, 漢字, Ελληνικά, Кириллица';

  const text = TextElement(
    id: 't1',
    text: vietnamese,
    fontFamily: 'default',
    fontSize: 22,
    fontWeight: 700,
    italic: true,
    color: 0xFF1E5AA8,
    align: TextAlignment.center,
    lineHeight: 1.4,
    padding: 6,
    width: 260,
    height: 90,
    autoHeight: true,
    background: 0x22FFE08A,
    opacity: 0.9,
    frame: Frame(10, 20, 0.3),
  );
  const sticky = StickyNoteElement(
    id: 's1',
    text: '$decomposed $mixed',
    title: 'Ghi chú',
    color: 0xFFB5E3FF,
    textColor: 0xFF102030,
    width: 200,
    height: 160,
    fontFamily: 'default',
    fontSize: 15,
    fontWeight: 500,
    align: TextAlignment.end,
    lineHeight: 1.5,
    padding: 14,
    tags: ['a', 'b'],
    frame: Frame(400, 20),
  );

  group('codecs', () {
    void same(Element a, Element b) {
      expect(encodeDocumentJson(doc([b])), encodeDocumentJson(doc([a])));
    }

    test('JSON and SKCH round trips keep every text and sticky field, including Unicode text exactly', () {
      final d = doc([text, sticky]);
      final viaJson = decodeDocumentJson(encodeDocumentJson(d));
      final viaBinary = decodeDocumentBinary(encodeDocumentBinary(d));
      for (final r in [viaJson, viaBinary]) {
        final t = r.scene.element('t1')! as TextElement;
        final s = r.scene.element('s1')! as StickyNoteElement;
        expect(t.text, vietnamese);
        expect(s.text, '$decomposed $mixed', reason: 'combining sequences and surrogate pairs are not normalized or split');
        expect((t.fontWeight, t.italic, t.lineHeight, t.padding, t.autoHeight, t.align, t.background), (700, true, 1.4, 6, true, TextAlignment.center, 0x22FFE08A));
        expect((s.fontWeight, s.align, s.lineHeight, s.padding, s.fontFamily, s.title), (500, TextAlignment.end, 1.5, 14, 'default', 'Ghi chú'));
        same(text, t);
        same(sticky, s);
      }
    });

    test('files written before S4-2 still load: bold flag becomes weight 700, missing fields take the old defaults', () {
      final json = encodeDocumentJson(doc([text, sticky]));
      final legacy = json
          .replaceFirst('"weight":700', '"bold":true')
          .replaceFirst(RegExp(r',"lineHeight":1\.4'), '')
          .replaceFirst(RegExp(r',"padding":6(\.0)?'), '')
          .replaceFirst(RegExp(r',"autoHeight":true'), '')
          .replaceFirst('"weight":500', '"x-future":1');
      final r = decodeDocumentJson(legacy);
      final t = r.scene.element('t1')! as TextElement;
      expect(t.fontWeight, 700);
      expect(t.lineHeight, 1.25);
      expect(t.padding, 0);
      expect(t.autoHeight, isFalse);
      final s = r.scene.element('s1')! as StickyNoteElement;
      expect(s.fontWeight, 400);
      expect(s.extra['x-future'], 1, reason: 'unknown members survive');
      expect(encodeDocumentJson(r), contains('"x-future":1'));
    });
  });

  group('transforms', () {
    Scene scene() => doc([text, sticky]).scene;

    test('a uniform scale scales font size and padding; a non-uniform one only changes the box', () {
      final u = Transforms.scaleAbout(scene(), ['s1'], 2, 2, 0, 0).apply(scene()).scene.element('s1')! as StickyNoteElement;
      expect((u.width, u.height, u.fontSize, u.padding), (400, 320, 30, 28));
      final n = Transforms.scaleAbout(scene(), ['s1'], 2, 1, 0, 0).apply(scene()).scene.element('s1')! as StickyNoteElement;
      expect((n.width, n.height, n.fontSize, n.padding), (400, 160, 15, 14));
      final local = Transforms.resizeLocal(scene(), 't1', const Rect(0, 0, 520, 180)).apply(scene()).scene.element('t1')! as TextElement;
      expect((local.fontSize, local.padding), (44, 12));
    });

    test('duplicate copies every text field under a new id', () {
      final (op, ids) = Transforms.duplicate(scene(), ['t1', 's1'], () => 'n${DateTime.now().microsecondsSinceEpoch}');
      final s2 = op.apply(scene()).scene;
      final t = s2.element(ids[0])! as TextElement;
      expect(t.id, isNot('t1'));
      expect(encodeDocumentJson(doc([t])).replaceAll(t.id, 't1').replaceAll(RegExp(r'"frame":\[[^\]]*\]'), ''),
          encodeDocumentJson(doc([text])).replaceAll(RegExp(r'"frame":\[[^\]]*\]'), ''));
    });
  });

  test('validation rejects impossible typography', () {
    List<String> codes(Element e) => [for (final d in validateScene(doc([e]).scene)) if (d.isError) d.code];
    expect(codes(text), isEmpty);
    expect(codes(text.copyWith(fontWeight: 1000)), contains('bad-weight'));
    expect(codes(text.copyWith(lineHeight: 0)), contains('bad-size'));
    expect(codes(text.copyWith(padding: 200)), contains('bad-size'));
    expect(codes(sticky.copyWith(padding: -1)), contains('bad-size'));
  });

  group('rendering boundary', () {
    test('sticky text runs are inset by the padding, with a bold title line above the body', () {
      final runs = stickyTextRuns(sticky);
      expect(runs.length, 2);
      expect((runs[0].dx, runs[0].dy, runs[0].width, runs[0].weight, runs[0].text), (14, 14, 172, 700, 'Ghi chú'));
      expect(runs[1].dy, closeTo(14 + 15 * 1.5 + 15 * 0.3, 1e-9));
      expect(runs[1].dy + runs[1].height, closeTo(160 - 14, 1e-9), reason: 'the body ends at the bottom padding');
      expect(stickyTextRuns(sticky.copyWith(title: () => null)).single.dy, 14);
    });

    test('SVG names the bundled default family with a generic fallback and writes numeric weights', () {
      final svg = exportSvg(doc([text, sticky]).scene);
      expect(svg.svg, contains('font-family="Noto Sans, sans-serif"'));
      expect(svg.svg, contains('font-weight="700"'));
      expect(svg.svg, contains('font-weight="500"'));
      expect(svg.svg, contains('Ghi chú'));
      expect(svg.warnings.join('\n'), contains('Noto Sans'), reason: 'fonts are named, not embedded, and the export says so');
      // Escaping and the explicit per-line tspans keep the Vietnamese text intact.
      expect(svg.svg, contains('Tiếng Việt'));
    });
  });
}

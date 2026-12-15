import 'dart:math' as math;

import 'package:sketch_engine/sketch_engine.dart';
import 'package:test/test.dart';

import 'helpers.dart';

Scene scene(List<Layer> layers, List<Element> els) => Scene(layers: layers, elements: {for (final e in els) e.id: e});

ShapeElement box(String id, {double x = 0, double y = 0, double rot = 0}) =>
    ShapeElement(id: id, kind: ShapeKind.rectangle, width: 20, height: 10, fill: 0xFF336699, stroke: null, frame: Frame(x, y, rot));

List<String> codes(Scene s) => validateScene(s).where((d) => d.isError).map((d) => d.code).toList();

void main() {
  group('validation', () {
    test('a good scene has no errors', () {
      expect(codes(scene(const [Layer(id: 'L', elementIds: ['a'])], [box('a')])), isEmpty);
    });

    test('structure errors', () {
      expect(codes(Scene(layers: const [], elements: const {})), contains('no-layer'));
      expect(codes(scene(const [Layer(id: 'L', elementIds: ['ghost'])], [])), contains('dangling-reference'));
      expect(codes(scene(const [Layer(id: 'L')], [box('a')])), contains('unreachable'), reason: 'an element no layer references could never be selected');
      expect(codes(scene(const [Layer(id: 'L', elementIds: ['a', 'a'])], [box('a')])), contains('multiple-parents'));
      expect(codes(scene(const [Layer(id: 'L', elementIds: ['a']), Layer(id: 'M', elementIds: ['a'])], [box('a')])), contains('multiple-parents'));
      expect(codes(scene(const [Layer(id: 'L', elementIds: ['L'])], [box('L')])), contains('duplicate-id'), reason: 'layer and element share an id');
      expect(codes(scene(const [Layer(id: 'L', elementIds: ['bad id!'])], [box('bad id!')])), contains('bad-id'));
    });

    test('group cycles are caught', () {
      final s = scene(const [Layer(id: 'L')], [const GroupElement(id: 'g1', childIds: ['g2']), const GroupElement(id: 'g2', childIds: ['g1'])]);
      final c = codes(s);
      expect(c, anyOf(contains('group-cycle'), contains('unreachable')));
    });

    test('value errors: coordinates, sizes, opacity, pressure range, crop', () {
      expect(codes(scene(const [Layer(id: 'L', elementIds: ['a'])], [box('a', x: 5e9)])), contains('bad-coordinate'));
      expect(codes(scene(const [Layer(id: 'L', elementIds: ['a'])], [const ShapeElement(id: 'a', kind: ShapeKind.rectangle, width: 0, height: 5, fill: 1)])), contains('bad-size'));
      expect(codes(scene(const [Layer(id: 'L', opacity: 1.5, elementIds: ['a'])], [box('a')])), contains('bad-opacity'));
      final bad = InkStrokeElement(
        id: 'a',
        ink: InkData.fromSamples([const StrokeSample(0, 0, 0, pressure: 1.5), const StrokeSample(1, 1, 1, pressure: 0.2)]),
      );
      expect(codes(scene(const [Layer(id: 'L', elementIds: ['a'])], [bad])), contains('bad-pressure'));
      expect(codes(scene(const [Layer(id: 'L', elementIds: ['a'])], [InkStrokeElement(id: 'a', ink: InkData.fromSamples(const []))])), contains('empty-stroke'));
      final img = ImageElement(id: 'a', asset: const AssetRef('x', 'image/png', 10, 10), width: 5, height: 5, crop: const Rect(0, 0, 2, 1));
      expect(codes(scene(const [Layer(id: 'L', elementIds: ['a'])], [img])), contains('bad-crop'));
      expect(codes(scene(const [Layer(id: 'L', elementIds: ['a'])], [const StickyNoteElement(id: 'a', text: 'x', width: -1)])), contains('bad-size'));
    });

    test('out-of-order timestamps are a warning, not an error', () {
      final s = scene(const [Layer(id: 'L', elementIds: ['a'])], [stroke('a', [const StrokeSample(0, 0, 10), const StrokeSample(1, 1, 5)])]);
      final d = validateScene(s);
      expect(d.where((x) => x.isError), isEmpty);
      expect(d.map((x) => x.code), contains('timestamp-order'));
    });

    test('limits are configurable', () {
      final s = scene(const [Layer(id: 'L', elementIds: ['a'])], [stroke('a', line(50))]);
      expect(validateScene(s, limits: const SceneLimits(maxSamplesPerStroke: 10)).map((d) => d.code), contains('too-many-samples'));
    });
  });

  group('walker', () {
    test('paints layers back to front, elements back to front, applies layer visibility and opacity', () {
      final s = scene([
        const Layer(id: 'back', elementIds: ['a', 'b']),
        const Layer(id: 'hidden', visible: false, elementIds: ['h']),
        const Layer(id: 'front', opacity: 0.5, elementIds: ['c']),
      ], [box('a'), box('b'), box('h'), box('c')]);
      final sink = RecordingSink();
      final stats = walkScene(s, sink);
      expect(sink.events.where((e) => e.startsWith('begin')).toList(), ['begin a', 'begin b', 'begin c']);
      expect(sink.events.where((e) => e.startsWith('path')).last, contains('a=0.500'));
      expect(stats.drawn, 3);
      final withHidden = RecordingSink();
      walkScene(s, withHidden, options: const RenderOptions(includeHiddenLayers: true));
      expect(withHidden.events.where((e) => e.startsWith('begin')).length, 4);
    });

    test('culls elements outside the view rect', () {
      final s = scene(const [Layer(id: 'L', elementIds: ['near', 'far'])], [box('near'), box('far', x: 5000)]);
      final sink = RecordingSink();
      final stats = walkScene(s, sink, options: const RenderOptions(viewRect: Rect(-10, -10, 100, 100)));
      expect(stats.drawn, 1);
      expect(stats.culled, 1);
      expect(sink.events, contains('begin near'));
      expect(sink.events, isNot(contains('begin far')));
    });

    test('a lazy path is never built for a culled element', () {
      final s = scene(const [Layer(id: 'L', elementIds: ['far'])], [stroke('far', line(5000), frame: const Frame(1e6, 0))]);
      var built = 0;
      final sink = _CountingSink(() => built++);
      walkScene(s, sink, options: const RenderOptions(viewRect: Rect(0, 0, 100, 100)));
      expect(built, 0);
    });

    test('minElementExtent skips elements that would be tiny on screen and counts them', () {
      final s = scene(const [Layer(id: 'L', elementIds: ['small', 'big'])], [
        const ShapeElement(id: 'small', kind: ShapeKind.rectangle, width: 2, height: 2, fill: 1, stroke: null),
        const ShapeElement(id: 'big', kind: ShapeKind.rectangle, width: 50, height: 50, fill: 1, stroke: null),
      ]);
      final sink = RecordingSink();
      final stats = walkScene(s, sink, options: const RenderOptions(minElementExtent: 5));
      expect(stats.tiny, 1);
      expect(stats.drawn, 1);
      expect(sink.events, contains('begin big'));
    });

    test('children inherit the group transform; rotation composes', () {
      final e = SketchEditor(scene(const [Layer(id: 'L', elementIds: ['a'])], [box('a', x: 10)]));
      e.apply(Edits.add('L', box('b', x: 30)));
      e.apply(Edits.group(e.scene, 'g', ['a', 'b']));
      e.apply(ReplaceElement(e.scene.element('g')!.withFrame(const Frame(100, 0, math.pi / 2))));
      final sink = RecordingSink();
      walkScene(e.scene, sink);
      expect(sink.affines.length, 2);
      final (x, y) = sink.affines[0].apply(0, 0);
      expect(x, closeTo(100, 1e-9));
      expect(y, closeTo(10, 1e-9));
    });

    test('all element kinds draw something', () {
      final rng = math.Random(2);
      final els = [for (var i = 0; i < 30; i++) randomElement(rng, 'e$i')];
      final s = scene([Layer(id: 'L', elementIds: [for (final e in els) e.id])], els);
      final sink = RecordingSink();
      walkScene(s, sink);
      expect(sink.events.where((e) => e.startsWith('begin')).length, 30);
      expect(sink.events.any((e) => e.startsWith('text')), isTrue);
      expect(sink.events.any((e) => e.startsWith('image')), isTrue);
    });

    test('shape geometry: bounds of each kind and arrows get a head', () {
      for (final kind in [ShapeKind.rectangle, ShapeKind.roundedRectangle, ShapeKind.ellipse, ShapeKind.triangle]) {
        final p = shapePath(ShapeElement(id: 'x', kind: kind, width: 40, height: 20, fill: 1));
        final (l, t, r, b) = p.controlBounds!;
        expect([l, t, r, b], [closeTo(0, 1e-9), closeTo(0, 1e-9), closeTo(40, 1e-9), closeTo(20, 1e-9)], reason: kind.name);
      }
      final line = shapePath(const ShapeElement(id: 'l', kind: ShapeKind.line, points: [0, 0, 10, 0]));
      final arrow = shapePath(const ShapeElement(id: 'a', kind: ShapeKind.arrow, points: [0, 0, 10, 0]));
      expect(arrow.verbCount, greaterThan(line.verbCount));
    });
  });

  group('SVG export', () {
    Scene mixed() {
      final els = <Element>[
        const ShapeElement(id: 'r', kind: ShapeKind.rectangle, width: 100, height: 50, fill: 0x80FF0000, frame: Frame(10, 10)),
        stroke('s', line(30, dx: 2, dy: 1, pressure: 0.5), frame: const Frame(20, 20, 0.3)),
        const TextElement(id: 't', text: 'a < b & "c"\nsecond', fontFamily: 'Inter', frame: Frame(0, 80)),
        const ImageElement(id: 'i', asset: AssetRef('asset-1', 'image/png', 4, 4), width: 20, height: 20, crop: Rect(0, 0, 0.5, 0.5), frame: Frame(200, 0)),
        const StickyNoteElement(id: 'n', text: 'note', title: 'Title', frame: Frame(0, 200)),
      ];
      return scene([Layer(id: 'L', elementIds: [for (final e in els) e.id])], els);
    }

    test('deterministic, escaped, with warnings for what cannot be embedded', () {
      final a = exportSvg(mixed(), background: 0xFFFFFFFF);
      final b = exportSvg(mixed(), background: 0xFFFFFFFF);
      expect(a.svg, b.svg);
      expect(a.svg, contains('a &lt; b &amp; &quot;c&quot;'));
      expect(a.svg, contains('<tspan'));
      expect(a.warnings.any((w) => w.contains('asset-1')), isTrue, reason: 'unresolved image is reported');
      expect(a.warnings.any((w) => w.contains('Inter')), isTrue, reason: 'font not embedded is reported');
      expect(RegExp('<g ').allMatches(a.svg).length, 5);
    });

    test('a resolver embeds images; crop is reported', () {
      final r = exportSvg(mixed(), assets: (a) => 'data:image/png;base64,AAAA');
      expect(r.svg, contains('<image '));
      expect(r.warnings.any((w) => w.contains('crop')), isTrue);
      expect(r.warnings.any((w) => w.contains('was not embedded')), isFalse);
    });

    test('region export clips by document rectangle and sizes the viewBox exactly', () {
      final r = exportSvg(mixed(), region: const Rect(0, 0, 150, 120));
      expect(r.svg, contains('viewBox="0 0 150 120"'));
      expect(r.svg, isNot(contains('id="n"')), reason: 'the sticky note is outside the region');
    });

    test('rotation is kept at full precision in the matrix', () {
      final r = exportSvg(mixed());
      final m = RegExp(r'id="s" transform="matrix\(([^)]*)\)"').firstMatch(r.svg)!.group(1)!.split(' ').map(double.parse).toList();
      expect(m[0], closeTo(math.cos(0.3), 1e-8));
      expect(m[1], closeTo(math.sin(0.3), 1e-8));
    });

    test('a stroke survives a document round trip into the same SVG', () {
      final s = mixed();
      final back = decodeDocumentBinary(encodeDocumentBinary(docOf(s))).scene;
      expect(exportSvg(back).svg, exportSvg(s).svg);
    });
  });
}

class _CountingSink implements RenderSink {
  _CountingSink(this.onBuild);
  final void Function() onBuild;
  @override
  void beginElement(String id, Affine toDocument) {}
  @override
  void endElement() {}
  @override
  void drawPath(OutlinePath Function() build, {Object? cacheKey, double lod = 0, int? fill, int? stroke, double strokeWidth = 0, double alpha = 1}) => onBuild();
  @override
  void drawText(TextRun run) {}
  @override
  void drawImage(ImageRun run) {}
}

import 'dart:math' as math;

import 'package:sketch_engine/sketch_engine.dart';
import 'package:test/test.dart';

/// S4-4b: connector model, anchors, z placement, following, delete-and-detach, duplicate, serialization with the
/// unknown-value policy, validation, hit testing and rendering.
ShapeElement box(String id, double x, double y, {double w = 100, double h = 50, double rot = 0, ShapeKind kind = ShapeKind.rectangle, List<double> points = const []}) =>
    ShapeElement(id: id, kind: kind, width: w, height: h, points: points, fill: 0xFFDDDDDD, stroke: 0xFF000000, frame: Frame(x, y, rot));

Scene sceneOf(List<Element> els, {List<Element> layer2 = const []}) => Scene(layers: [
      Layer(id: 'L', elementIds: [for (final e in els) e.id]),
      if (layer2.isNotEmpty) Layer(id: 'L2', elementIds: [for (final e in layer2) e.id]),
    ], elements: {
      for (final e in [...els, ...layer2]) e.id: e
    });

void near((double, double) a, (double, double) b, [double tol = 1e-9]) {
  expect(a.$1, closeTo(b.$1, tol), reason: '$a vs $b');
  expect(a.$2, closeTo(b.$2, tol), reason: '$a vs $b');
}

ConnectorElement conn(Scene s, String id, String a, String b, {(double, double) ua = (1, 0.5), (double, double) ub = (0, 0.5)}) =>
    ConnectorElement(id: id, start: Connectors.attach(s, a, ua.$1, ua.$2), end: Connectors.attach(s, b, ub.$1, ub.$2));

/// Applies a connector creation and returns the editor.
SketchEditor withConnector(Scene s, ConnectorElement c) => SketchEditor(s)..apply(Connectors.create(s, c, layerId: 'L'));

ConnectorElement connector(SketchEditor ed, [String id = 'c']) => ed.scene.element(id)! as ConnectorElement;

(double, double) endAt(ConnectorElement c, {bool start = true}) => c.endPoint(start ? c.start : c.end);

SketchDocument docOf(Scene s) {
  final t = DateTime.utc(2025, 1, 1);
  return SketchDocument(id: 'd', scene: s, createdAt: t, updatedAt: t);
}

void main() {
  group('anchors', () {
    test('side midpoints of a rectangle, far from the origin', () {
      const o = 1e6 + 0.37;
      final s = sceneOf([box('a', o, o)]);
      final want = [(o + 50, o), (o + 100, o + 25), (o + 50, o + 50), (o, o + 25)];
      final sides = [AnchorSide.top, AnchorSide.right, AnchorSide.bottom, AnchorSide.left];
      for (var i = 0; i < 4; i++) {
        final (u, v) = Connectors.sideMidpoints[i];
        final r = Connectors.resolveAnchor(s, 'a', u, v)!;
        near((r.x, r.y), want[i]);
        expect(r.side, sides[i]);
      }
    });

    test('anywhere on the boundary: anchorToward gives a perimeter point the ray passes through', () {
      final s = sceneOf([box('a', 0, 0)]);
      final (u, v) = Connectors.anchorToward(s, 'a', 80, -30); // above the top edge, right of centre
      expect(v, 0, reason: 'on the top edge exactly');
      final r = Connectors.resolveAnchor(s, 'a', u, v)!;
      expect(r.y, 0);
      expect(r.side, AnchorSide.top);
      // The ray from the centre (50, 25) through (80, -30) crosses y = 0 at x = 50 + 30 * 25 / 55.
      expect(r.x, closeTo(50 + 30 * 25 / 55, 1e-9));
    });

    test('rotation and resizing: the anchor stays at the same place of the object', () {
      final s = sceneOf([box('a', 200, 100, rot: math.pi / 2)]);
      final r = Connectors.resolveAnchor(s, 'a', 1, 0.5)!; // right midpoint, turned to point down
      near((r.x, r.y), (200 - 25, 100 + 100), 1e-9);
      expect(r.side, AnchorSide.bottom);
      final bigger = (SketchEditor(s)..apply(Transforms.resizeLocal(s, 'a', const Rect(0, 0, 300, 50)))).scene;
      final r2 = Connectors.resolveAnchor(bigger, 'a', 1, 0.5)!;
      near((r2.x, r2.y), (200 - 25, 100 + 300), 1e-9);
    });

    test('ellipse, triangle and polygon anchors lie on the outline', () {
      final s = sceneOf([
        box('e', 0, 0, w: 200, h: 100, kind: ShapeKind.ellipse),
        box('t', 0, 0, w: 100, h: 100, kind: ShapeKind.triangle),
        box('p', 0, 0, kind: ShapeKind.polygon, points: const [50, 0, 100, 50, 50, 100, 0, 50]),
      ]);
      final e = Connectors.resolveAnchor(s, 'e', 1, 0)!; // the box corner direction
      expect(math.pow((e.x - 100) / 100, 2) + math.pow((e.y - 50) / 50, 2), closeTo(1, 1e-12));
      final t = Connectors.resolveAnchor(s, 't', 1, 0.5)!; // right: on the edge (100,100)-(50,0)
      expect(t.y, closeTo(50, 1e-9));
      expect(t.x, closeTo(75, 1e-9));
      final p = Connectors.resolveAnchor(s, 'p', 1, 0)!; // diamond, towards the top-right corner
      expect(p.x + -p.y, closeTo(50 + 0, 1e-9), reason: 'on the edge x - y = 50');
    });

    test('eligible targets: outlined shapes, text, sticky notes, images; not strokes, frames, lines, connectors', () {
      final s = sceneOf([
        box('r', 0, 0),
        box('l', 0, 0, kind: ShapeKind.line, points: const [0, 0, 10, 10]),
        const TextElement(id: 't', text: 'x', width: 50, height: 20),
        const StickyNoteElement(id: 'n', text: 'x'),
        const ImageElement(id: 'i', asset: AssetRef('sha256:00', 'image/png', 1, 1), width: 10, height: 10),
        const FrameElement(id: 'f', title: 'F', width: 100, height: 100),
      ]);
      expect([for (final id in ['r', 't', 'n', 'i']) Connectors.isEligibleTarget(s.element(id))], everyElement(isTrue));
      expect([for (final id in ['l', 'f']) Connectors.isEligibleTarget(s.element(id))], everyElement(isFalse));
      expect(() => Connectors.attach(s, 'f', 0.5, 0), throwsA(isA<OperationRejected>()));
      expect(() => Connectors.attach(s, 'r', 1.5, 0), throwsA(isA<OperationRejected>()));
    });
  });

  group('z placement', () {
    test('a new connector goes just above the higher of its attached objects; nothing else moves', () {
      final s = sceneOf([box('a', 0, 0), box('x', 0, 200), box('b', 300, 0), box('y', 0, 400)]);
      final ed = withConnector(s, conn(s, 'c', 'a', 'b'));
      expect(ed.scene.layers.single.elementIds, ['a', 'x', 'b', 'c', 'y']);
      final ed2 = withConnector(s, conn(s, 'c', 'b', 'a'));
      expect(ed2.scene.layers.single.elementIds, ['a', 'x', 'b', 'c', 'y'], reason: 'the order of the ends does not matter');
    });

    test('across layers: the higher layer; with free ends: the top of the given layer; inside a group: above the group', () {
      final s = sceneOf([box('a', 0, 0), box('z', 0, 500)], layer2: [box('b', 300, 0), box('w', 0, 600)]);
      expect(withConnector(s, conn(s, 'c', 'a', 'b')).scene.layers[1].elementIds, ['b', 'c', 'w']);
      final free = ConnectorElement(id: 'c', start: const FreeEnd(0, 0), end: const FreeEnd(10, 10));
      expect((SketchEditor(s)..apply(Connectors.create(s, free, layerId: 'L'))).scene.layers[0].elementIds, ['a', 'z', 'c']);
      final g = (SketchEditor(s)..apply(Edits.group(s, 'g', ['a', 'z']))).scene;
      final gc = withConnector(g, ConnectorElement(id: 'c', start: Connectors.attach(g, 'a', 1, 0.5), end: const FreeEnd(500, 500)));
      expect(gc.scene.layers[0].elementIds, ['g', 'c']);
    });

    test('rejected: ineligible target, existing id', () {
      final s = sceneOf([box('a', 0, 0), const FrameElement(id: 'f', title: 'F', width: 100, height: 100)]);
      final bad = ConnectorElement(id: 'c', start: const AttachedEnd('f', 0.5, 0, 0, 0), end: const FreeEnd(0, 0));
      expect(() => Connectors.create(s, bad, layerId: 'L'), throwsA(isA<OperationRejected>()));
      final dup = ConnectorElement(id: 'a', start: const FreeEnd(0, 0), end: const FreeEnd(1, 1));
      expect(() => Connectors.create(s, dup, layerId: 'L'), throwsA(isA<OperationRejected>()));
    });
  });

  group('following and transactions', () {
    late Scene s;
    setUp(() => s = sceneOf([box('a', 0, 0), box('b', 300, 0), box('k', 0, 300)]));

    test('moving an attached object moves the end in the same undo step; undo restores the identical connector', () {
      final ed = withConnector(s, conn(s, 'c', 'a', 'b'));
      final before = connector(ed);
      near(endAt(before), (100, 25));
      final depth = ed.undoDepth;
      ed.apply(Edits.translate(ed.scene, ['a'], 10, 40));
      expect(ed.undoDepth, depth + 1);
      near(endAt(connector(ed)), (110, 65));
      near(endAt(connector(ed), start: false), (300, 25));
      ed.undo();
      expect(connector(ed), same(before));
      ed.redo();
      near(endAt(connector(ed)), (110, 65));
    });

    test('resizing and rotating an attached object', () {
      final ed = withConnector(s, conn(s, 'c', 'a', 'b'));
      ed.apply(Transforms.resizeLocal(ed.scene, 'a', const Rect(0, 0, 200, 50)));
      near(endAt(connector(ed)), (200, 25));
      ed.apply(Transforms.rotate(ed.scene, ['a'], math.pi, 100, 25));
      near(endAt(connector(ed)), (0, 25), 1e-9);
      expect((connector(ed).start as AttachedEnd).side, AnchorSide.left);
    });

    test('an object moved through its group still carries the end', () {
      final ed = SketchEditor(s)..apply(Edits.group(s, 'g', ['a', 'k']));
      ed.apply(Connectors.create(ed.scene, conn(ed.scene, 'c', 'a', 'b'), layerId: 'L'));
      ed.apply(Edits.translate(ed.scene, ['g'], 0, 100));
      near(endAt(connector(ed)), (100, 125));
    });

    test('moving the connector alone moves free ends and waypoints; attached ends stay', () {
      final ed = withConnector(s, ConnectorElement(id: 'c', start: Connectors.attach(s, 'a', 1, 0.5), end: const FreeEnd(400, 200), waypoints: const [250, 100]));
      ed.apply(Edits.translate(ed.scene, ['c'], 20, 30));
      final c = connector(ed);
      near(endAt(c), (100, 25));
      near(endAt(c, start: false), (420, 230));
      expect(c.routeDocument[1], (270.0, 130.0));
    });

    test('deleting an attached object frees the end at its last position, in the same batch; undo re-attaches', () {
      final ed = withConnector(s, conn(s, 'c', 'a', 'b'));
      ed.apply(Edits.translate(ed.scene, ['b'], 0, 50));
      final attached = connector(ed);
      final depth = ed.undoDepth;
      ed.apply(Edits.remove(ed.scene, ['b']));
      expect(ed.undoDepth, depth + 1);
      final c = connector(ed);
      expect(c.end, const FreeEnd(300, 75));
      expect(c.start, isA<AttachedEnd>());
      ed.undo();
      expect(connector(ed), same(attached));
      expect(ed.scene.element('b'), isNotNull);
      ed.redo();
      expect(connector(ed).end, const FreeEnd(300, 75));
      // Deleting the connector and its object together removes both; nothing else is touched.
      ed.undo();
      ed.apply(Edits.remove(ed.scene, ['b', 'c']));
      expect(ed.scene.element('c'), isNull);
    });

    test('duplicate: copies attach to the copies; an end whose object was not copied becomes free', () {
      final ed = withConnector(s, conn(s, 'c', 'a', 'b'));
      var n = 0;
      final (op, map) = Transforms.duplicateMapped(ed.scene, ['a', 'b', 'c'], () => 'copy${n++}');
      ed.apply(op);
      final copy = connector(ed, map['c']!);
      expect((copy.start as AttachedEnd).elementId, map['a']);
      expect((copy.end as AttachedEnd).elementId, map['b']);
      near(endAt(copy), (116, 41));
      final (op2, map2) = Transforms.duplicateMapped(ed.scene, ['a', 'c'], () => 'dup${n++}');
      ed.apply(op2);
      final half = connector(ed, map2['c']!);
      expect((half.start as AttachedEnd).elementId, map2['a']);
      expect(half.end, isA<FreeEnd>());
      near(endAt(half, start: false), (316, 41));
      expect((connector(ed).start as AttachedEnd).elementId, 'a', reason: 'the original is unchanged');
    });

    test('connectors stay top-level: grouping leaves them out, adding one to a group is rejected', () {
      final ed = withConnector(s, conn(s, 'c', 'a', 'b'));
      ed.apply(Edits.group(ed.scene, 'g', ['a', 'b', 'c']));
      expect((ed.scene.element('g')! as GroupElement).childIds, ['a', 'b']);
      expect(ed.scene.placementOf('c')!.isLayer, isTrue);
      expect(() => ed.apply(MoveElement('c', 'g')), throwsA(isA<OperationRejected>()));
      ed.apply(Edits.translate(ed.scene, ['g'], 5, 5));
      near(endAt(connector(ed)), (105, 30));
    });

    test('an operation that touches nothing a connector depends on leaves the connector object alone', () {
      final ed = withConnector(s, conn(s, 'c', 'a', 'b'));
      final c = connector(ed);
      ed.apply(Edits.translate(ed.scene, ['k'], 10, 10));
      expect(connector(ed), same(c));
    });
  });

  group('serialization and the unknown-value policy', () {
    late Scene s;
    setUp(() {
      final base = sceneOf([box('a', 0, 0), box('b', 300, 0)]);
      final c = conn(base, 'c', 'a', 'b').copyWith(
          endArrow: ArrowHead.triangle, dash: LineDash.dashed, routing: ConnectorRouting.orthogonal, waypoints: const [200, 100], label: () => const ConnectorLabel(text: 'Bước tiếp', t: 0.25));
      s = (SketchEditor(base)..apply(Connectors.create(base, c, layerId: 'L'))).scene;
    });

    test('JSON and SKCH round trips keep every input; at is written; the bytes are deterministic', () {
      final json = documentToJson(docOf(s));
      final cj = (json['elements']! as List).cast<Map<String, Object?>>().firstWhere((e) => e['id'] == 'c');
      expect(cj['start'], {'element': 'a', 'anchor': [1.0, 0.5], 'at': [100.0, 25.0]});
      expect(cj['routing'], 'orthogonal');
      expect(cj.containsKey('route'), isFalse, reason: 'the route is derived, never stored');
      for (final back in [documentFromJson(json).scene, decodeDocumentBinary(encodeDocumentBinary(docOf(s))).scene]) {
        final c = back.element('c')! as ConnectorElement;
        final o = s.element('c')! as ConnectorElement;
        expect((c.start, c.end, c.routing, c.endArrow, c.dash, c.label!.text, c.label!.t), (o.start, o.end, o.routing, o.endArrow, o.dash, 'Bước tiếp', 0.25));
        expect(c.waypoints, o.waypoints);
        expect(c.routeDocument, o.routeDocument);
      }
      expect(encodeDocumentJson(docOf(s)), encodeDocumentJson(documentFromJson(documentToJson(docOf(s)))));
    });

    test('a stale at is re-resolved from the object at load; a missing object keeps the connector at its fallback', () {
      final json = documentToJson(docOf(s));
      final els = (json['elements']! as List).cast<Map<String, Object?>>();
      final cj = els.firstWhere((e) => e['id'] == 'c');
      (cj['start']! as Map<String, Object?>)['at'] = [999.0, 999.0];
      final reread = documentFromJson(json).scene.element('c')! as ConnectorElement;
      near(endAt(reread), (100, 25));

      // Object b missing: the document opens, the connector and its fallback are kept, a warning says so.
      final missing = documentToJson(docOf(s));
      final list = (missing['elements']! as List).cast<Map<String, Object?>>()..removeWhere((e) => e['id'] == 'b');
      missing['elements'] = list;
      ((missing['layers']! as List).single as Map<String, Object?>)['elements'] = ['a', 'c'];
      final doc = documentFromJson(missing);
      final c = doc.scene.element('c')! as ConnectorElement;
      expect(c.end, isA<AttachedEnd>(), reason: 'not detached or deleted silently');
      near(endAt(c, start: false), (300, 25));
      expect(Connectors.diagnostics(doc.scene).map((d) => d.code), ['dangling-attachment']);
      expect(validateScene(doc.scene).where((d) => d.isError), isEmpty);
      // Saving it again keeps the reference.
      final again = documentToJson(doc);
      final cj2 = (again['elements']! as List).cast<Map<String, Object?>>().firstWhere((e) => e['id'] == 'c');
      expect((cj2['end']! as Map)['element'], 'b');
    });

    test('unknown presentation values: default shown, warning, original kept on save until changed', () {
      final json = documentToJson(docOf(s));
      final cj = (json['elements']! as List).cast<Map<String, Object?>>().firstWhere((e) => e['id'] == 'c');
      cj['startArrow'] = 'diamond';
      cj['dash'] = {'pattern': [1, 2, 3]};
      final doc = documentFromJson(json);
      final c = doc.scene.element('c')! as ConnectorElement;
      expect(c.startArrow, ArrowHead.none);
      expect(c.dash, LineDash.solid);
      expect(Connectors.diagnostics(doc.scene).map((d) => d.code), ['unknown-value', 'unknown-value']);
      final out = (documentToJson(doc)['elements']! as List).cast<Map<String, Object?>>().firstWhere((e) => e['id'] == 'c');
      expect(out['startArrow'], 'diamond');
      expect(out['dash'], {'pattern': [1, 2, 3]});
      final changed = c.copyWith(startArrow: ArrowHead.arrow);
      expect(changed.preserved.keys, ['dash']);
    });

    test('unknown structure is refused, never substituted: routing, end form, end members; newer versions too', () {
      Map<String, Object?> cjOf(Map<String, Object?> json) => (json['elements']! as List).cast<Map<String, Object?>>().firstWhere((e) => e['id'] == 'c');
      void refused(void Function(Map<String, Object?> c) change, String code) {
        final json = documentToJson(docOf(s));
        change(cjOf(json));
        expect(() => documentFromJson(json), throwsA(isA<SketchFormatException>().having((e) => e.problems.map((p) => p.code), 'codes', contains(code))));
      }

      refused((c) => c['routing'] = 'curved', 'unsupported-routing');
      refused((c) => c['start'] = {'port': 'p1'}, 'unsupported-endpoint');
      refused((c) => (c['start']! as Map<String, Object?>)['portId'] = 'p1', 'unsupported-endpoint');
      refused((c) => (c['start']! as Map<String, Object?>)['anchor'] = [2.0, 0.0], 'bad-anchor');
      final newer = documentToJson(docOf(s))..['formatVersion'] = SketchDocument.currentFormatVersion + 1;
      expect(() => documentFromJson(newer), throwsA(isA<UnsupportedFormatVersion>()));
    });

    test('validation: nested connector is an error; ineligible attachment is a warning', () {
      final c = ConnectorElement(id: 'c', start: const AttachedEnd('f', 0.5, 0, 1, 2), end: const FreeEnd(0, 0));
      final scene = Scene(layers: [
        const Layer(id: 'L', elementIds: ['f', 'c', 'g'])
      ], elements: {
        'f': const FrameElement(id: 'f', title: 'F', width: 10, height: 10),
        'c': c,
        'g': GroupElement(id: 'g', childIds: const ['c2']),
        'c2': ConnectorElement(id: 'c2', start: const FreeEnd(0, 0), end: const FreeEnd(1, 1)),
      });
      final d = validateScene(scene);
      expect(d.where((x) => x.isError).map((x) => x.code), ['nested-connector']);
      expect(d.where((x) => !x.isError).map((x) => x.code), contains('ineligible-attachment'));
    });
  });

  group('hit testing and rendering', () {
    test('a connector is hit along its route only, and above the object it covers', () {
      final base = sceneOf([box('a', 0, 0), box('b', 300, 0), box('under', 150, 0, w: 60, h: 50)]);
      final s = (SketchEditor(base)..apply(Connectors.create(base, conn(base, 'c', 'a', 'b'), layerId: 'L'))).scene;
      // 'under' is above 'b' in z-order but the connector is created just above 'b' (the higher of a and b)...
      expect(s.layers.single.elementIds, ['a', 'b', 'c', 'under']);
      final h = SceneHitTester(s);
      expect(h.hitPoint(250, 25), 'c');
      expect(h.hitPoint(250, 30), isNull);
      expect(h.hitPoint(250, 29, radius: 4), 'c');
      expect(h.hitPoint(180, 25), 'under', reason: '...so an object above it in z-order wins');
    });

    test('render: stroke path, filled heads, dashes; the walker follows a dragged object without changing the scene', () {
      final base = sceneOf([box('a', 0, 0), box('b', 300, 0)]);
      final c = conn(base, 'c', 'a', 'b').copyWith(endArrow: ArrowHead.triangle, startArrow: ArrowHead.arrow);
      final s = (SketchEditor(base)..apply(Connectors.create(base, c, layerId: 'L'))).scene;
      final rec = RecordingSink();
      walkScene(s, rec);
      final ce = rec.events.indexOf('begin c');
      expect(rec.events[ce + 1], startsWith('path fill=null stroke=ff1b1b1b'));
      expect(rec.events[ce + 2], startsWith('path fill=ff1b1b1b stroke=null'));
      final dashed = connectorStrokePath(c.copyWith(dash: LineDash.dashed, startArrow: ArrowHead.none, endArrow: ArrowHead.none));
      expect(dashed.cmds.where((x) => x == 0).length, greaterThan(5), reason: 'many subpaths');

      final live = RecordingSink();
      walkScene(s, live, options: RenderOptions(transformOf: (id) => id == 'b' ? Affine.translation(0, 100) : null));
      final i = live.events.indexOf('begin c');
      final path = live.paths[live.events.sublist(0, i).where((e) => e.startsWith('path')).length];
      // The line ends at the dragged object's new position (pulled back by the filled head's base).
      final ys = [for (var k = 1; k < path.coords.length; k += 2) path.coords[k]];
      expect(ys.any((v) => v > 100), isTrue, reason: 'only the moved end is that low');
      expect((s.element('c')! as ConnectorElement).end, isA<AttachedEnd>().having((e) => e.atY, 'atY', 25));
      final svg = exportSvg(s).svg;
      expect(svg, contains('<path'));
    });

    test('the target index gives the same answer as the linear search: rotation, overlap, hidden layers, huge objects, tolerance', () {
      final rng = math.Random(11);
      Element el(int i) {
        final x = rng.nextDouble() * 3000 - 500, y = rng.nextDouble() * 3000 - 500, rot = rng.nextDouble() < 0.3 ? rng.nextDouble() * 3 : 0.0;
        return switch (i % 6) {
          0 => InkStrokeElement(id: 'i$i', ink: InkData.fromSamples(const [StrokeSample(0, 0, 0), StrokeSample(30, 10, 8000)]), frame: Frame(x, y)),
          1 => TextElement(id: 'i$i', text: 't', width: 80, height: 30, frame: Frame(x, y, rot)),
          2 => box('i$i', x, y, kind: ShapeKind.line, points: const [0, 0, 50, 20]),
          _ => box('i$i', x, y, w: 20 + rng.nextDouble() * 200, h: 20 + rng.nextDouble() * 150, rot: rot, kind: i % 6 == 3 ? ShapeKind.ellipse : ShapeKind.rectangle),
        };
      }

      final a = [for (var i = 0; i < 600; i++) el(i)];
      final b = [for (var i = 600; i < 900; i++) el(i), box('huge', -2000, -2000, w: 9000, h: 9000)];
      final c = [for (var i = 900; i < 1000; i++) el(i)];
      final s = Scene(layers: [
        Layer(id: 'A', elementIds: [for (final e in a) e.id]),
        Layer(id: 'B', elementIds: [for (final e in b) e.id]),
        Layer(id: 'C', visible: false, elementIds: [for (final e in c) e.id]),
      ], elements: {
        for (final e in [...a, ...b, ...c]) e.id: e
      });
      final index = ConnectorTargetIndex(s);
      for (var k = 0; k < 4000; k++) {
        final x = rng.nextDouble() * 4000 - 1000, y = rng.nextDouble() * 4000 - 1000, tol = [0.0, 4.0, 30.0][k % 3];
        expect(index.at(x, y, tolerance: tol), Connectors.targetAt(s, x, y, tolerance: tol), reason: '($x, $y) tolerance $tol');
      }
      expect(Connectors.targetAtIndexed(s, -1500, -1500), 'huge');
    });

    test('elementOverride draws a replacement in place, without changing the scene', () {
      final base = sceneOf([box('a', 0, 0), box('b', 300, 0), box('top', 150, -50)]);
      final s = (SketchEditor(base)..apply(Connectors.create(base, conn(base, 'c', 'a', 'b'), layerId: 'L'))).scene;
      final c = s.element('c')! as ConnectorElement;
      final moved = c.copyWith(end: const FreeEnd(200, 300));
      final rec = RecordingSink();
      walkScene(s, rec, options: RenderOptions(elementOverride: (id) => id == 'c' ? moved : null));
      expect(rec.events.where((e) => e.startsWith('begin')).toList(), ['begin a', 'begin b', 'begin c', 'begin top'], reason: 'same z position');
      final path = rec.paths[2];
      expect(path.coords.sublist(path.coords.length - 2), [200, 300]);
      expect(s.element('c'), same(c));
    });

    test('resolution is deterministic', () {
      final base = sceneOf([box('a', 0, 0, rot: 0.3), box('b', 300, 80, rot: -1.1)]);
      final c1 = conn(base, 'c', 'a', 'b', ua: (0.8, 1), ub: (0, 0.2)).copyWith(routing: ConnectorRouting.orthogonal);
      final c2 = conn(base, 'c', 'a', 'b', ua: (0.8, 1), ub: (0, 0.2)).copyWith(routing: ConnectorRouting.orthogonal);
      expect(c1.routeDocument, c2.routeDocument);
      for (var i = 1; i < c1.routeDocument.length; i++) {
        final a = c1.routeDocument[i - 1], b = c1.routeDocument[i];
        expect(a.$1 == b.$1 || a.$2 == b.$2, isTrue, reason: 'orthogonal segments');
      }
    });
  });
}

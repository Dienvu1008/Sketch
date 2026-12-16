import 'dart:math' as math;

import 'package:sketch_engine/sketch_engine.dart';
import 'package:test/test.dart';

/// S4-4a: moving one endpoint of a straight line or arrow ([Transforms.moveEndpoint]).
Scene sceneOf(List<Element> els) => Scene(layers: [Layer(id: 'L', elementIds: [for (final e in els) e.id])], elements: {for (final e in els) e.id: e});

ShapeElement seg(String id, double x, double y, double dx, double dy, {double rot = 0, ShapeKind kind = ShapeKind.line, bool locked = false}) =>
    ShapeElement(id: id, kind: kind, points: [0, 0, dx, dy], stroke: 0xFF000000, frame: Frame(x, y, rot), locked: locked);

void expectNear((double, double) a, (double, double) b, [double tol = 1e-9]) {
  expect(a.$1, closeTo(b.$1, tol));
  expect(a.$2, closeTo(b.$2, tol));
}

void main() {
  for (final origin in [0.0, 1e6 + 0.37]) {
    group('at document origin $origin', () {
      test('moving the end keeps the start exactly; moving the start keeps the end', () {
        final s = sceneOf([seg('l', origin + 10, origin + 20, 100, 0)]);
        final ed = SketchEditor(s)..apply(Transforms.moveEndpoint(s, 'l', 1, origin + 50, origin + 80));
        var (a, b) = Transforms.endpoints(ed.scene, 'l');
        expectNear(a, (origin + 10, origin + 20));
        expectNear(b, (origin + 50, origin + 80), 1e-6);
        ed.apply(Transforms.moveEndpoint(ed.scene, 'l', 0, origin - 5, origin + 7));
        (a, b) = Transforms.endpoints(ed.scene, 'l');
        expectNear(a, (origin - 5, origin + 7), 1e-6);
        expectNear(b, (origin + 50, origin + 80), 1e-6);
        final e = ed.scene.element('l')! as ShapeElement;
        expect(e.points.take(2), [0, 0], reason: 'the frame stays at the start point');
        expect(e.frame.x, origin - 5);
        expect(ed.undo(), isTrue);
        expect(ed.undo(), isTrue);
        expect(ed.scene.element('l'), same(s.element('l')));
      });

      test('a rotated line keeps its frame rotation and its other endpoint', () {
        final s = sceneOf([seg('l', origin, origin, 100, 0, rot: 0.6, kind: ShapeKind.arrow)]);
        final (a0, _) = Transforms.endpoints(s, 'l');
        final r = (SketchEditor(s)..apply(Transforms.moveEndpoint(s, 'l', 1, origin + 30, origin - 40))).scene;
        final e = r.element('l')! as ShapeElement;
        expect(e.frame.rotation, 0.6);
        expect(e.kind, ShapeKind.arrow);
        final (a, b) = Transforms.endpoints(r, 'l');
        expectNear(a, a0, 1e-6);
        expectNear(b, (origin + 30, origin - 40), 1e-6);
      });
    });
  }

  test('inside a rotated group the endpoint lands on the document point', () {
    final l = seg('l', 10, 0, 50, 0);
    final g = GroupElement(id: 'g', childIds: const ['l'], frame: const Frame(200, 100, math.pi / 3));
    final s = Scene(layers: [Layer(id: 'L', elementIds: const ['g'])], elements: {'g': g, 'l': l});
    final (a0, _) = Transforms.endpoints(s, 'l');
    final r = (SketchEditor(s)..apply(Transforms.moveEndpoint(s, 'l', 1, 400, 400))).scene;
    final (a, b) = Transforms.endpoints(r, 'l');
    expectNear(a, a0, 1e-9);
    expectNear(b, (400, 400), 1e-9);
    expect(r.element('g'), same(g), reason: 'only the line changes');
  });

  test('rejected: coinciding endpoints, locked, not a two-point line, non-finite', () {
    final s = sceneOf([
      seg('l', 0, 0, 10, 10),
      seg('k', 0, 0, 10, 10, locked: true),
      const ShapeElement(id: 'p', kind: ShapeKind.line, points: [0, 0, 5, 5, 10, 0]),
      const ShapeElement(id: 'r', kind: ShapeKind.rectangle),
    ]);
    expect(() => Transforms.moveEndpoint(s, 'l', 1, 0, 0), throwsA(isA<OperationRejected>()));
    expect(() => Transforms.moveEndpoint(s, 'k', 1, 5, 5), throwsA(isA<OperationRejected>()));
    expect(() => Transforms.moveEndpoint(s, 'p', 1, 5, 5), throwsA(isA<OperationRejected>()));
    expect(() => Transforms.moveEndpoint(s, 'r', 1, 5, 5), throwsA(isA<OperationRejected>()));
    expect(() => Transforms.moveEndpoint(s, 'l', 1, double.nan, 5), throwsA(isA<OperationRejected>()));
    expect(Transforms.hasEndpoints(s.element('l')), isTrue);
    expect(Transforms.hasEndpoints(s.element('p')), isFalse);
    expect(Transforms.hasEndpoints(s.element('r')), isFalse);
  });

  test('the change survives a JSON round trip', () {
    final s = sceneOf([seg('l', 0, 0, 10, 0)]);
    final r = (SketchEditor(s)..apply(Transforms.moveEndpoint(s, 'l', 0, -20, 30))).scene;
    final t = DateTime.utc(2025);
    final doc = SketchDocument(id: 'd', scene: r, createdAt: t, updatedAt: t);
    final back = documentFromJson(documentToJson(doc));
    final (a, b) = Transforms.endpoints(back.scene, 'l');
    expectNear(a, (-20, 30));
    expectNear(b, (10, 0), 1e-9);
  });
}

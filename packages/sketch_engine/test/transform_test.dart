import 'dart:math' as math;

import 'package:sketch_engine/sketch_engine.dart';
import 'package:test/test.dart';

import 'helpers.dart';

Scene sceneOf(List<Element> els) => Scene(layers: [Layer(id: 'L', elementIds: [for (final e in els) e.id])], elements: {for (final e in els) e.id: e});

ShapeElement box(String id, double x, double y, {double w = 40, double h = 20, double rot = 0}) => ShapeElement(id: id, kind: ShapeKind.rectangle, width: w, height: h, fill: 0xFF000000, frame: Frame(x, y, rot));

/// Document position of a local point of an element.
(double, double) doc(Scene s, String id, double x, double y) => s.documentAffine(id).apply(x, y);

void expectNear((double, double) a, (double, double) b, [double tol = 1e-9]) {
  expect(a.$1, closeTo(b.$1, tol));
  expect(a.$2, closeTo(b.$2, tol));
}

void main() {
  int n = 0;
  String newId() => 'copy${n++}';

  for (final origin in [0.0, 1e6 + 0.37]) {
    group('at document origin $origin', () {
      test('rotate about a pivot: every local point turns rigidly around it', () {
        final s = sceneOf([box('a', origin + 10, origin + 5), stroke('s', line(20, dx: 2, dy: 1), frame: Frame(origin + 100, origin + 50))]);
        const a = 0.7;
        final px = origin + 30, py = origin + 40;
        final r = (SketchEditor(s)..apply(Transforms.rotate(s, ['a', 's'], a, px, py))).scene;
        for (final id in ['a', 's']) {
          for (final (lx, ly) in [(0.0, 0.0), (40.0, 20.0), (13.5, 7.25)]) {
            final (x0, y0) = doc(s, id, lx, ly);
            final (x1, y1) = doc(r, id, lx, ly);
            final c = math.cos(a), sn = math.sin(a);
            expectNear((x1, y1), (px + (x0 - px) * c - (y0 - py) * sn, py + (x0 - px) * sn + (y0 - py) * c), origin == 0 ? 1e-9 : 1e-6);
          }
        }
        expect(identical((r.element('s')! as InkStrokeElement).ink, (s.element('s')! as InkStrokeElement).ink), isTrue, reason: 'rotation never touches samples');
      });

      test('scale about a pivot: points move away from it, geometry scales, the pivot stays fixed', () {
        final s = sceneOf([box('a', origin + 10, origin + 10), stroke('s', line(11, dx: 4), frame: Frame(origin + 60, origin + 30))]);
        final px = origin, py = origin;
        final r = (SketchEditor(s)..apply(Transforms.scaleAbout(s, ['a', 's'], 2, 3, px, py))).scene;
        // the new box is 80 x 60; its far corner is where the old far corner went
        expectNear(doc(r, 'a', 80, 60), (px + (origin + 10 + 40 - px) * 2, py + (origin + 10 + 20 - py) * 3), 1e-6);
        final ink = r.element('s')! as InkStrokeElement;
        expect((ink.scaleX, ink.scaleY), (2.0, 3.0));
        expect(ink.brush.width, 4, reason: 'brush width is not scaled');
        final last = ink.ink.length - 1;
        final (lx, ly) = (ink.ink.x[last] * ink.scaleX, ink.ink.y[last] * ink.scaleY);
        expectNear(doc(r, 's', lx, ly), (px + (origin + 60 + 40 - px) * 2, py + (origin + 30 - py) * 3), 1e-6);
      });

      test('oriented resize of a rotated element: the opposite corner stays fixed in document space', () {
        final s = sceneOf([box('a', origin + 100, origin + 100, rot: 0.6)]);
        final fixed = doc(s, 'a', 0, 0);
        final r = (SketchEditor(s)..apply(Transforms.resizeLocal(s, 'a', const Rect(0, 0, 80, 50)))).scene;
        final a = r.element('a')! as ShapeElement;
        expect((a.width, a.height), (80.0, 50.0));
        expect(a.frame.rotation, 0.6);
        expectNear(doc(r, 'a', 0, 0), fixed, 1e-6);
        // dragging the top-left handle instead: the bottom-right corner stays
        final br = doc(s, 'a', 40, 20);
        final r2 = (SketchEditor(s)..apply(Transforms.resizeLocal(s, 'a', const Rect(-30, -10, 40, 20)))).scene;
        final a2 = r2.element('a')! as ShapeElement;
        expectNear(doc(r2, 'a', a2.width, a2.height), br, 1e-6);
      });
    });
  }

  test('resizeLocal of a stroke scales the samples by factors, keeps the raw samples, uses the centerline box', () {
    final st = stroke('s', line(11, dx: 10), frame: const Frame(5, 5), brush: const BrushConfig(width: 6));
    final s = sceneOf([st]);
    expect(geometryBox(st), const Rect(0, 0, 100, 0));
    final r = (SketchEditor(s)..apply(Transforms.resizeLocal(s, 's', const Rect(0, 0, 50, 0)))).scene;
    final e = r.element('s')! as InkStrokeElement;
    expect(e.scaleX, 0.5);
    expect(e.scaleY, 1, reason: 'a zero-height box keeps scale 1 vertically');
    expect(identical(e.ink, st.ink), isTrue);
  });

  test('non-uniform scaling of rotated content is rejected; uniform works; groups scale their children', () {
    final s = sceneOf([box('a', 0, 0, rot: 0.3)]);
    expect(() => Transforms.scaleAbout(s, ['a'], 2, 1, 0, 0), throwsA(isA<OperationRejected>()));
    expect(Transforms.scaleAbout(s, ['a'], 2, 2, 0, 0), isA<Batch>());
    final ed = SketchEditor(sceneOf([box('a', 0, 0), box('b', 100, 0)]));
    ed.apply(Edits.group(ed.scene, 'g', ['a', 'b']));
    final before = ed.scene.documentBounds('b')!;
    ed.apply(Transforms.scaleAbout(ed.scene, ['g'], 2, 2, 0, 0));
    final after = ed.scene.documentBounds('b')!;
    // bounds include the 1-unit stroke inflation, which does not scale
    expect(after.left + 1, closeTo((before.left + 1) * 2, 1e-9));
    expect(after.width - 2, closeTo((before.width - 2) * 2, 1e-9));
    expect(() => Transforms.scaleAbout(ed.scene, ['g'], 0, 1, 0, 0), throwsA(isA<OperationRejected>()), reason: 'no flipping or collapsing');
  });

  test('locked elements cannot be transformed', () {
    final s = sceneOf([box('a', 0, 0).withLocked(true)]);
    expect(() => Transforms.rotate(s, ['a'], 1, 0, 0), throwsA(isA<OperationRejected>()));
    expect(() => Transforms.resizeLocal(s, 'a', const Rect(0, 0, 10, 10)), throwsA(isA<OperationRejected>()));
  });

  test('duplicate: new ids (groups deep), offset, placed above the topmost original, one undo step, scene valid', () {
    final ed = SketchEditor(sceneOf([box('a', 0, 0), box('b', 50, 0), box('c', 100, 0)]));
    ed.apply(Edits.group(ed.scene, 'g', ['b', 'c']));
    final (op, created) = Transforms.duplicate(ed.scene, ['a', 'g'], newId);
    ed.apply(op);
    expect(created.length, 2);
    expect(ed.scene.layers.single.elementIds, ['a', 'g', ...created], reason: 'copies above the topmost original');
    final gCopy = ed.scene.element(created[1])! as GroupElement;
    expect(gCopy.childIds.length, 2);
    expect(gCopy.childIds.any((id) => id == 'b' || id == 'c'), isFalse, reason: 'children are new elements');
    expect(ed.scene.element(created[0])!.frame.x, closeTo(16, 1e-9));
    expect(validateScene(ed.scene).where((d) => d.isError), isEmpty);
    ed.undo();
    expect(ed.scene.elements.length, 4);
  });

  test('align and distribute by document bounds', () {
    final s = sceneOf([box('a', 0, 0, w: 10), box('b', 50, 30, w: 30), box('c', 200, 60, w: 20)]);
    final left = (SketchEditor(s)..apply(Transforms.align(s, ['a', 'b', 'c'], AlignMode.left))).scene;
    for (final id in ['a', 'b', 'c']) {
      expect(left.documentBounds(id)!.left, closeTo(s.documentBounds('a')!.left, 1e-9));
    }
    final mid = (SketchEditor(s)..apply(Transforms.align(s, ['a', 'b', 'c'], AlignMode.middle))).scene;
    final cy = mid.documentBounds('a')!.centerY;
    expect(mid.documentBounds('c')!.centerY, closeTo(cy, 1e-9));
    final dist = (SketchEditor(s)..apply(Transforms.distribute(s, ['a', 'b', 'c'], horizontal: true))).scene;
    final ra = dist.documentBounds('a')!, rb = dist.documentBounds('b')!, rc = dist.documentBounds('c')!;
    expect(rb.left - ra.right, closeTo(rc.left - rb.right, 1e-9));
    expect(rc.right, closeTo(s.documentBounds('c')!.right, 1e-9), reason: 'outermost stay');
    expect(() => Transforms.distribute(s, ['a', 'b'], horizontal: true), throwsA(isA<OperationRejected>()));
  });

  test('shapeFromDrag: boxes from any drag direction, constrained squares, 45 degree lines, regular polygons', () {
    final r = shapeFromDrag('r', ShapeKind.rectangle, 100, 100, 40, 70);
    expect((r.frame.x, r.frame.y, r.width, r.height), (40.0, 70.0, 60.0, 30.0));
    final sq = shapeFromDrag('q', ShapeKind.ellipse, 0, 0, 30, 10, constrain: true);
    expect(sq.width, sq.height);
    final l = shapeFromDrag('l', ShapeKind.line, 0, 0, 100, 10, constrain: true);
    expect(l.points[3], closeTo(0, 1e-9));
    final p = shapeFromDrag('p', ShapeKind.polygon, 0, 0, 100, 100, polygonSides: 6);
    expect(p.points.length, 12);
    expect(validateScene(sceneOf([r, sq, l, p])).where((d) => d.isError), isEmpty);
  });

  test('property: random transform sequences keep the scene valid and undo-all / redo-all are exact', () {
    for (var seed = 0; seed < 20; seed++) {
      final rng = math.Random(seed);
      final ed = SketchEditor(Scene.empty());
      for (var i = 0; i < 12; i++) {
        ed.apply(Edits.add('layer-1', rng.nextBool() ? box('b$i', rng.nextDouble() * 500, rng.nextDouble() * 500, rot: rng.nextBool() ? rng.nextDouble() : 0) : randomStroke(rng, 's$i')));
      }
      ed.reset(ed.scene);
      final initial = sceneText(ed.scene);
      for (var step = 0; step < 40; step++) {
        final ids = ed.scene.layers.first.elementIds.toList()..shuffle(rng);
        final pick = ids.take(1 + rng.nextInt(3)).toList();
        try {
          switch (rng.nextInt(5)) {
            case 0:
              ed.apply(Transforms.rotate(ed.scene, pick, rng.nextDouble() * 3, rng.nextDouble() * 500, rng.nextDouble() * 500));
            case 1:
              final s = 0.5 + rng.nextDouble();
              ed.apply(Transforms.scaleAbout(ed.scene, pick, s, rng.nextBool() ? s : s * 1.3, rng.nextDouble() * 500, rng.nextDouble() * 500));
            case 2:
              final b = geometryBox(ed.scene.element(pick.first)!);
              if (b != null) ed.apply(Transforms.resizeLocal(ed.scene, pick.first, Rect(b.left, b.top, b.left + math.max(1, b.width * 1.4), b.top + math.max(1, b.height * 0.8))));
            case 3:
              ed.apply(Transforms.duplicate(ed.scene, pick, newId).$1);
            case 4:
              if (pick.length >= 2) ed.apply(Transforms.align(ed.scene, pick, AlignMode.values[rng.nextInt(6)]));
          }
        } on OperationRejected {
          // rotated content with non-uniform scale, degenerate boxes: legal rejections
        }
        expect(validateScene(ed.scene).where((d) => d.isError), isEmpty, reason: 'seed $seed step $step');
      }
      final last = sceneText(ed.scene);
      while (ed.undo()) {}
      expect(sceneText(ed.scene), initial, reason: 'seed $seed');
      while (ed.redo()) {}
      expect(sceneText(ed.scene), last, reason: 'seed $seed');
    }
  });
}

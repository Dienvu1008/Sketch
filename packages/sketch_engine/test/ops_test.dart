import 'dart:math' as math;

import 'package:sketch_engine/sketch_engine.dart';
import 'package:test/test.dart';

import 'helpers.dart';

SketchEditor editorWith(List<Element> els, {int maxSteps = 500}) {
  var scene = Scene.empty();
  final e = SketchEditor(scene, maxSteps: maxSteps);
  for (final el in els) {
    e.apply(Edits.add('layer-1', el));
  }
  e.reset(e.scene);
  return e;
}

ShapeElement rect(String id, [double x = 0, double y = 0]) => ShapeElement(id: id, kind: ShapeKind.rectangle, width: 10, height: 10, fill: 0xFF0000FF, frame: Frame(x, y));

void expectValid(Scene s) {
  final errors = validateScene(s).where((d) => d.isError).toList();
  expect(errors, isEmpty, reason: errors.join('\n'));
}

void main() {
  group('add, remove, replace', () {
    test('add puts the element on top; undo removes it; redo restores the same object', () {
      final e = editorWith([rect('a')]);
      final b = rect('b', 5);
      e.apply(Edits.add('layer-1', b));
      expect(e.scene.layers.single.elementIds, ['a', 'b']);
      expect(e.scene.element('b'), same(b));
      e.undo();
      expect(e.scene.layers.single.elementIds, ['a']);
      expect(e.scene.element('b'), isNull);
      e.redo();
      expect(e.scene.element('b'), same(b), reason: 'identity preserved through redo');
    });

    test('duplicate ids, unknown containers and bad indexes are rejected and change nothing', () {
      final e = editorWith([rect('a')]);
      final before = sceneText(e.scene);
      expect(() => e.apply(Edits.add('layer-1', rect('a'))), throwsA(isA<OperationRejected>()));
      expect(() => e.apply(Edits.add('nope', rect('z'))), throwsA(isA<OperationRejected>()));
      expect(() => e.apply(AddElement(rect('z'), 'layer-1', 7)), throwsA(isA<OperationRejected>()));
      expect(() => e.apply(const RemoveElement('missing')), throwsA(isA<OperationRejected>()));
      expect(sceneText(e.scene), before);
      expect(e.undoDepth, 0);
    });

    test('deleting restores z-position on undo', () {
      final e = editorWith([rect('a'), rect('b'), rect('c')]);
      e.apply(Edits.remove(e.scene, ['b']));
      expect(e.scene.layers.single.elementIds, ['a', 'c']);
      e.undo();
      expect(e.scene.layers.single.elementIds, ['a', 'b', 'c']);
    });

    test('moving a stroke changes only its frame: samples are the same object, bit for bit', () {
      final s = stroke('s', line(50, pressure: 0.37));
      final e = editorWith([s]);
      e.apply(Edits.translate(e.scene, ['s'], 123.456, -7.89));
      final moved = e.scene.element('s')! as InkStrokeElement;
      expect(moved.frame, const Frame(123.456, -7.89));
      expect(identical(moved.ink, s.ink), isTrue);
      for (var i = 0; i < 1000; i++) {
        e.apply(Edits.translate(e.scene, ['s'], 0.1, 0.1));
      }
      expect((e.scene.element('s')! as InkStrokeElement).ink.contentEquals(s.ink), isTrue, reason: 'repeated moves never touch samples');
    });

    test('replace cannot change type or group membership', () {
      final e = editorWith([rect('a')]);
      expect(() => e.apply(ReplaceElement(const TextElement(id: 'a', text: 'x'))), throwsA(isA<OperationRejected>()));
    });
  });

  group('z-order and layers', () {
    test('z-order operations', () {
      final e = editorWith([rect('a'), rect('b'), rect('c')]);
      e.apply(Edits.zOrder(e.scene, 'a', ZOrder.toFront));
      expect(e.scene.layers.single.elementIds, ['b', 'c', 'a']);
      e.apply(Edits.zOrder(e.scene, 'a', ZOrder.backward));
      expect(e.scene.layers.single.elementIds, ['b', 'a', 'c']);
      e.apply(Edits.zOrder(e.scene, 'c', ZOrder.toBack));
      expect(e.scene.layers.single.elementIds, ['c', 'b', 'a']);
      e.apply(Edits.zOrder(e.scene, 'c', ZOrder.forward));
      expect(e.scene.layers.single.elementIds, ['b', 'c', 'a']);
      while (e.undo()) {}
      expect(e.scene.layers.single.elementIds, ['a', 'b', 'c']);
    });

    test('layer lifecycle: add, rename, hide, lock, opacity, reorder, move elements, delete with content', () {
      final e = editorWith([rect('a'), rect('b')]);
      e.apply(const AddLayer(Layer(id: 'L2', name: 'Two')));
      e.apply(Edits.moveToLayer(e.scene, ['b'], 'L2'));
      expect(e.scene.layerById('L2')!.elementIds, ['b']);
      e.apply(const UpdateLayer('L2', name: 'Renamed', visible: false, locked: true, opacity: 0.5));
      final l2 = e.scene.layerById('L2')!;
      expect((l2.name, l2.visible, l2.locked, l2.opacity), ('Renamed', false, true, 0.5));
      e.apply(const MoveLayer('L2', 0));
      expect(e.scene.layers.map((l) => l.id), ['L2', 'layer-1']);
      e.apply(Edits.deleteLayer(e.scene, 'L2'));
      expect(e.scene.element('b'), isNull);
      expect(e.scene.layers.length, 1);
      expectValid(e.scene);
      while (e.undo()) {}
      expect(e.scene.layers.length, 1);
      expect(e.scene.layers.single.elementIds, ['a', 'b']);
    });

    test('the last layer cannot be removed; a non-empty layer needs deleteLayer', () {
      final e = editorWith([rect('a')]);
      expect(() => e.apply(const RemoveLayer('layer-1')), throwsA(isA<OperationRejected>()));
      e.apply(const AddLayer(Layer(id: 'L2')));
      expect(() => e.apply(const RemoveLayer('layer-1')), throwsA(isA<OperationRejected>()), reason: 'not empty');
    });
  });

  group('groups', () {
    test('group keeps members, order and on-screen position; ungroup restores them', () {
      final e = editorWith([rect('a', 10, 10), rect('b', 50, 50), rect('c', 90, 90)]);
      final boundsBefore = {for (final id in ['a', 'b', 'c']) id: e.scene.documentBounds(id)};
      e.apply(Edits.group(e.scene, 'g', ['a', 'c']));
      expect(e.scene.layers.single.elementIds, ['b', 'g']);
      expect((e.scene.element('g')! as GroupElement).childIds, ['a', 'c']);
      for (final id in ['a', 'c']) {
        expect(e.scene.documentBounds(id), boundsBefore[id], reason: 'grouping does not move $id');
      }
      expectValid(e.scene);

      e.apply(Edits.translate(e.scene, ['g'], 100, 0));
      expect(e.scene.documentBounds('a')!.left, closeTo(109, 1e-9));
      expect((e.scene.element('a')! as ShapeElement).frame, const Frame(10, 10), reason: 'children are not rewritten');

      e.apply(Edits.ungroup(e.scene, 'g'));
      expect(e.scene.element('g'), isNull);
      expect(e.scene.layers.single.elementIds, ['b', 'a', 'c']);
      expect(e.scene.documentBounds('a')!.left, closeTo(109, 1e-9), reason: 'ungroup keeps the visual position');
      expectValid(e.scene);
    });

    test('ungrouping a rotated group bakes the rotation into the children', () {
      final e = editorWith([rect('a', 10, 0), rect('b', 30, 0)]);
      e.apply(Edits.group(e.scene, 'g', ['a', 'b']));
      final g = e.scene.element('g')! as GroupElement;
      e.apply(ReplaceElement(g.withFrame(const Frame(0, 0, math.pi / 2))));
      final before = e.scene.documentBounds('b')!;
      e.apply(Edits.ungroup(e.scene, 'g'));
      final after = e.scene.documentBounds('b')!;
      expect(after.left, closeTo(before.left, 1e-9));
      expect(after.top, closeTo(before.top, 1e-9));
      expect(after.right, closeTo(before.right, 1e-9));
      expect(after.bottom, closeTo(before.bottom, 1e-9));
    });

    test('nested groups, delete removes the subtree, undo restores it exactly', () {
      final e = editorWith([rect('a'), rect('b'), rect('c')]);
      e.apply(Edits.group(e.scene, 'g1', ['a', 'b']));
      e.apply(Edits.group(e.scene, 'g2', ['g1', 'c']));
      expectValid(e.scene);
      final text = sceneText(e.scene);
      e.apply(Edits.remove(e.scene, ['g2']));
      expect(e.scene.elements, isEmpty);
      e.undo();
      expect(sceneText(e.scene), text);
    });

    test('guards', () {
      final e = editorWith([rect('a'), rect('b'), rect('c')]);
      e.apply(const AddLayer(Layer(id: 'L2')));
      e.apply(Edits.moveToLayer(e.scene, ['c'], 'L2'));
      expect(() => Edits.group(e.scene, 'g', ['a', 'c']), throwsA(isA<OperationRejected>()), reason: 'different layers');
      expect(() => Edits.group(e.scene, 'g', ['a']), throwsA(isA<OperationRejected>()), reason: 'needs two');
      e.apply(Edits.group(e.scene, 'g', ['a', 'b']));
      expect(() => e.apply(const MoveElement('g', 'g')), throwsA(isA<OperationRejected>()));
    });

    test('a hit on locked group members: locked flag round-trips through ops', () {
      final e = editorWith([rect('a')]);
      e.apply(ReplaceElement(e.scene.element('a')!.withLocked(true)));
      expect(e.scene.element('a')!.locked, isTrue);
      e.undo();
      expect(e.scene.element('a')!.locked, isFalse);
    });
  });

  group('history', () {
    test('a transaction is one undo step; rollback leaves no trace', () {
      final e = editorWith([rect('a')]);
      e.begin('drag');
      for (var i = 1; i <= 5; i++) {
        e.apply(Edits.translate(e.scene, ['a'], 1, 0));
      }
      expect(e.canUndo, isFalse, reason: 'cannot undo mid-transaction');
      e.end();
      expect(e.undoDepth, 1);
      expect((e.scene.element('a')! as ShapeElement).frame.x, 5);
      e.undo();
      expect((e.scene.element('a')! as ShapeElement).frame.x, 0);

      e.redo();
      final before = sceneText(e.scene);
      e.begin('cancelled drag');
      e.apply(Edits.translate(e.scene, ['a'], 100, 0));
      e.rollback();
      expect(sceneText(e.scene), before);
      expect(e.undoDepth, 1);
      expect(e.inTransaction, isFalse);
    });

    test('transaction() rolls everything back when the body throws', () {
      final e = editorWith([rect('a')]);
      final before = sceneText(e.scene);
      expect(
        () => e.transaction('boom', () {
          e.apply(Edits.translate(e.scene, ['a'], 1, 1));
          e.apply(const RemoveElement('nope'));
        }),
        throwsA(isA<OperationRejected>()),
      );
      expect(sceneText(e.scene), before);
      expect(e.inTransaction, isFalse);
      expect(e.undoDepth, 0);
    });

    test('a new edit clears redo; history is bounded by steps and by bytes', () {
      final e = editorWith([rect('a')], maxSteps: 3);
      for (var i = 0; i < 10; i++) {
        e.apply(Edits.translate(e.scene, ['a'], 1, 0));
      }
      expect(e.undoDepth, 3);
      e.undo();
      expect(e.canRedo, isTrue);
      e.apply(Edits.translate(e.scene, ['a'], 1, 0));
      expect(e.canRedo, isFalse);

      final big = SketchEditor(Scene.empty(), maxBytes: 200000);
      for (var i = 0; i < 50; i++) {
        big.apply(Edits.add('layer-1', stroke('s$i', line(1000))));
      }
      expect(big.historyBytes, lessThanOrEqualTo(200000 + 100000), reason: 'oldest steps are dropped to stay near the budget');
      expect(big.undoDepth, lessThan(50));
      expect(big.undoDepth, greaterThan(0));
    });

    test('undoing a stroke commit restores identity and every sample bit', () {
      final s = stroke('s', [for (var i = 0; i < 100; i++) StrokeSample(i * 0.1, i * 0.37, i * 8333 + 7, pressure: 0.123456789 * (i % 8 + 1) / 8, tilt: 0.3, azimuth: 1.1)]);
      final e = editorWith([]);
      e.apply(Edits.add('layer-1', s));
      e.undo();
      e.redo();
      expect(e.scene.element('s'), same(s));
    });

    test('property: random edit sequences keep the scene valid, and undo-all / redo-all are exact', () {
      for (var seed = 0; seed < 25; seed++) {
        final rng = math.Random(seed);
        final e = SketchEditor(Scene.empty());
        final initial = sceneText(e.scene);
        var nextId = 0;
        var applied = 0;
        for (var step = 0; step < 60; step++) {
          final ids = e.scene.elements.keys.toList();
          final layers = e.scene.layers.map((l) => l.id).toList();
          try {
            switch (rng.nextInt(10)) {
              case 0 || 1 || 2:
                e.apply(Edits.add(layers[rng.nextInt(layers.length)], randomElement(rng, 'e${nextId++}')));
              case 3:
                if (ids.isNotEmpty) e.apply(Edits.remove(e.scene, [ids[rng.nextInt(ids.length)], ids[rng.nextInt(ids.length)]]));
              case 4:
                if (ids.isNotEmpty) e.apply(Edits.translate(e.scene, [ids[rng.nextInt(ids.length)]], rng.nextDouble() * 50, rng.nextDouble() * 50));
              case 5:
                if (ids.length >= 2) e.apply(Edits.group(e.scene, 'g${nextId++}', [ids[rng.nextInt(ids.length)], ids[rng.nextInt(ids.length)], ids[rng.nextInt(ids.length)]]));
              case 6:
                final groups = ids.where((i) => e.scene.element(i) is GroupElement).toList();
                if (groups.isNotEmpty) e.apply(Edits.ungroup(e.scene, groups[rng.nextInt(groups.length)]));
              case 7:
                if (ids.isNotEmpty) e.apply(Edits.zOrder(e.scene, ids[rng.nextInt(ids.length)], ZOrder.values[rng.nextInt(4)]));
              case 8:
                e.apply(AddLayer(Layer(id: 'L${nextId++}', name: 'x')));
              case 9:
                if (ids.isNotEmpty && layers.length > 1) e.apply(Edits.moveToLayer(e.scene, [ids[rng.nextInt(ids.length)]], layers[rng.nextInt(layers.length)]));
            }
            applied++;
          } on OperationRejected {
            // legal: the generator does not know every precondition
          }
          expectValid(e.scene);
        }
        final finalText = sceneText(e.scene);
        while (e.undo()) {
          expectValid(e.scene);
        }
        expect(sceneText(e.scene), initial, reason: 'seed $seed: undo-all returns to the initial scene (applied $applied)');
        while (e.redo()) {
          expectValid(e.scene);
        }
        expect(sceneText(e.scene), finalText, reason: 'seed $seed: redo-all returns to the final scene');
      }
    });
  });
}

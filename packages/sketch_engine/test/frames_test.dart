import 'package:sketch_engine/sketch_engine.dart';
import 'package:test/test.dart';

/// ADR-0014 in the engine: frames are regions with explicit membership, distinct from groups.
void main() {
  ShapeElement rect(String id, double x, double y, {double w = 50, double h = 40}) => ShapeElement(id: id, kind: ShapeKind.rectangle, width: w, height: h, fill: 0xFF8AB4F8, frame: Frame(x, y));
  Scene base() {
    final els = [rect('a', 100, 100), rect('b', 200, 120), rect('c', 600, 600)];
    return Scene(layers: [Layer(id: 'L', elementIds: [for (final e in els) e.id])], elements: {for (final e in els) e.id: e});
  }

  Scene run(Scene s, Operation op) => op.apply(s).scene;
  FrameElement frame(Scene s, [String id = 'f']) => s.element(id)! as FrameElement;

  group('creation and membership', () {
    test('a frame around a selection lists it, encloses it with a margin, and sits at the back of the layer', () {
      final s = run(base(), Frames.createFromSelection(base(), 'f', ['a', 'b'], 'L', title: 'Kế hoạch'));
      final f = frame(s);
      expect(f.memberIds, ['a', 'b']);
      // Document bounds include a 1 unit antialiasing margin, then the 24 unit frame margin.
      expect((f.frame.x, f.frame.y, f.width, f.height), (75, 75, 200, 110));
      expect(s.layers.single.elementIds.first, 'f');
      expect(s.layers.single.elementIds.sublist(1), ['a', 'b', 'c'], reason: 'members keep their z positions');
      expect(f.title, 'Kế hoạch');
    });

    test('an empty frame has no members; nothing joins by overlap', () {
      final s = run(base(), Frames.create(base(), 'f', const Rect(0, 0, 1000, 1000), 'L'));
      expect(frame(s).memberIds, isEmpty, reason: 'membership is explicit, never geometric');
    });

    test('add and remove are explicit; joining one frame leaves the other; frames and grouped elements cannot be members', () {
      var s = run(base(), Frames.createFromSelection(base(), 'f', ['a'], 'L'));
      s = run(s, Frames.create(s, 'g', const Rect(500, 500, 700, 700), 'L'));
      s = run(s, Frames.addMembers(s, 'g', ['c', 'a']));
      expect(frame(s).memberIds, isEmpty);
      expect(frame(s, 'g').memberIds, ['c', 'a']);
      s = run(s, Frames.removeMembers(s, ['a']));
      expect(frame(s, 'g').memberIds, ['c']);
      expect(() => Frames.addMembers(s, 'g', ['f']), throwsA(isA<OperationRejected>()));
      final grouped = run(s, Edits.group(s, 'grp', ['a', 'b']));
      expect(() => Frames.addMembers(grouped, 'g', ['a']), throwsA(isA<OperationRejected>()));
      expect(Frames.addMembers(grouped, 'g', ['grp']), isA<Operation>(), reason: 'a group as a whole can be a member');
      expect(Frames.frameOf(s, 'c')!.id, 'g');
    });
  });

  group('moving, resizing, members', () {
    final s0 = run(base(), Frames.createFromSelection(base(), 'f', ['a', 'b'], 'L'));

    test('moving a frame moves its members in the same step; undo restores all', () {
      final ed = SketchEditor(s0);
      ed.apply(Edits.translate(ed.scene, Frames.withMembers(ed.scene, ['f']), 30, -10));
      expect((frame(ed.scene).frame.x, ed.scene.element('a')!.frame.x, ed.scene.element('b')!.frame.y), (105, 130, 110));
      expect(ed.scene.element('c')!.frame.x, 600);
      ed.undo();
      expect((frame(ed.scene).frame.x, ed.scene.element('a')!.frame.x), (75, 100));
    });

    test('resizing a frame changes only its box; members are not scaled or moved', () {
      final s = run(s0, Transforms.resizeLocal(s0, 'f', const Rect(0, 0, 400, 300)));
      expect((frame(s).width, frame(s).height), (400, 300));
      expect(s.element('a'), same(s0.element('a')));
      expect(frame(s).memberIds, ['a', 'b']);
    });

    test('moving one member moves only it, and it stays a member even outside the box', () {
      final s = run(s0, Edits.translate(s0, ['a'], 1000, 0));
      expect(frame(s).frame.x, 75);
      expect(frame(s).memberIds, ['a', 'b']);
      expect(Frames.membersOutside(s, 'f'), ['a']);
    });

    test('frames do not rotate', () {
      expect(() => Transforms.rotate(s0, ['f'], 0.5, 0, 0), throwsA(isA<OperationRejected>()));
    });
  });

  group('deletion', () {
    final s0 = run(base(), Frames.createFromSelection(base(), 'f', ['a', 'b'], 'L'));

    test('deleting a frame keeps its members at their positions and z-order', () {
      final s = run(s0, Edits.remove(s0, ['f']));
      expect(s.layers.single.elementIds, ['a', 'b', 'c']);
      expect(s.element('a'), same(s0.element('a')));
    });

    test('deleting a member removes it from the frame in the same step; undo restores both', () {
      final ed = SketchEditor(s0);
      ed.apply(Edits.remove(ed.scene, ['a']));
      expect(frame(ed.scene).memberIds, ['b']);
      ed.undo();
      expect(frame(ed.scene).memberIds, ['a', 'b']);
      expect(ed.scene.element('a'), isNotNull);
    });

    test('delete with contents is an explicit second command', () {
      final s = run(s0, Frames.deleteWithContents(s0, ['f']));
      expect(s.layers.single.elementIds, ['c']);
    });
  });

  test('duplicating a frame copies its members and lists the copies', () {
    final s0 = run(base(), Frames.createFromSelection(base(), 'f', ['a', 'b'], 'L'));
    var n = 0;
    final (op, created) = Frames.duplicate(s0, ['f'], () => 'n${n++}');
    final s = run(s0, op);
    final copy = frame(s, created.single);
    expect(copy.memberIds.length, 2);
    expect(copy.memberIds.toSet().intersection({'a', 'b'}), isEmpty);
    expect(s.element(copy.memberIds.first)!.frame.x, 116);
    expect(frame(s).memberIds, ['a', 'b'], reason: 'the original is unchanged');
    expect(isValidScene(s), isTrue);
  });

  test('serialization round trip (JSON and SKCH) keeps titles, sizes and members', () {
    final s0 = run(base(), Frames.createFromSelection(base(), 'f', ['a', 'b'], 'L', title: 'Tuần 1', background: 0x11000000));
    final d = SketchDocument(id: 'd', createdAt: DateTime.utc(2026), updatedAt: DateTime.utc(2026), scene: s0);
    for (final back in [decodeDocumentJson(encodeDocumentJson(d)), decodeDocumentBinary(encodeDocumentBinary(d))]) {
      final f = frame(back.scene);
      expect((f.title, f.width, f.background), ('Tuần 1', 200, 0x11000000));
      expect(f.memberIds, ['a', 'b']);
      expect(encodeDocumentJson(back), encodeDocumentJson(d));
    }
  });

  test('bad member lists are warnings: the document still opens, nothing is removed', () {
    final s = Scene(
      layers: [const Layer(id: 'L', elementIds: ['f', 'g', 'a'])],
      elements: {
        'f': const FrameElement(id: 'f', title: 'F', width: 10, height: 10, memberIds: ['ghost', 'g', 'a']),
        'g': const FrameElement(id: 'g', title: 'G', width: 10, height: 10, memberIds: ['a']),
        'a': rect('a', 0, 0),
      },
    );
    final codes = [for (final d in validateScene(s)) d.code];
    expect(codes, containsAll(['dangling-member', 'frame-member', 'member-of-two-frames']));
    expect(validateScene(s).where((d) => d.isError), isEmpty);
    final d = SketchDocument(id: 'd', createdAt: DateTime.utc(2026), updatedAt: DateTime.utc(2026), scene: s);
    expect(decodeDocumentJson(encodeDocumentJson(d)).scene.elements.length, 3);
  });

  group('selection', () {
    final s0 = run(base(), Frames.createFromSelection(base(), 'f', ['a', 'b'], 'L'));
    final hit = SceneHitTester(s0);

    test('the title bar and the border select the frame; inside, the content (or nothing)', () {
      expect(hit.hitPoint(150, 64), 'f', reason: 'title bar');
      expect(hit.hitPoint(76, 150), 'f', reason: 'left border');
      expect(hit.hitPoint(120, 120), 'a', reason: 'a member inside');
      expect(hit.hitPoint(180, 170), isNull, reason: 'empty interior');
    });

    test('the title bar wins over content placed on top of it (frames are at the back)', () {
      final over = run(s0, Edits.add('L', rect('cover', 80, 50, w: 200, h: 40)));
      expect(SceneHitTester(over).hitPoint(150, 64), 'f');
      expect(SceneHitTester(over).hitPoint(150, 85), 'cover', reason: 'below the title, z-order as usual');
    });

    test('a box selects a frame only when it encloses it', () {
      expect(hit.idsInRect(const Rect(90, 90, 300, 200)), ['a', 'b']);
      expect(hit.idsInRect(const Rect(0, 0, 400, 300)), ['f', 'a', 'b']);
    });
  });
}

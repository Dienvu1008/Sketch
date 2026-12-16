import 'package:sketch_engine/sketch_engine.dart';
import 'package:test/test.dart';

/// The whiteboard finger policy of the arbiter (`touchInteracts`). Pure logic; no device behavior is implied.
int _t = 0;
PointerSample ev(int id, InputKind k, PointerPhase p, [double x = 0, double y = 0, int buttons = 1]) =>
    PointerSample(id: id, kind: k, phase: p, x: x, y: y, tMicros: _t += 8000, buttons: buttons);

List<ActionType> types(List<InputAction> a) => [for (final x in a) x.type];

void main() {
  setUp(() => _t = 0);
  const down = PointerPhase.down, move = PointerPhase.move, up = PointerPhase.up;
  const touch = InputKind.touch, pen = InputKind.stylus;
  const wb = ArbitrationConfig(touchInteracts: true);

  test('off by default: a finger pans, in sketch mode it never interacts or draws', () {
    final p = PointerArbiter();
    expect(p.handle(ev(1, touch, down, 10, 10)), isEmpty);
    expect(types(p.handle(ev(1, touch, move, 20, 10))), [ActionType.pan]);
    expect(types(p.handle(ev(1, touch, up, 20, 10))), [ActionType.gestureEnd]);
  });

  test('whiteboard: one finger starts an interaction, its moves and end arrive as draw samples, and it never inks by itself', () {
    final p = PointerArbiter(wb);
    final a = p.handle(ev(1, touch, down, 10, 10));
    expect(types(a), [ActionType.drawBegin]);
    expect(a.single.interact, isTrue);
    expect(types(p.handle(ev(1, touch, move, 30, 10))), [ActionType.drawSample]);
    expect(types(p.handle(ev(1, touch, up, 30, 10))), [ActionType.drawEnd]);
    expect(p.drawing, isFalse);
  });

  test('whiteboard: a second finger cancels the interaction and both fingers pinch and pan', () {
    final p = PointerArbiter(wb);
    p.handle(ev(1, touch, down, 100, 100));
    p.handle(ev(1, touch, move, 110, 100));
    final b = p.handle(ev(2, touch, down, 200, 100));
    expect(types(b), [ActionType.drawCancel]);
    expect(b.single.id, 1);
    expect(p.drawing, isFalse);
    // The first finger's last position (110, 100) and the second's (200, 100) are 90 apart. Moving the second to 290 doubles it.
    final z = p.handle(ev(2, touch, move, 290, 100)).single;
    expect(z.type, ActionType.pinch);
    expect(z.scale, closeTo(2, 1e-9));
    expect(types(p.handle(ev(1, touch, up, 110, 100))), isEmpty);
    expect(types(p.handle(ev(2, touch, up, 290, 100))), [ActionType.gestureEnd]);
    // A third finger while two are down is ignored.
    p.handle(ev(5, touch, down, 0, 0));
    p.handle(ev(6, touch, down, 50, 0));
    expect(types(p.handle(ev(7, touch, down, 90, 0))), [ActionType.ignore]);
  });

  test('whiteboard: after a pinch ends, a new finger interacts again', () {
    final p = PointerArbiter(wb);
    p.handle(ev(1, touch, down, 100, 100));
    p.handle(ev(2, touch, down, 200, 100));
    p.handle(ev(1, touch, up, 100, 100));
    p.handle(ev(2, touch, up, 200, 100));
    expect(p.handle(ev(3, touch, down, 5, 5)).single.interact, isTrue);
  });

  test('a pen always wins: it cancels an interacting finger, and the finger cannot reset the pen afterwards', () {
    final p = PointerArbiter(wb);
    p.handle(ev(1, touch, down, 10, 10));
    final a = p.handle(ev(9, pen, down, 50, 50));
    expect(types(a), [ActionType.drawCancel, ActionType.drawBegin]);
    expect(a.first.id, 1);
    expect(a.last.interact, isFalse);
    expect(types(p.handle(ev(1, touch, move, 12, 10))), isEmpty);
    expect(types(p.handle(ev(1, touch, up, 12, 10))), isEmpty);
    expect(p.drawing, isTrue, reason: 'the pen is still drawing');
    expect(types(p.handle(ev(9, pen, move, 60, 60))), [ActionType.drawSample]);
    expect(types(p.handle(ev(9, pen, up, 60, 60))), [ActionType.drawEnd]);
  });

  test('a finger that touches while the pen is down is ignored, as before', () {
    final p = PointerArbiter(wb);
    p.handle(ev(9, pen, down, 50, 50));
    expect(types(p.handle(ev(1, touch, down, 10, 10))), [ActionType.ignore]);
  });

  test('palm rules still apply before a finger may interact', () {
    final p = PointerArbiter(const ArbitrationConfig(touchInteracts: true, palmRadius: 25));
    final big = PointerSample(id: 1, kind: touch, phase: down, x: 0, y: 0, tMicros: 1, contactRadius: 40);
    expect(types(p.handle(big)), [ActionType.ignore]);
  });

  test('the mouse and the pen are unaffected', () {
    final p = PointerArbiter(wb);
    expect(p.handle(ev(1, InputKind.mouse, down, 1, 1)).single.interact, isFalse);
    p.handle(ev(1, InputKind.mouse, up, 1, 1));
    expect(p.handle(ev(2, pen, down, 1, 1)).single.interact, isFalse);
  });

  test('copyWith changes one field and keeps the rest', () {
    const base = ArbitrationConfig(palmGraceMicros: 123, palmRadius: 9, touchDrawsWhenNoPen: true);
    final c = base.copyWith(touchInteracts: true);
    expect((c.touchInteracts, c.palmGraceMicros, c.palmRadius, c.touchDrawsWhenNoPen), (true, 123, 9, true));
    expect(base.copyWith(palmRadius: () => null).palmRadius, isNull);
  });
}

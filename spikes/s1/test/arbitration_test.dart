import 'package:flutter_test/flutter_test.dart';
import 'package:s1_spikes/core/arbitration.dart';
import 'package:s1_spikes/core/sample.dart';

int _t = 0;
PtrEvent ev(int id, InputKind k, Phase p, [double x = 0, double y = 0, int buttons = 1, double? radius, int? t]) =>
    PtrEvent(id, k, p, x, y, t ?? (_t += 8000), buttons: buttons, contactRadius: radius);

List<ActionType> types(List<Action> a) => [for (final x in a) x.type];

void main() {
  setUp(() => _t = 0);

  group('S1-3 pointer arbitration (deterministic policy)', () {
    test('stylus down/move/up draws; inverted stylus erases', () {
      final p = PointerArbiter();
      expect(types(p.handle(ev(1, InputKind.stylus, Phase.down))), [ActionType.drawBegin]);
      expect(types(p.handle(ev(1, InputKind.stylus, Phase.move, 5, 5))), [ActionType.drawSample]);
      expect(types(p.handle(ev(1, InputKind.stylus, Phase.up))), [ActionType.drawEnd]);
      final e = p.handle(ev(2, InputKind.invertedStylus, Phase.down, 0, 0, 1, null, 10000000));
      expect(e.single.erase, isTrue);
    });

    test('mouse: primary draws, middle pans, secondary opens the context menu, hover does nothing', () {
      final p = PointerArbiter();
      expect(types(p.handle(ev(1, InputKind.mouse, Phase.move))), isEmpty);
      expect(types(p.handle(ev(1, InputKind.mouse, Phase.down, 0, 0, 1))), [ActionType.drawBegin]);
      p.handle(ev(1, InputKind.mouse, Phase.up));
      expect(types(p.handle(ev(2, InputKind.mouse, Phase.down, 0, 0, 4))), isEmpty);
      expect(p.handle(ev(2, InputKind.mouse, Phase.move, 3, 4, 4)).single.type, ActionType.pan);
      p.handle(ev(2, InputKind.mouse, Phase.up));
      expect(types(p.handle(ev(3, InputKind.mouse, Phase.down, 0, 0, 2))), [ActionType.contextMenu]);
    });

    test('one finger pans and never draws when touchDrawsWhenNoPen is off', () {
      final p = PointerArbiter();
      expect(types(p.handle(ev(1, InputKind.touch, Phase.down, 10, 10))), isEmpty);
      final a = p.handle(ev(1, InputKind.touch, Phase.move, 15, 12)).single;
      expect(a.type, ActionType.pan);
      expect((a.dx, a.dy), (5.0, 2.0));
      expect(p.drawing, isFalse);
      expect(types(p.handle(ev(1, InputKind.touch, Phase.up))), [ActionType.gestureEnd]);
    });

    test('two fingers pinch: scale from distance ratio, focal at the midpoint', () {
      final p = PointerArbiter();
      p.handle(ev(1, InputKind.touch, Phase.down, 100, 100));
      p.handle(ev(2, InputKind.touch, Phase.down, 200, 100));
      final a = p.handle(ev(2, InputKind.touch, Phase.move, 300, 100)).single;
      expect(a.type, ActionType.pinch);
      expect(a.scale, closeTo(2.0, 1e-9));
      expect((a.x, a.y), (200.0, 100.0));
      // lifting one finger returns to a one-finger pan without a jump
      p.handle(ev(2, InputKind.touch, Phase.up));
      expect(p.handle(ev(1, InputKind.touch, Phase.move, 101, 100)).single.type, ActionType.pan);
    });

    test('a third finger is ignored', () {
      final p = PointerArbiter();
      p.handle(ev(1, InputKind.touch, Phase.down));
      p.handle(ev(2, InputKind.touch, Phase.down));
      expect(p.handle(ev(3, InputKind.touch, Phase.down)).single.reason, 'third finger');
    });

    test('touch is ignored while the pen is down', () {
      final p = PointerArbiter();
      p.handle(ev(1, InputKind.stylus, Phase.down));
      expect(p.handle(ev(2, InputKind.touch, Phase.down)).single.reason, 'pen down');
      expect(types(p.handle(ev(2, InputKind.touch, Phase.move, 50, 50))), isEmpty);
      expect(types(p.handle(ev(1, InputKind.stylus, Phase.move, 5, 5))), [ActionType.drawSample]);
    });

    test('a palm already on the screen is cancelled when the pen arrives, and the pen draws', () {
      final p = PointerArbiter();
      p.handle(ev(1, InputKind.touch, Phase.down, 10, 10));
      p.handle(ev(1, InputKind.touch, Phase.move, 12, 10));
      final out = p.handle(ev(2, InputKind.stylus, Phase.down, 100, 100));
      expect(types(out), [ActionType.gestureEnd, ActionType.drawBegin]);
      expect(types(p.handle(ev(1, InputKind.touch, Phase.move, 40, 10))), isEmpty, reason: 'the old touch no longer pans');
    });

    test('touch landing within the grace window after the pen lifted is ignored; later it pans', () {
      final p = PointerArbiter(const ArbitrationConfig(palmGraceMicros: 400000));
      p.handle(ev(1, InputKind.stylus, Phase.down, 0, 0, 1, null, 1000000));
      p.handle(ev(1, InputKind.stylus, Phase.up, 0, 0, 1, null, 1100000));
      expect(p.handle(ev(2, InputKind.touch, Phase.down, 0, 0, 1, null, 1300000)).single.reason, 'after pen');
      p.handle(ev(2, InputKind.touch, Phase.up, 0, 0, 1, null, 1350000));
      expect(types(p.handle(ev(3, InputKind.touch, Phase.down, 0, 0, 1, null, 1600000))), isEmpty);
      expect(p.handle(ev(3, InputKind.touch, Phase.move, 4, 0, 1, null, 1610000)).single.type, ActionType.pan);
    });

    test('large contact radius is ignored only when a threshold is configured', () {
      final off = PointerArbiter();
      expect(types(off.handle(ev(1, InputKind.touch, Phase.down, 0, 0, 1, 40))), isEmpty);
      final on = PointerArbiter(const ArbitrationConfig(palmRadius: 25));
      expect(on.handle(ev(1, InputKind.touch, Phase.down, 0, 0, 1, 40)).single.reason, 'large contact');
      expect(types(on.handle(ev(2, InputKind.touch, Phase.down, 0, 0, 1, 10))), isEmpty);
    });

    test('system cancel of the pen discards the stroke (what Android sends when it rejects a palm)', () {
      final p = PointerArbiter();
      p.handle(ev(1, InputKind.stylus, Phase.down));
      p.handle(ev(1, InputKind.stylus, Phase.move, 1, 1));
      expect(types(p.handle(ev(1, InputKind.stylus, Phase.cancel))), [ActionType.drawCancel]);
      expect(p.drawing, isFalse);
    });

    test('unknown pointer: acts as a mouse when alone, ignored once a pen was seen or something is active', () {
      final alone = PointerArbiter();
      expect(types(alone.handle(ev(1, InputKind.unknown, Phase.down))), [ActionType.drawBegin]);
      final penSeen = PointerArbiter();
      penSeen.handle(ev(1, InputKind.stylus, Phase.down));
      penSeen.handle(ev(1, InputKind.stylus, Phase.up));
      expect(penSeen.handle(ev(2, InputKind.unknown, Phase.down, 0, 0, 1, null, 99000000)).single.reason, 'unidentified pointer');
      final strict = PointerArbiter(const ArbitrationConfig(unknownActsAsMouse: false));
      expect(strict.handle(ev(1, InputKind.unknown, Phase.down)).single.type, ActionType.ignore);
    });

    test('finger draws only when allowed and no pen has been seen in the session', () {
      final p = PointerArbiter(const ArbitrationConfig(touchDrawsWhenNoPen: true));
      expect(types(p.handle(ev(1, InputKind.touch, Phase.down))), [ActionType.drawBegin]);
      p.handle(ev(1, InputKind.touch, Phase.up));
      p.handle(ev(2, InputKind.stylus, Phase.down));
      p.handle(ev(2, InputKind.stylus, Phase.up, 0, 0, 1, null, 99000000));
      expect(types(p.handle(ev(3, InputKind.touch, Phase.down, 0, 0, 1, null, 199000000))), isEmpty, reason: 'now it pans instead');
      expect(p.drawing, isFalse);
    });

    test('events for pointers that were never accepted produce nothing and do not throw', () {
      final p = PointerArbiter();
      expect(p.handle(ev(9, InputKind.touch, Phase.move)), isEmpty);
      expect(p.handle(ev(9, InputKind.touch, Phase.up)), isEmpty);
      expect(p.handle(ev(9, InputKind.stylus, Phase.cancel)), isEmpty);
    });

    test('determinism: the same sequence always yields the same actions', () {
      List<String> run() {
        _t = 0;
        final p = PointerArbiter();
        final out = <String>[];
        for (final e in [
          ev(1, InputKind.touch, Phase.down, 1, 1),
          ev(2, InputKind.stylus, Phase.down, 5, 5),
          ev(2, InputKind.stylus, Phase.move, 6, 6),
          ev(2, InputKind.stylus, Phase.up),
          ev(1, InputKind.touch, Phase.up),
        ]) {
          out.addAll(p.handle(e).map((a) => a.toString()));
        }
        return out;
      }

      expect(run(), run());
    });
  });
}

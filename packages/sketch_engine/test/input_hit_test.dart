import 'dart:math' as math;

import 'package:sketch_engine/sketch_engine.dart';
import 'package:test/test.dart';

import 'helpers.dart';

int _t = 0;
PointerSample ev(int id, InputKind k, PointerPhase p, [double x = 0, double y = 0, int buttons = 1, double? radius, int? t, double? pressure, double min = 0, double max = 1]) =>
    PointerSample(id: id, kind: k, phase: p, x: x, y: y, tMicros: t ?? (_t += 8000), buttons: buttons, contactRadius: radius, rawPressure: pressure, pressureMin: min, pressureMax: max);

List<ActionType> types(List<InputAction> a) => [for (final x in a) x.type];

void main() {
  setUp(() => _t = 0);

  group('arbitration policy (rules are configuration; nothing here is calibrated for a device)', () {
    test('defaults enable no time-based and no size-based rule', () {
      const c = ArbitrationConfig();
      expect(c.palmGraceMicros, 0);
      expect(c.palmRadius, isNull);
      expect(c.touchDrawsWhenNoPen, isFalse);
    });

    test('pen draws, inverted pen erases, system cancel discards', () {
      final p = PointerArbiter();
      expect(types(p.handle(ev(1, InputKind.stylus, PointerPhase.down))), [ActionType.drawBegin]);
      expect(types(p.handle(ev(1, InputKind.stylus, PointerPhase.move, 5, 5))), [ActionType.drawSample]);
      expect(types(p.handle(ev(1, InputKind.stylus, PointerPhase.cancel))), [ActionType.drawCancel]);
      expect(p.drawing, isFalse);
      expect(p.handle(ev(2, InputKind.invertedStylus, PointerPhase.down)).single.erase, isTrue);
    });

    test('mouse buttons: primary draws, middle pans, secondary asks for a context menu', () {
      final p = PointerArbiter();
      expect(types(p.handle(ev(1, InputKind.mouse, PointerPhase.down))), [ActionType.drawBegin]);
      p.handle(ev(1, InputKind.mouse, PointerPhase.up));
      p.handle(ev(2, InputKind.mouse, PointerPhase.down, 0, 0, 4));
      expect(p.handle(ev(2, InputKind.mouse, PointerPhase.move, 3, 4, 4)).single.type, ActionType.pan);
      expect(types(p.handle(ev(3, InputKind.mouse, PointerPhase.down, 0, 0, 2))), [ActionType.contextMenu]);
    });

    test('one finger pans, two pinch, a third is ignored, lifting one continues without a jump', () {
      final p = PointerArbiter();
      p.handle(ev(1, InputKind.touch, PointerPhase.down, 100, 100));
      expect(p.handle(ev(1, InputKind.touch, PointerPhase.move, 110, 100)).single.type, ActionType.pan);
      p.handle(ev(2, InputKind.touch, PointerPhase.down, 200, 100));
      final a = p.handle(ev(2, InputKind.touch, PointerPhase.move, 300, 100)).single;
      expect(a.type, ActionType.pinch);
      expect(a.scale, closeTo((300 - 110) / (200 - 110), 1e-9));
      expect(p.handle(ev(3, InputKind.touch, PointerPhase.down)).single.reason, 'third finger');
      p.handle(ev(2, InputKind.touch, PointerPhase.up));
      expect(p.handle(ev(1, InputKind.touch, PointerPhase.move, 111, 100)).single.dx, 1);
    });

    test('touch while the pen is down is ignored; the rule can be switched off', () {
      final p = PointerArbiter();
      p.handle(ev(1, InputKind.stylus, PointerPhase.down));
      expect(p.handle(ev(2, InputKind.touch, PointerPhase.down)).single.reason, 'pen down');
      final off = PointerArbiter(const ArbitrationConfig(ignoreTouchWhilePenDown: false));
      off.handle(ev(1, InputKind.stylus, PointerPhase.down));
      expect(types(off.handle(ev(2, InputKind.touch, PointerPhase.down))), isEmpty);
    });

    test('pen arrival cancels an active touch gesture unless configured otherwise', () {
      final p = PointerArbiter();
      p.handle(ev(1, InputKind.touch, PointerPhase.down));
      expect(types(p.handle(ev(2, InputKind.stylus, PointerPhase.down))), [ActionType.gestureEnd, ActionType.drawBegin]);
      final keep = PointerArbiter(const ArbitrationConfig(cancelTouchWhenPenArrives: false));
      keep.handle(ev(1, InputKind.touch, PointerPhase.down));
      expect(types(keep.handle(ev(2, InputKind.stylus, PointerPhase.down))), [ActionType.drawBegin]);
    });

    test('grace window is off by default and explicit when on', () {
      final off = PointerArbiter();
      off.handle(ev(1, InputKind.stylus, PointerPhase.down, 0, 0, 1, null, 1000));
      off.handle(ev(1, InputKind.stylus, PointerPhase.up, 0, 0, 1, null, 2000));
      expect(types(off.handle(ev(2, InputKind.touch, PointerPhase.down, 0, 0, 1, null, 3000))), isEmpty, reason: 'no grace configured');

      final on = PointerArbiter(const ArbitrationConfig(palmGraceMicros: 250000));
      on.handle(ev(1, InputKind.stylus, PointerPhase.down, 0, 0, 1, null, 1000));
      on.handle(ev(1, InputKind.stylus, PointerPhase.up, 0, 0, 1, null, 2000));
      expect(on.handle(ev(2, InputKind.touch, PointerPhase.down, 0, 0, 1, null, 100000)).single.reason, 'after pen');
      on.handle(ev(2, InputKind.touch, PointerPhase.up, 0, 0, 1, null, 110000));
      expect(types(on.handle(ev(3, InputKind.touch, PointerPhase.down, 0, 0, 1, null, 400000))), isEmpty);
      expect(const ArbitrationConfig.provisionalGrace().palmGraceMicros, 400000);
    });

    test('contact radius rule is inert unless a threshold is supplied; missing radius is never a palm', () {
      expect(types(PointerArbiter().handle(ev(1, InputKind.touch, PointerPhase.down, 0, 0, 1, 80))), isEmpty);
      final on = PointerArbiter(const ArbitrationConfig(palmRadius: 25));
      expect(on.handle(ev(1, InputKind.touch, PointerPhase.down, 0, 0, 1, 40)).single.reason, 'large contact');
      expect(types(on.handle(ev(2, InputKind.touch, PointerPhase.down, 0, 0, 1, null))), isEmpty, reason: 'unknown size is not rejected');
    });

    test('unknown pointer kinds: mouse-like only when alone and no pen seen', () {
      expect(types(PointerArbiter().handle(ev(1, InputKind.unknown, PointerPhase.down))), [ActionType.drawBegin]);
      final p = PointerArbiter();
      p.handle(ev(1, InputKind.stylus, PointerPhase.down));
      p.handle(ev(1, InputKind.stylus, PointerPhase.up));
      expect(p.handle(ev(2, InputKind.unknown, PointerPhase.down)).single.reason, 'unidentified pointer');
      expect(PointerArbiter(const ArbitrationConfig(unknownActsAsMouse: false)).handle(ev(1, InputKind.unknown, PointerPhase.down)).single.type, ActionType.ignore);
    });

    test('stray events never throw and are deterministic', () {
      final p = PointerArbiter();
      expect(p.handle(ev(9, InputKind.touch, PointerPhase.move)), isEmpty);
      expect(p.handle(ev(9, InputKind.touch, PointerPhase.up)), isEmpty);
      expect(p.handle(ev(9, InputKind.stylus, PointerPhase.cancel)), isEmpty);
    });
  });

  group('pointer samples and the recorder', () {
    test('normalization happens once, from the reported range, and is kept separate from response', () {
      final e = ev(1, InputKind.stylus, PointerPhase.move, 0, 0, 1, null, 5, 333, 0, 1024);
      expect(e.pressure, 333 / 1024);
      final mouse = ev(1, InputKind.mouse, PointerPhase.move, 0, 0, 1, null, 5, 1, 1, 1);
      expect(mouse.toStrokeSample(0, 0).pressure, isNull);
      expect(ev(1, InputKind.stylus, PointerPhase.move, 0, 0, 1, null, 5, 0.5, 1, 1).pressure, isNull, reason: 'device without a usable range');
    });

    test('recorder rebases onto the first sample: frame + stored position reproduces the document position', () {
      for (final origin in [0.0, 1234.567, 1e6 + 0.37, -3e6 + 0.11]) {
        final rec = StrokeRecorder((sx, sy) => (sx * 0.8 + origin, sy * 0.8 - origin));
        final rng = math.Random(3);
        for (var i = 0; i < 300; i++) {
          rec.add(ev(1, InputKind.stylus, PointerPhase.move, 100 + i * 1.3 + rng.nextDouble(), 50 + rng.nextDouble() * 40, 1, null, 1000 + i * 8333, rng.nextDouble()));
        }
        final doc = rec.documentSamples;
        final el = rec.build(elementId: 's', brush: const BrushConfig(), color: 0xFF000000)!;
        expect(el.frame.x, doc.first.x);
        var worst = 0.0;
        for (var i = 0; i < doc.length; i++) {
          final s = el.ink[i];
          worst = math.max(worst, math.max((el.frame.x + s.x - doc[i].x).abs(), (el.frame.y + s.y - doc[i].y).abs()));
          expect(s.pressure, doc[i].pressure, reason: 'pressure is copied, not recomputed');
          expect(s.tMicros, doc[i].tMicros);
        }
        // One float64 rounding of the larger magnitude.
        expect(worst, lessThanOrEqualTo(origin.abs() * 4e-16 + 1e-9), reason: 'origin $origin worst $worst');
      }
    });

    test('empty recording builds nothing', () {
      expect(StrokeRecorder((x, y) => (x, y)).build(elementId: 's', brush: const BrushConfig(), color: 0), isNull);
    });
  });

  group('hit testing', () {
    Scene sceneOf(List<Element> els, {List<Layer>? layers}) => Scene(layers: layers ?? [Layer(id: 'L', elementIds: [for (final e in els) e.id])], elements: {for (final e in els) e.id: e});

    test('topmost element wins; ink hits use the stroke centerline plus brush radius', () {
      final s = sceneOf([
        const ShapeElement(id: 'bg', kind: ShapeKind.rectangle, width: 200, height: 200, fill: 0xFFEEEEEE),
        stroke('ink', line(21, dx: 5), frame: const Frame(10, 100), brush: const BrushConfig(width: 6)),
      ]);
      final t = SceneHitTester(s);
      expect(t.hitPoint(60, 101), 'ink');
      expect(t.hitPoint(60, 150), 'bg');
      expect(t.hitPoint(500, 500), isNull);
    });

    test('rotated and far-away elements are tested in their own frame', () {
      final far = stroke('far', line(11, dx: 2), frame: const Frame(1e6, 1e6, math.pi / 2), brush: const BrushConfig(width: 4));
      final t = SceneHitTester(sceneOf([far]));
      // The line runs along local +x, which a quarter turn sends to document +y.
      expect(t.hitPoint(1e6, 1e6 + 10), 'far');
      expect(t.hitPoint(1e6 + 10, 1e6), isNull);
    });

    test('locked elements and hidden or locked layers are skipped', () {
      final a = const ShapeElement(id: 'a', kind: ShapeKind.rectangle, width: 10, height: 10, fill: 1, locked: true);
      expect(SceneHitTester(sceneOf([a])).hitPoint(5, 5), isNull);
      expect(SceneHitTester(sceneOf([a])).hitPoint(5, 5, includeLocked: true), 'a');
      final hidden = sceneOf([const ShapeElement(id: 'b', kind: ShapeKind.rectangle, width: 10, height: 10, fill: 1)], layers: [const Layer(id: 'L', visible: false, elementIds: ['b'])]);
      expect(SceneHitTester(hidden).hitPoint(5, 5), isNull);
    });

    test('a hit inside a group selects the group', () {
      final e = SketchEditor(sceneOf([const ShapeElement(id: 'a', kind: ShapeKind.rectangle, width: 10, height: 10, fill: 1), const ShapeElement(id: 'b', kind: ShapeKind.rectangle, width: 10, height: 10, fill: 1, frame: Frame(50, 0))]));
      e.apply(Edits.group(e.scene, 'g', ['a', 'b']));
      expect(SceneHitTester(e.scene).hitPoint(55, 5), 'g');
    });

    test('stroke eraser finds strokes crossed by the sweep, including crossings between sample points', () {
      final s = sceneOf([stroke('h', line(3, dx: 100), brush: const BrushConfig(width: 2)), stroke('far', line(3, dx: 100), frame: const Frame(0, 500))]);
      final t = SceneHitTester(s);
      expect(t.strokesAlongSegment(50, -20, 50, 20, 1), ['h'], reason: 'crosses the long segment between two samples');
      expect(t.strokesAlongSegment(50, 30, 50, 60, 1), isEmpty);
    });

    test('marquee by bounds', () {
      final s = sceneOf([const ShapeElement(id: 'a', kind: ShapeKind.rectangle, width: 10, height: 10, fill: 1), const ShapeElement(id: 'b', kind: ShapeKind.rectangle, width: 10, height: 10, fill: 1, frame: Frame(500, 500))]);
      expect(SceneHitTester(s).idsInRect(const Rect(-5, -5, 20, 20)), ['a']);
    });
  });
}

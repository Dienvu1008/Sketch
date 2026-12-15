import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:s1_spikes/main.dart';

/// Drives the real playground widget with synthetic pointer events through Flutter's pointer pipeline.
/// This proves the wiring (Listener -> adapter -> arbiter -> painters). It does NOT prove anything about
/// real stylus hardware, real pressure values or palm behavior; those need the device checklist.
void main() {
  Future<void> openPlayground(WidgetTester t) async {
    await t.binding.setSurfaceSize(const Size(900, 700));
    await t.pumpWidget(const SpikeApp());
    await t.tap(find.text('Playground: pen, mouse, touch, pressure probe'));
    await t.pumpAndSettle();
  }

  PointerEvent down(int id, PointerDeviceKind k, Offset p, {double pressure = 1, double min = 1, double max = 1, int buttons = kPrimaryButton}) =>
      PointerDownEvent(pointer: id, kind: k, position: p, pressure: pressure, pressureMin: min, pressureMax: max, buttons: buttons, timeStamp: Duration(microseconds: id * 1000));

  testWidgets('pen with pressure draws a stroke; a finger touching during it is ignored', (t) async {
    await openPlayground(t);
    const k = PointerDeviceKind.stylus;
    final b = t.binding;
    b.handlePointerEvent(PointerDownEvent(pointer: 1, kind: k, position: const Offset(100, 100), pressure: 0.2, pressureMin: 0, pressureMax: 1, timeStamp: const Duration(milliseconds: 10)));
    for (var i = 1; i <= 20; i++) {
      b.handlePointerEvent(PointerMoveEvent(pointer: 1, kind: k, position: Offset(100.0 + i * 5, 100.0 + i), pressure: 0.2 + i * 0.03, pressureMin: 0, pressureMax: 1, timeStamp: Duration(milliseconds: 10 + i * 8)));
    }
    // A palm lands while the pen is down.
    b.handlePointerEvent(down(2, PointerDeviceKind.touch, const Offset(300, 400)));
    b.handlePointerEvent(const PointerMoveEvent(pointer: 2, kind: PointerDeviceKind.touch, position: Offset(320, 420), timeStamp: Duration(milliseconds: 200)));
    b.handlePointerEvent(const PointerUpEvent(pointer: 2, kind: PointerDeviceKind.touch, position: Offset(320, 420), timeStamp: Duration(milliseconds: 210)));
    b.handlePointerEvent(const PointerUpEvent(pointer: 1, kind: k, position: Offset(200, 120), timeStamp: Duration(milliseconds: 220)));
    await t.pump();
    expect(find.textContaining('items 1'), findsOneWidget, reason: 'one committed stroke');
    expect(find.textContaining('ignored (pen down)'), findsOneWidget);
    expect(find.textContaining('stylus: '), findsOneWidget, reason: 'probe line shows pressure statistics');
  });

  testWidgets('one finger pans the view instead of drawing', (t) async {
    await openPlayground(t);
    final g = await t.startGesture(const Offset(300, 300), kind: PointerDeviceKind.touch);
    await g.moveBy(const Offset(40, 0));
    await g.moveBy(const Offset(40, 0));
    await g.up();
    await t.pump();
    expect(find.textContaining('items 0'), findsOneWidget);
  });

  testWidgets('mouse drag draws a stroke', (t) async {
    await openPlayground(t);
    final g = await t.startGesture(const Offset(300, 300), kind: PointerDeviceKind.mouse);
    for (var i = 0; i < 10; i++) {
      await g.moveBy(const Offset(10, 3));
    }
    await g.up();
    await t.pump();
    expect(find.textContaining('items 1'), findsOneWidget);
  });
}

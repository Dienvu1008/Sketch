import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sketch_example/main.dart';

/// Drives the example through Flutter's pointer pipeline with synthetic events. This verifies the wiring between the
/// adapter, the arbiter, the recorder, the editor and the painters. It says nothing about real stylus hardware.
void main() {
  Future<void> open(WidgetTester t) async {
    await t.binding.setSurfaceSize(const Size(1000, 800));
    await t.pumpWidget(const ExampleApp());
    await t.tap(find.text('Sketch: pen, mouse, touch, undo, export'));
    await t.pumpAndSettle();
  }

  void penStroke(WidgetTester t, int id, Offset from, {int steps = 20}) {
    final b = t.binding;
    b.handlePointerEvent(PointerDownEvent(pointer: id, kind: PointerDeviceKind.stylus, position: from, pressure: 0.2, pressureMin: 0, pressureMax: 1, timeStamp: Duration(milliseconds: id * 1000)));
    for (var i = 1; i <= steps; i++) {
      b.handlePointerEvent(PointerMoveEvent(pointer: id, kind: PointerDeviceKind.stylus, position: from + Offset(i * 5.0, i * 2.0), pressure: 0.2 + i * 0.03, pressureMin: 0, pressureMax: 1, timeStamp: Duration(milliseconds: id * 1000 + i * 8)));
    }
    b.handlePointerEvent(PointerUpEvent(pointer: id, kind: PointerDeviceKind.stylus, position: from + Offset(steps * 5.0, steps * 2.0), timeStamp: Duration(milliseconds: id * 1000 + 500)));
  }

  testWidgets('pen strokes are committed, undo and redo work, a palm touching during the stroke is ignored', (t) async {
    await open(t);
    expect(find.textContaining('elements 0'), findsOneWidget);
    final b = t.binding;
    b.handlePointerEvent(const PointerDownEvent(pointer: 1, kind: PointerDeviceKind.stylus, position: Offset(200, 200), pressure: 0.3, pressureMin: 0, pressureMax: 1, timeStamp: Duration(seconds: 1)));
    b.handlePointerEvent(const PointerDownEvent(pointer: 2, kind: PointerDeviceKind.touch, position: Offset(400, 500), timeStamp: Duration(seconds: 1, milliseconds: 5)));
    b.handlePointerEvent(const PointerMoveEvent(pointer: 2, kind: PointerDeviceKind.touch, position: Offset(420, 520), timeStamp: Duration(seconds: 1, milliseconds: 10)));
    for (var i = 1; i <= 10; i++) {
      b.handlePointerEvent(PointerMoveEvent(pointer: 1, kind: PointerDeviceKind.stylus, position: Offset(200.0 + i * 6, 200.0 + i), pressure: 0.3 + i * 0.05, pressureMin: 0, pressureMax: 1, timeStamp: Duration(seconds: 1, milliseconds: 20 + i * 8)));
    }
    b.handlePointerEvent(const PointerUpEvent(pointer: 2, kind: PointerDeviceKind.touch, position: Offset(420, 520), timeStamp: Duration(seconds: 1, milliseconds: 150)));
    b.handlePointerEvent(const PointerUpEvent(pointer: 1, kind: PointerDeviceKind.stylus, position: Offset(260, 210), timeStamp: Duration(seconds: 1, milliseconds: 160)));
    await t.pump();
    expect(find.textContaining('elements 1'), findsOneWidget);
    expect(find.textContaining('ignored (pen down)'), findsOneWidget);
    expect(find.textContaining('stylus: '), findsOneWidget, reason: 'probe line shows pressure statistics');

    penStroke(t, 3, const Offset(300, 300));
    await t.pump();
    expect(find.textContaining('elements 2'), findsOneWidget);

    await t.tap(find.byTooltip('Undo'));
    await t.pump();
    expect(find.textContaining('elements 1'), findsOneWidget);
    await t.tap(find.byTooltip('Redo'));
    await t.pump();
    expect(find.textContaining('elements 2'), findsOneWidget);
  });

  testWidgets('a finger pans and never draws; a mouse drag draws; the wheel zooms', (t) async {
    await open(t);
    final g = await t.startGesture(const Offset(300, 300), kind: PointerDeviceKind.touch);
    await g.moveBy(const Offset(40, 0));
    await g.moveBy(const Offset(40, 0));
    await g.up();
    await t.pump();
    expect(find.textContaining('elements 0'), findsOneWidget);

    final m = await t.startGesture(const Offset(300, 300), kind: PointerDeviceKind.mouse);
    for (var i = 0; i < 10; i++) {
      await m.moveBy(const Offset(10, 3));
    }
    await m.up();
    await t.pump();
    expect(find.textContaining('elements 1'), findsOneWidget);

    expect(find.textContaining('scale 1.000'), findsOneWidget);
    t.binding.handlePointerEvent(const PointerScrollEvent(position: Offset(300, 300), scrollDelta: Offset(0, -100), kind: PointerDeviceKind.mouse));
    await t.pump();
    expect(find.textContaining('scale 1.100'), findsOneWidget);
  });

  testWidgets('the eraser removes the stroke it crosses in one undoable step; a system cancel while erasing restores it', (t) async {
    await open(t);
    penStroke(t, 1, const Offset(300, 300), steps: 30);
    await t.pump();
    expect(find.textContaining('elements 1'), findsOneWidget);

    // Inverted stylus (the pen's eraser end) swept across the stroke.
    final b = t.binding;
    b.handlePointerEvent(const PointerDownEvent(pointer: 5, kind: PointerDeviceKind.invertedStylus, position: Offset(350, 280), pressure: 0.3, pressureMin: 0, pressureMax: 1, timeStamp: Duration(seconds: 9)));
    for (var i = 1; i <= 8; i++) {
      b.handlePointerEvent(PointerMoveEvent(pointer: 5, kind: PointerDeviceKind.invertedStylus, position: Offset(350, 280.0 + i * 8), pressure: 0.3, pressureMin: 0, pressureMax: 1, timeStamp: Duration(seconds: 9, milliseconds: i * 8)));
    }
    b.handlePointerEvent(const PointerUpEvent(pointer: 5, kind: PointerDeviceKind.invertedStylus, position: Offset(350, 344), timeStamp: Duration(seconds: 9, milliseconds: 100)));
    await t.pump();
    expect(find.textContaining('elements 0'), findsOneWidget);
    await t.tap(find.byTooltip('Undo'));
    await t.pump();
    expect(find.textContaining('elements 1'), findsOneWidget);

    // Cancelled erase restores everything.
    b.handlePointerEvent(const PointerDownEvent(pointer: 6, kind: PointerDeviceKind.invertedStylus, position: Offset(350, 280), pressure: 0.3, pressureMin: 0, pressureMax: 1, timeStamp: Duration(seconds: 20)));
    b.handlePointerEvent(const PointerMoveEvent(pointer: 6, kind: PointerDeviceKind.invertedStylus, position: Offset(350, 330), pressure: 0.3, pressureMin: 0, pressureMax: 1, timeStamp: Duration(seconds: 20, milliseconds: 8)));
    b.handlePointerEvent(const PointerCancelEvent(pointer: 6, kind: PointerDeviceKind.invertedStylus, position: Offset(350, 330), timeStamp: Duration(seconds: 20, milliseconds: 16)));
    await t.pump();
    expect(find.textContaining('elements 1'), findsOneWidget);
  });

  testWidgets('export shows sizes for PNG, SVG and the container without throwing', (t) async {
    await open(t);
    penStroke(t, 1, const Offset(300, 300));
    await t.pump();
    await t.runAsync(() async {
      await t.tap(find.byTooltip('Export PNG, SVG and container (sizes shown below)'));
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
    await t.pump();
    expect(find.textContaining('PNG '), findsOneWidget);
    expect(find.textContaining('container '), findsOneWidget);
  });
}

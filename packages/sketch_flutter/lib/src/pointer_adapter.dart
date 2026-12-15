import 'package:flutter/gestures.dart';
import 'package:sketch_engine/sketch_engine.dart' as se;

/// Maps Flutter's pointer kinds to the engine's. Nothing is guessed: an unknown kind stays unknown, a trackpad is a
/// mouse-like pointer (its scroll and pinch arrive as separate pan/zoom events).
se.InputKind inputKindOf(PointerDeviceKind k) => switch (k) {
      PointerDeviceKind.mouse => se.InputKind.mouse,
      PointerDeviceKind.touch => se.InputKind.touch,
      PointerDeviceKind.stylus => se.InputKind.stylus,
      PointerDeviceKind.invertedStylus => se.InputKind.invertedStylus,
      PointerDeviceKind.trackpad => se.InputKind.mouse,
      PointerDeviceKind.unknown => se.InputKind.unknown,
    };

se.PointerPhase pointerPhaseOf(PointerEvent e) {
  if (e is PointerDownEvent) return se.PointerPhase.down;
  if (e is PointerUpEvent) return se.PointerPhase.up;
  if (e is PointerCancelEvent) return se.PointerPhase.cancel;
  return se.PointerPhase.move;
}

/// Wraps a Flutter pointer event without interpreting it: raw pressure and its reported range travel together, so
/// normalization is done once, in the engine, from the values the platform actually gave.
se.PointerSample toPointerSample(PointerEvent e) => se.PointerSample(
      id: e.pointer,
      kind: inputKindOf(e.kind),
      phase: pointerPhaseOf(e),
      x: e.localPosition.dx,
      y: e.localPosition.dy,
      tMicros: e.timeStamp.inMicroseconds,
      buttons: e.buttons,
      rawPressure: e.pressure,
      pressureMin: e.pressureMin,
      pressureMax: e.pressureMax,
      tilt: e.tilt,
      orientation: e.orientation,
      contactRadius: e.radiusMajor > 0 ? e.radiusMajor : null,
    );

import 'package:flutter/gestures.dart';

import '../core/arbitration.dart';
import '../core/sample.dart';

InputKind kindOf(PointerDeviceKind k) => switch (k) {
      PointerDeviceKind.mouse => InputKind.mouse,
      PointerDeviceKind.touch => InputKind.touch,
      PointerDeviceKind.stylus => InputKind.stylus,
      PointerDeviceKind.invertedStylus => InputKind.invertedStylus,
      PointerDeviceKind.trackpad => InputKind.mouse,
      PointerDeviceKind.unknown => InputKind.unknown,
    };

Phase phaseOf(PointerEvent e) {
  if (e is PointerDownEvent) return Phase.down;
  if (e is PointerUpEvent) return Phase.up;
  if (e is PointerCancelEvent) return Phase.cancel;
  return Phase.move;
}

PtrEvent toPtrEvent(PointerEvent e) => PtrEvent(
      e.pointer,
      kindOf(e.kind),
      phaseOf(e),
      e.localPosition.dx,
      e.localPosition.dy,
      e.timeStamp.inMicroseconds,
      buttons: e.buttons,
      contactRadius: e.radiusMajor > 0 ? e.radiusMajor : null,
    );

/// Pressure normalized per the rule in [normalizePressure]. Raw values, the reported range and the
/// result are all kept by the probe so the mapping can be audited on a real device.
double? pressureOf(PointerEvent e) => normalizePressure(e.pressure, e.pressureMin, e.pressureMax, kindOf(e.kind));

StrokeSample sampleOf(PointerEvent e, double docX, double docY) => StrokeSample(
      docX,
      docY,
      e.timeStamp.inMicroseconds,
      pressure: pressureOf(e),
      tilt: _isPen(e) && e.tilt.isFinite ? e.tilt : null,
      azimuth: _isPen(e) && e.orientation.isFinite ? e.orientation : null,
    );

bool _isPen(PointerEvent e) => e.kind == PointerDeviceKind.stylus || e.kind == PointerDeviceKind.invertedStylus;

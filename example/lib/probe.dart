import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';

/// Records what the platform input pipeline really delivers, per pointer kind.
/// Nothing is normalized or rounded here: this is the evidence for the pressure and palm claims.
class KindStats {
  int events = 0;
  int downs = 0;
  int cancels = 0;
  final Set<double> rawPressures = {};
  double? rawMin, rawMax;
  double? reportedMin, reportedMax;
  double? tiltMin, tiltMax, orientMin, orientMax, distMax, radiusMin, radiusMax;
  final Set<int> buttons = {};
  final Set<int> devices = {};
  final List<int> moveDeltasMicros = [];
  int _lastMoveT = -1;
  int _lastPointer = -1;
  int zeroPressureMoves = 0;

  void add(PointerEvent e) {
    events++;
    if (e is PointerDownEvent) downs++;
    if (e is PointerCancelEvent) cancels++;
    if (e is PointerDownEvent || e is PointerMoveEvent || e is PointerUpEvent) {
      rawPressures.add(e.pressure);
      rawMin = rawMin == null ? e.pressure : math.min(rawMin!, e.pressure);
      rawMax = rawMax == null ? e.pressure : math.max(rawMax!, e.pressure);
      if (e is PointerMoveEvent && e.pressure == 0) zeroPressureMoves++;
    }
    reportedMin = e.pressureMin;
    reportedMax = e.pressureMax;
    tiltMin = _mn(tiltMin, e.tilt);
    tiltMax = _mx(tiltMax, e.tilt);
    orientMin = _mn(orientMin, e.orientation);
    orientMax = _mx(orientMax, e.orientation);
    distMax = _mx(distMax, e.distance);
    if (e.radiusMajor > 0) {
      radiusMin = _mn(radiusMin, e.radiusMajor);
      radiusMax = _mx(radiusMax, e.radiusMajor);
    }
    buttons.add(e.buttons);
    devices.add(e.device);
    if (e is PointerMoveEvent) {
      final t = e.timeStamp.inMicroseconds;
      if (_lastPointer == e.pointer && _lastMoveT >= 0 && t > _lastMoveT) moveDeltasMicros.add(t - _lastMoveT);
      _lastMoveT = t;
      _lastPointer = e.pointer;
    }
  }

  static double _mn(double? a, double b) => a == null ? b : math.min(a, b);
  static double _mx(double? a, double b) => a == null ? b : math.max(a, b);

  double? get medianMoveIntervalMicros {
    if (moveDeltasMicros.isEmpty) return null;
    final s = [...moveDeltasMicros]..sort();
    return s[s.length ~/ 2].toDouble();
  }

  Map<String, Object?> toJson() => {
        'events': events,
        'downs': downs,
        'cancels': cancels,
        'distinctRawPressureValues': rawPressures.length,
        'rawPressureMin': rawMin,
        'rawPressureMax': rawMax,
        'reportedRangeMin': reportedMin,
        'reportedRangeMax': reportedMax,
        'zeroPressureMoves': zeroPressureMoves,
        'tiltRange': [tiltMin, tiltMax],
        'orientationRange': [orientMin, orientMax],
        'maxHoverDistance': distMax,
        'contactRadiusRange': [radiusMin, radiusMax],
        'buttonValuesSeen': buttons.toList()..sort(),
        'deviceIds': devices.toList()..sort(),
        'medianMoveIntervalMicros': medianMoveIntervalMicros,
        'moveSamples': moveDeltasMicros.length,
        // The first 40 distinct raw values, sorted, so rounding or quantization is visible in the report.
        'rawPressureSample': (rawPressures.toList()..sort()).take(40).toList(),
      };
}

class InputProbe {
  final Map<PointerDeviceKind, KindStats> byKind = {};

  void add(PointerEvent e) => (byKind[e.kind] ??= KindStats()).add(e);

  String report(Map<String, Object?> environment) => const JsonEncoder.withIndent('  ').convert({
        'environment': environment,
        'byKind': {for (final e in byKind.entries) e.key.name: e.value.toJson()},
      });
}

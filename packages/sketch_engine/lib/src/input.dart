import 'dart:math' as math;

import 'brush.dart';
import 'geometry.dart';
import 'model.dart';
import 'samples.dart';

// The input pipeline is four separate concerns:
//   1. raw platform events            -> [PointerSample]   (adapter in the UI package; nothing interpreted)
//   2. normalization of raw values    -> [normalizePressure], [PointerSample.toStrokeSample]
//   3. pressure response (width)      -> [PressureResponse] in the brush, applied at render time only
//   4. arbitration (who may draw/pan) -> [PointerArbiter] driven by an [ArbitrationConfig]
// Stored samples never contain the result of 3 or 4.

enum PointerPhase { down, move, up, cancel }

/// One platform pointer event, uninterpreted. Screen coordinates; timestamps in microseconds on the platform clock.
class PointerSample {
  const PointerSample({
    required this.id,
    required this.kind,
    required this.phase,
    required this.x,
    required this.y,
    required this.tMicros,
    this.buttons = 0,
    this.rawPressure,
    this.pressureMin,
    this.pressureMax,
    this.tilt,
    this.orientation,
    this.contactRadius,
  });

  final int id;
  final InputKind kind;
  final PointerPhase phase;
  final double x, y;
  final int tMicros;

  /// Bit 1 primary, 2 secondary, 4 middle (Flutter's button constants).
  final int buttons;

  /// As the platform reported them. A device without pressure support leaves these null or reports min == max.
  final double? rawPressure, pressureMin, pressureMax;
  final double? tilt, orientation;

  /// Contact ellipse major radius in logical pixels, when the platform reports it.
  final double? contactRadius;

  double? get pressure => rawPressure == null || pressureMin == null || pressureMax == null ? null : normalizePressure(rawPressure!, pressureMin!, pressureMax!, kind);

  /// The stored sample for this event at document position ([docX], [docY]).
  StrokeSample toStrokeSample(double docX, double docY) {
    final pen = kind == InputKind.stylus || kind == InputKind.invertedStylus;
    return StrokeSample(
      docX,
      docY,
      tMicros,
      pressure: pressure,
      tilt: pen && tilt != null && tilt!.isFinite ? tilt : null,
      azimuth: pen && orientation != null && orientation!.isFinite ? orientation : null,
    );
  }
}

enum ActionType { drawBegin, drawSample, drawEnd, drawCancel, pan, pinch, gestureEnd, contextMenu, ignore }

class InputAction {
  const InputAction(this.type, {this.id = 0, this.x = 0, this.y = 0, this.dx = 0, this.dy = 0, this.scale = 1, this.erase = false, this.interact = false, this.reason = ''});
  final ActionType type;
  final int id;
  final double x, y, dx, dy, scale;
  final bool erase;

  /// On a drawBegin: this is a finger that may select, move and resize objects (see [ArbitrationConfig.touchInteracts]),
  /// not a pointer that draws ink. Its samples and its end arrive as drawSample and drawEnd.
  final bool interact;
  final String reason;

  @override
  String toString() => '${type.name}${reason.isEmpty ? '' : '($reason)'}';
}

/// Rules of the arbiter. **Every value here is a policy choice, not a measurement.** The defaults are the most
/// conservative ones (nothing time- or size-based is enabled). Calibrate them per device class from captured data
/// (see docs/sketch/device-checklist.md) before enabling them in a product.
class ArbitrationConfig {
  const ArbitrationConfig({
    this.ignoreTouchWhilePenDown = true,
    this.palmGraceMicros = 0,
    this.palmRadius,
    this.touchDrawsWhenNoPen = false,
    this.unknownActsAsMouse = true,
    this.cancelTouchWhenPenArrives = true,
    this.touchInteracts = false,
  });

  /// A named starting point that enables the time rule. The 400 ms value is an unvalidated guess; it exists so an
  /// app can try it, and it must be replaced by a value from device measurements.
  const ArbitrationConfig.provisionalGrace() : this(palmGraceMicros: 400000);

  /// Touches that start while a pen is in contact are ignored.
  final bool ignoreTouchWhilePenDown;

  /// Touches that start within this many microseconds after the pen lifted are ignored. 0 disables the rule.
  final int palmGraceMicros;

  /// Touch contacts reporting a major radius at or above this many logical pixels are ignored. Null disables the
  /// rule. Do not set without data from the target device: radius reporting differs between devices.
  final double? palmRadius;

  /// With no pen seen in the session, a single finger draws instead of panning.
  final bool touchDrawsWhenNoPen;

  /// An unidentifiable pointer behaves like a mouse, only when nothing else is active and no pen was seen.
  final bool unknownActsAsMouse;

  /// Touch gestures already in progress are cancelled when a pen touches down.
  final bool cancelTouchWhenPenArrives;

  /// A single finger starts an *interaction* gesture (drawBegin with interact: true) instead of a pan: the editor
  /// decides from what is under the finger whether it selects, moves or resizes an object, or pans the empty canvas. A
  /// second finger turns it into a pinch (the first gesture is cancelled). Fingers never draw ink in this mode. Off by
  /// default; the editor turns it on in whiteboard mode (a mode policy, not a measurement).
  final bool touchInteracts;

  ArbitrationConfig copyWith({
    bool? ignoreTouchWhilePenDown,
    int? palmGraceMicros,
    double? Function()? palmRadius,
    bool? touchDrawsWhenNoPen,
    bool? unknownActsAsMouse,
    bool? cancelTouchWhenPenArrives,
    bool? touchInteracts,
  }) =>
      ArbitrationConfig(
        ignoreTouchWhilePenDown: ignoreTouchWhilePenDown ?? this.ignoreTouchWhilePenDown,
        palmGraceMicros: palmGraceMicros ?? this.palmGraceMicros,
        palmRadius: palmRadius == null ? this.palmRadius : palmRadius(),
        touchDrawsWhenNoPen: touchDrawsWhenNoPen ?? this.touchDrawsWhenNoPen,
        unknownActsAsMouse: unknownActsAsMouse ?? this.unknownActsAsMouse,
        cancelTouchWhenPenArrives: cancelTouchWhenPenArrives ?? this.cancelTouchWhenPenArrives,
        touchInteracts: touchInteracts ?? this.touchInteracts,
      );
}

enum _Role { draw, pan, ignored }

/// Decides what each pointer event means. Pure and deterministic. It does not detect palms: it applies the rules of
/// its [ArbitrationConfig] to the information the platform exposes (kind, buttons, timing, optionally contact size).
class PointerArbiter {
  PointerArbiter([this.config = const ArbitrationConfig()]);

  final ArbitrationConfig config;
  final Map<int, _Role> _roles = {};
  final Map<int, (double, double)> _touchPos = {};
  int? _drawId;
  int? _penId;
  int? _interactId;
  (double, double) _interactPos = (0, 0);
  bool penSeen = false;
  int _lastPenUp = -1 << 60;
  double? _lastDist;

  bool get drawing => _drawId != null;
  bool get penDown => _penId != null;

  List<InputAction> handle(PointerSample e) => switch (e.phase) {
        PointerPhase.down => _down(e),
        PointerPhase.move => _move(e),
        PointerPhase.up => _end(e, false),
        PointerPhase.cancel => _end(e, true),
      };

  List<InputAction> _down(PointerSample e) {
    switch (e.kind) {
      case InputKind.stylus:
      case InputKind.invertedStylus:
        penSeen = true;
        if (_penId != null) return [const InputAction(ActionType.ignore, reason: 'second pen')];
        final out = <InputAction>[];
        if (_touchPos.isNotEmpty && config.cancelTouchWhenPenArrives) {
          out.add(const InputAction(ActionType.gestureEnd, reason: 'pen cancels touch'));
          for (final id in _touchPos.keys) {
            _roles[id] = _Role.ignored;
          }
          _touchPos.clear();
          _lastDist = null;
        }
        if (_drawId != null) {
          out.add(InputAction(ActionType.drawCancel, id: _drawId!, reason: 'pen replaces draw'));
          _roles[_drawId!] = _Role.ignored;
          if (_interactId == _drawId) _interactId = null;
        }
        _penId = e.id;
        _drawId = e.id;
        _roles[e.id] = _Role.draw;
        out.add(InputAction(ActionType.drawBegin, id: e.id, x: e.x, y: e.y, erase: e.kind == InputKind.invertedStylus));
        return out;
      case InputKind.touch:
        if (_penId != null && config.ignoreTouchWhilePenDown) return _ignore(e, 'pen down');
        if (config.palmGraceMicros > 0 && e.tMicros - _lastPenUp < config.palmGraceMicros) return _ignore(e, 'after pen');
        if (config.palmRadius != null && (e.contactRadius ?? 0) >= config.palmRadius!) return _ignore(e, 'large contact');
        if (config.touchDrawsWhenNoPen && !penSeen && _touchPos.isEmpty && _drawId == null) {
          _drawId = e.id;
          _roles[e.id] = _Role.draw;
          return [InputAction(ActionType.drawBegin, id: e.id, x: e.x, y: e.y)];
        }
        if (config.touchInteracts && _touchPos.isEmpty && _drawId == null) {
          _drawId = e.id;
          _interactId = e.id;
          _interactPos = (e.x, e.y);
          _roles[e.id] = _Role.draw;
          return [InputAction(ActionType.drawBegin, id: e.id, x: e.x, y: e.y, interact: true)];
        }
        final out = <InputAction>[];
        if (_interactId != null) {
          // A second finger while the first interacts: both fingers become a pan and pinch, and the first gesture is cancelled.
          final first = _interactId!;
          out.add(InputAction(ActionType.drawCancel, id: first, reason: 'second finger'));
          _touchPos[first] = _interactPos;
          _roles[first] = _Role.pan;
          _drawId = null;
          _interactId = null;
        }
        if (_touchPos.length >= 2) return _ignore(e, 'third finger');
        _touchPos[e.id] = (e.x, e.y);
        _roles[e.id] = _Role.pan;
        _lastDist = _touchPos.length == 2 ? _dist() : null;
        return out;
      case InputKind.mouse:
        if (e.buttons & 4 != 0) {
          _roles[e.id] = _Role.pan;
          _touchPos[e.id] = (e.x, e.y);
          return const [];
        }
        if (e.buttons & 2 != 0) {
          _roles[e.id] = _Role.ignored;
          return [InputAction(ActionType.contextMenu, id: e.id, x: e.x, y: e.y)];
        }
        if (_drawId != null) return _ignore(e, 'already drawing');
        _drawId = e.id;
        _roles[e.id] = _Role.draw;
        return [InputAction(ActionType.drawBegin, id: e.id, x: e.x, y: e.y)];
      case InputKind.unknown:
        if (!config.unknownActsAsMouse || penSeen || _drawId != null || _touchPos.isNotEmpty) return _ignore(e, 'unidentified pointer');
        _drawId = e.id;
        _roles[e.id] = _Role.draw;
        return [InputAction(ActionType.drawBegin, id: e.id, x: e.x, y: e.y)];
    }
  }

  List<InputAction> _ignore(PointerSample e, String why) {
    _roles[e.id] = _Role.ignored;
    return [InputAction(ActionType.ignore, id: e.id, reason: why)];
  }

  double _dist() {
    final p = _touchPos.values.toList();
    return math.sqrt(math.pow(p[0].$1 - p[1].$1, 2) + math.pow(p[0].$2 - p[1].$2, 2));
  }

  List<InputAction> _move(PointerSample e) {
    final role = _roles[e.id];
    if (role == _Role.draw && _drawId == e.id) {
      if (_interactId == e.id) _interactPos = (e.x, e.y);
      return [InputAction(ActionType.drawSample, id: e.id, x: e.x, y: e.y)];
    }
    if (role == _Role.pan && _touchPos.containsKey(e.id)) {
      final old = _touchPos[e.id]!;
      if (_touchPos.length == 1) {
        _touchPos[e.id] = (e.x, e.y);
        return [InputAction(ActionType.pan, dx: e.x - old.$1, dy: e.y - old.$2)];
      }
      final before = _touchPos.values.toList();
      final cx0 = (before[0].$1 + before[1].$1) / 2, cy0 = (before[0].$2 + before[1].$2) / 2;
      _touchPos[e.id] = (e.x, e.y);
      final after = _touchPos.values.toList();
      final cx = (after[0].$1 + after[1].$1) / 2, cy = (after[0].$2 + after[1].$2) / 2;
      final d = _dist();
      final s = (_lastDist != null && _lastDist! > 1e-6) ? d / _lastDist! : 1.0;
      _lastDist = d;
      return [InputAction(ActionType.pinch, x: cx, y: cy, dx: cx - cx0, dy: cy - cy0, scale: s)];
    }
    return const [];
  }

  List<InputAction> _end(PointerSample e, bool cancelled) {
    final role = _roles.remove(e.id);
    if (role == null) return const [];
    if (role == _Role.draw) {
      if (_penId == e.id) {
        _penId = null;
        _lastPenUp = e.tMicros;
      }
      if (_drawId == e.id) _drawId = null;
      if (_interactId == e.id) _interactId = null;
      return [InputAction(cancelled ? ActionType.drawCancel : ActionType.drawEnd, id: e.id, x: e.x, y: e.y, reason: cancelled ? 'cancelled by system' : '')];
    }
    if (role == _Role.pan) {
      _touchPos.remove(e.id);
      _lastDist = null;
      return _touchPos.isEmpty ? [const InputAction(ActionType.gestureEnd)] : const [];
    }
    return const [];
  }
}

/// Collects the samples of one gesture and turns them into an element. Pure: it knows nothing about the view except
/// the function that converts screen coordinates to document coordinates.
///
/// The element's frame origin is the first sample's document position and the stored samples are offsets from it, so
/// the element can be moved by changing only its frame, and the numbers stay small at any distance from the origin.
class StrokeRecorder {
  StrokeRecorder(this.toDocument, {this.id = ''});

  final (double, double) Function(double sx, double sy) toDocument;
  final String id;
  final List<StrokeSample> _docSamples = [];
  InputKind _kind = InputKind.unknown;

  int get length => _docSamples.length;
  bool get isEmpty => _docSamples.isEmpty;

  /// Samples so far, in document coordinates (for drawing the live stroke).
  List<StrokeSample> get documentSamples => List.unmodifiable(_docSamples);

  void add(PointerSample e) {
    _kind = e.kind;
    final (dx, dy) = toDocument(e.x, e.y);
    _docSamples.add(e.toStrokeSample(dx, dy));
  }

  void clear() => _docSamples.clear();

  /// The finished stroke, or null when nothing was recorded.
  InkStrokeElement? build({required String elementId, required BrushConfig brush, required int color, double opacity = 1}) =>
      inkElementFromDocumentSamples(elementId, _docSamples, brush: brush, color: color, opacity: opacity, inputKind: _kind);
}

/// Builds a stroke element from samples in document coordinates. The frame origin is the first sample's position;
/// stored sample coordinates are `document - origin` computed in float64, so `frame + stored` reproduces the document
/// position to within one rounding error of the larger of the two magnitudes (about 1e-10 units at 1e6).
InkStrokeElement? inkElementFromDocumentSamples(String id, List<StrokeSample> doc, {required BrushConfig brush, required int color, double opacity = 1, InputKind inputKind = InputKind.unknown}) {
  if (doc.isEmpty) return null;
  final ox = doc.first.x, oy = doc.first.y;
  final local = [
    for (final s in doc) StrokeSample(s.x - ox, s.y - oy, s.tMicros, pressure: s.pressure, tilt: s.tilt, azimuth: s.azimuth),
  ];
  return InkStrokeElement(id: id, ink: InkData.fromSamples(local), brush: brush, color: color, opacity: opacity, inputKind: inputKind, frame: Frame(ox, oy));
}

import 'dart:math' as math;

import 'sample.dart';

enum Phase { down, move, up, cancel }

/// A platform-neutral pointer event. Screen coordinates, microsecond timestamps.
class PtrEvent {
  const PtrEvent(this.id, this.kind, this.phase, this.x, this.y, this.tMicros, {this.buttons = 0, this.contactRadius});
  final int id;
  final InputKind kind;
  final Phase phase;
  final double x, y;
  final int tMicros;

  /// Bit 1 primary, 2 secondary, 4 middle (Flutter's kPrimaryButton etc.). 0 for touch and pen contact is treated as primary.
  final int buttons;

  /// Contact ellipse major radius in logical pixels when the platform reports it.
  final double? contactRadius;
}

enum ActionType { drawBegin, drawSample, drawEnd, drawCancel, pan, pinch, gestureEnd, contextMenu, ignore }

class Action {
  const Action(this.type, {this.id = 0, this.x = 0, this.y = 0, this.dx = 0, this.dy = 0, this.scale = 1, this.erase = false, this.reason = ''});
  final ActionType type;
  final int id;
  final double x, y, dx, dy, scale;
  final bool erase;
  final String reason;
  @override
  String toString() => '${type.name}${reason.isEmpty ? '' : '($reason)'}';
}

class ArbitrationConfig {
  const ArbitrationConfig({
    this.palmGraceMicros = 400000,
    this.palmRadius,
    this.touchDrawsWhenNoPen = false,
    this.unknownActsAsMouse = true,
  });

  /// Touches that start this long after a pen lifted, or while it is down, are ignored.
  final int palmGraceMicros;

  /// Touch contacts with a reported major radius at or above this many logical pixels are
  /// ignored. null disables the check. The right value is device dependent and must be calibrated.
  final double? palmRadius;

  /// With no pen seen in this session, a single finger draws instead of panning.
  final bool touchDrawsWhenNoPen;

  /// An unidentifiable pointer behaves like a mouse, but only when nothing else is active and no pen was seen.
  final bool unknownActsAsMouse;
}

enum _Role { draw, pan, ignored }

/// Decides what each pointer event means. Pure and deterministic: the same event
/// sequence always gives the same actions. Does not claim to detect palms; it applies
/// the rules below to what the platform reports.
///
/// Rules:
///  1. Pen contact draws (inverted pen erases). It cancels active touch gestures, because a
///     finger or palm already on the screen is then assumed to be a resting hand.
///  2. Touch is ignored while a pen is down, within [ArbitrationConfig.palmGraceMicros] after
///     a pen lifted, and (when configured) when its contact radius is large.
///  3. Otherwise one finger pans, two fingers pan and zoom, further fingers are ignored.
///  4. Mouse: primary draws, middle pans, secondary opens the context menu.
///  5. Unknown kind: acts as a mouse only when nothing else is active and no pen was seen.
class PointerArbiter {
  PointerArbiter([this.config = const ArbitrationConfig()]);

  final ArbitrationConfig config;
  final Map<int, _Role> _roles = {};
  final Map<int, (double, double)> _touchPos = {};
  int? _drawId;
  int? _penId;
  int? _panMouseId;
  bool penSeen = false;
  int _lastPenUp = -1 << 60;
  double? _lastDist;

  bool get drawing => _drawId != null;
  bool get penDown => _penId != null;

  List<Action> handle(PtrEvent e) {
    switch (e.phase) {
      case Phase.down:
        return _down(e);
      case Phase.move:
        return _move(e);
      case Phase.up:
        return _end(e, false);
      case Phase.cancel:
        return _end(e, true);
    }
  }

  List<Action> _down(PtrEvent e) {
    switch (e.kind) {
      case InputKind.stylus:
      case InputKind.invertedStylus:
        penSeen = true;
        final out = <Action>[];
        if (_penId != null) return [const Action(ActionType.ignore, reason: 'second pen')];
        if (_touchPos.isNotEmpty) {
          out.add(const Action(ActionType.gestureEnd, reason: 'pen cancels touch'));
          for (final id in _touchPos.keys) {
            _roles[id] = _Role.ignored;
          }
          _touchPos.clear();
          _lastDist = null;
        }
        if (_drawId != null) out.add(Action(ActionType.drawCancel, id: _drawId!, reason: 'pen replaces draw'));
        _penId = e.id;
        _drawId = e.id;
        _roles[e.id] = _Role.draw;
        out.add(Action(ActionType.drawBegin, id: e.id, x: e.x, y: e.y, erase: e.kind == InputKind.invertedStylus));
        return out;
      case InputKind.touch:
        if (_penId != null) return _ignore(e, 'pen down');
        if (e.tMicros - _lastPenUp < config.palmGraceMicros) return _ignore(e, 'after pen');
        if (config.palmRadius != null && (e.contactRadius ?? 0) >= config.palmRadius!) return _ignore(e, 'large contact');
        if (config.touchDrawsWhenNoPen && !penSeen && _touchPos.isEmpty && _drawId == null) {
          _drawId = e.id;
          _roles[e.id] = _Role.draw;
          return [Action(ActionType.drawBegin, id: e.id, x: e.x, y: e.y)];
        }
        if (_touchPos.length >= 2) return _ignore(e, 'third finger');
        _touchPos[e.id] = (e.x, e.y);
        _roles[e.id] = _Role.pan;
        _lastDist = _touchPos.length == 2 ? _dist() : null;
        return const [];
      case InputKind.mouse:
        if (e.buttons & 4 != 0) {
          _panMouseId = e.id;
          _roles[e.id] = _Role.pan;
          _touchPos[e.id] = (e.x, e.y);
          return const [];
        }
        if (e.buttons & 2 != 0) {
          _roles[e.id] = _Role.ignored;
          return [Action(ActionType.contextMenu, id: e.id, x: e.x, y: e.y)];
        }
        if (_drawId != null) return _ignore(e, 'already drawing');
        _drawId = e.id;
        _roles[e.id] = _Role.draw;
        return [Action(ActionType.drawBegin, id: e.id, x: e.x, y: e.y)];
      case InputKind.unknown:
        if (!config.unknownActsAsMouse || penSeen || _drawId != null || _touchPos.isNotEmpty) {
          return _ignore(e, 'unidentified pointer');
        }
        _drawId = e.id;
        _roles[e.id] = _Role.draw;
        return [Action(ActionType.drawBegin, id: e.id, x: e.x, y: e.y)];
    }
  }

  List<Action> _ignore(PtrEvent e, String why) {
    _roles[e.id] = _Role.ignored;
    return [Action(ActionType.ignore, id: e.id, reason: why)];
  }

  double _dist() {
    final p = _touchPos.values.toList();
    return math.sqrt(math.pow(p[0].$1 - p[1].$1, 2) + math.pow(p[0].$2 - p[1].$2, 2));
  }

  List<Action> _move(PtrEvent e) {
    final role = _roles[e.id];
    if (role == _Role.draw && _drawId == e.id) {
      return [Action(ActionType.drawSample, id: e.id, x: e.x, y: e.y)];
    }
    if (role == _Role.pan && _touchPos.containsKey(e.id)) {
      final old = _touchPos[e.id]!;
      if (_touchPos.length == 1) {
        _touchPos[e.id] = (e.x, e.y);
        return [Action(ActionType.pan, dx: e.x - old.$1, dy: e.y - old.$2)];
      }
      final before = _touchPos.values.toList();
      final cx0 = (before[0].$1 + before[1].$1) / 2, cy0 = (before[0].$2 + before[1].$2) / 2;
      _touchPos[e.id] = (e.x, e.y);
      final after = _touchPos.values.toList();
      final cx = (after[0].$1 + after[1].$1) / 2, cy = (after[0].$2 + after[1].$2) / 2;
      final d = _dist();
      final s = (_lastDist != null && _lastDist! > 1e-6) ? d / _lastDist! : 1.0;
      _lastDist = d;
      return [Action(ActionType.pinch, x: cx, y: cy, dx: cx - cx0, dy: cy - cy0, scale: s)];
    }
    return const [];
  }

  List<Action> _end(PtrEvent e, bool cancelled) {
    final role = _roles.remove(e.id);
    if (role == null) return const [];
    if (role == _Role.draw) {
      final wasPen = _penId == e.id;
      _drawId = null;
      if (wasPen) {
        _penId = null;
        _lastPenUp = e.tMicros;
      }
      return [Action(cancelled ? ActionType.drawCancel : ActionType.drawEnd, id: e.id, x: e.x, y: e.y, reason: cancelled ? 'cancelled by system' : '')];
    }
    if (role == _Role.pan) {
      _touchPos.remove(e.id);
      if (_panMouseId == e.id) _panMouseId = null;
      _lastDist = null;
      if (_touchPos.isEmpty) return [const Action(ActionType.gestureEnd)];
      return const [];
    }
    return const [];
  }
}

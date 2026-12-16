import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:sketch_engine/sketch_engine.dart' as se;

import '../pointer_adapter.dart';
import '../scene_painter.dart';
import '../l10n/sketch_localizations.dart';
import 'editor_controller.dart';
import 'text_edit_overlay.dart';

/// The drawing surface. All pointers go to the controller through the pointer adapter and the arbiter; this widget
/// only routes events, keyboard shortcuts and the mouse wheel, and stacks the three paint layers:
/// committed scene (vector or proxy), selection overlay, live stroke.
class SketchCanvas extends StatefulWidget {
  const SketchCanvas({super.key, required this.controller, this.background = const Color(0xFFFFFFFF), this.autofocus = true});

  final SketchEditorController controller;
  final Color background;
  final bool autofocus;

  @override
  State<SketchCanvas> createState() => _SketchCanvasState();
}

class _SketchCanvasState extends State<SketchCanvas> {
  final _focus = FocusNode(debugLabel: 'SketchCanvas');

  SketchEditorController get c => widget.controller;

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  void _pointer(PointerEvent e) {
    if (e is PointerDownEvent && !_focus.hasFocus) _focus.requestFocus();
    // Read Shift with every event, so pressing or releasing it during a drag takes effect on the next move.
    c.constrain = HardwareKeyboard.instance.isShiftPressed;
    c.additive = _additiveKeys;
    c.handlePointer(toPointerSample(e));
  }

  void _signal(PointerSignalEvent e) {
    if (e is PointerScrollEvent) {
      GestureBinding.instance.pointerSignalResolver.register(e, (event) {
        final s = event as PointerScrollEvent;
        final ctrl = HardwareKeyboard.instance.isControlPressed || HardwareKeyboard.instance.isMetaPressed;
        if (ctrl || s.kind == PointerDeviceKind.mouse) {
          // Mouse wheel and ctrl+trackpad scroll zoom around the pointer.
          final f = s.scrollDelta.dy < 0 ? 1.1 : 1 / 1.1;
          c.zoomAt(s.localPosition.dx, s.localPosition.dy, f);
        } else {
          c.panBy(-s.scrollDelta.dx, -s.scrollDelta.dy);
        }
      });
    } else if (e is PointerScaleEvent) {
      c.zoomAt(e.localPosition.dx, e.localPosition.dy, e.scale);
    }
  }

  void _panZoom(PointerPanZoomUpdateEvent e) {
    // Trackpad two-finger gestures (Windows precision touchpads): pan and pinch.
    c.panBy(e.localPanDelta.dx, e.localPanDelta.dy);
    if (e.scale != 1) c.zoomAt(e.localPosition.dx, e.localPosition.dy, 1 + (e.scale - 1) * 0.1);
  }

  /// Shift, Ctrl or Command: add to the selection instead of replacing it.
  bool get _additiveKeys {
    final k = HardwareKeyboard.instance;
    return k.isShiftPressed || k.isControlPressed || k.isMetaPressed;
  }

  void _toggleBold() {
    final st = c.selectedTextStyle;
    if (st == null) return;
    c.setTextStyle(fontWeight: st.$2 >= 600 ? 400 : 700);
  }

  KeyEventResult _key(FocusNode node, KeyEvent e) {
    final k = HardwareKeyboard.instance;
    c.constrain = k.isShiftPressed;
    c.additive = _additiveKeys;
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
    final mod = k.isControlPressed || k.isMetaPressed;
    final key = e.logicalKey;
    if (c.isEditingText) {
      // The text field gets every key except these; its own undo handles Ctrl+Z while typing.
      if (key == LogicalKeyboardKey.escape || (mod && (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter))) {
        c.commitTextEdit();
        _focus.requestFocus();
        return KeyEventResult.handled;
      }
      if (mod && key == LogicalKeyboardKey.keyB) {
        _toggleBold();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (mod && key == LogicalKeyboardKey.keyB) {
      _toggleBold();
      return KeyEventResult.handled;
    }
    if (!mod && (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter) && c.selection.length == 1) {
      if (c.beginTextEdit(c.selection.single)) return KeyEventResult.handled;
    }
    if (mod && key == LogicalKeyboardKey.keyZ) {
      k.isShiftPressed ? c.redo() : c.undo();
      return KeyEventResult.handled;
    }
    if (mod && key == LogicalKeyboardKey.keyY) {
      c.redo();
      return KeyEventResult.handled;
    }
    if (mod && key == LogicalKeyboardKey.keyA) {
      c.tool = SketchTool.select;
      c.selectAll();
      return KeyEventResult.handled;
    }
    if (mod && key == LogicalKeyboardKey.keyD) {
      c.duplicateSelection();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.bracketRight || key == LogicalKeyboardKey.bracketLeft) {
      final up = key == LogicalKeyboardKey.bracketRight;
      c.zOrder(mod ? (up ? se.ZOrder.toFront : se.ZOrder.toBack) : (up ? se.ZOrder.forward : se.ZOrder.backward));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.delete || key == LogicalKeyboardKey.backspace) {
      c.deleteSelection();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape) {
      c.cancelGesture();
      c.clearSelection();
      return KeyEventResult.handled;
    }
    if (mod) return KeyEventResult.ignored;
    final tool = switch (key) {
      LogicalKeyboardKey.keyP => SketchTool.pen,
      LogicalKeyboardKey.keyE => SketchTool.eraser,
      LogicalKeyboardKey.keyV => SketchTool.select,
      LogicalKeyboardKey.keyH => SketchTool.pan,
      LogicalKeyboardKey.keyT => SketchTool.text,
      LogicalKeyboardKey.keyN => SketchTool.sticky,
      LogicalKeyboardKey.keyF => SketchTool.frame,
      LogicalKeyboardKey.keyC => SketchTool.connector,
      _ => null,
    };
    if (tool != null) {
      c.tool = tool;
      return KeyEventResult.handled;
    }
    final shape = switch (key) {
      LogicalKeyboardKey.keyR => se.ShapeKind.rectangle,
      LogicalKeyboardKey.keyO => se.ShapeKind.ellipse,
      LogicalKeyboardKey.keyL => se.ShapeKind.line,
      LogicalKeyboardKey.keyA => se.ShapeKind.arrow,
      _ => null,
    };
    if (shape != null) {
      c.shape = c.shape.copyWith(kind: shape);
      c.tool = SketchTool.shape;
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.digit0) {
      c.resetZoom();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.digit1) {
      c.fitToContent();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final pr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1;
    final l = SketchLocalizations.of(context);
    // Names the editor gives new content, and image placeholder labels, follow the locale of this widget tree.
    c.localizations = l;
    return Semantics(
      label: l.canvasLabel,
      container: true,
      child: Focus(
        focusNode: _focus,
        autofocus: widget.autofocus,
        onKeyEvent: _key,
        child: LayoutBuilder(builder: (context, constraints) {
          c.setViewport(constraints.biggest, pr);
          return Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: _pointer,
            onPointerMove: _pointer,
            onPointerUp: _pointer,
            onPointerCancel: _pointer,
            onPointerSignal: _signal,
            onPointerPanZoomUpdate: _panZoom,
            child: ClipRect(
              child: Stack(fit: StackFit.expand, children: [
                RepaintBoundary(child: CustomPaint(painter: CommittedLayerPainter(c, background: widget.background))),
                RepaintBoundary(child: CustomPaint(painter: OverlayPainter(c))),
                RepaintBoundary(
                  child: ListenableBuilder(
                    listenable: c,
                    builder: (context, _) => CustomPaint(
                      painter: LiveStrokePainter(
                        samples: () => c.liveSamples,
                        view: () => c.view,
                        brush: () => c.brush.toBrush(c.liveStrokeScale),
                        color: () => c.brush.color,
                        opacity: c.brush.effectiveOpacity,
                        repaint: c.liveTick,
                      ),
                    ),
                  ),
                ),
                TextEditOverlay(controller: c),
              ]),
            ),
          );
        }),
      ),
    );
  }
}

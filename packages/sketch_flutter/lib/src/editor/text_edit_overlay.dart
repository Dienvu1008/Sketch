import 'package:flutter/material.dart';
import 'package:sketch_engine/sketch_engine.dart' as se;

import '../text_layout.dart';
import '../l10n/sketch_localizations.dart';
import 'editor_controller.dart';

/// The text field of an editing session, placed exactly over the edited element's text area: same box, padding,
/// rotation, font, line height and alignment as the renderer (ADR-0012).
///
/// The field's own glyphs are transparent. What the user sees is the scene renderer drawing the preview element, so
/// the text looks the same while typing as after the commit. The field contributes the caret, the selection highlight
/// and keyboard or IME input. Each change goes to [SketchEditorController.updateEditingText]; nothing is committed
/// until the session ends.
class TextEditOverlay extends StatefulWidget {
  const TextEditOverlay({super.key, required this.controller, this.accent = const Color(0xFF3D5AFE)});

  final SketchEditorController controller;
  final Color accent;

  @override
  State<TextEditOverlay> createState() => _TextEditOverlayState();
}

class _TextEditOverlayState extends State<TextEditOverlay> {
  final _text = TextEditingController();
  final _focus = FocusNode(debugLabel: 'SketchTextEdit');
  int _session = -1;

  SketchEditorController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    _text.addListener(_changed);
  }

  @override
  void dispose() {
    _text.removeListener(_changed);
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _changed() {
    if (c.isEditingText && c.editingSession == _session) {
      c.updateEditingText(_text.text);
      c.ensureEditingVisible();
    }
  }

  void _sync() {
    if (!c.isEditingText || c.editingSession == _session) return;
    _session = c.editingSession;
    final s = c.editingText;
    _text.value = TextEditingValue(text: s, selection: TextSelection.collapsed(offset: s.length));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && c.isEditingText) _focus.requestFocus();
    });
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([c, c.overlayTick]),
      builder: (context, _) {
        _sync();
        final e = c.editingElement;
        final run = c.editingRun;
        if (e == null || run == null) return const SizedBox.shrink();
        final v = c.view;
        // Screen <- document <- element local <- text area. Affine.multiply applies its argument first.
        final m = se.Affine(v.scale, 0, 0, v.scale, v.ox, v.oy)
            .multiply(c.committedScene.documentAffine(e.id))
            .multiply(se.Affine.translation(run.dx + run.padding, run.dy + run.padding));
        final style = run.style;
        return Positioned(
          left: 0,
          top: 0,
          child: Transform(
            transform: Matrix4(m.a, m.b, 0, 0, m.c, m.d, 0, 0, 0, 0, 1, 0, m.tx, m.ty, 0, 1),
            child: SizedBox(
              key: const ValueKey('sketch-text-field'),
              width: run.innerWidth,
              // The visible text is drawn by the scene; this names the field for screen readers.
              child: Semantics(
                label: SketchLocalizations.of(context).textEditorLabel,
                // Its own node: otherwise the label merges into the canvas label and the field is not reachable.
                container: true,
                textField: true,
                child: TextField(
                  controller: _text,
                  focusNode: _focus,
                  maxLines: null,
                  keyboardType: TextInputType.multiline,
                  textAlign: sketchTextAlign(style.align),
                  style: sketchTextStyle(style, color: 0x00000000),
                  strutStyle: sketchStrutStyle(style),
                  cursorColor: widget.accent,
                  // The field is scaled with the view; keep the caret about 2 screen pixels wide.
                  cursorWidth: (2 / v.scale).clamp(0.25, 8).toDouble(),
                  decoration: const InputDecoration.collapsed(hintText: null),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

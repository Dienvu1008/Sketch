import 'package:flutter/material.dart';
import 'package:sketch_engine/sketch_engine.dart' as se;

import 'editor_controller.dart';

/// A compact tool bar: tools, brush type, color, width, opacity, undo, redo, delete selection, fit, layers.
/// It only calls the controller; hosts can replace it entirely.
class SketchToolbar extends StatelessWidget {
  const SketchToolbar({super.key, required this.controller, this.palette = defaultPalette, this.vertical = false});

  final SketchEditorController controller;
  final List<int> palette;
  final bool vertical;

  static const defaultPalette = <int>[0xFF1B1B1B, 0xFF5F6368, 0xFFB3261E, 0xFFE8710A, 0xFFF9AB00, 0xFF188038, 0xFF1E5AA8, 0xFF8430CE];

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final c = controller;
        final b = c.brush;
        Widget tool(SketchTool t, IconData icon, String tip, String key) => IconButton(
              key: ValueKey('tool-${t.name}'),
              tooltip: '$tip ($key)',
              isSelected: c.tool == t,
              icon: Icon(icon),
              onPressed: () => c.tool = t,
            );
        final items = <Widget>[
          tool(SketchTool.pen, Icons.edit, 'Pen', 'P'),
          tool(SketchTool.eraser, Icons.auto_fix_normal, 'Stroke eraser', 'E'),
          tool(SketchTool.select, Icons.near_me_outlined, 'Select and move', 'V'),
          tool(SketchTool.pan, Icons.pan_tool_outlined, 'Pan', 'H'),
          const _Gap(),
          PopupMenuButton<se.BrushType>(
            key: const ValueKey('brush-type'),
            tooltip: 'Brush: ${b.type.name}',
            initialValue: b.type,
            icon: Icon(_brushIcon(b.type)),
            onSelected: (v) => c.brush = b.copyWith(type: v),
            itemBuilder: (_) => [for (final t in se.BrushType.values) PopupMenuItem(value: t, child: Row(children: [Icon(_brushIcon(t)), const SizedBox(width: 8), Text(t.name)]))],
          ),
          for (final col in palette)
            InkWell(
              key: ValueKey('color-${col.toRadixString(16)}'),
              onTap: () => c.brush = b.copyWith(color: col),
              child: Padding(
                padding: const EdgeInsets.all(5),
                child: Container(
                  width: 22,
                  height: 22,
                  decoration: BoxDecoration(
                    color: Color(col),
                    shape: BoxShape.circle,
                    border: Border.all(color: b.color == col ? Theme.of(context).colorScheme.primary : Colors.black26, width: b.color == col ? 3 : 1),
                  ),
                ),
              ),
            ),
          const _Gap(),
          _Labeled(
            label: 'Width ${b.width.toStringAsFixed(1)}',
            child: Slider(key: const ValueKey('brush-width'), min: 0.5, max: 40, value: b.width.clamp(0.5, 40), onChanged: (v) => c.brush = b.copyWith(width: v)),
          ),
          _Labeled(
            label: 'Opacity ${(b.opacity * 100).round()} %',
            child: Slider(key: const ValueKey('brush-opacity'), min: 0.05, max: 1, value: b.opacity, onChanged: (v) => c.brush = b.copyWith(opacity: v)),
          ),
          const _Gap(),
          IconButton(key: const ValueKey('undo'), tooltip: 'Undo (Ctrl+Z)', icon: const Icon(Icons.undo), onPressed: c.canUndo ? c.undo : null),
          IconButton(key: const ValueKey('redo'), tooltip: 'Redo (Ctrl+Y)', icon: const Icon(Icons.redo), onPressed: c.canRedo ? c.redo : null),
          IconButton(key: const ValueKey('delete'), tooltip: 'Delete selection (Del)', icon: const Icon(Icons.delete_outline), onPressed: c.selection.isEmpty ? null : c.deleteSelection),
          IconButton(key: const ValueKey('fit'), tooltip: 'Fit to content (1)', icon: const Icon(Icons.fit_screen), onPressed: c.fitToContent),
          IconButton(key: const ValueKey('zoom-100'), tooltip: 'Zoom to 100 % (0)', icon: const Icon(Icons.crop_free), onPressed: c.resetZoom),
          IconButton(key: const ValueKey('layers'), tooltip: 'Layers', icon: const Icon(Icons.layers_outlined), onPressed: () => showLayersSheet(context, c)),
        ];
        return Material(
          elevation: 2,
          child: vertical
              ? SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: items))
              : SingleChildScrollView(scrollDirection: Axis.horizontal, child: Row(children: items)),
        );
      },
    );
  }

  static IconData _brushIcon(se.BrushType t) => switch (t) {
        se.BrushType.pen => Icons.edit,
        se.BrushType.pencil => Icons.create,
        se.BrushType.basic => Icons.brush,
        se.BrushType.highlighter => Icons.border_color,
      };
}

class _Gap extends StatelessWidget {
  const _Gap();
  @override
  Widget build(BuildContext context) => const SizedBox(width: 8, height: 8);
}

class _Labeled extends StatelessWidget {
  const _Labeled({required this.label, required this.child});
  final String label;
  final Widget child;
  @override
  Widget build(BuildContext context) => SizedBox(
        width: 150,
        child: Column(mainAxisSize: MainAxisSize.min, children: [Text(label, style: Theme.of(context).textTheme.labelSmall), SizedBox(height: 30, child: child)]),
      );
}

/// Layer list: choose the active layer, show or hide, lock or unlock, add a layer.
Future<void> showLayersSheet(BuildContext context, SketchEditorController c) => showModalBottomSheet<void>(
      context: context,
      builder: (context) => ListenableBuilder(
        listenable: c,
        builder: (context, _) => SafeArea(
          child: ListView(shrinkWrap: true, children: [
            ListTile(title: const Text('Layers'), trailing: TextButton.icon(key: const ValueKey('add-layer'), onPressed: c.addLayer, icon: const Icon(Icons.add), label: const Text('Add layer'))),
            for (final l in c.scene.layers.reversed)
              ListTile(
                key: ValueKey('layer-${l.id}'),
                selected: l.id == c.activeLayerId,
                leading: Icon(l.id == c.activeLayerId ? Icons.radio_button_checked : Icons.radio_button_unchecked),
                title: Text(l.name),
                subtitle: Text('${l.elementIds.length} elements'),
                onTap: () => c.activeLayerId = l.id,
                trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                  IconButton(tooltip: l.visible ? 'Hide' : 'Show', icon: Icon(l.visible ? Icons.visibility : Icons.visibility_off), onPressed: () => c.setLayerVisible(l.id, !l.visible)),
                  IconButton(tooltip: l.locked ? 'Unlock' : 'Lock', icon: Icon(l.locked ? Icons.lock : Icons.lock_open), onPressed: () => c.setLayerLocked(l.id, !l.locked)),
                ]),
              ),
          ]),
        ),
      ),
    );

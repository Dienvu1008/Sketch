import 'package:flutter/material.dart';
import 'package:sketch_engine/sketch_engine.dart' as se;

import 'editor_controller.dart';

/// A compact tool bar: mode, tools, shapes, text and notes, brush type, color, width, opacity, undo, redo, object
/// commands, fit, layers. It only calls the controller; hosts can replace it entirely.
class SketchToolbar extends StatelessWidget {
  const SketchToolbar({super.key, required this.controller, this.palette = defaultPalette, this.vertical = false, this.onInsertImage});

  final SketchEditorController controller;
  final List<int> palette;
  final bool vertical;

  /// Shown as an Insert image button when set. Picking a file is platform work, so the host does it and then calls
  /// [SketchEditorController.insertImage].
  final VoidCallback? onInsertImage;

  static const defaultPalette = <int>[0xFF1B1B1B, 0xFF5F6368, 0xFFB3261E, 0xFFE8710A, 0xFFF9AB00, 0xFF188038, 0xFF1E5AA8, 0xFF8430CE];

  /// Sticky note colors: readable with dark text.
  static const stickyPalette = <int>[0xFFFFE08A, 0xFFFFC1CC, 0xFFB5E3FF, 0xFFC8F2C2, 0xFFE3D1FF, 0xFFFFFFFF];

  static const fontSizes = <double>[12, 14, 16, 20, 24, 32, 48, 64];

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
        final sh = c.shape;
        final whiteboard = c.mode == EditorMode.whiteboard;
        final hasSel = c.selection.isNotEmpty;
        final textStyle = c.selectedTextStyle;
        final showText = textStyle != null || c.tool == SketchTool.text || c.tool == SketchTool.sticky;
        final connStyle = c.selectedConnectorStyle ?? (c.tool == SketchTool.connector ? c.connectorSettings : null);
        final (fontSize, fontWeight, align) = textStyle ?? (c.textSettings.fontSize, c.textSettings.fontWeight, c.textSettings.align);
        final shapeTool = PopupMenuButton<se.ShapeKind>(
          key: const ValueKey('tool-shape'),
          tooltip: 'Shape: ${_shapeName(sh.kind)} (R, O, L, A)',
          initialValue: sh.kind,
          icon: Icon(_shapeIcon(sh.kind), color: c.tool == SketchTool.shape ? Theme.of(context).colorScheme.primary : null),
          onSelected: (k) {
            c.shape = sh.copyWith(kind: k);
            c.tool = SketchTool.shape;
          },
          itemBuilder: (_) => [
            for (final k in _shapeKinds)
              PopupMenuItem(
                  key: ValueKey('shape-${k.name}'),
                  value: k,
                  child: Row(children: [Icon(_shapeIcon(k)), const SizedBox(width: 8), Flexible(child: Text(_shapeName(k)))])),
          ],
        );
        final tools = <Widget>[
          tool(SketchTool.pen, Icons.edit, 'Pen', 'P'),
          tool(SketchTool.eraser, Icons.auto_fix_normal, 'Stroke eraser', 'E'),
          tool(SketchTool.select, Icons.near_me_outlined, 'Select and transform', 'V'),
          shapeTool,
          tool(SketchTool.text, Icons.text_fields, 'Text', 'T'),
          tool(SketchTool.sticky, Icons.sticky_note_2_outlined, 'Sticky note', 'N'),
          tool(SketchTool.pan, Icons.pan_tool_outlined, 'Pan', 'H'),
          tool(SketchTool.frame, Icons.crop_din, 'Frame', 'F'),
          tool(SketchTool.connector, Icons.polyline_outlined, 'Connector', 'C'),
        ];
        final items = <Widget>[
          IconButton(
            key: const ValueKey('mode'),
            tooltip: whiteboard ? 'Whiteboard mode (switch to Sketch)' : 'Sketch mode (switch to Whiteboard)',
            icon: Icon(whiteboard ? Icons.dashboard_outlined : Icons.gesture),
            onPressed: () => c.mode = whiteboard ? EditorMode.sketch : EditorMode.whiteboard,
          ),
          const _Gap(),
          // Whiteboard puts select, shapes, text and notes first; the data and tools are the same.
          if (whiteboard) ...[tools[2], tools[3], tools[8], tools[4], tools[5], tools[7], tools[0], tools[1], tools[6]] else ...tools,
          if (onInsertImage != null) IconButton(key: const ValueKey('insert-image'), tooltip: 'Insert image', icon: const Icon(Icons.add_photo_alternate_outlined), onPressed: onInsertImage),
          PopupMenuButton<String>(
            key: const ValueKey('frame-menu'),
            tooltip: 'Frames',
            icon: const Icon(Icons.view_quilt_outlined),
            onSelected: (v) => switch (v) {
              'frame' => c.frameSelection(),
              'add' => c.addSelectionToFrame(),
              'remove' => c.removeSelectionFromFrame(),
              'delete' => c.deleteFramesWithContents(),
              _ => null,
            },
            itemBuilder: (_) => [
              PopupMenuItem(key: const ValueKey('frame-selection'), value: 'frame', enabled: c.canFrameSelection, child: const Text('Frame selection')),
              PopupMenuItem(key: const ValueKey('frame-add'), value: 'add', enabled: hasSel, child: const Text('Add to the selected frame')),
              PopupMenuItem(key: const ValueKey('frame-remove'), value: 'remove', enabled: hasSel, child: const Text('Remove from frame')),
              PopupMenuItem(key: const ValueKey('frame-delete-contents'), value: 'delete', enabled: hasSel, child: const Text('Delete frame with contents')),
            ],
          ),
          PopupMenuButton<ShapeFill>(
            key: const ValueKey('shape-fill'),
            tooltip: 'Shape fill: ${sh.fill.name}',
            initialValue: sh.fill,
            icon: Icon(
                switch (sh.fill) { ShapeFill.none => Icons.format_color_reset, ShapeFill.light => Icons.opacity, ShapeFill.solid => Icons.format_color_fill }),
            onSelected: (f) => c.shape = sh.copyWith(fill: f),
            itemBuilder: (_) => [for (final f in ShapeFill.values) PopupMenuItem(key: ValueKey('fill-${f.name}'), value: f, child: Text(f.name))],
          ),
          if (sh.kind == se.ShapeKind.polygon)
            PopupMenuButton<int>(
              key: const ValueKey('polygon-sides'),
              tooltip: 'Polygon sides: ${sh.polygonSides}',
              initialValue: sh.polygonSides,
              icon: Text('${sh.polygonSides}'),
              onSelected: (n) => c.shape = sh.copyWith(polygonSides: n),
              itemBuilder: (_) => [for (var n = 3; n <= 12; n++) PopupMenuItem(key: ValueKey('sides-$n'), value: n, child: Text('$n sides'))],
            ),
          if (connStyle != null) ...[
            const _Gap(),
            PopupMenuButton<se.ConnectorRouting>(
              key: const ValueKey('connector-routing'),
              tooltip: 'Routing: ${connStyle.routing.name}',
              initialValue: connStyle.routing,
              icon: Icon(connStyle.routing == se.ConnectorRouting.straight ? Icons.north_east : Icons.turn_right),
              onSelected: (r) => c.setConnectorStyle(routing: r),
              itemBuilder: (_) => [for (final r in se.ConnectorRouting.values) PopupMenuItem(key: ValueKey('routing-${r.name}'), value: r, child: Text(r.name))],
            ),
            for (final start in [true, false])
              PopupMenuButton<se.ArrowHead>(
                key: ValueKey(start ? 'connector-start-arrow' : 'connector-end-arrow'),
                tooltip: '${start ? 'Start' : 'End'}: ${(start ? connStyle.startArrow : connStyle.endArrow).name}',
                initialValue: start ? connStyle.startArrow : connStyle.endArrow,
                icon: Icon(_arrowIcon(start ? connStyle.startArrow : connStyle.endArrow, start: start)),
                onSelected: (h) => start ? c.setConnectorStyle(startArrow: h) : c.setConnectorStyle(endArrow: h),
                itemBuilder: (_) => [
                  for (final h in se.ArrowHead.values) PopupMenuItem(key: ValueKey('${start ? 'start' : 'end'}-arrow-${h.name}'), value: h, child: Text(h.name))
                ],
              ),
            PopupMenuButton<se.LineDash>(
              key: const ValueKey('connector-dash'),
              tooltip: 'Line: ${connStyle.dash.name}',
              initialValue: connStyle.dash,
              icon: Icon(switch (connStyle.dash) { se.LineDash.solid => Icons.horizontal_rule, se.LineDash.dashed => Icons.more_horiz, se.LineDash.dotted => Icons.more_horiz }),
              onSelected: (d) => c.setConnectorStyle(dash: d),
              itemBuilder: (_) => [for (final d in se.LineDash.values) PopupMenuItem(key: ValueKey('dash-${d.name}'), value: d, child: Text(d.name))],
            ),
            if (c.selectedConnectorStyle != null)
              IconButton(key: const ValueKey('clear-waypoints'), tooltip: 'Remove waypoints', icon: const Icon(Icons.linear_scale), onPressed: c.clearWaypoints),
          ],
          if (showText) ...[
            const _Gap(),
            PopupMenuButton<double>(
              key: const ValueKey('text-size'),
              tooltip: 'Font size: ${_fmt(fontSize)}',
              initialValue: fontSize,
              icon: Text(_fmt(fontSize), key: const ValueKey('text-size-label')),
              onSelected: (s) => c.setTextStyle(fontSize: s),
              itemBuilder: (_) => [for (final s in fontSizes) PopupMenuItem(key: ValueKey('text-size-${_fmt(s)}'), value: s, child: Text(_fmt(s)))],
            ),
            IconButton(
              key: const ValueKey('text-bold'),
              tooltip: 'Bold (Ctrl+B)',
              isSelected: fontWeight >= 600,
              icon: const Icon(Icons.format_bold),
              onPressed: () => c.setTextStyle(fontWeight: fontWeight >= 600 ? 400 : 700),
            ),
            PopupMenuButton<se.TextAlignment>(
              key: const ValueKey('text-align'),
              tooltip: 'Alignment: ${align.name}',
              initialValue: align,
              icon: Icon(_alignIcon(align)),
              onSelected: (a) => c.setTextStyle(align: a),
              itemBuilder: (_) => [
                for (final a in se.TextAlignment.values)
                  PopupMenuItem(
                      key: ValueKey('text-align-${a.name}'),
                      value: a,
                      child: Row(children: [Icon(_alignIcon(a)), const SizedBox(width: 8), Flexible(child: Text(a.name))]))
              ],
            ),
            PopupMenuButton<int>(
              key: const ValueKey('sticky-color'),
              tooltip: 'Sticky note color',
              icon: Icon(Icons.square_rounded, color: Color(c.textSettings.stickyColor)),
              onSelected: c.setStickyColor,
              itemBuilder: (_) => [
                for (final col in stickyPalette)
                  PopupMenuItem(key: ValueKey('sticky-color-${col.toRadixString(16)}'), value: col, child: Icon(Icons.square_rounded, color: Color(col))),
              ],
            ),
          ],
          const _Gap(),
          PopupMenuButton<se.BrushType>(
            key: const ValueKey('brush-type'),
            tooltip: 'Brush: ${b.type.name}',
            initialValue: b.type,
            icon: Icon(_brushIcon(b.type)),
            onSelected: (v) => c.brush = b.copyWith(type: v),
            itemBuilder: (_) => [
              for (final t in se.BrushType.values)
                PopupMenuItem(value: t, child: Row(children: [Icon(_brushIcon(t)), const SizedBox(width: 8), Flexible(child: Text(t.name))]))
            ],
          ),
          for (final col in palette)
            InkWell(
              key: ValueKey('color-${col.toRadixString(16)}'),
              onTap: () {
                c.brush = b.copyWith(color: col);
                // Also the text color of the edited or selected text.
                if (textStyle != null) c.setTextStyle(color: col);
              },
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
            child:
                Slider(key: const ValueKey('brush-width'), min: 0.5, max: 40, value: b.width.clamp(0.5, 40), onChanged: (v) => c.brush = b.copyWith(width: v)),
          ),
          _Labeled(
            label: 'Opacity ${(b.opacity * 100).round()} %',
            child: Slider(key: const ValueKey('brush-opacity'), min: 0.05, max: 1, value: b.opacity, onChanged: (v) => c.brush = b.copyWith(opacity: v)),
          ),
          const _Gap(),
          IconButton(key: const ValueKey('undo'), tooltip: 'Undo (Ctrl+Z)', icon: const Icon(Icons.undo), onPressed: c.canUndo ? c.undo : null),
          IconButton(key: const ValueKey('redo'), tooltip: 'Redo (Ctrl+Y)', icon: const Icon(Icons.redo), onPressed: c.canRedo ? c.redo : null),
          IconButton(
              key: const ValueKey('delete'),
              tooltip: 'Delete selection (Del)',
              icon: const Icon(Icons.delete_outline),
              onPressed: c.selection.isEmpty ? null : c.deleteSelection),
          IconButton(
              key: const ValueKey('duplicate'),
              tooltip: 'Duplicate (Ctrl+D)',
              icon: const Icon(Icons.copy_all_outlined),
              onPressed: hasSel ? c.duplicateSelection : null),
          PopupMenuButton<se.ZOrder>(
            key: const ValueKey('z-order'),
            tooltip: 'Arrange ([ ], Ctrl+[ ])',
            enabled: hasSel,
            icon: const Icon(Icons.flip_to_front),
            onSelected: c.zOrder,
            itemBuilder: (_) => const [
              PopupMenuItem(value: se.ZOrder.toFront, child: Text('Bring to front')),
              PopupMenuItem(value: se.ZOrder.forward, child: Text('Bring forward')),
              PopupMenuItem(value: se.ZOrder.backward, child: Text('Send backward')),
              PopupMenuItem(value: se.ZOrder.toBack, child: Text('Send to back')),
            ],
          ),
          PopupMenuButton<Object>(
            key: const ValueKey('align'),
            tooltip: 'Align and distribute',
            enabled: c.selection.length > 1,
            icon: const Icon(Icons.align_horizontal_left),
            onSelected: (v) => v is se.AlignMode ? c.align(v) : c.distribute(horizontal: v == 'h'),
            itemBuilder: (_) => [
              for (final m in se.AlignMode.values) PopupMenuItem<Object>(key: ValueKey('align-${m.name}'), value: m, child: Text('Align ${m.name}')),
              const PopupMenuDivider(),
              const PopupMenuItem<Object>(key: ValueKey('distribute-h'), value: 'h', child: Text('Distribute horizontally')),
              const PopupMenuItem<Object>(key: ValueKey('distribute-v'), value: 'v', child: Text('Distribute vertically')),
            ],
          ),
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

  static String _fmt(double v) => v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);

  static const _shapeKinds = [
    se.ShapeKind.rectangle,
    se.ShapeKind.roundedRectangle,
    se.ShapeKind.ellipse,
    se.ShapeKind.triangle,
    se.ShapeKind.polygon,
    se.ShapeKind.line,
    se.ShapeKind.arrow
  ];

  static String _shapeName(se.ShapeKind k) => switch (k) {
        se.ShapeKind.rectangle => 'Rectangle',
        se.ShapeKind.roundedRectangle => 'Rounded rectangle',
        se.ShapeKind.ellipse => 'Ellipse',
        se.ShapeKind.triangle => 'Triangle',
        se.ShapeKind.polygon => 'Polygon',
        se.ShapeKind.line => 'Line',
        se.ShapeKind.arrow => 'Arrow',
        se.ShapeKind.freeform => 'Freeform',
      };

  static IconData _shapeIcon(se.ShapeKind k) => switch (k) {
        se.ShapeKind.rectangle => Icons.crop_square,
        se.ShapeKind.roundedRectangle => Icons.rounded_corner,
        se.ShapeKind.ellipse => Icons.circle_outlined,
        se.ShapeKind.triangle => Icons.change_history,
        se.ShapeKind.polygon => Icons.pentagon_outlined,
        se.ShapeKind.line => Icons.horizontal_rule,
        se.ShapeKind.arrow => Icons.arrow_right_alt,
        se.ShapeKind.freeform => Icons.timeline,
      };

  static IconData _arrowIcon(se.ArrowHead h, {required bool start}) => switch (h) {
        se.ArrowHead.none => Icons.remove,
        se.ArrowHead.arrow => start ? Icons.west : Icons.east,
        se.ArrowHead.triangle => start ? Icons.arrow_left : Icons.arrow_right,
      };

  static IconData _alignIcon(se.TextAlignment a) => switch (a) {
        se.TextAlignment.start => Icons.format_align_left,
        se.TextAlignment.center => Icons.format_align_center,
        se.TextAlignment.end => Icons.format_align_right,
      };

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
        child:
            Column(mainAxisSize: MainAxisSize.min, children: [Text(label, style: Theme.of(context).textTheme.labelSmall), SizedBox(height: 30, child: child)]),
      );
}

/// Layer list: choose the active layer, show or hide, lock or unlock, add a layer.
Future<void> showLayersSheet(BuildContext context, SketchEditorController c) => showModalBottomSheet<void>(
      context: context,
      builder: (context) => ListenableBuilder(
        listenable: c,
        builder: (context, _) => SafeArea(
          child: ListView(shrinkWrap: true, children: [
            ListTile(
                title: const Text('Layers'),
                trailing:
                    TextButton.icon(key: const ValueKey('add-layer'), onPressed: c.addLayer, icon: const Icon(Icons.add), label: const Text('Add layer'))),
            for (final l in c.scene.layers.reversed)
              ListTile(
                key: ValueKey('layer-${l.id}'),
                selected: l.id == c.activeLayerId,
                leading: Icon(l.id == c.activeLayerId ? Icons.radio_button_checked : Icons.radio_button_unchecked),
                title: Text(l.name),
                subtitle: Text('${l.elementIds.length} elements'),
                onTap: () => c.activeLayerId = l.id,
                trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                  IconButton(
                      tooltip: l.visible ? 'Hide' : 'Show',
                      icon: Icon(l.visible ? Icons.visibility : Icons.visibility_off),
                      onPressed: () => c.setLayerVisible(l.id, !l.visible)),
                  IconButton(
                      tooltip: l.locked ? 'Unlock' : 'Lock',
                      icon: Icon(l.locked ? Icons.lock : Icons.lock_open),
                      onPressed: () => c.setLayerLocked(l.id, !l.locked)),
                ]),
              ),
          ]),
        ),
      ),
    );

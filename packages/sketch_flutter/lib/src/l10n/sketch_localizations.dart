import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/widgets.dart';
import 'package:sketch_engine/sketch_engine.dart' as se;

import '../editor/editor_controller.dart' show EditorNotice, EditorNoticeCode, SketchTool, ShapeFill;
import '../render_warning.dart';

/// Keyboard shortcuts named in tooltips. A localization decides how each is written (for example "Strg+Z").
enum SketchShortcut { pen, eraser, select, pan, text, sticky, frame, connector, shapes, bold, undo, redo, delete, duplicate, arrange, fitToContent, zoom100 }

/// Why an image element draws a placeholder instead of its picture.
enum ImagePlaceholderReason { missing, damaged, unreadable }

/// Every user-facing string of the Sketch widgets (S5-1a): toolbar and menus, tooltips and shortcuts, the layers sheet,
/// confirmations, errors and status notices, image placeholders, frame and connector messages, and accessibility labels.
///
/// The widgets never contain user text; they ask this contract. [SketchLocalizationsEn] is the English implementation,
/// used by the standalone example and whenever no localization is provided. A host supplies its own implementation
/// (built from its own catalogs) through [SketchLocalizationsDelegate]; extending [SketchLocalizationsEn] and
/// overriding members keeps English for anything not overridden.
///
/// The engine produces no user text: rejected operations, refused imports and asset problems carry typed codes, and the
/// concrete methods at the end of this class ([notice], [rejected], [importRefused]) turn them into text through the
/// abstract members, so a host implements only those members.
abstract class SketchLocalizations {
  const SketchLocalizations();

  /// The localization in [context]; English when none is provided.
  static SketchLocalizations of(BuildContext context) => Localizations.of<SketchLocalizations>(context, SketchLocalizations) ?? const SketchLocalizationsEn();

  // --- tools and modes -------------------------------------------------------------------------------------------
  String toolName(SketchTool tool);
  String shapeKindName(se.ShapeKind kind);
  String get modeWhiteboardTooltip;
  String get modeSketchTooltip;

  /// A tooltip that names a keyboard shortcut, for example "Pen (P)".
  String withShortcut(String label, String shortcut);
  String shortcut(SketchShortcut s);

  /// "Shape: Rectangle".
  String shapeToolTooltip(String kindName);
  String get insertImage;

  // --- frames ------------------------------------------------------------------------------------------------------
  String get framesMenu;
  String get frameSelection;
  String get addToSelectedFrame;
  String get removeFromFrame;
  String get deleteFrameWithContents;

  // --- shapes ------------------------------------------------------------------------------------------------------
  String shapeFillName(ShapeFill fill);
  String shapeFillTooltip(String fillName);
  String polygonSidesTooltip(int sides);

  /// A menu entry: "5 sides".
  String polygonSidesOption(int sides);

  // --- connectors --------------------------------------------------------------------------------------------------
  String routingName(se.ConnectorRouting routing);
  String routingTooltip(String routingName);
  String arrowHeadName(se.ArrowHead head);
  String arrowHeadTooltip({required bool start, required String headName});
  String lineDashName(se.LineDash dash);
  String lineDashTooltip(String dashName);
  String get removeWaypoints;

  // --- text and notes ----------------------------------------------------------------------------------------------
  String fontSizeTooltip(String size);
  String get bold;
  String textAlignName(se.TextAlignment align);
  String textAlignTooltip(String alignName);
  String get stickyNoteColor;

  // --- brush and color ---------------------------------------------------------------------------------------------
  String brushTypeName(se.BrushType type);
  String brushTooltip(String typeName);

  /// Accessibility label of a color swatch; [argb] is the color.
  String colorSwatchLabel(int argb, {required bool selected});
  String brushWidthLabel(double width);
  String brushOpacityLabel(int percent);

  // --- commands ----------------------------------------------------------------------------------------------------
  String get undo;
  String get redo;
  String get deleteSelection;
  String get duplicate;
  String get arrange;
  String zOrderName(se.ZOrder order);
  String get alignAndDistribute;
  String alignModeName(se.AlignMode mode);
  String get distributeHorizontally;
  String get distributeVertically;
  String get fitToContent;
  String get zoom100;
  String get layers;

  // --- layers sheet ------------------------------------------------------------------------------------------------
  String get layersTitle;
  String get addLayer;

  /// "No elements", "1 element", "12 elements".
  String layerElementCount(int count);
  String get hideLayer;
  String get showLayer;
  String get lockLayer;
  String get unlockLayer;

  // --- content defaults (written into documents) -------------------------------------------------------------------
  String get untitledSketch;
  String defaultLayerName(int number);
  String defaultFrameTitle(int number);

  // --- confirmations (for hosts: asked before saving a document whose images cannot be shown; ADR-0013) ------------
  String get lossySaveTitle;

  /// [missing] images have no bytes and [damaged] images have damaged bytes. They are saved as they are (references
  /// and damaged bytes unchanged), so nothing is lost, but they keep showing placeholders.
  String lossySaveMessage({required int missing, required int damaged});
  String get lossySaveConfirm;
  String get cancel;

  // --- errors and status notices -----------------------------------------------------------------------------------
  String get activeLayerMissing;
  String layerLocked(String layerName);
  String layerHidden(String layerName);
  String get selectOneFrame;
  String get elementLocked;

  /// An image shown as a placeholder: [missing] true for missing bytes, false for damaged bytes.
  String imageUnavailable({required bool missing});

  /// [count] connector ends are attached to objects that are missing or cannot take connectors.
  String connectorEndsDangling(int count);

  /// [count] connector style values are unknown to this version.
  String connectorValuesUnknown(int count);

  /// An operation the engine refused ([code]); [details] holds values such as `id`.
  String rejectedMessage(se.RejectionCode code, Map<String, Object?> details);

  /// An image import the engine refused.
  String importRefusedMessage(se.ImportRefusal refusal, Map<String, Object?> details);

  // --- image placeholders and export warnings ----------------------------------------------------------------------
  String imagePlaceholder(ImagePlaceholderReason reason);

  /// An export could not draw image [assetId]; a placeholder was drawn.
  String imageNotExported(String assetId);

  // --- accessibility -----------------------------------------------------------------------------------------------
  String get canvasLabel;
  String get textEditorLabel;

  // --- composed messages (shared logic; implementations provide the members above) ---------------------------------

  /// The text of [n].
  String notice(EditorNotice n) => switch (n.code) {
        EditorNoticeCode.activeLayerMissing => activeLayerMissing,
        EditorNoticeCode.layerLocked => layerLocked('${n.args['layer'] ?? ''}'),
        EditorNoticeCode.layerHidden => layerHidden('${n.args['layer'] ?? ''}'),
        EditorNoticeCode.selectOneFrame => selectOneFrame,
        EditorNoticeCode.elementLocked => elementLocked,
        EditorNoticeCode.imageUnavailable => imageUnavailable(missing: n.args['missing'] == true),
        EditorNoticeCode.connectorEndsDangling => connectorEndsDangling(n.args['count'] as int? ?? 0),
        EditorNoticeCode.connectorValuesUnknown => connectorValuesUnknown(n.args['count'] as int? ?? 0),
        EditorNoticeCode.rejected => rejectedMessage(n.rejection ?? se.RejectionCode.invalidOperation, n.args),
        EditorNoticeCode.importRefused => importRefusedMessage(n.importRefusal ?? se.ImportRefusal.unsupportedType, n.args),
      };

  /// The text of an export warning.
  String renderWarning(SketchRenderWarning w) => switch (w.code) {
        SketchRenderWarningCode.imageUnavailable => imageNotExported(w.assetId),
      };
}

/// English, the standalone example's localization and the fallback for anything a host does not provide.
class SketchLocalizationsEn extends SketchLocalizations {
  const SketchLocalizationsEn();

  @override
  String toolName(SketchTool tool) => switch (tool) {
        SketchTool.pen => 'Pen',
        SketchTool.eraser => 'Stroke eraser',
        SketchTool.select => 'Select and transform',
        SketchTool.pan => 'Pan',
        SketchTool.shape => 'Shape',
        SketchTool.text => 'Text',
        SketchTool.sticky => 'Sticky note',
        SketchTool.frame => 'Frame',
        SketchTool.connector => 'Connector',
      };

  @override
  String shapeKindName(se.ShapeKind kind) => switch (kind) {
        se.ShapeKind.rectangle => 'Rectangle',
        se.ShapeKind.roundedRectangle => 'Rounded rectangle',
        se.ShapeKind.ellipse => 'Ellipse',
        se.ShapeKind.triangle => 'Triangle',
        se.ShapeKind.polygon => 'Polygon',
        se.ShapeKind.line => 'Line',
        se.ShapeKind.arrow => 'Arrow',
        se.ShapeKind.freeform => 'Freeform',
      };

  @override
  String get modeWhiteboardTooltip => 'Whiteboard mode (switch to Sketch)';
  @override
  String get modeSketchTooltip => 'Sketch mode (switch to Whiteboard)';
  @override
  String withShortcut(String label, String shortcut) => '$label ($shortcut)';

  @override
  String shortcut(SketchShortcut s) => switch (s) {
        SketchShortcut.pen => 'P',
        SketchShortcut.eraser => 'E',
        SketchShortcut.select => 'V',
        SketchShortcut.pan => 'H',
        SketchShortcut.text => 'T',
        SketchShortcut.sticky => 'N',
        SketchShortcut.frame => 'F',
        SketchShortcut.connector => 'C',
        SketchShortcut.shapes => 'R, O, L, A',
        SketchShortcut.bold => 'Ctrl+B',
        SketchShortcut.undo => 'Ctrl+Z',
        SketchShortcut.redo => 'Ctrl+Y',
        SketchShortcut.delete => 'Del',
        SketchShortcut.duplicate => 'Ctrl+D',
        SketchShortcut.arrange => '[ ], Ctrl+[ ]',
        SketchShortcut.fitToContent => '1',
        SketchShortcut.zoom100 => '0',
      };

  @override
  String shapeToolTooltip(String kindName) => 'Shape: $kindName';
  @override
  String get insertImage => 'Insert image';
  @override
  String get framesMenu => 'Frames';
  @override
  String get frameSelection => 'Frame selection';
  @override
  String get addToSelectedFrame => 'Add to the selected frame';
  @override
  String get removeFromFrame => 'Remove from frame';
  @override
  String get deleteFrameWithContents => 'Delete frame with contents';

  @override
  String shapeFillName(ShapeFill fill) => switch (fill) { ShapeFill.none => 'No fill', ShapeFill.light => 'Light fill', ShapeFill.solid => 'Solid fill' };
  @override
  String shapeFillTooltip(String fillName) => 'Shape fill: $fillName';
  @override
  String polygonSidesTooltip(int sides) => 'Polygon sides: $sides';
  @override
  String polygonSidesOption(int sides) => '$sides sides';

  @override
  String routingName(se.ConnectorRouting routing) => switch (routing) { se.ConnectorRouting.straight => 'Straight', se.ConnectorRouting.orthogonal => 'Orthogonal' };
  @override
  String routingTooltip(String routingName) => 'Routing: $routingName';
  @override
  String arrowHeadName(se.ArrowHead head) => switch (head) { se.ArrowHead.none => 'None', se.ArrowHead.arrow => 'Arrow', se.ArrowHead.triangle => 'Triangle' };
  @override
  String arrowHeadTooltip({required bool start, required String headName}) => start ? 'Start: $headName' : 'End: $headName';
  @override
  String lineDashName(se.LineDash dash) => switch (dash) { se.LineDash.solid => 'Solid', se.LineDash.dashed => 'Dashed', se.LineDash.dotted => 'Dotted' };
  @override
  String lineDashTooltip(String dashName) => 'Line: $dashName';
  @override
  String get removeWaypoints => 'Remove waypoints';

  @override
  String fontSizeTooltip(String size) => 'Font size: $size';
  @override
  String get bold => 'Bold';
  @override
  String textAlignName(se.TextAlignment align) => switch (align) { se.TextAlignment.start => 'Start', se.TextAlignment.center => 'Center', se.TextAlignment.end => 'End' };
  @override
  String textAlignTooltip(String alignName) => 'Alignment: $alignName';
  @override
  String get stickyNoteColor => 'Sticky note color';

  @override
  String brushTypeName(se.BrushType type) => switch (type) {
        se.BrushType.pen => 'Pen',
        se.BrushType.pencil => 'Pencil',
        se.BrushType.basic => 'Basic',
        se.BrushType.highlighter => 'Highlighter',
      };
  @override
  String brushTooltip(String typeName) => 'Brush: $typeName';
  @override
  String colorSwatchLabel(int argb, {required bool selected}) =>
      'Color #${(argb & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}${selected ? ', selected' : ''}';
  @override
  String brushWidthLabel(double width) => 'Width ${width.toStringAsFixed(1)}';
  @override
  String brushOpacityLabel(int percent) => 'Opacity $percent %';

  @override
  String get undo => 'Undo';
  @override
  String get redo => 'Redo';
  @override
  String get deleteSelection => 'Delete selection';
  @override
  String get duplicate => 'Duplicate';
  @override
  String get arrange => 'Arrange';
  @override
  String zOrderName(se.ZOrder order) => switch (order) {
        se.ZOrder.toFront => 'Bring to front',
        se.ZOrder.forward => 'Bring forward',
        se.ZOrder.backward => 'Send backward',
        se.ZOrder.toBack => 'Send to back',
      };
  @override
  String get alignAndDistribute => 'Align and distribute';
  @override
  String alignModeName(se.AlignMode mode) => switch (mode) {
        se.AlignMode.left => 'Align left',
        se.AlignMode.centerX => 'Align centers horizontally',
        se.AlignMode.right => 'Align right',
        se.AlignMode.top => 'Align top',
        se.AlignMode.middle => 'Align middles vertically',
        se.AlignMode.bottom => 'Align bottom',
      };
  @override
  String get distributeHorizontally => 'Distribute horizontally';
  @override
  String get distributeVertically => 'Distribute vertically';
  @override
  String get fitToContent => 'Fit to content';
  @override
  String get zoom100 => 'Zoom to 100 %';
  @override
  String get layers => 'Layers';

  @override
  String get layersTitle => 'Layers';
  @override
  String get addLayer => 'Add layer';
  @override
  String layerElementCount(int count) => switch (count) { 0 => 'No elements', 1 => '1 element', _ => '$count elements' };
  @override
  String get hideLayer => 'Hide';
  @override
  String get showLayer => 'Show';
  @override
  String get lockLayer => 'Lock';
  @override
  String get unlockLayer => 'Unlock';

  @override
  String get untitledSketch => 'Untitled sketch';
  @override
  String defaultLayerName(int number) => 'Layer $number';
  @override
  String defaultFrameTitle(int number) => 'Frame $number';

  @override
  String get lossySaveTitle => 'Some images cannot be shown';
  @override
  String lossySaveMessage({required int missing, required int damaged}) {
    final parts = [
      if (missing > 0) missing == 1 ? '1 image is missing' : '$missing images are missing',
      if (damaged > 0) damaged == 1 ? '1 image is damaged' : '$damaged images are damaged',
    ];
    return '${parts.join(' and ')}. They are saved as they are (references and damaged bytes are kept unchanged), so nothing is lost, but they will still show placeholders.';
  }

  @override
  String get lossySaveConfirm => 'Save anyway';
  @override
  String get cancel => 'Cancel';

  @override
  String get activeLayerMissing => 'The active layer no longer exists.';
  @override
  String layerLocked(String layerName) => 'Layer "$layerName" is locked. Unlock it or choose another layer to draw.';
  @override
  String layerHidden(String layerName) => 'Layer "$layerName" is hidden. Show it or choose another layer to draw.';
  @override
  String get selectOneFrame => 'Select one frame together with the elements to add to it.';
  @override
  String get elementLocked => 'This element is locked.';
  @override
  String imageUnavailable({required bool missing}) =>
      missing ? 'An image is missing. Its placeholder is kept; nothing was removed.' : 'An image is damaged. Its placeholder is kept; nothing was removed.';
  @override
  String connectorEndsDangling(int count) => count == 1
      ? '1 connector end is attached to an object that is missing or cannot take connectors; it is drawn at its last known position and kept.'
      : '$count connector ends are attached to objects that are missing or cannot take connectors; they are drawn at their last known position and kept.';
  @override
  String connectorValuesUnknown(int count) => count == 1
      ? '1 connector style value is not supported by this version; the default is shown and the original is kept when saving.'
      : '$count connector style values are not supported by this version; the default is shown and the original is kept when saving.';

  @override
  String rejectedMessage(se.RejectionCode code, Map<String, Object?> details) => switch (code) {
        se.RejectionCode.notFound || se.RejectionCode.layerNotFound => 'This item no longer exists.',
        se.RejectionCode.alreadyExists => 'An item with this identity already exists.',
        se.RejectionCode.locked => 'This element is locked.',
        se.RejectionCode.insideGroup => 'This element is inside a group. Ungroup it first.',
        se.RejectionCode.notTopLevel => 'This works only on elements that are not inside a group.',
        se.RejectionCode.connectorsTopLevel => 'Connectors cannot be put inside a group.',
        se.RejectionCode.cannotAttach => 'Connectors can attach to shapes, text, sticky notes and images only.',
        se.RejectionCode.invalidAnchor => 'This point cannot be used to attach a connector.',
        se.RejectionCode.noGeometry => 'This element has no outline to work with.',
        se.RejectionCode.notALine => 'This works only on straight lines and arrows.',
        se.RejectionCode.endpointsCoincide => 'The two ends cannot be at the same point.',
        se.RejectionCode.notFinite => 'This position is outside the canvas.',
        se.RejectionCode.wouldFlip => 'The shape cannot be made smaller than nothing.',
        se.RejectionCode.rotatedNonUniformScale => 'Rotated elements can only be resized proportionally.',
        se.RejectionCode.frameNotRotatable => 'Frames cannot be rotated.',
        se.RejectionCode.notAFrame => 'Choose a frame for this.',
        se.RejectionCode.frameInFrame => 'A frame cannot be put inside another frame.',
        se.RejectionCode.alreadyInFrame => 'This element is already in the frame.',
        se.RejectionCode.notInFrame => 'This element is not in a frame.',
        se.RejectionCode.frameNeedsSize => 'Drag to give the frame a size.',
        se.RejectionCode.nothingSelected => 'Select something first.',
        se.RejectionCode.noExtent => 'The selection has no size.',
        se.RejectionCode.groupNeedsTwo => 'Select at least two elements to group.',
        se.RejectionCode.differentLayers => 'The selected elements are on different layers.',
        se.RejectionCode.notAGroup => 'This is not a group.',
        se.RejectionCode.nothingToDuplicate => 'There is nothing to duplicate.',
        se.RejectionCode.alignNeedsTwo => 'Select at least two elements to align.',
        se.RejectionCode.distributeNeedsThree => 'Select at least three elements to distribute.',
        se.RejectionCode.lastLayer => 'The last layer cannot be removed.',
        se.RejectionCode.invalidOperation => 'This change could not be made.',
      };

  @override
  String importRefusedMessage(se.ImportRefusal refusal, Map<String, Object?> details) => switch (refusal) {
        se.ImportRefusal.tooLarge =>
          'The image is ${_mb(details['bytes'])} MB; the limit is ${_mb(details['limitBytes'], digits: 0)} MB.',
        se.ImportRefusal.unsupportedType => 'This file is not a PNG, JPEG, WebP or GIF image.',
        se.ImportRefusal.unreadableHeader => 'The image could not be read; the file may be damaged.',
        se.ImportRefusal.tooManyPixels =>
          'The image is ${details['width']} x ${details['height']} pixels; the limit is ${details['limitSide']} pixels per side.',
      };

  static String _mb(Object? bytes, {int digits = 1}) => bytes is int ? (bytes / 1048576).toStringAsFixed(digits) : '?';

  @override
  String imagePlaceholder(ImagePlaceholderReason reason) => switch (reason) {
        ImagePlaceholderReason.missing => 'Image missing',
        ImagePlaceholderReason.damaged => 'Image damaged',
        ImagePlaceholderReason.unreadable => 'Image unreadable',
      };
  @override
  String imageNotExported(String assetId) => 'An image could not be drawn ($assetId); a placeholder was drawn instead.';

  @override
  String get canvasLabel => 'Sketch canvas';
  @override
  String get textEditorLabel => 'Text';
}

/// Provides [SketchLocalizations] to the widget tree, as a standard Flutter localizations delegate (add it to
/// `localizationsDelegates`). [english] supports every locale with English; a host passes its own [builder] (for
/// example an adapter over its generated localizations) and the locales it supports.
class SketchLocalizationsDelegate extends LocalizationsDelegate<SketchLocalizations> {
  const SketchLocalizationsDelegate(this.builder, {this.supports});

  /// English for every locale (the standalone example).
  static const SketchLocalizationsDelegate english = SketchLocalizationsDelegate(_english);

  static SketchLocalizations _english(Locale _) => const SketchLocalizationsEn();

  /// The localization for a locale.
  final SketchLocalizations Function(Locale locale) builder;

  /// Which locales [builder] supports; every locale when null.
  final bool Function(Locale locale)? supports;

  @override
  bool isSupported(Locale locale) => supports?.call(locale) ?? true;

  @override
  Future<SketchLocalizations> load(Locale locale) => SynchronousFuture(builder(locale));

  @override
  bool shouldReload(SketchLocalizationsDelegate old) => !identical(old.builder, builder) || !identical(old.supports, supports);
}

/// Kinds of [SketchRenderWarning].
enum SketchRenderWarningCode {
  /// An image element's picture was not available; a placeholder was drawn.
  imageUnavailable,
}

/// Something a render or export could not draw faithfully, as a code a user interface translates
/// (`SketchLocalizations.renderWarning`). [toString] is an English diagnostic for logs.
class SketchRenderWarning {
  const SketchRenderWarning(this.code, {required this.assetId});
  final SketchRenderWarningCode code;

  /// The image asset concerned.
  final String assetId;

  @override
  bool operator ==(Object other) => other is SketchRenderWarning && other.code == code && other.assetId == assetId;

  @override
  int get hashCode => Object.hash(code, assetId);

  @override
  String toString() => switch (code) { SketchRenderWarningCode.imageUnavailable => 'image asset $assetId is not available; a placeholder is drawn' };
}

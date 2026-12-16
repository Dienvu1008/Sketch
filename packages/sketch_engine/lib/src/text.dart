import 'dart:math' as math;

import 'model.dart';

/// The family that the persisted name `default` stands for: the font `sketch_flutter` bundles (ADR-0017). SVG export
/// names it; it is not embedded.
const defaultFontFamilyName = 'Noto Sans';

/// Everything that decides how a piece of text is broken into lines. Persisted style maps onto this; no Flutter types.
class TextStyleSpec {
  const TextStyleSpec({
    this.fontFamily = 'default',
    this.fallbacks = const [],
    this.fontSize = 20,
    this.weight = 400,
    this.italic = false,
    this.lineHeight = 1.25,
    this.align = TextAlignment.start,
  });

  /// `default` means the editor's controlled default font ([defaultFontFamilyName]); other names are platform fonts.
  final String fontFamily;
  final List<String> fallbacks;
  final double fontSize;

  /// CSS-style weight, 100 to 900.
  final int weight;
  final bool italic;

  /// Line box height as a multiple of [fontSize].
  final double lineHeight;
  final TextAlignment align;

  String get cacheKey => '$fontFamily|${fallbacks.join(',')}|$fontSize|$weight|$italic|$lineHeight|${align.name}';
}

/// One laid-out line. Coordinates are relative to the top-left of the text area (inside any padding).
class LaidOutLine {
  const LaidOutLine(this.text, this.left, this.baseline, this.width);

  /// The characters of the line, without the trailing break or the space it was wrapped at.
  final String text;
  final double left, baseline, width;
}

class TextLayoutResult {
  const TextLayoutResult(this.lines, this.width, this.height, {required this.layouterId});
  final List<LaidOutLine> lines;

  /// Width of the widest line and total height of all line boxes.
  final double width, height;

  /// Which layouter produced this (the fidelity contract depends on it).
  final String layouterId;

  bool overflows(double boxHeight) => height > boxHeight + 0.5;
}

/// Breaks text into lines. The Flutter package provides the real one (`FlutterTextLayouter`, built on `TextPainter`);
/// the engine has only [EstimateTextLayouter]. Whoever renders text and whoever exports it should use the same
/// layouter, so line breaks agree.
abstract interface class TextLayouter {
  String get id;
  TextLayoutResult layout(String text, TextStyleSpec style, double maxWidth);
}

/// A deterministic approximation for pure-Dart contexts (tests, headless SVG export without Flutter). Every character
/// is `0.55 x fontSize` wide (`0.6` for bold); it wraps at spaces, breaks words longer than a line, and honors '\n'.
/// It does not know real font metrics, so its line breaks can differ from Flutter's (measured in ADR-0012).
class EstimateTextLayouter implements TextLayouter {
  const EstimateTextLayouter();

  @override
  String get id => 'estimate';

  @override
  TextLayoutResult layout(String text, TextStyleSpec s, double maxWidth) {
    final cw = s.fontSize * (s.weight >= 600 ? 0.6 : 0.55);
    final lh = s.fontSize * s.lineHeight;
    final perLine = math.max(1, (maxWidth / cw).floor());
    final out = <String>[];
    for (final para in text.split('\n')) {
      var line = '';
      for (final word in para.split(' ')) {
        var w = word;
        while (w.length > perLine) {
          if (line.isNotEmpty) {
            out.add(line);
            line = '';
          }
          out.add(w.substring(0, perLine));
          w = w.substring(perLine);
        }
        final candidate = line.isEmpty ? w : '$line $w';
        if (candidate.length <= perLine) {
          line = candidate;
        } else {
          out.add(line);
          line = w;
        }
      }
      out.add(line);
    }
    final lines = <LaidOutLine>[];
    var widest = 0.0;
    for (var i = 0; i < out.length; i++) {
      final w = out[i].length * cw;
      widest = math.max(widest, w);
      final left = switch (s.align) { TextAlignment.start => 0.0, TextAlignment.center => (maxWidth - w) / 2, TextAlignment.end => maxWidth - w };
      // Baseline at 80 % of the font size below the line box top, centred in the line height.
      lines.add(LaidOutLine(out[i], left, i * lh + (lh - s.fontSize) / 2 + s.fontSize * 0.8, w));
    }
    return TextLayoutResult(lines, widest, out.length * lh, layouterId: id);
  }
}

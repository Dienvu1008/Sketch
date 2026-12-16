import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';
import 'package:sketch_engine/sketch_engine.dart' as se;

/// Family name of the bundled default font as Flutter registers it for an app that depends on this package
/// (ADR-0017). The persisted family `default` maps to it.
const bundledFontFamily = 'packages/sketch_flutter/Noto Sans';

/// The Flutter text style for persisted text style [s]. Used by the renderer, the layouter and the editor's text field,
/// so all three measure the same text the same way.
TextStyle sketchTextStyle(se.TextStyleSpec s, {int color = 0xFF000000, double alpha = 1}) {
  final a = ((color >> 24) & 0xFF) / 255.0 * alpha;
  return TextStyle(
    fontFamily: s.fontFamily == 'default' ? bundledFontFamily : s.fontFamily,
    // Characters the font does not map (CJK, emoji) fall back to platform fonts automatically.
    fontFamilyFallback: s.fallbacks.isEmpty ? null : s.fallbacks,
    fontSize: s.fontSize,
    fontWeight: FontWeight.values[((s.weight.clamp(100, 900) ~/ 100) - 1)],
    fontStyle: s.italic ? FontStyle.italic : FontStyle.normal,
    height: s.lineHeight,
    // Even leading: the extra line height is split above and below, matching the estimate's convention.
    leadingDistribution: TextLeadingDistribution.even,
    color: ui.Color.fromARGB((a.clamp(0.0, 1.0) * 255).round(), (color >> 16) & 0xFF, (color >> 8) & 0xFF, color & 0xFF),
  );
}

/// Every line box is exactly `fontSize x lineHeight` tall, whatever fallback font a character needs, so the height of
/// a text is `lines x line height` on every platform (ADR-0012).
StrutStyle sketchStrutStyle(se.TextStyleSpec s) => StrutStyle(
      fontFamily: s.fontFamily == 'default' ? bundledFontFamily : s.fontFamily,
      fontSize: s.fontSize,
      height: s.lineHeight,
      leadingDistribution: TextLeadingDistribution.even,
      forceStrutHeight: true,
    );

TextAlign sketchTextAlign(se.TextAlignment a) => switch (a) {
      se.TextAlignment.start => TextAlign.start,
      se.TextAlignment.center => TextAlign.center,
      se.TextAlignment.end => TextAlign.end,
    };

/// Builds the `TextPainter` the Flutter renderer paints with. The same function is used for layout reports, so the
/// lines given to the SVG exporter are exactly the lines Flutter draws.
TextPainter buildTextPainter(String text, se.TextStyleSpec s, double maxWidth, {int color = 0xFF000000, double alpha = 1}) {
  return TextPainter(
    text: TextSpan(text: text, style: sketchTextStyle(s, color: color, alpha: alpha)),
    strutStyle: sketchStrutStyle(s),
    textAlign: sketchTextAlign(s.align),
    textDirection: TextDirection.ltr,
  )..layout(minWidth: maxWidth, maxWidth: maxWidth);
}

/// Adds the bundled font's license (OFL-1.1, shipped as an asset) to the application's license page. Call once at
/// startup; ADR-0017 requires the license to be distributed with the font.
void registerSketchFontLicenses() {
  LicenseRegistry.addLicense(() async* {
    final text = await rootBundle.loadString('packages/sketch_flutter/assets/fonts/noto_sans/OFL.txt');
    yield LicenseEntryWithLineBreaks(const ['Noto Sans (font, bundled by sketch_flutter)'], text);
  });
}

/// The real layouter: line breaks and positions from Flutter's text engine on this platform with these fonts.
class FlutterTextLayouter implements se.TextLayouter {
  const FlutterTextLayouter();

  @override
  String get id => 'flutter';

  @override
  se.TextLayoutResult layout(String text, se.TextStyleSpec style, double maxWidth) {
    final tp = buildTextPainter(text, style, maxWidth);
    final metrics = tp.computeLineMetrics();
    final lines = <se.LaidOutLine>[];
    var widest = 0.0;
    var offset = 0;
    for (final m in metrics) {
      if (offset >= text.length) {
        // The empty line after a trailing hard break (the caret can sit there).
        lines.add(se.LaidOutLine('', m.left, m.baseline, 0));
        continue;
      }
      final range = tp.getLineBoundary(TextPosition(offset: offset));
      var s = text.substring(range.start, range.end);
      if (s.endsWith('\n')) s = s.substring(0, s.length - 1);
      lines.add(se.LaidOutLine(s.trimRight(), m.left, m.baseline, m.width));
      if (m.width > widest) widest = m.width;
      // Next line starts after this one; skip the hard break if there is one.
      offset = range.end;
      if (offset < text.length && text[offset] == '\n') offset++;
      if (range.end == range.start) offset++;
    }
    final h = tp.height;
    tp.dispose();
    return se.TextLayoutResult(lines, widest, h, layouterId: id);
  }
}

import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:sketch_engine/sketch_engine.dart' as se;

/// Builds the `TextPainter` the Flutter renderer paints with. The same function is used for layout reports, so the
/// lines given to the SVG exporter are exactly the lines Flutter draws.
TextPainter buildTextPainter(String text, se.TextStyleSpec s, double maxWidth, {int color = 0xFF000000, double alpha = 1}) {
  final a = ((color >> 24) & 0xFF) / 255.0 * alpha;
  return TextPainter(
    text: TextSpan(
      text: text,
      style: TextStyle(
        fontFamily: s.fontFamily == 'default' ? null : s.fontFamily,
        fontFamilyFallback: s.fallbacks.isEmpty ? null : s.fallbacks,
        fontSize: s.fontSize,
        fontWeight: FontWeight.values[((s.weight.clamp(100, 900) ~/ 100) - 1)],
        fontStyle: s.italic ? FontStyle.italic : FontStyle.normal,
        height: s.lineHeight,
        // Even leading: the extra line height is split above and below, matching the estimate's convention.
        leadingDistribution: TextLeadingDistribution.even,
        color: ui.Color.fromARGB((a.clamp(0.0, 1.0) * 255).round(), (color >> 16) & 0xFF, (color >> 8) & 0xFF, color & 0xFF),
      ),
    ),
    textAlign: switch (s.align) {
      se.TextAlignment.start => TextAlign.start,
      se.TextAlignment.center => TextAlign.center,
      se.TextAlignment.end => TextAlign.end
    },
    textDirection: TextDirection.ltr,
  )..layout(minWidth: maxWidth, maxWidth: maxWidth);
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

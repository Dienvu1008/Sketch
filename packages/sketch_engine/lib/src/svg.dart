import 'geometry.dart';
import 'model.dart';
import 'outline.dart';
import 'render.dart';

String _n(double v, [int digits = 3]) {
  final s = v.toStringAsFixed(digits);
  if (!s.contains('.')) return s;
  final t = s.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
  return t == '-0' ? '0' : t;
}

String _hex(int argb) => '#${(argb & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';
double _a(int argb) => ((argb >> 24) & 0xFF) / 255.0;
String _esc(String s) => s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;').replaceAll('"', '&quot;');

/// Resolves an asset to a data URI (`data:image/png;base64,...`) so an exported SVG is self-contained.
/// Returning null leaves the image out and adds a warning; nothing is dropped silently.
typedef AssetUriResolver = String? Function(AssetRef asset);

class SvgExport {
  SvgExport(this.svg, this.warnings);
  final String svg;

  /// Things that could not be represented faithfully.
  final List<String> warnings;
}

class _SvgSink implements RenderSink {
  _SvgSink(this.resolver, this.warnings);
  final AssetUriResolver? resolver;
  final List<String> warnings;
  final sb = StringBuffer();
  final _fonts = <String>{};

  @override
  void beginElement(String id, Affine m) {
    sb.write('<g id="${_esc(id)}" transform="matrix(${_n(m.a, 9)} ${_n(m.b, 9)} ${_n(m.c, 9)} ${_n(m.d, 9)} ${_n(m.tx)} ${_n(m.ty)})">');
  }

  @override
  void endElement() => sb.write('</g>');

  @override
  void drawPath(OutlinePath Function() build, {Object? cacheKey, double lod = 0, int? fill, int? stroke, double strokeWidth = 0, double alpha = 1}) {
    final p = build();
    if (p.isEmpty) return;
    sb.write('<path d="${p.toSvgD()}"');
    if (fill != null) {
      sb.write(' fill="${_hex(fill)}"');
      final o = _a(fill) * alpha;
      if (o < 1) sb.write(' fill-opacity="${_n(o)}"');
    } else {
      sb.write(' fill="none"');
    }
    if (stroke != null && strokeWidth > 0) {
      sb.write(' stroke="${_hex(stroke)}" stroke-width="${_n(strokeWidth)}" stroke-linecap="round" stroke-linejoin="round"');
      final o = _a(stroke) * alpha;
      if (o < 1) sb.write(' stroke-opacity="${_n(o)}"');
    }
    sb.write('/>');
  }

  @override
  void drawText(TextRun r) {
    if (r.text.isEmpty) return;
    if (r.fontFamily != 'default') _fonts.add(r.fontFamily);
    final anchor = switch (r.align) { TextAlignment.start => 'start', TextAlignment.center => 'middle', TextAlignment.end => 'end' };
    final x = switch (r.align) { TextAlignment.start => r.dx, TextAlignment.center => r.dx + r.width / 2, TextAlignment.end => r.dx + r.width };
    final lines = r.text.split('\n');
    sb.write('<text x="${_n(x)}" y="${_n(r.dy + r.fontSize)}" font-size="${_n(r.fontSize)}" text-anchor="$anchor" fill="${_hex(r.color)}"');
    if (r.fontFamily != 'default') sb.write(' font-family="${_esc(r.fontFamily)}"');
    if (r.bold) sb.write(' font-weight="bold"');
    if (r.italic) sb.write(' font-style="italic"');
    final o = _a(r.color) * r.alpha;
    if (o < 1) sb.write(' fill-opacity="${_n(o)}"');
    sb.write('>');
    for (var i = 0; i < lines.length; i++) {
      sb.write('<tspan x="${_n(x)}" dy="${i == 0 ? 0 : _n(r.fontSize * 1.2)}">${_esc(lines[i])}</tspan>');
    }
    sb.write('</text>');
  }

  @override
  void drawImage(ImageRun r) {
    final uri = resolver?.call(r.asset);
    if (uri == null) {
      warnings.add('image asset ${r.asset.id} was not embedded: no data was available; a placeholder box is drawn');
      sb.write('<rect width="${_n(r.width)}" height="${_n(r.height)}" fill="#cccccc" fill-opacity="0.5" stroke="#888888"/>');
      return;
    }
    if (r.crop != null) {
      warnings.add('image asset ${r.asset.id} has a crop; the SVG shows the full image scaled into the box');
    }
    sb.write('<image width="${_n(r.width)}" height="${_n(r.height)}" href="${_esc(uri)}"');
    if (r.alpha < 1) sb.write(' opacity="${_n(r.alpha)}"');
    sb.write('/>');
  }
}

/// Writes [scene] (or [region] of it, in document units) as SVG. The same walker and the same outline geometry as the
/// Flutter renderer are used; text is plain SVG text, so line breaks and font metrics can differ from Flutter.
SvgExport exportSvg(
  Scene scene, {
  Rect? region,
  double padding = 16,
  int? background,
  AssetUriResolver? assets,
  RenderOptions options = const RenderOptions(),
}) {
  final b = region ?? scene.contentBounds ?? const Rect(0, 0, 100, 100);
  final r = region == null ? b.inflate(padding) : b;
  final warnings = <String>[];
  final sink = _SvgSink(assets, warnings);
  sink.sb.write('<svg xmlns="http://www.w3.org/2000/svg" viewBox="${_n(r.left)} ${_n(r.top)} ${_n(r.width)} ${_n(r.height)}" width="${_n(r.width)}" height="${_n(r.height)}">');
  if (background != null) {
    sink.sb.write('<rect x="${_n(r.left)}" y="${_n(r.top)}" width="${_n(r.width)}" height="${_n(r.height)}" fill="${_hex(background)}" fill-opacity="${_n(_a(background))}"/>');
  }
  walkScene(scene, sink, options: RenderOptions(viewRect: r, lodTolerance: options.lodTolerance, includeHiddenLayers: options.includeHiddenLayers));
  sink.sb.write('</svg>');
  if (sink._fonts.isNotEmpty) {
    warnings.add('fonts are referenced by name and not embedded: ${(sink._fonts.toList()..sort()).join(', ')}');
  }
  return SvgExport(sink.sb.toString(), warnings);
}

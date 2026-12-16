import 'geometry.dart';
import 'model.dart';
import 'outline.dart';
import 'render.dart';
import 'text.dart';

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
  _SvgSink(this.resolver, this.warnings, this.layouter);
  final TextLayouter layouter;
  var _clipId = 0;
  var _textCount = 0;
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
    final family = r.fontFamily == 'default' ? defaultFontFamilyName : r.fontFamily;
    _fonts.add(family);
    // Line breaks and positions come from the layouter, so a Flutter host that passes its own layouter gets the same
    // lines as its PNG. Each line is placed explicitly; the viewer only draws glyphs.
    _textCount++;
    final layout = layouter.layout(r.text, r.style, r.innerWidth);
    final clip = 'c${_clipId++}';
    sb.write('<clipPath id="$clip"><rect x="${_n(r.dx)}" y="${_n(r.dy)}" width="${_n(r.width)}" height="${_n(r.height)}"/></clipPath>');
    sb.write('<text clip-path="url(#$clip)" font-size="${_n(r.fontSize)}" fill="${_hex(r.color)}" xml:space="preserve"');
    sb.write(' font-family="${_esc([family, ...r.fallbacks, 'sans-serif'].join(', '))}"');
    if (r.weight != 400) sb.write(' font-weight="${r.weight}"');
    if (r.italic) sb.write(' font-style="italic"');
    final o = _a(r.color) * r.alpha;
    if (o < 1) sb.write(' fill-opacity="${_n(o)}"');
    sb.write('>');
    for (final line in layout.lines) {
      sb.write('<tspan x="${_n(r.dx + r.padding + line.left)}" y="${_n(r.dy + r.padding + line.baseline)}">${_esc(line.text)}</tspan>');
    }
    sb.write('</text>');
    if (layout.overflows(r.height - 2 * r.padding)) {
      warnings.add('text "${r.text.length > 24 ? '${r.text.substring(0, 24)}...' : r.text}" does not fit its box and is clipped');
    }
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
  TextLayouter layouter = const EstimateTextLayouter(),
  RenderOptions options = const RenderOptions(),
}) {
  final b = region ?? scene.contentBounds ?? const Rect(0, 0, 100, 100);
  final r = region == null ? b.inflate(padding) : b;
  final warnings = <String>[];
  final sink = _SvgSink(assets, warnings, layouter);
  sink.sb.write('<svg xmlns="http://www.w3.org/2000/svg" viewBox="${_n(r.left)} ${_n(r.top)} ${_n(r.width)} ${_n(r.height)}" width="${_n(r.width)}" height="${_n(r.height)}">');
  if (background != null) {
    sink.sb.write('<rect x="${_n(r.left)}" y="${_n(r.top)}" width="${_n(r.width)}" height="${_n(r.height)}" fill="${_hex(background)}" fill-opacity="${_n(_a(background))}"/>');
  }
  walkScene(scene, sink, options: RenderOptions(viewRect: r, lodTolerance: options.lodTolerance, includeHiddenLayers: options.includeHiddenLayers));
  sink.sb.write('</svg>');
  if (sink._textCount > 0 && layouter.id == 'estimate') {
    warnings.add('text line breaks were estimated without font metrics (no layouter from the renderer was given); they may differ from the PNG');
  }
  if (sink._fonts.isNotEmpty) {
    warnings.add('fonts are referenced by name and not embedded: ${(sink._fonts.toList()..sort()).join(', ')}');
  }
  return SvgExport(sink.sb.toString(), warnings);
}

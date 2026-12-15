import 'outline.dart';
import 'scene.dart';

String _hex(int argb) => '#${(argb & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';
double _alpha(int argb) => ((argb >> 24) & 0xFF) / 255.0;
String _esc(String s) => s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;').replaceAll('"', '&quot;');

String _n(double v) {
  final s = v.toStringAsFixed(3);
  return s.contains('.') ? s.replaceFirst(RegExp(r'\.?0+$'), '') : s;
}

/// Writes the scene as SVG with the same outline geometry the Flutter painter uses.
/// Returns the text plus the list of items that could not be represented. Nothing is dropped silently.
({String svg, List<String> unsupported}) sceneToSvg(
  SpikeScene scene, {
  Bounds? region,
  double padding = 16,
  int? background,
  OutlineOptions options = const OutlineOptions(),
}) {
  final b = region ?? scene.bounds ?? (l: 0.0, t: 0.0, r: 100.0, b: 100.0);
  final l = b.l - padding, t = b.t - padding, w = b.r - b.l + 2 * padding, h = b.b - b.t + 2 * padding;
  final sb = StringBuffer()
    ..write('<svg xmlns="http://www.w3.org/2000/svg" viewBox="${_n(l)} ${_n(t)} ${_n(w)} ${_n(h)}" width="${_n(w)}" height="${_n(h)}">');
  if (background != null) {
    sb.write('<rect x="${_n(l)}" y="${_n(t)}" width="${_n(w)}" height="${_n(h)}" fill="${_hex(background)}" fill-opacity="${_n(_alpha(background))}"/>');
  }
  final unsupported = <String>[];
  for (final item in scene.items) {
    final bb = item.bounds;
    if (bb.r < l || bb.l > l + w || bb.b < t || bb.t > t + h) continue;
    if (item is RectItem) {
      sb.write('<rect id="${_esc(item.id)}" x="${_n(item.x)}" y="${_n(item.y)}" width="${_n(item.w)}" height="${_n(item.h)}" '
          'fill="${_hex(item.fill)}" fill-opacity="${_n(_alpha(item.fill))}" stroke="${_hex(item.stroke)}" stroke-width="${_n(item.strokeWidth)}"/>');
    } else if (item is TextItem) {
      sb.write('<text id="${_esc(item.id)}" x="${_n(item.x)}" y="${_n(item.y + item.fontSize)}" font-size="${_n(item.fontSize)}" fill="${_hex(item.color)}">${_esc(item.text)}</text>');
    } else if (item is InkSceneItem) {
      final stroke = item.stroke;
      final p = buildOutline(stroke.samples, stroke.baseWidth, options);
      sb.write('<path id="${_esc(stroke.id)}" d="${p.toSvgD()}" fill="${_hex(stroke.color)}" fill-opacity="${_n(stroke.opacity)}"/>');
    } else {
      unsupported.add('${item.id}: unknown type ${item.toJson()['type']}');
    }
  }
  sb.write('</svg>');
  return (svg: sb.toString(), unsupported: unsupported);
}

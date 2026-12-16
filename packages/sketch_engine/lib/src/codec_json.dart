import 'dart:convert';
import 'dart:typed_data';

import 'brush.dart';
import 'assets.dart';
import 'connectors.dart';
import 'document.dart';
import 'geometry.dart';
import 'model.dart';
import 'samples.dart';
import 'validate.dart';

/// Decoding failed. [problems] says where and why; nothing was repaired or dropped silently.
class SketchFormatException implements Exception {
  SketchFormatException(this.problems);
  SketchFormatException.single(String path, String code, String message) : problems = [Diagnostic(Severity.error, path, code, message)];
  final List<Diagnostic> problems;

  @override
  String toString() => 'SketchFormatException: ${problems.take(5).join('; ')}${problems.length > 5 ? ' (+${problems.length - 5} more)' : ''}';
}

/// The data was written by a newer format version than this build understands. The host must show it as unreadable
/// and must never save over it.
class UnsupportedFormatVersion implements Exception {
  UnsupportedFormatVersion(this.found, this.supported);
  final int found, supported;

  @override
  String toString() => 'UnsupportedFormatVersion: data is version $found, this build reads up to $supported';
}

/// Upgrades a decoded JSON object from version N to N+1. Registered by version number.
typedef Migration = Map<String, Object?> Function(Map<String, Object?> json);

/// How ink samples are written into an element's JSON, and read back. The default is inline arrays; the binary
/// container swaps in a reference to a sample block.
abstract interface class InkSink {
  Object? encode(InkStrokeElement e);
}

abstract interface class InkSource {
  InkData decode(Map<String, Object?> ink, String path);
}

class _InlineInk implements InkSink, InkSource {
  const _InlineInk();

  @override
  Object? encode(InkStrokeElement e) {
    final d = e.ink;
    return {
      'count': d.length,
      'samples': [
        for (var i = 0; i < d.length; i++) [d.x[i], d.y[i], d.t[i], d.pressureAt(i), _o(d.tilt, i), _o(d.azimuth, i)]
      ],
    };
  }

  static double? _o(Float64List? c, int i) {
    if (c == null) return null;
    final v = c[i];
    return v.isNaN ? null : v;
  }

  @override
  InkData decode(Map<String, Object?> ink, String path) {
    final raw = ink['samples'];
    if (raw is! List<Object?>) throw SketchFormatException.single('$path.samples', 'wrong-type', 'expected an array');
    final n = raw.length;
    final x = Float64List(n), y = Float64List(n);
    final t = Int64List(n);
    Float64List? p, tl, az;
    for (var i = 0; i < n; i++) {
      final s = raw[i];
      if (s is! List<Object?> || s.length != 6) throw SketchFormatException.single('$path.samples[$i]', 'wrong-shape', 'a sample is [x, y, t, pressure, tilt, azimuth]');
      double req(int k, String name) {
        final v = s[k];
        if (v is num && v.toDouble().isFinite) return v.toDouble();
        throw SketchFormatException.single('$path.samples[$i][$k]', 'bad-number', '$name must be a finite number');
      }

      x[i] = req(0, 'x');
      y[i] = req(1, 'y');
      final tv = s[2];
      if (tv is! int) throw SketchFormatException.single('$path.samples[$i][2]', 'bad-number', 't must be an integer');
      t[i] = tv;
      Float64List col(Float64List? c, int k, String name) {
        final v = s[k];
        if (v == null) {
          if (c != null) c[i] = double.nan;
          return c ?? Float64List(0);
        }
        if (v is! num || !v.toDouble().isFinite) throw SketchFormatException.single('$path.samples[$i][$k]', 'bad-number', '$name must be a finite number or null');
        final cc = c ?? (Float64List(n)..fillRange(0, n, double.nan));
        cc[i] = v.toDouble();
        return cc;
      }

      if (s[3] != null || p != null) p = col(p, 3, 'pressure');
      if (s[4] != null || tl != null) tl = col(tl, 4, 'tilt');
      if (s[5] != null || az != null) az = col(az, 5, 'azimuth');
    }
    if (ink['count'] != null && ink['count'] != n) throw SketchFormatException.single('$path.count', 'count-mismatch', 'count ${ink['count']} but ${raw.length} samples');
    return InkData.fromColumns(x: x, y: y, t: t, pressure: p, tilt: tl, azimuth: az);
  }
}

const _inline = _InlineInk();

// ---------------------------------------------------------------------------------------------------------------

class _R {
  _R(this.m, this.path, this.problems);
  final Map<String, Object?> m;
  final String path;
  final List<Diagnostic> problems;
  final Set<String> used = {};

  void _bad(String k, String code, String msg) => problems.add(Diagnostic(Severity.error, '$path.$k', code, msg));

  Object? raw(String k) {
    used.add(k);
    return m[k];
  }

  String str(String k, {String? def}) {
    final v = raw(k);
    if (v is String) return v;
    if (v == null && def != null) return def;
    _bad(k, v == null ? 'missing' : 'wrong-type', v == null ? 'required string' : 'expected a string');
    return def ?? '';
  }

  String? optStr(String k) {
    final v = raw(k);
    if (v == null) return null;
    if (v is String) return v;
    _bad(k, 'wrong-type', 'expected a string');
    return null;
  }

  double dbl(String k, {double? def}) {
    final v = raw(k);
    if (v is num && v.toDouble().isFinite) return v.toDouble();
    if (v == null && def != null) return def;
    _bad(k, v == null ? 'missing' : 'wrong-type', 'expected a finite number');
    return def ?? 0;
  }

  double? optDbl(String k) {
    final v = raw(k);
    if (v == null) return null;
    if (v is num && v.toDouble().isFinite) return v.toDouble();
    _bad(k, 'wrong-type', 'expected a finite number or null');
    return null;
  }

  int integer(String k, {int? def}) {
    final v = raw(k);
    if (v is int) return v;
    if (v == null && def != null) return def;
    _bad(k, v == null ? 'missing' : 'wrong-type', 'expected an integer');
    return def ?? 0;
  }

  int? optInt(String k) {
    final v = raw(k);
    if (v == null) return null;
    if (v is int) return v;
    _bad(k, 'wrong-type', 'expected an integer or null');
    return null;
  }

  bool boolean(String k, {bool def = false}) {
    final v = raw(k);
    if (v is bool) return v;
    if (v == null) return def;
    _bad(k, 'wrong-type', 'expected a boolean');
    return def;
  }

  T enumOf<T extends Enum>(String k, List<T> values, T def) {
    final v = raw(k);
    if (v == null) return def;
    for (final e in values) {
      if (e.name == v) return e;
    }
    _bad(k, 'unknown-value', 'unknown value "$v"; expected one of ${values.map((e) => e.name).join(', ')}');
    return def;
  }

  List<Object?> list(String k, {bool required = true}) {
    final v = raw(k);
    if (v is List<Object?>) return v;
    if (v != null || required) _bad(k, v == null ? 'missing' : 'wrong-type', 'expected an array');
    return const [];
  }

  Map<String, Object?>? obj(String k, {bool required = false}) {
    final v = raw(k);
    if (v is Map<String, Object?>) return v;
    if (v != null || required) _bad(k, v == null ? 'missing' : 'wrong-type', 'expected an object');
    return null;
  }

  Map<String, Object?> rest() => {for (final e in m.entries) if (!used.contains(e.key)) e.key: e.value};
}

Object? _num(double v) => v; // doubles stay doubles (Dart prints the shortest text that parses back exactly)

/// Brush configurations shared between strokes. A stroke refers to a table entry by index; the only per-stroke
/// override is `width` (every other field must match the table entry's style, otherwise the stroke gets its own entry).
class _StyleTable {
  final List<Map<String, Object?>> table = [];
  final Map<String, int> _index = {};

  (int, Map<String, Object?>) refFor(BrushConfig b) {
    final full = b.toJson();
    final key = jsonEncode(Map<String, Object?>.of(full)..remove('width'));
    final known = _index[key];
    if (known == null) {
      _index[key] = table.length;
      table.add(full);
      return (table.length - 1, const {});
    }
    return (known, full['width'] == table[known]['width'] ? const {} : {'width': full['width']});
  }
}

/// Features a reader must understand to load a document correctly, beyond the format version. A document that lists
/// a feature this build does not know is refused with [UnsupportedFeature] rather than loaded partially.
const Set<String> knownRequiredFeatures = <String>{};

class UnsupportedFeature implements Exception {
  UnsupportedFeature(this.features);
  final List<String> features;

  @override
  String toString() => 'UnsupportedFeature: the document requires ${features.join(', ')}, which this build does not support';
}

Map<String, Object?> _elementJson(Element e, InkSink ink, _StyleTable styles) {
  final m = <String, Object?>{
    'id': e.id,
    'type': e.type,
    'frame': [e.frame.x, e.frame.y, e.frame.rotation],
    'locked': e.locked,
  };
  if (e.name != null) m['name'] = e.name;
  if (e.refs.isNotEmpty) m['refs'] = [for (final r in e.refs) {'type': r.type, 'id': r.id}];
  switch (e) {
    case InkStrokeElement():
      m['ink'] = ink.encode(e);
      final (brushIndex, brushOverride) = styles.refFor(e.brush);
      m['brush'] = brushIndex;
      if (brushOverride.isNotEmpty) m['brushOverride'] = brushOverride;
      m['color'] = e.color;
      m['opacity'] = _num(e.opacity);
      m['scale'] = [e.scaleX, e.scaleY];
      m['input'] = e.inputKind.name;
    case ShapeElement():
      m['kind'] = e.kind.name;
      if (e.usesPoints) {
        m['points'] = e.points;
      } else {
        m['size'] = [e.width, e.height];
      }
      m['cornerRadius'] = e.cornerRadius;
      m['fill'] = e.fill;
      m['stroke'] = e.stroke;
      m['strokeWidth'] = e.strokeWidth;
      m['opacity'] = e.opacity;
    case TextElement():
      m['text'] = e.text;
      m['font'] = e.fontFamily;
      m['fontSize'] = e.fontSize;
      m['color'] = e.color;
      m['align'] = e.align.name;
      m['size'] = [e.width, e.height];
      m['background'] = e.background;
      m['weight'] = e.fontWeight;
      m['italic'] = e.italic;
      m['lineHeight'] = e.lineHeight;
      m['padding'] = e.padding;
      m['autoHeight'] = e.autoHeight;
      m['opacity'] = e.opacity;
    case StickyNoteElement():
      m['text'] = e.text;
      m['title'] = e.title;
      m['color'] = e.color;
      m['textColor'] = e.textColor;
      m['size'] = [e.width, e.height];
      m['font'] = e.fontFamily;
      m['fontSize'] = e.fontSize;
      m['weight'] = e.fontWeight;
      m['align'] = e.align.name;
      m['lineHeight'] = e.lineHeight;
      m['padding'] = e.padding;
      m['tags'] = e.tags;
    case ImageElement():
      m['asset'] = {
        'id': e.asset.id,
        'mime': e.asset.mimeType,
        'pixelSize': [e.asset.pixelWidth, e.asset.pixelHeight],
        if (e.asset.sha256 != null) 'sha256': e.asset.sha256,
        if (e.asset.byteLength > 0) 'byteLength': e.asset.byteLength,
      };
      m['size'] = [e.width, e.height];
      m['crop'] = e.crop == null ? null : [e.crop!.left, e.crop!.top, e.crop!.right, e.crop!.bottom];
      m['opacity'] = e.opacity;
    case FrameElement():
      m['title'] = e.title;
      m['size'] = [e.width, e.height];
      m['background'] = e.background;
      m['borderColor'] = e.borderColor;
      m['members'] = e.memberIds;
    case GroupElement():
      m['children'] = e.childIds;
    case ConnectorElement():
      Map<String, Object?> end(ConnectorEnd x) => switch (x) {
            FreeEnd() => {'point': [x.x, x.y]},
            AttachedEnd() => {'element': x.elementId, 'anchor': [x.u, x.v], 'at': [x.atX, x.atY]},
          };
      m['start'] = end(e.start);
      m['end'] = end(e.end);
      m['routing'] = e.routing.name;
      m['waypoints'] = e.waypoints;
      // A preserved unknown value is only present while the property still has its default (see copyWith).
      m['startArrow'] = e.preserved['startArrow'] ?? e.startArrow.name;
      m['endArrow'] = e.preserved['endArrow'] ?? e.endArrow.name;
      m['stroke'] = e.stroke;
      m['strokeWidth'] = e.strokeWidth;
      m['dash'] = e.preserved['dash'] ?? e.dash.name;
      m['opacity'] = e.opacity;
      final l = e.label;
      if (l != null) {
        m['label'] = {'text': l.text, 't': l.t, 'fontSize': l.fontSize, 'color': l.color, for (final x in l.extra.entries) x.key: x.value};
      }
  }
  for (final x in e.extra.entries) {
    m.putIfAbsent(x.key, () => x.value);
  }
  return m;
}

/// Everything except the samples: the document structure as a JSON-compatible map with a fixed member order.
/// [ink] decides how stroke samples appear.
/// [assetStorage] says where an asset's bytes are: an SKCH writer returns `{'block': i}`; the default says the bytes are
/// not in this JSON (`{'storage': 'external'}`, with the host key if there is one). Image bytes never enter the JSON.
Map<String, Object?> documentToJson(SketchDocument d, {InkSink ink = _inline, Map<String, Object?> Function(StoredAsset a)? assetStorage}) {
  final scene = d.scene;
  final order = <String>[];
  void visit(String id) {
    order.add(id);
    final e = scene.elements[id];
    if (e is GroupElement) {
      for (final c in e.childIds) {
        visit(c);
      }
    }
  }

  for (final l in scene.layers) {
    for (final id in l.elementIds) {
      visit(id);
    }
  }
  // Unreachable elements (invalid scene) are still written, in id order, so nothing is lost silently.
  final listed = order.toSet();
  for (final id in (scene.elements.keys.where((k) => !listed.contains(k)).toList()..sort())) {
    order.add(id);
  }
  final styles = _StyleTable();
  final elementsJson = [for (final id in order) _elementJson(scene.elements[id]!, ink, styles)];
  final m = <String, Object?>{
    'format': 'sketch',
    'formatVersion': SketchDocument.currentFormatVersion,
    'requires': <String>[],
    'id': d.id,
    'title': d.title,
    'description': d.description,
    'createdAt': d.createdAt.toUtc().toIso8601String(),
    'updatedAt': d.updatedAt.toUtc().toIso8601String(),
    'settings': {'background': d.settings.background.name, 'backgroundColor': d.settings.backgroundColor, 'gridSize': d.settings.gridSize},
    'metadata': d.metadata,
    'layers': [
      for (final l in scene.layers)
        {
          'id': l.id,
          'name': l.name,
          'visible': l.visible,
          'locked': l.locked,
          'opacity': l.opacity,
          'elements': l.elementIds,
          for (final x in l.extra.entries) x.key: x.value,
        }
    ],
    'brushes': styles.table,
    'elements': elementsJson,
    if (!d.assets.isEmpty)
      'assets': [
        for (final a in (d.assets.all.toList()..sort((x, y) => x.ref.id.compareTo(y.ref.id))))
          {
            'id': a.ref.id,
            'mime': a.ref.mimeType,
            'pixelSize': [a.ref.pixelWidth, a.ref.pixelHeight],
            'byteLength': a.ref.byteLength,
            if (a.ref.sha256 != null) 'sha256': a.ref.sha256,
            if (a.status != AssetStatus.ok) 'status': a.status.name,
            if (a.problem != null && a.status != AssetStatus.ok) 'problem': a.problem,
            ...(assetStorage ?? _externalStorage)(a),
          }
      ],
  };
  for (final x in d.extra.entries) {
    m.putIfAbsent(x.key, () => x.value);
  }
  return m;
}

Map<String, Object?> _externalStorage(StoredAsset a) => {'storage': 'external', if (a.hostKey != null) 'hostKey': a.hostKey};

/// Bytes of an embedded asset block, or null when the block is absent or unreadable (with the reason).
typedef AssetBlockReader = (Uint8List?, String?) Function(int block);

/// Canonical JSON text. Deterministic: member order is fixed, elements follow z-order, numbers use the shortest text
/// that parses back to the identical double. Meant for debugging and interchange; see the binary container for storage.
String encodeDocumentJson(SketchDocument d, {bool pretty = false}) {
  final json = documentToJson(d);
  return pretty ? const JsonEncoder.withIndent('  ').convert(json) : jsonEncode(json);
}

/// Decodes and validates. Throws [UnsupportedFormatVersion] for newer data and [SketchFormatException] for malformed
/// or invalid data (all problems, not just the first).
SketchDocument decodeDocumentJson(String text, {Map<int, Migration> migrations = const {}, SceneLimits limits = const SceneLimits()}) {
  final Object? root;
  try {
    root = jsonDecode(text);
  } on FormatException catch (e) {
    throw SketchFormatException.single(r'$', 'bad-json', e.message);
  }
  if (root is! Map<String, Object?>) throw SketchFormatException.single(r'$', 'wrong-type', 'expected a JSON object');
  return documentFromJson(root, migrations: migrations, limits: limits);
}

SketchDocument documentFromJson(Map<String, Object?> root,
    {Map<int, Migration> migrations = const {}, SceneLimits limits = const SceneLimits(), InkSource ink = _inline, AssetBlockReader? assetBlocks, AssetSource? assetSource}) {
  var json = root;
  final v = json['formatVersion'];
  if (json['format'] != 'sketch') throw SketchFormatException.single(r'$.format', 'not-sketch', 'not a sketch document');
  if (v is! int) throw SketchFormatException.single(r'$.formatVersion', 'missing', 'formatVersion must be an integer');
  if (v > SketchDocument.currentFormatVersion) throw UnsupportedFormatVersion(v, SketchDocument.currentFormatVersion);
  var cur = v;
  while (cur < SketchDocument.currentFormatVersion) {
    final mig = migrations[cur];
    if (mig == null) throw SketchFormatException.single(r'$.formatVersion', 'no-migration', 'no migration from version $cur');
    json = mig(json);
    cur++;
  }

  final requiresRaw = json['requires'];
  if (requiresRaw is List<Object?>) {
    final unknown = [for (final f in requiresRaw) if (f is String && !knownRequiredFeatures.contains(f)) f];
    if (unknown.isNotEmpty) throw UnsupportedFeature(unknown);
  }
  final problems = <Diagnostic>[];
  final r = _R(json, r'$', problems);
  r.list('requires', required: false);
  final brushTable = <Map<String, Object?>>[];
  for (final b in r.list('brushes', required: false)) {
    if (b is Map<String, Object?>) {
      brushTable.add(b);
    } else {
      problems.add(Diagnostic(Severity.error, r'$.brushes', 'wrong-type', 'a brush table entry is an object'));
    }
  }
  r.str('format');
  r.integer('formatVersion');
  final id = r.str('id');
  final title = r.str('title', def: '');
  final description = r.str('description', def: '');
  DateTime date(String k) {
    final s = r.str(k);
    final d = DateTime.tryParse(s);
    if (d == null) {
      problems.add(Diagnostic(Severity.error, '\$.$k', 'bad-date', 'not an ISO-8601 date: "$s"'));
      return DateTime.fromMicrosecondsSinceEpoch(0, isUtc: true);
    }
    return d.toUtc();
  }

  final created = date('createdAt'), updated = date('updatedAt');
  final sObj = r.obj('settings', required: true);
  var settings = const CanvasSettings();
  if (sObj != null) {
    final sr = _R(sObj, r'$.settings', problems);
    settings = CanvasSettings(
      background: sr.enumOf('background', BackgroundKind.values, BackgroundKind.plain),
      backgroundColor: sr.integer('backgroundColor', def: 0xFFFFFFFF),
      gridSize: sr.dbl('gridSize', def: 32),
    );
  }
  final metadata = r.obj('metadata') ?? const <String, Object?>{};

  final layers = <Layer>[];
  final layerList = r.list('layers');
  for (var i = 0; i < layerList.length; i++) {
    final lm = layerList[i];
    if (lm is! Map<String, Object?>) {
      problems.add(Diagnostic(Severity.error, '\$.layers[$i]', 'wrong-type', 'expected an object'));
      continue;
    }
    final lr = _R(lm, '\$.layers[$i]', problems);
    final ids = <String>[];
    final raw = lr.list('elements');
    for (var k = 0; k < raw.length; k++) {
      if (raw[k] is String) {
        ids.add(raw[k]! as String);
      } else {
        problems.add(Diagnostic(Severity.error, '\$.layers[$i].elements[$k]', 'wrong-type', 'expected an element id string'));
      }
    }
    layers.add(Layer(
      id: lr.str('id'),
      name: lr.str('name', def: 'Layer'),
      visible: lr.boolean('visible', def: true),
      locked: lr.boolean('locked'),
      opacity: lr.dbl('opacity', def: 1),
      elementIds: ids,
      extra: lr.rest(),
    ));
  }

  final elements = <String, Element>{};
  final elList = r.list('elements');
  for (var i = 0; i < elList.length; i++) {
    final em = elList[i];
    if (em is! Map<String, Object?>) {
      problems.add(Diagnostic(Severity.error, '\$.elements[$i]', 'wrong-type', 'expected an object'));
      continue;
    }
    final e = _elementFromJson(em, '\$.elements[$i]', problems, ink, brushTable);
    if (e == null) continue;
    if (elements.containsKey(e.id)) {
      problems.add(Diagnostic(Severity.error, '\$.elements[$i].id', 'duplicate-id', 'element id ${e.id} appears twice'));
      continue;
    }
    elements[e.id] = e;
  }
  final assets = _readAssets(r.list('assets', required: false), problems, assetBlocks, assetSource);
  final extra = r.rest();
  if (problems.any((p) => p.isError)) throw SketchFormatException(problems);

  // Attached connector ends are re-resolved from the current geometry; the stored positions are only a fallback.
  final scene = Connectors.resolveAll(Scene(layers: layers, elements: elements));
  final diags = validateScene(scene, limits: limits);
  if (diags.any((d) => d.isError)) throw SketchFormatException(diags);
  return SketchDocument(id: id, title: title, description: description, createdAt: created, updatedAt: updated, settings: settings, scene: scene, metadata: metadata, extra: extra, assets: assets);
}

/// Reads the asset manifest. Every entry is kept: bytes that check out are ok, others are damaged (kept as found) or
/// missing. References without a manifest entry are reported by [assetDiagnostics]. A bad manifest entry is an error only
/// when its id or type cannot be read at all.
AssetStore _readAssets(List<Object?> list, List<Diagnostic> problems, AssetBlockReader? blocks, AssetSource? source) {
  final map = <String, StoredAsset>{};
  for (var i = 0; i < list.length; i++) {
    final m = list[i];
    final path = '\$.assets[$i]';
    if (m is! Map<String, Object?>) {
      problems.add(Diagnostic(Severity.error, path, 'wrong-type', 'expected an object'));
      continue;
    }
    final ar = _R(m, path, problems);
    final ps = ar.list('pixelSize');
    final ref = AssetRef(ar.str('id'), ar.str('mime'), ps.isNotEmpty && ps[0] is int ? ps[0]! as int : 0, ps.length > 1 && ps[1] is int ? ps[1]! as int : 0,
        sha256: ar.optStr('sha256'), byteLength: ar.integer('byteLength', def: 0));
    ar.optStr('status');
    ar.optStr('problem');
    final hostKey = ar.optStr('hostKey');
    final storage = ar.optStr('storage');
    final block = ar.optInt('block');
    ar.rest();
    StoredAsset a;
    if (block != null && blocks != null) {
      final (bytes, why) = blocks(block);
      a = bytes == null
          ? StoredAsset(ref, null, AssetStatus.missing, problem: why ?? 'asset block $block is unreadable', problemCode: AssetProblemCodes.blockUnreadable)
          : verifyAsset(ref, bytes);
      if (bytes != null && why != null) a = StoredAsset(ref, bytes, AssetStatus.damaged, problem: why, problemCode: AssetProblemCodes.blockUnreadable);
    } else if (source != null) {
      a = verifyAsset(ref, source.bytesFor(ref, hostKey: hostKey), hostKey: hostKey);
    } else {
      a = StoredAsset(ref, null, AssetStatus.missing, problem: switch (storage) {
            'none' => 'no bytes were available when the document was saved',
            'embedded' => 'asset blocks are not available in this format (JSON)',
            _ => 'the bytes are stored outside this document',
          },
          problemCode: switch (storage) {
            'none' => AssetProblemCodes.notSaved,
            'embedded' => AssetProblemCodes.notEmbedded,
            _ => AssetProblemCodes.external,
          },
          hostKey: hostKey);
    }
    if (map.containsKey(ref.id)) {
      problems.add(Diagnostic(Severity.warning, '$path.id', 'duplicate-asset', 'asset ${ref.id} is listed twice; the first entry is used'));
      continue;
    }
    map[ref.id] = a;
  }
  return AssetStore(map);
}

Element? _elementFromJson(Map<String, Object?> m, String path, List<Diagnostic> problems, InkSource ink, List<Map<String, Object?>> brushTable) {
  final r = _R(m, path, problems);
  final type = r.str('type');
  final id = r.str('id');
  final fr = r.list('frame');
  var frame = Frame.origin;
  if (fr.length == 3 && fr.every((v) => v is num && v.toDouble().isFinite)) {
    frame = Frame((fr[0]! as num).toDouble(), (fr[1]! as num).toDouble(), (fr[2]! as num).toDouble());
  } else {
    problems.add(Diagnostic(Severity.error, '$path.frame', 'wrong-shape', 'frame is [x, y, rotation] with finite numbers'));
  }
  final locked = r.boolean('locked');
  final name = r.optStr('name');
  final refs = <ResourceRef>[];
  for (final x in r.list('refs', required: false)) {
    if (x is Map<String, Object?> && x['type'] is String && x['id'] is String) {
      refs.add(ResourceRef(x['type']! as String, x['id']! as String));
    } else {
      problems.add(Diagnostic(Severity.error, '$path.refs', 'wrong-shape', 'a reference is {type, id}'));
    }
  }

  (double, double) size() {
    final s = r.list('size');
    if (s.length == 2 && s.every((v) => v is num && v.toDouble().isFinite)) return ((s[0]! as num).toDouble(), (s[1]! as num).toDouble());
    problems.add(Diagnostic(Severity.error, '$path.size', 'wrong-shape', 'size is [width, height] with finite numbers'));
    return (1, 1);
  }

  final Element result;
  switch (type) {
    case 'ink':
      final inkJson = r.obj('ink', required: true);
      InkData data = InkData.fromSamples(const []);
      if (inkJson != null) {
        try {
          data = ink.decode(inkJson, '$path.ink');
        } on SketchFormatException catch (e) {
          problems.addAll(e.problems);
        } on ArgumentError catch (e) {
          problems.add(Diagnostic(Severity.error, '$path.ink', 'bad-samples', '${e.message}'));
        }
      }
      final bv = r.raw('brush');
      final over = r.obj('brushOverride');
      Map<String, Object?>? bj;
      if (bv is int) {
        if (bv < 0 || bv >= brushTable.length) {
          problems.add(Diagnostic(Severity.error, '$path.brush', 'bad-reference', 'brush index $bv is outside the table of ${brushTable.length} entries'));
        } else {
          bj = {...brushTable[bv], ...?over};
        }
      } else if (bv is Map<String, Object?>) {
        bj = bv;
      } else {
        problems.add(Diagnostic(Severity.error, '$path.brush', bv == null ? 'missing' : 'wrong-type', 'expected a brush table index or a brush object'));
      }
      var brush = const BrushConfig();
      if (bj != null) {
        try {
          brush = BrushConfig.fromJson(bj);
        } catch (e) {
          problems.add(Diagnostic(Severity.error, '$path.brush', 'bad-brush', 'invalid brush configuration: $e'));
        }
      }
      final sc = r.list('scale');
      var sx = 1.0, sy = 1.0;
      if (sc.length == 2 && sc.every((v) => v is num && v.toDouble().isFinite)) {
        sx = (sc[0]! as num).toDouble();
        sy = (sc[1]! as num).toDouble();
      } else {
        problems.add(Diagnostic(Severity.error, '$path.scale', 'wrong-shape', 'scale is [x, y]'));
      }
      result = InkStrokeElement(
        id: id,
        ink: data,
        brush: brush,
        color: r.integer('color'),
        opacity: r.dbl('opacity', def: 1),
        scaleX: sx,
        scaleY: sy,
        inputKind: r.enumOf('input', InputKind.values, InputKind.unknown),
        frame: frame,
        locked: locked,
        name: name,
        refs: refs,
        extra: const {},
      );
    case 'shape':
      final kind = r.enumOf('kind', ShapeKind.values, ShapeKind.rectangle);
      final uses = kind == ShapeKind.polygon || kind == ShapeKind.line || kind == ShapeKind.arrow || kind == ShapeKind.freeform;
      var w = 100.0, h = 100.0;
      var pts = <double>[];
      if (uses) {
        final raw = r.list('points');
        for (var i = 0; i < raw.length; i++) {
          final v = raw[i];
          if (v is num && v.toDouble().isFinite) {
            pts.add(v.toDouble());
          } else {
            problems.add(Diagnostic(Severity.error, '$path.points[$i]', 'bad-number', 'expected a finite number'));
            pts = [];
            break;
          }
        }
      } else {
        (w, h) = size();
      }
      result = ShapeElement(
        id: id,
        kind: kind,
        width: w,
        height: h,
        cornerRadius: r.dbl('cornerRadius', def: 12),
        points: pts,
        fill: r.optInt('fill'),
        stroke: r.optInt('stroke'),
        strokeWidth: r.dbl('strokeWidth', def: 2),
        opacity: r.dbl('opacity', def: 1),
        frame: frame,
        locked: locked,
        name: name,
        refs: refs,
      );
    case 'text':
      final (w, h) = size();
      result = TextElement(
        id: id,
        text: r.str('text'),
        fontFamily: r.str('font', def: 'default'),
        fontSize: r.dbl('fontSize', def: 20),
        color: r.integer('color'),
        align: r.enumOf('align', TextAlignment.values, TextAlignment.start),
        width: w,
        height: h,
        background: r.optInt('background'),
        // Revision 1 files before S4-2 stored a bold flag instead of a weight.
        fontWeight: r.optInt('weight') ?? (r.boolean('bold') ? 700 : 400),
        italic: r.boolean('italic'),
        lineHeight: r.dbl('lineHeight', def: 1.25),
        padding: r.dbl('padding', def: 0),
        autoHeight: r.boolean('autoHeight'),
        opacity: r.dbl('opacity', def: 1),
        frame: frame,
        locked: locked,
        name: name,
        refs: refs,
      );
    case 'sticky':
      final (w, h) = size();
      final tags = <String>[];
      for (final t in r.list('tags', required: false)) {
        if (t is String) {
          tags.add(t);
        } else {
          problems.add(Diagnostic(Severity.error, '$path.tags', 'wrong-type', 'tags are strings'));
        }
      }
      result = StickyNoteElement(
        id: id,
        text: r.str('text'),
        title: r.optStr('title'),
        color: r.integer('color'),
        textColor: r.integer('textColor'),
        width: w,
        height: h,
        fontFamily: r.str('font', def: 'default'),
        fontSize: r.dbl('fontSize', def: 16),
        fontWeight: r.optInt('weight') ?? 400,
        align: r.enumOf('align', TextAlignment.values, TextAlignment.start),
        lineHeight: r.dbl('lineHeight', def: 1.3),
        padding: r.dbl('padding', def: 12),
        tags: tags,
        frame: frame,
        locked: locked,
        name: name,
        refs: refs,
      );
    case 'image':
      final (w, h) = size();
      final a = r.obj('asset', required: true);
      var asset = const AssetRef('', '', 0, 0);
      if (a != null) {
        final ar = _R(a, '$path.asset', problems);
        final ps = ar.list('pixelSize');
        asset = AssetRef(ar.str('id'), ar.str('mime'), ps.isNotEmpty && ps[0] is int ? ps[0]! as int : 0, ps.length > 1 && ps[1] is int ? ps[1]! as int : 0,
            sha256: ar.optStr('sha256'), byteLength: ar.integer('byteLength', def: 0));
      }
      Rect? crop;
      final c = r.raw('crop');
      if (c is List<Object?> && c.length == 4 && c.every((v) => v is num)) {
        crop = Rect((c[0]! as num).toDouble(), (c[1]! as num).toDouble(), (c[2]! as num).toDouble(), (c[3]! as num).toDouble());
      } else if (c != null) {
        problems.add(Diagnostic(Severity.error, '$path.crop', 'wrong-shape', 'crop is [left, top, right, bottom] or null'));
      }
      result = ImageElement(id: id, asset: asset, width: w, height: h, crop: crop, opacity: r.dbl('opacity', def: 1), frame: frame, locked: locked, name: name, refs: refs);
    case 'frame':
      final (w, h) = size();
      final members = <String>[];
      for (final x in r.list('members', required: false)) {
        if (x is String) {
          members.add(x);
        } else {
          problems.add(Diagnostic(Severity.error, '$path.members', 'wrong-type', 'members are element id strings'));
        }
      }
      result = FrameElement(
          id: id, title: r.str('title', def: ''), width: w, height: h, background: r.optInt('background'), borderColor: r.integer('borderColor', def: 0xFF8A8A8A), memberIds: members, frame: frame, locked: locked, name: name, refs: refs);
    case 'group':
      final ids = <String>[];
      for (final c in r.list('children')) {
        if (c is String) {
          ids.add(c);
        } else {
          problems.add(Diagnostic(Severity.error, '$path.children', 'wrong-type', 'children are element id strings'));
        }
      }
      result = GroupElement(id: id, childIds: ids, frame: frame, locked: locked, name: name, refs: refs);
    case 'connector':
      result = _connectorFromJson(r, path, problems, id: id, frame: frame, locked: locked, name: name, refs: refs);
    default:
      problems.add(Diagnostic(Severity.error, '$path.type', 'unknown-type', 'unknown element type "$type"'));
      return null;
  }
  // Keep unknown members so a newer revision's additions survive a round trip.
  final extra = r.rest();
  if (extra.isEmpty) return result;
  return switch (result) {
    InkStrokeElement() => InkStrokeElement(id: result.id, ink: result.ink, brush: result.brush, color: result.color, opacity: result.opacity, scaleX: result.scaleX, scaleY: result.scaleY, inputKind: result.inputKind, frame: result.frame, locked: result.locked, name: result.name, refs: result.refs, extra: extra),
    ShapeElement() => ShapeElement(id: result.id, kind: result.kind, width: result.width, height: result.height, cornerRadius: result.cornerRadius, points: result.points, fill: result.fill, stroke: result.stroke, strokeWidth: result.strokeWidth, opacity: result.opacity, frame: result.frame, locked: result.locked, name: result.name, refs: result.refs, extra: extra),
    TextElement() => result.copyWith(extra: extra),
    StickyNoteElement() => result.copyWith(extra: extra),
    ImageElement() => result.copyWith(extra: extra),
    FrameElement() => result.copyWith(extra: extra),
    GroupElement() => GroupElement(id: result.id, childIds: result.childIds, frame: result.frame, locked: result.locked, name: result.name, refs: result.refs, extra: extra),
    ConnectorElement() => result.copyWith(extra: extra),
  };
}

/// Reads a connector (ADR-0015). Unknown-value policy:
/// - Presentation values (arrowheads, dash) this build does not know: the documented default is used, and the original
///   value is kept in [ConnectorElement.preserved] for saving; [Connectors.diagnostics] reports it as a warning.
/// - Structure and meaning (routing, the form of an end, an anchor): never substituted. An unknown routing or an end
///   with members this build does not know is an error, so the document is refused rather than saved back changed.
ConnectorElement _connectorFromJson(_R r, String path, List<Diagnostic> problems,
    {required String id, required Frame frame, required bool locked, required String? name, required List<ResourceRef> refs}) {
  (double, double)? pair(_R er, String k) {
    final l = er.list(k);
    if (l.length == 2 && l.every((v) => v is num && v.toDouble().isFinite)) return ((l[0]! as num).toDouble(), (l[1]! as num).toDouble());
    problems.add(Diagnostic(Severity.error, '${er.path}.$k', 'wrong-shape', '$k is [x, y] with finite numbers'));
    return null;
  }

  ConnectorEnd end(String k) {
    final o = r.obj(k, required: true);
    if (o == null) return const FreeEnd(0, 0);
    final er = _R(o, '$path.$k', problems);
    ConnectorEnd result = const FreeEnd(0, 0);
    if (o.containsKey('element')) {
      final target = er.str('element');
      final a = pair(er, 'anchor') ?? (0.5, 0.0);
      final at = pair(er, 'at') ?? (0.0, 0.0);
      result = AttachedEnd(target, a.$1, a.$2, at.$1, at.$2);
    } else if (o.containsKey('point')) {
      final p = pair(er, 'point') ?? (0.0, 0.0);
      result = FreeEnd(p.$1, p.$2);
    } else {
      problems.add(Diagnostic(Severity.error, '$path.$k', 'unsupported-endpoint', 'an end is {element, anchor, at} or {point}; this form is not supported by this version'));
      return result;
    }
    final unknown = er.rest();
    if (unknown.isNotEmpty) {
      problems.add(Diagnostic(Severity.error, '$path.$k', 'unsupported-endpoint', 'the end has members this version does not support (${unknown.keys.join(', ')}); it is not loaded rather than saved back without them'));
    }
    return result;
  }

  final start = end('start'), finish = end('end');
  final rv = r.raw('routing');
  var routing = ConnectorRouting.straight;
  if (rv != null) {
    final known = ConnectorRouting.values.where((x) => x.name == rv);
    if (known.isNotEmpty) {
      routing = known.first;
    } else {
      problems.add(Diagnostic(Severity.error, '$path.routing', 'unsupported-routing', 'routing "$rv" is not supported by this version'));
    }
  }
  final wps = <double>[];
  for (final (i, v) in r.list('waypoints', required: false).indexed) {
    if (v is num && v.toDouble().isFinite) {
      wps.add(v.toDouble());
    } else {
      problems.add(Diagnostic(Severity.error, '$path.waypoints[$i]', 'bad-number', 'expected a finite number'));
    }
  }
  final preserved = <String, Object?>{};
  T presentation<T extends Enum>(String k, List<T> values, T def) {
    final v = r.raw(k);
    if (v == null) return def;
    for (final x in values) {
      if (x.name == v) return x;
    }
    preserved[k] = v;
    return def;
  }

  final startArrow = presentation('startArrow', ArrowHead.values, ArrowHead.none);
  final endArrow = presentation('endArrow', ArrowHead.values, ArrowHead.none);
  final dash = presentation('dash', LineDash.values, LineDash.solid);
  ConnectorLabel? label;
  final lo = r.obj('label');
  if (lo != null) {
    final lr = _R(lo, '$path.label', problems);
    label = ConnectorLabel(text: lr.str('text'), t: lr.dbl('t', def: 0.5), fontSize: lr.dbl('fontSize', def: 14), color: lr.integer('color', def: 0xFF1B1B1B), extra: lr.rest());
  }
  return ConnectorElement(
    id: id,
    start: start,
    end: finish,
    routing: routing,
    waypoints: wps,
    startArrow: startArrow,
    endArrow: endArrow,
    stroke: r.integer('stroke', def: 0xFF1B1B1B),
    strokeWidth: r.dbl('strokeWidth', def: 2),
    dash: dash,
    opacity: r.dbl('opacity', def: 1),
    label: label,
    preserved: preserved,
    frame: frame,
    locked: locked,
    name: name,
    refs: refs,
  );
}

import 'dart:convert';
import 'dart:typed_data';

import 'assets.dart';
import 'codec_json.dart';
import 'document.dart';
import 'model.dart';
import 'samples.dart';
import 'validate.dart';

// =================================================================================================================
// Sample block ("SSB", version 1): one stroke's raw samples, lossless.
//
//   u8   block version (1)
//   u8   flags: bits 0-1 pressure mode, 2-3 tilt mode, 4-5 azimuth mode (0 absent, 1 all present, 2 sparse); 6-7 = 0
//   varint count n
//   n x float64 LE   x          (IEEE-754 binary64, bit-exact)
//   n x float64 LE   y
//   zigzag varint    t[0]; then n-1 zigzag varints t[i] - t[i-1]      (int64, exact)
//   for pressure, tilt, azimuth, each by its mode:
//        1: n x float64 LE
//        2: ceil(n/8) bytes presence bitmap (bit i of byte i/8, LSB first), then one float64 per set bit
//
// Columns, not interleaved records, so a general-purpose compressor sees similar bytes together.
// =================================================================================================================

const int sampleBlockVersion = 1;

void _putVarint(BytesBuilder b, int u) {
  while ((u & ~0x7F) != 0) {
    b.addByte((u & 0x7F) | 0x80);
    u >>>= 7;
  }
  b.addByte(u);
}

int _zig(int v) => (v << 1) ^ (v >> 63);
int _unzig(int u) => (u >>> 1) ^ -(u & 1);

class _Cursor {
  _Cursor(this.bytes, this.pos, this.end, this.path);
  final Uint8List bytes;
  int pos;
  final int end;
  final String path;

  Never fail(String code, String msg) => throw SketchFormatException.single(path, code, msg);

  void need(int n, String what) {
    if (n < 0 || end - pos < n) fail('truncated', 'need $n more bytes for $what but only ${end - pos} remain');
  }

  int u8(String what) {
    need(1, what);
    return bytes[pos++];
  }

  int varint(String what) {
    var shift = 0, result = 0;
    for (var i = 0; i < 10; i++) {
      final b = u8(what);
      result |= (b & 0x7F) << shift;
      if (b & 0x80 == 0) return result;
      shift += 7;
    }
    fail('bad-varint', 'varint for $what is longer than 10 bytes');
  }
}

/// Encodes one stroke's samples. The result is deterministic.
Uint8List encodeSampleBlock(InkData d) {
  final n = d.length;
  int mode(Float64List? c) {
    if (c == null) return 0;
    var present = 0;
    for (var i = 0; i < n; i++) {
      if (!c[i].isNaN) present++;
    }
    return present == 0 ? 0 : (present == n ? 1 : 2);
  }

  final modes = [mode(d.pressure), mode(d.tilt), mode(d.azimuth)];
  final head = BytesBuilder();
  head.addByte(sampleBlockVersion);
  head.addByte(modes[0] | (modes[1] << 2) | (modes[2] << 4));
  _putVarint(head, n);
  final tsb = BytesBuilder();
  if (n > 0) {
    _putVarint(tsb, _zig(d.t[0]));
    for (var i = 1; i < n; i++) {
      _putVarint(tsb, _zig(d.t[i] - d.t[i - 1]));
    }
  }
  final ts = tsb.takeBytes();

  var total = head.length + n * 16 + ts.length;
  final cols = [d.pressure, d.tilt, d.azimuth];
  final present = [0, 0, 0];
  for (var k = 0; k < 3; k++) {
    if (modes[k] == 1) total += n * 8;
    if (modes[k] == 2) {
      var c = 0;
      for (var i = 0; i < n; i++) {
        if (!cols[k]![i].isNaN) c++;
      }
      present[k] = c;
      total += (n + 7) ~/ 8 + c * 8;
    }
  }
  final out = Uint8List(total);
  final bd = ByteData.sublistView(out);
  var o = 0;
  final hb = head.takeBytes();
  out.setRange(0, hb.length, hb);
  o = hb.length;
  for (var i = 0; i < n; i++) {
    bd.setFloat64(o, d.x[i], Endian.little);
    o += 8;
  }
  for (var i = 0; i < n; i++) {
    bd.setFloat64(o, d.y[i], Endian.little);
    o += 8;
  }
  out.setRange(o, o + ts.length, ts);
  o += ts.length;
  for (var k = 0; k < 3; k++) {
    final c = cols[k];
    if (modes[k] == 1) {
      for (var i = 0; i < n; i++) {
        bd.setFloat64(o, c![i], Endian.little);
        o += 8;
      }
    } else if (modes[k] == 2) {
      final bm = (n + 7) ~/ 8;
      for (var i = 0; i < n; i++) {
        if (!c![i].isNaN) out[o + (i >> 3)] |= 1 << (i & 7);
      }
      o += bm;
      for (var i = 0; i < n; i++) {
        if (!c![i].isNaN) {
          bd.setFloat64(o, c[i], Endian.little);
          o += 8;
        }
      }
    }
  }
  assert(o == total);
  return out;
}

/// Decodes a sample block from `bytes[start, end)`. Throws [SketchFormatException] with a position-specific message
/// on truncation, unknown flags or a newer block version, never returns partial data.
InkData decodeSampleBlock(Uint8List bytes, {int start = 0, int? end, String path = 'block', int maxSamples = 2000000}) {
  final c = _Cursor(bytes, start, end ?? bytes.length, path);
  final v = c.u8('block version');
  if (v > sampleBlockVersion) throw UnsupportedFormatVersion(v, sampleBlockVersion);
  if (v == 0) c.fail('bad-version', 'block version 0 does not exist');
  final flags = c.u8('flags');
  if (flags & 0xC0 != 0) c.fail('unknown-flags', 'flag bits 6-7 are reserved and must be zero (flags=0x${flags.toRadixString(16)})');
  final modes = [flags & 3, (flags >> 2) & 3, (flags >> 4) & 3];
  if (modes.any((m) => m == 3)) c.fail('unknown-flags', 'column mode 3 is not defined');
  final n = c.varint('sample count');
  if (n > maxSamples) c.fail('too-many-samples', '$n samples exceed the limit $maxSamples');
  c.need(n * 16, 'x and y columns of $n samples');
  final bd = ByteData.sublistView(bytes);
  final x = Float64List(n), y = Float64List(n);
  for (var i = 0; i < n; i++) {
    x[i] = bd.getFloat64(c.pos + i * 8, Endian.little);
  }
  c.pos += n * 8;
  for (var i = 0; i < n; i++) {
    y[i] = bd.getFloat64(c.pos + i * 8, Endian.little);
  }
  c.pos += n * 8;
  for (var i = 0; i < n; i++) {
    if (!x[i].isFinite || !y[i].isFinite) c.fail('bad-number', 'sample $i has a non-finite coordinate');
  }
  final t = Int64List(n);
  if (n > 0) {
    var prev = _unzig(c.varint('timestamp 0'));
    t[0] = prev;
    for (var i = 1; i < n; i++) {
      prev += _unzig(c.varint('timestamp delta $i'));
      t[i] = prev;
    }
  }
  final cols = <Float64List?>[null, null, null];
  const names = ['pressure', 'tilt', 'azimuth'];
  for (var k = 0; k < 3; k++) {
    if (modes[k] == 0) continue;
    final col = Float64List(n)..fillRange(0, n, double.nan);
    if (modes[k] == 1) {
      c.need(n * 8, '${names[k]} column');
      for (var i = 0; i < n; i++) {
        col[i] = bd.getFloat64(c.pos + i * 8, Endian.little);
      }
      c.pos += n * 8;
    } else {
      final bm = (n + 7) ~/ 8;
      c.need(bm, '${names[k]} presence bitmap');
      final bitmapStart = c.pos;
      var count = 0;
      for (var i = 0; i < n; i++) {
        if (bytes[bitmapStart + (i >> 3)] & (1 << (i & 7)) != 0) count++;
      }
      c.pos += bm;
      c.need(count * 8, '${names[k]} values');
      var j = 0;
      for (var i = 0; i < n; i++) {
        if (bytes[bitmapStart + (i >> 3)] & (1 << (i & 7)) != 0) {
          col[i] = bd.getFloat64(c.pos + j * 8, Endian.little);
          j++;
        }
      }
      c.pos += count * 8;
    }
    for (var i = 0; i < n; i++) {
      if (col[i].isInfinite) c.fail('bad-number', '${names[k]} of sample $i is infinite');
    }
    cols[k] = col;
  }
  if (c.pos != c.end) c.fail('trailing-bytes', '${c.end - c.pos} unexpected bytes after the last column');
  return InkData.fromColumns(x: x, y: y, t: t, pressure: cols[0], tilt: cols[1], azimuth: cols[2]);
}


// =================================================================================================================
// Container ("SKCH", version 1, provisional: not frozen until validated against real device captures)
//
//   'S','K','C','H'
//   u16 container version (1), u16 flags (0, reserved)
//   u32 structure length, structure bytes: canonical document JSON (UTF-8) whose ink members are {"blob": i, "count": n}
//   u32 blob count
//   blob count x (u32 length, u32 CRC-32 of the block)      the block table
//   blocks, concatenated, in the order of the structure's ink elements
//   u32 CRC-32 (IEEE) of every byte before it
//
// All integers little endian. A block's identity is its index in the table (the structure references it) and its
// CRC-32 (content). Any block can be located from the table and validated on its own, without reading the others.
// =================================================================================================================

/// Version 1: untyped sample blocks, whole-file CRC. Version 2 (S4-3, written only when asset blocks are present): typed
/// blocks (samples or asset), and the trailing CRC covers header, structure and block table only, so a damaged asset
/// block does not stop the document from opening (each block still has its own CRC). Readers read both.
const int containerVersion = 2;
const int _v1 = 1;
final List<int> _magic = [0x53, 0x4B, 0x43, 0x48];

/// Kinds of block in a version 2 container.
const int blockKindSamples = 1, blockKindAsset = 2;

final Uint32List _crcTable = () {
  final t = Uint32List(256);
  for (var n = 0; n < 256; n++) {
    var c = n;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? (0xEDB88320 ^ (c >>> 1)) : (c >>> 1);
    }
    t[n] = c;
  }
  return t;
}();

int crc32(Uint8List data, [int start = 0, int? end]) {
  var c = 0xFFFFFFFF;
  final e = end ?? data.length;
  for (var i = start; i < e; i++) {
    c = _crcTable[(c ^ data[i]) & 0xFF] ^ (c >>> 8);
  }
  return c ^ 0xFFFFFFFF;
}

class _BlobSink implements InkSink {
  final List<Uint8List> blobs = [];
  @override
  Object? encode(InkStrokeElement e) {
    blobs.add(encodeSampleBlock(e.ink));
    return {'blob': blobs.length - 1, 'count': e.ink.length};
  }
}

/// A container taken apart: the structure and each block as separate byte strings, with each block's kind. A host that
/// stores blocks content-addressed can keep unchanged blocks and replace only what changed, then [assembleContainer].
class ContainerParts {
  ContainerParts(this.structure, this.blocks, [List<int>? kinds]) : kinds = kinds ?? List.filled(blocks.length, blockKindSamples);
  final Uint8List structure;
  final List<Uint8List> blocks;
  final List<int> kinds;
}

/// What a save did with each asset (ADR-0013). A host must not overwrite a file silently when [lossy] is true.
class AssetSaveReport {
  AssetSaveReport({this.embedded = const [], this.carriedDamaged = const [], this.missing = const [], this.dropped = const [], this.external = const []});

  /// Written as asset blocks with verified bytes.
  final List<String> embedded;

  /// Damaged bytes written back unchanged under their original id (nothing lost, nothing repaired).
  final List<String> carriedDamaged;

  /// Referenced, but no bytes exist: only the manifest entry is written, so the reference survives.
  final List<String> missing;

  /// Unreferenced and verified, so left out (an undo history of another session cannot need them).
  final List<String> dropped;

  /// Not embedded (`embedAssets: false`): the host store must hold the bytes.
  final List<String> external;

  /// True when the written document cannot show every image it refers to.
  bool get lossy => missing.isNotEmpty || carriedDamaged.isNotEmpty;
}

/// The assets that a save keeps: everything referenced, plus anything unresolved even if unreferenced (never discard
/// data that could not be checked). Verified, unreferenced assets are dropped.
(AssetStore, List<String>) _assetsToKeep(SketchDocument d) {
  final referenced = referencedAssetIds(d.scene).toSet();
  final keep = <String, StoredAsset>{};
  final dropped = <String>[];
  for (final a in d.assets.all) {
    if (referenced.contains(a.ref.id) || a.status != AssetStatus.ok) {
      keep[a.ref.id] = a;
    } else {
      dropped.add(a.ref.id);
    }
  }
  return (AssetStore(keep), dropped..sort());
}

ContainerParts encodeDocumentParts(SketchDocument d, {bool embedAssets = true}) => _encodeParts(d, embedAssets: embedAssets).$1;

(ContainerParts, AssetSaveReport) _encodeParts(SketchDocument d, {required bool embedAssets}) {
  final sink = _BlobSink();
  final (kept, dropped) = _assetsToKeep(d);
  final assetBlocks = <Uint8List>[];
  final embedded = <String>[], damaged = <String>[], missing = <String>[], external = <String>[];
  Map<String, Object?> storage(StoredAsset a) {
    if (!embedAssets) {
      external.add(a.ref.id);
      return {'storage': 'external', if (a.hostKey != null) 'hostKey': a.hostKey};
    }
    final b = a.bytes;
    if (b == null) {
      missing.add(a.ref.id);
      return {'storage': 'none', if (a.hostKey != null) 'hostKey': a.hostKey};
    }
    (a.status == AssetStatus.ok ? embedded : damaged).add(a.ref.id);
    assetBlocks.add(b);
    // Block indices are global: sample blocks come first (their count is known once the elements are written).
    return {'storage': 'embedded', 'assetBlock': assetBlocks.length - 1};
  }

  final json = documentToJson(d.copyWith(assets: kept), ink: sink, assetStorage: storage);
  // Rewrite asset block numbers into global block indices now that the sample blocks are known.
  final assets = json['assets'];
  if (assets is List<Object?>) {
    for (final a in assets) {
      if (a is Map<String, Object?> && a['assetBlock'] is int) a['block'] = sink.blobs.length + (a.remove('assetBlock')! as int);
    }
  }
  final structure = Uint8List.fromList(utf8.encode(jsonEncode(json)));
  final parts = ContainerParts(structure, [...sink.blobs, ...assetBlocks], [for (final _ in sink.blobs) blockKindSamples, for (final _ in assetBlocks) blockKindAsset]);
  return (parts, AssetSaveReport(embedded: embedded, carriedDamaged: damaged, missing: missing, dropped: dropped, external: external));
}

/// Builds the container bytes. Deterministic: the same parts give the same bytes. Version 1 when every block holds
/// samples (identical to files written before S4-3), version 2 when any block holds an asset.
Uint8List assembleContainer(ContainerParts p) {
  final typed = p.kinds.any((k) => k != blockKindSamples);
  final entry = typed ? 12 : 8;
  var total = 4 + 2 + 2 + 4 + p.structure.length + 4 + p.blocks.length * entry + 4;
  for (final b in p.blocks) {
    total += b.length;
  }
  final out = Uint8List(total);
  final bd = ByteData.sublistView(out);
  var o = 0;
  out.setRange(0, 4, _magic);
  o = 4;
  bd.setUint16(o, typed ? containerVersion : _v1, Endian.little);
  bd.setUint16(o + 2, 0, Endian.little);
  o += 4;
  bd.setUint32(o, p.structure.length, Endian.little);
  o += 4;
  out.setRange(o, o + p.structure.length, p.structure);
  o += p.structure.length;
  bd.setUint32(o, p.blocks.length, Endian.little);
  o += 4;
  for (var i = 0; i < p.blocks.length; i++) {
    final b = p.blocks[i];
    bd.setUint32(o, b.length, Endian.little);
    bd.setUint32(o + 4, crc32(b), Endian.little);
    if (typed) {
      bd.setUint16(o + 8, p.kinds[i], Endian.little);
      bd.setUint16(o + 10, 0, Endian.little);
    }
    o += entry;
  }
  final metaEnd = o;
  for (final b in p.blocks) {
    out.setRange(o, o + b.length, b);
    o += b.length;
  }
  bd.setUint32(o, crc32(out, 0, typed ? metaEnd : o), Endian.little);
  return out;
}

/// Encodes a document into the binary container. Deterministic: equal documents give equal bytes. With [embedAssets]
/// (the default, a standalone and portable file) image bytes are stored as asset blocks; without it only references
/// are written and the host store must hold the bytes.
Uint8List encodeDocumentBinary(SketchDocument d, {bool embedAssets = true}) => assembleContainer(encodeDocumentParts(d, embedAssets: embedAssets));

/// As [encodeDocumentBinary], with what happened to each asset. Hosts check [AssetSaveReport.lossy] before overwriting.
(Uint8List, AssetSaveReport) encodeDocumentBinaryWithReport(SketchDocument d, {bool embedAssets = true}) {
  final (parts, report) = _encodeParts(d, embedAssets: embedAssets);
  return (assembleContainer(parts), report);
}
class _BlobSource implements InkSource {
  _BlobSource(this.reader);
  final SketchBinaryReader reader;
  @override
  InkData decode(Map<String, Object?> ink, String path) {
    final i = ink['blob'];
    if (i is! int) throw SketchFormatException.single('$path.blob', 'wrong-type', 'expected a blob index');
    final d = reader.readBlob(i, path: path);
    if (ink['count'] != null && ink['count'] != d.length) {
      throw SketchFormatException.single('$path.count', 'count-mismatch', 'structure says ${ink['count']} samples, block holds ${d.length}');
    }
    return d;
  }
}

/// Where each phase of opening a container spent its time (microseconds). Opening is separate from decoding a stroke.
class OpenTimings {
  OpenTimings(this.checksumMicros, this.structureMicros, this.tableMicros);
  final int checksumMicros, structureMicros, tableMicros;
  int get totalMicros => checksumMicros + structureMicros + tableMicros;
}

/// Where a block sits in the container and what it must hash to.
class BlockInfo {
  const BlockInfo(this.offset, this.length, this.crc, [this.kind = blockKindSamples]);
  final int offset, length, crc, kind;
}

/// Opens a binary container and reads it lazily: the structure is parsed once, each stroke's samples are decoded only
/// when asked for. Every block is checked against its own CRC-32 when read (unless disabled), so a block read on its
/// own is validated even when the whole-file CRC is skipped.
class SketchBinaryReader {
  SketchBinaryReader._(this._bytes, this.structure, this._blocks, this.openTimings, this.verifyBlocks);

  /// Validates the header, lengths and (unless disabled) the whole-file CRC-32, and parses the structure JSON.
  factory SketchBinaryReader.open(Uint8List bytes, {bool verifyChecksum = true, bool verifyBlocks = true}) {
    Never fail(String code, String msg) => throw SketchFormatException.single('container', code, msg);
    if (bytes.length < 4 + 4 + 4 + 4 + 4) fail('truncated', 'only ${bytes.length} bytes, too short for a container');
    for (var i = 0; i < 4; i++) {
      if (bytes[i] != _magic[i]) fail('bad-magic', 'not a sketch container (wrong first four bytes)');
    }
    final bd = ByteData.sublistView(bytes);
    final ver = bd.getUint16(4, Endian.little);
    if (ver > containerVersion) throw UnsupportedFormatVersion(ver, containerVersion);
    final typed = ver >= 2;
    final entry = typed ? 12 : 8;
    if (ver == 0) fail('bad-version', 'container version 0 does not exist');
    final flags = bd.getUint16(6, Endian.little);
    if (flags != 0) fail('unknown-flags', 'reserved container flags are set (0x${flags.toRadixString(16)})');
    final sw = Stopwatch()..start();
    var crcMicros = 0;
    // Version 1: the whole file. Version 2: header, structure and block table (blocks have their own CRCs), checked below.
    if (verifyChecksum && !typed) {
      final stored = bd.getUint32(bytes.length - 4, Endian.little);
      final actual = crc32(bytes, 0, bytes.length - 4);
      crcMicros = sw.elapsedMicroseconds;
      if (stored != actual) fail('checksum', 'CRC-32 mismatch: stored ${stored.toRadixString(16)}, computed ${actual.toRadixString(16)}; the data is damaged');
    }
    sw
      ..reset()
      ..start();
    var o = 8;
    final sl = bd.getUint32(o, Endian.little);
    o += 4;
    if (o + sl + 4 + 4 > bytes.length) fail('truncated', 'structure length $sl runs past the end of the data');
    final Object? parsed;
    try {
      parsed = jsonDecode(utf8.decode(Uint8List.sublistView(bytes, o, o + sl)));
    } on FormatException catch (e) {
      fail('bad-structure', 'structure is not valid UTF-8 JSON: ${e.message}');
    }
    if (parsed is! Map<String, Object?>) fail('bad-structure', 'structure must be a JSON object');
    o += sl;
    final structMicros = sw.elapsedMicroseconds;
    sw
      ..reset()
      ..start();
    final count = bd.getUint32(o, Endian.little);
    o += 4;
    if (o + count * entry + 4 > bytes.length) fail('truncated', 'block table of $count entries runs past the end of the data');
    final lengths = List<int>.filled(count, 0), crcs = List<int>.filled(count, 0), kinds = List<int>.filled(count, blockKindSamples);
    var sum = 0;
    for (var i = 0; i < count; i++) {
      lengths[i] = bd.getUint32(o + i * entry, Endian.little);
      crcs[i] = bd.getUint32(o + i * entry + 4, Endian.little);
      if (typed) kinds[i] = bd.getUint16(o + i * entry + 8, Endian.little);
      sum += lengths[i];
    }
    o += count * entry;
    if (verifyChecksum && typed) {
      final s2 = Stopwatch()..start();
      final stored = bd.getUint32(bytes.length - 4, Endian.little);
      final actual = crc32(bytes, 0, o);
      crcMicros = s2.elapsedMicroseconds;
      if (stored != actual) fail('checksum', 'CRC-32 mismatch in the header, structure or block table: stored ${stored.toRadixString(16)}, computed ${actual.toRadixString(16)}; the data is damaged');
    }
    if (o + sum + 4 != bytes.length) fail('length-mismatch', 'block lengths add up to $sum bytes but ${bytes.length - 4 - o} bytes of block data are present');
    final blocks = <BlockInfo>[];
    var at = o;
    for (var i = 0; i < count; i++) {
      blocks.add(BlockInfo(at, lengths[i], crcs[i], kinds[i]));
      at += lengths[i];
    }
    return SketchBinaryReader._(bytes, parsed, blocks, OpenTimings(crcMicros, structMicros, sw.elapsedMicroseconds), verifyBlocks);
  }

  final Uint8List _bytes;

  /// The document structure JSON (ink members hold block references).
  final Map<String, Object?> structure;
  final List<BlockInfo> _blocks;
  final OpenTimings openTimings;

  /// Whether [readBlob] checks each block against its table CRC.
  final bool verifyBlocks;

  int get blobCount => _blocks.length;

  BlockInfo blockInfo(int i) => _blocks[i];

  /// The stored bytes of block [i] (a view, not a copy).
  Uint8List blockBytes(int i) => Uint8List.sublistView(_bytes, _blocks[i].offset, _blocks[i].offset + _blocks[i].length);

  /// Everything split into parts, for hosts that store blocks separately.
  ContainerParts toParts() {
    final structureLength = ByteData.sublistView(_bytes).getUint32(8, Endian.little);
    return ContainerParts(Uint8List.fromList(Uint8List.sublistView(_bytes, 12, 12 + structureLength)), [for (var i = 0; i < blobCount; i++) Uint8List.fromList(blockBytes(i))],
        [for (final b in _blocks) b.kind]);
  }

  /// Ink element ids in block order, from the structure alone (no samples decoded).
  List<String> get strokeIds {
    final out = <String>[];
    final els = structure['elements'];
    if (els is List<Object?>) {
      for (final e in els) {
        if (e is Map<String, Object?> && e['type'] == 'ink' && e['id'] is String) out.add(e['id']! as String);
      }
    }
    return out;
  }

  /// Decodes one block, after checking its CRC-32 (when [verifyBlocks]).
  InkData readBlob(int i, {String? path}) {
    final p = path ?? 'blob[$i]';
    if (i < 0 || i >= blobCount) throw SketchFormatException.single(p, 'bad-reference', 'blob index $i is outside 0..${blobCount - 1}');
    final b = _blocks[i];
    if (b.kind != blockKindSamples) throw SketchFormatException.single(p, 'wrong-block-kind', 'block $i holds an asset, not samples');
    if (verifyBlocks) {
      final actual = crc32(_bytes, b.offset, b.offset + b.length);
      if (actual != b.crc) throw SketchFormatException.single(p, 'block-checksum', 'block $i CRC-32 mismatch: table says ${b.crc.toRadixString(16)}, data hashes to ${actual.toRadixString(16)}');
    }
    return decodeSampleBlock(_bytes, start: b.offset, end: b.offset + b.length, path: p);
  }

  Map<String, int>? _blobOfStroke;

  /// Block index of each ink element, built once on first use from the structure alone.
  Map<String, int> get _strokeBlocks {
    final cached = _blobOfStroke;
    if (cached != null) return cached;
    final m = <String, int>{};
    final els = structure['elements'];
    if (els is List<Object?>) {
      for (final e in els) {
        if (e is Map<String, Object?> && e['type'] == 'ink' && e['id'] is String) {
          final ink = e['ink'];
          if (ink is Map<String, Object?> && ink['blob'] is int) m[e['id']! as String] = ink['blob']! as int;
        }
      }
    }
    return _blobOfStroke = m;
  }

  /// Decodes only the samples of the stroke with element id [elementId].
  InkData readStroke(String elementId) {
    final b = _strokeBlocks[elementId];
    if (b == null) throw SketchFormatException.single('elements[$elementId]', 'not-found', 'no stroke with id $elementId');
    return readBlob(b, path: 'elements[$elementId].ink');
  }
  /// The bytes of asset block [i], and why they cannot be trusted (null when the block checksum matches). Bytes of a
  /// damaged block are still returned, so they can be kept and written back unchanged.
  (Uint8List?, String?) readAssetBlock(int i) {
    if (i < 0 || i >= blobCount) return (null, 'asset block $i does not exist');
    final b = _blocks[i];
    if (b.kind != blockKindAsset) return (null, 'block $i is not an asset block');
    final bytes = Uint8List.fromList(blockBytes(i));
    if (crc32(_bytes, b.offset, b.offset + b.length) != b.crc) return (bytes, 'asset block $i checksum mismatch (the stored bytes are damaged)');
    return (bytes, null);
  }

  /// Decodes everything and validates the scene. Asset blocks are read and verified (their status is in
  /// [SketchDocument.assets]); a damaged or missing asset never stops the document from opening. [assetSource]
  /// resolves assets stored outside the file (host store).
  SketchDocument decodeDocument({Map<int, Migration> migrations = const {}, SceneLimits limits = const SceneLimits(), AssetSource? assetSource}) =>
      documentFromJson(structure, migrations: migrations, limits: limits, ink: _BlobSource(this), assetBlocks: readAssetBlock, assetSource: assetSource);
}

SketchDocument decodeDocumentBinary(Uint8List bytes, {bool verifyChecksum = true, Map<int, Migration> migrations = const {}, AssetSource? assetSource}) =>
    SketchBinaryReader.open(bytes, verifyChecksum: verifyChecksum).decodeDocument(migrations: migrations, assetSource: assetSource);


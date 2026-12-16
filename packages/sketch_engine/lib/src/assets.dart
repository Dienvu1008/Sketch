import 'dart:convert';
import 'dart:typed_data';

import 'model.dart';
import 'sha256.dart';

/// Image assets in pure Dart (ADR-0013): identity by content hash, header validation, limits, integrity status, and
/// an in-memory store that never discards data on its own. Decoding pixels and file access belong to adapters.

/// What is known about an asset's bytes.
enum AssetStatus {
  /// Bytes present and verified: the SHA-256 matches the id, the type and pixel size match the header.
  ok,

  /// No bytes: not embedded, not in the host store, or the reference has no manifest entry.
  missing,

  /// Bytes present but wrong: block checksum, content hash, type or header does not match. The bytes are kept
  /// unchanged and written back as they are, so nothing is lost or made worse.
  damaged,
}

/// Limits applied when an image is imported. Defaults from ADR-0013; a host may lower them. PROVISIONAL.
class AssetLimits {
  const AssetLimits({this.maxBytes = 25 * 1024 * 1024, this.maxPixelSide = 8192});
  final int maxBytes;
  final int maxPixelSide;
}

/// One asset and its bytes, as held by a document.
class StoredAsset {
  const StoredAsset(this.ref, this.bytes, this.status, {this.problem, this.problemCode, this.hostKey});

  final AssetRef ref;

  /// The original bytes (ok), the bytes as found (damaged), or null (missing).
  final Uint8List? bytes;
  final AssetStatus status;

  /// Why the asset is missing or damaged: an English diagnostic for logs, never shown to users as is.
  final String? problem;

  /// The same as a stable code a user interface can translate ([AssetProblemCodes]); null when ok.
  final String? problemCode;

  /// For host-store documents (`embedAssets: false`): the host's own key for these bytes. Opaque; never a path.
  final String? hostKey;

  bool get usable => status == AssetStatus.ok && bytes != null;

  StoredAsset withBytes(Uint8List? b, AssetStatus s, {String? problem, String? problemCode}) => StoredAsset(ref, b, s, problem: problem, problemCode: problemCode, hostKey: hostKey);
}

/// The assets of a document, keyed by id. Immutable; [put] returns a new store. A store only grows during editing:
/// deleting an image element keeps its asset (undo needs it). Unreferenced assets are dropped only when a document is
/// written, and never when they are missing or damaged.
class AssetStore {
  const AssetStore([this._map = const {}]);
  static const empty = AssetStore();

  final Map<String, StoredAsset> _map;

  StoredAsset? operator [](String id) => _map[id];
  Iterable<StoredAsset> get all => _map.values;
  int get length => _map.length;
  bool get isEmpty => _map.isEmpty;
  bool contains(String id) => _map.containsKey(id);

  /// Adds or replaces an asset. Adding an id that is already present with usable bytes keeps the existing entry
  /// (deduplication: the same content is stored once).
  AssetStore put(StoredAsset a) {
    final old = _map[a.ref.id];
    if (old != null && old.usable && a.status != AssetStatus.ok) return this;
    if (old != null && old.usable && a.usable) return this;
    return AssetStore({..._map, a.ref.id: a});
  }

  /// Total bytes held (ok and damaged).
  int get byteCount => _map.values.fold(0, (s, a) => s + (a.bytes?.length ?? 0));

  /// Assets that need attention, for diagnostics.
  List<StoredAsset> get problems => [for (final a in _map.values) if (a.status != AssetStatus.ok) a];
}

/// Ids of every asset referenced by an element of [scene] (images), in first-reference order.
List<String> referencedAssetIds(Scene scene) {
  final out = <String>{};
  for (final l in scene.layers) {
    void walk(String id) {
      final e = scene.elements[id];
      if (e is ImageElement) out.add(e.asset.id);
      if (e is GroupElement) e.childIds.forEach(walk);
    }

    l.elementIds.forEach(walk);
  }
  return out.toList();
}

/// Stable codes of missing or damaged assets ([StoredAsset.problemCode], [AssetProblem.code]).
abstract final class AssetProblemCodes {
  /// No bytes were found for the asset.
  static const noBytes = 'no-bytes';

  /// The bytes do not have the recorded SHA-256 (they changed).
  static const hashMismatch = 'hash-mismatch';

  /// The bytes do not have the recorded length.
  static const lengthMismatch = 'length-mismatch';

  /// The bytes are not of the recorded image type.
  static const wrongType = 'wrong-type';

  /// The image header does not match the recorded pixel size.
  static const headerMismatch = 'header-mismatch';

  /// The file's block holding the bytes is unreadable or damaged.
  static const blockUnreadable = 'block-unreadable';

  /// The bytes were not available when the document was saved.
  static const notSaved = 'not-saved';

  /// The bytes were embedded, but this format (JSON) has no asset blocks.
  static const notEmbedded = 'not-embedded';

  /// The bytes are stored outside this document (a host store) and were not provided.
  static const external = 'external';

  /// An image element refers to an asset the document does not list.
  static const notListed = 'not-listed';

  /// No code was recorded (data from an older version).
  static const unknown = 'unknown';
}

/// One problem with the images of a document, for display: the asset id, its status and why.
class AssetProblem {
  const AssetProblem(this.id, this.status, this.reason, this.elementIds, {this.code = AssetProblemCodes.unknown});
  final String id;
  final AssetStatus status;

  /// English diagnostic for logs; never shown to users as is.
  final String reason;

  /// Stable code a user interface can translate ([AssetProblemCodes]).
  final String code;

  /// Image elements that show this asset (and draw a placeholder).
  final List<String> elementIds;

  @override
  String toString() => '$id: ${status.name} ($reason), used by ${elementIds.length} image(s)';
}

/// Every referenced asset that cannot be shown, and every unresolved asset kept without a reference. Nothing here
/// changes the document.
List<AssetProblem> assetDiagnostics(Scene scene, AssetStore assets) {
  final users = <String, List<String>>{};
  void walk(String id) {
    final e = scene.elements[id];
    if (e is ImageElement) (users[e.asset.id] ??= []).add(e.id);
    if (e is GroupElement) e.childIds.forEach(walk);
  }

  for (final l in scene.layers) {
    l.elementIds.forEach(walk);
  }
  final out = <AssetProblem>[];
  for (final MapEntry(key: id, value: els) in users.entries) {
    final a = assets[id];
    if (a == null) {
      out.add(AssetProblem(id, AssetStatus.missing, 'not listed in the document', els, code: AssetProblemCodes.notListed));
    } else if (a.status != AssetStatus.ok) {
      out.add(AssetProblem(id, a.status, a.problem ?? a.status.name, els, code: a.problemCode ?? AssetProblemCodes.unknown));
    }
  }
  for (final a in assets.problems) {
    if (!users.containsKey(a.ref.id)) out.add(AssetProblem(a.ref.id, a.status, a.problem ?? a.status.name, const [], code: a.problemCode ?? AssetProblemCodes.unknown));
  }
  return out;
}

/// The asset id for [bytes]: `sha256:<hex>`.
String assetIdFor(Uint8List bytes) => 'sha256:${sha256Hex(bytes)}';

/// Pixel size from the image header, without decoding: PNG (IHDR), GIF (logical screen), JPEG (first SOFn), WebP
/// (VP8, VP8L, VP8X). Null when the header is unknown or truncated.
(int, int)? readImageSize(Uint8List b) {
  final mime = sniffImageMime(b);
  final d = ByteData.sublistView(b);
  switch (mime) {
    case 'image/png':
      if (b.length < 24 || String.fromCharCodes(b.sublist(12, 16)) != 'IHDR') return null;
      return (d.getUint32(16), d.getUint32(20));
    case 'image/gif':
      if (b.length < 10) return null;
      return (d.getUint16(6, Endian.little), d.getUint16(8, Endian.little));
    case 'image/jpeg':
      var i = 2;
      while (i + 9 < b.length) {
        if (b[i] != 0xFF) return null;
        var marker = b[i + 1];
        while (marker == 0xFF && i + 2 < b.length) {
          i++;
          marker = b[i + 1];
        }
        if (marker == 0xD8 || marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7)) {
          i += 2;
          continue;
        }
        final len = d.getUint16(i + 2);
        final sof = marker >= 0xC0 && marker <= 0xCF && marker != 0xC4 && marker != 0xC8 && marker != 0xCC;
        if (sof) {
          if (i + 9 > b.length) return null;
          return (d.getUint16(i + 7), d.getUint16(i + 5));
        }
        if (marker == 0xD9 || marker == 0xDA) return null;
        i += 2 + len;
      }
      return null;
    case 'image/webp':
      if (b.length < 30) return null;
      final chunk = String.fromCharCodes(b.sublist(12, 16));
      if (chunk == 'VP8 ') {
        if (b[23] != 0x9D || b[24] != 0x01 || b[25] != 0x2A) return null;
        return (d.getUint16(26, Endian.little) & 0x3FFF, d.getUint16(28, Endian.little) & 0x3FFF);
      }
      if (chunk == 'VP8L') {
        if (b[20] != 0x2F) return null;
        final bits = d.getUint32(21, Endian.little);
        return ((bits & 0x3FFF) + 1, ((bits >> 14) & 0x3FFF) + 1);
      }
      if (chunk == 'VP8X') {
        int u24(int o) => b[o] | (b[o + 1] << 8) | (b[o + 2] << 16);
        return (u24(24) + 1, u24(27) + 1);
      }
      return null;
  }
  return null;
}

/// Why an image was refused at import, as a code a user interface can translate.
enum ImportRefusal {
  /// More bytes than the limit (details: bytes, limitBytes).
  tooLarge,

  /// Not a PNG, JPEG, WebP or GIF file (checked by its bytes, not its name).
  unsupportedType,

  /// The image header could not be read; the file may be damaged.
  unreadableHeader,

  /// Wider or taller than the limit (details: width, height, limitSide).
  tooManyPixels,
}

/// Result of [importImage]: an asset, or the reason it was refused.
class AssetImport {
  const AssetImport._(this.asset, this.refusal, {this.refusalCode, this.details = const {}});
  final StoredAsset? asset;

  /// English diagnostic for logs; never shown to users as is. Null when the import succeeded.
  final String? refusal;

  /// Why the import was refused; null when it succeeded.
  final ImportRefusal? refusalCode;

  /// Structured values for the translated refusal.
  final Map<String, Object?> details;
  bool get ok => asset != null;
}

/// Validates image bytes for import: known type by magic bytes (declared types are not trusted), a readable header,
/// and the [limits]. Hashes the bytes for the id. The bytes are kept as they are; nothing is re-encoded.
AssetImport importImage(Uint8List bytes, {AssetLimits limits = const AssetLimits()}) {
  if (bytes.length > limits.maxBytes) {
    return AssetImport._(null, 'The image is ${(bytes.length / 1048576).toStringAsFixed(1)} MB; the limit is ${(limits.maxBytes / 1048576).toStringAsFixed(0)} MB.',
        refusalCode: ImportRefusal.tooLarge, details: {'bytes': bytes.length, 'limitBytes': limits.maxBytes});
  }
  final mime = sniffImageMime(bytes);
  if (mime == null) return const AssetImport._(null, 'This file is not a PNG, JPEG, WebP or GIF image.', refusalCode: ImportRefusal.unsupportedType);
  final size = readImageSize(bytes);
  if (size == null || size.$1 <= 0 || size.$2 <= 0) return const AssetImport._(null, 'The image header could not be read; the file may be damaged.', refusalCode: ImportRefusal.unreadableHeader);
  if (size.$1 > limits.maxPixelSide || size.$2 > limits.maxPixelSide) {
    return AssetImport._(null, 'The image is ${size.$1} x ${size.$2} pixels; the limit is ${limits.maxPixelSide} pixels per side.',
        refusalCode: ImportRefusal.tooManyPixels, details: {'width': size.$1, 'height': size.$2, 'limitSide': limits.maxPixelSide});
  }
  final hex = sha256Hex(bytes);
  final ref = AssetRef('sha256:$hex', mime, size.$1, size.$2, sha256: hex, byteLength: bytes.length);
  return AssetImport._(StoredAsset(ref, Uint8List.fromList(bytes), AssetStatus.ok), null);
}

/// Checks bytes found for [ref] (in a file or from a host): length, content hash, type and header size. Returns the
/// stored asset with its status; damaged bytes are kept unchanged.
StoredAsset verifyAsset(AssetRef ref, Uint8List? bytes, {String? hostKey}) {
  if (bytes == null) return StoredAsset(ref, null, AssetStatus.missing, problem: 'no bytes for ${ref.id}', problemCode: AssetProblemCodes.noBytes, hostKey: hostKey);
  String? problem, code;
  final hex = sha256Hex(bytes);
  final expected = ref.sha256 ?? (ref.id.startsWith('sha256:') ? ref.id.substring(7) : null);
  if (expected != null && expected != hex) {
    problem = 'content hash mismatch (the bytes changed)';
    code = AssetProblemCodes.hashMismatch;
  } else if (ref.byteLength > 0 && ref.byteLength != bytes.length) {
    problem = 'length ${bytes.length} instead of ${ref.byteLength}';
    code = AssetProblemCodes.lengthMismatch;
  } else if (sniffImageMime(bytes) != ref.mimeType) {
    problem = 'not a ${ref.mimeType} image';
    code = AssetProblemCodes.wrongType;
  } else {
    final s = readImageSize(bytes);
    if (s == null || s.$1 != ref.pixelWidth || s.$2 != ref.pixelHeight) {
      problem = 'image header does not match ${ref.pixelWidth} x ${ref.pixelHeight}';
      code = AssetProblemCodes.headerMismatch;
    }
  }
  return StoredAsset(ref, bytes, problem == null ? AssetStatus.ok : AssetStatus.damaged, problem: problem, problemCode: code, hostKey: hostKey);
}

/// For SVG export: a `data:` URI for every asset of [store] whose bytes are verified (damaged or missing assets get the
/// export's placeholder and warning instead).
String? Function(AssetRef) dataUrisFrom(AssetStore store) => (ref) {
      final a = store[ref.id];
      if (a == null || !a.usable) return null;
      return 'data:${a.ref.mimeType};base64,${base64Encode(a.bytes!)}';
    };

/// Where a host keeps asset bytes when a document is written with `embedAssets: false`. Pure Dart; file access and
/// storage belong to the host.
abstract interface class AssetSource {
  Uint8List? bytesFor(AssetRef ref, {String? hostKey});
}

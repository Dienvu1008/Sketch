import 'dart:convert';
import 'dart:typed_data';

import 'package:sketch_engine/sketch_engine.dart';
import 'package:test/test.dart';

/// ADR-0013 verification in pure Dart: identity, header parsing, limits, SKCH v2 asset blocks, deduplication,
/// damaged and missing assets, no destructive overwrite, host store, undo and portability. Pixel decoding is not here
/// (it belongs to the Flutter adapter; see the Flutter tests).

int _crc(List<int> b) {
  var c = 0xFFFFFFFF;
  for (final x in b) {
    c ^= x;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? (0xEDB88320 ^ (c >>> 1)) : (c >>> 1);
    }
  }
  return c ^ 0xFFFFFFFF;
}

/// A structurally valid PNG header (signature, IHDR) followed by [payload] filler. Enough for the engine, which never
/// decodes pixels.
Uint8List fakePng(int w, int h, {int payload = 64, int seed = 1}) {
  final b = BytesBuilder();
  b.add([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  final ihdr = ByteData(13)
    ..setUint32(0, w)
    ..setUint32(4, h)
    ..setUint8(8, 8)
    ..setUint8(9, 6);
  final chunk = [...ascii.encode('IHDR'), ...ihdr.buffer.asUint8List()];
  b.add((ByteData(4)..setUint32(0, 13)).buffer.asUint8List());
  b.add(chunk);
  b.add((ByteData(4)..setUint32(0, _crc(chunk))).buffer.asUint8List());
  b.add([for (var i = 0; i < payload; i++) (i * 31 + seed) & 0xFF]);
  return b.toBytes();
}

void main() {
  final when = DateTime.utc(2026, 12, 16);
  SketchDocument doc(List<Element> els, AssetStore assets) => SketchDocument(
        id: 'd',
        title: 'Ảnh',
        createdAt: when,
        updatedAt: when,
        scene: Scene(layers: [Layer(id: 'L', elementIds: [for (final e in els) e.id])], elements: {for (final e in els) e.id: e}),
        assets: assets,
      );
  StoredAsset imp(Uint8List b) => importImage(b).asset!;
  ImageElement img(String id, AssetRef a, {double x = 0}) => ImageElement(id: id, asset: a, width: 200, height: 100, frame: Frame(x, 0));

  group('identity, headers and limits', () {
    test('import: id is the content hash, type from magic bytes, size from the header; same bytes, same id', () {
      final b = fakePng(640, 480);
      final a = imp(b);
      expect(a.ref.id, 'sha256:${sha256Hex(b)}');
      expect((a.ref.mimeType, a.ref.pixelWidth, a.ref.pixelHeight, a.ref.byteLength), ('image/png', 640, 480, b.length));
      expect(a.ref.sha256, sha256Hex(b));
      expect(imp(Uint8List.fromList(b)).ref, a.ref);
      expect(a.status, AssetStatus.ok);
    });

    test('headers: GIF, JPEG (after an APP0 segment), WebP VP8X, VP8L and VP8', () {
      expect(readImageSize(Uint8List.fromList([...ascii.encode('GIF89a'), 0x20, 0x03, 0x58, 0x02, 0, 0, 0, 0])), (800, 600));
      final jpeg = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x04, 0x4A, 0x46, 0xFF, 0xC0, 0x00, 0x11, 0x08, 0x01, 0xE0, 0x02, 0x80, 0x03, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]);
      expect(sniffImageMime(jpeg), 'image/jpeg');
      expect(readImageSize(jpeg), (640, 480));
      Uint8List riff(String chunk, List<int> body) => Uint8List.fromList([...ascii.encode('RIFF'), 0, 0, 0, 0, ...ascii.encode('WEBP'), ...ascii.encode(chunk), 0, 0, 0, 0, ...body, ...List.filled(16, 0)]);
      expect(readImageSize(riff('VP8X', [0, 0, 0, 0, 0x1F, 0x03, 0x00, 0xDF, 0x01, 0x00])), (800, 480));
      final bits = (99) | (49 << 14);
      expect(readImageSize(riff('VP8L', [0x2F, bits & 0xFF, (bits >> 8) & 0xFF, (bits >> 16) & 0xFF, (bits >> 24) & 0xFF])), (100, 50));
      expect(readImageSize(riff('VP8 ', [0, 0, 0, 0x9D, 0x01, 0x2A, 0x40, 0x01, 0xF0, 0x00])), (320, 240));
    });

    test('refused: unknown bytes, a truncated header, too many bytes, too many pixels', () {
      expect(importImage(Uint8List.fromList(utf8.encode('not an image at all'))).refusal, contains('not a PNG'));
      expect(importImage(fakePng(10, 10).sublist(0, 20)).refusal, contains('header'));
      expect(importImage(fakePng(100, 100, payload: 1000), limits: const AssetLimits(maxBytes: 500)).refusal, contains('MB'));
      expect(importImage(fakePng(8193, 10)).refusal, contains('8192'));
      expect(importImage(fakePng(8192, 8192)).ok, isTrue);
    });
  });

  group('SKCH asset blocks', () {
    final a1 = imp(fakePng(640, 480, seed: 1)), a2 = imp(fakePng(320, 200, seed: 2, payload: 500));
    final store = AssetStore.empty.put(a1).put(a2);
    final d = doc([img('i1', a1.ref), img('i2', a1.ref, x: 300), img('i3', a2.ref, x: 600)], store);

    test('round trip: bytes, hash and metadata identical; two images of one asset share one block; deterministic', () {
      final (bytes, report) = encodeDocumentBinaryWithReport(d);
      expect(ByteData.sublistView(bytes).getUint16(4, Endian.little), 2, reason: 'version 2 with typed blocks');
      final r = SketchBinaryReader.open(bytes);
      expect([for (var i = 0; i < r.blobCount; i++) r.blockInfo(i).kind], [blockKindAsset, blockKindAsset]);
      expect(report.embedded..sort(), [a1.ref.id, a2.ref.id]..sort());
      expect(report.lossy, isFalse);
      final back = decodeDocumentBinary(bytes);
      for (final a in [a1, a2]) {
        final b = back.assets[a.ref.id]!;
        expect(b.status, AssetStatus.ok);
        expect(b.bytes, a.bytes);
        expect(b.ref, a.ref);
      }
      expect(encodeDocumentBinary(back), bytes);
      expect(encodeDocumentJson(back), encodeDocumentJson(d));
    });

    test('image bytes are not in the structure JSON, and no path is written', () {
      final r = SketchBinaryReader.open(encodeDocumentBinary(d));
      final json = jsonEncode(r.structure);
      expect(json.length, lessThan(4000));
      expect(json, isNot(contains(base64Encode(a1.bytes!.sublist(0, 30)))));
      expect(json, isNot(contains(r':\')));
      expect((r.structure['assets']! as List).length, 2);
    });

    test('a scene without assets is still written as version 1, byte for byte as before', () {
      final plain = doc([const ShapeElement(id: 's', kind: ShapeKind.rectangle, width: 10, height: 10, stroke: 0xFF000000)], AssetStore.empty);
      final bytes = encodeDocumentBinary(plain);
      expect(ByteData.sublistView(bytes).getUint16(4, Endian.little), 1);
      expect(decodeDocumentBinary(bytes).assets.isEmpty, isTrue);
    });

    test('unreferenced verified assets are dropped at save; unreferenced unresolved ones are kept', () {
      final orphan = imp(fakePng(5, 5, seed: 9));
      final broken = StoredAsset(const AssetRef('sha256:00', 'image/png', 1, 1), Uint8List.fromList([1, 2, 3]), AssetStatus.damaged, problem: 'test');
      final (bytes, report) = encodeDocumentBinaryWithReport(doc([img('i1', a1.ref)], store.put(orphan).put(broken)));
      expect(report.dropped, containsAll([a2.ref.id, orphan.ref.id]));
      expect(report.carriedDamaged, ['sha256:00']);
      final back = decodeDocumentBinary(bytes);
      expect(back.assets.contains(orphan.ref.id), isFalse);
      expect(back.assets['sha256:00']!.bytes, [1, 2, 3]);
    });
  });

  group('damaged and missing assets', () {
    final a1 = imp(fakePng(64, 64, seed: 3, payload: 300)), a2 = imp(fakePng(32, 32, seed: 4));
    final d = doc([img('i1', a1.ref), img('i2', a2.ref, x: 300), const ShapeElement(id: 'keep', kind: ShapeKind.ellipse, width: 30, height: 30, fill: 0xFF00FF00)],
        AssetStore.empty.put(a1).put(a2));

    test('a corrupted asset block: the document opens, other content and the other asset are intact, the bytes are kept', () {
      final bytes = encodeDocumentBinary(d);
      final r = SketchBinaryReader.open(bytes);
      final victim = r.blockInfo(0);
      final bad = Uint8List.fromList(bytes)..[victim.offset + 40] ^= 0xFF;
      final back = decodeDocumentBinary(bad);
      expect(back.scene.elements.keys, containsAll(['i1', 'i2', 'keep']), reason: 'no element is removed');
      final damagedId = (jsonDecode(jsonEncode(r.structure['assets'])) as List).firstWhere((m) => m['block'] == 0)['id'] as String;
      final dm = back.assets[damagedId]!;
      expect(dm.status, AssetStatus.damaged);
      expect(dm.problem, contains('checksum'));
      expect(dm.bytes!.length, victim.length, reason: 'kept as found');
      final other = back.assets[damagedId == a1.ref.id ? a2.ref.id : a1.ref.id]!;
      expect(other.status, AssetStatus.ok);
      expect(assetDiagnostics(back.scene, back.assets).single.id, damagedId);

      // Saving again carries the damaged bytes through unchanged: nothing is lost or made worse.
      final (again, report) = encodeDocumentBinaryWithReport(back);
      expect(report.carriedDamaged, [damagedId]);
      expect(report.lossy, isTrue, reason: 'the host must ask before overwriting');
      final r2 = SketchBinaryReader.open(again);
      final blocks = [for (var i = 0; i < r2.blobCount; i++) r2.blockBytes(i)];
      expect(blocks.any((b) => _eq(b, dm.bytes!)), isTrue);
      expect(decodeDocumentBinary(again).assets[damagedId]!.status, AssetStatus.damaged);
    });

    test('bytes with a valid block checksum but a different content hash are damaged too', () {
      final parts = SketchBinaryReader.open(encodeDocumentBinary(d)).toParts();
      final swapped = ContainerParts(parts.structure, [parts.blocks[1], parts.blocks[0]], parts.kinds);
      final back = decodeDocumentBinary(assembleContainer(swapped));
      expect(back.assets[a1.ref.id]!.status, AssetStatus.damaged);
      expect(back.assets[a1.ref.id]!.problem, contains('hash'));
    });

    test('damage to the header, structure or table still refuses the file (the content cannot be trusted)', () {
      final bytes = Uint8List.fromList(encodeDocumentBinary(d))..[20] ^= 0x01;
      expect(() => decodeDocumentBinary(bytes), throwsA(isA<SketchFormatException>()));
    });

    test('a reference with no bytes: the element stays, the manifest entry survives save and reopen', () {
      final noBytes = doc([img('i1', a1.ref)], AssetStore.empty.put(StoredAsset(a1.ref, null, AssetStatus.missing, problem: 'lost')));
      final (bytes, report) = encodeDocumentBinaryWithReport(noBytes);
      expect(report.missing, [a1.ref.id]);
      final back = decodeDocumentBinary(bytes);
      expect(back.scene.element('i1'), isNotNull);
      expect(back.assets[a1.ref.id]!.status, AssetStatus.missing);
      expect(back.assets[a1.ref.id]!.ref, a1.ref);
      // An image whose asset is not listed at all is reported, not removed.
      final unlisted = doc([img('i9', a2.ref)], AssetStore.empty);
      final p = assetDiagnostics(unlisted.scene, decodeDocumentBinary(encodeDocumentBinary(unlisted)).assets);
      expect((p.single.id, p.single.status), (a2.ref.id, AssetStatus.missing));
      expect(p.single.elementIds, ['i9']);
    });
  });

  group('host store (embedAssets: false)', () {
    final a1 = imp(fakePng(16, 16, seed: 7));
    final d = doc([img('i1', a1.ref)], AssetStore.empty.put(StoredAsset(a1.ref, a1.bytes, AssetStatus.ok, hostKey: 'att-42')));

    test('only references are written; the host resolves them by id and key; without it they are missing', () {
      final (bytes, report) = encodeDocumentBinaryWithReport(d, embedAssets: false);
      expect(report.external, [a1.ref.id]);
      final r = SketchBinaryReader.open(bytes);
      expect(r.blobCount, 0);
      expect(jsonEncode(r.structure), contains('"hostKey":"att-42"'));
      expect(decodeDocumentBinary(bytes).assets[a1.ref.id]!.status, AssetStatus.missing);
      final host = _Host({'att-42': a1.bytes!});
      final back = decodeDocumentBinary(bytes, assetSource: host);
      expect(back.assets[a1.ref.id]!.status, AssetStatus.ok);
      expect(host.asked, [(a1.ref.id, 'att-42')]);
      // A host that returns the wrong bytes gets a damaged asset, never a silent swap.
      expect(decodeDocumentBinary(bytes, assetSource: _Host({'att-42': fakePng(16, 16, seed: 8)})).assets[a1.ref.id]!.status, AssetStatus.damaged);
    });

    test('export for sharing embeds what the host provided: the file then stands alone', () {
      final fromHost = decodeDocumentBinary(encodeDocumentBinary(d, embedAssets: false), assetSource: _Host({'att-42': a1.bytes!}));
      final portable = encodeDocumentBinary(fromHost);
      expect(decodeDocumentBinary(portable).assets[a1.ref.id]!.bytes, a1.bytes);
    });
  });

  test('JSON text never contains image bytes; assets are listed as stored elsewhere', () {
    final a = imp(fakePng(8, 8));
    final json = encodeDocumentJson(doc([img('i1', a.ref)], AssetStore.empty.put(a)));
    expect(json, contains('"storage":"external"'));
    expect(decodeDocumentJson(json).assets[a.ref.id]!.status, AssetStatus.missing);
  });

  test('undo and redo of image elements need no asset change: the store keeps the asset; save keeps what is referenced', () {
    final a = imp(fakePng(8, 8));
    final store = AssetStore.empty.put(a);
    final ed = SketchEditor(doc([], store).scene);
    ed.apply(Edits.add('L', img('i1', a.ref)));
    ed.apply(Edits.remove(ed.scene, ['i1']));
    expect(encodeDocumentBinaryWithReport(doc([], store).copyWith(scene: ed.scene)).$2.dropped, [a.ref.id]);
    ed.undo();
    final (bytes, report) = encodeDocumentBinaryWithReport(doc([], store).copyWith(scene: ed.scene));
    expect(report.embedded, [a.ref.id]);
    expect(decodeDocumentBinary(bytes).assets[a.ref.id]!.usable, isTrue);
    ed.redo();
    expect(ed.scene.element('i1'), isNull);
  });

  test('store: the same content is stored once; usable bytes are not replaced by an unresolved entry', () {
    final a = imp(fakePng(8, 8));
    var s = AssetStore.empty.put(a).put(imp(Uint8List.fromList(a.bytes!)));
    expect(s.length, 1);
    s = s.put(StoredAsset(a.ref, null, AssetStatus.missing));
    expect(s[a.ref.id]!.usable, isTrue);
    expect(dataUrisFrom(s)(a.ref), startsWith('data:image/png;base64,'));
  });
}

bool _eq(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

class _Host implements AssetSource {
  _Host(this.byKey);
  final Map<String, Uint8List> byKey;
  final asked = <(String, String?)>[];
  @override
  Uint8List? bytesFor(AssetRef ref, {String? hostKey}) {
    asked.add((ref.id, hostKey));
    return byKey[hostKey];
  }
}

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:sketch_engine/sketch_engine.dart';
import 'package:test/test.dart';

import 'helpers.dart';

Scene strokes(int n, {double Function(int)? width, BrushConfig? brush}) {
  final rng = math.Random(3);
  final els = <String, Element>{};
  for (var i = 0; i < n; i++) {
    final s = randomStroke(rng, 's$i');
    els[s.id] = s.copyWith(brush: (brush ?? const BrushConfig()).copyWith(width: width?.call(i) ?? 4));
  }
  return Scene(layers: [Layer(id: 'layer-1', elementIds: els.keys.toList())], elements: els);
}

void main() {
  group('brush style table', () {
    test('strokes with the same style share one table entry; only width may differ per stroke', () {
      final scene = strokes(50, width: (i) => 2.0 + (i % 5));
      final json = documentToJson(docOf(scene));
      final table = json['brushes']! as List<Object?>;
      expect(table.length, 1, reason: 'one style, five widths');
      final els = (json['elements']! as List<Object?>).cast<Map<String, Object?>>();
      expect(els.where((e) => e.containsKey('brushOverride')).length, greaterThan(30), reason: 'widths other than the first are overrides');
      expect(els.every((e) => e['brush'] == 0), isTrue);
      final back = decodeDocumentJson(encodeDocumentJson(docOf(scene))).scene;
      for (final e in scene.elements.values.whereType<InkStrokeElement>()) {
        expect((back.element(e.id)! as InkStrokeElement).brush, e.brush, reason: e.id);
      }
    });

    test('different styles get different entries and round-trip exactly', () {
      final rng = math.Random(9);
      final els = <String, Element>{};
      for (var i = 0; i < 30; i++) {
        final b = BrushConfig.forType(BrushType.values[i % 4], width: 1.5 + i % 3).copyWith(smoothing: SmoothingConfig(strategy: SmoothingStrategy.values[i % 3]), pressureResponse: PressureResponse(gamma: 0.5 + (i % 2)));
        els['s$i'] = randomStroke(rng, 's$i').copyWith(brush: b);
      }
      final scene = Scene(layers: [Layer(id: 'layer-1', elementIds: els.keys.toList())], elements: els);
      final table = documentToJson(docOf(scene))['brushes']! as List<Object?>;
      expect(table.length, greaterThan(1));
      expect(table.length, lessThan(30));
      expect(sceneText(decodeDocumentBinary(encodeDocumentBinary(docOf(scene))).scene), sceneText(scene));
    });

    test('the structure shrinks a lot against one inline brush per stroke', () {
      final scene = strokes(500);
      final withTable = utf8.encode(jsonEncode(documentToJson(docOf(scene), ink: _NoInk()))).length;
      var inlineBrushBytes = 0;
      for (final e in scene.elements.values.whereType<InkStrokeElement>()) {
        inlineBrushBytes += utf8.encode(jsonEncode(e.brush.toJson())).length;
      }
      final tableBytes = utf8.encode(jsonEncode(documentToJson(docOf(scene))['brushes'])).length;
      // ignore: avoid_print
      print('structure with table: $withTable bytes; brush data inline would add $inlineBrushBytes, the table holds $tableBytes');
      expect(tableBytes * 50, lessThan(inlineBrushBytes));
    });

    test('a brush index outside the table is rejected with its path; an inline brush object is still accepted', () {
      final json = documentToJson(docOf(strokes(3)));
      final els = (json['elements']! as List<Object?>).cast<Map<String, Object?>>();
      els[0]['brush'] = 7;
      expect(() => documentFromJson(json), throwsA(isA<SketchFormatException>().having((e) => e.problems.first.path, 'path', r'$.elements[0].brush')));
      final ok = documentToJson(docOf(strokes(3)));
      final e0 = (ok['elements']! as List<Object?>).cast<Map<String, Object?>>()[0];
      e0['brush'] = (ok['brushes']! as List<Object?>).first;
      expect(documentFromJson(ok).scene.elements.length, 3);
    });
  });

  group('compatibility behavior', () {
    test('a document requiring an unknown feature is refused, not partly loaded', () {
      final json = documentToJson(docOf(strokes(2)))..['requires'] = ['tile-index', 'text-v2'];
      expect(() => documentFromJson(json), throwsA(isA<UnsupportedFeature>().having((e) => e.features, 'features', ['tile-index', 'text-v2'])));
      expect(documentToJson(docOf(strokes(2)))['requires'], isEmpty);
    });

    test('unknown element types are errors, never silently dropped', () {
      final json = documentToJson(docOf(strokes(3)));
      (json['elements']! as List<Object?>).cast<Map<String, Object?>>()[1]['type'] = 'mindmap-node';
      expect(() => documentFromJson(json), throwsA(isA<SketchFormatException>().having((e) => e.problems.map((p) => p.code), 'codes', contains('unknown-type'))));
    });
  });

  group('container blocks', () {
    test('every block has its own CRC; a damaged block is caught on its own even when the file CRC is skipped', () {
      final bytes = encodeDocumentBinary(docOf(strokes(20)));
      final r = SketchBinaryReader.open(bytes);
      final victim = r.blockInfo(7);
      final damaged = Uint8List.fromList(bytes)..[victim.offset + victim.length ~/ 2] ^= 0x04;
      final d = SketchBinaryReader.open(damaged, verifyChecksum: false);
      expect(d.readBlob(6).length, greaterThan(0), reason: 'other blocks are unaffected');
      expect(() => d.readBlob(7), throwsA(isA<SketchFormatException>().having((e) => e.problems.first.code, 'code', 'block-checksum')));
      expect(() => SketchBinaryReader.open(damaged), throwsA(isA<SketchFormatException>()), reason: 'the whole-file CRC also catches it');
      // Verification can be turned off per reader, for callers that already trust the storage.
      expect(SketchBinaryReader.open(damaged, verifyChecksum: false, verifyBlocks: false).blobCount, 20);
    });

    test('table entries that lie are caught: length past the end, lengths that do not add up', () {
      final bytes = encodeDocumentBinary(docOf(strokes(5)));
      final structLen = ByteData.sublistView(bytes).getUint32(8, Endian.little);
      final tableAt = 12 + structLen + 4;
      final lied = Uint8List.fromList(bytes);
      ByteData.sublistView(lied).setUint32(tableAt, 0x7FFFFFFF, Endian.little);
      expect(() => SketchBinaryReader.open(lied, verifyChecksum: false), throwsA(isA<SketchFormatException>().having((e) => e.problems.first.code, 'code', 'length-mismatch')));
      final huge = Uint8List.fromList(bytes);
      ByteData.sublistView(huge).setUint32(12 + structLen, 0xFFFFFFF, Endian.little);
      expect(() => SketchBinaryReader.open(huge, verifyChecksum: false), throwsA(isA<SketchFormatException>().having((e) => e.problems.first.code, 'code', 'truncated')));
    });

    test('a structure that points at a missing block is a reference error with a path', () {
      final bytes = encodeDocumentBinary(docOf(strokes(3)));
      final r = SketchBinaryReader.open(bytes);
      final els = (r.structure['elements']! as List<Object?>).cast<Map<String, Object?>>();
      ((els[0]['ink']!) as Map<String, Object?>)['blob'] = 99;
      expect(() => r.decodeDocument(), throwsA(isA<SketchFormatException>().having((e) => e.problems.first.code, 'code', 'bad-reference')));
    });

    test('opening reports where the time went, separately from decoding', () {
      final r = SketchBinaryReader.open(encodeDocumentBinary(docOf(strokes(200))));
      expect(r.openTimings.totalMicros, greaterThanOrEqualTo(0));
      expect(r.openTimings.checksumMicros + r.openTimings.structureMicros + r.openTimings.tableMicros, r.openTimings.totalMicros);
      expect(SketchBinaryReader.open(encodeDocumentBinary(docOf(strokes(5))), verifyChecksum: false).openTimings.checksumMicros, 0);
    });

    test('parts: unchanged blocks can be kept and one replaced without touching the others', () {
      final scene = strokes(30);
      final doc = docOf(scene);
      final whole = encodeDocumentBinary(doc);
      final parts = encodeDocumentParts(doc);
      expect(assembleContainer(parts), whole, reason: 'assembling the parts reproduces the container');

      final id = scene.elements.keys.elementAt(12);
      final changed = SketchEditor(scene)..apply(ReplaceElement((scene.element(id)! as InkStrokeElement).copyWith(ink: InkData.fromSamples([const StrokeSample(0, 0, 0), const StrokeSample(9, 9, 1)]))));
      final newParts = encodeDocumentParts(doc.copyWith(scene: changed.scene));
      var same = 0;
      for (var i = 0; i < parts.blocks.length; i++) {
        if (_eq(parts.blocks[i], newParts.blocks[i])) same++;
      }
      expect(same, 29, reason: 'only the edited stroke has a new block');
      // A host that kept the 29 old blocks and stored only the new one assembles the same container.
      final merged = ContainerParts(newParts.structure, [for (var i = 0; i < parts.blocks.length; i++) i == 12 ? newParts.blocks[i] : parts.blocks[i]]);
      expect(assembleContainer(merged), assembleContainer(newParts));
      expect(SketchBinaryReader.open(whole).toParts().blocks.length, 30);
    });
  });
}

bool _eq(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

class _NoInk implements InkSink {
  @override
  Object? encode(InkStrokeElement e) => {'blob': 0, 'count': e.ink.length};
}

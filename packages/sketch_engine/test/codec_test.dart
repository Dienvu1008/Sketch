import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:sketch_engine/sketch_engine.dart';
import 'package:test/test.dart';

import 'helpers.dart';

double f32(double v) => (Float32List(1)..[0] = v)[0];

Scene sampleScene({int seed = 1, int count = 40}) {
  final rng = math.Random(seed);
  final e = SketchEditor(Scene.empty());
  for (var i = 0; i < count; i++) {
    e.apply(Edits.add('layer-1', randomElement(rng, 'e$i')));
  }
  e.apply(const AddLayer(Layer(id: 'L2', name: 'Second', opacity: 0.5)));
  e.apply(Edits.group(e.scene, 'grp', ['e1', 'e2', 'e3']));
  e.apply(Edits.moveToLayer(e.scene, ['e5'], 'L2'));
  return e.scene;
}

InkData extreme() {
  final rng = math.Random(7);
  final s = <StrokeSample>[];
  for (var i = 0; i < 5000; i++) {
    s.add(StrokeSample(
      (rng.nextDouble() - 0.5) * 1e6,
      (rng.nextDouble() - 0.5) * 1e6,
      i * 8333 + rng.nextInt(50) - 25 + (i == 100 ? -9000000000000 : 0),
      pressure: i % 3 == 0 ? f32(rng.nextDouble()) : (i % 3 == 1 ? rng.nextDouble() : null),
      tilt: i % 5 == 0 ? rng.nextDouble() * math.pi / 2 : null,
      azimuth: i % 7 == 0 ? rng.nextDouble() * 2 * math.pi : null,
    ));
  }
  s.addAll(const [
    StrokeSample(-0.0, 5e-324, 0, pressure: 5e-324),
    StrokeSample(1.7976931348623157e308 / 2, -1.7976931348623157e308 / 2, 9223372036854775807, pressure: 1.0),
    StrokeSample(0.1 + 0.2, 1 / 3, -9223372036854775807, pressure: 1 / 3, tilt: 0.0, azimuth: 0.0),
  ]);
  return InkData.fromSamples(s);
}

void main() {
  group('sample block (binary)', () {
    test('exact round trip of 5,003 samples with float32-origin pressures, sparse optional columns and extreme values', () {
      final d = extreme();
      final back = decodeSampleBlock(encodeSampleBlock(d));
      expect(back.contentEquals(d), isTrue);
      for (var i = 0; i < d.length; i++) {
        expect(back.x[i].toString(), d.x[i].toString());
        expect(back.t[i], d.t[i]);
      }
      expect(back.x[5000].isNegative, isTrue, reason: '-0.0 survives');
      expect(back.y[5000], 5e-324);
    });

    test('deterministic bytes', () {
      final d = extreme();
      expect(encodeSampleBlock(d), encodeSampleBlock(InkData.fromSamples(d.toSamples())));
    });

    test('each optional column in each mode: absent, all present, sparse', () {
      for (final mode in ['none', 'all', 'sparse']) {
        final s = [
          for (var i = 0; i < 19; i++)
            StrokeSample(i * 1.0, i * 2.0, i * 10,
                pressure: mode == 'none' ? null : (mode == 'all' || i.isEven ? i / 19 : null), tilt: mode == 'all' ? 0.1 * i : null, azimuth: mode == 'sparse' && i == 7 ? 2.5 : null)
        ];
        final d = InkData.fromSamples(s);
        final back = decodeSampleBlock(encodeSampleBlock(d));
        expect(back.toSamples(), s, reason: mode);
        expect(back.contentEquals(d), isTrue);
      }
    });

    test('empty and single-sample strokes', () {
      expect(decodeSampleBlock(encodeSampleBlock(InkData.fromSamples(const []))).length, 0);
      final one = InkData.fromSamples([const StrokeSample(3, 4, 5, pressure: 0.5)]);
      expect(decodeSampleBlock(encodeSampleBlock(one)).contentEquals(one), isTrue);
    });

    test('every truncation of a block fails with a SketchFormatException, never anything else', () {
      final bytes = encodeSampleBlock(InkData.fromSamples([for (var i = 0; i < 30; i++) StrokeSample(i * 1.5, i * 2.0, i * 8000, pressure: i.isEven ? 0.5 : null, tilt: 0.2)]));
      for (var cut = 0; cut < bytes.length; cut++) {
        expect(() => decodeSampleBlock(Uint8List.sublistView(bytes, 0, cut)), throwsA(isA<SketchFormatException>()), reason: 'cut at $cut of ${bytes.length}');
      }
    });

    test('corrupt headers: reserved flags, undefined mode, newer version, trailing bytes, oversize count', () {
      final good = encodeSampleBlock(InkData.fromSamples([const StrokeSample(0, 0, 0)]));
      Uint8List patched(int i, int v) => Uint8List.fromList(good)..[i] = v;
      expect(() => decodeSampleBlock(patched(1, 0x40)), throwsA(isA<SketchFormatException>()));
      expect(() => decodeSampleBlock(patched(1, 0x03)), throwsA(isA<SketchFormatException>()));
      expect(() => decodeSampleBlock(patched(0, 2)), throwsA(isA<UnsupportedFormatVersion>()));
      expect(() => decodeSampleBlock(patched(0, 0)), throwsA(isA<SketchFormatException>()));
      expect(() => decodeSampleBlock(Uint8List.fromList([...good, 9])), throwsA(isA<SketchFormatException>()));
      expect(() => decodeSampleBlock(Uint8List.fromList([1, 0, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x7F])), throwsA(isA<SketchFormatException>()));
    });

    test('non-finite coordinates in the bytes are rejected', () {
      final bytes = encodeSampleBlock(InkData.fromSamples([const StrokeSample(1, 2, 3)]));
      final bd = ByteData.sublistView(bytes);
      bd.setFloat64(3, double.nan, Endian.little);
      expect(() => decodeSampleBlock(bytes), throwsA(isA<SketchFormatException>()));
    });

    test('a fuzz of random byte flips never throws anything but SketchFormatException/UnsupportedFormatVersion', () {
      final rng = math.Random(99);
      final good = encodeSampleBlock(extreme());
      var rejected = 0, accepted = 0;
      for (var i = 0; i < 300; i++) {
        final b = Uint8List.fromList(good);
        for (var k = 0; k < 1 + rng.nextInt(4); k++) {
          b[rng.nextInt(math.min(b.length, 200))] ^= 1 << rng.nextInt(8);
        }
        try {
          decodeSampleBlock(b);
          accepted++;
        } on SketchFormatException {
          rejected++;
        } on UnsupportedFormatVersion {
          rejected++;
        }
      }
      expect(rejected + accepted, 300);
    });
  });

  group('JSON document', () {
    test('deterministic: encode, decode, encode gives the same text', () {
      final doc = docOf(sampleScene());
      final a = encodeDocumentJson(doc);
      final b = encodeDocumentJson(decodeDocumentJson(a));
      expect(b, a);
      expect(encodeDocumentJson(doc), a);
    });

    test('every element type and every sample value survives exactly', () {
      final scene = sampleScene(seed: 5, count: 60);
      final back = decodeDocumentJson(encodeDocumentJson(docOf(scene))).scene;
      expect(back.elements.length, scene.elements.length);
      for (final e in scene.elements.values.whereType<InkStrokeElement>()) {
        expect((back.element(e.id)! as InkStrokeElement).ink.contentEquals(e.ink), isTrue, reason: e.id);
      }
      expect(sceneText(back), sceneText(scene));
    });

    test('pressure is stored unrounded', () {
      const p = 0.1234567890123456;
      final s = Scene.empty().withElements({'s': stroke('s', [const StrokeSample(0, 0, 0, pressure: p), const StrokeSample(1, 1, 1, pressure: p)])}).withLayers([
        const Layer(id: 'layer-1', elementIds: ['s'])
      ]);
      final text = encodeDocumentJson(docOf(s));
      expect(text, contains('0.1234567890123456'));
      expect(((decodeDocumentJson(text).scene.element('s')! as InkStrokeElement).ink.pressure![0]), p);
    });

    test('unknown members are preserved on elements, layers and the document', () {
      final json = documentToJson(docOf(sampleScene(count: 8)));
      json['futureDocField'] = {'a': 1};
      (json['layers']! as List<Object?>).cast<Map<String, Object?>>().first['futureLayerField'] = [1, 2];
      (json['elements']! as List<Object?>).cast<Map<String, Object?>>().first['futureElementField'] = 'x';
      final doc = documentFromJson(json);
      final again = documentToJson(doc);
      expect(again['futureDocField'], {'a': 1});
      expect((again['layers']! as List<Object?>).cast<Map<String, Object?>>().first['futureLayerField'], [1, 2]);
      expect((again['elements']! as List<Object?>).cast<Map<String, Object?>>().first['futureElementField'], 'x');
    });

    test('newer format versions are refused, not downgraded', () {
      final json = documentToJson(docOf(Scene.empty()))..['formatVersion'] = 2;
      expect(() => documentFromJson(json), throwsA(isA<UnsupportedFormatVersion>().having((e) => e.found, 'found', 2)));
    });

    test('migrations run in sequence from older versions', () {
      final json = documentToJson(docOf(sampleScene(count: 8)));
      // A pretend version 0 that named "layers" differently.
      json['formatVersion'] = 0;
      json['layerList'] = json.remove('layers');
      final doc = documentFromJson(json, migrations: {
        0: (m) {
          final out = {...m};
          out['layers'] = out.remove('layerList');
          out['formatVersion'] = 1;
          return out;
        }
      });
      expect(doc.scene.layers, isNotEmpty);
      expect(() => documentFromJson(json), throwsA(isA<SketchFormatException>()), reason: 'no migration registered');
    });

    test('malformed input reports every problem with a path and does not repair anything', () {
      final json = documentToJson(docOf(sampleScene(count: 8)));
      final els = (json['elements']! as List<Object?>).cast<Map<String, Object?>>();
      els[0]['frame'] = [1, 2];
      els[1]['type'] = 'hologram';
      json['createdAt'] = 'yesterday';
      try {
        documentFromJson(json);
        fail('expected failure');
      } on SketchFormatException catch (e) {
        final paths = e.problems.map((p) => p.path).toList();
        expect(paths, containsAll([r'$.elements[0].frame', r'$.elements[1].type', r'$.createdAt']));
      }
    });

    test('invalid scene content is rejected after decoding (dangling reference, duplicate ids, bad numbers)', () {
      final json = documentToJson(docOf(sampleScene(count: 8)));
      ((json['layers']! as List<Object?>).first! as Map<String, Object?>)['elements'] = ['missing-id'];
      expect(() => documentFromJson(json), throwsA(isA<SketchFormatException>()));

      final dup = documentToJson(docOf(sampleScene(count: 8)));
      final els = (dup['elements']! as List<Object?>);
      els.add(Map<String, Object?>.of(els.first! as Map<String, Object?>));
      expect(() => documentFromJson(dup), throwsA(isA<SketchFormatException>()));

      final text = encodeDocumentJson(docOf(Scene.empty().withElements({'t': const TextElement(id: 't', text: 'x', frame: Frame(2e9, 0))}).withLayers([
        const Layer(id: 'layer-1', elementIds: ['t'])
      ])));
      expect(() => decodeDocumentJson(text), throwsA(isA<SketchFormatException>()), reason: 'coordinate beyond the limit');
    });

    test('garbage and wrong roots', () {
      expect(() => decodeDocumentJson('not json'), throwsA(isA<SketchFormatException>()));
      expect(() => decodeDocumentJson('[1,2]'), throwsA(isA<SketchFormatException>()));
      expect(() => decodeDocumentJson('{"format":"other","formatVersion":1}'), throwsA(isA<SketchFormatException>()));
    });
  });

  group('binary container', () {
    test('round trip equals the JSON round trip; deterministic bytes', () {
      final doc = docOf(sampleScene(seed: 3, count: 80));
      final bytes = encodeDocumentBinary(doc);
      expect(encodeDocumentBinary(doc), bytes);
      final back = decodeDocumentBinary(bytes);
      expect(sceneText(back.scene), sceneText(doc.scene));
      expect(encodeDocumentBinary(back), bytes, reason: 're-encoding a decoded document gives identical bytes');
    });

    test('partial loading: one stroke can be read without decoding the others', () {
      final scene = sampleScene(seed: 4, count: 80);
      final r = SketchBinaryReader.open(encodeDocumentBinary(docOf(scene)));
      expect(r.strokeIds, isNotEmpty);
      final id = r.strokeIds[r.strokeIds.length ~/ 2];
      expect(r.readStroke(id).contentEquals((scene.element(id)! as InkStrokeElement).ink), isTrue);
      expect(() => r.readStroke('nope'), throwsA(isA<SketchFormatException>()));
      expect(() => r.readBlob(r.blobCount), throwsA(isA<SketchFormatException>()));
    });

    test('moving a stroke leaves its sample block byte-identical (cheap revisions and sync)', () {
      final scene = sampleScene(seed: 6, count: 30);
      final id = scene.elements.values.whereType<InkStrokeElement>().first.id;
      final moved = SketchEditor(scene)..apply(Edits.translate(scene, [id], 10, 10));
      final a = SketchBinaryReader.open(encodeDocumentBinary(docOf(scene))), b = SketchBinaryReader.open(encodeDocumentBinary(docOf(moved.scene)));
      expect(a.blobCount, b.blobCount);
      for (var i = 0; i < a.blobCount; i++) {
        expect(encodeSampleBlock(a.readBlob(i)), encodeSampleBlock(b.readBlob(i)));
      }
    });

    test('corruption: checksum, magic, versions, flags, truncation at every length', () {
      final good = encodeDocumentBinary(docOf(sampleScene(seed: 8, count: 10)));
      expect(() => SketchBinaryReader.open(Uint8List.fromList(good)..[good.length ~/ 2] ^= 0x10), throwsA(isA<SketchFormatException>().having((e) => e.problems.first.code, 'code', 'checksum')));
      expect(() => SketchBinaryReader.open(Uint8List.fromList(good)..[0] = 0), throwsA(isA<SketchFormatException>()));
      expect(() => SketchBinaryReader.open(Uint8List.fromList(good)..[4] = 9), throwsA(isA<UnsupportedFormatVersion>()));
      expect(() => SketchBinaryReader.open(Uint8List.fromList(good)..[6] = 1), throwsA(isA<SketchFormatException>()));
      for (var cut = 0; cut < good.length; cut += math.max(1, good.length ~/ 400)) {
        expect(() => SketchBinaryReader.open(Uint8List.sublistView(good, 0, cut)), throwsA(isA<SketchFormatException>()), reason: 'cut $cut');
      }
    });

    test('with the checksum check off, damaged sample data still fails safely or decodes to a valid document', () {
      final rng = math.Random(5);
      final good = encodeDocumentBinary(docOf(sampleScene(seed: 9, count: 20)));
      for (var i = 0; i < 200; i++) {
        final b = Uint8List.fromList(good);
        b[rng.nextInt(b.length - 4)] ^= 1 << rng.nextInt(8);
        try {
          SketchBinaryReader.open(b, verifyChecksum: false).decodeDocument();
        } on SketchFormatException {
          // fine
        } on UnsupportedFormatVersion {
          // fine
        }
      }
    });

    test('CRC-32 matches the standard check value', () {
      expect(crc32(Uint8List.fromList(utf8.encode('123456789'))), 0xCBF43926);
    });
  });
}

// Storage encoding comparison. Run AOT for meaningful timings:
//   dart compile exe benchmark/storage_bench.dart -o build/storage_bench.exe && build/storage_bench.exe
//
// Variants (all lossless, all keep full float64 coordinates, pressure, tilt, azimuth and int64 timestamps):
//   json      canonical JSON document, samples as [x,y,t,p,tilt,az] arrays
//   fixed64   per stroke: count + fixed-width records of 6 x 8 bytes (x,y,t,pressure,tilt,azimuth; NaN = absent)
//   ssb       the engine's chunked columnar block (flags, presence bitmaps, varint timestamp deltas)
//   ssb-xor   ssb with float64 columns XORed against the previous value (bench-local transform, lossless)
// Each also with gzip (dart:io, level 6), because compression belongs to the storage layer, not the engine.
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:sketch_engine/sketch_engine.dart';

import 'gen.dart';

int _fnv(Uint8List b) {
  var h = 0xcbf29ce484222325;
  for (final x in b) {
    h = ((h ^ x) * 0x100000001b3) & 0x7FFFFFFFFFFFFFFF;
  }
  return h;
}

Uint8List fixed64(InkData d) {
  final n = d.length;
  final out = Uint8List(4 + n * 48);
  final bd = ByteData.sublistView(out);
  bd.setUint32(0, n, Endian.little);
  var o = 4;
  for (var i = 0; i < n; i++) {
    bd.setFloat64(o, d.x[i], Endian.little);
    bd.setFloat64(o + 8, d.y[i], Endian.little);
    bd.setInt64(o + 16, d.t[i], Endian.little);
    bd.setFloat64(o + 24, d.pressure?[i] ?? double.nan, Endian.little);
    bd.setFloat64(o + 32, d.tilt?[i] ?? double.nan, Endian.little);
    bd.setFloat64(o + 40, d.azimuth?[i] ?? double.nan, Endian.little);
    o += 48;
  }
  return out;
}

InkData unfixed64(Uint8List b) {
  final bd = ByteData.sublistView(b);
  final n = bd.getUint32(0, Endian.little);
  final x = Float64List(n), y = Float64List(n), p = Float64List(n), tl = Float64List(n), az = Float64List(n);
  final t = Int64List(n);
  var o = 4;
  for (var i = 0; i < n; i++) {
    x[i] = bd.getFloat64(o, Endian.little);
    y[i] = bd.getFloat64(o + 8, Endian.little);
    t[i] = bd.getInt64(o + 16, Endian.little);
    p[i] = bd.getFloat64(o + 24, Endian.little);
    tl[i] = bd.getFloat64(o + 32, Endian.little);
    az[i] = bd.getFloat64(o + 40, Endian.little);
    o += 48;
  }
  return InkData.fromColumns(x: x, y: y, t: t, pressure: p, tilt: tl, azimuth: az);
}

/// ssb with float columns replaced by value XOR previous value (bit patterns). Lossless and reversible.
Uint8List ssbXor(InkData d) {
  final n = d.length;
  Float64List xor(Float64List c) {
    final out = Float64List(n);
    final src = Uint64List.view(c.buffer, c.offsetInBytes, n), dst = Uint64List.view(out.buffer);
    var prev = 0;
    for (var i = 0; i < n; i++) {
      dst[i] = src[i] ^ prev;
      prev = src[i];
    }
    return out;
  }

  // Build a block with the transformed columns. Transformed values can be NaN/Inf patterns, so bypass InkData's checks
  // by encoding the raw bytes: header from the normal encoder, then re-encode columns.
  final plain = encodeSampleBlock(d);
  final bd = ByteData.sublistView(plain);
  final out = Uint8List.fromList(plain);
  final obd = ByteData.sublistView(out);
  // Header: version, flags, varint count. Count is <= 3 bytes for our sizes.
  var o = 2;
  while (plain[o] & 0x80 != 0) {
    o++;
  }
  o++;
  void xorColumn(Float64List c) {
    final x = xor(c);
    for (var i = 0; i < n; i++) {
      obd.setFloat64(o + i * 8, x[i], Endian.little);
    }
  }

  xorColumn(Float64List.fromList([for (var i = 0; i < n; i++) bd.getFloat64(o + i * 8, Endian.little)]));
  o += n * 8;
  xorColumn(Float64List.fromList([for (var i = 0; i < n; i++) bd.getFloat64(o + i * 8, Endian.little)]));
  return out;
}

double ms(Stopwatch s) => s.elapsedMicroseconds / 1000.0;

T best<T>(int runs, T Function() f, void Function(double) record) {
  late T r;
  var min = double.infinity;
  for (var i = 0; i < runs; i++) {
    final sw = Stopwatch()..start();
    r = f();
    if (ms(sw) < min) min = ms(sw);
  }
  record(min);
  return r;
}

class Row {
  Row(this.name, this.bytes, this.encMs, this.decMs, [this.gzBytes, this.gzEncMs, this.gzDecMs]);
  final String name;
  final int bytes;
  final double encMs, decMs;
  final int? gzBytes;
  final double? gzEncMs, gzDecMs;
}

void main(List<String> args) {
  final out = StringBuffer();
  void p(String s) {
    stdout.writeln(s);
    out.writeln(s);
  }

  final datasets = <String, GenSpec>{
    'realistic (full-entropy xy, float32 pressure)': const GenSpec(strokes: 10000),
    'realistic + tilt/azimuth': const GenSpec(strokes: 10000, withTiltAzimuth: true),
    'best case (xy on a 1/64 grid)': const GenSpec(strokes: 10000, quantizedCoords: true),
  };
  p('storage_bench ${DateTime.now().toIso8601String()}  ${Platform.operatingSystem} ${Platform.operatingSystemVersion}  cpus=${Platform.numberOfProcessors}');
  p('Synthetic data (see benchmark/gen.dart), 10,000 strokes, mean 100 samples at 120 Hz. Real device captures are pending (device checklist).');
  for (final e in datasets.entries) {
    final scene = genScene(e.value);
    final strokes = scene.elements.values.whereType<InkStrokeElement>().toList();
    final samples = strokes.fold<int>(0, (a, s) => a + s.ink.length);
    p('\n== ${e.key}: ${strokes.length} strokes, $samples samples');
    final rows = <Row>[];
    final doc = genDoc(e.value);

    // json: whole document
    double enc = 0, dec = 0;
    final jsonText = best(3, () => encodeDocumentJson(doc), (v) => enc = v);
    final jsonBytes = utf8.encode(jsonText);
    best(3, () => decodeDocumentJson(jsonText), (v) => dec = v);
    var gzEnc = 0.0, gzDec = 0.0;
    final jsonGz = best(2, () => gzip.encode(jsonBytes), (v) => gzEnc = v);
    best(2, () => gzip.decode(jsonGz), (v) => gzDec = v);
    rows.add(Row('json (whole document)', jsonBytes.length, enc, dec, jsonGz.length, gzEnc, gzDec));

    // sample payloads only for the binary variants (structure is the same small JSON for all)
    for (final v in ['fixed64', 'ssb', 'ssb-xor']) {
      late List<Uint8List> blobs;
      double enc2 = 0, dec2 = 0;
      blobs = best(3, () => [for (final s in strokes) v == 'fixed64' ? fixed64(s.ink) : (v == 'ssb' ? encodeSampleBlock(s.ink) : ssbXor(s.ink))], (x) => enc2 = x);
      final total = blobs.fold<int>(0, (a, b) => a + b.length);
      if (v == 'ssb-xor') {
        // Decoding = ssb decode + one prefix-XOR pass over the x and y columns; both are timed.
        var plainMs = 0.0, passMs = 0.0;
        final plain = [for (final s in strokes) encodeSampleBlock(s.ink)];
        best(3, () => [for (final b in plain) decodeSampleBlock(b)], (x) => plainMs = x);
        best(3, () {
          for (final s in strokes) {
            for (final c in [s.ink.x, s.ink.y]) {
              final u = Uint64List.view(c.buffer, c.offsetInBytes, c.length);
              var prev = 0;
              for (var i = 0; i < u.length; i++) {
                prev ^= u[i];
                u[i] = prev;
              }
              prev = 0;
              for (var i = 0; i < u.length; i++) {
                final orig = u[i] ^ prev;
                prev = u[i];
                u[i] = orig;
              }
            }
          }
        }, (x) => passMs = x / 2);
        dec2 = plainMs + passMs;
      } else {
        best(3, () => [for (final b in blobs) v == 'fixed64' ? unfixed64(b) : decodeSampleBlock(b)], (x) => dec2 = x);
      }
      final all = BytesBuilder(copy: false);
      for (final b in blobs) {
        all.add(b);
      }
      final cat = all.takeBytes();
      final gz = best(2, () => gzip.encode(cat), (x) => gzEnc = x);
      best(2, () => gzip.decode(gz), (x) => gzDec = x);
      rows.add(Row('$v (samples only)', total, enc2, dec2, gz.length, gzEnc, gzDec));
    }

    // whole-document container
    double encC = 0, decC = 0;
    final container = best(3, () => encodeDocumentBinary(doc), (x) => encC = x);
    best(3, () => decodeDocumentBinary(container), (x) => decC = x);
    final cgz = best(2, () => gzip.encode(container), (x) => gzEnc = x);
    best(2, () => gzip.decode(cgz), (x) => gzDec = x);
    rows.add(Row('container (whole document, ssb + CRC)', container.length, encC, decC, cgz.length, gzEnc, gzDec));

    p('${'variant'.padRight(40)} ${'MB'.padLeft(8)} ${'B/sample'.padLeft(9)} ${'enc ms'.padLeft(8)} ${'dec ms'.padLeft(8)} | ${'gz MB'.padLeft(8)} ${'gz B/smp'.padLeft(9)} ${'gz enc ms'.padLeft(10)} ${'gz dec ms'.padLeft(10)}');
    for (final r in rows) {
      p('${r.name.padRight(40)} ${(r.bytes / 1048576).toStringAsFixed(2).padLeft(8)} ${(r.bytes / samples).toStringAsFixed(1).padLeft(9)} ${r.encMs.toStringAsFixed(0).padLeft(8)} ${r.decMs.toStringAsFixed(0).padLeft(8)} | ${(r.gzBytes! / 1048576).toStringAsFixed(2).padLeft(8)} ${(r.gzBytes! / samples).toStringAsFixed(1).padLeft(9)} ${r.gzEncMs!.toStringAsFixed(0).padLeft(10)} ${r.gzDecMs!.toStringAsFixed(0).padLeft(10)}');
    }

    if (e.key.startsWith('realistic (')) {
      // random access: read one stroke
      final reader = SketchBinaryReader.open(container);
      final ids = reader.strokeIds;
      final probe = ids[ids.length ~/ 2];
      final sw = Stopwatch()..start();
      for (var i = 0; i < 1000; i++) {
        reader.readStroke(probe);
      }
      final one = sw.elapsedMicroseconds / 1000.0;
      final open = best(3, () => SketchBinaryReader.open(container), (_) {});
      var openMs = 0.0;
      best(3, () => SketchBinaryReader.open(container), (x) => openMs = x);
      p('\nRandom access (container): open (CRC + structure JSON) ${openMs.toStringAsFixed(1)} ms, then read one stroke ${(one).toStringAsFixed(1)} us '
          '(structure scan included). JSON: reading one stroke needs the full decode (${dec.toStringAsFixed(0)} ms). strokes=${open.strokeIds.length}');

      // incremental update: what changes between revisions
      final base = doc;
      final added = SketchEditor(base.scene)..apply(Edits.add('layer-1', genStroke(math.Random(123), 'new', e.value, 3000, 0)));
      final moved = SketchEditor(base.scene)..apply(Edits.translate(base.scene, ['s100'], 5, 5));
      final edited = SketchEditor(base.scene)..apply(ReplaceElement((base.scene.element('s100')! as InkStrokeElement).copyWith(color: 0xFFFF0000)));
      final baseSet = _blobHashes(container).map((h) => h.$1).toSet();
      for (final c in [('add one stroke', added.scene), ('move one stroke', moved.scene), ('change one stroke color', edited.scene)]) {
        final next = encodeDocumentBinary(base.copyWith(scene: c.$2));
        final hashes = _blobHashes(next);
        final fresh = hashes.where((h) => !baseSet.contains(h.$1)).fold<int>(0, (a, h) => a + h.$2);
        final structure = SketchBinaryReader.open(next).structure;
        final structBytes = utf8.encode(jsonEncode(structure)).length;
        final jsonNext = utf8.encode(encodeDocumentJson(base.copyWith(scene: c.$2))).length;
        p('Revision after "${c.$1}": JSON rewrites ${(jsonNext / 1048576).toStringAsFixed(1)} MB; container needs ${(structBytes / 1024).toStringAsFixed(0)} KB structure + ${(fresh / 1024).toStringAsFixed(1)} KB of new sample blocks (other ${hashes.length - (fresh > 0 ? 1 : 0)} blocks are byte-identical to the previous revision)');
      }
    }
  }
  Directory('results').createSync(recursive: true);
  File('results/storage_bench.txt').writeAsStringSync(out.toString());
}

List<(int, int)> _blobHashes(Uint8List container) {
  final r = SketchBinaryReader.open(container);
  return [
    for (var i = 0; i < r.blobCount; i++)
      () {
        final b = encodeSampleBlock(r.readBlob(i));
        return (_fnv(b), b.length);
      }()
  ];
}

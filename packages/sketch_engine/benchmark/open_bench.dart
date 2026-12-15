// Cost of opening a container versus decoding strokes, and what each safety check costs.
//   dart compile exe benchmark/open_bench.dart -o build/open_bench.exe && build/open_bench.exe
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:sketch_engine/sketch_engine.dart';

import 'gen.dart';

double best(int runs, void Function() f) {
  var min = double.infinity;
  for (var i = 0; i < runs; i++) {
    final sw = Stopwatch()..start();
    f();
    min = math.min(min, sw.elapsedMicroseconds / 1000.0);
  }
  return min;
}

void main() {
  final out = StringBuffer();
  void p(String s) {
    stdout.writeln(s);
    out.writeln(s);
  }

  p('open_bench ${DateTime.now().toIso8601String()}  ${Platform.operatingSystem} ${Platform.operatingSystemVersion}  cpus=${Platform.numberOfProcessors}');
  p('Synthetic scenes (benchmark/gen.dart), AOT, best of 5 unless noted. Times in ms. "open" never decodes samples.');
  p('${'strokes'.padLeft(8)} ${'samples'.padLeft(10)} ${'file MB'.padLeft(8)} ${'struct KB'.padLeft(10)} | ${'open +CRC'.padLeft(10)} ${'(crc'.padLeft(7)} ${'struct'.padLeft(7)} ${'table)'.padLeft(7)} ${'open -CRC'.padLeft(10)} | ${'1 stroke us'.padLeft(12)} ${'1 stroke no-CRC us'.padLeft(19)} | ${'900 strokes'.padLeft(11)} ${'all strokes'.padLeft(12)} ${'whole doc'.padLeft(10)} | ${'save (encode)'.padLeft(14)}');
  for (final n in [1000, 10000, 50000]) {
    final spec = GenSpec(strokes: n, meanSamples: n >= 50000 ? 30 : 100);
    final doc = genDoc(spec);
    final bytes = encodeDocumentBinary(doc);
    final samples = doc.scene.elements.values.whereType<InkStrokeElement>().fold<int>(0, (a, e) => a + e.ink.length);
    final structLen = ByteData.sublistView(bytes).getUint32(8, Endian.little);
    final openCrc = best(5, () => SketchBinaryReader.open(bytes));
    final t = SketchBinaryReader.open(bytes).openTimings;
    final openNo = best(5, () => SketchBinaryReader.open(bytes, verifyChecksum: false));
    final r = SketchBinaryReader.open(bytes, verifyChecksum: false);
    final ids = r.strokeIds;
    final rng = math.Random(1);
    final probe = [for (var i = 0; i < 200; i++) ids[rng.nextInt(ids.length)]];
    final swOne = Stopwatch()..start();
    for (final id in probe) {
      r.readStroke(id);
    }
    final oneUs = swOne.elapsedMicroseconds / probe.length;
    final r2 = SketchBinaryReader.open(bytes, verifyChecksum: false, verifyBlocks: false);
    final swOne2 = Stopwatch()..start();
    for (final id in probe) {
      r2.readStroke(id);
    }
    final oneNoUs = swOne2.elapsedMicroseconds / probe.length;
    final viewport = best(5, () {
      for (var i = 0; i < 900; i++) {
        r.readBlob(i * (n ~/ 900));
      }
    });
    final all = best(3, () {
      for (var i = 0; i < r.blobCount; i++) {
        r.readBlob(i);
      }
    });
    final whole = best(3, () => SketchBinaryReader.open(bytes).decodeDocument());
    final save = best(3, () => encodeDocumentBinary(doc));
    p('${n.toString().padLeft(8)} ${samples.toString().padLeft(10)} ${(bytes.length / 1048576).toStringAsFixed(2).padLeft(8)} ${(structLen / 1024).toStringAsFixed(0).padLeft(10)} | ${openCrc.toStringAsFixed(1).padLeft(10)} ${(t.checksumMicros / 1000).toStringAsFixed(1).padLeft(7)} ${(t.structureMicros / 1000).toStringAsFixed(1).padLeft(7)} ${(t.tableMicros / 1000).toStringAsFixed(1).padLeft(7)} ${openNo.toStringAsFixed(1).padLeft(10)} | ${oneUs.toStringAsFixed(0).padLeft(12)} ${oneNoUs.toStringAsFixed(0).padLeft(19)} | ${viewport.toStringAsFixed(1).padLeft(11)} ${all.toStringAsFixed(1).padLeft(12)} ${whole.toStringAsFixed(1).padLeft(10)} | ${save.toStringAsFixed(1).padLeft(14)}');
  }
  Directory('results').createSync(recursive: true);
  File('results/open_bench.txt').writeAsStringSync(out.toString());
}

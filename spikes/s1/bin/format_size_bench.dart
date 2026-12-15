// How big is a scene on disk? JSON of raw samples vs gzip vs packed binary (lossless).
//   dart compile exe bin/format_size_bench.dart -o build/format_size_bench.exe && build/format_size_bench.exe
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:s1_spikes/core/generator.dart';
import 'package:s1_spikes/core/scene.dart';

/// Lossless columnar packing: per stroke, count, then float64 x, float64 y, float64 pressure (NaN = absent),
/// timestamps as varint deltas. No rounding of any value.
Uint8List pack(SpikeScene scene) {
  final b = BytesBuilder(copy: false);
  for (final item in scene.items) {
    if (item is! InkSceneItem) continue;
    final s = item.stroke.samples;
    final bd = ByteData(4 + s.length * 24);
    bd.setUint32(0, s.length);
    var o = 4;
    for (final x in s) {
      bd.setFloat64(o, x.x);
      bd.setFloat64(o + 8, x.y);
      bd.setFloat64(o + 16, x.pressure ?? double.nan);
      o += 24;
    }
    b.add(bd.buffer.asUint8List());
    final ts = BytesBuilder();
    var prev = 0;
    for (final x in s) {
      var d = x.tMicros - prev;
      prev = x.tMicros;
      while (d >= 0x80) {
        ts.addByte((d & 0x7F) | 0x80);
        d >>= 7;
      }
      ts.addByte(d);
    }
    b.add(ts.takeBytes());
  }
  return b.takeBytes();
}

void main() {
  final out = StringBuffer();
  void p(String s) {
    stdout.writeln(s);
    out.writeln(s);
  }

  p('${'strokes'.padLeft(8)} ${'samples'.padLeft(9)} ${'json MB'.padLeft(9)} ${'json+gzip MB'.padLeft(13)} ${'gzip ms'.padLeft(8)} ${'packed MB'.padLeft(10)} ${'packed+gzip MB'.padLeft(15)} ${'gunzip+parse ms'.padLeft(16)}');
  for (final n in [1000, 10000]) {
    final scene = generateScene(SceneSpec(strokes: n));
    final samples = scene.items.whereType<InkSceneItem>().fold<int>(0, (a, b) => a + b.stroke.samples.length);
    final json = utf8.encode(scene.encode());
    final sw = Stopwatch()..start();
    final gz = gzip.encode(json);
    final gzMs = sw.elapsedMilliseconds;
    final packed = pack(scene);
    final packedGz = gzip.encode(packed);
    sw
      ..reset()
      ..start();
    final back = jsonDecode(utf8.decode(gzip.decode(gz)));
    final ms = sw.elapsedMilliseconds;
    if (back == null) p('unreachable');
    String mb(int b) => (b / 1048576).toStringAsFixed(2).padLeft(9);
    p('${n.toString().padLeft(8)} ${samples.toString().padLeft(9)} ${mb(json.length)} ${mb(gz.length).padLeft(13)} ${gzMs.toString().padLeft(8)} ${mb(packed.length).padLeft(10)} ${mb(packedGz.length).padLeft(15)} ${ms.toString().padLeft(16)}');
  }
  Directory('results').createSync(recursive: true);
  File('results/format_size.txt').writeAsStringSync(out.toString());
}

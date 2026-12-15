import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:sketch_engine/sketch_engine.dart';

void main() {
  final out = StringBuffer('hash_bench ${DateTime.now().toIso8601String()} ${Platform.operatingSystem} AOT\n');
  final rng = math.Random(1);
  for (final mb in [1, 8, 32]) {
    final data = Uint8List.fromList(List.generate(mb * 1048576, (_) => rng.nextInt(256)));
    var best = double.infinity, bestCrc = double.infinity;
    for (var i = 0; i < 3; i++) {
      final sw = Stopwatch()..start();
      sha256(data);
      best = math.min(best, sw.elapsedMicroseconds / 1000);
      sw..reset()..start();
      crc32(data);
      bestCrc = math.min(bestCrc, sw.elapsedMicroseconds / 1000);
    }
    out.writeln('$mb MB: SHA-256 ${best.toStringAsFixed(1)} ms (${(mb * 1000 / best).toStringAsFixed(0)} MB/s), CRC-32 ${bestCrc.toStringAsFixed(1)} ms (${(mb * 1000 / bestCrc).toStringAsFixed(0)} MB/s)');
  }
  stdout.write(out);
  File('results/hash_bench.txt').writeAsStringSync(out.toString());
}

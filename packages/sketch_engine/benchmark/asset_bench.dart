// Storage measurements for ADR-0013 (S4-3): import (type check + SHA-256), SKCH write and read with asset blocks,
// container overhead, deduplication and damage handling. Pure Dart; run AOT:
//   dart compile exe benchmark/asset_bench.dart -o build/asset_bench.exe && build\asset_bench.exe
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:sketch_engine/sketch_engine.dart';

Uint8List fakePng(int w, int h, int bytes, int seed) {
  final rng = math.Random(seed);
  final out = Uint8List(bytes);
  out.setAll(0, [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52]);
  ByteData.sublistView(out)
    ..setUint32(16, w)
    ..setUint32(20, h);
  for (var i = 33; i < bytes; i++) {
    out[i] = rng.nextInt(256);
  }
  return out;
}

double ms(Stopwatch s) => s.elapsedMicroseconds / 1000;

void main() {
  final when = DateTime.utc(2026, 12, 16);
  final lines = <String>['asset_bench ${DateTime.now().toIso8601String()} ${Platform.operatingSystem} AOT'];
  SketchDocument doc(List<StoredAsset> assets, {int copies = 1}) {
    final els = <Element>[
      for (var k = 0; k < assets.length; k++)
        for (var c = 0; c < copies; c++) ImageElement(id: 'i$k-$c', asset: assets[k].ref, width: 400, height: 300, frame: Frame(k * 500.0, c * 400.0)),
    ];
    var store = AssetStore.empty;
    for (final a in assets) {
      store = store.put(a);
    }
    return SketchDocument(id: 'd', createdAt: when, updatedAt: when, scene: Scene(layers: [Layer(id: 'L', elementIds: [for (final e in els) e.id])], elements: {for (final e in els) e.id: e}), assets: store);
  }

  for (final (label, count, size) in [('1 x 1 MB', 1, 1 << 20), ('1 x 5 MB', 1, 5 << 20), ('1 x 25 MB', 1, 25 << 20), ('100 x 100 KB', 100, 100 << 10)]) {
    final raw = [for (var i = 0; i < count; i++) fakePng(4000, 3000, size, i)];
    final sw = Stopwatch()..start();
    final assets = [for (final b in raw) importImage(b).asset!];
    final importMs = ms(sw);
    final d = doc(assets, copies: 3);
    sw
      ..reset()
      ..start();
    final (bytes, report) = encodeDocumentBinaryWithReport(d);
    final writeMs = ms(sw);
    sw
      ..reset()
      ..start();
    final back = decodeDocumentBinary(bytes);
    final readMs = ms(sw);
    final ok = back.assets.all.every((a) => a.status == AssetStatus.ok);
    final payload = raw.fold<int>(0, (s, b) => s + b.length);
    final r = SketchBinaryReader.open(bytes);
    // Damage one asset block: opening still works, the asset is flagged, others are fine.
    final bad = Uint8List.fromList(bytes)..[r.blockInfo(0).offset + 100] ^= 1;
    sw
      ..reset()
      ..start();
    final damaged = decodeDocumentBinary(bad);
    final damagedMs = ms(sw);
    lines.add('$label, 3 image elements per asset: import (type check + SHA-256) ${importMs.toStringAsFixed(1)} ms; '
        'write ${writeMs.toStringAsFixed(1)} ms; read + verify ${readMs.toStringAsFixed(1)} ms (all ok: $ok); '
        'file ${bytes.length} bytes for $payload bytes of images (overhead ${bytes.length - payload} bytes, blocks ${r.blobCount}, embedded ${report.embedded.length}); '
        'read with one damaged block ${damagedMs.toStringAsFixed(1)} ms, flagged ${damaged.assets.problems.length}, elements kept ${damaged.scene.elements.length}');
  }
  final out = File('results/asset_bench.txt')..createSync(recursive: true);
  out.writeAsStringSync('${lines.join('\n')}\n');
  stdout.writeln(lines.join('\n'));
}

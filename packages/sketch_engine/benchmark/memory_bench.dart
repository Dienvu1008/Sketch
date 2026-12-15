// Memory held by a loaded 10,000-stroke scene (about 1M samples), per in-memory representation.
// Each load runs in its own process, from files written by a separate "prepare" process, so generation garbage does
// not contaminate the numbers:
//   dart compile exe benchmark/memory_bench.dart -o build/memory_bench.exe
//   build/memory_bench.exe prepare
//   build/memory_bench.exe columnar | objects | json-tree | baseline
// RSS is the process working set, including the runtime. "baseline" loads nothing and shows that floor.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:sketch_engine/sketch_engine.dart';

import 'gen.dart';

int mb(int b) => (b / 1048576).round();

void main(List<String> args) {
  final mode = args.isEmpty ? 'columnar' : args.first;
  const bin = 'build/mem_container.skch', txt = 'build/mem_scene.json';
  if (mode == 'prepare') {
    final doc = genDoc(const GenSpec(strokes: 10000));
    File(bin).writeAsBytesSync(encodeDocumentBinary(doc));
    File(txt).writeAsStringSync(encodeDocumentJson(doc));
    stdout.writeln('wrote ${File(bin).lengthSync()} and ${File(txt).lengthSync()} bytes');
    return;
  }
  Uint8List? bytes;
  String? text;
  if (mode == 'columnar' || mode == 'objects') bytes = File(bin).readAsBytesSync();
  if (mode == 'json-tree' || mode == 'json-document') text = File(txt).readAsStringSync();
  final before = ProcessInfo.currentRss;
  final sw = Stopwatch()..start();
  Object? held;
  switch (mode) {
    case 'baseline':
      held = null;
    case 'columnar':
      held = decodeDocumentBinary(bytes!);
    case 'objects':
      final r = SketchBinaryReader.open(bytes!);
      held = [for (var i = 0; i < r.blobCount; i++) r.readBlob(i).toSamples()];
    case 'json-tree':
      held = jsonDecode(text!);
    case 'json-document':
      held = decodeDocumentJson(text!);
    default:
      stderr.writeln('unknown mode $mode');
      exit(2);
  }
  final ms = sw.elapsedMilliseconds;
  final after = ProcessInfo.currentRss;
  stdout.writeln('${mode.padRight(13)} load ${ms.toString().padLeft(5)} ms   RSS before load ${mb(before).toString().padLeft(4)} MB (input already read), '
      'after ${mb(after).toString().padLeft(4)} MB, delta ${mb(after - before).toString().padLeft(4)} MB, process peak ${mb(ProcessInfo.maxRss).toString().padLeft(4)} MB   ${held.runtimeType}');
}

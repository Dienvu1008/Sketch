// Cost of connectors in the engine (S4-4d): the follow step every operation runs, moving and deleting connected
// objects, loading (re-resolution), culling and hit testing, with about 2 % connectors.
//   dart compile exe benchmark/connectors_bench.dart -o build/connectors_bench.exe && build/connectors_bench.exe
import 'dart:io';
import 'dart:math' as math;

import 'package:sketch_engine/sketch_engine.dart';

double avgUs(int n, void Function(int) f) {
  for (var i = 0; i < math.min(n, 3); i++) {
    f(i);
  }
  final sw = Stopwatch()..start();
  for (var i = 0; i < n; i++) {
    f(i);
  }
  return sw.elapsedMicroseconds / n;
}

/// [n] elements on a grid: 80 % small strokes, 20 % rectangles; with [connectors], 2 % of n connectors between
/// neighbouring rectangles, plus one hub rectangle with five connectors.
Scene scene(int n, {required bool connectors}) {
  final rng = math.Random(3);
  final side = math.sqrt(n) * 60;
  final els = <String, Element>{};
  final ids = <String>[];
  final rects = <String>[];
  for (var i = 0; i < n; i++) {
    final x = rng.nextDouble() * side, y = rng.nextDouble() * side;
    final Element e;
    if (i % 5 == 0) {
      e = ShapeElement(id: 'r$i', kind: ShapeKind.rectangle, width: 40, height: 30, fill: 0xFFDDDDDD, frame: Frame(x, y));
      rects.add(e.id);
    } else {
      e = InkStrokeElement(id: 's$i', ink: InkData.fromSamples([for (var k = 0; k < 20; k++) StrokeSample(k * 2.0, math.sin(k / 3) * 4, k * 8000)]), frame: Frame(x, y));
    }
    els[e.id] = e;
    ids.add(e.id);
  }
  var s = Scene(layers: [Layer(id: 'L', elementIds: ids)], elements: els);
  if (!connectors) return s;
  final ed = SketchEditor(s, maxSteps: 1);
  final count = (n * 0.02).round();
  for (var i = 0; i < count; i++) {
    final a = rects[(i * 7) % rects.length], b = rects[(i * 7 + 1) % rects.length];
    final sc = ed.scene;
    ed.apply(Connectors.create(sc, ConnectorElement(id: 'k$i', start: Connectors.attach(sc, a, 1, 0.5), end: Connectors.attach(sc, b, 0, 0.5)), layerId: 'L'));
  }
  final hub = rects[rects.length ~/ 2];
  for (var i = 0; i < 5; i++) {
    final sc = ed.scene;
    ed.apply(Connectors.create(sc, ConnectorElement(id: 'hubk$i', start: Connectors.attach(sc, hub, Connectors.sideMidpoints[i % 4].$1, Connectors.sideMidpoints[i % 4].$2), end: Connectors.attach(sc, rects[i + 3], 0.5, 0)), layerId: 'L'));
  }
  return ed.scene;
}

void main() {
  final out = StringBuffer();
  void p(String s) {
    stdout.writeln(s);
    out.writeln(s);
  }

  p('connectors_bench ${DateTime.now().toIso8601String()}  ${Platform.operatingSystem} ${Platform.operatingSystemVersion}  cpus=${Platform.numberOfProcessors}');
  p('Microseconds per call. "plain" has no connectors; "2 %" has 2 % of n connectors plus a hub with five.');
  p('${'n'.padLeft(6)} ${'scene'.padLeft(6)} ${'move unconnected'.padLeft(17)} ${'move hub (5)'.padLeft(13)} ${'resize hub'.padLeft(11)} ${'delete hub'.padLeft(11)} ${'undo delete'.padLeft(12)} ${'load JSON ms'.padLeft(13)} ${'cull walk'.padLeft(10)} ${'hit point'.padLeft(10)}');
  for (final n in [2000, 10000, 50000]) {
    for (final withConnectors in [false, true]) {
      final s = scene(n, connectors: withConnectors);
      final ed = SketchEditor(s, maxSteps: 100000);
      final rects = [for (final e in s.elements.values) if (e is ShapeElement) e.id];
      final hub = rects[rects.length ~/ 2];
      // A rectangle no connector is attached to.
      final attached = {for (final e in s.elements.values) if (e is ConnectorElement) for (final end in [e.start, e.end]) if (end is AttachedEnd) end.elementId};
      final loose = rects.firstWhere((r) => !attached.contains(r));
      final moveLoose = avgUs(200, (i) => ed.apply(Edits.translate(ed.scene, [loose], 1, 0)));
      final moveHub = avgUs(200, (i) => ed.apply(Edits.translate(ed.scene, [hub], 1, 0)));
      final resizeHub = avgUs(200, (i) => ed.apply(Transforms.resizeLocal(ed.scene, hub, Rect(0, 0, 40 + (i % 7), 30))));
      var del = 0.0, undo = 0.0;
      for (var i = 0; i < 20; i++) {
        final sw = Stopwatch()..start();
        ed.apply(Edits.remove(ed.scene, [hub]));
        del += sw.elapsedMicroseconds;
        sw.reset();
        ed.undo();
        undo += sw.elapsedMicroseconds;
      }
      final t = DateTime.utc(2025);
      final json = documentToJson(SketchDocument(id: 'd', scene: ed.scene, createdAt: t, updatedAt: t));
      final sw = Stopwatch()..start();
      for (var i = 0; i < 3; i++) {
        documentFromJson(json);
      }
      final load = sw.elapsedMicroseconds / 3000;
      final side = math.sqrt(n) * 60;
      final cull = avgUs(20, (i) => walkScene(ed.scene, _NullSink(), options: RenderOptions(viewRect: Rect(side / 3, side / 3, side / 3 + 1000, side / 3 + 700))));
      final ht = SceneHitTester(ed.scene);
      final hit = avgUs(100, (i) => ht.hitPoint(side * (i % 10) / 10, side * (i ~/ 10) / 10, radius: 6));
      p('${n.toString().padLeft(6)} ${(withConnectors ? '2 %' : 'plain').padLeft(6)} ${moveLoose.toStringAsFixed(0).padLeft(17)} ${moveHub.toStringAsFixed(0).padLeft(13)} ${resizeHub.toStringAsFixed(0).padLeft(11)} ${(del / 20).toStringAsFixed(0).padLeft(11)} ${(undo / 20).toStringAsFixed(0).padLeft(12)} ${load.toStringAsFixed(1).padLeft(13)} ${cull.toStringAsFixed(0).padLeft(10)} ${hit.toStringAsFixed(0).padLeft(10)}');
    }
  }
  Directory('results').createSync(recursive: true);
  File('results/connectors_bench.txt').writeAsStringSync(out.toString());
}

class _NullSink implements RenderSink {
  @override
  void beginElement(String id, Affine toDocument) {}
  @override
  void endElement() {}
  @override
  void drawPath(OutlinePath Function() build, {Object? cacheKey, double lod = 0, int? fill, int? stroke, double strokeWidth = 0, double alpha = 1}) => build();
  @override
  void drawText(TextRun run) {}
  @override
  void drawImage(ImageRun run) {}
}

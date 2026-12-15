import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:s1_spikes/core/sample.dart';
import 'package:s1_spikes/core/scene.dart';
import 'package:s1_spikes/core/svg.dart';
import 'package:s1_spikes/flutter/export.dart';

/// Writes review artifacts (PNG and SVG of the same scene) into results/. The assertions only check
/// that files were produced; the visual check is done by a person looking at them.
void main() {
  testWidgets('write sample PNG and SVG for visual review', (t) async {
    final strokes = <SceneItem>[];
    // A loop with rising then falling pressure (pen), the same loop without pressure (mouse), a sharp zigzag.
    List<StrokeSample> loop(double cx, double cy, double? Function(double u) p) => [
          for (var i = 0; i <= 120; i++)
            StrokeSample(cx + 60 * math.cos(i / 120 * 2 * math.pi * 1.1) * (1 + i / 240), cy + 40 * math.sin(i / 120 * 2 * math.pi * 1.1), i * 8333,
                pressure: p(i / 120)),
        ];
    strokes.add(InkStroke(id: 'pen', kind: InputKind.stylus, baseWidth: 12, samples: loop(100, 80, (u) => math.sin(u * math.pi))).asItem);
    strokes.add(InkStroke(id: 'mouse', baseWidth: 12, samples: loop(300, 80, (u) => null)).asItem);
    strokes.add(InkStroke(id: 'zig', kind: InputKind.stylus, baseWidth: 10, samples: [
      for (var i = 0; i < 40; i++) StrokeSample(40 + i * 7.0, 190 + (i.isEven ? 0 : 30), i * 8333, pressure: 0.3 + 0.015 * i),
    ]).asItem);
    strokes.add(InkStroke(id: 'dot', kind: InputKind.stylus, baseWidth: 14, samples: const [StrokeSample(360, 200, 0, pressure: 1)]).asItem);
    final scene = SpikeScene(strokes);
    final dir = Directory('results')..createSync(recursive: true);
    for (final z in [1.0, 6.0]) {
      final bytes = await t.runAsync(() => renderScenePng(scene, scale: z, background: const ui.Color(0xFFFFFFFF)));
      File('${dir.path}/sample-x${z.toInt()}.png').writeAsBytesSync(bytes!);
    }
    File('${dir.path}/sample.svg').writeAsStringSync(sceneToSvg(scene, background: 0xFFFFFFFF).svg);
    expect(File('${dir.path}/sample-x6.png').lengthSync(), greaterThan(1000));
  });
}

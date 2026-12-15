import 'dart:math' as math;

import 'package:sketch_engine/sketch_engine.dart';

SketchDocument docOf(Scene s, {String id = 'doc-1'}) => SketchDocument(
      id: id,
      title: 'Test',
      createdAt: DateTime.utc(2026, 1, 2, 3, 4, 5),
      updatedAt: DateTime.utc(2026, 1, 2, 3, 4, 6),
      scene: s,
    );

/// Canonical text of a scene; two scenes with equal text are equal in every persisted respect.
String sceneText(Scene s) => encodeDocumentJson(docOf(s));

InkStrokeElement stroke(String id, List<StrokeSample> local, {Frame frame = Frame.origin, BrushConfig brush = const BrushConfig(), int color = 0xFF112233}) =>
    InkStrokeElement(id: id, ink: InkData.fromSamples(local), brush: brush, color: color, frame: frame, inputKind: InputKind.stylus);

List<StrokeSample> line(int n, {double dx = 3, double dy = 0, int dt = 8333, double? pressure}) =>
    [for (var i = 0; i < n; i++) StrokeSample(i * dx, i * dy, i * dt, pressure: pressure)];

InkStrokeElement randomStroke(math.Random r, String id) {
  final n = 2 + r.nextInt(60);
  final withP = r.nextBool();
  var x = 0.0, y = 0.0, t = r.nextInt(1000000);
  final s = <StrokeSample>[];
  for (var i = 0; i < n; i++) {
    s.add(StrokeSample(x, y, t, pressure: withP ? r.nextDouble() : null, tilt: r.nextInt(4) == 0 ? r.nextDouble() * 1.5 : null, azimuth: r.nextInt(5) == 0 ? r.nextDouble() * 6 : null));
    x += (r.nextDouble() - 0.4) * 6;
    y += (r.nextDouble() - 0.5) * 6;
    t += 7000 + r.nextInt(3000);
  }
  return stroke(id, s, frame: Frame((r.nextDouble() - 0.5) * 2000, (r.nextDouble() - 0.5) * 2000, r.nextInt(3) == 0 ? r.nextDouble() : 0));
}

Element randomElement(math.Random r, String id) {
  switch (r.nextInt(6)) {
    case 0:
      return randomStroke(r, id);
    case 1:
      return ShapeElement(id: id, kind: ShapeKind.values[r.nextInt(4)], width: 10 + r.nextDouble() * 200, height: 10 + r.nextDouble() * 200, fill: 0xFF00FF00, frame: Frame(r.nextDouble() * 500, r.nextDouble() * 500));
    case 2:
      return TextElement(id: id, text: 'Text $id\nline two', width: 120, height: 50, frame: Frame(r.nextDouble() * 500, r.nextDouble() * 500));
    case 3:
      return StickyNoteElement(id: id, text: 'note $id', tags: const ['a', 'b'], frame: Frame(r.nextDouble() * 500, r.nextDouble() * 500, 0.1));
    case 4:
      return ImageElement(id: id, asset: AssetRef('asset-$id', 'image/png', 640, 480), width: 160, height: 120, crop: const Rect(0.1, 0.1, 0.9, 0.9), frame: Frame(r.nextDouble() * 500, r.nextDouble() * 500));
    default:
      return FrameElement(id: id, title: 'Frame $id', width: 300, height: 200, frame: Frame(r.nextDouble() * 500, r.nextDouble() * 500));
  }
}

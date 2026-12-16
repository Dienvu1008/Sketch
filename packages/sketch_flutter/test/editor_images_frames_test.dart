import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sketch_engine/sketch_engine.dart' as se;
import 'package:sketch_flutter/sketch_flutter.dart';

/// S4-3 in the editor: images (insert, dedupe, decode with bounded memory, placeholders, resize, save and reopen,
/// export) and frames (create, explicit membership, move with members, resize without scaling, delete, duplicate,
/// selection, no rotation, cache during a frame drag). Synthetic events on the Windows test runner.
void main() {
  late SketchEditorController c;

  Future<Uint8List> png(WidgetTester t, int w, int h, int color) async => (await t.runAsync(() async {
        final rec = ui.PictureRecorder();
        final cv = ui.Canvas(rec);
        cv.drawRect(ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()), ui.Paint()..color = ui.Color(color));
        cv.drawRect(ui.Rect.fromLTWH(0, 0, w / 4, h / 4), ui.Paint()..color = const ui.Color(0xFF000000));
        final img = await rec.endRecording().toImage(w, h);
        final bd = await img.toByteData(format: ui.ImageByteFormat.png);
        img.dispose();
        return bd!.buffer.asUint8List();
      }))!;

  Future<void> pumpEditor(WidgetTester t, {SketchEditorController? controller}) async {
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetDevicePixelRatio);
    c = controller ?? SketchEditorController(useProxy: false, mode: EditorMode.whiteboard);
    await t.binding.setSurfaceSize(const Size(900, 700));
    await t.pumpWidget(MaterialApp(home: Scaffold(body: Column(children: [SketchToolbar(controller: c, onInsertImage: () {}), Expanded(child: SketchCanvas(controller: c))]))));
    await t.pump();
    c.setView(const se.ViewTransform());
  }

  tearDown(() => c.dispose());

  Offset origin(WidgetTester t) => t.getTopLeft(find.byType(SketchCanvas));
  var stamp = 0, ids = 1;
  void drag(WidgetTester t, Offset a, Offset b, {PointerDeviceKind kind = PointerDeviceKind.mouse, bool release = true}) {
    final id = ids++;
    final o = origin(t);
    t.binding.handlePointerEvent(PointerDownEvent(pointer: id, kind: kind, position: o + a, timeStamp: Duration(milliseconds: stamp += 10)));
    for (var i = 1; i <= 8; i++) {
      t.binding.handlePointerEvent(PointerMoveEvent(pointer: id, kind: kind, position: o + Offset.lerp(a, b, i / 8)!, timeStamp: Duration(milliseconds: stamp += 8)));
    }
    if (release) t.binding.handlePointerEvent(PointerUpEvent(pointer: id, kind: kind, position: o + b, timeStamp: Duration(milliseconds: stamp += 8)));
  }

  void tap(WidgetTester t, Offset a) {
    final id = ids++;
    final o = origin(t);
    t.binding.handlePointerEvent(PointerDownEvent(pointer: id, kind: PointerDeviceKind.mouse, position: o + a, timeStamp: Duration(milliseconds: stamp += 10)));
    t.binding.handlePointerEvent(PointerUpEvent(pointer: id, kind: PointerDeviceKind.mouse, position: o + a, timeStamp: Duration(milliseconds: stamp += 8)));
  }

  Future<Uint8List> pixels(WidgetTester t, void Function(ui.Canvas) draw) async => (await t.runAsync(() async {
        final size = c.viewport;
        final rec = ui.PictureRecorder();
        draw(ui.Canvas(rec));
        final img = await rec.endRecording().toImage(size.width.toInt(), size.height.toInt());
        final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
        img.dispose();
        return bd!.buffer.asUint8List();
      }))!;

  int rgbaAt(Uint8List px, int x, int y) {
    final i = (y * c.viewport.width.toInt() + x) * 4;
    return (px[i + 3] << 24) | (px[i] << 16) | (px[i + 1] << 8) | px[i + 2];
  }

  se.ImageElement imageEl() => c.scene.elements.values.whereType<se.ImageElement>().single;

  group('images', () {
    testWidgets('insert: validated by content, stored once, one undo step; refused bytes add nothing', (t) async {
      await pumpEditor(t);
      final bytes = await png(t, 300, 150, 0xFF1E5AA8);
      final id = c.insertImage(bytes)!;
      final e = c.scene.element(id)! as se.ImageElement;
      expect((e.width, e.height), (300, 150), reason: 'one document unit per pixel when it fits');
      expect(e.asset.id, se.assetIdFor(bytes));
      expect(c.assets[e.asset.id]!.status, se.AssetStatus.ok);
      expect(c.selection, {id});
      final id2 = c.insertImage(Uint8List.fromList(bytes))!;
      expect(c.assets.length, 1, reason: 'the same content is stored once');
      expect((c.scene.element(id2)! as se.ImageElement).asset, e.asset);
      c.undo();
      c.undo();
      expect(c.scene.elements, isEmpty);
      expect(c.assets.length, 1, reason: 'undo does not touch the store');
      c.redo();
      expect(c.scene.element(id), isNotNull);
      expect(c.insertImage(Uint8List.fromList([1, 2, 3, 4, 5])), isNull);
      expect(c.takeNotices().last.message, contains('not a PNG'));
      expect(c.scene.elements.length, 1);
    });

    testWidgets('a large image is placed scaled down to fit half the view, keeping its aspect ratio', (t) async {
      await pumpEditor(t);
      final id = c.insertImage(await png(t, 2000, 1000, 0xFF188038))!;
      final e = c.scene.element(id)! as se.ImageElement;
      expect(e.width / e.height, closeTo(2, 1e-9));
      expect(e.width, lessThanOrEqualTo(c.viewport.width / 2 + 1e-9));
    });

    testWidgets('decoding happens once, asynchronously; the image is then drawn where the element is', (t) async {
      await pumpEditor(t);
      final id = c.insertImage(await png(t, 200, 100, 0xFFB3261E), at: (300, 250))!;
      expect(c.images.imageFor((c.scene.element(id)! as se.ImageElement).asset), isNull, reason: 'not decoded yet: a loading placeholder');
      await t.runAsync(() => c.images.preload([imageEl().asset.id]));
      expect(c.images.decodedCount, 1);
      final px = await pixels(t, (cv) => CommittedLayerPainter(c).paint(cv, c.viewport));
      expect(rgbaAt(px, 330, 260), 0xFFB3261E, reason: 'the red part of the image');
      expect(rgbaAt(px, 205, 205), 0xFF000000, reason: 'its black top-left quarter');
      expect(c.images.decodes, 1);
    });

    testWidgets('decoded size and memory are bounded; the original bytes are untouched', (t) async {
      await pumpEditor(t);
      final big = await png(t, 3000, 600, 0xFF8430CE);
      final id = c.insertImage(big)!;
      final cache = AssetImageCache(() => c.assets, maxDecodeSide: 1024, maxBytes: 1024 * 1024 * 3);
      await t.runAsync(() => cache.preload([(c.scene.element(id)! as se.ImageElement).asset.id]));
      final img = cache.imageFor((c.scene.element(id)! as se.ImageElement).asset)!;
      expect((img.width, img.height), (1024, 205));
      expect(c.assets[se.assetIdFor(big)]!.bytes, big);
      final id2 = c.insertImage(await png(t, 1024, 1024, 0xFF00AA00))!;
      await t.runAsync(() => cache.preload([(c.scene.element(id2)! as se.ImageElement).asset.id]));
      expect(cache.evictions, 1, reason: '1024 x 205 + 1024 x 1024 at 4 bytes exceed 3 MB');
      expect(cache.bytes, lessThanOrEqualTo(1024 * 1024 * 4));
      cache.dispose();
    });

    testWidgets('missing and damaged images: the element stays, a labelled placeholder is drawn, the user is told, and it can be deleted', (t) async {
      await pumpEditor(t);
      final bytes = await png(t, 120, 80, 0xFF1E5AA8);
      final ok = se.importImage(bytes).asset!;
      const lost = se.AssetRef('sha256:ffff', 'image/png', 50, 50);
      final damaged = se.StoredAsset(ok.ref, Uint8List.fromList(bytes)..[100] ^= 0xFF, se.AssetStatus.damaged, problem: 'content hash mismatch');
      final scene = se.Scene(layers: [const se.Layer(id: 'L', elementIds: ['m', 'd'])], elements: {
        'm': const se.ImageElement(id: 'm', asset: lost, width: 100, height: 100, frame: se.Frame(50, 50)),
        'd': se.ImageElement(id: 'd', asset: ok.ref, width: 120, height: 80, frame: const se.Frame(300, 50)),
      });
      c.load(SketchEditorController.newDocument().copyWith(scene: scene, assets: se.AssetStore.empty.put(damaged)));
      c.setView(const se.ViewTransform());
      final notes = c.takeNotices().map((n) => n.message).join('\n');
      expect(notes, contains('missing'));
      expect(notes, contains('damaged'));
      expect(c.images.placeholderLabel(lost), 'Image missing');
      expect(c.images.placeholderLabel(ok.ref), 'Image damaged');
      final px = await pixels(t, (cv) => CommittedLayerPainter(c).paint(cv, c.viewport));
      expect(rgbaAt(px, 51, 51) != 0xFFFFFFFF, isTrue, reason: 'a placeholder is drawn');
      c.tool = SketchTool.select;
      tap(t, const Offset(100, 100));
      expect(c.selection, {'m'});
      c.deleteSelection();
      expect(c.scene.element('m'), isNull);
      // Saving keeps the damaged bytes and reports it, so a host can ask before overwriting.
      final (_, report) = c.encodeWithReport();
      expect(report.carriedDamaged, [ok.ref.id]);
      expect(report.lossy, isTrue);
    });

    testWidgets('resize: an image keeps its aspect ratio on a corner; Shift frees it', (t) async {
      await pumpEditor(t);
      final id = c.insertImage(await png(t, 200, 100, 0xFF1E5AA8), at: (200, 150))!;
      c.tool = SketchTool.select;
      c.select([id]);
      drag(t, const Offset(300, 200), const Offset(400, 210));
      var e = c.scene.element(id)! as se.ImageElement;
      expect(e.width / e.height, closeTo(2, 1e-9));
      expect(e.width, closeTo(300, 1e-9));
      await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      drag(t, Offset(100 + e.width, 100 + e.height), Offset(100 + e.width, 100 + e.height + 50));
      await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      e = c.scene.element(id)! as se.ImageElement;
      expect(e.width / e.height, isNot(closeTo(2, 1e-3)));
    });

    testWidgets('save and reopen: the image comes back with the same bytes and draws again', (t) async {
      await pumpEditor(t);
      final bytes = await png(t, 160, 120, 0xFF188038);
      c.insertImage(bytes, at: (300, 300));
      final file = c.encode();
      final c2 = SketchEditorController(useProxy: false);
      addTearDown(c2.dispose);
      c2.load(se.decodeDocumentBinary(file));
      final a = c2.assets[se.assetIdFor(bytes)]!;
      expect(a.status, se.AssetStatus.ok);
      expect(a.bytes, bytes);
      expect(c2.takeNotices(), isEmpty);
      await t.runAsync(() => c2.images.preload([a.ref.id]));
      expect(c2.images.imageFor(a.ref), isNotNull);
      final svg = se.exportSvg(c2.scene, assets: se.dataUrisFrom(c2.assets));
      expect(svg.svg, contains('data:image/png;base64,'));
      expect(svg.warnings.where((w) => w.contains('not embedded')), isEmpty);
    });

    testWidgets('a decoded image invalidates the cached bitmap (which showed the placeholder) and is then served', (t) async {
      await pumpEditor(t, controller: SketchEditorController(mode: EditorMode.whiteboard, proxyConfig: const ProxyConfig(minElements: 1, overscan: 0)));
      c.insertImage(await png(t, 100, 100, 0xFFB3261E), at: (200, 200));
      c.tool = SketchTool.pen;
      await t.runAsync(c.captureNow);
      final before = c.cache.captures;
      await t.runAsync(() => c.images.preload([imageEl().asset.id]));
      expect(c.cache.hasImage, isFalse, reason: 'the stale bitmap was dropped');
      await t.runAsync(c.captureNow);
      expect(c.cache.captures, before + 1);
      final px = await pixels(t, (cv) => CommittedLayerPainter(c).paint(cv, c.viewport));
      expect(rgbaAt(px, 220, 220), 0xFFB3261E);
    });
  });

  group('frames', () {
    se.ShapeElement rect(String id, double x, double y) => se.ShapeElement(id: id, kind: se.ShapeKind.rectangle, width: 60, height: 40, fill: 0x803D5AFE, frame: se.Frame(x, y));
    void load(List<se.Element> els) {
      c.load(SketchEditorController.newDocument().copyWith(scene: se.Scene(layers: [se.Layer(id: 'L', elementIds: [for (final e in els) e.id])], elements: {for (final e in els) e.id: e})));
      c.setView(const se.ViewTransform());
      c.tool = SketchTool.select;
    }

    se.FrameElement frameEl() => c.scene.elements.values.whereType<se.FrameElement>().single;

    testWidgets('the frame tool draws an empty frame at the back of the layer and selects it; a tiny drag does nothing', (t) async {
      await pumpEditor(t);
      load([rect('a', 120, 120)]);
      c.tool = SketchTool.frame;
      drag(t, const Offset(100, 100), const Offset(400, 300));
      final f = frameEl();
      expect((f.frame.x, f.frame.y, f.width, f.height), (100, 100, 300, 200));
      expect(f.memberIds, isEmpty, reason: 'nothing joins by lying inside');
      expect(c.scene.layers.single.elementIds.first, f.id);
      expect(c.selection, {f.id});
      c.tool = SketchTool.frame;
      drag(t, const Offset(600, 600), const Offset(605, 604));
      expect(c.scene.elements.values.whereType<se.FrameElement>().length, 1);
    });

    testWidgets('frame selection: members, then dragging the frame by its title moves them in one step, served from the cache', (t) async {
      await pumpEditor(t, controller: SketchEditorController(mode: EditorMode.whiteboard, proxyConfig: const ProxyConfig(minElements: 1, overscan: 0)));
      load([rect('a', 100, 100), rect('x', 140, 110), rect('b', 220, 140), rect('out', 600, 500)]);
      c.select(['a', 'b']);
      c.frameSelection();
      final f = frameEl();
      expect(f.memberIds, ['a', 'b']);
      expect(c.selection, {f.id});
      await t.runAsync(c.captureNow);
      final title = Offset(f.frame.x + 20, f.frame.y - 10);
      drag(t, title, title + const Offset(50, 30), release: false);
      expect(c.dragging, isTrue);
      await t.runAsync(c.captureNow);
      expect(c.shouldServeProxy(), isTrue, reason: 'the frame and its members are in the live range');
      final viaCache = await pixels(t, (cv) => CommittedLayerPainter(c).paint(cv, c.viewport));
      final viaVector = await pixels(t, (cv) {
        cv.drawRect(Offset.zero & c.viewport, Paint()..color = const Color(0xFFFFFFFF));
        se.walkScene(c.scene, FlutterRenderSink(cv, c.view), options: se.RenderOptions(transformOf: c.dragTransform));
      });
      var mx = 0;
      for (var i = 0; i < viaCache.length; i++) {
        mx = math.max(mx, (viaCache[i] - viaVector[i]).abs());
      }
      expect(mx, lessThanOrEqualTo(4));
      t.binding.handlePointerEvent(PointerUpEvent(pointer: ids - 1, kind: PointerDeviceKind.mouse, position: origin(t) + title + const Offset(50, 30), timeStamp: Duration(milliseconds: stamp += 8)));
      expect((c.scene.element('a')!.frame.x, c.scene.element('b')!.frame.y), (150, 170));
      expect(c.scene.element('x')!.frame.x, 140, reason: 'not a member: it stays, even though it lay inside');
      expect(c.scene.element('out')!.frame.x, 600);
      c.undo();
      expect((c.scene.element('a')!.frame.x, frameEl().frame.x), (100, f.frame.x));
      await t.runAsync(c.captureNow);
    });

    testWidgets('resizing a frame does not scale or move its members; moving a member keeps it a member', (t) async {
      await pumpEditor(t);
      load([rect('a', 100, 100), rect('b', 220, 140)]);
      c.select(['a', 'b']);
      c.frameSelection();
      final f = frameEl();
      final a0 = c.scene.element('a');
      final br = Offset(f.frame.x + f.width, f.frame.y + f.height);
      drag(t, br, br + const Offset(120, 80));
      expect((frameEl().width, frameEl().height), (f.width + 120, f.height + 80));
      expect(identical(c.scene.element('a'), a0), isTrue);
      c.select(['a']);
      drag(t, const Offset(110, 110), const Offset(610, 110));
      expect(frameEl().memberIds, ['a', 'b']);
    });

    testWidgets('a frame has no rotation handle; a tap on its empty inside does not select it; its title does', (t) async {
      await pumpEditor(t);
      load([rect('a', 100, 100), rect('b', 300, 260)]);
      c.select(['a', 'b']);
      c.frameSelection();
      final f = frameEl();
      expect(c.selectionFrame!.rotatable, isFalse);
      tap(t, Offset(f.frame.x + f.width / 2, f.frame.y + f.height / 2 - 20));
      expect(c.selection, isEmpty);
      tap(t, Offset(f.frame.x + 30, f.frame.y - 8));
      expect(c.selection, {f.id});
    });

    testWidgets('delete keeps members; delete with contents removes them; duplicate copies members; undo restores', (t) async {
      await pumpEditor(t);
      load([rect('a', 100, 100), rect('b', 220, 140)]);
      c.select(['a', 'b']);
      c.frameSelection();
      final fid = frameEl().id;
      c.duplicateSelection();
      final frames = c.scene.elements.values.whereType<se.FrameElement>().toList();
      expect(frames.length, 2);
      final copy = frames.firstWhere((f) => f.id != fid);
      expect(copy.memberIds.length, 2);
      expect(c.scene.elements.length, 6);
      c.undo();
      c.select([fid]);
      await t.sendKeyEvent(LogicalKeyboardKey.delete);
      expect(c.scene.elements.keys.toSet(), {'a', 'b'});
      c.undo();
      c.select([fid]);
      c.deleteFramesWithContents();
      expect(c.scene.elements, isEmpty);
      c.undo();
      expect(frameEl().memberIds, ['a', 'b']);
    });

    testWidgets('add to and remove from a frame are explicit commands; save and reopen keeps membership', (t) async {
      await pumpEditor(t);
      load([rect('a', 100, 100), rect('b', 400, 100)]);
      c.select(['a']);
      c.frameSelection();
      final fid = frameEl().id;
      c.select([fid, 'b']);
      c.addSelectionToFrame();
      expect(frameEl().memberIds, ['a', 'b']);
      c.select(['a']);
      c.removeSelectionFromFrame();
      expect(frameEl().memberIds, ['b']);
      final back = se.decodeDocumentBinary(c.encode());
      expect((back.scene.element(fid)! as se.FrameElement).memberIds, ['b']);
    });
  });
}

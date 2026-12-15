import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sketch_engine/sketch_engine.dart' as se;
import 'package:sketch_example/document_store.dart';
import 'package:sketch_example/editor_page.dart';
import 'package:sketch_flutter/sketch_flutter.dart';

/// Host-level behavior: saving, reopening, unsaved-change protection, damaged and newer files, diagnostics export.
/// Synthetic pointer events; real file I/O in a temporary directory.
void main() {
  late Directory tmp;
  late DocumentStore store;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('sketch_example_test');
    store = DocumentStore(tmp);
  });
  tearDown(() async {
    for (var i = 0; i < 10; i++) {
      try {
        tmp.deleteSync(recursive: true);
        return;
      } on FileSystemException {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
  });

  /// Real file I/O completes outside the test's fake clock; each completion then needs a pump to continue. Alternate.
  Future<void> io(WidgetTester t, [int ms = 150]) async {
    for (var i = 0; i < 12; i++) {
      await t.runAsync(() => Future<void>.delayed(Duration(milliseconds: ms ~/ 6)));
      await t.pump();
    }
  }

  Future<void> open(WidgetTester t) async {
    await t.binding.setSurfaceSize(const Size(1100, 800));
    await t.pumpWidget(MaterialApp(home: EditorPage(store: store)));
    await t.pump();
  }

  var stamp = 0;
  Future<void> draw(WidgetTester t, Offset a, Offset b) async {
    final o = t.getTopLeft(find.byType(SketchCanvas));
    final bnd = t.binding;
    bnd.handlePointerEvent(PointerDownEvent(pointer: ++stamp, kind: PointerDeviceKind.stylus, position: o + a, pressure: 0.4, pressureMin: 0, pressureMax: 1, timeStamp: Duration(milliseconds: stamp * 100)));
    for (var i = 1; i <= 10; i++) {
      bnd.handlePointerEvent(PointerMoveEvent(pointer: stamp, kind: PointerDeviceKind.stylus, position: o + Offset.lerp(a, b, i / 10)!, pressure: 0.4 + i * 0.03, pressureMin: 0, pressureMax: 1, timeStamp: Duration(milliseconds: stamp * 100 + i * 8)));
    }
    bnd.handlePointerEvent(PointerUpEvent(pointer: stamp, kind: PointerDeviceKind.stylus, position: o + b, timeStamp: Duration(milliseconds: stamp * 100 + 90)));
    await t.pump();
  }

  String title(WidgetTester t) => (t.widget(find.byKey(const ValueKey('doc-title'))) as Text).data!;

  testWidgets('draw, save under a name, reopen: same strokes, clean title', (t) async {
    await open(t);
    expect(title(t), 'Untitled sketch');
    await draw(t, const Offset(100, 100), const Offset(400, 200));
    await draw(t, const Offset(100, 300), const Offset(400, 250));
    expect(title(t), endsWith('*'));

    await t.tap(find.byKey(const ValueKey('save')));
    await t.pump();
    await t.enterText(find.byKey(const ValueKey('name-field')), 'Meeting notes');
    await t.tap(find.byKey(const ValueKey('name-ok')));
    await io(t);
    final f = File('${tmp.path}${Platform.pathSeparator}Meeting notes.skch');
    expect(f.existsSync(), isTrue);
    expect(File('${f.path}.tmp').existsSync(), isFalse, reason: 'temporary file replaced the target');
    expect(title(t), 'Meeting notes');
    final saved = se.decodeDocumentBinary(f.readAsBytesSync());
    expect(saved.scene.elements.length, 2);
    expect(saved.title, 'Meeting notes');

    // Save again: no name prompt, same file.
    await draw(t, const Offset(500, 100), const Offset(700, 120));
    await t.tap(find.byKey(const ValueKey('save')));
    await io(t);
    expect(find.byKey(const ValueKey('name-field')), findsNothing);
    expect(se.decodeDocumentBinary(f.readAsBytesSync()).scene.elements.length, 3);

    // Open it in a fresh page.
    await t.pumpWidget(const SizedBox());
    await open(t);
    await t.tap(find.byKey(const ValueKey('open')));
    await io(t);
    await t.tap(find.byKey(const ValueKey('open-Meeting notes.skch')));
    await io(t);
    expect(title(t), 'Meeting notes');
  });

  testWidgets('unsaved changes: New asks; Cancel keeps the drawing; Discard clears it', (t) async {
    await open(t);
    await draw(t, const Offset(100, 100), const Offset(400, 200));
    await t.tap(find.byKey(const ValueKey('new')));
    await t.pump();
    expect(find.text('Unsaved changes'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('unsaved-cancel')));
    await t.pump();
    expect(title(t), endsWith('*'));
    await t.tap(find.byKey(const ValueKey('new')));
    await t.pump();
    await t.tap(find.byKey(const ValueKey('unsaved-discard')));
    await t.pump();
    expect(title(t), 'Untitled sketch');
  });

  testWidgets('a damaged file is refused with its problems listed and is not modified', (t) async {
    final good = se.encodeDocumentBinary(SketchEditorController.newDocument());
    final bad = Uint8List.fromList(good)..[good.length ~/ 2] ^= 0xFF;
    final f = File('${tmp.path}${Platform.pathSeparator}broken.skch')..writeAsBytesSync(bad);
    await open(t);
    await t.tap(find.byKey(const ValueKey('open')));
    await io(t);
    await t.tap(find.byKey(const ValueKey('open-broken.skch')));
    await io(t);
    expect(find.text('The file is damaged'), findsOneWidget);
    expect(f.readAsBytesSync(), bad);
  });

  testWidgets('a file from a newer format version is refused, not downgraded', (t) async {
    final json = se.documentToJson(SketchEditorController.newDocument())..['formatVersion'] = 99;
    final structure = Uint8List.fromList(utf8.encode(jsonEncode(json)));
    final bytes = se.assembleContainer(se.ContainerParts(structure, const []));
    final f = File('${tmp.path}${Platform.pathSeparator}future.skch')..writeAsBytesSync(bytes);
    await open(t);
    await t.tap(find.byKey(const ValueKey('open')));
    await io(t);
    await t.tap(find.byKey(const ValueKey('open-future.skch')));
    await io(t);
    expect(find.text('Made by a newer version'), findsOneWidget);
    expect(f.readAsBytesSync(), bytes);
  });

  testWidgets('diagnostics export writes environment, input report, raw-sample JSON and SKCH', (t) async {
    await open(t);
    await draw(t, const Offset(100, 100), const Offset(400, 200));
    await t.tap(find.byKey(const ValueKey('more')));
    await t.pumpAndSettle();
    await t.tap(find.text('Export diagnostics (device checklist)'));
    for (var i = 0; i < 20; i++) {
      await io(t, 60);
      final d = store.diagnostics.existsSync() ? store.diagnostics.listSync().whereType<Directory>().toList() : <Directory>[];
      if (d.length == 1 && d.single.listSync().length >= 4 && find.text('Diagnostics exported').evaluate().isNotEmpty) break;
    }
    final dirs = store.diagnostics.listSync().whereType<Directory>().toList();
    expect(dirs.length, 1);
    final names = dirs.single.listSync().map((e) => e.uri.pathSegments.last).toSet();
    expect(names, containsAll(['environment.json', 'input-report.json', 'capture.json', 'capture.skch']));
    final report = jsonDecode(File('${dirs.single.path}${Platform.pathSeparator}input-report.json').readAsStringSync()) as Map<String, Object?>;
    final stylus = (report['byKind']! as Map<String, Object?>)['stylus']! as Map<String, Object?>;
    expect(stylus['distinctRawPressureValues'], greaterThan(5), reason: 'the probe saw the raw pressures');
    final env = report['environment']! as Map<String, Object?>;
    expect(env['appVersion'], appVersion);
    final cap = se.decodeDocumentJson(File('${dirs.single.path}${Platform.pathSeparator}capture.json').readAsStringSync());
    final s = cap.scene.elements.values.whereType<se.InkStrokeElement>().single;
    expect(s.ink.pressure, isNotNull);
  });

  test('store save is atomic: a failed verification leaves the previous file', () async {
    final f = store.fileFor('a');
    final good = se.encodeDocumentBinary(SketchEditorController.newDocument());
    await store.save(f, good);
    await expectLater(store.save(f, Uint8List.fromList([1, 2, 3])), throwsA(isA<se.SketchFormatException>()));
    expect(f.readAsBytesSync(), good);
    expect(DocumentStore.safeName('a/b\\c:d*?'), 'abcd');
    expect(DocumentStore.safeName('   '), 'sketch');
  });
}

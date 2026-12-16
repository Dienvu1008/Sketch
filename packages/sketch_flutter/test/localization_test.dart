import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sketch_engine/sketch_engine.dart' as se;
import 'package:sketch_flutter/sketch_flutter.dart';

import 'l10n_marked.dart';

/// S5-1a: the localization contract. Every user-facing string of the Sketch widgets comes from
/// [SketchLocalizations]; English is the fallback; a host adapter, locale changes, long translations, plurals and
/// parameters, dialogs, tooltips and accessibility labels work through it.
void main() {
  late SketchEditorController c;

  Future<void> pump(WidgetTester t, {Locale? locale, LocalizationsDelegate<SketchLocalizations>? delegate, Size size = const Size(1400, 800)}) async {
    await t.binding.setSurfaceSize(size);
    await t.pumpWidget(MaterialApp(
      locale: locale,
      supportedLocales: const [Locale('en', 'US'), Locale('en', 'XA')],
      localizationsDelegates: [if (delegate != null) delegate],
      home: Scaffold(body: Column(children: [SketchToolbar(controller: c, onInsertImage: () {}), Expanded(child: SketchCanvas(controller: c))])),
    ));
    await t.pump();
  }

  setUp(() => c = SketchEditorController(useProxy: false, mode: EditorMode.whiteboard));
  tearDown(() => c.dispose());

  String? tooltipOf(WidgetTester t, String key) => t.widget<Tooltip>(find.descendant(of: find.byKey(ValueKey(key)), matching: find.byType(Tooltip)).first).message;

  /// All text the user can see or hear in the tree: Text widgets, tooltips and semantics labels.
  List<String> visibleStrings(WidgetTester t) {
    final out = <String>[
      for (final w in t.widgetList<Text>(find.byType(Text))) w.data ?? w.textSpan?.toPlainText() ?? '',
      for (final w in t.widgetList<Tooltip>(find.byType(Tooltip))) w.message ?? '',
    ];
    void visit(SemanticsNode n) {
      if (n.label.isNotEmpty) out.add(n.label);
      n.visitChildren((c) {
        visit(c);
        return true;
      });
    }

    visit(t.binding.renderViews.first.owner!.semanticsOwner!.rootSemanticsNode!);
    return out.where((s) => s.trim().isNotEmpty).toList();
  }

  /// Labels that Flutter's Material widgets add themselves, localized by the host's MaterialLocalizations.
  Set<String> frameworkLabels(WidgetTester t) {
    final m = MaterialLocalizations.of(t.element(find.byType(SketchToolbar)));
    return {m.modalBarrierDismissLabel, m.menuDismissLabel, m.popupMenuLabel, m.bottomSheetLabel, m.scrimLabel, m.dialogLabel};
  }

  // Numbers (font sizes, polygon sides as an icon) are not words to translate.
  bool translatable(String s) => !RegExp(r'^[\d\s.,%]+$').hasMatch(s);

  group('fallback and missing values', () {
    testWidgets('without a localization the widgets use English', (t) async {
      await pump(t);
      expect(tooltipOf(t, 'tool-pen'), 'Pen (P)');
      expect(tooltipOf(t, 'undo'), 'Undo (Ctrl+Z)');
    });

    testWidgets('an adapter that provides only some values keeps English for the rest; none is blank', (t) async {
      await pump(t, delegate: SketchLocalizationsDelegate((_) => const _Partial()));
      expect(tooltipOf(t, 'tool-pen'), 'Bút (P)');
      expect(tooltipOf(t, 'tool-eraser'), 'Stroke eraser (E)', reason: 'not provided: English');
      expect(visibleStrings(t).where((s) => s.trim().isEmpty), isEmpty);
    });

    test('the generated full adapter covers every member of the contract', () {
      final src = File('lib/src/l10n/sketch_localizations.dart').readAsStringSync();
      final section = src.substring(src.indexOf('abstract class SketchLocalizations {'), src.indexOf('// --- composed messages'));
      final members = RegExp(r'^\s+String (get )?(\w+)(\([^)]*\))?;', multiLine: true).allMatches(section).length;
      expect(MarkedLocalizations.memberCount, members, reason: 'regenerate test/l10n_marked.dart after changing the contract');
    });
  });

  testWidgets('a locale change switches every string', (t) async {
    final delegate = SketchLocalizationsDelegate((l) => l.countryCode == 'XA' ? const MarkedLocalizations() : const SketchLocalizationsEn());
    await pump(t, locale: const Locale('en', 'US'), delegate: delegate);
    expect(tooltipOf(t, 'tool-pen'), 'Pen (P)');
    await pump(t, locale: const Locale('en', 'XA'), delegate: delegate);
    expect(tooltipOf(t, 'tool-pen'), contains('[~Pen'));
    expect(c.localizations, isA<MarkedLocalizations>(), reason: 'the canvas hands the locale to the controller');
    c.addLayer();
    expect(c.scene.layers.last.name, startsWith('[~Layer 2'), reason: 'new content is named in the current language');
    await pump(t, locale: const Locale('en', 'US'), delegate: delegate);
    expect(tooltipOf(t, 'tool-pen'), 'Pen (P)');
  });

  group('every user-facing string goes through the contract', () {
    testWidgets('toolbar, menus, tooltips and accessibility labels (all tools and conditional controls)', (t) async {
      await pump(t, delegate: SketchLocalizationsDelegate((_) => const MarkedLocalizations()));
      final seen = <String>{};
      Future<void> collect() async {
        await t.pump();
        seen.addAll(visibleStrings(t));
      }

      // Each state that shows other controls: connector tool, text tool, polygon shapes.
      for (final tool in [SketchTool.select, SketchTool.connector, SketchTool.text]) {
        c.tool = tool;
        await collect();
      }
      c.shape = c.shape.copyWith(kind: se.ShapeKind.polygon);
      c.tool = SketchTool.shape;
      await collect();
      // Every popup menu, opened.
      for (final key in ['tool-shape', 'shape-fill', 'polygon-sides', 'brush-type', 'frame-menu']) {
        await t.tap(find.byKey(ValueKey(key)));
        await t.pumpAndSettle();
        await collect();
        await t.tapAt(const Offset(5, 790));
        await t.pumpAndSettle();
      }
      c.tool = SketchTool.connector;
      await t.pump();
      for (final key in ['connector-routing', 'connector-start-arrow', 'connector-end-arrow', 'connector-dash']) {
        await t.tap(find.byKey(ValueKey(key)));
        await t.pumpAndSettle();
        await collect();
        await t.tapAt(const Offset(5, 790));
        await t.pumpAndSettle();
      }
      c.tool = SketchTool.text;
      await t.pump();
      for (final key in ['text-align']) {
        await t.tap(find.byKey(ValueKey(key)));
        await t.pumpAndSettle();
        await collect();
        await t.tapAt(const Offset(5, 790));
        await t.pumpAndSettle();
      }
      // Labels of Flutter's own widgets (the popup menu barrier) come from MaterialLocalizations, which the host localizes.
      final framework = frameworkLabels(t);
      final words = seen.where(translatable).where((s) => !framework.contains(s)).toList();
      expect(words, isNotEmpty);
      expect(words.where((s) => !s.contains('[~')), isEmpty, reason: 'strings that bypass SketchLocalizations');
    });

    testWidgets('the layers sheet and its counts', (t) async {
      await pump(t, delegate: SketchLocalizationsDelegate((_) => const MarkedLocalizations()));
      await t.ensureVisible(find.byKey(const ValueKey('layers')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('layers')));
      await t.pumpAndSettle();
      // Layer names are document content (the first layer is named when the document is created), not UI text.
      final framework = {...frameworkLabels(t), for (final l in c.scene.layers) l.name};
      final words = visibleStrings(t).where(translatable).where((s) => !framework.contains(s)).toList();
      expect(words.where((s) => !s.contains('[~')), isEmpty, reason: 'strings that bypass SketchLocalizations');
      expect(find.textContaining('[~No elements'), findsOneWidget);
      expect(find.textContaining('[~Add layer'), findsOneWidget);
    });

    test('no UI source file passes a string literal as user text', () {
      // Places where a widget shows text: a literal there bypasses the contract.
      final ui = RegExp(r'''(tooltip|label|title|message|semanticsLabel|labelText|hintText|helperText|errorText|semanticCounterText)\s*:\s*(const\s+)?['"][^'"]*[A-Za-z][^'"]*['"]|\bText\(\s*['"][^'"]*[A-Za-z]|EditorNotice\(\s*['"]|TextSpan\(\s*text:\s*['"][^'"]*[A-Za-z]''');
      final bad = <String>[];
      for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
        if (f.path.replaceAll('\\', '/').endsWith('l10n/sketch_localizations.dart')) continue;
        final lines = f.readAsLinesSync();
        for (var i = 0; i < lines.length; i++) {
          final line = lines[i].trimLeft();
          if (line.startsWith('//') || line.contains('toString()')) continue;
          // An interpolated value alone ('${n}') is a number, not a word.
          if (ui.hasMatch(line.replaceAll(RegExp(r'\$\{[^}]*\}'), ''))) bad.add('${f.path}:${i + 1}: ${line.trim()}');
        }
      }
      expect(bad, isEmpty);
    });
  });

  group('long translations', () {
    for (final width in [1400.0, 360.0]) {
      testWidgets('three times longer labels at ${width.toInt()} px wide: no overflow in the toolbar, menus or the layers sheet', (t) async {
        await pump(t, delegate: SketchLocalizationsDelegate((_) => const MarkedLocalizations()), size: Size(width, 800));
        expect(t.takeException(), isNull);
        for (final tool in [SketchTool.connector, SketchTool.text]) {
          c.tool = tool;
          await t.pump();
          expect(t.takeException(), isNull, reason: tool.name);
        }
        await t.ensureVisible(find.byKey(const ValueKey('layers')));
        await t.pumpAndSettle();
        await t.tap(find.byKey(const ValueKey('layers')));
        await t.pumpAndSettle();
        expect(find.byKey(const ValueKey('add-layer')), findsOneWidget, reason: 'the layers sheet is open');
        expect(t.takeException(), isNull, reason: 'layers sheet');
        await t.tapAt(const Offset(5, 5));
        await t.pumpAndSettle();
        await t.ensureVisible(find.byKey(const ValueKey('frame-menu')));
        await t.pumpAndSettle();
        await t.tap(find.byKey(const ValueKey('frame-menu')));
        await t.pumpAndSettle();
        expect(find.byKey(const ValueKey('frame-selection')), findsOneWidget, reason: 'the frames menu is open');
        expect(t.takeException(), isNull, reason: 'frames menu');
      });
    }
  });

  group('plurals and parameters', () {
    const en = SketchLocalizationsEn();
    test('English plural forms and substitution', () {
      expect([for (final n in [0, 1, 2, 12]) en.layerElementCount(n)], ['No elements', '1 element', '2 elements', '12 elements']);
      expect(en.connectorEndsDangling(1), startsWith('1 connector end is'));
      expect(en.connectorEndsDangling(3), startsWith('3 connector ends are'));
      expect(en.connectorValuesUnknown(2), startsWith('2 connector style values are'));
      expect(en.lossySaveMessage(missing: 1, damaged: 0), startsWith('1 image is missing.'));
      expect(en.lossySaveMessage(missing: 2, damaged: 1), startsWith('2 images are missing and 1 image is damaged.'));
      expect(en.layerLocked('Ghi chú'), 'Layer "Ghi chú" is locked. Unlock it or choose another layer to draw.');
      expect(en.polygonSidesOption(5), '5 sides');
      expect(en.brushOpacityLabel(35), 'Opacity 35 %');
      expect(en.defaultFrameTitle(3), 'Frame 3');
      expect(en.importRefusedMessage(se.ImportRefusal.tooManyPixels, {'width': 9000, 'height': 4000, 'limitSide': 8192}), 'The image is 9000 x 4000 pixels; the limit is 8192 pixels per side.');
      expect(en.importRefusedMessage(se.ImportRefusal.tooLarge, {'bytes': 30 * 1048576, 'limitBytes': 25 * 1048576}), 'The image is 30.0 MB; the limit is 25 MB.');
    });

    test('a host adapter receives the counts and values, not finished English', () {
      final host = _Recording();
      host.notice(const EditorNotice(EditorNoticeCode.connectorEndsDangling, args: {'count': 4}));
      host.notice(const EditorNotice(EditorNoticeCode.layerHidden, args: {'layer': 'Nền'}));
      host.notice(EditorNotice.rejected(se.OperationRejected('frames do not rotate', code: se.RejectionCode.frameNotRotatable)));
      expect(host.calls, ['connectorEndsDangling(4)', 'layerHidden(Nền)', 'rejected(frameNotRotatable)']);
    });

    test('every rejection code and import refusal has English text', () {
      for (final code in se.RejectionCode.values) {
        expect(en.rejectedMessage(code, const {}), isNot(isEmpty), reason: code.name);
      }
      for (final r in se.ImportRefusal.values) {
        expect(en.importRefusedMessage(r, const {}), isNot(isEmpty), reason: r.name);
      }
    });
  });

  group('notices, dialogs and accessibility', () {
    testWidgets('a refused operation is a typed notice, shown in the host language', (t) async {
      await pump(t, delegate: SketchLocalizationsDelegate((_) => const MarkedLocalizations()));
      final f = se.FrameElement(id: 'f', title: 'F', width: 100, height: 100);
      c.load(SketchEditorController.newDocument().copyWith(scene: se.Scene(layers: [const se.Layer(id: 'L', elementIds: ['f'])], elements: {'f': f})));
      c.select(const []);
      c.addSelectionToFrame();
      final n = c.takeNotices().single;
      expect(n.code, EditorNoticeCode.selectOneFrame);
      expect(n.message, 'Select one frame together with the elements to add to it.', reason: 'English for logs');
      final shown = SketchLocalizations.of(t.element(find.byType(SketchCanvas))).notice(n);
      expect(shown, startsWith('[~Select one frame'));
    });

    testWidgets('accessibility labels come from the contract: canvas, color swatches, sliders', (t) async {
      final handle = t.ensureSemantics();
      await pump(t, delegate: SketchLocalizationsDelegate((_) => const MarkedLocalizations()));
      expect(find.bySemanticsLabel(RegExp(r'^\[~Sketch canvas')), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp(r'^\[~Color #1B1B1B, selected')), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp(r'^\[~Color #B3261E /')), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp(r'^\[~Width ')), findsWidgets);
      expect(find.bySemanticsLabel(RegExp(r'^\[~Opacity ')), findsWidgets);
      handle.dispose();
    });

    testWidgets('the text field of an editing session is labelled', (t) async {
      final handle = t.ensureSemantics();
      await pump(t, delegate: SketchLocalizationsDelegate((_) => const MarkedLocalizations()));
      c.startNewText(100, 100);
      await t.pump();
      expect(find.bySemanticsLabel(RegExp(r'^\[~Text')), findsWidgets);
      c.cancelTextEdit();
      handle.dispose();
    });

    testWidgets('image placeholder labels follow the localization', (t) async {
      await pump(t, delegate: SketchLocalizationsDelegate((_) => const MarkedLocalizations()));
      const ref = se.AssetRef('sha256:0000000000000000000000000000000000000000000000000000000000000000', 'image/png', 10, 10);
      expect(c.images.placeholderLabel(ref), startsWith('[~Image missing'));
    });
  });
}

class _Partial extends SketchLocalizationsEn {
  const _Partial();
  @override
  String toolName(SketchTool tool) => tool == SketchTool.pen ? 'Bút' : super.toolName(tool);
}

/// Records which members the composed messages call, with which values.
class _Recording extends SketchLocalizationsEn {
  final calls = <String>[];
  @override
  String connectorEndsDangling(int count) {
    calls.add('connectorEndsDangling($count)');
    return '';
  }

  @override
  String layerHidden(String layerName) {
    calls.add('layerHidden($layerName)');
    return '';
  }

  @override
  String rejectedMessage(se.RejectionCode code, Map<String, Object?> details) {
    calls.add('rejected(${code.name})');
    return '';
  }
}

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:sketch_engine/sketch_engine.dart' as se;
import 'package:sketch_flutter/sketch_flutter.dart';

import 'document_store.dart';
import 'probe.dart';

const appVersion = '0.5.0+6 (S4-3)';
const gitCommit = String.fromEnvironment('GIT_COMMIT', defaultValue: 'not recorded');

/// The freehand editor as a host application would embed it: document lifecycle, saving to SKCH files, unsaved-change
/// protection, error reporting and a diagnostics export for the device checklist.
class EditorPage extends StatefulWidget {
  const EditorPage({super.key, this.store});

  /// Injected in tests; the app opens the platform store.
  final DocumentStore? store;

  @override
  State<EditorPage> createState() => _EditorPageState();
}

class _EditorPageState extends State<EditorPage> {
  final c = SketchEditorController();
  final _probe = InputProbe();
  DocumentStore? _store;
  File? _file;
  String? _storeError;

  @override
  void initState() {
    super.initState();
    c.addListener(_onController);
    if (widget.store != null) {
      _store = widget.store;
    } else {
      DocumentStore.open().then((s) => setState(() => _store = s), onError: (Object e) => setState(() => _storeError = '$e'));
    }
  }

  @override
  void dispose() {
    c.removeListener(_onController);
    c.dispose();
    super.dispose();
  }

  void _onController() {
    final notices = c.takeNotices();
    if (notices.isNotEmpty && mounted) {
      final m = ScaffoldMessenger.of(context);
      for (final n in notices) {
        m.showSnackBar(SnackBar(content: Text(n.message), backgroundColor: n.isError ? Colors.red.shade700 : null, duration: const Duration(seconds: 3)));
      }
    }
    if (mounted) setState(() {});
  }

  void _say(String msg, {bool error = false}) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg), backgroundColor: error ? Colors.red.shade700 : null));

  // ---- lifecycle ---------------------------------------------------------------------------------------------------

  /// Asks what to do with unsaved changes. Returns true when the caller may continue.
  Future<bool> _confirmDiscard() async {
    if (!c.isDirty) return true;
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Unsaved changes'),
        content: Text('"${c.documentInfo.title}" has changes that are not saved.'),
        actions: [
          TextButton(key: const ValueKey('unsaved-cancel'), onPressed: () => Navigator.pop(ctx, 'cancel'), child: const Text('Cancel')),
          TextButton(key: const ValueKey('unsaved-discard'), onPressed: () => Navigator.pop(ctx, 'discard'), child: const Text('Discard')),
          FilledButton(key: const ValueKey('unsaved-save'), onPressed: () => Navigator.pop(ctx, 'save'), child: const Text('Save')),
        ],
      ),
    );
    if (choice == 'discard') return true;
    if (choice == 'save') return _save();
    return false;
  }

  Future<void> _new() async {
    if (!await _confirmDiscard()) return;
    c.load(SketchEditorController.newDocument());
    setState(() => _file = null);
  }

  Future<bool> _save({bool saveAs = false}) async {
    final store = _store;
    if (store == null) {
      _say('Storage is not available: ${_storeError ?? 'still opening'}', error: true);
      return false;
    }
    var file = _file;
    if (file == null || saveAs) {
      final name = await _askName(saveAs ? 'Save as' : 'Save', c.documentInfo.title);
      if (name == null) return false;
      if (name != c.documentInfo.title) c.rename(name);
      file = store.fileFor(DocumentStore.safeName(name));
      if (await file.exists() && file.path != _file?.path) {
        if (!mounted) return false;
        final overwrite = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Replace file?'),
            content: Text('${file!.uri.pathSegments.last} already exists.'),
            actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')), FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Replace'))],
          ),
        );
        if (overwrite != true) return false;
      }
    }
    try {
      final snap = c.snapshot();
      final sw = Stopwatch()..start();
      final (bytes, report) = se.encodeDocumentBinaryWithReport(snap);
      if (report.lossy) {
        // ADR-0013: never overwrite silently when images cannot be shown. Nothing is removed or repaired either way.
        if (!mounted) return false;
        final go = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Some images cannot be shown'),
            content: Text('${report.missing.length} missing and ${report.carriedDamaged.length} damaged image(s). They are saved as they are (references and damaged bytes are kept unchanged), so nothing is lost, but they will still show placeholders.'),
            actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')), FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save anyway'))],
          ),
        );
        if (go != true) return false;
      }
      await store.save(file, bytes);
      c.markSaved(snap);
      setState(() => _file = file);
      _say('Saved ${file.uri.pathSegments.last} (${(bytes.length / 1024).toStringAsFixed(0)} KB, ${sw.elapsedMilliseconds} ms)');
      return true;
    } catch (e) {
      _say('Saving failed; the previous file is unchanged. $e', error: true);
      return false;
    }
  }

  /// Insert an image from a file. No file-picker plugin is used: the dialog lists images in the app's import folder
  /// (on Android, copy files there with adb or a file manager) and accepts a path typed on desktop.
  Future<void> _insertImage() async {
    final store = _store;
    if (store == null) return _say('Storage is not available: ${_storeError ?? 'still opening'}', error: true);
    final dir = store.imports;
    if (!await dir.exists()) await dir.create(recursive: true);
    final files = (await dir.list().where((e) => e is File && RegExp(r'\.(png|jpe?g|webp|gif)$', caseSensitive: false).hasMatch(e.path)).cast<File>().toList())..sort((a, b) => a.path.compareTo(b.path));
    if (!mounted) return;
    final pathCtl = TextEditingController();
    final chosen = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Insert image'),
        content: SizedBox(
          width: 420,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Images in ${dir.path}:', style: Theme.of(ctx).textTheme.bodySmall),
            if (files.isEmpty) const Padding(padding: EdgeInsets.all(8), child: Text('(none)')),
            for (final f in files) ListTile(dense: true, title: Text(f.uri.pathSegments.last), onTap: () => Navigator.pop(ctx, f.path)),
            TextField(key: const ValueKey('image-path'), controller: pathCtl, decoration: const InputDecoration(labelText: 'Or a file path')),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, pathCtl.text.trim()), child: const Text('Insert')),
        ],
      ),
    );
    pathCtl.dispose();
    if (chosen == null || chosen.isEmpty) return;
    try {
      final f = File(chosen);
      final sw = Stopwatch()..start();
      final bytes = await f.readAsBytes();
      final id = c.insertImage(bytes, name: f.uri.pathSegments.last);
      if (id != null) _say('Inserted ${f.uri.pathSegments.last} (${(bytes.length / 1024).toStringAsFixed(0)} KB, checked and hashed in ${sw.elapsedMilliseconds} ms)');
    } catch (e) {
      _say('Could not read the file: $e', error: true);
    }
  }

  Future<void> _open() async {
    final store = _store;
    if (store == null) return _say('Storage is not available: ${_storeError ?? 'still opening'}', error: true);
    if (!await _confirmDiscard()) return;
    final files = await store.list();
    if (!mounted) return;
    final chosen = await showDialog<File>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text('Open (${store.root.path})'),
        children: [
          if (files.isEmpty) const Padding(padding: EdgeInsets.all(16), child: Text('No .skch files yet.')),
          for (final f in files)
            SimpleDialogOption(
              key: ValueKey('open-${f.uri.pathSegments.last}'),
              onPressed: () => Navigator.pop(ctx, f),
              child: Text('${f.uri.pathSegments.last}   ${(f.lengthSync() / 1024).toStringAsFixed(0)} KB'),
            ),
        ],
      ),
    );
    if (chosen == null) return;
    await openFile(chosen);
  }

  /// Opens [f]. Damaged or newer files are refused with an explanation and are never modified.
  Future<void> openFile(File f) async {
    try {
      final doc = await _store!.load(f);
      c.load(doc);
      setState(() => _file = f);
    } on se.UnsupportedFormatVersion catch (e) {
      _explain('Made by a newer version', 'This file uses format version ${e.found}; this app reads up to ${e.supported}. It was not opened and has not been changed.');
    } on se.UnsupportedFeature catch (e) {
      _explain('Needs a newer version', 'This file uses features this app does not support (${e.features.join(', ')}). It was not opened and has not been changed.');
    } on se.SketchFormatException catch (e) {
      _explain('The file is damaged', 'It was not opened and has not been changed.\n\n${e.problems.take(6).map((p) => '- ${p.path}: ${p.message}').join('\n')}');
    } on FileSystemException catch (e) {
      _explain('Could not read the file', '${e.message} ${e.osError?.message ?? ''}');
    }
  }

  void _explain(String title, String body) => showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(title: Text(title), content: SingleChildScrollView(child: Text(body)), actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK'))]),
      );

  Future<String?> _askName(String title, String initial) {
    final ctl = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(key: const ValueKey('name-field'), controller: ctl, autofocus: true, decoration: const InputDecoration(labelText: 'Name'), onSubmitted: (v) => Navigator.pop(ctx, v.trim())),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(key: const ValueKey('name-ok'), onPressed: () => Navigator.pop(ctx, ctl.text.trim()), child: const Text('OK')),
        ],
      ),
    ).then((v) => (v == null || v.isEmpty) ? null : v);
  }

  // ---- diagnostics -------------------------------------------------------------------------------------------------

  Map<String, Object?> _environment() {
    final v = View.of(context);
    return {
      'app': 'sketch_example',
      'appVersion': appVersion,
      'gitCommit': gitCommit,
      'buildMode': kReleaseMode ? 'release' : (kProfileMode ? 'profile' : 'debug'),
      'os': Platform.operatingSystem,
      'osVersion': Platform.operatingSystemVersion,
      'dartVersion': Platform.version.split(' ').first,
      'locale': Platform.localeName,
      'devicePixelRatio': v.devicePixelRatio,
      'physicalSize': [v.physicalSize.width, v.physicalSize.height],
      'displayRefreshHz': v.display.refreshRate,
      'deviceModel': 'fill in by hand (Flutter does not expose it)',
      'stylusModel': 'fill in by hand',
      'arbitration': {
        'ignoreTouchWhilePenDown': c.arbitration.ignoreTouchWhilePenDown,
        'cancelTouchWhenPenArrives': c.arbitration.cancelTouchWhenPenArrives,
        'palmGraceMicros': c.arbitration.palmGraceMicros,
        'palmRadius': c.arbitration.palmRadius,
        'touchDrawsWhenNoPen': c.arbitration.touchDrawsWhenNoPen, 'touchInteracts (mode policy)': c.effectiveArbitration.touchInteracts,
        'note': 'provisional, not calibrated',
      },
      'brush': {'type': c.brush.type.name, 'width': c.brush.width, 'smoothing': c.brush.smoothing.name, 'pressureGamma': c.brush.pressureGamma},
      'render': {'useProxy': c.useProxy, 'lodMaxDeviationPx': c.lod.maxDeviationPx, 'proxyFrames': c.proxyFrames, 'vectorFrames': c.vectorFrames, 'cacheCaptures': c.cache.captures, 'cacheBytes': c.cache.bytes, 'mode': c.mode.name},
    };
  }

  /// Writes the input report, the raw samples (JSON and SKCH) and the environment into one folder.
  Future<void> _exportDiagnostics() async {
    final store = _store;
    if (store == null) return _say('Storage is not available: ${_storeError ?? 'still opening'}', error: true);
    try {
      final stamp = DateTime.now().toIso8601String().replaceAll(':', '-').split('.').first;
      final dir = Directory('${store.diagnostics.path}${Platform.pathSeparator}$stamp');
      await dir.create(recursive: true);
      final env = _environment();
      final snap = c.snapshot();
      String p(String n) => '${dir.path}${Platform.pathSeparator}$n';
      await File(p('environment.json')).writeAsString(const JsonEncoder.withIndent('  ').convert(env));
      await File(p('input-report.json')).writeAsString(_probe.report(env));
      await File(p('capture.json')).writeAsString(se.encodeDocumentJson(snap, pretty: true));
      await File(p('capture.skch')).writeAsBytes(se.encodeDocumentBinary(snap));
      if (!mounted) return;
      _explain('Diagnostics exported', 'Folder:\n${dir.path}\n\nenvironment.json, input-report.json, capture.json (raw samples), capture.skch.\n'
          '${Platform.isAndroid ? '\nOn Android, copy it over USB from Android/data/<app>/files/Sketch/diagnostics.' : ''}');
    } catch (e) {
      _say('Export failed: $e', error: true);
    }
  }

  // ---- provisional settings ----------------------------------------------------------------------------------------

  Future<void> _settings() => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setLocal) {
            void upd(VoidCallback f) {
              f();
              setLocal(() {});
              setState(() {});
            }

            final a = c.arbitration;
            se.ArbitrationConfig with_({int? grace, double? Function()? radius, bool? fingerDraws}) => se.ArbitrationConfig(
                  ignoreTouchWhilePenDown: a.ignoreTouchWhilePenDown,
                  cancelTouchWhenPenArrives: a.cancelTouchWhenPenArrives,
                  palmGraceMicros: grace ?? a.palmGraceMicros,
                  palmRadius: radius == null ? a.palmRadius : radius(),
                  touchDrawsWhenNoPen: fingerDraws ?? a.touchDrawsWhenNoPen,
                  unknownActsAsMouse: a.unknownActsAsMouse,
                );
            return SafeArea(
              child: ListView(shrinkWrap: true, padding: const EdgeInsets.all(12), children: [
                const Text('Provisional settings: none of these values are calibrated for a device.'),
                ListTile(
                  title: const Text('Smoothing'),
                  trailing: DropdownButton<se.SmoothingStrategy>(
                    value: c.brush.smoothing,
                    items: [for (final s in se.SmoothingStrategy.values) DropdownMenuItem(value: s, child: Text(s.name))],
                    onChanged: (v) => upd(() => c.brush = c.brush.copyWith(smoothing: v)),
                  ),
                ),
                ListTile(
                  title: Text('Pressure gamma ${c.brush.pressureGamma.toStringAsFixed(2)}'),
                  subtitle: Slider(min: 0.4, max: 3, value: c.brush.pressureGamma, onChanged: (v) => upd(() => c.brush = c.brush.copyWith(pressureGamma: v))),
                ),
                SwitchListTile(title: const Text('Finger draws while no pen has been seen'), value: a.touchDrawsWhenNoPen, onChanged: (v) => upd(() => c.arbitration = with_(fingerDraws: v))),
                ListTile(
                  title: const Text('Ignore touch after the pen lifts'),
                  trailing: DropdownButton<int>(
                    value: a.palmGraceMicros,
                    items: [for (final g in const [0, 250000, 400000, 800000]) DropdownMenuItem(value: g, child: Text(g == 0 ? 'off' : '${g ~/ 1000} ms'))],
                    onChanged: (v) => upd(() => c.arbitration = with_(grace: v)),
                  ),
                ),
                ListTile(
                  title: const Text('Ignore touch with contact radius at least'),
                  trailing: DropdownButton<double?>(
                    value: a.palmRadius,
                    items: [for (final r in const [null, 15.0, 25.0, 40.0]) DropdownMenuItem(value: r, child: Text(r == null ? 'off' : '${r.toStringAsFixed(0)} px'))],
                    onChanged: (v) => upd(() => c.arbitration = with_(radius: () => v)),
                  ),
                ),
                SwitchListTile(title: const Text('Layered bitmap cache (large scenes only)'), value: c.useProxy, onChanged: (v) => upd(() {
                      c.useProxy = v;
                      if (!v) c.cache.invalidate();
                    })),
                ListTile(
                  title: const Text('EXPERIMENTAL level of detail (max deviation)'),
                  trailing: DropdownButton<double>(
                    value: c.lod.maxDeviationPx,
                    items: [for (final d in const [0.0, 0.5, 1.0, 1.5]) DropdownMenuItem(value: d, child: Text(d == 0 ? 'off' : '$d px'))],
                    onChanged: (v) => upd(() {
                      c.lod = LodPolicy(maxDeviationPx: v ?? 0);
                      c.committedTick.value++;
                    }),
                  ),
                ),
                Text('Render: ${c.proxyFrames} frames from the layered cache, ${c.vectorFrames} from vectors, ${c.cache.captures} captures, last input decision: ${c.lastInputDecision}'),
              ]),
            );
          },
        ),
      );

  @override
  Widget build(BuildContext context) {
    final title = '${c.documentInfo.title}${c.isDirty ? ' *' : ''}';
    return PopScope(
      canPop: !c.isDirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (await _confirmDiscard() && context.mounted) Navigator.of(context).pop();
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(title, key: const ValueKey('doc-title')),
          actions: [
            IconButton(key: const ValueKey('new'), tooltip: 'New', icon: const Icon(Icons.note_add_outlined), onPressed: _new),
            IconButton(key: const ValueKey('open'), tooltip: 'Open', icon: const Icon(Icons.folder_open), onPressed: _open),
            IconButton(key: const ValueKey('save'), tooltip: 'Save', icon: const Icon(Icons.save_outlined), onPressed: () => _save()),
            PopupMenuButton<String>(
              key: const ValueKey('more'),
              onSelected: (v) => switch (v) {
                'saveas' => _save(saveAs: true),
                'rename' => _askName('Rename', c.documentInfo.title).then((n) => n == null ? null : c.rename(n)),
                'diag' => _exportDiagnostics(),
                'settings' => _settings(),
                _ => null,
              },
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'saveas', child: Text('Save as...')),
                PopupMenuItem(value: 'rename', child: Text('Rename...')),
                PopupMenuItem(value: 'settings', child: Text('Provisional settings...')),
                PopupMenuItem(value: 'diag', child: Text('Export diagnostics (device checklist)')),
              ],
            ),
          ],
        ),
        body: Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: _probe.add,
          onPointerMove: _probe.add,
          onPointerUp: _probe.add,
          onPointerCancel: _probe.add,
          child: Column(children: [SketchToolbar(controller: c, onInsertImage: _insertImage), Expanded(child: SketchCanvas(controller: c))]),
        ),
      ),
    );
  }
}

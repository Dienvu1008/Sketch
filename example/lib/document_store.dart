import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';
import 'package:sketch_engine/sketch_engine.dart' as se;

/// Where the example app keeps documents and diagnostics. On Android it prefers the app-specific external directory
/// (`Android/data/<package>/files`), which can be copied off the device over USB without extra permissions.
class DocumentStore {
  DocumentStore(this.root);

  final Directory root;

  static Future<DocumentStore> open() async {
    Directory? base;
    if (Platform.isAndroid) {
      try {
        base = await getExternalStorageDirectory();
      } catch (_) {
        base = null;
      }
    }
    base ??= await getApplicationDocumentsDirectory();
    final dir = Directory('${base.path}${Platform.pathSeparator}Sketch');
    await dir.create(recursive: true);
    return DocumentStore(dir);
  }

  Directory get diagnostics => Directory('${root.path}${Platform.pathSeparator}diagnostics');

  /// Images to insert (the example app has no file picker).
  Directory get imports => Directory('${root.path}${Platform.pathSeparator}import');

  Future<List<File>> list() async {
    final files = <File>[];
    await for (final e in root.list()) {
      if (e is File && e.path.toLowerCase().endsWith('.skch')) files.add(e);
    }
    files.sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
    return files;
  }

  /// A file name from a title: letters, digits, spaces, dashes and underscores only.
  static String safeName(String title) {
    final cleaned = title.replaceAll(RegExp(r'[^A-Za-z0-9 _\-]'), '').trim();
    return cleaned.isEmpty ? 'sketch' : (cleaned.length > 60 ? cleaned.substring(0, 60) : cleaned);
  }

  File fileFor(String name) => File('${root.path}${Platform.pathSeparator}$name.skch');

  /// Writes atomically: the bytes go to a temporary file, are read back and decoded, and only then replace the
  /// target. A failure at any step leaves the previous file untouched.
  Future<void> save(File target, Uint8List bytes) async {
    final tmp = File('${target.path}.tmp');
    await tmp.writeAsBytes(bytes, flush: true);
    final back = await tmp.readAsBytes();
    se.SketchBinaryReader.open(back); // verifies header, lengths and CRC of what is actually on disk
    await tmp.rename(target.path);
  }

  Future<se.SketchDocument> load(File f) async => se.decodeDocumentBinary(await f.readAsBytes());
}

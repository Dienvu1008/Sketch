// License audit (S5-1a):
//  - the repository and each package carry the unmodified Apache License 2.0 text as LICENSE, and a NOTICE that names
//    it (the project-authored code is Apache-2.0);
//  - every font file in the packages is listed, with its byte size and SHA-256, in the FONTS.md next to it, has the
//    upstream OFL-1.1 text (OFL.txt, exact hash) beside it, is declared in its package's pubspec together with that
//    OFL.txt as an asset, and is named as SIL Open Font License material in the package NOTICE;
//  - no font file sits anywhere else in the packages.
// The fonts are third-party OFL-1.1 files: this check keeps them out of the Apache-licensed code, never relabels them.
//   dart run tools/check_licenses.dart
import 'dart:io';

import '../packages/sketch_engine/lib/src/sha256.dart';

/// SHA-256 of https://www.apache.org/licenses/LICENSE-2.0.txt (11,358 bytes).
const apache2Sha256 = 'cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30';

/// SHA-256 of OFL.txt from notofonts/latin-greek-cyrillic, tag NotoSans-v2.015 (see FONTS.md).
const notoOflSha256 = 'cee9892f9f0cc8fe882c9e9537ee6a89621d86ee7ceaf70b02e2b2b1c25c061a';

/// Directories that may hold font files, and the OFL.txt hash each must have.
const fontDirs = {'packages/sketch_flutter/assets/fonts/noto_sans': notoOflSha256};

const fontExtensions = {'.ttf', '.otf', '.ttc', '.woff', '.woff2'};

void main() {
  var bad = 0;
  void fail(String m) {
    stderr.writeln('license check: $m');
    bad++;
  }

  String hashOf(String path) => sha256Hex(File(path).readAsBytesSync());

  // 1. Apache-2.0 for the project code.
  for (final dir in ['.', 'packages/sketch_engine', 'packages/sketch_flutter']) {
    final license = File('$dir/LICENSE');
    if (!license.existsSync()) {
      fail('$dir/LICENSE is missing');
    } else if (hashOf(license.path) != apache2Sha256) {
      fail('$dir/LICENSE is not the unmodified Apache License 2.0 text');
    }
    final notice = File('$dir/NOTICE');
    if (!notice.existsSync()) {
      fail('$dir/NOTICE is missing');
    } else if (!notice.readAsStringSync().contains('Apache License, Version 2.0')) {
      fail('$dir/NOTICE does not name the Apache License, Version 2.0');
    }
  }

  // 2. Font files: only in the listed directories, each one recorded and licensed there.
  final found = <String>[];
  for (final root in ['packages', 'example']) {
    for (final f in Directory(root).listSync(recursive: true).whereType<File>()) {
      final p = f.path.replaceAll('\\', '/');
      if (p.contains('/build/') || p.contains('/.dart_tool/')) continue;
      final dot = p.lastIndexOf('.');
      if (dot < 0 || !fontExtensions.contains(p.substring(dot).toLowerCase())) continue;
      found.add(p);
    }
  }
  for (final p in found) {
    final dir = p.substring(0, p.lastIndexOf('/'));
    if (!fontDirs.containsKey(dir)) fail('$p: a font file outside the reviewed font directories (${fontDirs.keys.join(', ')})');
  }
  for (final e in fontDirs.entries) {
    final dir = e.key;
    final ofl = File('$dir/OFL.txt');
    if (!ofl.existsSync()) {
      fail('$dir/OFL.txt is missing');
    } else if (hashOf(ofl.path) != e.value) {
      fail('$dir/OFL.txt differs from the upstream OFL-1.1 text recorded for these fonts');
    }
    final fontsMd = File('$dir/FONTS.md');
    final md = fontsMd.existsSync() ? fontsMd.readAsStringSync() : '';
    if (md.isEmpty) fail('$dir/FONTS.md (provenance and hashes) is missing');
    if (!md.contains('SIL Open Font License 1.1')) fail('$dir/FONTS.md does not state the SIL Open Font License 1.1');
    final inDir = [for (final p in found) if (p.startsWith('$dir/')) p];
    if (inDir.isEmpty) fail('$dir holds no font files; remove it from fontDirs or restore the fonts');
    for (final p in inDir) {
      final name = p.substring(dir.length + 1);
      final size = File(p).lengthSync(), hash = hashOf(p);
      // FONTS.md rows: | name | bytes | sha256 |
      final row = RegExp('\\|\\s*${RegExp.escape(name)}\\s*\\|\\s*(\\d+)\\s*\\|\\s*([0-9a-f]{64})\\s*\\|').firstMatch(md);
      if (row == null) {
        fail('$p is not listed in $dir/FONTS.md');
      } else {
        if (int.parse(row.group(1)!) != size) fail('$p: $size bytes, FONTS.md records ${row.group(1)}');
        if (row.group(2) != hash) fail('$p: SHA-256 $hash, FONTS.md records ${row.group(2)} (the file must be the unmodified upstream file)');
      }
    }
    // The package that ships them declares the fonts and the OFL text, and its NOTICE names the OFL.
    final pkg = dir.split('/').take(2).join('/');
    final pubspec = File('$pkg/pubspec.yaml').readAsStringSync();
    final rel = dir.substring(pkg.length + 1);
    if (!pubspec.contains('$rel/OFL.txt')) fail('$pkg/pubspec.yaml does not declare $rel/OFL.txt as an asset');
    for (final p in inDir) {
      final relFont = p.substring(pkg.length + 1);
      if (!pubspec.contains(relFont)) fail('$pkg/pubspec.yaml does not declare $relFont');
    }
    final notice = File('$pkg/NOTICE');
    if (notice.existsSync()) {
      final n = notice.readAsStringSync();
      if (!n.contains('SIL Open Font License') || !n.contains('NOT covered by the Apache License')) {
        fail('$pkg/NOTICE must state that the bundled fonts are SIL Open Font License material, not Apache-2.0');
      }
    }
  }

  if (bad == 0) stdout.writeln('licenses OK (Apache-2.0 code: 3 LICENSE/NOTICE pairs; ${found.length} OFL-1.1 font files recorded)');
  // `dart run` ignores the value main returns; only exitCode reaches check_all.
  exitCode = bad == 0 ? 0 : 1;
}

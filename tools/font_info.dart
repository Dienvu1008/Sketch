// Prints the facts the font-asset license policy (ADR-0017) asks to record for each bundled font file: name-table
// records (copyright, family, subfamily, version, license), SHA-256, size, and whether every Vietnamese letter is in
// the character map.
//
//   dart run tools/font_info.dart packages/sketch_flutter/assets/fonts/noto_sans/*.ttf
//
// Pure Dart, no dependencies. Reads TrueType/OpenType 'name' (platform 3, encoding 1, UTF-16BE) and 'cmap' format 4
// and 12 subtables.
import 'dart:io';
import 'dart:typed_data';

import '../packages/sketch_engine/lib/src/sha256.dart';

/// Every precomposed Vietnamese letter, lower and upper case: a ă â đ e ê i o ô ơ u ư y with the five tone marks.
const vietnameseLetters = 'aàáảãạăằắẳẵặâầấẩẫậbcdđeèéẻẽẹêềếểễệghiìíỉĩịklmnoòóỏõọôồốổỗộơờớởỡợpqrstuùúủũụưừứửữựvxyỳýỷỹỵ'
    'AÀÁẢÃẠĂẰẮẲẴẶÂẦẤẨẪẬBCDĐEÈÉẺẼẸÊỀẾỂỄỆGHIÌÍỈĨỊKLMNOÒÓỎÕỌÔỒỐỔỖỘƠỜỚỞỠỢPQRSTUÙÚỦŨỤƯỪỨỬỮỰVXYỲÝỶỸỴ'
    '\u0300\u0301\u0303\u0309\u0323'; // combining grave, acute, tilde, hook above, dot below (decomposed input)

class FontFile {
  FontFile(this.bytes) : _d = ByteData.sublistView(bytes) {
    final n = _d.getUint16(4);
    for (var i = 0; i < n; i++) {
      final r = 12 + i * 16;
      final tag = String.fromCharCodes(bytes.sublist(r, r + 4));
      _tables[tag] = (_d.getUint32(r + 8), _d.getUint32(r + 12));
    }
  }

  final Uint8List bytes;
  final ByteData _d;
  final Map<String, (int, int)> _tables = {};

  /// Name records for Windows Unicode BMP, English (US) where present, keyed by name id.
  Map<int, String> names() {
    final t = _tables['name'];
    if (t == null) return {};
    final (off, _) = t;
    final count = _d.getUint16(off + 2), strings = off + _d.getUint16(off + 4);
    final out = <int, String>{};
    for (var i = 0; i < count; i++) {
      final r = off + 6 + i * 12;
      final platform = _d.getUint16(r), encoding = _d.getUint16(r + 2), language = _d.getUint16(r + 4);
      final id = _d.getUint16(r + 6), len = _d.getUint16(r + 8), at = _d.getUint16(r + 10);
      if (platform != 3 || encoding != 1 || language != 0x409) continue;
      final units = [for (var k = 0; k < len; k += 2) _d.getUint16(strings + at + k)];
      out[id] = String.fromCharCodes(units);
    }
    return out;
  }

  /// All mapped code points (format 4 and format 12 subtables).
  Set<int> codePoints() {
    final t = _tables['cmap'];
    final out = <int>{};
    if (t == null) return out;
    final (off, _) = t;
    final n = _d.getUint16(off + 2);
    for (var i = 0; i < n; i++) {
      final sub = off + _d.getUint32(off + 4 + i * 8 + 4);
      final format = _d.getUint16(sub);
      if (format == 4) {
        final segs = _d.getUint16(sub + 6) ~/ 2;
        final ends = sub + 14, starts = ends + segs * 2 + 2, deltas = starts + segs * 2, ranges = deltas + segs * 2;
        for (var s = 0; s < segs; s++) {
          final end = _d.getUint16(ends + s * 2), start = _d.getUint16(starts + s * 2);
          final delta = _d.getInt16(deltas + s * 2), ro = _d.getUint16(ranges + s * 2);
          for (var c = start; c <= end && c != 0xFFFF; c++) {
            int glyph;
            if (ro == 0) {
              glyph = (c + delta) & 0xFFFF;
            } else {
              final g = _d.getUint16(ranges + s * 2 + ro + (c - start) * 2);
              glyph = g == 0 ? 0 : (g + delta) & 0xFFFF;
            }
            if (glyph != 0) out.add(c);
          }
        }
      } else if (format == 12) {
        final groups = _d.getUint32(sub + 12);
        for (var g = 0; g < groups; g++) {
          final r = sub + 16 + g * 12;
          final a = _d.getUint32(r), b = _d.getUint32(r + 4), glyph = _d.getUint32(r + 8);
          for (var c = a; c <= b; c++) {
            if (glyph + (c - a) != 0) out.add(c);
          }
        }
      }
    }
    return out;
  }
}

void main(List<String> args) {
  for (final path in args) {
    final bytes = File(path).readAsBytesSync();
    final f = FontFile(bytes);
    final n = f.names();
    final cps = f.codePoints();
    final missing = vietnameseLetters.runes.where((r) => !cps.contains(r)).map(String.fromCharCode).toList();
    stdout
      ..writeln(path.split(RegExp(r'[\\/]')).last)
      ..writeln('  size: ${bytes.length} bytes, sha256: ${sha256Hex(bytes)}')
      ..writeln('  family: ${n[1]} / ${n[2]}; full name: ${n[4]}')
      ..writeln('  version: ${n[5]}')
      ..writeln('  copyright: ${n[0]}')
      ..writeln('  trademark: ${n[7] ?? '(none)'}')
      ..writeln('  license: ${n[13]?.replaceAll('\n', ' ')}')
      ..writeln('  license URL: ${n[14]}')
      ..writeln('  mapped code points: ${cps.length}; Vietnamese letters missing: ${missing.isEmpty ? 'none' : missing.join(' ')}');
  }
}

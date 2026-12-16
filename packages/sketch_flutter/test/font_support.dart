import 'dart:io';

import 'package:flutter/services.dart';
import 'package:sketch_flutter/sketch_flutter.dart';

/// Widget tests do not load package fonts. This registers the bundled Noto Sans files under the same family name the
/// app uses, so tests lay out text with the real font.
Future<void> loadBundledFonts() async {
  final loader = FontLoader(bundledFontFamily);
  for (final f in ['NotoSans-Regular.ttf', 'NotoSans-Bold.ttf', 'NotoSans-Italic.ttf', 'NotoSans-BoldItalic.ttf']) {
    final bytes = File('assets/fonts/noto_sans/$f').readAsBytesSync();
    loader.addFont(Future.value(ByteData.sublistView(bytes)));
  }
  await loader.load();
}

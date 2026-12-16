import 'package:flutter/material.dart';

import 'banded_spike.dart';

// SPIKE (S4-4 B2). Runs the measurement once and writes the JSON report to OUT, then exits.
//   flutter build windows --profile --dart-define=OUT=D:/path/result.json
//   flutter build apk --profile --dart-define=OUT=/sdcard/Android/data/dev.sketch.banded_cache_spike/files/result.json
const _out = String.fromEnvironment('OUT');

void main() => runApp(MaterialApp(home: BandedSpikePage(auto: _out.isNotEmpty, exitWhenDone: _out.isNotEmpty, outPath: _out.isEmpty ? null : _out)));
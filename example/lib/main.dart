import 'package:flutter/material.dart';
import 'package:sketch_flutter/sketch_flutter.dart';

import 'bench.dart';
import 'editor_bench.dart';
import 'editor_page.dart';
import 'overview_spike.dart';
import 'proxy_bench.dart';
import 's4_bench.dart';
import 'sketch_page.dart';

// Run the benchmark unattended (profile build):
//   flutter build windows --profile --dart-define=AUTO=bench --dart-define=SUITE=all --dart-define=OUT=D:/path/result.json
const _auto = String.fromEnvironment('AUTO');
const _out = String.fromEnvironment('OUT');
const _suite = String.fromEnvironment('SUITE', defaultValue: 'all');

void main() {
  // ADR-0017: the bundled font's license is shown on the app's license page.
  registerSketchFontLicenses();
  runApp(const ExampleApp());
}

class ExampleApp extends StatelessWidget {
  const ExampleApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Sketch engine example',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: Colors.indigo, useMaterial3: true),
      // The Sketch widgets' strings: the English implementation of the localization contract (S5-1a).
      localizationsDelegates: const [SketchLocalizationsDelegate.english],
      home: _auto == 'bench'
          ? switch (_suite) {
              'proxy' => ProxyBenchPage(auto: true, outPath: _out.isEmpty ? null : _out),
              's4' => S4BenchPage(auto: true, outPath: _out.isEmpty ? null : _out),
              'editor' => EditorBenchPage(auto: true, exitWhenDone: true, outPath: _out.isEmpty ? null : _out),
        'connectors' => EditorBenchPage(auto: true, exitWhenDone: true, connectors: true, outPath: _out.isEmpty ? null : _out),
              'overview' => OverviewSpikePage(auto: true, exitWhenDone: true, outPath: _out.isEmpty ? null : _out),
              _ => BenchPage(auto: true, outPath: _out.isEmpty ? null : _out, suite: _suite),
            }
          : const _Home(),
    );
  }
}

class _Home extends StatelessWidget {
  const _Home();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Sketch engine example')),
      body: ListView(children: [
        ListTile(
          key: const ValueKey('home-editor'),
          leading: const Icon(Icons.gesture),
          title: const Text('Sketch and whiteboard editor'),
          subtitle: const Text('Draw, shapes, text, sticky notes, select and transform, layers, SKCH, diagnostics'),
          onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const EditorPage())),
        ),
        ListTile(
          leading: const Icon(Icons.draw),
          title: const Text('Sketch: pen, mouse, touch, undo, export'),
          subtitle: const Text('Input lab: arbitration decisions and the pressure probe'),
          onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const SketchPage())),
        ),
        ListTile(
          leading: const Icon(Icons.speed),
          title: const Text('Benchmark (S2 rendering)'),
          subtitle: const Text('Use a profile build for meaningful numbers'),
          onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const BenchPage())),
        ),
        ListTile(
          leading: const Icon(Icons.layers),
          title: const Text('Benchmark (S3 gesture proxy)'),
          subtitle: const Text('Profile build; the report goes to the clipboard'),
          onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const ProxyBenchPage())),
        ),
        ListTile(
          leading: const Icon(Icons.timer_outlined),
          title: const Text('Benchmark (S4-2 full editor)'),
          subtitle: const Text('Profile build; drives the real editor; the report goes to the clipboard'),
          onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const EditorBenchPage(auto: true))),
        ),
      ]),
    );
  }
}

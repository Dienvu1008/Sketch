import 'package:flutter/material.dart';

import 'bench.dart';
import 'sketch_page.dart';

// Run the benchmark unattended (profile build):
//   flutter build windows --profile --dart-define=AUTO=bench --dart-define=SUITE=all --dart-define=OUT=D:/path/result.json
const _auto = String.fromEnvironment('AUTO');
const _out = String.fromEnvironment('OUT');
const _suite = String.fromEnvironment('SUITE', defaultValue: 'all');

void main() => runApp(const ExampleApp());

class ExampleApp extends StatelessWidget {
  const ExampleApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Sketch engine example',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: Colors.indigo, useMaterial3: true),
      home: _auto == 'bench' ? BenchPage(auto: true, outPath: _out.isEmpty ? null : _out, suite: _suite) : const _Home(),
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
          leading: const Icon(Icons.draw),
          title: const Text('Sketch: pen, mouse, touch, undo, export'),
          subtitle: const Text('Manual testing and the device checklist'),
          onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const SketchPage())),
        ),
        ListTile(
          leading: const Icon(Icons.speed),
          title: const Text('Benchmark'),
          subtitle: const Text('Use a profile build for meaningful numbers'),
          onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const BenchPage())),
        ),
      ]),
    );
  }
}

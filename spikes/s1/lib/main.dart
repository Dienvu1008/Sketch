import 'package:flutter/material.dart';

import 'flutter/bench.dart';
import 'flutter/playground.dart';

// Run the benchmark unattended:
//   flutter run --profile -d windows --dart-define=AUTO=bench --dart-define=OUT=D:/path/result.json
const _auto = String.fromEnvironment('AUTO');
const _out = String.fromEnvironment('OUT');

void main() {
  runApp(const SpikeApp());
}

class SpikeApp extends StatelessWidget {
  const SpikeApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Sketch S1 spikes',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: Colors.indigo, useMaterial3: true),
      home: _auto == 'bench' ? BenchPage(auto: true, outPath: _out.isEmpty ? null : _out) : const _Home(),
    );
  }
}

class _Home extends StatelessWidget {
  const _Home();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Sketch S1 spikes')),
      body: ListView(children: [
        ListTile(
          leading: const Icon(Icons.draw),
          title: const Text('Playground: pen, mouse, touch, pressure probe'),
          subtitle: const Text('S1-1, S1-3, S1-5 on a device'),
          onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const PlaygroundPage())),
        ),
        ListTile(
          leading: const Icon(Icons.speed),
          title: const Text('Benchmark (S1-4)'),
          subtitle: const Text('Use a profile build for meaningful numbers'),
          onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const BenchPage())),
        ),
      ]),
    );
  }
}

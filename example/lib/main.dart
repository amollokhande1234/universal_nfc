// A small app to try universal_nfc on Windows or Android.
//
//   cd example
//   flutter create . --platforms=android,windows   (first time only)
//   flutter run -d windows        or        flutter run -d <your phone>
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:universal_nfc/universal_nfc.dart';

void main() => runApp(const MaterialApp(home: NfcDemo()));

class NfcDemo extends StatefulWidget {
  const NfcDemo({super.key});

  @override
  State<NfcDemo> createState() => _NfcDemoState();
}

class _NfcDemoState extends State<NfcDemo> {
  NfcSource _source = NfcSource.auto;
  UniversalNfc? _nfc;
  StreamSubscription<NfcEvent>? _sub;

  String _reader = 'none';
  String _state = 'idle';
  String _tag = 'Place a tag on the reader';
  String _note = '';

  @override
  void initState() {
    super.initState();
    _create();
  }

  Future<void> _create() async {
    await _sub?.cancel();
    await _nfc?.dispose();
    final nfc = UniversalNfc(source: _source, logger: debugPrint);
    _nfc = nfc;
    _sub = nfc.events.listen(_onEvent);
    setState(() {
      _reader = 'none';
      _tag = 'Place a tag on the reader';
    });
    await nfc.start(); // never throws just because there is no NFC
  }

  void _onEvent(NfcEvent e) {
    setState(() {
      switch (e) {
        case NfcStateChanged(:final state):
          _state = state.name;
        case ReaderConnected(:final readerName, :final source):
          _reader = '$readerName (${source?.name ?? 'pc/sc'})';
        case ReaderDisconnected():
          _reader = 'none';
        case TagRead(:final fields, :final uid):
          _tag = 'UID $uid\n$fields';
        case UnknownTag(:final fields, :final uid):
          _tag = 'UID $uid\n$fields';
        case TagUnreadable(:final error, :final uid):
          _tag = 'UID $uid\nUnreadable: $error';
        case TagRemoved():
          _tag = 'Place a tag on the reader';
        case TagWritten(:final bytesUsed, :final capacity):
          _note = 'Written: $bytesUsed of $capacity bytes used';
        case ReaderProbeChanged(:final status):
          _note = 'Reader status: ${status.name}';
        default:
          break;
      }
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    _nfc?.dispose();
    super.dispose();
  }

  Future<void> _write() async {
    final result = await _nfc?.write({'demo': DateTime.now().toIso8601String()});
    if (result == null) return;
    setState(() => _note = result.ok ? 'Write OK' : 'Write failed: ${result.error}');
  }

  Future<void> _diagnose() async {
    final report = await _nfc?.diagnose();
    if (report == null) return;
    setState(() => _note = report.report());
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('universal_nfc')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          SegmentedButton<NfcSource>(
            segments: const [
              ButtonSegment(value: NfcSource.auto, label: Text('Auto')),
              ButtonSegment(value: NfcSource.external, label: Text('USB reader')),
              ButtonSegment(value: NfcSource.builtIn, label: Text('Built-in')),
            ],
            selected: {_source},
            onSelectionChanged: (s) {
              _source = s.first;
              _create();
            },
          ),
          const SizedBox(height: 16),
          Text('State: $_state'),
          Text('Reader: $_reader'),
          const SizedBox(height: 16),
          Text(_tag, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 16),
          Wrap(spacing: 8, children: [
            if (_nfc?.isSessionBased ?? false)
              FilledButton(
                onPressed: () => _nfc?.scan(),
                child: const Text('Scan tag'), // iOS: opens the system scan sheet
              ),
            FilledButton(onPressed: _write, child: const Text('Write test data')),
            OutlinedButton(onPressed: _diagnose, child: const Text('Diagnose')),
            OutlinedButton(
              onPressed: () => _nfc?.openNfcSettings(),
              child: const Text('NFC settings'),
            ),
          ]),
          const SizedBox(height: 16),
          Text(_note),
        ],
      ),
    );
  }
}

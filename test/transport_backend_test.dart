import 'package:flutter_test/flutter_test.dart';
import 'package:universal_nfc/testing.dart';
import 'package:universal_nfc/universal_nfc.dart';

import 'support.dart';

/// A PC/SC style reader transport without a Mac.
class FakeTransport implements ReaderTransport {
  bool supported = true;
  final Set<String> readers = {};
  String? openId;
  FakeType2Tag? tag;

  void plugIn(String name) => readers.add(name);

  void unplug(String name) {
    readers.remove(name);
    if (openId == name) {
      openId = null;
    }
  }

  @override
  Future<bool> isSupported() async => supported;

  @override
  Future<List<ReaderEndpoint>> listReaders() async => !supported
      ? const []
      : [for (final r in readers) ReaderEndpoint(id: r, name: r)];

  @override
  Future<bool> open(String id) async {
    openId = readers.contains(id) ? id : null;
    return openId != null;
  }

  @override
  Future<void> close() async => openId = null;

  @override
  Future<int?> slotStatus() async => openId == null ? null : (tag == null ? 2 : 0);

  @override
  Future<List<int>?> powerOn() async => (openId != null && tag != null) ? [0x3B] : null;

  @override
  Future<void> powerOff() async {}

  @override
  Future<List<int>?> transmit(List<int> apdu) async {
    final t = tag;
    if (openId == null || t == null) {
      return null;
    }
    return t.transmit(apdu);
  }
}

List<int> programmed(NfcData data) => [
      0x01, 0x03, 0xA0, 0x0C, 0x34,
      ...Type2Layout.wrapTlv(const NdefJsonCodec().encode(data)),
    ];

void main() {
  final industry = NfcTagModel<int>.define(
    id: 'industry',
    requiredKeys: {'ind', 'sub'},
    parse: (f) => f.requireInt('ind'),
  );

  late FakeTransport transport;
  UniversalNfc? nfc;
  late List<NfcEvent> events;

  UniversalNfc create({bool allowAnyReader = true}) {
    final n = UniversalNfc(
      models: [industry],
      backend: TransportBackend(
        platform: 'macOS',
        transport: transport,
        allowAnyReader: allowAnyReader,
        pollInterval: const Duration(milliseconds: 10),
        removalDebounce: const Duration(milliseconds: 20),
        probe: NfcProbeConfig.milliseconds(60),
        noReaderHint: 'No PC/SC reader found. Plug in the USB reader.',
        unsupportedHint: 'PC/SC could not be used.',
      ),
    );
    n.events.listen(events.add);
    nfc = n;
    return n;
  }

  bool seen<T extends NfcEvent>() => events.any((e) => e is T);

  setUp(() {
    transport = FakeTransport();
    events = [];
  });

  tearDown(() async => nfc?.dispose());

  test('reader, tag and removal: the whole lifecycle', () async {
    transport.plugIn('ACS ACR1552 Reader');
    final n = create();
    await n.start();
    await until(() => seen<ReaderConnected>());

    final connected = events.whereType<ReaderConnected>().single;
    expect(connected.source, NfcSource.external);
    expect(connected.profileId, 'acr1552');
    expect(n.readerName, 'ACS ACR1552 Reader');

    transport.tag = FakeType2Tag(initialUserData: programmed({'ind': '2', 'sub': '1'}));
    await until(() => seen<TagRead>());
    expect(events.whereType<TagRead>().single.valueAs<int>(), 2);

    transport.tag = null;
    await until(() => seen<TagRemoved>());

    transport.unplug('ACS ACR1552 Reader');
    await until(() => seen<ReaderDisconnected>());
    expect(n.state, NfcReaderState.waitingForReader);
  });

  test('a reader plugged in after start is found', () async {
    final n = create();
    await n.start();
    await until(() => n.probeStatus == ProbeStatus.noReader);

    transport.plugIn('ACS ACR122U PICC Interface');
    await until(() => seen<ReaderConnected>());
    expect(events.whereType<ReaderConnected>().single.profileId, 'acr122u');
  });

  test('an unknown reader uses the generic profile; it can be refused', () async {
    transport.plugIn('Some Vendor NFC Reader');
    final n = create();
    await n.start();
    await until(() => seen<ReaderConnected>());
    expect(events.whereType<ReaderConnected>().single.profileId, 'generic');
    await n.dispose();

    events.clear();
    final strict = create(allowAnyReader: false);
    await strict.start();
    await Future<void>.delayed(const Duration(milliseconds: 250));
    expect(strict.isReaderConnected, isFalse);
  });

  test('without PC/SC: start does not throw and the reason is reported', () async {
    transport.supported = false;
    final n = create();

    expect(await n.isAvailable(), isFalse);
    await n.start(); // must not throw
    await until(() => n.probeStatus == ProbeStatus.unsupported);

    final report = await n.diagnose();
    expect(report.healthy, isFalse);
    expect(report.notes.join(' '), contains('PC/SC could not be used'));
  });

  test('no reader plugged in: tells the user what to do', () async {
    final n = create();
    await n.start();
    await until(() => n.probeStatus == ProbeStatus.noReader);
    final report = await n.diagnose();
    expect(report.platform, 'macOS');
    expect(report.notes.join(' '), contains('Plug in the USB reader'));
  });

  test('writing and reading back through the reader', () async {
    transport.plugIn('ACS ACR1552 Reader');
    transport.tag = FakeType2Tag();
    final n = create();
    await n.start();
    await until(() => seen<TagUnreadable>()); // blank tag: read finished

    final result = await n.write({'ind': '2', 'sub': '1'}, modelId: 'industry');
    expect(result.ok, isTrue, reason: result.error);
    expect(
      const NdefJsonCodec().decode(transport.tag!.userData).fields,
      {'m': 'industry', 'ind': '2', 'sub': '1'},
    );
  });

  test('writing refuses data that does not fit', () async {
    transport.plugIn('ACS ACR1552 Reader');
    transport.tag = FakeType2Tag();
    final n = create();
    await n.start();
    await until(() => seen<TagUnreadable>());

    final result = await n.write({'text': 'a' * 200});
    expect(result.ok, isFalse);
    expect(transport.tag!.writeCount, 0);
  });

  test('continuous platforms need no scan button', () async {
    final n = create();
    expect(n.isSessionBased, isFalse);
    expect(await n.scan(), isTrue); // nothing to start; NFC is available
    transport.supported = false;
    expect(await n.scan(), isFalse);
  });

  test('the scan speed can be changed while running', () async {
    final n = create();
    await n.start();
    expect(n.setProbe(NfcProbeConfig.seconds(1)), isTrue);
  });
}

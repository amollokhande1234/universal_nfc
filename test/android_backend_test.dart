import 'package:flutter_test/flutter_test.dart';
import 'package:universal_nfc/testing.dart';
import 'package:universal_nfc/universal_nfc.dart';

import 'support.dart';

/// Shared behaviour of both fake readers.
abstract class FakeBase implements AndroidReaderTransport {
  FakeType2Tag? tag;
  String? openId;

  bool get isOpen => openId != null;

  @override
  Future<void> close() async => openId = null;

  @override
  Future<int?> slotStatus() async => !isOpen ? null : (tag == null ? 2 : 0);

  @override
  Future<List<int>?> powerOn() async => (isOpen && tag != null) ? [0x3B] : null;

  @override
  Future<void> powerOff() async {}
}

/// An external USB-C reader.
class FakeUsb extends FakeBase {
  bool host = true;
  bool grant = true;
  int permissionRequests = 0;
  final Map<String, bool> devices = {}; // id -> user allowed it

  @override
  String get kind => 'usb';

  void plugIn(String id, {bool allowed = true}) => devices[id] = allowed;

  void unplug(String id) {
    devices.remove(id);
    if (openId == id) openId = null;
  }

  @override
  Future<bool> isSupported() async => host;

  @override
  Future<List<AndroidReaderInfo>> listReaders() async => !host
      ? const []
      : [
          for (final e in devices.entries)
            AndroidReaderInfo(
              id: e.key,
              name: 'ACS ACR1552 USB Reader',
              hasPermission: e.value,
            ),
        ];

  @override
  Future<bool> requestPermission(String id) async {
    permissionRequests++;
    if (grant && devices.containsKey(id)) devices[id] = true;
    return grant;
  }

  @override
  Future<bool> open(String id) async {
    openId = devices[id] == true ? id : null;
    return openId != null;
  }

  @override
  Future<List<int>?> transmit(List<int> apdu) async {
    final t = tag;
    if (!isOpen || t == null) return null;
    return t.transmit(apdu);
  }
}

/// The phone's own NFC chip: speaks raw Type 2 commands, like the real one.
class FakeBuiltIn extends FakeBase implements BuiltInNfcTransport {
  bool present = true;
  bool enabled = true;
  int settingsOpened = 0;

  @override
  String get kind => 'builtin';

  @override
  Future<BuiltInNfcStatus> status() async =>
      BuiltInNfcStatus(present: present, enabled: enabled);

  @override
  Future<bool> isSupported() async => present;

  @override
  Future<List<AndroidReaderInfo>> listReaders() async => (present && enabled)
      ? const [
          AndroidReaderInfo(
            id: 'builtin',
            name: 'Built-in NFC',
            hasPermission: true,
            isBuiltIn: true,
          ),
        ]
      : const [];

  @override
  Future<bool> requestPermission(String id) async => true;

  @override
  Future<bool> open(String id) async {
    openId = (present && enabled) ? id : null;
    return openId != null;
  }

  @override
  Future<List<int>?> transmit(List<int> apdu) async {
    final t = tag;
    if (!isOpen || t == null) return null;
    return Type2ApduTranslator(
      readUid: () async => t.removed ? null : t.uid,
      transceive: t.transceiveRaw,
    ).transmit(apdu);
  }

  @override
  Future<void> openSettings() async => settingsOpened++;
}

List<int> programmed(NfcData data) => [
      0x01,
      0x03,
      0xA0,
      0x0C,
      0x34,
      ...Type2Layout.wrapTlv(const NdefJsonCodec().encode(data)),
    ];

void main() {
  final industry = NfcTagModel<int>.define(
    id: 'industry',
    requiredKeys: {'ind', 'sub'},
    parse: (f) => f.requireInt('ind'),
  );

  late FakeUsb usb;
  late FakeBuiltIn chip;
  UniversalNfc? nfc;
  late List<NfcEvent> events;

  UniversalNfc create({NfcSource source = NfcSource.auto}) {
    final n = UniversalNfc(
      models: [industry],
      backend: AndroidBackend(
        source: source,
        usb: usb,
        builtIn: chip,
        pollInterval: const Duration(milliseconds: 10),
        removalDebounce: const Duration(milliseconds: 20),
        probe: NfcProbeConfig.milliseconds(60),
      ),
    );
    n.events.listen(events.add);
    nfc = n;
    return n;
  }

  bool seen<T extends NfcEvent>() => events.any((e) => e is T);

  setUp(() {
    usb = FakeUsb();
    chip = FakeBuiltIn();
    events = [];
  });

  tearDown(() async => nfc?.dispose());

  group('which reader is used (auto)', () {
    test('an external USB-C reader is preferred when it is connected',
        () async {
      usb.plugIn('u1');
      final n = create();
      await n.start();
      await until(() => n.activeSource != null);

      expect(n.activeSource, NfcSource.external);
      expect(n.readerName, 'ACS ACR1552 USB Reader');
    });

    test('without an external reader the built-in NFC is used', () async {
      final n = create();
      await n.start();
      await until(() => n.activeSource != null);

      expect(n.activeSource, NfcSource.builtIn);
      expect(n.readerName, 'Built-in NFC');
      expect(
          events.whereType<ReaderConnected>().single.source, NfcSource.builtIn);
    });

    test(
        'switches to the reader when it is plugged in, and back when unplugged',
        () async {
      final n = create();
      await n.start();
      await until(() => n.activeSource == NfcSource.builtIn);

      usb.plugIn('u1');
      await until(() => n.activeSource == NfcSource.external);

      usb.unplug('u1');
      await until(() => n.activeSource == NfcSource.builtIn);

      expect(events.whereType<ReaderDisconnected>(), hasLength(2));
    });

    test(
        'a reader that the user has not allowed yet: built-in NFC works meanwhile',
        () async {
      usb.grant = false;
      usb.plugIn('u1', allowed: false);
      final n = create();
      await n.start();
      await until(() => n.activeSource == NfcSource.builtIn);
      expect(usb.permissionRequests, 1);

      // the user allows it later: switch over
      usb.devices['u1'] = true;
      await until(() => n.activeSource == NfcSource.external);
    });

    test('the permission prompt is shown once, not on every scan', () async {
      usb.grant = false;
      usb.plugIn('u1', allowed: false);
      final n = create();
      await n.start();
      await until(() => n.activeSource == NfcSource.builtIn);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(usb.permissionRequests, 1);
    });
  });

  group('forcing a source', () {
    test('external only: the phone\'s NFC is ignored', () async {
      final n = create(source: NfcSource.external);
      await n.start();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(n.isReaderConnected, isFalse);
      expect(n.probeStatus, ProbeStatus.noReader);

      usb.plugIn('u1');
      await until(() => n.activeSource == NfcSource.external);
    });

    test('built-in only: a USB reader is ignored', () async {
      usb.plugIn('u1');
      final n = create(source: NfcSource.builtIn);
      await n.start();
      await until(() => n.activeSource == NfcSource.builtIn);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(n.activeSource, NfcSource.builtIn);
      expect(usb.permissionRequests, 0);
    });
  });

  group('never breaking the app', () {
    test('a phone with no NFC and no USB host: start does not throw', () async {
      chip.present = false;
      usb.host = false;
      final n = create();

      expect(await n.isAvailable(), isFalse);
      await n.start(); // must not throw
      await until(() => n.probeStatus == ProbeStatus.unsupported);
      expect(n.state, NfcReaderState.waitingForReader);

      final report = await n.diagnose();
      expect(report.healthy, isFalse);
      expect(report.notes.join(' '), contains('no built-in NFC'));
      expect(report.notes.join(' '), contains('USB host'));
    });

    test('NFC switched off: reported, and it connects once switched on',
        () async {
      chip.enabled = false;
      final n = create();
      await n.start();
      await until(() => n.probeStatus == ProbeStatus.nfcDisabled);
      expect(n.isReaderConnected, isFalse);

      expect(await n.openNfcSettings(), isTrue);
      expect(chip.settingsOpened, 1);

      chip.enabled = true; // the user switched it on
      await until(() => n.activeSource == NfcSource.builtIn);
    });

    test(
        'no NFC chip, no reader plugged in: tells the user to connect one (USB-C)',
        () async {
      chip.present = false;
      final n = create();
      await n.start();
      await until(() => n.probeStatus == ProbeStatus.noReader);

      final report = await n.diagnose();
      expect(report.notes.join(' '), contains('USB-C'));
      expect(report.healthy, isFalse);
    });

    test('a healthy phone has nothing to complain about', () async {
      final n = create();
      await n.start();
      await until(() => n.isReaderConnected);

      final report = await n.diagnose();
      expect(report.healthy, isTrue);
      expect(report.notes, isEmpty);
      expect(report.readers, contains('Built-in NFC'));
    });

    test('the NFC being switched off while in use detaches cleanly', () async {
      final n = create();
      await n.start();
      await until(() => n.isReaderConnected);

      chip.enabled = false;
      await until(() => seen<ReaderDisconnected>());
      expect(n.state, NfcReaderState.waitingForReader);
    });
  });

  group('reading and writing', () {
    test('a tag on the built-in NFC is read, then removal is noticed',
        () async {
      chip.tag =
          FakeType2Tag(initialUserData: programmed({'ind': '2', 'sub': '1'}));
      final n = create();
      await n.start();
      await until(() => seen<TagRead>());

      final read = events.whereType<TagRead>().single;
      expect(read.valueAs<int>(), 2);
      expect(read.uid, '04A1B2C3D4E580');

      chip.tag = null;
      await until(() => seen<TagRemoved>());
    });

    test('a tag on the USB reader is read', () async {
      usb.plugIn('u1');
      usb.tag =
          FakeType2Tag(initialUserData: programmed({'ind': '3', 'sub': '4'}));
      final n = create();
      await n.start();
      await until(() => seen<TagRead>());
      expect(events.whereType<TagRead>().single.valueAs<int>(), 3);
    });

    test('writing through the built-in NFC works and is verified', () async {
      chip.tag = FakeType2Tag(); // blank, NDEF formatted
      final n = create();
      await n.start();
      await until(() => seen<TagUnreadable>());

      final result =
          await n.write({'ind': '2', 'sub': '1'}, modelId: 'industry');
      expect(result.ok, isTrue, reason: result.error);
      expect(
        const NdefJsonCodec().decode(chip.tag!.userData).fields,
        {'m': 'industry', 'ind': '2', 'sub': '1'},
      );
    });

    test('writing through the USB reader refuses data that does not fit',
        () async {
      usb.plugIn('u1');
      usb.tag = FakeType2Tag();
      final n = create();
      await n.start();
      await until(() => seen<TagUnreadable>());

      final result = await n.write({'text': 'a' * 200});
      expect(result.ok, isFalse);
      expect(usb.tag!.writeCount, 0);
    });
  });
}

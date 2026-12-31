import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:universal_nfc/testing.dart';
import 'package:universal_nfc/universal_nfc.dart';

import 'support.dart';

/// The iPhone's scan sheet and a tag you can hold to it, without an iPhone.
class FakeIos implements IosNfcTransport {
  bool available = true;
  FakeType2Tag? tag;
  final _ctrl = StreamController<IosSessionEvent>.broadcast();

  int begun = 0;
  int ended = 0;
  bool sheetOpen = false;
  String? lastBeginMessage;
  String? lastEndMessage;
  String? lastEndError;

  @override
  Future<bool> isReadingAvailable() async => available;

  @override
  Future<void> attach() async {}

  @override
  Future<void> detach() async {}

  @override
  Stream<IosSessionEvent> get events => _ctrl.stream;

  @override
  Future<bool> beginSession(String? message) async {
    if (!available) {
      return false;
    }
    begun++;
    lastBeginMessage = message;
    sheetOpen = true;
    return true;
  }

  @override
  Future<void> endSession({String? message, String? error}) async {
    ended++;
    lastEndMessage = message;
    lastEndError = error;
    sheetOpen = false;
  }

  @override
  Future<List<int>?> transceive(List<int> command) async {
    return tag?.transceiveRaw(command);
  }

  @override
  Future<List<int>?> uid() async => tag?.uid;

  void holdTag() => _ctrl.add(IosTagConnected(tag!.uid));

  void userCancels() =>
      _ctrl.add(const IosSessionEnded(cancelled: true, error: 'Cancelled'));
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

  late FakeIos ios;
  UniversalNfc? nfc;
  late List<NfcEvent> events;

  UniversalNfc create({
    NfcSource source = NfcSource.auto,
    Duration writeTimeout = const Duration(seconds: 5),
  }) {
    final n = UniversalNfc(
      models: [industry],
      backend: IosBackend(
          source: source, transport: ios, writeTimeout: writeTimeout),
    );
    n.events.listen(events.add);
    nfc = n;
    return n;
  }

  bool seen<T extends NfcEvent>() => events.any((e) => e is T);

  setUp(() {
    ios = FakeIos();
    events = [];
  });

  tearDown(() async => nfc?.dispose());

  group('reading', () {
    test('start reports the iPhone as ready without opening the sheet',
        () async {
      final n = create();
      await n.start();
      await until(() => n.isReaderConnected);

      expect(n.activeSource, NfcSource.builtIn);
      expect(n.readerName, 'iPhone NFC');
      expect(n.state, NfcReaderState.listening);
      expect(n.isSessionBased, isTrue);
      expect(ios.begun, 0);
    });

    test('scan opens the sheet; a tag is read; the sheet closes', () async {
      ios.tag =
          FakeType2Tag(initialUserData: programmed({'ind': '2', 'sub': '1'}));
      final n = create();
      await n.start();
      await until(() => n.isReaderConnected);

      expect(await n.scan(), isTrue);
      expect(ios.sheetOpen, isTrue);
      expect(ios.lastBeginMessage, 'Hold your iPhone near the NFC tag.');

      ios.holdTag();
      await until(() => seen<TagRemoved>());

      final read = events.whereType<TagRead>().single;
      expect(read.valueAs<int>(), 2);
      expect(read.uid, '04A1B2C3D4E580');
      expect(ios.sheetOpen, isFalse);
      expect(ios.lastEndMessage, 'Done');
      expect(n.state, NfcReaderState.listening);
    });

    test('the message in the sheet can be chosen', () async {
      final n = create();
      await n.start();
      await until(() => n.isReaderConnected);
      await n.scan(message: 'Scan the visitor badge');
      expect(ios.lastBeginMessage, 'Scan the visitor badge');
    });

    test('scanning twice does not open a second sheet', () async {
      final n = create();
      await n.start();
      await until(() => n.isReaderConnected);
      await n.scan();
      await n.scan();
      expect(ios.begun, 1);
    });

    test('a blank tag is reported and the sheet shows an error', () async {
      ios.tag = FakeType2Tag();
      final n = create();
      await n.start();
      await until(() => n.isReaderConnected);
      await n.scan();
      ios.holdTag();

      await until(() => seen<TagRemoved>());
      expect(seen<TagUnreadable>(), isTrue);
      expect(ios.lastEndError, isNotNull);
    });

    test('the user cancelling is not an error, and another scan works',
        () async {
      final n = create();
      await n.start();
      await until(() => n.isReaderConnected);

      await n.scan();
      ios.userCancels();
      await flushEvents();
      expect(seen<NfcFailure>(), isFalse);
      expect(seen<TagRead>(), isFalse);

      expect(await n.scan(), isTrue);
      expect(ios.begun, 2);
    });
  });

  group('writing', () {
    test('write opens the sheet by itself, writes, verifies and closes',
        () async {
      ios.tag = FakeType2Tag();
      final n = create();
      await n.start();
      await until(() => n.isReaderConnected);

      final pending = n.write({'ind': '2', 'sub': '1'}, modelId: 'industry');
      await until(() => ios.sheetOpen);
      expect(ios.lastBeginMessage, 'Hold your iPhone near the tag to write.');

      ios.holdTag();
      final result = await pending;

      expect(result.ok, isTrue, reason: result.error);
      expect(
        const NdefJsonCodec().decode(ios.tag!.userData).fields,
        {'m': 'industry', 'ind': '2', 'sub': '1'},
      );
      expect(ios.sheetOpen, isFalse);
      await until(() => seen<TagWritten>());
    });

    test('a write that finds no tag in time fails and closes the sheet',
        () async {
      final n = create(writeTimeout: const Duration(milliseconds: 60));
      await n.start();
      await until(() => n.isReaderConnected);

      final result = await n.write({'a': '1'});
      expect(result.ok, isFalse);
      expect(result.error, contains('in time'));
      expect(ios.lastEndError, isNotNull);
      expect(seen<TagWritten>(), isFalse);
    });

    test('cancelling the sheet during a write gives a clear failure', () async {
      final n = create();
      await n.start();
      await until(() => n.isReaderConnected);

      final pending = n.write({'a': '1'});
      await until(() => ios.sheetOpen);
      ios.userCancels();

      final result = await pending;
      expect(result.ok, isFalse);
      expect(result.error, contains('cancelled'));
    });

    test('data that does not fit is refused and nothing is written', () async {
      ios.tag = FakeType2Tag();
      final n = create();
      await n.start();
      await until(() => n.isReaderConnected);

      final pending = n.write({'text': 'a' * 200});
      await until(() => ios.sheetOpen);
      ios.holdTag();

      final result = await pending;
      expect(result.ok, isFalse);
      expect(ios.tag!.writeCount, 0);
    });

    test('a second write while one is waiting is refused', () async {
      final n = create();
      await n.start();
      await until(() => n.isReaderConnected);

      final first = n.write({'a': '1'});
      await until(() => ios.sheetOpen);
      final second = await n.write({'b': '2'});
      expect(second.ok, isFalse);
      expect(second.error, contains('already'));

      ios.userCancels();
      await first;
    });
  });

  group('never breaking the app', () {
    test('a device that cannot read NFC: no throw, reported, scan is false',
        () async {
      ios.available = false;
      final n = create();

      expect(await n.isAvailable(), isFalse);
      await n.start(); // must not throw
      await until(() => n.probeStatus == ProbeStatus.unsupported);

      expect(n.isReaderConnected, isFalse);
      expect(await n.scan(), isFalse);

      final report = await n.diagnose();
      expect(report.healthy, isFalse);
      expect(report.notes.join(' '), contains('iPhone 7'));

      final result = await n.write({'a': '1'});
      expect(result.ok, isFalse);
    });

    test('an external reader makes no sense on iOS and is reported', () async {
      final n = create(source: NfcSource.external);
      expect(await n.isAvailable(), isFalse);
      await n.start();
      final report = await n.diagnose();
      expect(report.notes.join(' '), contains('not supported on iOS'));
    });

    test('an entitlement problem shows up in diagnostics', () async {
      final n = create();
      await n.start();
      await until(() => n.isReaderConnected);
      await n.scan();
      ios._ctrl
          .add(const IosSessionEnded(error: 'Missing required entitlement'));
      await flushEvents();

      final report = await n.diagnose();
      expect(report.notes.join(' '), contains('entitlement'));
    });
  });
}

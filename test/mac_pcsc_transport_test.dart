import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:universal_nfc/universal_nfc.dart';

void main() {
  group('reader list', () {
    test('splits the NUL separated list PC/SC returns', () {
      final bytes = [...'ACS ACR1552 Reader'.codeUnits, 0, ...'Other Reader'.codeUnits, 0, 0];
      expect(
        MacPcscTransport.parseReaderList(bytes),
        ['ACS ACR1552 Reader', 'Other Reader'],
      );
    });

    test('an empty list and stray NULs give nothing', () {
      expect(MacPcscTransport.parseReaderList(const []), isEmpty);
      expect(MacPcscTransport.parseReaderList(const [0, 0, 0]), isEmpty);
    });

    test('names with non-ASCII characters survive', () {
      final bytes = [...'Leser \u00e4'.runes.expand((r) => r < 128 ? [r] : [0xC3, 0xA4]), 0, 0];
      expect(MacPcscTransport.parseReaderList(bytes).single, 'Leser \u00e4');
    });
  });

  group('tag state bits', () {
    test('present, powered, negotiable and specific mean a tag is there', () {
      expect(MacPcscTransport.statePresent(0x04), isTrue);
      expect(MacPcscTransport.statePresent(0x04 | 0x10), isTrue);
      expect(MacPcscTransport.statePresent(0x04 | 0x10 | 0x20 | 0x40), isTrue);
    });

    test('absent or unknown mean no tag', () {
      expect(MacPcscTransport.statePresent(0x02), isFalse);
      expect(MacPcscTransport.statePresent(0x01), isFalse);
      expect(MacPcscTransport.statePresent(0), isFalse);
    });
  });

  test('off macOS every call answers "nothing" and never throws', () async {
    final t = MacPcscTransport();
    expect(await t.isSupported(), isFalse);
    expect(await t.listReaders(), isEmpty);
    expect(await t.open('x'), isFalse);
    expect(await t.slotStatus(), isNull);
    expect(await t.powerOn(), isNull);
    expect(await t.transmit([0xFF, 0xCA, 0, 0, 0]), isNull);
    await t.powerOff();
    await t.close();
  }, skip: Platform.isMacOS ? 'only meaningful where PC/SC is missing' : false);

  test('a wrong library path also fails soft', () async {
    final t = MacPcscTransport(libraryPath: '/no/such/library');
    expect(await t.isSupported(), isFalse);
    expect(await t.listReaders(), isEmpty);
  });
}

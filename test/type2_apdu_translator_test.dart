import 'package:flutter_test/flutter_test.dart';
import 'package:universal_nfc/testing.dart';
import 'package:universal_nfc/universal_nfc.dart';

/// A "phone NFC chip" in front of a fake tag: raw Type 2 commands in, answers out.
Type2ApduTranslator chipFor(FakeType2Tag tag) => Type2ApduTranslator(
      readUid: () async => tag.removed ? null : tag.uid,
      transceive: tag.transceiveRaw,
    );

ApduTagIo ioFor(FakeType2Tag tag) => ApduTagIo(
      transmit: chipFor(tag).transmit,
      profile: ReaderProfile.generic,
      codec: const NdefJsonCodec(),
    );

List<int> programmed(NfcData data) => [
      0x01,
      0x03,
      0xA0,
      0x0C,
      0x34,
      ...Type2Layout.wrapTlv(const NdefJsonCodec().encode(data)),
    ];

void main() {
  group('translating pseudo-APDUs', () {
    test('UID', () async {
      final r = await chipFor(FakeType2Tag())
          .transmit([0xFF, 0xCA, 0x00, 0x00, 0x00]);
      expect(r, [0x04, 0xA1, 0xB2, 0xC3, 0xD4, 0xE5, 0x80, 0x90, 0x00]);
    });

    test('read: 16 bytes plus success status', () async {
      final tag = FakeType2Tag(initialUserData: [1, 2, 3, 4, 5, 6, 7, 8]);
      final r = await chipFor(tag).transmit([0xFF, 0xB0, 0x00, 0x04, 0x10]);
      expect(r!.length, 18);
      expect(r.sublist(0, 8), [1, 2, 3, 4, 5, 6, 7, 8]);
      expect(r.sublist(16), [0x90, 0x00]);
    });

    test('read: a shorter length is honoured', () async {
      final r = await chipFor(FakeType2Tag())
          .transmit([0xFF, 0xB0, 0x00, 0x04, 0x04]);
      expect(r!.length, 6);
    });

    test('read past the end of the tag is a failure status, not a crash',
        () async {
      final r = await chipFor(FakeType2Tag())
          .transmit([0xFF, 0xB0, 0x00, 0xF0, 0x10]);
      expect(r, [0x63, 0x00]);
    });

    test('write one page', () async {
      final tag = FakeType2Tag();
      final r = await chipFor(tag)
          .transmit([0xFF, 0xD6, 0x00, 0x04, 0x04, 9, 8, 7, 6]);
      expect(r, [0x90, 0x00]);
      expect(tag.userData.sublist(0, 4), [9, 8, 7, 6]);
    });

    test('write that is not exactly one page is refused', () async {
      final tag = FakeType2Tag();
      final r = await chipFor(tag)
          .transmit([0xFF, 0xD6, 0x00, 0x04, 0x10, ...List.filled(16, 1)]);
      expect(r, [0x63, 0x00]);
      expect(tag.writeCount, 0);
    });

    test('a tag taken away gives no answer', () async {
      final tag = FakeType2Tag()..removed = true;
      expect(
          await chipFor(tag).transmit([0xFF, 0xB0, 0x00, 0x04, 0x10]), isNull);
      expect(
          await chipFor(tag).transmit([0xFF, 0xCA, 0x00, 0x00, 0x00]), isNull);
    });

    test('unknown commands are answered with "not supported"', () async {
      expect(await chipFor(FakeType2Tag()).transmit([0xFF, 0x99, 0, 0, 0]),
          [0x6A, 0x81]);
      expect(
          await chipFor(FakeType2Tag()).transmit([0x00, 0xA4]), [0x6A, 0x81]);
    });
  });

  group('the shared read/write code on top of the built-in NFC chip', () {
    test('reads a tag programmed by a phone', () async {
      final tag =
          FakeType2Tag(initialUserData: programmed({'ind': '2', 'sub': '1'}));
      final out = await ioFor(tag).readTag();
      expect(out.fields, {'ind': '2', 'sub': '1'});
      expect(out.uid, '04A1B2C3D4E580');
    });

    test('writes and reads back, keeping the Lock Control TLV', () async {
      final tag = FakeType2Tag(initialUserData: programmed({'old': '1'}));
      final data = <String, Object?>{
        'ind': '2',
        'pass': {
          'zone': 'A',
          'days': [1, 2, 3]
        },
      };
      final io = ioFor(tag);

      final result = await io.write(data);
      expect(result.ok, isTrue, reason: result.error);
      expect(tag.userData.sublist(0, 5), [0x01, 0x03, 0xA0, 0x0C, 0x34]);
      expect((await io.readTag()).fields, data);
    });

    test('refuses data that does not fit and writes nothing', () async {
      final tag = FakeType2Tag();
      final result = await ioFor(tag).write({'text': 'a' * 200});
      expect(result.ok, isFalse);
      expect(tag.writeCount, 0);
    });

    test('a locked tag gives a failure', () async {
      final result =
          await ioFor(FakeType2Tag(lockedPages: true)).write({'a': '1'});
      expect(result.ok, isFalse);
    });
  });
}

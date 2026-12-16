import 'package:flutter_test/flutter_test.dart';
import 'package:universal_nfc/testing.dart';
import 'package:universal_nfc/universal_nfc.dart';

const codec = NdefJsonCodec();

ApduTagIo ioFor(FakeType2Tag tag) => ApduTagIo(
      transmit: tag.transmit,
      profile: ReaderProfile.generic,
      codec: codec,
    );

/// What a tag programmed by a phone looks like: Lock Control TLV + NDEF TLV.
List<int> programmed(NfcData data) => [
      0x01,
      0x03,
      0xA0,
      0x0C,
      0x34,
      ...Type2Layout.wrapTlv(codec.encode(data)),
    ];

void main() {
  group('reading', () {
    test('reads data, UID and raw bytes', () async {
      final tag =
          FakeType2Tag(initialUserData: programmed({'ind': '2', 'sub': '1'}));
      final out = await ioFor(tag).readTag();

      expect(out.ok, isTrue);
      expect(out.fields, {'ind': '2', 'sub': '1'});
      expect(out.uid, '04A1B2C3D4E580');
      expect(out.rawBytes, isNotEmpty);
    });

    test('a blank tag is unreadable with an error, not an exception', () async {
      final out = await ioFor(FakeType2Tag()).readTag();
      expect(out.ok, isFalse);
      expect(out.error, isNotEmpty);
      expect(out.uid, '04A1B2C3D4E580');
    });

    test('a tag that disappears gives an error', () async {
      final tag = FakeType2Tag()..removed = true;
      final out = await ioFor(tag).readTag();
      expect(out.ok, isFalse);
    });

    test('uid can be switched off in the profile', () async {
      final io = ApduTagIo(
        transmit: FakeType2Tag().transmit,
        profile: const ReaderProfile(id: 'no-uid', uidApdu: null),
        codec: codec,
      );
      expect(await io.readUid(), isNull);
    });
  });

  group('writing', () {
    test('write then read gives the same data (nested, unicode)', () async {
      final tag = FakeType2Tag();
      final data = <String, Object?>{
        'ind': '2',
        'name': 'आशा',
        'pass': {
          'zone': 'A',
          'days': [1, 2, 3]
        },
      };
      final io = ioFor(tag);

      final result = await io.write(data);
      expect(result.ok, isTrue, reason: result.error);
      expect(result.capacity, 144);
      expect(result.bytesFree, greaterThan(0));

      expect((await io.readTag()).fields, data);
    });

    test('keeps the Lock Control TLV in front of the message', () async {
      final tag = FakeType2Tag(initialUserData: programmed({'old': '1'}));
      final result = await ioFor(tag).write({'new': '2'});

      expect(result.ok, isTrue, reason: result.error);
      expect(tag.userData.sublist(0, 5), [0x01, 0x03, 0xA0, 0x0C, 0x34]);
      expect((await ioFor(tag).readTag()).fields, {'new': '2'});
    });

    test('data that does not fit is refused and nothing is written', () async {
      final tag = FakeType2Tag();
      final before = tag.memory;

      final result = await ioFor(tag).write({'text': 'a' * 200});

      expect(result.ok, isFalse);
      expect(result.error, contains('Use less data'));
      expect(result.error, contains('Nothing was written'));
      expect(tag.writeCount, 0);
      expect(tag.memory, before);
    });

    test('the same data fits a bigger tag', () async {
      final tag = FakeType2Tag(dataAreaBytes: 496);
      final result = await ioFor(tag).write({'text': 'a' * 300});
      expect(result.ok, isTrue, reason: result.error);
      expect(result.capacity, 496);
    });

    test('a read-only tag is refused', () async {
      final tag = FakeType2Tag(writable: false);
      final result = await ioFor(tag).write({'a': '1'});
      expect(result.ok, isFalse);
      expect(result.error, contains('read-only'));
      expect(tag.writeCount, 0);
    });

    test('an unformatted tag is refused', () async {
      final tag = FakeType2Tag(formatted: false);
      final result = await ioFor(tag).write({'a': '1'});
      expect(result.ok, isFalse);
      expect(result.error, contains('not NDEF formatted'));
      expect(tag.writeCount, 0);
    });

    test('a tag that refuses writes gives a clear failure', () async {
      final tag = FakeType2Tag(lockedPages: true);
      final result = await ioFor(tag).write({'a': '1'});
      expect(result.ok, isFalse);
      expect(result.error, contains('refused'));
    });

    test('a lost tag gives a failure, not an exception', () async {
      final tag = FakeType2Tag()..removed = true;
      final result = await ioFor(tag).write({'a': '1'});
      expect(result.ok, isFalse);
    });

    test('empty data is refused before touching the tag', () async {
      final tag = FakeType2Tag();
      final result = await ioFor(tag).write({});
      expect(result.ok, isFalse);
      expect(tag.writeCount, 0);
    });
  });
}

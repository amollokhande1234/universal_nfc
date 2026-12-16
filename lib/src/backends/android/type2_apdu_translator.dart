/// A phone's built-in NFC chip does not speak the PC/SC "pseudo-APDUs" the rest
/// of the package uses (`FF B0` read, `FF D6` write, `FF CA` UID). It sends raw
/// NFC Forum Type 2 commands instead (`30` read, `A2` write).
///
/// This class translates one into the other, so the same, tested read and write
/// code (`ApduTagIo`) works with the built-in chip.
class Type2ApduTranslator {
  Type2ApduTranslator({required this.readUid, required this.transceive});

  /// The tag's UID, or null.
  final Future<List<int>?> Function() readUid;

  /// Sends a raw Type 2 command and returns the tag's answer, or null.
  final Future<List<int>?> Function(List<int> command) transceive;

  static const _ok = [0x90, 0x00];
  static const _failed = [0x63, 0x00];
  static const _unsupported = [0x6A, 0x81];

  /// Same shape as `ApduTransmit`: pseudo-APDU in, answer + status bytes out.
  Future<List<int>?> transmit(List<int> apdu) async {
    if (apdu.length < 5 || apdu[0] != 0xFF) {
      return _unsupported;
    }

    switch (apdu[1]) {
      case 0xCA: // get UID
        {
          final uid = await readUid();
          return uid == null ? null : [...uid, ..._ok];
        }

      case 0xB0: // read binary: FF B0 00 <page> <len>
        {
          final answer = await transceive([0x30, apdu[3]]);
          if (answer == null) {
            return null; // the tag is gone
          }
          if (answer.length < 16) {
            return _failed; // NAK: past the end of the tag
          }
          final len = apdu[4] == 0 ? 16 : apdu[4];
          return [...answer.take(len), ..._ok];
        }

      case 0xD6: // update binary: FF D6 00 <page> <len> <data>
        {
          final len = apdu[4];
          if (len != 4 || apdu.length < 9) {
            return _failed; // Type 2 writes one page
          }
          final answer =
              await transceive([0xA2, apdu[3], ...apdu.sublist(5, 9)]);
          return answer == null ? _failed : _ok;
        }

      default:
        return _unsupported;
    }
  }
}

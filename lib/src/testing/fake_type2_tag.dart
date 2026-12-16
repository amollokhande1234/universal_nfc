/// An in-memory NFC Forum Type 2 tag (NTAG21x style) that answers the standard
/// PC/SC pseudo-APDUs, so reading and writing can be tested without hardware.
///
/// ```dart
/// final tag = FakeType2Tag(dataAreaBytes: 144);
/// final io = ApduTagIo(
///   transmit: tag.transmit,
///   profile: ReaderProfile.generic,
///   codec: const NdefJsonCodec(),
/// );
/// await io.write({'ind': '2'});
/// ```
class FakeType2Tag {
  FakeType2Tag({
    this.dataAreaBytes = 144,
    List<int>? uid,
    this.writable = true,
    this.formatted = true,
    this.lockedPages = false,
    List<int>? initialUserData,
  })  : uid = uid ?? const [0x04, 0xA1, 0xB2, 0xC3, 0xD4, 0xE5, 0x80],
        _memory = List<int>.filled(16 + dataAreaBytes + 16, 0) {
    if (formatted) {
      _memory[12] = 0xE1;
      _memory[13] = 0x10;
      _memory[14] = dataAreaBytes ~/ 8;
      _memory[15] = writable ? 0x00 : 0x0F;
    }
    if (initialUserData != null) {
      for (var i = 0; i < initialUserData.length && i < dataAreaBytes; i++) {
        _memory[16 + i] = initialUserData[i];
      }
    }
  }

  /// Data area size: NTAG213 = 144, NTAG215 = 496, NTAG216 = 872.
  final int dataAreaBytes;
  final List<int> uid;

  /// Capability container says write access is open.
  final bool writable;

  /// Has a capability container (is NDEF formatted).
  final bool formatted;

  /// The capability container allows writing, but every write command fails
  /// (simulates a locked tag).
  final bool lockedPages;

  /// When true the tag is "gone": every command gets no answer.
  bool removed = false;

  /// Number of successful page writes so far.
  int writeCount = 0;

  final List<int> _memory;

  /// The user data area (page 4 onward).
  List<int> get userData => _memory.sublist(16, 16 + dataAreaBytes);

  /// The whole memory image.
  List<int> get memory => List.unmodifiable(_memory);

  bool _write(int page, List<int> data) {
    final start = page * 4;
    if (lockedPages || !writable) return false;
    if (start < 16 || start + data.length > _memory.length) return false;
    for (var i = 0; i < data.length; i++) {
      _memory[start + i] = data[i];
    }
    writeCount++;
    return true;
  }

  /// Raw NFC-A Type 2 commands, as a phone's built-in NFC chip sends them:
  /// `30 <page>` reads 16 bytes, `A2 <page> <4 bytes>` writes one page.
  /// Returns null when the tag does not answer (like a NAK or a lost tag).
  Future<List<int>?> transceiveRaw(List<int> command) async {
    if (removed || command.isEmpty) return null;
    if (command[0] == 0x30 && command.length >= 2) {
      final start = command[1] * 4;
      // Past the end the tag answers with a 4-bit NAK; many phones report it as
      // a one-byte answer (others throw, which looks like null).
      if (start >= _memory.length) return const [0x00];
      return [
        for (var i = 0; i < 16; i++) _memory[(start + i) % _memory.length]
      ];
    }
    if (command[0] == 0xA2 && command.length == 6) {
      return _write(command[1], command.sublist(2)) ? const [0x0A] : null;
    }
    return null;
  }

  /// Plug this into `ApduTagIo(transmit: tag.transmit, ...)`.
  Future<List<int>?> transmit(List<int> apdu) async {
    if (removed || apdu.length < 5 || apdu[0] != 0xFF) return null;
    const ok = [0x90, 0x00];
    const failed = [0x63, 0x00];

    switch (apdu[1]) {
      case 0xCA: // get UID
        return [...uid, ...ok];

      case 0xB0: // read binary: FF B0 00 <page> <len>
        {
          final start = apdu[3] * 4;
          if (start >= _memory.length) return failed;
          return [
            for (var i = 0; i < apdu[4]; i++)
              _memory[(start + i) % _memory.length],
            ...ok,
          ];
        }

      case 0xD6: // update binary: FF D6 00 <page> <len> <data>
        {
          final len = apdu[4];
          if (apdu.length < 5 + len) return failed;
          return _write(apdu[3], apdu.sublist(5, 5 + len)) ? ok : failed;
        }

      default:
        return const [0x6A, 0x81];
    }
  }
}

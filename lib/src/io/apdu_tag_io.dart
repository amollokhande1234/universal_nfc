import 'dart:math' as math;

import '../backends/pcsc/reader_profile.dart';
import '../codec/hex.dart';
import '../codec/nfc_tag_codec.dart';
import '../codec/type2_tag.dart';
import '../models/nfc_data.dart';
import '../models/nfc_write_result.dart';
import '../nfc_logger.dart';

/// Sends one APDU to the tag and returns the answer including the two status
/// bytes (SW1 SW2), or null when the tag/reader did not answer.
///
/// This is the only thing a backend has to provide to read and write tags:
/// PC/SC on Windows, a USB (CCID) transport on Android, and so on.
typedef ApduTransmit = Future<List<int>?> Function(List<int> apdu);

/// What [ApduTagIo.readTag] found.
class TagReadOutcome {
  const TagReadOutcome({
    this.fields,
    this.rawText,
    this.error,
    this.uid,
    this.rawBytes = const [],
  });

  /// Decoded data, or null when the tag could not be decoded.
  final NfcData? fields;
  final String? rawText;

  /// Why it could not be decoded (null on success).
  final String? error;

  /// The card UID as hex (e.g. "04A1B2C3D4E580"), when the reader gave it.
  final String? uid;

  /// Raw tag memory that was read.
  final List<int> rawBytes;

  bool get ok => fields != null;
}

/// Reading and (safe) writing of NFC Forum Type 2 tags (NTAG21x, Ultralight)
/// through any [ApduTransmit]. No hardware code: it only builds commands from
/// a [ReaderProfile] and interprets the answers, so it is fully testable with
/// a fake tag (see `package:universal_nfc/testing.dart`).
///
/// Safety rules when writing: only NDEF-formatted tags; checks the data fits
/// before writing anything; keeps control TLVs (e.g. Lock Control); never
/// writes outside the data area; writes the page holding the message header
/// last; reads everything back and compares; never sets a lock bit.
class ApduTagIo {
  ApduTagIo({
    required this.transmit,
    required this.profile,
    required this.codec,
    this.logger,
  });

  final ApduTransmit transmit;
  final ReaderProfile profile;
  final NfcTagCodec codec;
  final NfcLogger? logger;

  void _log(String m) => logger?.call('[NFC] $m');

  static bool _isOk(List<int>? resp) =>
      resp != null &&
      resp.length >= 2 &&
      resp[resp.length - 2] == 0x90 &&
      resp[resp.length - 1] == 0x00;

  /// One read command; returns the data without the status bytes, or null.
  Future<List<int>?> _readChunk(int page) async {
    final resp = await transmit(profile.readApdu(page));
    if (!_isOk(resp)) return null;
    return resp!.sublist(0, resp.length - 2);
  }

  /// The card UID as upper-case hex, or null if the reader has no such command.
  Future<String?> readUid() async {
    final apdu = profile.uidApdu;
    if (apdu == null) return null;
    final resp = await transmit(apdu);
    if (!_isOk(resp) || resp!.length <= 2) return null;
    return NfcHex.encode(resp.sublist(0, resp.length - 2), separator: '')
        .toUpperCase();
  }

  /// Reads the tag and decodes it with the codec.
  Future<TagReadOutcome> readTag() async {
    final bytes = <int>[];
    final uid = await readUid();

    // The tag describes its own size in page 3; use it to bound the read.
    final cc = await _readChunk(3);
    final cap = cc == null ? null : Type2Capability.parse(cc);
    final lastPage = cap == null
        ? profile.maxPage
        : math.min(
            profile.maxPage,
            profile.firstPage + cap.dataAreaBytes ~/ 4 - 1,
          );

    for (var page = profile.firstPage;
        page <= lastPage;
        page += profile.pagesPerRead) {
      final chunk = await _readChunk(page);
      if (chunk == null) {
        _log('Failed to read page $page');
        break; // end of tag memory, read error, or the tag was taken away
      }
      bytes.addAll(chunk);

      final need = codec.requiredLength(bytes);
      if (need != null && bytes.length >= need) break; // got everything
    }

    _log(
        'UID ${uid ?? '-'}; read ${bytes.length} bytes: ${NfcHex.encode(bytes)}');

    final raw = List<int>.unmodifiable(bytes);
    final result = codec.decode(bytes);
    if (result.fields != null) {
      return TagReadOutcome(
        fields: result.fields,
        rawText: result.rawText,
        uid: uid,
        rawBytes: raw,
      );
    }
    return TagReadOutcome(
      error: result.error ?? 'Unreadable tag.',
      rawText: result.rawText,
      uid: uid,
      rawBytes: raw,
    );
  }

  /// Writes [data] to the tag. Never throws for expected problems; check
  /// [NfcWriteResult.ok].
  Future<NfcWriteResult> write(NfcData data) async {
    final List<int> message;
    try {
      message = codec.encode(data);
    } catch (e) {
      return NfcWriteResult.failure('Could not encode the data: $e');
    }

    final cc = await _readChunk(3);
    final cap = cc == null ? null : Type2Capability.parse(cc);
    if (cap == null) {
      return const NfcWriteResult.failure(
        'This tag is not NDEF formatted (no capability container). '
        'Nothing was written.',
      );
    }
    if (!cap.writable) {
      return NfcWriteResult.failure(
        'This tag is marked read-only. Nothing was written.',
        capacity: cap.dataAreaBytes,
      );
    }

    final endPage = profile.firstPage + cap.dataAreaBytes ~/ 4; // exclusive

    // Read just far enough to find where the NDEF message starts.
    final memory = <int>[];
    for (var page = profile.firstPage;
        page < endPage;
        page += profile.pagesPerRead) {
      final chunk = await _readChunk(page);
      if (chunk == null) {
        return NfcWriteResult.failure(
          'Could not read the tag memory. Nothing was written.',
          capacity: cap.dataAreaBytes,
        );
      }
      memory.addAll(chunk);
      if (Type2Layout.findNdefStart(memory) != null) break;
    }
    if (memory.length > cap.dataAreaBytes) {
      memory.removeRange(cap.dataAreaBytes, memory.length);
    }

    final Type2WritePlan plan;
    try {
      plan = Type2Layout.plan(
        memory: memory,
        message: message,
        dataAreaBytes: cap.dataAreaBytes,
      );
    } on Type2WriteException catch (e) {
      return NfcWriteResult.failure(
        '${e.message} Nothing was written.',
        capacity: cap.dataAreaBytes,
      );
    }

    final pages = plan.pages;
    final order = [for (var i = 1; i < pages.length; i++) i, 0];
    for (final i in order) {
      final page = profile.firstPage + plan.startPage + i;
      if (page < profile.firstPage || page >= endPage) {
        return NfcWriteResult.failure(
          'Refusing to write outside the tag data area.',
          capacity: cap.dataAreaBytes,
        );
      }
      final resp = await transmit(profile.writeApdu(page, pages[i]));
      if (!_isOk(resp)) {
        return NfcWriteResult.failure(
          'The tag refused the write at page $page (locked or protected?). '
          'The tag may now hold incomplete data; write it again.',
          capacity: cap.dataAreaBytes,
        );
      }
    }

    // Read back and compare.
    final got = <int>[];
    var page = profile.firstPage + plan.startPage;
    while (got.length < plan.bytes.length) {
      final chunk = await _readChunk(page);
      if (chunk == null) {
        return NfcWriteResult.failure(
          'Written, but the read-back check could not read the tag.',
          capacity: cap.dataAreaBytes,
        );
      }
      got.addAll(chunk);
      page += profile.pagesPerRead;
    }
    for (var i = 0; i < plan.bytes.length; i++) {
      if (got[i] != plan.bytes[i]) {
        return NfcWriteResult.failure(
          'Read-back check failed: the tag does not hold what was written.',
          capacity: cap.dataAreaBytes,
        );
      }
    }

    return NfcWriteResult.success(
      bytesUsed: plan.usedBytes,
      capacity: cap.dataAreaBytes,
    );
  }
}

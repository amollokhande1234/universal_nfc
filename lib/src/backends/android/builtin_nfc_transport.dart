import 'package:flutter/services.dart';

import 'android_reader_transport.dart';
import 'channel_calls.dart';
import 'type2_apdu_translator.dart';

/// The phone's built-in NFC chip (Android reader mode).
///
/// The chip speaks raw Type 2 commands, so [Type2ApduTranslator] converts the
/// package's standard PC/SC-style commands into them. That way reading and
/// writing use exactly the same, tested code as the USB reader.
class MethodChannelBuiltInNfcTransport implements BuiltInNfcTransport {
  MethodChannelBuiltInNfcTransport({MethodChannel? channel})
      : _c = channel ?? const MethodChannel(kAndroidChannel);

  final MethodChannel _c;

  late final Type2ApduTranslator _translator = Type2ApduTranslator(
    readUid: () async => (await safeInvoke<Uint8List>(_c, 'nfcUid'))?.toList(),
    transceive: (command) async => (await safeInvoke<Uint8List>(
      _c,
      'nfcTransceive',
      {'data': Uint8List.fromList(command)},
    ))
        ?.toList(),
  );

  @override
  String get kind => 'builtin';

  @override
  Future<BuiltInNfcStatus> status() async {
    final m = await safeInvokeMap<String, Object?>(_c, 'nfcStatus');
    return BuiltInNfcStatus(
      present: m?['present'] == true,
      enabled: m?['enabled'] == true,
    );
  }

  @override
  Future<bool> isSupported() async => (await status()).present;

  @override
  Future<List<AndroidReaderInfo>> listReaders() async {
    final s = await status();
    if (!s.present || !s.enabled) {
      return const [];
    }
    return const [
      AndroidReaderInfo(
        id: 'builtin',
        name: 'Built-in NFC',
        hasPermission: true,
        isBuiltIn: true,
      ),
    ];
  }

  @override
  Future<bool> requestPermission(String id) async => true; // nothing to ask

  @override
  Future<bool> open(String id) async =>
      await safeInvoke<bool>(_c, 'nfcOpen') ?? false;

  @override
  Future<void> close() async {
    await safeInvoke<bool>(_c, 'nfcClose');
  }

  @override
  Future<int?> slotStatus() => safeInvoke<int>(_c, 'nfcSlotStatus');

  @override
  Future<List<int>?> powerOn() async =>
      (await safeInvoke<Uint8List>(_c, 'nfcPowerOn'))?.toList();

  @override
  Future<void>
      powerOff() async {} // the connection stays open to notice removal

  @override
  Future<List<int>?> transmit(List<int> apdu) => _translator.transmit(apdu);

  @override
  Future<void> openSettings() async {
    await safeInvoke<bool>(_c, 'nfcOpenSettings');
  }
}

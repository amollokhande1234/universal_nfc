import 'package:flutter/services.dart';

import 'android_reader_transport.dart';
import 'channel_calls.dart';

/// External USB reader (USB-C / OTG) over the USB smart card (CCID) protocol.
class MethodChannelUsbTransport implements AndroidReaderTransport {
  MethodChannelUsbTransport({MethodChannel? channel})
      : _c = channel ?? const MethodChannel(kAndroidChannel);

  final MethodChannel _c;

  @override
  String get kind => 'usb';

  @override
  Future<bool> isSupported() async =>
      await safeInvoke<bool>(_c, 'usbHost') ?? false;

  @override
  Future<List<AndroidReaderInfo>> listReaders() async {
    final raw = await safeInvokeList<Map<Object?, Object?>>(_c, 'usbList');
    if (raw == null) {
      return const [];
    }
    try {
      return [
        for (final m in raw)
          AndroidReaderInfo(
            id: m['deviceName'] as String,
            name: m['productName'] as String,
            hasPermission: m['hasPermission'] as bool,
            vendorId: m['vendorId'] as int,
            productId: m['productId'] as int,
          ),
      ];
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<bool> requestPermission(String id) async =>
      await safeInvoke<bool>(_c, 'usbRequestPermission', {'deviceName': id}) ??
      false;

  @override
  Future<bool> open(String id) async =>
      await safeInvoke<bool>(_c, 'usbOpen', {'deviceName': id}) ?? false;

  @override
  Future<void> close() async {
    await safeInvoke<bool>(_c, 'usbClose');
  }

  @override
  Future<int?> slotStatus() => safeInvoke<int>(_c, 'usbSlotStatus');

  @override
  Future<List<int>?> powerOn() async =>
      (await safeInvoke<Uint8List>(_c, 'usbPowerOn'))?.toList();

  @override
  Future<void> powerOff() async {
    await safeInvoke<bool>(_c, 'usbPowerOff');
  }

  @override
  Future<List<int>?> transmit(List<int> apdu) async =>
      (await safeInvoke<Uint8List>(
        _c,
        'usbTransmit',
        {'apdu': Uint8List.fromList(apdu)},
      ))
          ?.toList();
}

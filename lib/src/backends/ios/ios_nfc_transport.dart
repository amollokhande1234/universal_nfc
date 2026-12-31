import 'dart:async';

import 'package:flutter/services.dart';

/// Something that happened in the iOS NFC scan sheet.
sealed class IosSessionEvent {
  const IosSessionEvent();
}

/// A tag was found and connected; it can now be read or written.
final class IosTagConnected extends IosSessionEvent {
  const IosTagConnected(this.uid);
  final List<int>? uid;
}

/// The scan sheet closed: the user cancelled, it timed out (about 60 s), or an
/// error happened.
final class IosSessionEnded extends IosSessionEvent {
  const IosSessionEnded({this.error, this.cancelled = false});
  final String? error;
  final bool cancelled;
}

/// What the iOS backend needs from Core NFC. The real one uses a platform
/// channel; tests use a fake.
abstract class IosNfcTransport {
  /// Does this device support reading NFC tags (iPhone 7 or newer)?
  Future<bool> isReadingAvailable();

  /// Starts listening for events from the native side. Safe to call twice.
  Future<void> attach();

  Future<void> detach();

  /// Events from the scan sheet.
  Stream<IosSessionEvent> get events;

  /// Opens the system scan sheet.
  Future<bool> beginSession(String? message);

  /// Closes the sheet: [error] shows a failure message, [message] a success one.
  Future<void> endSession({String? message, String? error});

  /// Raw MIFARE Ultralight / NTAG command (30 = read, A2 = write); null on failure.
  Future<List<int>?> transceive(List<int> command);

  /// The connected tag's UID.
  Future<List<int>?> uid();
}

/// Core NFC through the `universal_nfc/ios` channel. Never throws for platform problems.
class MethodChannelIosNfcTransport implements IosNfcTransport {
  MethodChannelIosNfcTransport({MethodChannel? channel})
      : _c = channel ?? const MethodChannel('universal_nfc/ios');

  final MethodChannel _c;
  final _events = StreamController<IosSessionEvent>.broadcast();
  bool _attached = false;

  Future<T?> _safe<T>(String method, [Object? args]) async {
    try {
      return await _c.invokeMethod<T>(method, args);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  @override
  Stream<IosSessionEvent> get events => _events.stream;

  @override
  Future<void> attach() async {
    if (_attached) {
      return;
    }
    _attached = true;
    _c.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'tagConnected':
          final args = call.arguments;
          final raw = args is Map ? args['uid'] : null;
          _events.add(IosTagConnected(raw is Uint8List ? raw.toList() : null));
        case 'sessionEnded':
          final args = call.arguments;
          final map = args is Map ? args : const {};
          _events.add(IosSessionEnded(
            error: map['error'] as String?,
            cancelled: map['cancelled'] == true,
          ));
      }
      return null;
    });
  }

  @override
  Future<void> detach() async {
    if (!_attached) {
      return;
    }
    _attached = false;
    _c.setMethodCallHandler(null);
  }

  @override
  Future<bool> isReadingAvailable() async =>
      await _safe<bool>('nfcAvailable') ?? false;

  @override
  Future<bool> beginSession(String? message) async =>
      await _safe<bool>('beginSession', {'message': message}) ?? false;

  @override
  Future<void> endSession({String? message, String? error}) async {
    await _safe<bool>('endSession', {'message': message, 'error': error});
  }

  @override
  Future<List<int>?> transceive(List<int> command) async =>
      (await _safe<Uint8List>(
              'transceive', {'data': Uint8List.fromList(command)}))
          ?.toList();

  @override
  Future<List<int>?> uid() async => (await _safe<Uint8List>('uid'))?.toList();
}

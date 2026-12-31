import 'dart:convert';
import 'dart:ffi';
import 'dart:io' show Platform;

import 'package:ffi/ffi.dart';

import '../transport/reader_transport.dart';

// macOS PC/SC (PCSC.framework). On macOS a DWORD is 32 bits unsigned and a LONG
// (also SCARDCONTEXT and SCARDHANDLE) is 32 bits signed.
typedef _EstablishN = Int32 Function(Uint32, Pointer<Void>, Pointer<Void>, Pointer<Int32>);
typedef _EstablishD = int Function(int, Pointer<Void>, Pointer<Void>, Pointer<Int32>);
typedef _ReleaseN = Int32 Function(Int32);
typedef _ReleaseD = int Function(int);
typedef _ListN = Int32 Function(Int32, Pointer<Void>, Pointer<Uint8>, Pointer<Uint32>);
typedef _ListD = int Function(int, Pointer<Void>, Pointer<Uint8>, Pointer<Uint32>);
typedef _ConnectN = Int32 Function(Int32, Pointer<Utf8>, Uint32, Uint32, Pointer<Int32>, Pointer<Uint32>);
typedef _ConnectD = int Function(int, Pointer<Utf8>, int, int, Pointer<Int32>, Pointer<Uint32>);
typedef _DisconnectN = Int32 Function(Int32, Uint32);
typedef _DisconnectD = int Function(int, int);
typedef _TransmitN = Int32 Function(
  Int32, Pointer<Uint8>, Pointer<Uint8>, Uint32, Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint32>);
typedef _TransmitD = int Function(
  int, Pointer<Uint8>, Pointer<Uint8>, int, Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint32>);
typedef _StatusN = Int32 Function(
  Int32, Pointer<Uint8>, Pointer<Uint32>, Pointer<Uint32>, Pointer<Uint32>, Pointer<Uint8>, Pointer<Uint32>);
typedef _StatusD = int Function(
  int, Pointer<Uint8>, Pointer<Uint32>, Pointer<Uint32>, Pointer<Uint32>, Pointer<Uint8>, Pointer<Uint32>);

class _Api {
  _Api(DynamicLibrary lib)
      : establish = lib.lookupFunction<_EstablishN, _EstablishD>('SCardEstablishContext'),
        release = lib.lookupFunction<_ReleaseN, _ReleaseD>('SCardReleaseContext'),
        list = lib.lookupFunction<_ListN, _ListD>('SCardListReaders'),
        connect = lib.lookupFunction<_ConnectN, _ConnectD>('SCardConnect'),
        disconnect = lib.lookupFunction<_DisconnectN, _DisconnectD>('SCardDisconnect'),
        transmit = lib.lookupFunction<_TransmitN, _TransmitD>('SCardTransmit'),
        status = lib.lookupFunction<_StatusN, _StatusD>('SCardStatus');

  final _EstablishD establish;
  final _ReleaseD release;
  final _ListD list;
  final _ConnectD connect;
  final _DisconnectD disconnect;
  final _TransmitD transmit;
  final _StatusD status;
}

/// PC/SC readers on macOS through Apple's PCSC.framework.
///
/// Tag presence is watched with `SCardStatus` on a "direct" connection to the
/// reader (no tag is powered up while watching, and no struct layout is needed).
/// The tag is only connected when it has to be read or written.
///
/// Every method answers `false`, an empty list or `null` on any problem (not on
/// macOS, library missing, sandbox without the smart card entitlement, reader
/// unplugged), so it can never break the app.
class MacPcscTransport implements ReaderTransport {
  MacPcscTransport({this.libraryPath = '/System/Library/Frameworks/PCSC.framework/PCSC'});

  final String libraryPath;

  static const int _scopeSystem = 2;
  static const int _shareShared = 2;
  static const int _shareDirect = 3;
  static const int _protocolT0T1 = 3; // T0 | T1
  static const int _leaveCard = 0;

  // SCardStatus state bits (PC/SC).
  static const int _present = 0x04;
  static const int _powered = 0x10;
  static const int _negotiable = 0x20;
  static const int _specific = 0x40;

  _Api? _api;
  bool _loadTried = false;
  int _context = 0;
  int _direct = 0;
  int _card = 0;
  int _cardProtocol = 0;

  /// Splits the NUL separated reader list PC/SC returns ("a\0b\0\0") into names.
  /// Public so it can be tested without a Mac.
  static List<String> parseReaderList(List<int> bytes) {
    final names = <String>[];
    var start = 0;
    for (var i = 0; i < bytes.length; i++) {
      if (bytes[i] == 0) {
        if (i > start) {
          names.add(utf8.decode(bytes.sublist(start, i), allowMalformed: true));
        }
        start = i + 1;
      }
    }
    return names;
  }

  /// True when the status bits from SCardStatus mean "a tag is there".
  static bool statePresent(int state) =>
      (state & (_present | _powered | _negotiable | _specific)) != 0;

  _Api? _load() {
    if (_api != null || _loadTried) {
      return _api;
    }
    _loadTried = true;
    if (!Platform.isMacOS) {
      return null;
    }
    try {
      _api = _Api(DynamicLibrary.open(libraryPath));
    } catch (_) {
      _api = null;
    }
    return _api;
  }

  bool _ensureContext(_Api api) {
    if (_context != 0) {
      return true;
    }
    final ptr = calloc<Int32>();
    try {
      final rc = api.establish(_scopeSystem, nullptr, nullptr, ptr);
      if (rc != 0) {
        return false;
      }
      _context = ptr.value;
      return true;
    } finally {
      calloc.free(ptr);
    }
  }

  void _dropContext(_Api api) {
    if (_context != 0) {
      api.release(_context);
      _context = 0;
    }
  }

  @override
  Future<bool> isSupported() async {
    final api = _load();
    if (api == null) {
      return false;
    }
    try {
      return _ensureContext(api);
    } catch (_) {
      return false;
    }
  }

  @override
  Future<List<ReaderEndpoint>> listReaders() async {
    final api = _load();
    if (api == null) {
      return const [];
    }
    final sizePtr = calloc<Uint32>();
    try {
      if (!_ensureContext(api)) {
        return const [];
      }
      var rc = api.list(_context, nullptr, nullptr, sizePtr);
      if (rc != 0 || sizePtr.value == 0) {
        // "No readers" or a stale context: start from scratch next time.
        if (rc != 0) {
          _dropContext(api);
        }
        return const [];
      }
      final buffer = calloc<Uint8>(sizePtr.value);
      try {
        rc = api.list(_context, nullptr, buffer, sizePtr);
        if (rc != 0) {
          return const [];
        }
        final bytes = buffer.asTypedList(sizePtr.value);
        return [
          for (final name in parseReaderList(bytes)) ReaderEndpoint(id: name, name: name),
        ];
      } finally {
        calloc.free(buffer);
      }
    } catch (_) {
      return const [];
    } finally {
      calloc.free(sizePtr);
    }
  }

  @override
  Future<bool> open(String id) async {
    final api = _load();
    if (api == null) {
      return false;
    }
    await close();
    final name = id.toNativeUtf8();
    final handle = calloc<Int32>();
    final protocol = calloc<Uint32>();
    try {
      if (!_ensureContext(api)) {
        return false;
      }
      // Direct mode: a handle to the reader itself, valid with or without a tag.
      final rc = api.connect(_context, name, _shareDirect, 0, handle, protocol);
      if (rc != 0) {
        return false;
      }
      _direct = handle.value;
      _readerName = id;
      return true;
    } catch (_) {
      return false;
    } finally {
      calloc.free(name);
      calloc.free(handle);
      calloc.free(protocol);
    }
  }

  String? _readerName;

  @override
  Future<void> close() async {
    final api = _api;
    if (api == null) {
      return;
    }
    try {
      if (_card != 0) {
        api.disconnect(_card, _leaveCard);
      }
      if (_direct != 0) {
        api.disconnect(_direct, _leaveCard);
      }
    } catch (_) {}
    _card = 0;
    _direct = 0;
    _readerName = null;
  }

  @override
  Future<int?> slotStatus() async {
    final api = _api;
    if (api == null || _direct == 0) {
      return null;
    }
    final nameBuf = calloc<Uint8>(256);
    final nameLen = calloc<Uint32>()..value = 256;
    final state = calloc<Uint32>();
    final protocol = calloc<Uint32>();
    final atr = calloc<Uint8>(33);
    final atrLen = calloc<Uint32>()..value = 33;
    try {
      final rc = api.status(_direct, nameBuf, nameLen, state, protocol, atr, atrLen);
      if (rc != 0) {
        return null; // reader gone or service restarted
      }
      return statePresent(state.value) ? 0 : 2;
    } catch (_) {
      return null;
    } finally {
      calloc.free(nameBuf);
      calloc.free(nameLen);
      calloc.free(state);
      calloc.free(protocol);
      calloc.free(atr);
      calloc.free(atrLen);
    }
  }

  @override
  Future<List<int>?> powerOn() async {
    final api = _api;
    final readerName = _readerName;
    if (api == null || readerName == null || _context == 0) {
      return null;
    }
    if (_card != 0) {
      try {
        api.disconnect(_card, _leaveCard);
      } catch (_) {}
      _card = 0;
    }
    final name = readerName.toNativeUtf8();
    final handle = calloc<Int32>();
    final protocol = calloc<Uint32>();
    try {
      final rc = api.connect(_context, name, _shareShared, _protocolT0T1, handle, protocol);
      if (rc != 0) {
        return null;
      }
      _card = handle.value;
      _cardProtocol = protocol.value;
      return const [0x3B]; // stand-in for the ATR (not used)
    } catch (_) {
      return null;
    } finally {
      calloc.free(name);
      calloc.free(handle);
      calloc.free(protocol);
    }
  }

  @override
  Future<void> powerOff() async {
    final api = _api;
    if (api == null || _card == 0) {
      return;
    }
    try {
      api.disconnect(_card, _leaveCard);
    } catch (_) {}
    _card = 0;
  }

  @override
  Future<List<int>?> transmit(List<int> apdu) async {
    final api = _api;
    if (api == null || _card == 0) {
      return null;
    }
    final send = calloc<Uint8>(apdu.length);
    final recv = calloc<Uint8>(258);
    final recvLen = calloc<Uint32>()..value = 258;
    final pci = calloc<Uint8>(8); // SCARD_IO_REQUEST: dwProtocol, cbPciLength
    try {
      for (var i = 0; i < apdu.length; i++) {
        send[i] = apdu[i];
      }
      final pciWords = pci.cast<Uint32>();
      pciWords[0] = _cardProtocol;
      pciWords[1] = 8;

      final rc = api.transmit(_card, pci, send, apdu.length, nullptr.cast<Uint8>(), recv, recvLen);
      if (rc != 0 || recvLen.value < 2) {
        return null;
      }
      return List<int>.generate(recvLen.value, (i) => recv[i]);
    } catch (_) {
      return null;
    } finally {
      calloc.free(send);
      calloc.free(recv);
      calloc.free(recvLen);
      calloc.free(pci);
    }
  }
}

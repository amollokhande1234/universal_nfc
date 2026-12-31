import 'dart:async';

import '../../codec/ndef_json_codec.dart';
import '../../codec/nfc_tag_codec.dart';
import '../../io/apdu_tag_io.dart';
import '../../models/nfc_data.dart';
import '../../models/nfc_diagnostics.dart';
import '../../models/nfc_probe_status.dart';
import '../../models/nfc_session_backend.dart';
import '../../models/nfc_source.dart';
import '../../models/nfc_write_result.dart';
import '../../nfc_logger.dart';
import '../android/type2_apdu_translator.dart';
import '../nfc_backend.dart';
import '../pcsc/reader_profile.dart';
import 'ios_nfc_transport.dart';

/// iPhone NFC (Core NFC).
///
/// iOS cannot read tags silently in the background: every scan is started by
/// the app (normally from a button), shows the system "Ready to scan" sheet,
/// and ends after one tag. So this backend is **session based**:
///
/// * [start] only checks that the phone can read NFC and reports the reader as
///   connected ("listening"); it does not open the sheet.
/// * `UniversalNfc.scan()` (or [beginSession]) opens the sheet.
/// * When a tag is held to the phone it is read (TagDetected, TagRead ...), the
///   sheet closes, and TagRemoved follows.
/// * `UniversalNfc.write(...)` opens the sheet by itself, writes when a tag
///   arrives, verifies, and closes.
///
/// It never throws because the phone has no NFC, the capability is missing, or
/// the user cancels: those become a probe status and `diagnose()` notes.
class IosBackend implements NfcBackend, NfcSessionBackend {
  IosBackend({
    this.source = NfcSource.auto,
    this.codec = const NdefJsonCodec(),
    this.readMessage = 'Hold your iPhone near the NFC tag.',
    this.writeMessage = 'Hold your iPhone near the tag to write.',
    this.successMessage = 'Done',
    this.writeTimeout = const Duration(seconds: 60),
    IosNfcTransport? transport,
    this.logger,
  }) : _t = transport ?? MethodChannelIosNfcTransport();

  /// iPhones only have the built-in chip; [NfcSource.external] makes NFC unavailable.
  final NfcSource source;
  final NfcTagCodec codec;

  /// Texts shown in the system sheet.
  final String readMessage;
  final String writeMessage;
  final String successMessage;

  /// How long a write waits for a tag before giving up.
  final Duration writeTimeout;

  final NfcLogger? logger;
  final IosNfcTransport _t;

  static const String _readerName = 'iPhone NFC';

  final _controller = StreamController<BackendEvent>.broadcast();
  StreamSubscription<IosSessionEvent>? _sub;
  ProbeStatus? _lastProbe;
  bool _attached = false;
  bool _sessionActive = false;
  bool _wasPresent = false;
  bool _disposed = false;
  String? _lastError;
  _PendingWrite? _pendingWrite;

  @override
  Stream<BackendEvent> get events => _controller.stream;

  void _log(String m) => logger?.call('[NFC] $m');

  void _emit(BackendEvent e) {
    if (!_controller.isClosed) {
      _controller.add(e);
    }
  }

  void _setProbe(ProbeStatus status) {
    if (status == _lastProbe) {
      return;
    }
    _lastProbe = status;
    _emit(ProbeUpdated(status));
  }

  // ---------------------------------------------------------------- NfcBackend

  @override
  Future<bool> isAvailable() async {
    if (source == NfcSource.external) {
      return false;
    }
    try {
      return await _t.isReadingAvailable();
    } catch (_) {
      return false;
    }
  }

  /// Never throws. On a device that cannot read NFC the status becomes
  /// `unsupported` and nothing else happens.
  @override
  Future<void> start() async {
    if (_disposed) {
      throw StateError('IosBackend is disposed.');
    }
    if (_attached) {
      return;
    }
    if (!await isAvailable()) {
      _setProbe(ProbeStatus.unsupported);
      return;
    }
    try {
      await _t.attach();
      _sub = _t.events.listen(_onSessionEvent);
    } catch (e, st) {
      _emit(BackendFailure(e, st));
      _setProbe(ProbeStatus.unsupported);
      return;
    }
    _attached = true;
    _setProbe(ProbeStatus.readerPresent);
    _emit(const ReaderAttached(_readerName, profileId: 'core-nfc', source: NfcSource.builtIn));
  }

  @override
  Future<void> stop() async {
    await _sub?.cancel();
    _sub = null;
    final pending = _pendingWrite;
    _pendingWrite = null;
    pending?.complete(const NfcWriteResult.failure('NFC was stopped.'));
    if (_sessionActive) {
      try {
        await _t.endSession();
      } catch (_) {}
    }
    try {
      await _t.detach();
    } catch (_) {}
    _attached = false;
    _sessionActive = false;
    _wasPresent = false;
    _lastProbe = null;
  }

  @override
  Future<void> dispose() async {
    if (_disposed) {
      return;
    }
    await stop();
    _disposed = true;
    await _controller.close();
  }

  // ---------------------------------------------------------------- scanning

  /// Opens the system scan sheet. Returns false when NFC is not available.
  @override
  Future<bool> beginSession({String? message}) async {
    if (!_attached) {
      return false;
    }
    if (_sessionActive) {
      return true;
    }
    try {
      final ok = await _t.beginSession(message ?? readMessage);
      _sessionActive = ok;
      if (!ok) {
        _log('The scan sheet could not be opened');
      }
      return ok;
    } catch (e, st) {
      _emit(BackendFailure(e, st));
      return false;
    }
  }

  void _onSessionEvent(IosSessionEvent e) {
    switch (e) {
      case IosTagConnected(:final uid):
        unawaited(_onTag(uid));
      case IosSessionEnded(:final error, :final cancelled):
        _onEnded(error, cancelled);
    }
  }

  Future<void> _onTag(List<int>? uid) async {
    _sessionActive = true;
    _wasPresent = true;
    _emit(const TagArrived());

    final io = ApduTagIo(
      transmit: Type2ApduTranslator(readUid: _t.uid, transceive: _t.transceive).transmit,
      profile: ReaderProfile.generic, // Core NFC is driven with the standard commands
      codec: codec,
      logger: logger,
    );

    final pending = _pendingWrite;
    try {
      if (pending != null) {
        _pendingWrite = null;
        final result = await io.write(pending.data);
        pending.complete(result);
        await _finish(message: result.ok ? 'Written' : null, error: result.ok ? null : result.error);
      } else {
        final out = await io.readTag();
        if (out.fields != null) {
          _emit(TagFields(out.fields!, rawText: out.rawText, uid: out.uid, rawBytes: out.rawBytes));
        } else {
          _emit(TagReadFailed(
            out.error ?? 'Unreadable tag.',
            rawText: out.rawText,
            uid: out.uid,
            rawBytes: out.rawBytes,
          ));
        }
        await _finish(message: out.ok ? successMessage : null, error: out.ok ? null : out.error);
      }
    } catch (e, st) {
      _emit(BackendFailure(e, st));
      pending?.complete(NfcWriteResult.failure('Write failed: $e'));
      await _finish(error: 'Something went wrong.');
    }
  }

  /// Closes the sheet and reports the tag as removed (the session ends with it).
  Future<void> _finish({String? message, String? error}) async {
    try {
      await _t.endSession(message: message, error: error);
    } catch (_) {}
    _sessionActive = false;
    if (_wasPresent) {
      _wasPresent = false;
      _emit(const TagLeft());
    }
  }

  void _onEnded(String? error, bool cancelled) {
    final wasActive = _sessionActive || _wasPresent;
    _sessionActive = false;
    if (_wasPresent) {
      _wasPresent = false;
      _emit(const TagLeft());
    }
    final pending = _pendingWrite;
    if (pending != null) {
      _pendingWrite = null;
      pending.complete(NfcWriteResult.failure(
        cancelled ? 'The scan was cancelled.' : (error ?? 'The scan ended before a tag was found.'),
      ));
    }
    if (wasActive && !cancelled && error != null) {
      _lastError = error;
      _emit(BackendFailure(error));
    }
  }

  // ---------------------------------------------------------------- writing

  /// Opens the scan sheet ("hold near the tag to write"), writes when a tag
  /// arrives, verifies, closes. The returned future completes when that is done.
  @override
  Future<NfcWriteResult> write(NfcData data) async {
    if (!_attached) {
      return const NfcWriteResult.failure('NFC is not available on this iPhone.');
    }
    if (_pendingWrite != null) {
      return const NfcWriteResult.failure('A write is already waiting for a tag.');
    }
    final pending = _PendingWrite(data);
    _pendingWrite = pending;

    final started = _sessionActive || await beginSession(message: writeMessage);
    if (!started) {
      _pendingWrite = null;
      return const NfcWriteResult.failure('Could not open the NFC scan.');
    }

    return pending.future.timeout(
      writeTimeout,
      onTimeout: () {
        _pendingWrite = null;
        unawaited(_finish(error: 'No tag was found in time.'));
        return const NfcWriteResult.failure('No tag was found in time.');
      },
    );
  }

  // ---------------------------------------------------------------- diagnostics

  @override
  Future<NfcDiagnostics> diagnose() async {
    final notes = <String>[];
    var available = false;
    try {
      available = source != NfcSource.external && await _t.isReadingAvailable();
    } catch (_) {}

    if (source == NfcSource.external) {
      notes.add('External readers are not supported on iOS. Use NfcSource.auto or builtIn.');
    } else if (!available) {
      notes.add('This device cannot read NFC tags. It needs an iPhone 7 or newer. '
          'iPads and the simulator cannot read NFC tags.');
    }
    if (_lastError != null) {
      notes.add('The last NFC error was: $_lastError. If it mentions an entitlement, '
          'add the "Near Field Communication Tag Reading" capability in Xcode and '
          'NFCReaderUsageDescription in Info.plist.');
    }

    return NfcDiagnostics(
      platform: 'iOS',
      supported: true,
      serviceReachable: available,
      readers: available ? const [_readerName] : const [],
      selectedReader: available ? _readerName : null,
      selectedProfile: available ? 'core-nfc' : null,
      probeStatus: _lastProbe ?? (available ? ProbeStatus.readerPresent : ProbeStatus.unsupported),
      notes: notes,
    );
  }
}

class _PendingWrite {
  _PendingWrite(this.data);

  final NfcData data;
  final Completer<NfcWriteResult> _completer = Completer<NfcWriteResult>();

  Future<NfcWriteResult> get future => _completer.future;

  void complete(NfcWriteResult result) {
    if (!_completer.isCompleted) {
      _completer.complete(result);
    }
  }
}

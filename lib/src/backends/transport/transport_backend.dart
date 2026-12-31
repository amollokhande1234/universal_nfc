import 'dart:async';

import '../../codec/ndef_json_codec.dart';
import '../../codec/nfc_tag_codec.dart';
import '../../io/apdu_tag_io.dart';
import '../../models/nfc_data.dart';
import '../../models/nfc_diagnostics.dart';
import '../../models/nfc_probe_config.dart';
import '../../models/nfc_probe_status.dart';
import '../../models/nfc_source.dart';
import '../../models/nfc_write_result.dart';
import '../../nfc_logger.dart';
import '../nfc_backend.dart';
import '../pcsc/reader_profile.dart';
import 'reader_transport.dart';

/// A backend for platforms where readers are reached through a [ReaderTransport]
/// (macOS: PC/SC). It watches readers and tags, reads and writes with the shared
/// `ApduTagIo`, and never throws because a reader or the PC/SC library is missing.
///
/// Flow: look for readers every [probe] interval -> attach one (a [ReaderProfile]
/// is chosen by its name) -> poll the tag state -> read on arrival -> debounce
/// removal. Unplugging detaches; plugging in attaches again.
class TransportBackend implements NfcBackend, ProbeConfigurable {
  TransportBackend({
    required this.platform,
    required this.transport,
    this.codec = const NdefJsonCodec(),
    this.profiles = ReaderProfile.defaults,
    this.allowAnyReader = true,
    this.pollInterval = const Duration(milliseconds: 250),
    this.removalDebounce = const Duration(milliseconds: 400),
    NfcProbeConfig probe = const NfcProbeConfig(interval: Duration(milliseconds: 500)),
    this.unsupportedHint = 'NFC readers cannot be used on this machine.',
    this.noReaderHint = 'No reader found. Plug in the reader.',
    this.logger,
  }) : _probeConfig = probe;

  /// Shown in diagnostics, e.g. "macOS".
  final String platform;

  final ReaderTransport transport;
  final NfcTagCodec codec;

  /// Tried in order against each reader's name.
  final List<ReaderProfile> profiles;

  /// If no profile matches, still use the first reader with [ReaderProfile.generic].
  final bool allowAnyReader;

  final Duration pollInterval;
  final Duration removalDebounce;

  /// What to tell the user when the transport cannot work / no reader is found.
  final String unsupportedHint;
  final String noReaderHint;

  final NfcLogger? logger;

  NfcProbeConfig _probeConfig;

  final _controller = StreamController<BackendEvent>.broadcast();
  ReaderEndpoint? _reader;
  ReaderProfile? _profile;
  ProbeStatus? _lastProbe;
  bool _wasPresent = false;
  bool _scanning = false;
  bool _polling = false;
  bool _busy = false;
  bool _disposed = false;
  Timer? _scanTimer;
  Timer? _pollTimer;
  Timer? _removalTimer;

  @override
  Stream<BackendEvent> get events => _controller.stream;

  NfcProbeConfig get probe => _probeConfig;

  Duration get _scanInterval =>
      _probeConfig.enabled ? _probeConfig.effectiveInterval : const Duration(seconds: 1);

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
    _log('Probe: ${status.name}');
    _emit(ProbeUpdated(status));
  }

  // ---------------------------------------------------------------- NfcBackend

  @override
  Future<bool> isAvailable() async {
    try {
      return await transport.isSupported();
    } catch (_) {
      return false;
    }
  }

  /// Never throws because there is no reader or no PC/SC: it reports the reason
  /// through [ProbeStatus] and [diagnose] and keeps watching.
  @override
  Future<void> start() async {
    if (_disposed) {
      throw StateError('TransportBackend is disposed.');
    }
    if (_scanTimer != null) {
      return;
    }
    _lastProbe = null;
    _scanTimer = Timer.periodic(_scanInterval, (_) => _scan());
    _pollTimer = Timer.periodic(pollInterval, (_) => _poll());
    await _scan();
  }

  @override
  Future<void> stop() async {
    _scanTimer?.cancel();
    _scanTimer = null;
    _pollTimer?.cancel();
    _pollTimer = null;
    _removalTimer?.cancel();
    _removalTimer = null;
    _reader = null;
    _profile = null;
    _wasPresent = false;
    _lastProbe = null;
    try {
      await transport.close();
    } catch (_) {}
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

  @override
  void updateProbe(NfcProbeConfig config) {
    _probeConfig = config;
    if (_scanTimer != null) {
      _scanTimer!.cancel();
      _scanTimer = Timer.periodic(_scanInterval, (_) => _scan());
    }
  }

  // ---------------------------------------------------------------- reader watching

  ({ReaderEndpoint reader, ReaderProfile profile})? _match(List<ReaderEndpoint> readers) {
    for (final p in profiles) {
      for (final r in readers) {
        if (p.matches(r.name)) {
          return (reader: r, profile: p);
        }
      }
    }
    if (allowAnyReader && readers.isNotEmpty) {
      return (reader: readers.first, profile: ReaderProfile.generic);
    }
    return null;
  }

  Future<void> _scan() async {
    if (_disposed || _scanning) {
      return;
    }
    _scanning = true;
    try {
      final readers = await transport.listReaders();

      final current = _reader;
      if (current != null && !readers.any((r) => r.id == current.id)) {
        await _detach();
      }

      if (_reader == null) {
        final match = _match(readers);
        if (match == null) {
          _setProbe(await transport.isSupported() ? ProbeStatus.noReader : ProbeStatus.unsupported);
        } else {
          await _attach(match.reader, match.profile);
        }
      }
    } catch (e, st) {
      _emit(BackendFailure(e, st));
    } finally {
      _scanning = false;
    }
  }

  Future<void> _attach(ReaderEndpoint reader, ReaderProfile profile) async {
    if (!await transport.open(reader.id)) {
      _log('Could not open ${reader.name}; will retry');
      return;
    }
    _reader = reader;
    _profile = profile;
    _wasPresent = false;
    _setProbe(ProbeStatus.readerPresent);
    _log('Reader connected: ${reader.name} (profile ${profile.id})');
    _emit(ReaderAttached(reader.name, profileId: profile.id, source: NfcSource.external));
  }

  Future<void> _detach() async {
    final reader = _reader;
    if (reader == null) {
      return;
    }
    _removalTimer?.cancel();
    _removalTimer = null;
    if (_wasPresent) {
      _wasPresent = false;
      _emit(const TagLeft());
    }
    _reader = null;
    _profile = null;
    try {
      await transport.close();
    } catch (_) {}
    _log('Reader disconnected: ${reader.name}');
    _emit(ReaderDetached(reader.name));
  }

  // ---------------------------------------------------------------- tag watching

  Future<void> _poll() async {
    if (_disposed || _reader == null || _polling || _busy) {
      return;
    }
    _polling = true;
    try {
      final status = await transport.slotStatus();
      if (status == null) {
        await _scan(); // no answer: the reader was probably unplugged
        return;
      }
      await _handlePresence(status != 2);
    } catch (e, st) {
      _emit(BackendFailure(e, st));
    } finally {
      _polling = false;
    }
  }

  Future<void> _handlePresence(bool present) async {
    if (present) {
      _removalTimer?.cancel();
      _removalTimer = null;
      if (!_wasPresent) {
        _wasPresent = true;
        _emit(const TagArrived());
        await _readTag();
      }
    } else if (_wasPresent && _removalTimer == null) {
      _removalTimer = Timer(removalDebounce, () async {
        _removalTimer = null;
        _wasPresent = false;
        _emit(const TagLeft());
        try {
          await transport.powerOff();
        } catch (_) {}
      });
    }
  }

  ApduTagIo get _io => ApduTagIo(
        transmit: transport.transmit,
        profile: _profile ?? ReaderProfile.generic,
        codec: codec,
        logger: logger,
      );

  Future<void> _readTag() async {
    _busy = true;
    try {
      final atr = await transport.powerOn();
      if (atr == null) {
        _emit(const TagReadFailed('Could not activate the tag.'));
        return;
      }
      final out = await _io.readTag();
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
    } catch (e, st) {
      _emit(BackendFailure(e, st));
    } finally {
      _busy = false;
    }
  }

  // ---------------------------------------------------------------- writing

  @override
  Future<NfcWriteResult> write(NfcData data) async {
    if (_reader == null || !_wasPresent) {
      return const NfcWriteResult.failure('No tag on the reader. Place a tag first.');
    }
    if (_busy) {
      return const NfcWriteResult.failure('The reader is busy. Try again.');
    }
    _busy = true;
    try {
      final atr = await transport.powerOn();
      if (atr == null) {
        return const NfcWriteResult.failure('Could not activate the tag.');
      }
      return await _io.write(data);
    } catch (e) {
      return NfcWriteResult.failure('Write failed: $e');
    } finally {
      _busy = false;
    }
  }

  // ---------------------------------------------------------------- diagnostics

  @override
  Future<NfcDiagnostics> diagnose() async {
    final notes = <String>[];
    var supported = false;
    var readers = <ReaderEndpoint>[];
    try {
      supported = await transport.isSupported();
      if (supported) {
        readers = await transport.listReaders();
      }
    } catch (e) {
      notes.add('Asking the system about readers failed: $e');
    }

    final match = _match(readers);
    final ProbeStatus status;
    if (!supported) {
      status = ProbeStatus.unsupported;
      notes.add(unsupportedHint);
    } else if (readers.isEmpty) {
      status = ProbeStatus.noReader;
      notes.add(noReaderHint);
    } else if (match == null) {
      status = ProbeStatus.noReader;
      notes.add('Readers exist but none matches. Enable allowAnyReader or add a '
          'ReaderProfile whose nameContains matches one of them.');
    } else {
      status = ProbeStatus.readerPresent;
      if (match.profile.id == ReaderProfile.generic.id) {
        notes.add('This reader is not in the built-in profiles, so the generic PC/SC '
            'profile is used. That works for most readers.');
      }
    }

    return NfcDiagnostics(
      platform: platform,
      supported: true,
      serviceReachable: supported,
      readers: [for (final r in readers) r.name],
      selectedReader: _reader?.name ?? match?.reader.name,
      selectedProfile: _profile?.id ?? match?.profile.id,
      probeStatus: _lastProbe ?? status,
      notes: notes,
    );
  }
}

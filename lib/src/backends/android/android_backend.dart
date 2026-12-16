import 'dart:async';

import '../../codec/ndef_json_codec.dart';
import '../../codec/nfc_tag_codec.dart';
import '../../io/apdu_tag_io.dart';
import '../../models/nfc_data.dart';
import '../../models/nfc_diagnostics.dart';
import '../../models/nfc_probe_config.dart';
import '../../models/nfc_probe_status.dart';
import '../../models/nfc_settings_opener.dart';
import '../../models/nfc_source.dart';
import '../../models/nfc_write_result.dart';
import '../../nfc_logger.dart';
import '../nfc_backend.dart';
import '../pcsc/reader_profile.dart';
import 'android_reader_transport.dart';
import 'builtin_nfc_transport.dart';
import 'usb_ccid_transport.dart';

/// Android backend. Chooses between an external USB reader (USB-C / OTG) and the
/// phone's built-in NFC chip, and never breaks the app if neither is there.
///
/// With [NfcSource.auto] (the default):
/// 1. an external USB reader is used when one is connected and allowed;
/// 2. otherwise the phone's built-in NFC is used (if it has one and it is on);
/// 3. otherwise it waits and reports why (no chip, NFC off, no reader, USB
///    permission needed). Plugging a reader in or out switches by itself.
///
/// Dart watches readers and tags; Kotlin only moves bytes. Reading and writing
/// are the same `ApduTagIo` code the other platforms use.
class AndroidBackend
    implements NfcBackend, ProbeConfigurable, NfcSettingsOpener {
  AndroidBackend({
    this.source = NfcSource.auto,
    this.codec = const NdefJsonCodec(),
    this.profile = ReaderProfile.generic,
    this.usbReaderNameContains = const [],
    this.pollInterval = const Duration(milliseconds: 250),
    this.removalDebounce = const Duration(milliseconds: 400),
    NfcProbeConfig probe =
        const NfcProbeConfig(interval: Duration(milliseconds: 500)),
    this.autoRequestPermission = true,
    AndroidReaderTransport? usb,
    BuiltInNfcTransport? builtIn,
    this.logger,
  })  : _usb = usb ?? MethodChannelUsbTransport(),
        _builtIn = builtIn ?? MethodChannelBuiltInNfcTransport(),
        _probeConfig = probe;

  /// Which readers may be used.
  final NfcSource source;

  final NfcTagCodec codec;

  /// Commands for the USB reader (read, write, UID). The built-in NFC chip
  /// always uses the standard commands.
  final ReaderProfile profile;

  /// Only use USB readers whose name contains one of these (case-insensitive).
  /// Empty = any USB smart card reader.
  final List<String> usbReaderNameContains;

  /// How often the tag state is polled.
  final Duration pollInterval;

  /// A tag must be gone this long before it counts as removed.
  final Duration removalDebounce;

  /// Show the USB permission prompt automatically (once per plug-in).
  final bool autoRequestPermission;

  final NfcLogger? logger;

  final AndroidReaderTransport _usb;
  final BuiltInNfcTransport _builtIn;
  NfcProbeConfig _probeConfig;

  final _controller = StreamController<BackendEvent>.broadcast();
  AndroidReaderTransport? _active;
  AndroidReaderInfo? _reader;
  final _asked = <String>{};
  final _failedOpen = <String>{};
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

  /// Current reader-scan settings.
  NfcProbeConfig get probe => _probeConfig;

  /// Readers in order of preference.
  List<AndroidReaderTransport> get _transports => switch (source) {
        NfcSource.external => [_usb],
        NfcSource.builtIn => [_builtIn],
        NfcSource.auto => [
            _usb,
            _builtIn
          ], // external first, built-in as the fallback
      };

  Duration get _scanInterval => _probeConfig.enabled
      ? _probeConfig.effectiveInterval
      : const Duration(seconds: 1);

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

  bool _matchesUsb(AndroidReaderInfo r) {
    if (usbReaderNameContains.isEmpty) {
      return true;
    }
    final n = r.name.toLowerCase();
    return usbReaderNameContains.any((s) => n.contains(s.toLowerCase()));
  }

  int _priority(AndroidReaderTransport t) => _transports.indexOf(t);

  String _keyOf(AndroidReaderTransport t, AndroidReaderInfo r) =>
      '${t.kind}:${r.id}';

  // ---------------------------------------------------------------- NfcBackend

  @override
  Future<bool> isAvailable() async {
    for (final t in _transports) {
      try {
        if (await t.isSupported()) {
          return true;
        }
      } catch (_) {}
    }
    return false;
  }

  /// Never throws because a phone has no NFC and no USB host: it reports the
  /// reason through [ProbeStatus] and [diagnose] and keeps waiting.
  @override
  Future<void> start() async {
    if (_disposed) {
      throw StateError('AndroidBackend is disposed.');
    }
    if (_scanTimer != null) {
      return;
    }

    _lastProbe = null;
    _scanTimer = Timer.periodic(_scanInterval, (_) => _scan());
    _pollTimer = Timer.periodic(pollInterval, (_) => _poll());
    await _scan(); // find a reader right away
  }

  @override
  Future<void> stop() async {
    _scanTimer?.cancel();
    _scanTimer = null;
    _pollTimer?.cancel();
    _pollTimer = null;
    _removalTimer?.cancel();
    _removalTimer = null;
    final active = _active;
    _active = null;
    _reader = null;
    _wasPresent = false;
    _lastProbe = null;
    _asked.clear();
    _failedOpen.clear();
    try {
      await active?.close();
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

  /// Changes how often readers are looked for, while running.
  @override
  void updateProbe(NfcProbeConfig config) {
    _probeConfig = config;
    if (_scanTimer != null) {
      _scanTimer!.cancel();
      _scanTimer = Timer.periodic(_scanInterval, (_) => _scan());
    }
  }

  /// Ask for USB permission again, e.g. after the user denied it, without
  /// unplugging the reader.
  Future<void> retryPermission() async {
    _asked.clear();
    await _scan();
  }

  /// Opens the system NFC settings (for when the phone's NFC is switched off).
  @override
  Future<void> openNfcSettings() => _builtIn.openSettings();

  // ---------------------------------------------------------------- reader watching

  Future<List<_Found>> _discover() async {
    final out = <_Found>[];
    for (final t in _transports) {
      try {
        for (final r in await t.listReaders()) {
          if (!r.isBuiltIn && !_matchesUsb(r)) {
            continue;
          }
          out.add(_Found(t, r));
        }
      } catch (e) {
        _log('Listing ${t.kind} readers failed: $e');
      }
    }
    return out;
  }

  Future<void> _scan() async {
    if (_disposed || _scanning) {
      return;
    }
    _scanning = true;
    try {
      final found = await _discover();
      _asked.removeWhere((k) => !found.any((f) => f.key == k));
      _failedOpen.removeWhere((k) => !found.any((f) => f.key == k));

      final active = _active;
      final reader = _reader;
      if (active != null && reader != null) {
        final currentKey = _keyOf(active, reader);
        if (!found.any((f) => f.key == currentKey)) {
          await _detach(); // unplugged, or NFC switched off
        } else {
          // Is a preferred reader (an external one) available now?
          final better = found
              .where((f) => _priority(f.transport) < _priority(active))
              .toList();
          if (better.any((f) => f.info.hasPermission)) {
            await _detach(); // switch to the preferred reader below
          } else if (autoRequestPermission) {
            for (final f in better) {
              if (_asked.add(f.key)) {
                await f.transport.requestPermission(f.info.id);
                break;
              }
            }
          }
        }
      }

      if (_reader == null) {
        if (found.isEmpty) {
          await _reportNothingFound();
        } else {
          for (final f in found) {
            if (await _tryAttach(f)) {
              break; // otherwise try the next, e.g. built-in NFC
            }
          }
        }
      }
    } catch (e, st) {
      _emit(BackendFailure(e, st));
    } finally {
      _scanning = false;
    }
  }

  /// Why is there no reader? Sets the probe status to the most useful reason.
  Future<void> _reportNothingFound() async {
    BuiltInNfcStatus? chip;
    var usbHost = false;
    try {
      if (_transports.contains(_builtIn)) {
        chip = await _builtIn.status();
      }
      if (_transports.contains(_usb)) {
        usbHost = await _usb.isSupported();
      }
    } catch (_) {}

    final hasChip = chip?.present ?? false;
    if (!hasChip && !usbHost) {
      _setProbe(ProbeStatus.unsupported);
    } else if (hasChip && !(chip!.enabled)) {
      _setProbe(ProbeStatus.nfcDisabled);
    } else {
      _setProbe(ProbeStatus.noReader);
    }
  }

  Future<bool> _tryAttach(_Found f) async {
    final t = f.transport;
    final info = f.info;

    if (!info.hasPermission) {
      _setProbe(ProbeStatus.permissionRequired);
      if (!autoRequestPermission || !_asked.add(f.key)) {
        return false;
      }
      _log('Asking for USB permission for ${info.name}');
      if (!await t.requestPermission(info.id)) {
        _log('USB permission denied');
        return false;
      }
    }

    if (!await t.open(info.id)) {
      if (_failedOpen.add(f.key)) {
        _log('Could not open ${info.name}; will retry');
      }
      return false;
    }
    _failedOpen.remove(f.key);

    _active = t;
    _reader = info;
    _wasPresent = false;
    _setProbe(ProbeStatus.readerPresent);
    _log('Reader connected: ${info.name}');
    _emit(ReaderAttached(
      info.name,
      profileId: info.isBuiltIn ? 'built-in' : profile.id,
      source: info.isBuiltIn ? NfcSource.builtIn : NfcSource.external,
    ));
    return true;
  }

  Future<void> _detach() async {
    final reader = _reader;
    final active = _active;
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
    _active = null;
    try {
      await active?.close();
    } catch (_) {}
    _log('Reader disconnected: ${reader.name}');
    _emit(ReaderDetached(reader.name));
  }

  // ---------------------------------------------------------------- tag watching

  Future<void> _poll() async {
    final t = _active;
    if (_disposed || t == null || _polling || _busy) {
      return;
    }
    _polling = true;
    try {
      final status = await t.slotStatus();
      if (_active != t) {
        return; // switched reader meanwhile
      }
      if (status == null) {
        await _scan(); // no answer: the reader was probably unplugged
        return;
      }
      await _handlePresence(t, status != 2);
    } catch (e, st) {
      _emit(BackendFailure(e, st));
    } finally {
      _polling = false;
    }
  }

  Future<void> _handlePresence(AndroidReaderTransport t, bool present) async {
    if (present) {
      _removalTimer?.cancel();
      _removalTimer = null;
      if (!_wasPresent) {
        _wasPresent = true;
        _emit(const TagArrived());
        await _readTag(t);
      }
    } else if (_wasPresent && _removalTimer == null) {
      _removalTimer = Timer(removalDebounce, () async {
        _removalTimer = null;
        _wasPresent = false;
        _emit(const TagLeft());
        try {
          await t.powerOff();
        } catch (_) {}
      });
    }
  }

  ApduTagIo _ioFor(AndroidReaderTransport t) => ApduTagIo(
        transmit: t.transmit,
        // The built-in chip is driven with the standard commands only.
        profile: t == _builtIn ? ReaderProfile.generic : profile,
        codec: codec,
        logger: logger,
      );

  Future<void> _readTag(AndroidReaderTransport t) async {
    _busy = true;
    try {
      final atr = await t.powerOn();
      if (atr == null) {
        _emit(const TagReadFailed('Could not activate the tag.'));
        return;
      }
      final out = await _ioFor(t).readTag();
      if (out.fields != null) {
        _emit(TagFields(
          out.fields!,
          rawText: out.rawText,
          uid: out.uid,
          rawBytes: out.rawBytes,
        ));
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
    final t = _active;
    if (t == null || _reader == null || !_wasPresent) {
      return const NfcWriteResult.failure(
          'No tag on the reader. Place a tag first.');
    }
    if (_busy) {
      return const NfcWriteResult.failure('The reader is busy. Try again.');
    }
    _busy = true;
    try {
      final atr =
          await t.powerOn(); // make sure the tag is active before writing
      if (atr == null) {
        return const NfcWriteResult.failure('Could not activate the tag.');
      }
      return await _ioFor(t).write(data);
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
    final wantsBuiltIn = source != NfcSource.external;
    final wantsUsb = source != NfcSource.builtIn;

    BuiltInNfcStatus? chip;
    if (wantsBuiltIn) {
      try {
        chip = await _builtIn.status();
      } catch (_) {}
    }
    var usbHost = false;
    var usbReaders = <AndroidReaderInfo>[];
    if (wantsUsb) {
      try {
        usbHost = await _usb.isSupported();
        if (usbHost) {
          usbReaders = (await _usb.listReaders()).where(_matchesUsb).toList();
        }
      } catch (_) {}
    }

    final hasChip = chip?.present ?? false;
    final builtInUsable = hasChip && (chip?.enabled ?? false);
    final usbUsable = usbReaders.where((r) => r.hasPermission).toList();

    if (wantsBuiltIn) {
      if (!hasChip) {
        notes.add(wantsUsb
            ? 'This phone has no built-in NFC chip. Connect an external USB reader '
                '(USB-C or OTG cable).'
            : 'This phone has no built-in NFC chip.');
      } else if (!builtInUsable) {
        notes.add('Built-in NFC is switched off. Turn it on in Settings '
            '(UniversalNfc.openNfcSettings() opens them), or connect a USB reader.');
      }
    }
    if (wantsUsb) {
      if (!usbHost) {
        if (!builtInUsable) {
          notes.add(
              'This device has no USB host (OTG) support, so it cannot use '
              'an external USB reader.');
        }
      } else if (usbReaders.isEmpty) {
        if (!builtInUsable) {
          notes.add(
              'No external USB smart card (CCID) reader found. Connect the '
              'reader with a USB OTG cable or adapter. Some phones need "OTG" '
              'switched on in settings. If the reader keeps disconnecting, use a '
              'powered USB hub.');
        }
      } else if (usbUsable.isEmpty) {
        notes.add(
            'A USB reader is connected but access is not allowed yet. Accept '
            'the prompt, or call retryPermission() if it was denied.');
      }
    }

    final selected = _reader?.name ??
        (usbUsable.isNotEmpty
            ? usbUsable.first.name
            : (builtInUsable ? 'Built-in NFC' : null));

    final ProbeStatus status;
    if (_reader != null || selected != null) {
      status = ProbeStatus.readerPresent;
    } else if (!hasChip && !usbHost) {
      status = ProbeStatus.unsupported;
    } else if (hasChip && !builtInUsable) {
      status = ProbeStatus.nfcDisabled;
    } else if (usbReaders.isNotEmpty) {
      status = ProbeStatus.permissionRequired;
    } else {
      status = ProbeStatus.noReader;
    }

    return NfcDiagnostics(
      platform: 'Android',
      supported: true,
      serviceReachable: hasChip || usbHost,
      readers: [
        if (builtInUsable) 'Built-in NFC',
        for (final r in usbReaders) r.name,
      ],
      selectedReader: selected,
      selectedProfile: _reader == null
          ? null
          : (_reader!.isBuiltIn ? 'built-in' : profile.id),
      probeStatus: status,
      notes: notes,
    );
  }
}

class _Found {
  _Found(this.transport, this.info);
  final AndroidReaderTransport transport;
  final AndroidReaderInfo info;
  String get key => '${transport.kind}:${info.id}';
}

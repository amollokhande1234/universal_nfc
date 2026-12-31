import 'dart:io' show Platform;

import '../codec/nfc_tag_codec.dart';
import '../models/nfc_probe_config.dart';
import '../models/nfc_source.dart';
import '../nfc_logger.dart';
import 'android/android_backend.dart';
import 'ios/ios_backend.dart';
import 'macos/mac_pcsc_transport.dart';
import 'nfc_backend.dart';
import 'pcsc/pcsc_backend.dart';
import 'pcsc/reader_profile.dart';
import 'transport/transport_backend.dart';
import 'unimplemented_backend.dart';

/// Picks the backend for the current platform. Never throws: platforms
/// without a backend get an [UnimplementedBackend] so the app keeps running.
NfcBackend createPlatformBackend({
  required NfcTagCodec codec,
  required List<ReaderProfile> readerProfiles,
  required bool allowAnyReader,
  NfcProbeConfig probe = const NfcProbeConfig(),
  NfcSource source = NfcSource.auto,
  NfcLogger? logger,
}) {
  if (Platform.isWindows) {
    return PcscBackend(
      codec: codec,
      profiles: readerProfiles,
      allowAnyReader: allowAnyReader,
      probe: probe,
      logger: logger,
    );
  }
  if (Platform.isAndroid) {
    return AndroidBackend(
      source: source,
      codec: codec,
      probe: probe,
      logger: logger,
    );
  }
  if (Platform.isIOS) {
    return IosBackend(
      source: source,
      codec: codec,
      logger: logger,
    );
  }
  if (Platform.isMacOS) {
    if (source == NfcSource.builtIn) {
      return UnimplementedBackend(
        platform: 'macOS',
        hint:
            'Macs have no built-in NFC chip. Use NfcSource.auto or NfcSource.external '
            'with a USB reader.',
      );
    }
    return TransportBackend(
      platform: 'macOS',
      transport: MacPcscTransport(),
      codec: codec,
      profiles: readerProfiles,
      allowAnyReader: allowAnyReader,
      probe: probe,
      unsupportedHint:
          'macOS PC/SC (PCSC.framework) could not be used. If the app is '
          'sandboxed, add the entitlement com.apple.security.smartcard.',
      noReaderHint:
          'No PC/SC reader found. Plug in the USB reader. If it is not listed '
          'in System Information > USB, try another cable or port. macOS includes a '
          'driver for many readers; for others install the vendor driver. A sandboxed '
          'app needs the entitlement com.apple.security.smartcard.',
      logger: logger,
    );
  }
  if (Platform.isLinux) {
    return UnimplementedBackend(
      platform: 'Linux',
      hint:
          'Planned: needs the pcscd service and libpcsclite; a PC/SC backend for Linux is next.',
    );
  }
  return UnimplementedBackend(
    platform: Platform.operatingSystem,
    hint: 'No backend for this platform.',
  );
}

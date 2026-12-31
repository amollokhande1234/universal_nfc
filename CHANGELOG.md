## 2.0.1

- **macOS support.** PC/SC readers through Apple's PCSC.framework (pure Dart + FFI), same events and
  behaviour as Windows. Built on the new generic `TransportBackend` + `ReaderTransport`.
- **iOS support.** The iPhone's NFC through Core NFC (Swift plugin). Session based: `UniversalNfc.scan()`
  opens the system sheet, one tag is read per scan; `write()` opens the sheet by itself.
- New `UniversalNfc.scan()` and `UniversalNfc.isSessionBased`; `NfcSessionBackend` interface.
- `NfcSource.builtIn` on macOS and `NfcSource.external` on iOS make NFC unavailable (reported, never thrown).
- Fail-soft everywhere: no PCSC.framework, sandbox without the entitlement, a device that cannot read NFC,
  a cancelled scan: reported through `probeStatus` and `diagnose()`, never thrown.
- Windows and Android code paths unchanged.
- Linux still fails soft.

## 1.0.0

- **Android support in the same package.** `UniversalNfc()` now picks the backend by platform:
  Windows uses PC/SC (unchanged), Android uses an external USB-C reader first and the phone's
  built-in NFC as the fallback.
- New `source:` option: `NfcSource.auto` (default), `NfcSource.builtIn`, `NfcSource.external`.
- Auto mode switches by itself: plug the USB reader in and it takes over; unplug it and the
  built-in NFC takes over again. Phones without NFC work with a reader.
- Fail-soft: a phone with no NFC and no USB host never throws; `isAvailable()` is false,
  `probeStatus` says why, `diagnose()` explains how to fix it.
- `ProbeStatus.nfcDisabled` and `UniversalNfc.openNfcSettings()` for a phone whose NFC is switched off.
- `UniversalNfc.activeSource` and `ReaderConnected.source` tell which reader is in use.
- Android USB permission prompt handled (once per plug-in, with `AndroidBackend.retryPermission()`).
- Android manifest: NFC permission and optional NFC / USB host features are merged automatically.
- **Breaking for non-Flutter projects:** the package now depends on the Flutter SDK (it contains an
  Android plugin). Flutter apps are unaffected. Run tests with `flutter test`.
- Windows code path unchanged.
- A `switch` over `ProbeStatus` without a default needs the new case.

## 0.5.0

- `ApduTagIo`: reading and safe writing of Type 2 tags over any transport (`ApduTransmit`). It is
  what the new Android USB backend (`universal_nfc_android`) uses; works with any backend you write.
- `package:universal_nfc/testing.dart` with `FakeType2Tag`: an in-memory NTAG for hardware-free tests.
- `ProbeStatus.permissionRequired` (Android: the user has not allowed USB access yet).
- New tests for reading/writing against the fake tag.
- A `switch` over `ProbeStatus` without a default needs the new case.

## 0.4.1

- Fix: `UniversalNfc.setProbe` now compiles (type promotion from `Object`).
- Fix: `NfcProbeConfig.milliseconds` / `.seconds` are regular (non-`const`) constructors, so they compile. Write `NfcProbeConfig.seconds(2)`, without `const`.
- README rewritten: probe statuses and interval, events table, development commands.

## 0.4.0

- Probe statuses: `ProbeStatus` (unknown, readerPresent, noReader, serviceUnavailable,
  unsupported, error). `NfcReaderProbe.check()` returns it; `hasReader()` still works.
- Probe interval is configurable: `NfcProbeConfig()` (default 200 ms, same as before),
  `.milliseconds(n)`, `.seconds(n)`, `.off()`. Anything under 50 ms is raised to 50 ms.
- Change it while running: `nfc.setProbe(...)`.
- New: `nfc.probeStatus`, `nfc.probeStatuses`, event `ReaderProbeChanged`, and a probe line in `diagnose()`.
- When the Windows Smart Card service stops, the reader is dropped right away.
- `PcscBackend(probeInterval:)` and `readerProbe:` still work but are deprecated.
- New event type: add a `default:` branch to exhaustive `switch (event)` statements.

## 0.3.1

- Instant reader plug-in / unplug detection: `NfcReaderProbe` (a very cheap check) runs every
  200 ms and triggers a rescan the moment its answer changes. `NfcReaderProbe.hasReader()` is
  also public for a quick "is a reader plugged in?" check.

## 0.3.0

- Renamed to `universal_nfc`; main class is now `UniversalNfc`.
- Structured data: nested objects, lists, numbers and booleans (`NfcData` + typed accessors).
- Events now carry the card UID and the raw bytes (`uid`, `rawBytes`, `rawHex`).
- Safe writing for NFC Forum Type 2 tags (NTAG21x, Ultralight): capacity check, lock-TLV
  preservation, read-back verification, never locks the tag.
- `diagnose()` reports platform, PC/SC service, readers, chosen profile and fix hints.
- `UniversalNfc()` no longer throws on unsupported platforms; `isAvailable()` is false and
  `diagnose()` explains why.
- Read range follows the tag's own capability container.

## 0.2.0

- Full lifecycle events, tag models, reader profiles, pluggable backend and codec.

## 0.1.0

- Windows PC/SC reader support.

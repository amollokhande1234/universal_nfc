# universal_nfc

One API to **read and write NFC tags** from a Flutter app on **Windows, macOS, Android and iOS**. It picks the right reader by itself and never breaks your app if there is no NFC.

| Platform | What it uses                                                                             | Automatically |
| -------- | ---------------------------------------------------------------------------------------- | ------------- |
| Windows  | Any PC/SC reader (ACR1552, ACR1252, ACR122U, others)                                     | yes           |
| macOS    | Any PC/SC reader through Apple's PCSC.framework (Macs have no NFC chip)                  | yes           |
| Android  | An **external USB-C reader** if one is connected, otherwise the **phone's built-in NFC** | yes           |
| iOS      | The iPhone's built-in NFC (Core NFC). The user starts each scan: call `nfc.scan()`       | yes           |

- Phones **without an NFC chip** work with a USB-C reader.
- Phones **with** NFC work without any reader.
- Plug a reader in or out while the app runs: it switches by itself.
- No NFC at all, NFC switched off, no permission: the app keeps running and tells you why.
- Tag data becomes **typed Dart objects** through models you define.

> **Requires Flutter.** The package contains Android and iOS plugins, so it needs the Flutter SDK (use `flutter test`, not `dart test`). Windows and macOS code is pure Dart + FFI.

---

## Quick start

```yaml
dependencies:
  universal_nfc: ^2.0.1
```

```dart
import 'package:universal_nfc/universal_nfc.dart';

final nfc = UniversalNfc(models: [industryModel]);   // same code on Windows and Android

nfc.events.listen((event) {
  switch (event) {
    case TagRead(:final value):  print('Tag: $value');
    case TagRemoved():           print('Removed');
    default:                     break;
  }
});

await nfc.start();   // never throws because a device has no NFC
```

That is all. Nothing platform specific is needed in your code.

## Which reader is used (Android)

`source:` decides. The default `auto` is what you want in most apps.

```dart
UniversalNfc();                              // auto (default)
UniversalNfc(source: NfcSource.external);    // only the USB-C reader
UniversalNfc(source: NfcSource.builtIn);     // only the phone's NFC
```

| `source`   | Behaviour                                                                                                                                                                           |
| ---------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `auto`     | 1. USB-C reader if connected and allowed. 2. Otherwise the phone's built-in NFC. 3. Otherwise wait and report why. Switches automatically when a reader is plugged in or unplugged. |
| `external` | Only a USB reader. Right for phones with no NFC, or when you always want the reader.                                                                                                |
| `builtIn`  | Only the phone's NFC chip.                                                                                                                                                          |

On Windows `source` has no effect; readers are always PC/SC.

```dart
nfc.activeSource;   // NfcSource.external, NfcSource.builtIn, or null
nfc.readerName;     // "ACS ACR1552 USB Reader" or "Built-in NFC"
// events: ReaderConnected(readerName, source: ...), ReaderDisconnected
```

### What `auto` does, step by step

```
start()
  │
  ├─ USB-C reader connected?
  │      ├─ yes, allowed ──► use it
  │      └─ yes, not allowed yet ──► show the Android prompt once; use built-in NFC meanwhile
  │
  ├─ no reader ──► phone has NFC and it is on? ──► use built-in NFC
  │
  └─ nothing usable ──► keep waiting, report the reason (never throws)
        no NFC chip · NFC switched off · no reader · permission needed · no USB host

reader plugged in later ──► switches to it      reader unplugged ──► back to built-in NFC
```

## Never breaking the app

| Situation                                  | What happens                                                                                                 |
| ------------------------------------------ | ------------------------------------------------------------------------------------------------------------ |
| Phone has no NFC and no USB host           | `isAvailable()` is false, `start()` does not throw, `probeStatus` is `unsupported`                           |
| NFC is switched off                        | `probeStatus` is `nfcDisabled`; `await nfc.openNfcSettings()` opens the settings; it connects once NFC is on |
| USB reader not allowed by the user         | `permissionRequired`; the built-in NFC is used meanwhile; `AndroidBackend.retryPermission()` asks again      |
| Reader unplugged while reading             | `TagRemoved` + `ReaderDisconnected`, then it falls back or waits                                             |
| Plugin missing (e.g. after a hot restart)  | Every call answers "nothing" instead of throwing                                                             |
| A tag nobody understands, or a corrupt one | `UnknownTag` / `TagUnreadable`, never a crash                                                                |

```dart
if (!await nfc.isAvailable()) {
  print((await nfc.diagnose()).report());   // plain-language reason and fix
}
```

## Platform flows

Your app code is the same everywhere. These are the flows the package runs for you.

### Windows

```
start() -> Smart Card service reachable? -> watch for readers (probe 200 ms, scan 1 s)
        -> reader plugged in -> pick a ReaderProfile by name -> ReaderConnected
        -> poll card state (250 ms) -> tag -> read (UID, size, pages) -> TagRead
        -> tag gone for 400 ms -> TagRemoved      reader unplugged -> ReaderDisconnected
```

### macOS

```
start() -> PCSC.framework loads? (no: unsupported, app keeps running)
        -> watch for readers (every 500 ms) -> reader found -> profile by name -> ReaderConnected
        -> poll tag state (SCardStatus on a direct connection, no tag is powered while waiting)
        -> tag -> connect, read, disconnect -> TagRead -> tag gone -> TagRemoved
```

Same events and behaviour as Windows. Macs have no NFC chip, so a USB reader is always needed.

### Android

```
start() -> USB reader connected and allowed?  yes -> use it
                                              not allowed yet -> prompt once, built-in meanwhile
        -> otherwise phone NFC present and on? yes -> use built-in NFC (reader mode)
        -> otherwise wait and report why (never throws)
        -> read/write the same way on both; plug/unplug switches by itself
```

### iOS (session based)

iOS cannot read NFC silently. Every scan is started by the app and shows the system "Ready to scan" sheet. This is the **only** flow that needs one extra call:

```
start()  -> device can read NFC? (iPhone 7+)  no -> unsupported, app keeps running
         -> reader "iPhone NFC" shown as connected, state: listening   (no sheet yet)

scan()   -> system sheet opens ("Hold your iPhone near the tag")
         -> tag held to the phone -> TagDetected -> read -> TagRead
         -> sheet closes -> TagRemoved -> state: listening
         (user cancels: nothing happens, no error; the sheet also times out after about 60 s)

write()  -> sheet opens by itself ("Hold your iPhone near the tag to write")
         -> tag held -> capacity check, write, read back, verify -> sheet closes
         -> TagWritten (or a clear failure: too big, cancelled, no tag in time)
```

```dart
if (nfc.isSessionBased) {                       // true only on iOS
  FilledButton(onPressed: () => nfc.scan(), child: const Text('Scan tag'));
}
```

`nfc.scan()` is safe to call everywhere: on Windows, macOS and Android reading is continuous, so it does nothing and returns whether NFC is available.

|                | Windows       | macOS               | Android                      | iOS                            |
| -------------- | ------------- | ------------------- | ---------------------------- | ------------------------------ |
| Reader         | PC/SC USB     | PC/SC USB           | USB-C reader, else phone NFC | phone NFC                      |
| Reading starts | automatically | automatically       | automatically                | `scan()`                       |
| Tag removal    | polled        | polled              | polled                       | the sheet closes after one tag |
| Hot-plug       | yes           | yes                 | yes                          | not applicable                 |
| Extra setup    | none          | sandbox entitlement | none                         | capability + Info.plist        |

## macOS setup

1. Plug in a USB reader. macOS has a built-in driver for many readers; for others install the vendor driver.
2. If your app is **sandboxed** (Flutter macOS apps are by default), add this to `macos/Runner/DebugProfile.entitlements` and `Release.entitlements`:

```xml
<key>com.apple.security.smartcard</key>
<true/>
```

3. Nothing else. `diagnose()` says what is missing (no PC/SC, no reader).

## iOS setup

1. Requires an iPhone 7 or newer (iPads and the simulator cannot read tags) and iOS 13 or newer.
2. In Xcode, select the Runner target, "Signing & Capabilities", add **Near Field Communication Tag Reading**.
3. In `ios/Runner/Info.plist` add the reason shown to the user:

```xml
<key>NFCReaderUsageDescription</key>
<string>Scan NFC tags to load their data.</string>
```

4. Needs a real Apple developer team for the capability. Tags must be NTAG / MIFARE Ultralight (Type 2).

If a scan fails with "Missing required entitlement", step 2 is missing; `diagnose()` points to it.

## Android setup

Nothing to add. The package merges this into your app's manifest:

```xml
<uses-permission android:name="android.permission.NFC" />
<uses-feature android:name="android.hardware.nfc" android:required="false" />
<uses-feature android:name="android.hardware.usb.host" android:required="false" />
```

Both features are optional, so the app still installs on phones without NFC or without USB host.

Notes:

- **Built-in NFC** works while your app is in the foreground (Android rule).
- **USB-C reader** needs a phone with USB host (OTG), a USB-C or OTG cable, and a reader that follows the USB smart card (CCID) standard, such as the ACR1552. If it disconnects, use a powered hub.
- The first time a reader is plugged in, Android shows "Allow access to the USB device?". The user taps OK.

Optional: open your app when the reader is plugged in and remember the choice. In your `AndroidManifest.xml`, inside the main `<activity>`:

```xml
<intent-filter>
    <action android:name="android.hardware.usb.action.USB_DEVICE_ATTACHED"/>
</intent-filter>
<meta-data android:name="android.hardware.usb.action.USB_DEVICE_ATTACHED"
           android:resource="@xml/device_filter"/>
```

and `android/app/src/main/res/xml/device_filter.xml`:

```xml
<resources><usb-device class="11"/></resources>
```

## Reader status

```dart
nfc.probeStatus;                        // latest
nfc.probeStatuses.listen((s) { ... });  // every change
```

| `ProbeStatus`        | Meaning                            | What to do                                      |
| -------------------- | ---------------------------------- | ----------------------------------------------- |
| `unknown`            | Not checked yet                    | wait                                            |
| `readerPresent`      | A reader is connected              | nothing                                         |
| `noReader`           | Works, but no reader               | connect a USB-C reader (or use the phone's NFC) |
| `nfcDisabled`        | The phone's NFC is switched off    | `openNfcSettings()`                             |
| `permissionRequired` | USB access not allowed yet         | accept the prompt, or `retryPermission()`       |
| `serviceUnavailable` | Windows Smart Card service stopped | start "Smart Card" in `services.msc`            |
| `unsupported`        | No way to read NFC on this device  | use another device                              |
| `error`              | The check itself failed            | see `diagnose()`                                |

Windows also has a fast reader probe: `UniversalNfc(probe: NfcProbeConfig.milliseconds(100))`, `.seconds(2)` or `const NfcProbeConfig.off()`, changeable at runtime with `nfc.setProbe(...)`. On Android the same setting controls how often readers are looked for.

## How it works inside

```
 hardware ──► BACKEND ──► CODEC ──► data {ind:2, sub:1} ──► MODEL ──► typed object ──► your app
```

| Layer          | Question                          | Default                                             | To extend               |
| -------------- | --------------------------------- | --------------------------------------------------- | ----------------------- |
| Backend        | How do I talk to the reader?      | `PcscBackend` (Windows), `AndroidBackend` (Android) | implement `NfcBackend`  |
| Reader profile | What does this PC/SC reader need? | ACR1552, ACR1252, ACR122U, generic                  | add a `ReaderProfile`   |
| Codec          | How is data stored on the tag?    | NDEF Text record with JSON                          | implement `NfcTagCodec` |
| Model          | What does the data mean?          | none, you register yours                            | `NfcTagModel`           |

On Android, Dart does all the work (watching readers and tags, reading, writing). The Kotlin side only moves bytes: USB smart card (CCID) messages for the USB reader, and raw NFC-A commands for the built-in chip. The built-in chip's commands are translated to the standard ones (`Type2ApduTranslator`), so **both readers share the same, tested read/write code**.

### What happens on one tap

1. `TagDetected`; the reader reads the UID and the tag memory (the tag reports its own size).
2. The codec turns the memory into data.
3. The model registry picks a model: the one the tag names (`{"m":"industry"}`), or the one whose required keys are all present (most specific wins).
4. The model builds your object: `TagRead`. If anything fails: `UnknownTag` or `TagUnreadable`.

## Events

| Event                                    | When                                                       |
| ---------------------------------------- | ---------------------------------------------------------- |
| `NfcStateChanged`                        | `idle`, `waitingForReader`, `listening`, `tagPresent`      |
| `ReaderConnected` / `ReaderDisconnected` | a reader appeared or went away (`source` tells which kind) |
| `ReaderProbeChanged`                     | the reader status changed                                  |
| `TagDetected`                            | a tag touched the reader                                   |
| `TagRead`                                | a model understood the tag; `value` is your object         |
| `UnknownTag`                             | read fine, no model fits; raw `fields` included            |
| `TagUnreadable`                          | tag present but unreadable; `error` explains why           |
| `TagRemoved`                             | the tag was taken away                                     |
| `TagWritten`                             | `write` succeeded                                          |
| `NfcFailure`                             | something went wrong in the backend; it keeps running      |

Keep a `default:` branch in `switch (event)`: new event types are added in minor releases.

## Models

```dart
class IndustryTag {
  IndustryTag(this.industry, this.sector, {this.process, this.challenge});
  final int industry, sector;
  final int? process, challenge;
}

final industryModel = NfcTagModel<IndustryTag>.define(
  id: 'industry',
  requiredKeys: {'ind', 'sub'},
  parse: (f) => IndustryTag(
    f.requireInt('ind'),
    f.requireInt('sub'),
    process: f.integer('cat'),
    challenge: f.integer('cha'),
  ),
);

nfc.models.register(anotherModel);   // any time, even while running
nfc.models.unregister('industry');
```

| Tag content                     | Result                             |
| ------------------------------- | ---------------------------------- |
| `{"ind":"2","sub":"1"}`         | `TagRead` with `IndustryTag`       |
| `{"m":"visitor","name":"Asha"}` | `TagRead` with the `visitor` model |
| `{"ind":"abc","sub":"1"}`       | `TagUnreadable`                    |
| `{"ind":"2"}`                   | `UnknownTag`                       |

## Writing tags

```dart
final size = nfc.estimateSize(data);
final result = await nfc.write({'ind': '2', 'sub': '1'}, modelId: 'industry');
print(result.ok ? 'Written (${result.bytesFree} bytes free)' : result.error);
```

Works the same through the USB reader and the built-in NFC. Safety: only NDEF-formatted Type 2 tags (NTAG213/215/216, Ultralight); checks the data fits first; keeps control TLVs; never writes outside the data area; writes the header page last; reads everything back and compares; never locks a tag. **Try it on a spare tag first.**

| Tag     | Data area |
| ------- | --------- |
| NTAG213 | 144 bytes |
| NTAG215 | 496 bytes |
| NTAG216 | 872 bytes |

## Diagnostics

```dart
print(await nfc.diagnose());
```

```
Platform           : Android
Supported          : yes
NFC service        : reachable
Readers found      : Built-in NFC
Selected reader    : Built-in NFC
Probe status       : readerPresent
Healthy            : yes
```

Typical advice it gives: "This phone has no built-in NFC chip. Connect an external USB reader (USB-C or OTG cable)", "Built-in NFC is switched off", "A USB reader is connected but access is not allowed yet".

## Flutter integration

```dart
Future<void> initializeNfc({
  required UniversalNfc nfc,
  required SelectionCubit selectionCubit,
  required GoRouter router,
}) async {
  nfc.events.listen((event) {
    switch (event) {
      case TagRead(:final value):
        final tag = value as IndustryTag;
        selectionCubit.selectFromNfc(
          industryIndex: tag.industry,
          sectorIndex: tag.sector,
          processId: tag.process,
          challengeid: tag.challenge,
        );
        router.go(tag.challenge != null ? '/product_screen' : '/industry_detailed_screen');

      case TagRemoved() || ReaderDisconnected():
        selectionCubit.clear();
        router.go('/landingPage');

      default:
        break;
    }
  });

  await nfc.start();   // safe on every device
}
```

Create one instance for the whole app: `UniversalNfc(models: [industryModel], logger: debugPrint)`.

## Example app

`example/` is a small app with a source switch (Auto / USB reader / Built-in), reader and tag display, a write button and diagnostics.

```
cd example
flutter create . --platforms=android,windows    # first time only
flutter run -d windows        # or:  flutter run -d <your phone>
```

## Testing without hardware

```dart
import 'package:universal_nfc/testing.dart';

final tag = FakeType2Tag(dataAreaBytes: 144);
final io = ApduTagIo(
  transmit: tag.transmit,                 // or Type2ApduTranslator(..., transceive: tag.transceiveRaw).transmit
  profile: ReaderProfile.generic,
  codec: const NdefJsonCodec(),
);
await io.write({'ind': '2'});
```

## Development

```
flutter pub get
dart format .
flutter analyze
flutter test
flutter pub publish --dry-run
flutter pub publish
```

Tests need no hardware: fake readers and a fake tag drive the whole lifecycle (reader selection, fallback, NFC off, permission, writing).

## Upgrading to 2.0.1

- **No code changes needed.** Windows and Android behave exactly as before.
- New on macOS and iOS (see the platform flows). On iOS call `nfc.scan()` from a button; use `nfc.isSessionBased` to decide whether to show it.
- New methods: `scan()`, `isSessionBased`. `write()` on iOS opens the scan sheet by itself.
- iOS needs the NFC capability and `NFCReaderUsageDescription`; macOS sandboxed apps need `com.apple.security.smartcard`.

## Upgrading to 0.6.0

- The package now needs the Flutter SDK. Flutter apps need no code changes; use `flutter test` / `flutter analyze`.
- New event field `ReaderConnected.source` and new `ProbeStatus.nfcDisabled`: keep a `default:` in your switches.
- Windows behaviour is unchanged.

## Limits

- Built-in NFC and USB readers are used one at a time. Auto mode prefers the USB reader.
- Built-in NFC needs the app in the foreground and reads NFC-A (Type 2: NTAG, Ultralight) tags.
- USB readers must be CCID class (ACR1552: yes; ACR122U may not be). The reader's contactless side is assumed to be slot 0.
- A tag swapped within the 400 ms removal debounce is not re-read.
- Linux is not supported yet (it fails soft). It would reuse the macOS PC/SC approach.
- iOS reads one tag per scan and needs the user to start the scan; it cannot detect a tag being removed (the sheet closes after the read).
- The macOS and iOS code is tested through fakes; confirm it on a real Mac with a reader and a real iPhone.
- The Android code is tested with fakes; confirm it on a real phone and reader before shipping (see the example app).

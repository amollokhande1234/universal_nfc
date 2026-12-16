/// Name of the platform channel shared by the Android transports.
const String kAndroidChannel = 'universal_nfc/android';

/// One reader Android can use: the phone's built-in NFC chip, or a USB reader.
class AndroidReaderInfo {
  const AndroidReaderInfo({
    required this.id,
    required this.name,
    required this.hasPermission,
    this.isBuiltIn = false,
    this.vendorId = 0,
    this.productId = 0,
  });

  /// Android's id for the device (USB: `/dev/bus/usb/001/002`; built-in: `builtin`).
  final String id;

  /// Name to show, e.g. "ACS ACR1552 USB Reader" or "Built-in NFC".
  final String name;

  /// The app may use it (USB needs the user's OK; built-in NFC needs nothing).
  final bool hasPermission;

  final bool isBuiltIn;
  final int vendorId;
  final int productId;

  @override
  String toString() => 'AndroidReaderInfo($name, permission: $hasPermission)';
}

/// What the phone's NFC chip reports about itself.
class BuiltInNfcStatus {
  const BuiltInNfcStatus({required this.present, required this.enabled});

  /// The phone has an NFC chip.
  final bool present;

  /// NFC is switched on in the phone's settings.
  final bool enabled;
}

/// Everything the Android backend needs from one kind of reader. The real
/// implementations talk to Kotlin through a platform channel; tests use fakes.
///
/// Implementations must never throw for platform problems: answer with
/// `false`, an empty list or `null` instead, so a missing or restarting plugin
/// cannot break the app.
abstract class AndroidReaderTransport {
  /// Short name for logs: `usb` or `builtin`.
  String get kind;

  /// Can this kind of reader work on this device at all?
  /// (USB: the phone supports USB host. Built-in: the phone has an NFC chip.)
  Future<bool> isSupported();

  /// Readers of this kind that are usable or could be made usable right now.
  Future<List<AndroidReaderInfo>> listReaders();

  /// Asks the user for access. Completes when they decide.
  Future<bool> requestPermission(String id);

  /// Starts using the reader.
  Future<bool> open(String id);

  Future<void> close();

  /// 0 = tag active, 1 = tag present but inactive, 2 = no tag. Null = no answer.
  Future<int?> slotStatus();

  /// Activates the tag; null if it could not be activated.
  Future<List<int>?> powerOn();

  Future<void> powerOff();

  /// Sends one PC/SC-style APDU; returns the answer including SW1 SW2, or null.
  Future<List<int>?> transmit(List<int> apdu);
}

/// The built-in NFC chip, with the extras only it has.
abstract class BuiltInNfcTransport extends AndroidReaderTransport {
  Future<BuiltInNfcStatus> status();

  /// Opens the system NFC settings so the user can switch NFC on.
  Future<void> openSettings();
}

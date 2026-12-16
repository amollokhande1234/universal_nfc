/// Implemented by backends that can send the user to the system NFC settings
/// (Android), for example when NFC is switched off.
abstract interface class NfcSettingsOpener {
  Future<void> openNfcSettings();
}

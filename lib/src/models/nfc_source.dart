/// Where tags are read from.
///
/// Matters on Android, where a phone may have a built-in NFC chip, may not have
/// one, or may be used with an external USB-C reader. On Windows tags are
/// always read through a PC/SC reader, so this setting has no effect there.
enum NfcSource {
  /// Pick automatically (default). Android: the phone's built-in NFC when it has
  /// one and it is switched on, otherwise an external USB reader.
  auto,

  /// Only the phone's built-in NFC chip.
  builtIn,

  /// Only an external USB reader (USB-C / OTG). Works on phones without NFC, and
  /// is the right choice when you always want the reader even if the phone has NFC.
  external,
}

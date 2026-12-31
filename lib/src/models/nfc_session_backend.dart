/// Implemented by backends that cannot scan continuously and need the user to
/// start each scan (iOS: the system "Ready to scan" sheet).
///
/// Apps normally use `UniversalNfc.scan()` and `UniversalNfc.isSessionBased`.
abstract interface class NfcSessionBackend {
  /// Opens the scan. Returns false when scanning is not possible right now.
  Future<bool> beginSession({String? message});
}

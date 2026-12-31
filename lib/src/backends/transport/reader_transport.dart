/// A reader the system lists.
class ReaderEndpoint {
  const ReaderEndpoint({required this.id, required this.name});

  /// Whatever the transport needs to open it again (on macOS: the PC/SC reader name).
  final String id;

  /// Name to show, e.g. "ACS ACR1552 Reader".
  final String name;

  @override
  String toString() => 'ReaderEndpoint($name)';
}

/// How [TransportBackend] reaches readers on a platform that has a PC/SC style
/// API (macOS today). Implementations must never throw for platform problems:
/// answer `false`, an empty list or `null`, so a missing library cannot break
/// the app.
abstract class ReaderTransport {
  /// Can this machine talk to readers at all (the PC/SC library loads and works)?
  Future<bool> isSupported();

  /// Readers currently connected.
  Future<List<ReaderEndpoint>> listReaders();

  /// Starts watching the reader.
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

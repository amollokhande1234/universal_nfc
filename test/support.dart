/// Lets pending stream events and futures run (a few turns of the event loop).
Future<void> flushEvents([int times = 20]) async {
  for (var i = 0; i < times; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

/// Waits until [condition] is true, or fails the test after [timeout].
Future<void> until(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final end = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(end)) {
      throw StateError('Timed out waiting for the condition');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

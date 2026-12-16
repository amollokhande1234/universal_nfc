/// How often the reader probe runs. The default (200 ms) is what the package
/// always did, so existing apps behave exactly as before.
///
/// ```dart
/// UniversalNfc(probe: const NfcProbeConfig());                // default, 200 ms
/// UniversalNfc(probe: NfcProbeConfig.milliseconds(100));       // faster
/// UniversalNfc(probe: NfcProbeConfig.seconds(2));              // gentler
/// UniversalNfc(probe: const NfcProbeConfig.off());             // regular 1 s scan only
/// ```
class NfcProbeConfig {
  const NfcProbeConfig({
    this.enabled = true,
    this.interval = const Duration(milliseconds: 200),
  });

  /// Check every [milliseconds]. Not `const`: write `NfcProbeConfig.milliseconds(100)`.
  NfcProbeConfig.milliseconds(int milliseconds)
      : enabled = true,
        interval = Duration(milliseconds: milliseconds);

  /// Check every [seconds]. Not `const`: write `NfcProbeConfig.seconds(2)`.
  NfcProbeConfig.seconds(int seconds)
      : enabled = true,
        interval = Duration(seconds: seconds);

  /// No fast probe. Readers are still found by the regular scan (every second).
  const NfcProbeConfig.off()
      : enabled = false,
        interval = const Duration(milliseconds: 200);

  /// The probe runs only when true.
  final bool enabled;

  /// Time between checks, as requested.
  final Duration interval;

  /// Shortest interval that is allowed; anything faster is raised to this so
  /// the check cannot hog the CPU.
  static const Duration minInterval = Duration(milliseconds: 50);

  /// [interval] after applying [minInterval].
  Duration get effectiveInterval =>
      interval < minInterval ? minInterval : interval;

  @override
  String toString() => enabled
      ? 'NfcProbeConfig(every ${effectiveInterval.inMilliseconds} ms)'
      : 'NfcProbeConfig(off)';
}

/// Implemented by backends whose probe can be changed while running
/// (the Windows PC/SC backend).
abstract interface class ProbeConfigurable {
  void updateProbe(NfcProbeConfig config);
}

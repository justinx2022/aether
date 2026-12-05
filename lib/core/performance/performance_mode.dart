import '../providers/device_info_provider.dart';

/// How the app sizes its buffers, caches and prefetch.
///
/// Netflix does not run one configuration everywhere. It measures the device,
/// picks a profile for it, and steps quality down when the device struggles
/// rather than stalling. [auto] does the first half from the detected tier;
/// [fixed] is for a device the viewer knows is fast and would rather not have
/// held back by a guess.
enum PerformanceMode {
  /// Size everything to the detected tier. The default.
  auto,

  /// Size everything as the top tier. A pin, not a measurement. It is not
  /// offered on a low-memory device, where the top tier would ask for more
  /// memory than the device has (see [effectiveTier]).
  fixed;

  /// Reads a stored name, falling back to [auto] for anything unknown so a
  /// value from another build can never leave the app in a state it cannot
  /// size.
  static PerformanceMode parse(String? stored) => PerformanceMode.values
      .firstWhere((m) => m.name == stored, orElse: () => PerformanceMode.auto);
}

/// The tier the rest of the app sizes itself by.
///
/// The one place that turns the detected tier and the viewer's mode into the
/// tier used everywhere: the player's buffer, the segment prefetcher, the
/// image cache and the settings rows. Routing every consumer through here is
/// what keeps the number on the settings screen and the number the player
/// uses the same number.
DeviceTier effectiveTier(DeviceTier detected, PerformanceMode mode) =>
    switch (mode) {
      PerformanceMode.auto => detected,
      // A low-memory device stays low whatever the viewer has pinned: the top
      // tier's buffers and caches do not fit in its memory, and a crash is the
      // one outcome a pin must never buy.
      PerformanceMode.fixed when detected == DeviceTier.low => DeviceTier.low,
      PerformanceMode.fixed => DeviceTier.high,
    };

/// Whether the viewer may pin the performance mode on this device.
bool fixedModeAllowed(DeviceTier detected) => detected != DeviceTier.low;

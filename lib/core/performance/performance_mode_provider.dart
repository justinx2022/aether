import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/device_info_provider.dart';
import '../storage/settings_repository.dart';
import 'performance_mode.dart';

const String _kPerformanceModeKey = 'performance_mode';

/// The viewer's chosen [PerformanceMode], persisted across launches.
final performanceModeProvider =
    NotifierProvider<PerformanceModeNotifier, PerformanceMode>(
      PerformanceModeNotifier.new,
    );

class PerformanceModeNotifier extends Notifier<PerformanceMode> {
  @override
  PerformanceMode build() => PerformanceMode.parse(
    ref
        .read(settingsRepositoryProvider)
        .getPlayerSetting<String>(_kPerformanceModeKey),
  );

  Future<void> set(PerformanceMode mode) async {
    state = mode;
    await ref
        .read(settingsRepositoryProvider)
        .setPlayerSetting(_kPerformanceModeKey, mode.name);
  }
}

/// The detected tier after the viewer's mode is applied. Loading until the
/// device profile resolves, then [DeviceTier.standard] - the same default the
/// consumers already use - so nothing sizes itself to a guess it does not have.
final effectiveDeviceTierProvider = Provider<DeviceTier>((ref) {
  final detected = ref.watch(deviceProfileProvider).asData?.value.tier;
  final mode = ref.watch(performanceModeProvider);
  return effectiveTier(detected ?? DeviceTier.standard, mode);
});

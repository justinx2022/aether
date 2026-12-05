import 'package:aether/core/performance/performance_mode.dart';
import 'package:aether/core/performance/performance_mode_provider.dart';

/// A performance mode pinned to [PerformanceMode.auto] for tests, so no test
/// reads the settings box. Riverpod 3 notifier providers cannot take an
/// `overrideWithValue`, so this stands in for one.
class AutoPerformanceMode extends PerformanceModeNotifier {
  @override
  PerformanceMode build() => PerformanceMode.auto;
}

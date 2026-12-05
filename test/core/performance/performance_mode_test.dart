import 'package:aether/core/performance/performance_mode.dart';
import 'package:aether/core/performance/image_cache_budget.dart';
import 'package:aether/core/providers/device_info_provider.dart';
import 'package:aether/core/services/segment_prefetch_manager.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('PerformanceMode.parse', () {
    test('reads a stored name', () {
      expect(PerformanceMode.parse('fixed'), PerformanceMode.fixed);
      expect(PerformanceMode.parse('auto'), PerformanceMode.auto);
    });

    test('an unknown or missing value falls back to auto', () {
      expect(PerformanceMode.parse(null), PerformanceMode.auto);
      expect(PerformanceMode.parse('turbo'), PerformanceMode.auto);
      expect(PerformanceMode.parse(''), PerformanceMode.auto);
    });
  });

  group('effectiveTier', () {
    test('auto keeps the detected tier for every device', () {
      for (final tier in DeviceTier.values) {
        expect(effectiveTier(tier, PerformanceMode.auto), tier);
      }
    });

    test('fixed pins a standard or high device to the top tier', () {
      for (final tier in [DeviceTier.standard, DeviceTier.high]) {
        expect(effectiveTier(tier, PerformanceMode.fixed), DeviceTier.high);
      }
    });
  });

  test('fixed never lifts a low-memory device', () {
    expect(effectiveTier(DeviceTier.low, PerformanceMode.fixed), DeviceTier.low);
    expect(fixedModeAllowed(DeviceTier.low), isFalse);
    expect(fixedModeAllowed(DeviceTier.standard), isTrue);
  });

  test('fixed mode sizes the image cache as a high tier device', () {
    final pinned = imageCacheBudgetFor(
      effectiveTier(DeviceTier.standard, PerformanceMode.fixed),
    );
    expect(pinned, imageCacheBudgetFor(DeviceTier.high));
  });

  test('fixed mode sizes the prefetcher as a high tier device', () {
    final prefetch = SegmentPrefetchManager.instance;
    prefetch.configureFor(effectiveTier(DeviceTier.standard, PerformanceMode.fixed));
    final pinnedAhead = prefetch.debugPrefetchAheadCount;
    prefetch.configureFor(DeviceTier.high);
    expect(pinnedAhead, prefetch.debugPrefetchAheadCount);
  });
}

import 'package:aether/core/performance/image_cache_budget.dart';
import 'package:aether/core/providers/device_info_provider.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a low-end TV box keeps far less decoded art than a desktop', () {
    final low = imageCacheBudgetFor(DeviceTier.low);
    final standard = imageCacheBudgetFor(DeviceTier.standard);
    final high = imageCacheBudgetFor(DeviceTier.high);
    expect(low.bytes, lessThan(standard.bytes));
    expect(standard.bytes, lessThan(high.bytes));
    // Under Flutter's 100 MB default on the constrained tiers.
    expect(standard.bytes, lessThan(100 << 20));
    expect(low.count, lessThan(standard.count));
  });
}

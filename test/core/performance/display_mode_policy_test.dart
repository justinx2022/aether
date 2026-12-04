import 'package:aether/core/performance/display_mode_policy.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a Google TV set counts as a television', () {
    expect(
      isTelevisionFeatureSet(['android.software.leanback', 'android.hardware.wifi']),
      isTrue,
    );
  });

  test('an uncertified box that only declares the television feature counts', () {
    expect(isTelevisionFeatureSet(['android.hardware.type.television']), isTrue);
  });

  test('a phone is not a television, so it still gets high refresh', () {
    expect(
      isTelevisionFeatureSet([
        'android.hardware.touchscreen',
        'android.hardware.telephony',
      ]),
      isFalse,
    );
  });
}

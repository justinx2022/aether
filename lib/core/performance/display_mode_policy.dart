import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_displaymode/flutter_displaymode.dart';

/// Whether Android's feature list describes a television.
///
/// Certified Android TV and Google TV sets declare leanback; uncertified AOSP
/// boxes often declare only the older television feature, so both count.
bool isTelevisionFeatureSet(Iterable<String> features) =>
    features.contains('android.software.leanback') ||
    features.contains('android.hardware.type.television');

/// Asks a phone or tablet for its panel's highest refresh rate; leaves a
/// television alone.
///
/// On a phone this is a cheap hint and the panel switches seamlessly. On a
/// television the same request is a full display-mode change: the set blanks
/// and resyncs, and the app's drawing surface is torn down and rebuilt while
/// the first screens are still being drawn. TVs choose their own mode, and the
/// player matches a film's frame rate itself when the user turns that on.
Future<void> requestHighRefreshRateUnlessTv() async {
  if (kIsWeb || !Platform.isAndroid) return;
  try {
    final info = await DeviceInfoPlugin().androidInfo;
    if (isTelevisionFeatureSet(info.systemFeatures)) return;
    await FlutterDisplayMode.setHighRefreshRate();
  } catch (e) {
    if (kDebugMode) debugPrint('High refresh rate not set: $e');
  }
}

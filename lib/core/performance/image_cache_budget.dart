import 'package:flutter/painting.dart';

import '../providers/device_info_provider.dart';

/// How much decoded artwork the app may keep, by device tier.
///
/// Flutter's default (100 MB, 1000 images) is sized for phones with memory to
/// spare. On a 1-2 GB television box that much decoded poster art competes
/// with the video player's own buffers, and the pressure shows up as hitching
/// while scrolling rows and as the system killing the app in the background.
({int bytes, int count}) imageCacheBudgetFor(DeviceTier tier) => switch (tier) {
  DeviceTier.low => (bytes: 48 << 20, count: 150),
  DeviceTier.standard => (bytes: 96 << 20, count: 300),
  DeviceTier.high => (bytes: 200 << 20, count: 1000),
};

/// Applies [imageCacheBudgetFor] to the app's image cache.
void applyImageCacheBudget(DeviceProfile profile) {
  final budget = imageCacheBudgetFor(profile.tier);
  final cache = PaintingBinding.instance.imageCache;
  cache.maximumSizeBytes = budget.bytes;
  cache.maximumSize = budget.count;
}

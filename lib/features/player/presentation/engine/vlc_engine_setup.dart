/// How the unified player builds its libVLC engine.
///
/// The instance options here are the ones the standalone VLC screen used
/// (see `vlc_player_screen.dart` for the long reasoning behind each), minus
/// what that screen did around them: the rendition ceiling now comes from a
/// [RenditionGovernor] and starts at the device cap.
library;

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:vlc_player/vlc_player.dart';

import '../../../../core/network/http_defaults.dart';
import '../../../settings/presentation/player_settings_provider.dart';
import '../../data/vlc_backend.dart';
import '../player_debug_flags.dart';
import '../vlc/vlc_subtitle_style.dart';

/// libVLC's output latency in milliseconds (`--network-caching`). Kept short:
/// a newly selected audio or subtitle track stays silent for this long.
const int kVlcNetworkCachingMs = 3000;

/// A [VlcBackend] with the player's instance options.
///
/// [adaptiveMaxHeight] is the starting ceiling for HLS/DASH renditions, and
/// [bufferMb] libVLC's read-ahead window. [isLive] tells the per-media
/// options which caching applies to the URL being opened.
VlcBackend createVlcBackend({
  required PlayerSettings settings,
  required int adaptiveMaxHeight,
  required int bufferMb,
  required bool Function(Uri uri) isLive,
  required int Function() currentMaxHeight,
}) {
  final controller = VlcPlayerController(
    autoPlay: true,
    // Four updates a second is plenty for a seek bar; unthrottled, every
    // native tick would rebuild the overlay.
    eventThrottleInterval: const Duration(milliseconds: 250),
    config: VlcPlayerConfig(
      network: VlcNetworkConfig(
        networkCaching: kVlcNetworkCachingMs,
        prefetchBufferKiB: bufferMb * 1024,
        userAgent: kDefaultBrowserUserAgent,
        // libVLC's rate estimator starts pessimistic and can sit on a low
        // rendition for a long stretch; pin the highest under the ceiling.
        adaptiveLogic: VlcAdaptiveLogic.highest,
        adaptiveMaxHeight: adaptiveMaxHeight,
      ),
      subtitleStyle: vlcSubtitleStyleFrom(settings),
      verbose: PlayerDiagnostics.verboseVlcLog,
      decoding: VlcDecodingConfig(
        hardwareAcceleration: settings.hardwareDecoding
            ? VlcHardwareAcceleration.automatic
            : VlcHardwareAcceleration.disabled,
      ),
    ),
    options: <String>[
      '--http-reconnect',
      '--no-video-title-show',
      if (settings.hardwareDecoding) ...[
        '--avcodec-hw=any',
        if (!kIsWeb && Platform.isWindows) '--directx-hw-yuv',
        '--drop-late-frames',
        '--skip-frames',
      ],
    ],
  );
  return VlcBackend(
    controller,
    mediaOptionsFor: (uri) => vlcMediaOptions(
      isLive: isLive(uri),
      maxHeight: currentMaxHeight(),
      instanceMaxHeight: adaptiveMaxHeight,
      windows: !kIsWeb && Platform.isWindows,
    ),
  );
}

/// Per-media options for one open.
///
/// The ceiling rides here only once it differs from the instance's, which
/// already carries the starting value.
@visibleForTesting
List<String> vlcMediaOptions({
  required bool isLive,
  required int maxHeight,
  required int instanceMaxHeight,
  required bool windows,
}) => <String>[
  if (isLive) ...[
    ':live-caching=$kVlcNetworkCachingMs',
    ':network-caching=$kVlcNetworkCachingMs',
  ] else ...[
    ':network-caching=${windows ? 800 : 1500}',
    ':http-caching=${windows ? 800 : 1500}',
  ],
  if (windows) ...[':avcodec-hw=any', ':directx-hw-yuv=1'],
  if (maxHeight != instanceMaxHeight) ':adaptive-maxheight=$maxHeight',
];

import 'dart:io';
import 'dart:ui' show Color;

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';

import '../../../../core/network/http_defaults.dart';
import '../../../../core/services/neural_media_enhancer.dart';
import '../../../settings/presentation/ai_settings_provider.dart';
import '../../../settings/presentation/player_settings_provider.dart';

/// Options every platform wants: fast start, aggressive readahead, and
/// reconnecting streams. Seconds, not microseconds: 500000 is rejected as out
/// of range for `demuxer-lavf-analyzeduration`, not read as 0.5 s.
const _network = <String, String>{
  'cache': 'yes',
  'cache-pause-wait': '2',
  'demuxer-lavf-probesize': '1048576',
  'demuxer-lavf-analyzeduration': '0.5',
  'hr-seek': 'yes',
  'hr-seek-framedrop': 'yes',
  'network-timeout': '10',
  'stream-lavf-o':
      'timeout=10000000,reconnect_streamed=1,reconnect_delay_max=2',
  'demuxer-lavf-o': 'allowed_extensions=ALL',
};

/// Android: MediaCodec hardware decoding, copied back for the GL renderer.
///
/// media_kit draws Android video with vo=gpu (OpenGL into a Flutter
/// texture). Plain 'mediacodec' only works with vo=mediacodec_embed; with
/// vo=gpu mpv cannot use it and falls back to software decoding - the
/// stutter TV boxes showed at 1080p and above. 'mediacodec-copy' is the
/// hardware path that works with vo=gpu (media_kit's own default, auto-safe,
/// resolves to it). The decoder actually used is logged at first frame.
const _android = <String, String>{
  'hwdec': 'mediacodec-copy',
  'scale': 'bilinear',
  'cscale': 'bilinear',
  'framedrop': 'yes',
};

/// Windows: `auto-copy` (d3d11va-copy) is the one decode path that is safe on
/// dual-GPU laptops (Ryzen APU + Radeon dGPU, Intel + AMD, NVIDIA Optimus)
/// because it never shares surfaces across adapters. Direct rendering is off
/// for the same reason, and the scalers are the cheap ones so integrated
/// GPUs keep up.
const _windows = <String, String>{
  'hwdec': 'auto-copy',
  'scale': 'bilinear',
  'dscale': 'bilinear',
  'cscale': 'bilinear',
  'correct-downscaling': 'no',
  'linear-downscaling': 'no',
  'sigmoid-upscaling': 'no',
  'tone-mapping': 'mobius',
  'tone-mapping-compute-peak': 'no',
  'vd-lavc-dr': 'no',
  'framedrop': 'vo',
  'video-sync': 'audio',
};

String mpvColor(Color color) =>
    '#${color.toARGB32().toRadixString(16).padLeft(8, '0')}';

/// Applies the viewer's subtitle appearance, in mpv's terms.
Future<void> applyMpvSubtitleStyle(
  NativePlayer native,
  PlayerSettings settings,
) async {
  final background = Color(settings.subtitleBackgroundColor)
      .withValues(alpha: settings.subtitleBackgroundOpacity.clamp(0.0, 1.0));
  final options = <String, String>{
    'sub-scale': (settings.subtitleSize / 22)
        .clamp(0.5, 3.0)
        .toStringAsFixed(2),
    'sub-color': mpvColor(Color(settings.subtitleColor)),
    'sub-back-color': mpvColor(background),
    'sub-border-size': '2.5',
    'sub-border-color': '#ff000000',
    'sub-shadow-offset': '1.0',
    'sub-shadow-color': '#80000000',
  };
  for (final e in options.entries) {
    await native.setProperty(e.key, e.value);
  }
}

/// Configures a freshly created player: platform decode path, the viewer's
/// buffer (`buffer`, in the three units mpv splits it into: the byte budget
/// and the read-ahead are whichever runs out first, so both come from one
/// choice), subtitle style and the optional AI enhancements.
Future<void> applyMpvTuning(
  Player player, {
  required PlayerSettings? settings,
  required ({int megabytes, int seconds}) buffer,
  required AiSettings? ai,
  required int cacheBehindBytes,
}) async {
  final native = player.platform;
  if (native is! NativePlayer) return;
  final options = <String, String>{
    if (!kIsWeb && Platform.isAndroid) ..._android,
    if (!kIsWeb && Platform.isWindows) ..._windows,
    if (!kIsWeb && (Platform.isAndroid || Platform.isWindows)) ..._network,
    if (settings?.hardwareDecoding == false) 'hwdec': 'no',
    // Hand Dolby/DTS to the TV or soundbar undecoded; only when asked for,
    // since a chain that cannot take it plays silence.
    if (!kIsWeb && Platform.isAndroid && settings?.audioPassthrough == true)
      'audio-spdif': 'ac3,eac3,dts,dts-hd,truehd',
    'demuxer-max-bytes': '${buffer.megabytes * 1024 * 1024}',
    'demuxer-max-back-bytes': '$cacheBehindBytes',
    'demuxer-readahead-secs': '${buffer.seconds}',
    'cache-secs': '${buffer.seconds}',
    'alang': 'eng,en,enUS,en-US',
    'audio-pitch-correction': 'yes',
    'user-agent': kDefaultBrowserUserAgent,
  };
  try {
    for (final e in options.entries) {
      await native.setProperty(e.key, e.value);
    }
    if (settings != null) await applyMpvSubtitleStyle(native, settings);
    if (ai != null && ai.aiEnabled) {
      final af = NeuralMediaEnhancer.buildAudioFilter(ai);
      if (af != null) await native.setProperty('af', af);
      for (final extra in [
        NeuralMediaEnhancer.buildToneMappingOptions(ai),
        NeuralMediaEnhancer.buildAntiBandingOptions(ai),
        NeuralMediaEnhancer.buildDemuxerTuningOptions(ai),
      ]) {
        for (final e in extra.entries) {
          await native.setProperty(e.key, e.value);
        }
      }
    }
  } catch (e) {
    if (kDebugMode) debugPrint('[MediaKit] Error configuring mpv properties: $e');
  }
}

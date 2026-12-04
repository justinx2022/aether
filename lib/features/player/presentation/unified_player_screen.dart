import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/domain/entity/multimedia_item.dart';
import '../../settings/presentation/player_settings_provider.dart';
import '../domain/engine_failover.dart';
import 'mediakit/mediakit_player_screen.dart';

/// Unified Player Abstraction
///
/// One player UI for both engines. The viewer's engine setting only picks
/// which engine the player starts on (libVLC where the plugin ships, media_kit
/// / libmpv everywhere); an engine hand-off - automatic on failover, or the
/// failed frame's "try the other engine" - swaps the engine inside the same
/// screen at the current position, so the layout never changes underneath
/// the viewer.
class UnifiedPlayerScreen extends ConsumerWidget {
  final MultimediaItem item;
  final String videoUrl;
  final Episode? episode;
  final List<StreamResult>? preloadedStreams;

  const UnifiedPlayerScreen({
    super.key,
    required this.item,
    required this.videoUrl,
    this.episode,
    this.preloadedStreams,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Only the first build counts: the player owns its engine once it has
    // started, so a later settings rebuild does not swap anything.
    final playerSettings = ref.watch(playerSettingsProvider).asData?.value;
    final useMediaKit = playerSettings?.useMediaKitOnWindows ?? true;
    final vlcHere = engineFailoverPlatformSupported(defaultTargetPlatform);
    return MediaKitPlayerScreen(
      item: item,
      videoUrl: videoUrl,
      episode: episode,
      preloadedStreams: preloadedStreams,
      initialEngine: !useMediaKit && vlcHere
          ? PlaybackEngine.vlc
          : PlaybackEngine.mediaKit,
    );
  }
}

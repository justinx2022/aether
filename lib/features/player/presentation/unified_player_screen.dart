import 'package:flutter/material.dart';

import '../../../core/domain/entity/multimedia_item.dart';
import 'mediakit/mediakit_player_screen.dart';

/// The player screen the rest of the app opens.
///
/// One engine plays everything: media_kit (libmpv), with hardware decoding
/// tuned per platform inside [MediaKitPlayerScreen]. This stays a separate
/// entry point so callers never name the engine.
class UnifiedPlayerScreen extends StatelessWidget {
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
  Widget build(BuildContext context) {
    return MediaKitPlayerScreen(
      item: item,
      videoUrl: videoUrl,
      episode: episode,
      preloadedStreams: preloadedStreams,
    );
  }
}

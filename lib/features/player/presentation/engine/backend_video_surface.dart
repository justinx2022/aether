/// The picture of whichever engine is playing.
///
/// The one engine-specific widget in the unified player: media_kit draws
/// through its [VideoController], libVLC through [VlcPlayer]. Everything
/// above it (controls, sheets, overlays) reads the [PlaybackBackend] only.
library;

import 'package:flutter/material.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:vlc_player/vlc_player.dart';

import '../../data/vlc_backend.dart';
import '../../domain/playback_backend.dart';

class BackendVideoSurface extends StatelessWidget {
  const BackendVideoSurface({
    super.key,
    required this.backend,
    required this.fit,
    this.videoController,
    this.engineSubtitlesVisible = true,
  });

  final PlaybackBackend backend;

  /// media_kit's controller; required when [backend] is the media_kit one.
  final VideoController? videoController;

  final BoxFit fit;

  /// Whether media_kit may draw mpv's own subtitle lines. libVLC draws its
  /// embedded subtitles into the picture and has no such switch.
  final bool engineSubtitlesVisible;

  static VlcVideoFit vlcFitFor(BoxFit fit) => switch (fit) {
    BoxFit.cover => VlcVideoFit.cover,
    BoxFit.fill => VlcVideoFit.fill,
    BoxFit.none => VlcVideoFit.none,
    _ => VlcVideoFit.contain,
  };

  @override
  Widget build(BuildContext context) {
    final b = backend;
    if (b is VlcBackend) {
      return VlcPlayer(
        // A new controller is a new engine: never reuse the old view's state.
        key: ObjectKey(b.controller),
        controller: b.controller,
        fit: vlcFitFor(fit),
      );
    }
    final controller = videoController;
    if (controller == null) return const ColoredBox(color: Colors.black);
    return Video(
      key: ObjectKey(controller),
      controller: controller,
      fit: fit,
      // media_kit's NoVideoControls is `const ... = null` with no type, so it
      // reads as dynamic and does not assign to the builder type.
      controls: null,
      subtitleViewConfiguration: SubtitleViewConfiguration(
        visible: engineSubtitlesVisible,
      ),
    );
  }
}

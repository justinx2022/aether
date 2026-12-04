/// libVLC's form of the shared subtitle style.
///
/// The app keeps one engine-neutral [SubtitleStyle] (see
/// `domain/subtitle_style.dart`) that media_kit, Aether's own subtitle
/// renderer and the settings preview all read. libVLC takes the same numbers
/// in its own type, and only when the player is created.
library;

import 'package:vlc_player/vlc_player.dart';

import '../../../settings/presentation/player_settings_provider.dart';
import '../../domain/subtitle_style.dart';

extension VlcSubtitleStyleOf on SubtitleStyle {
  VlcSubtitleStyle toVlc() => VlcSubtitleStyle(
    relativeFontSize: relativeFontSize,
    color: color,
    // Null, not a transparent colour, is how libVLC is told to draw no box.
    backgroundColor: backgroundColor,
    outlineColor: outlineColor,
    outlineThickness: outlineThickness,
  );
}

/// The libVLC subtitle style for the user's preferences.
VlcSubtitleStyle vlcSubtitleStyleFrom(PlayerSettings settings) =>
    subtitleStyleFrom(settings).toVlc();

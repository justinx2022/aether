/// The libVLC-typed pieces the shared player overlays deliberately leave out.
///
/// The overlays in `presentation/overlays/` are engine-neutral so media_kit and
/// VLC can both use them. Anything that names a `vlc_player` type lives here
/// instead, used only by the VLC screen and its panel.
library;

import 'package:flutter/foundation.dart';
import 'package:vlc_player/vlc_player.dart';

import '../../../../l10n/generated/app_localizations.dart';
import '../../domain/track_language.dart';
import '../../domain/subtitle_playback.dart';
import 'panel/player_panel.dart';

/// A libVLC controller as the subtitle overlay's clock.
class VlcSubtitlePlayback implements SubtitlePlayback {
  const VlcSubtitlePlayback(this.controller);

  final VlcPlayerController controller;

  @override
  Duration get position => controller.value.position;

  @override
  bool get isPlaying => controller.value.isPlaying;

  @override
  double get speed => controller.value.playbackSpeed;

  @override
  Duration get delay => controller.value.subtitleDelay;

  @override
  void addListener(VoidCallback listener) => controller.addListener(listener);

  @override
  void removeListener(VoidCallback listener) =>
      controller.removeListener(listener);
}

/// Which tabs the VLC panel shows for this data. The strip and the bottom-bar
/// buttons both read it, so a button can never open a tab that is not there.
extension VlcPanelTabs on PanelData {
  Set<PlayerPanelTab> get tabs => availablePanelTabs(
    sourceCount: sources.length,
    episodeCount: episodes.length,
    fileCount: files.length,
  );
}

/// A name for a track libVLC has not named.
///
/// libVLC hands back `Track 3` - or nothing at all - far more often than it
/// hands back `English (AC3 5.1)`. The language is the next best identity, and
/// it arrives on the description or on the media info entry beside it.
String trackLabel(
  VlcTrackDescription track,
  VlcMediaTrackInfo? info,
  AppLocalizations l10n,
) {
  final name = track.name.trim();
  if (name.isNotEmpty && !_isPlaceholderName(name)) return name;

  final language = _languageName(track.language ?? info?.language);
  if (language != null) return language;

  return name.isEmpty ? l10n.playerTrackNumber(track.id) : name;
}

/// The second line: codec, channels and bitrate, whichever of them exist.
String? trackDetail(VlcMediaTrackInfo? info) {
  if (info == null) return null;
  final parts = <String>[
    ?_codecName(info.codec),
    ?_channelName(info.channels),
    ?_bitrateName(info.bitrate),
  ];
  return parts.isEmpty ? null : parts.join(' · ');
}

bool _isPlaceholderName(String name) => RegExp(
  r'^(audio |subtitle |spu )?track\s*#?\d*$',
  caseSensitive: false,
).hasMatch(name);

String? _codecName(String? codec) {
  final value = codec?.trim();
  if (value == null || value.isEmpty) return null;
  return value.toUpperCase();
}

String? _channelName(int? channels) => switch (channels) {
  null || <= 0 => null,
  1 => 'Mono',
  2 => 'Stereo',
  6 => '5.1',
  8 => '7.1',
  final int other => '$other ch',
};

String? _bitrateName(int? bitrate) {
  // VLC reports 0 for "did not find out", which is not a bitrate.
  if (bitrate == null || bitrate < 1000) return null;
  return '${(bitrate / 1000).round()} kbps';
}

String? _languageName(String? language) {
  final value = language?.trim();
  if (value == null || value.isEmpty || value.toLowerCase() == 'und') {
    return null;
  }
  final mapped = languageNameForCode(value);
  if (mapped != null) return mapped;
  if (value.length > 3) return value;
  return value.toUpperCase();
}

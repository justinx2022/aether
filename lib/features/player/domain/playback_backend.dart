/// The one surface the player UI talks to, whatever engine plays underneath.
///
/// Why it exists: the VLC and media_kit screens each grew their own control
/// layer on their engine's types, so every feature was built twice and the
/// two drifted apart. The unified player UI is written against this
/// interface only; an engine is a [PlaybackBackend] implementation and
/// nothing above it imports `media_kit` or `vlc_player`.
///
/// Pure Dart on purpose (no engine or Flutter widget imports) so UI logic
/// built on it can be tested with a fake backend.
library;

import 'package:flutter/foundation.dart';

/// One selectable audio or subtitle track.
@immutable
class BackendTrack {
  const BackendTrack({required this.id, required this.label, this.language});

  /// Engine-specific id, opaque to the UI. Pass it back to
  /// [PlaybackBackend.setAudioTrack] / [PlaybackBackend.setSubtitleTrack].
  final String id;

  /// Best human-readable name the engine could give, never empty.
  final String label;

  /// ISO code or language name when the engine reports one.
  final String? language;

  @override
  bool operator ==(Object other) =>
      other is BackendTrack &&
      other.id == id &&
      other.label == label &&
      other.language == language;

  @override
  int get hashCode => Object.hash(id, label, language);

  @override
  String toString() => 'BackendTrack($id, $label, $language)';
}

/// An immutable picture of the player at one instant.
@immutable
class BackendSnapshot {
  const BackendSnapshot({
    this.isPlaying = false,
    this.isBuffering = false,
    this.isCompleted = false,
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.bufferedPosition = Duration.zero,
    this.volume = 100,
    this.rate = 1.0,
    this.audioTracks = const <BackendTrack>[],
    this.subtitleTracks = const <BackendTrack>[],
    this.activeAudioId,
    this.activeSubtitleId,
    this.videoWidth,
    this.videoHeight,
    this.error,
  });

  final bool isPlaying;

  /// The engine is waiting for data (initial load, or a stall).
  final bool isBuffering;

  /// Playback reached the end of the media.
  final bool isCompleted;

  final Duration position;

  /// [Duration.zero] while unknown.
  final Duration duration;

  /// How far data has been fetched ahead; always >= [position] once known.
  final Duration bufferedPosition;

  /// 0..100, where 100 is the source's own level.
  final double volume;

  /// 1.0 is normal speed.
  final double rate;

  /// Real tracks only: the engine's "auto" / "no" pseudo-entries are removed.
  final List<BackendTrack> audioTracks;
  final List<BackendTrack> subtitleTracks;

  /// The track being played, or null when the engine has not chosen one.
  final String? activeAudioId;

  /// The subtitle track being drawn, or null when subtitles are off.
  final String? activeSubtitleId;

  final int? videoWidth;
  final int? videoHeight;

  /// Last engine error, or null. Cleared when new media is opened.
  final String? error;

  /// True once the duration is known and positive.
  bool get hasDuration => duration > Duration.zero;

  /// True once a video frame size is known.
  bool get hasVideo => (videoWidth ?? 0) > 0 && (videoHeight ?? 0) > 0;

  /// Position as 0..1 of the duration, or 0 while the duration is unknown.
  double get progress {
    if (!hasDuration) return 0;
    final value = position.inMilliseconds / duration.inMilliseconds;
    return value.clamp(0.0, 1.0);
  }

  BackendSnapshot copyWith({
    bool? isPlaying,
    bool? isBuffering,
    bool? isCompleted,
    Duration? position,
    Duration? duration,
    Duration? bufferedPosition,
    double? volume,
    double? rate,
    List<BackendTrack>? audioTracks,
    List<BackendTrack>? subtitleTracks,
    String? activeAudioId,
    bool clearActiveAudio = false,
    String? activeSubtitleId,
    bool clearActiveSubtitle = false,
    int? videoWidth,
    int? videoHeight,
    String? error,
    bool clearError = false,
  }) {
    return BackendSnapshot(
      isPlaying: isPlaying ?? this.isPlaying,
      isBuffering: isBuffering ?? this.isBuffering,
      isCompleted: isCompleted ?? this.isCompleted,
      position: position ?? this.position,
      duration: duration ?? this.duration,
      bufferedPosition: bufferedPosition ?? this.bufferedPosition,
      volume: volume ?? this.volume,
      rate: rate ?? this.rate,
      audioTracks: audioTracks ?? this.audioTracks,
      subtitleTracks: subtitleTracks ?? this.subtitleTracks,
      activeAudioId: clearActiveAudio
          ? null
          : (activeAudioId ?? this.activeAudioId),
      activeSubtitleId: clearActiveSubtitle
          ? null
          : (activeSubtitleId ?? this.activeSubtitleId),
      videoWidth: videoWidth ?? this.videoWidth,
      videoHeight: videoHeight ?? this.videoHeight,
      error: clearError ? null : (error ?? this.error),
    );
  }
}

/// What the player UI may ask of an engine.
abstract class PlaybackBackend {
  /// The live state. Listeners fire on every change; read [snapshot.value]
  /// rather than caching it.
  ValueListenable<BackendSnapshot> get snapshot;

  /// Loads [url] and starts playing from [start]. Resets the snapshot's
  /// error and completed flags.
  Future<void> open(
    String url, {
    Map<String, String>? headers,
    Duration start = Duration.zero,
    bool autoPlay = true,
  });

  Future<void> play();
  Future<void> pause();
  Future<void> togglePlay();

  Future<void> seekTo(Duration position);

  /// 0..100.
  Future<void> setVolume(double volume);

  Future<void> setRate(double rate);

  Future<void> setAudioTrack(String id);

  /// Pass null to turn subtitles off.
  Future<void> setSubtitleTrack(String? id);

  /// Positive delays audio, negative plays it earlier.
  Future<void> setAudioDelay(Duration delay);

  /// Positive delays subtitles, negative shows them earlier.
  Future<void> setSubtitleDelay(Duration delay);

  Future<void> dispose();
}

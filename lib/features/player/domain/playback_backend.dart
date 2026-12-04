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

import 'engine_failover.dart';

/// One selectable audio or subtitle track.
@immutable
class BackendTrack {
  const BackendTrack({
    required this.id,
    required this.label,
    this.language,
    this.title,
    this.width,
    this.height,
    this.bitrate,
    this.fps,
    this.codec,
  });

  /// Engine-specific id, opaque to the UI. Pass it back to
  /// [PlaybackBackend.setAudioTrack] / [PlaybackBackend.setSubtitleTrack].
  final String id;

  /// Best human-readable name the engine could give, never empty.
  final String label;

  /// ISO code or language name when the engine reports one.
  final String? language;

  /// The engine's own title for the track, when it has one. [label] is built
  /// from it; kept separately for language matching.
  final String? title;

  /// Video renditions only: the frame size, bit rate (bits per second), frame
  /// rate and codec the engine reported. Null when unknown or not video.
  final int? width;
  final int? height;
  final int? bitrate;
  final double? fps;
  final String? codec;

  @override
  bool operator ==(Object other) =>
      other is BackendTrack &&
      other.id == id &&
      other.label == label &&
      other.language == language &&
      other.title == title &&
      other.width == width &&
      other.height == height &&
      other.bitrate == bitrate &&
      other.fps == fps &&
      other.codec == codec;

  @override
  int get hashCode =>
      Object.hash(id, label, language, title, width, height, bitrate, fps, codec);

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
    this.videoTracks = const <BackendTrack>[],
    this.activeAudioId,
    this.activeSubtitleId,
    this.activeVideoId,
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

  /// Selectable video renditions (HLS variants the engine demuxed itself).
  /// Empty when the engine picks the rendition on its own (libVLC's adaptive
  /// module) or the media has one picture.
  final List<BackendTrack> videoTracks;

  /// The track being played, or null when the engine has not chosen one.
  final String? activeAudioId;

  /// The subtitle track being drawn, or null when subtitles are off.
  final String? activeSubtitleId;

  /// The video rendition being shown, or null when the engine chooses.
  final String? activeVideoId;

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
    List<BackendTrack>? videoTracks,
    String? activeAudioId,
    bool clearActiveAudio = false,
    String? activeSubtitleId,
    bool clearActiveSubtitle = false,
    String? activeVideoId,
    bool clearActiveVideo = false,
    int? videoWidth,
    int? videoHeight,
    bool clearVideoSize = false,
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
      videoTracks: videoTracks ?? this.videoTracks,
      activeAudioId: clearActiveAudio
          ? null
          : (activeAudioId ?? this.activeAudioId),
      activeSubtitleId: clearActiveSubtitle
          ? null
          : (activeSubtitleId ?? this.activeSubtitleId),
      activeVideoId: clearActiveVideo
          ? null
          : (activeVideoId ?? this.activeVideoId),
      videoWidth: clearVideoSize ? null : (videoWidth ?? this.videoWidth),
      videoHeight: clearVideoSize ? null : (videoHeight ?? this.videoHeight),
      error: clearError ? null : (error ?? this.error),
    );
  }
}

/// What the player UI may ask of an engine.
abstract class PlaybackBackend {
  /// Which engine this is. The UI uses it for labels and for the hand-off
  /// target; behaviour differences belong behind the methods below.
  PlaybackEngine get engine;

  /// The live state. Listeners fire on every change; read [snapshot.value]
  /// rather than caching it.
  ValueListenable<BackendSnapshot> get snapshot;

  /// Every engine error as it is reported, repeats included. The snapshot's
  /// [BackendSnapshot.error] only holds the last one, and recovery counts
  /// repeats ("three unrecognised-format errors in a row").
  Stream<String> get errors;

  /// The engine's diagnostic lines, as `level|prefix|text`. Used to spot
  /// failure fingerprints (a broken fMP4 seek) and to explain a silent open.
  /// An engine with no log access never emits.
  Stream<String> get logs;

  /// Loads [url] and starts playing from [start]. Resets the snapshot's
  /// error and completed flags and clears the video size, so the first size
  /// that arrives afterwards belongs to this media.
  Future<void> open(
    String url, {
    Map<String, String>? headers,
    Duration start = Duration.zero,
    bool autoPlay = true,
  });

  /// Unloads the media; the backend stays usable for another [open].
  Future<void> stop();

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

  /// Pass null to let the engine choose the rendition again.
  Future<void> setVideoTrack(String? id);

  /// Adds a subtitle file (local file URI or http URL) as a track and turns
  /// it on. Returns false when the engine refused it.
  Future<bool> addSubtitle(Uri uri, {String? title, String? language});

  /// Positive delays audio, negative plays it earlier.
  Future<void> setAudioDelay(Duration delay);

  /// Positive delays subtitles, negative shows them earlier.
  Future<void> setSubtitleDelay(Duration delay);

  Future<void> dispose();
}

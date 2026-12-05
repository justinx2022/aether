/// [PlaybackBackend] over a media_kit [Player].
///
/// Wraps a player the caller already built, so the mpv tuning (hwdec, cache,
/// per-platform options) stays where it is and keeps working unchanged. This
/// class only translates: media_kit streams into one [BackendSnapshot], and
/// [PlaybackBackend] calls into media_kit calls.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';

import '../domain/engine_failover.dart';
import '../domain/playback_backend.dart';

class MediaKitBackend implements PlaybackBackend {
  MediaKitBackend(this.player) {
    _snapshot = ValueNotifier<BackendSnapshot>(_read());
    final s = player.stream;
    _subs.addAll(<StreamSubscription<Object?>>[
      s.playing.listen((v) => _update((c) => c.copyWith(isPlaying: v))),
      s.buffering.listen((v) => _update((c) => c.copyWith(isBuffering: v))),
      s.completed.listen((v) => _update((c) => c.copyWith(isCompleted: v))),
      s.position.listen((v) => _update((c) => c.copyWith(position: v))),
      s.duration.listen((v) => _update((c) => c.copyWith(duration: v))),
      s.buffer.listen((v) => _update((c) => c.copyWith(bufferedPosition: v))),
      s.volume.listen((v) => _update((c) => c.copyWith(volume: v))),
      s.rate.listen((v) => _update((c) => c.copyWith(rate: v))),
      s.tracks.listen((_) => _update(_withTracks)),
      s.track.listen((_) => _update(_withTracks)),
      // Video parameters rather than the width/height streams: libmpv resets
      // them to empty when a new file opens, and that reset has to reach the
      // snapshot as "no size" so a late size from the previous source cannot
      // pass for this one's.
      s.videoParams.listen((p) {
        final w = p.w ?? 0;
        final h = p.h ?? 0;
        _update(
          (c) => w > 0 && h > 0
              ? c.copyWith(videoWidth: w, videoHeight: h)
              : c.copyWith(clearVideoSize: true),
        );
      }),
      s.error.listen((v) {
        _errors.add(v);
        _update((c) => c.copyWith(error: v));
      }),
      s.log.listen((line) {
        final text = line.text.trim();
        if (text.isEmpty) return;
        _logs.add('${line.level}|${line.prefix}|$text');
      }),
    ]);
  }

  /// The wrapped player, for callers that still need engine-level access
  /// (the media_kit video widget, mpv properties).
  final Player player;

  late final ValueNotifier<BackendSnapshot> _snapshot;
  final StreamController<String> _errors = StreamController<String>.broadcast();
  final StreamController<String> _logs = StreamController<String>.broadcast();
  final List<StreamSubscription<Object?>> _subs =
      <StreamSubscription<Object?>>[];
  bool _disposed = false;

  @override
  PlaybackEngine get engine => PlaybackEngine.mediaKit;

  @override
  ValueListenable<BackendSnapshot> get snapshot => _snapshot;

  @override
  Stream<String> get errors => _errors.stream;

  @override
  Stream<String> get logs => _logs.stream;

  /// libmpv's property interface, or null on a platform media_kit runs
  /// without it (web).
  NativePlayer? get native =>
      player.platform is NativePlayer ? player.platform as NativePlayer : null;

  // ---- snapshot -----------------------------------------------------------

  BackendSnapshot _read() {
    final st = player.state;
    return _withTracks(
      BackendSnapshot(
        isPlaying: st.playing,
        isBuffering: st.buffering,
        isCompleted: st.completed,
        position: st.position,
        duration: st.duration,
        bufferedPosition: st.buffer,
        volume: st.volume,
        rate: st.rate,
        videoWidth: st.width,
        videoHeight: st.height,
      ),
    );
  }

  /// Track lists and the active ids, recomputed from the player's current
  /// state. media_kit lists "auto" and "no" as if they were tracks; the UI
  /// wants real ones only.
  BackendSnapshot _withTracks(BackendSnapshot current) {
    final tracks = player.state.tracks;
    final active = player.state.track;
    final audioId = _isReal(active.audio.id) ? active.audio.id : null;
    final subId = _isReal(active.subtitle.id) ? active.subtitle.id : null;
    final videoId = _isReal(active.video.id) ? active.video.id : null;
    return current.copyWith(
      audioTracks: <BackendTrack>[
        for (final t in tracks.audio)
          if (_isReal(t.id)) _track(t.id, t.title, t.language),
      ],
      subtitleTracks: <BackendTrack>[
        for (final t in tracks.subtitle)
          if (_isReal(t.id)) _track(t.id, t.title, t.language),
      ],
      videoTracks: <BackendTrack>[
        for (final t in tracks.video)
          if (_isReal(t.id))
            _track(
              t.id,
              t.title,
              t.language,
              width: t.w,
              height: t.h,
              bitrate: t.bitrate,
              fps: t.fps,
              codec: t.codec,
            ),
      ],
      activeAudioId: audioId,
      clearActiveAudio: audioId == null,
      activeSubtitleId: subId,
      clearActiveSubtitle: subId == null,
      activeVideoId: videoId,
      clearActiveVideo: videoId == null,
    );
  }

  static BackendTrack _track(
    String id,
    String? title,
    String? language, {
    int? width,
    int? height,
    int? bitrate,
    double? fps,
    String? codec,
  }) => BackendTrack(
    id: id,
    label: trackLabel(title, language, id),
    title: title,
    language: language,
    width: width,
    height: height,
    bitrate: bitrate,
    fps: fps,
    codec: codec,
  );

  static bool _isReal(String id) => id != 'auto' && id != 'no';

  void _update(BackendSnapshot Function(BackendSnapshot) change) {
    if (_disposed) return;
    final next = change(_snapshot.value);
    if (!identical(next, _snapshot.value)) _snapshot.value = next;
  }

  // ---- commands -----------------------------------------------------------

  @override
  Future<void> open(
    String url, {
    Map<String, String>? headers,
    Duration start = Duration.zero,
    bool autoPlay = true,
  }) async {
    _update(
      (c) => c.copyWith(
        isCompleted: false,
        clearError: true,
        clearVideoSize: true,
        position: start,
      ),
    );
    await player.open(
      Media(
        url,
        httpHeaders: headers,
        start: start > Duration.zero ? start : null,
      ),
      play: autoPlay,
    );
  }

  @override
  Future<void> stop() => player.stop();

  @override
  Future<void> play() => player.play();

  @override
  Future<void> pause() => player.pause();

  @override
  Future<void> togglePlay() => player.playOrPause();

  @override
  Future<void> seekTo(Duration position) => player.seek(position);

  @override
  Future<void> setVolume(double volume) =>
      player.setVolume(volume.clamp(0.0, 100.0).toDouble());

  @override
  Future<void> setRate(double rate) => player.setRate(rate);

  @override
  Future<void> setAudioTrack(String id) async {
    for (final t in player.state.tracks.audio) {
      if (t.id == id) {
        await player.setAudioTrack(t);
        return;
      }
    }
  }

  @override
  Future<void> setSubtitleTrack(String? id) async {
    if (id == null) {
      await player.setSubtitleTrack(SubtitleTrack.no());
      return;
    }
    for (final t in player.state.tracks.subtitle) {
      if (t.id == id) {
        await player.setSubtitleTrack(t);
        return;
      }
    }
  }

  /// Frames shown and frames the decoder could not finish in time, for the
  /// rendition governor. Only the decoder's own drops count: the video output
  /// also drops frames to hold display sync, and that is not a decoder that
  /// cannot keep up.
  Future<({bool available, int displayed, int lost})?> pictureCounters() async {
    final n = native;
    if (n == null) return null;
    try {
      final shown = int.tryParse(await n.getProperty('estimated-frame-number'));
      final dropped = int.tryParse(
        await n.getProperty('decoder-frame-drop-count'),
      );
      return (
        available: shown != null,
        displayed: shown ?? 0,
        lost: dropped ?? 0,
      );
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> setVideoTrack(String? id) async {
    if (id == null) {
      await player.setVideoTrack(VideoTrack.auto());
      return;
    }
    for (final t in player.state.tracks.video) {
      if (t.id == id) {
        await player.setVideoTrack(t);
        return;
      }
    }
  }

  @override
  Future<bool> addSubtitle(Uri uri, {String? title, String? language}) async {
    try {
      await player.setSubtitleTrack(
        SubtitleTrack.uri(uri.toString(), title: title, language: language),
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> setAudioDelay(Duration delay) async {
    await native?.setProperty('audio-delay', _seconds(delay));
  }

  @override
  Future<void> setSubtitleDelay(Duration delay) async {
    await native?.setProperty('sub-delay', _seconds(delay));
  }

  static String _seconds(Duration d) =>
      (d.inMicroseconds / Duration.microsecondsPerSecond).toStringAsFixed(3);

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    for (final sub in _subs) {
      await sub.cancel();
    }
    _subs.clear();
    await _errors.close();
    await _logs.close();
    _snapshot.dispose();
    await player.dispose();
  }
}

/// The best human-readable name for a track, never empty: the title, with
/// the language added when the title does not already say it.
String trackLabel(String? title, String? language, String id) {
  final t = title?.trim();
  final l = language?.trim();
  if (t != null && t.isNotEmpty && l != null && l.isNotEmpty) {
    return t.toLowerCase().contains(l.toLowerCase()) ? t : '$t ($l)';
  }
  if (t != null && t.isNotEmpty) return t;
  if (l != null && l.isNotEmpty) return l;
  return 'Track $id';
}

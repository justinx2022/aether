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
      s.width.listen((v) => _update((c) => c.copyWith(videoWidth: v))),
      s.height.listen((v) => _update((c) => c.copyWith(videoHeight: v))),
      s.error.listen((v) => _update((c) => c.copyWith(error: v))),
    ]);
  }

  /// The wrapped player, for callers that still need engine-level access
  /// (for example to build the media_kit video widget).
  final Player player;

  late final ValueNotifier<BackendSnapshot> _snapshot;
  final List<StreamSubscription<Object?>> _subs =
      <StreamSubscription<Object?>>[];
  bool _disposed = false;

  @override
  ValueListenable<BackendSnapshot> get snapshot => _snapshot;

  NativePlayer? get _native =>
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

  /// Audio and subtitle lists and the active ids, recomputed from the
  /// player's current state. media_kit lists "auto" and "no" as if they were
  /// tracks; the UI wants real ones only.
  BackendSnapshot _withTracks(BackendSnapshot current) {
    final tracks = player.state.tracks;
    final active = player.state.track;
    final audio = <BackendTrack>[
      for (final t in tracks.audio)
        if (_isReal(t.id)) BackendTrack(
          id: t.id,
          label: _label(t.title, t.language, t.id),
          language: t.language,
        ),
    ];
    final subtitle = <BackendTrack>[
      for (final t in tracks.subtitle)
        if (_isReal(t.id)) BackendTrack(
          id: t.id,
          label: _label(t.title, t.language, t.id),
          language: t.language,
        ),
    ];
    final audioId = _isReal(active.audio.id) ? active.audio.id : null;
    final subId = _isReal(active.subtitle.id) ? active.subtitle.id : null;
    return current.copyWith(
      audioTracks: audio,
      subtitleTracks: subtitle,
      activeAudioId: audioId,
      clearActiveAudio: audioId == null,
      activeSubtitleId: subId,
      clearActiveSubtitle: subId == null,
    );
  }

  static bool _isReal(String id) => id != 'auto' && id != 'no';

  static String _label(String? title, String? language, String id) {
    final t = title?.trim();
    final l = language?.trim();
    if (t != null && t.isNotEmpty && l != null && l.isNotEmpty) {
      return t.toLowerCase().contains(l.toLowerCase()) ? t : '$t ($l)';
    }
    if (t != null && t.isNotEmpty) return t;
    if (l != null && l.isNotEmpty) return l;
    return 'Track $id';
  }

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
        position: start,
      ),
    );
    await player.open(
      Media(url, httpHeaders: headers, start: start),
      play: autoPlay,
    );
  }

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

  @override
  Future<void> setAudioDelay(Duration delay) async {
    await _native?.setProperty('audio-delay', _seconds(delay));
  }

  @override
  Future<void> setSubtitleDelay(Duration delay) async {
    await _native?.setProperty('sub-delay', _seconds(delay));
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
    _snapshot.dispose();
    await player.dispose();
  }
}

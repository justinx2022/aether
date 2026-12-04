/// [PlaybackBackend] over a libVLC [VlcPlayerController].
///
/// Like [MediaKitBackend], this wraps a controller the caller built, so the
/// libVLC instance options (network caching, adaptive ceiling, subtitle
/// style, decoder) are chosen where the device is known. This class only
/// translates: [VlcPlayerValue] into [BackendSnapshot], and
/// [PlaybackBackend] calls into controller calls.
///
/// Two translations are not one-to-one and matter to the player's recovery
/// logic:
///  * [BackendSnapshot.isPlaying] is the play *intent*, as libmpv reports it
///    (`pause=false`): true while opening and buffering too. libVLC reports a
///    stall as "buffering, not playing", and the screen's stall watchdog only
///    fires on "buffering while meant to be playing".
///  * libVLC has no buffered-ahead figure, so [BackendSnapshot.bufferedPosition]
///    follows the position.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:vlc_player/vlc_player.dart';

import '../domain/engine_failover.dart';
import '../domain/playback_backend.dart';
import 'media_kit_backend.dart' show trackLabel;

class VlcBackend implements PlaybackBackend {
  VlcBackend(
    this.controller, {
    List<String> Function(Uri uri)? mediaOptionsFor,
  }) : _mediaOptionsFor = mediaOptionsFor {
    _snapshot = ValueNotifier<BackendSnapshot>(_translate(controller.value));
    _last = controller.value;
    controller.addListener(_onValue);
  }

  /// The wrapped controller, for the video surface ([VlcPlayer]).
  final VlcPlayerController controller;

  /// Per-media libVLC options (`:network-caching=…`) for the URL being
  /// opened. Null means none.
  final List<String> Function(Uri uri)? _mediaOptionsFor;

  late final ValueNotifier<BackendSnapshot> _snapshot;
  final StreamController<String> _errors = StreamController<String>.broadcast();
  late VlcPlayerValue _last;
  int _trackFetch = 0;
  bool _disposed = false;

  @override
  PlaybackEngine get engine => PlaybackEngine.vlc;

  @override
  ValueListenable<BackendSnapshot> get snapshot => _snapshot;

  @override
  Stream<String> get errors => _errors.stream;

  /// libVLC's log is not exposed by the plugin, so nothing is ever emitted.
  @override
  Stream<String> get logs => const Stream<String>.empty();

  // ---- snapshot -----------------------------------------------------------

  static bool _meantToPlay(VlcPlaybackState state) => switch (state) {
    VlcPlaybackState.opening ||
    VlcPlaybackState.buffering ||
    VlcPlaybackState.playing => true,
    VlcPlaybackState.idle ||
    VlcPlaybackState.paused ||
    VlcPlaybackState.stopped ||
    VlcPlaybackState.ended ||
    VlcPlaybackState.error => false,
  };

  BackendSnapshot _translate(VlcPlayerValue v, [BackendSnapshot? base]) {
    final size = v.displayVideoSize;
    final w = size?.width.round() ?? 0;
    final h = size?.height.round() ?? 0;
    final audioId = v.activeAudioTrackId?.toString();
    final subId = v.activeSubtitleTrackId?.toString();
    return (base ?? const BackendSnapshot()).copyWith(
      isPlaying: _meantToPlay(v.state),
      isBuffering:
          v.state == VlcPlaybackState.opening ||
          v.state == VlcPlaybackState.buffering ||
          v.isStalled,
      isCompleted: v.state == VlcPlaybackState.ended,
      position: v.position,
      duration: v.duration,
      bufferedPosition: v.position,
      volume: v.volume.toDouble(),
      rate: v.playbackSpeed,
      activeAudioId: audioId,
      clearActiveAudio: audioId == null,
      activeSubtitleId: subId,
      clearActiveSubtitle: subId == null,
      videoWidth: w > 0 ? w : null,
      videoHeight: h > 0 ? h : null,
      clearVideoSize: w <= 0 || h <= 0,
      error: v.errorDescription,
    );
  }

  void _onValue() {
    if (_disposed) return;
    final v = controller.value;
    final previous = _last;
    _last = v;
    _snapshot.value = _translate(v, _snapshot.value);
    final message = v.errorDescription;
    final newError =
        (v.hasError && !previous.hasError) ||
        (message != null && message != previous.errorDescription);
    if (newError) {
      _errors.add(message ?? 'VLC playback error');
    }
    if (v.trackRevision != previous.trackRevision ||
        (v.isReady && !previous.isReady)) {
      unawaited(_refreshTracks());
    }
  }

  /// Re-reads the track lists. libVLC answers them by call rather than in the
  /// snapshot; the revision tells us when they changed. libVLC's "Disable"
  /// pseudo-track (id -1) is not a track.
  Future<void> _refreshTracks() async {
    final fetch = ++_trackFetch;
    try {
      final audio = await controller.getAudioTracks();
      final subtitle = await controller.getSubtitleTracks();
      if (_disposed || fetch != _trackFetch) return;
      _snapshot.value = _snapshot.value.copyWith(
        audioTracks: <BackendTrack>[
          for (final t in audio)
            if (t.id >= 0) _track(t),
        ],
        subtitleTracks: <BackendTrack>[
          for (final t in subtitle)
            if (t.id >= 0) _track(t),
        ],
      );
    } catch (_) {
      // A controller torn down mid-call; the next revision retries.
    }
  }

  static BackendTrack _track(VlcTrackDescription t) => BackendTrack(
    id: t.id.toString(),
    label: trackLabel(t.name, t.language, t.id.toString()),
    title: t.name,
    language: t.language,
  );

  // ---- commands -----------------------------------------------------------

  @override
  Future<void> open(
    String url, {
    Map<String, String>? headers,
    Duration start = Duration.zero,
    bool autoPlay = true,
  }) async {
    final uri = Uri.parse(url);
    _snapshot.value = _snapshot.value.copyWith(
      isCompleted: false,
      clearError: true,
      clearVideoSize: true,
      position: start,
      audioTracks: const <BackendTrack>[],
      subtitleTracks: const <BackendTrack>[],
    );
    await controller.setMedia(
      VlcMediaSource(
        uri: uri,
        httpHeaders: headers ?? const <String, String>{},
        startPosition: start,
        mediaOptions: _mediaOptionsFor?.call(uri) ?? const <String>[],
      ),
      autoPlay: autoPlay,
    );
  }

  @override
  Future<void> stop() => controller.stop();

  @override
  Future<void> play() => controller.play();

  @override
  Future<void> pause() => controller.pause();

  @override
  Future<void> togglePlay() =>
      _meantToPlay(controller.value.state) ? pause() : play();

  @override
  Future<void> seekTo(Duration position) => controller.seekTo(position);

  @override
  Future<void> setVolume(double volume) =>
      controller.setVolume(volume.clamp(0.0, 100.0).round());

  @override
  Future<void> setRate(double rate) => controller.setPlaybackSpeed(rate);

  @override
  Future<void> setAudioTrack(String id) async {
    final value = int.tryParse(id);
    if (value != null) await controller.setAudioTrack(value);
  }

  @override
  Future<void> setSubtitleTrack(String? id) async {
    final value = id == null ? null : int.tryParse(id);
    if (value == null || value < 0) {
      await controller.disableSubtitle();
      return;
    }
    await controller.setSubtitleTrack(value);
  }

  /// libVLC's adaptive module chooses the rendition itself (bounded by
  /// `--adaptive-maxheight`); there is no per-variant track to pick.
  @override
  Future<void> setVideoTrack(String? id) async {}

  @override
  Future<bool> addSubtitle(Uri uri, {String? title, String? language}) async {
    try {
      await controller.addSubtitle(uri);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// libVLC's cumulative picture counters for the open media: pictures shown
  /// and pictures thrown away late. Null when the engine would not answer.
  /// `available` false means libVLC has no numbers; zeroes then mean nothing.
  Future<({bool available, int displayed, int lost})?> pictureCounters() async {
    try {
      final stats = await controller.getMediaStats();
      return (
        available: stats.isAvailable,
        displayed: stats.displayedPictures,
        lost: stats.lostPictures,
      );
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> setAudioDelay(Duration delay) => controller.setAudioDelay(delay);

  @override
  Future<void> setSubtitleDelay(Duration delay) =>
      controller.setSubtitleDelay(delay);

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    controller.removeListener(_onValue);
    await _errors.close();
    _snapshot.dispose();
    controller.dispose();
  }
}

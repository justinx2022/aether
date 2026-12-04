/// Turns a [PlaybackBackend]'s snapshot into per-field events, and moves to
/// a new backend on an engine hand-off.
///
/// The player's recovery logic was written against media_kit's one-stream-
/// per-field shape (position, duration, playing, buffering, completed...).
/// This keeps that shape for any engine: on each snapshot change it calls the
/// handler of every field that moved. [attach] to another backend is the
/// engine swap: the outgoing engine is silenced first, and the incoming one's
/// current state becomes the baseline, so the swap itself fires nothing.
///
/// Pure Dart, so the swap can be tested with a fake backend.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import 'playback_backend.dart';

class BackendWatcher {
  BackendWatcher({
    this.onPosition,
    this.onDuration,
    this.onVideoSize,
    this.onBuffer,
    this.onPlaying,
    this.onTracks,
    this.onActiveTracks,
    this.onBuffering,
    this.onCompleted,
    this.onError,
    this.onLog,
    this.onAny,
  });

  final ValueChanged<Duration>? onPosition;
  final ValueChanged<Duration>? onDuration;

  /// The picture size changed (to empty when the engine resets for new
  /// media); receives the whole snapshot.
  final ValueChanged<BackendSnapshot>? onVideoSize;
  final ValueChanged<Duration>? onBuffer;
  final ValueChanged<bool>? onPlaying;

  /// Any of the audio, subtitle or video track lists changed.
  final ValueChanged<BackendSnapshot>? onTracks;

  /// The active audio, subtitle or video track changed (or the video list,
  /// which the active video track is looked up in).
  final ValueChanged<BackendSnapshot>? onActiveTracks;
  final ValueChanged<bool>? onBuffering;
  final ValueChanged<bool>? onCompleted;

  /// Every engine error, repeats included ([PlaybackBackend.errors]).
  final ValueChanged<String>? onError;

  /// Every engine log line ([PlaybackBackend.logs]).
  final ValueChanged<String>? onLog;

  /// After the per-field handlers, for each snapshot change.
  final ValueChanged<BackendSnapshot>? onAny;

  PlaybackBackend? _backend;
  BackendSnapshot _last = const BackendSnapshot();
  final List<StreamSubscription<String>> _subs =
      <StreamSubscription<String>>[];

  /// The backend events come from, or null when detached.
  PlaybackBackend? get backend => _backend;

  /// Starts following [backend], dropping whatever was followed before.
  void attach(PlaybackBackend backend) {
    detach();
    _backend = backend;
    _last = backend.snapshot.value;
    backend.snapshot.addListener(_onSnapshot);
    _subs
      ..add(backend.errors.listen((e) => onError?.call(e)))
      ..add(backend.logs.listen((l) => onLog?.call(l)));
  }

  /// Stops following the current backend. Nothing it emits afterwards
  /// reaches a handler.
  void detach() {
    final b = _backend;
    _backend = null;
    if (b == null) return;
    try {
      b.snapshot.removeListener(_onSnapshot);
    } catch (_) {
      // Already disposed: it can no longer notify anyway.
    }
    for (final sub in _subs) {
      unawaited(sub.cancel());
    }
    _subs.clear();
  }

  void _onSnapshot() {
    final b = _backend;
    if (b == null) return;
    final prev = _last;
    final s = b.snapshot.value;
    _last = s;
    if (s.position != prev.position) onPosition?.call(s.position);
    if (s.duration != prev.duration) onDuration?.call(s.duration);
    if (s.videoWidth != prev.videoWidth || s.videoHeight != prev.videoHeight) {
      onVideoSize?.call(s);
    }
    if (s.bufferedPosition != prev.bufferedPosition) {
      onBuffer?.call(s.bufferedPosition);
    }
    if (s.isPlaying != prev.isPlaying) onPlaying?.call(s.isPlaying);
    final videoListChanged = !listEquals(s.videoTracks, prev.videoTracks);
    if (videoListChanged ||
        !listEquals(s.audioTracks, prev.audioTracks) ||
        !listEquals(s.subtitleTracks, prev.subtitleTracks)) {
      onTracks?.call(s);
    }
    if (videoListChanged ||
        s.activeSubtitleId != prev.activeSubtitleId ||
        s.activeAudioId != prev.activeAudioId ||
        s.activeVideoId != prev.activeVideoId) {
      onActiveTracks?.call(s);
    }
    if (s.isBuffering != prev.isBuffering) onBuffering?.call(s.isBuffering);
    if (s.isCompleted != prev.isCompleted) onCompleted?.call(s.isCompleted);
    onAny?.call(s);
  }
}

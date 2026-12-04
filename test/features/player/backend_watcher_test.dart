import 'dart:async';

import 'package:aether/features/player/domain/backend_watcher.dart';
import 'package:aether/features/player/domain/engine_failover.dart';
import 'package:aether/features/player/domain/playback_backend.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

/// A backend whose state the test writes directly.
class FakeBackend implements PlaybackBackend {
  FakeBackend(this.engine, [BackendSnapshot initial = const BackendSnapshot()])
    : _snapshot = ValueNotifier<BackendSnapshot>(initial);

  @override
  final PlaybackEngine engine;
  final ValueNotifier<BackendSnapshot> _snapshot;
  final StreamController<String> _errors = StreamController<String>.broadcast(
    sync: true,
  );
  final StreamController<String> _logs = StreamController<String>.broadcast(
    sync: true,
  );
  final List<String> calls = <String>[];

  void set(BackendSnapshot Function(BackendSnapshot) change) =>
      _snapshot.value = change(_snapshot.value);
  void error(String e) => _errors.add(e);
  void log(String l) => _logs.add(l);

  @override
  ValueListenable<BackendSnapshot> get snapshot => _snapshot;
  @override
  Stream<String> get errors => _errors.stream;
  @override
  Stream<String> get logs => _logs.stream;

  @override
  Future<void> open(
    String url, {
    Map<String, String>? headers,
    Duration start = Duration.zero,
    bool autoPlay = true,
  }) async {
    calls.add('open $url @${start.inSeconds}');
    set(
      (c) => c.copyWith(
        position: start,
        isCompleted: false,
        clearError: true,
        clearVideoSize: true,
      ),
    );
  }

  @override
  Future<void> stop() async => calls.add('stop');
  @override
  Future<void> play() async => calls.add('play');
  @override
  Future<void> pause() async => calls.add('pause');
  @override
  Future<void> togglePlay() async => calls.add('toggle');
  @override
  Future<void> seekTo(Duration position) async => calls.add('seek');
  @override
  Future<void> setVolume(double volume) async => calls.add('volume $volume');
  @override
  Future<void> setRate(double rate) async => calls.add('rate $rate');
  @override
  Future<void> setAudioTrack(String id) async => calls.add('audio $id');
  @override
  Future<void> setSubtitleTrack(String? id) async => calls.add('sub $id');
  @override
  Future<void> setVideoTrack(String? id) async => calls.add('video $id');
  @override
  Future<bool> addSubtitle(Uri uri, {String? title, String? language}) async {
    calls.add('addSubtitle $uri');
    return true;
  }

  @override
  Future<void> setAudioDelay(Duration delay) async {}
  @override
  Future<void> setSubtitleDelay(Duration delay) async {}

  @override
  Future<void> dispose() async {
    await _errors.close();
    await _logs.close();
    _snapshot.dispose();
  }
}

void main() {
  late List<String> events;
  late BackendWatcher watcher;

  setUp(() {
    events = <String>[];
    watcher = BackendWatcher(
      onPosition: (p) => events.add('position ${p.inSeconds}'),
      onDuration: (d) => events.add('duration ${d.inSeconds}'),
      onVideoSize: (s) =>
          events.add('size ${s.videoWidth ?? 0}x${s.videoHeight ?? 0}'),
      onPlaying: (v) => events.add('playing $v'),
      onTracks: (s) => events.add('tracks ${s.audioTracks.length}'),
      onActiveTracks: (s) => events.add('active ${s.activeSubtitleId}'),
      onBuffering: (v) => events.add('buffering $v'),
      onCompleted: (v) => events.add('completed $v'),
      onError: (e) => events.add('error $e'),
      onLog: (l) => events.add('log $l'),
    );
  });

  tearDown(() => watcher.detach());

  test('only the fields that changed are dispatched', () {
    final mpv = FakeBackend(PlaybackEngine.mediaKit);
    watcher.attach(mpv);
    mpv.set(
      (c) => c.copyWith(position: const Duration(seconds: 5), isPlaying: true),
    );
    expect(events, <String>['position 5', 'playing true']);
    events.clear();
    // A new object with the same values is no change at all.
    mpv.set((c) => c.copyWith());
    expect(events, isEmpty);
  });

  test('repeated errors are all delivered; the snapshot would dedupe them', () {
    final mpv = FakeBackend(PlaybackEngine.mediaKit);
    watcher.attach(mpv);
    mpv.error('Failed to recognize file format');
    mpv.error('Failed to recognize file format');
    mpv.log('warn|ffmpeg|Invalid NAL unit size');
    expect(events, <String>[
      'error Failed to recognize file format',
      'error Failed to recognize file format',
      'log warn|ffmpeg|Invalid NAL unit size',
    ]);
  });

  group('engine swap', () {
    test('the outgoing engine is silenced the moment the new one attaches', () {
      final mpv = FakeBackend(PlaybackEngine.mediaKit);
      final vlc = FakeBackend(PlaybackEngine.vlc);
      watcher.attach(mpv);
      watcher.attach(vlc);
      expect(watcher.backend, same(vlc));

      // The dying mpv reports what a dead source looks like: an error, an
      // end, a reset picture. None of it may reach the recovery handlers,
      // or the new engine would be failed over for the old one's death.
      mpv.set((c) => c.copyWith(isCompleted: true, clearVideoSize: true));
      mpv.error('Failed to open');
      mpv.log('warn|ffmpeg|Invalid NAL unit size');
      expect(events, isEmpty);

      vlc.set((c) => c.copyWith(position: const Duration(seconds: 61)));
      expect(events, <String>['position 61']);
    });

    test('the swap itself fires nothing: the new state is the baseline', () {
      final mpv = FakeBackend(
        PlaybackEngine.mediaKit,
        const BackendSnapshot(
          position: Duration(seconds: 600),
          duration: Duration(seconds: 2400),
          isPlaying: true,
          videoWidth: 1920,
          videoHeight: 1080,
        ),
      );
      final vlc = FakeBackend(PlaybackEngine.vlc);
      watcher.attach(mpv);
      watcher.attach(vlc);
      // Position 600 -> 0 and playing true -> false across engines are not
      // a seek or a pause: dispatching them would arm the seek-stall check
      // and the paused-startup logic for nothing.
      expect(events, isEmpty);
    });

    test('the incoming engine resumes where the outgoing one was', () async {
      final mpv = FakeBackend(
        PlaybackEngine.mediaKit,
        const BackendSnapshot(position: Duration(seconds: 754)),
      );
      final vlc = FakeBackend(PlaybackEngine.vlc);
      watcher.attach(mpv);

      // What the screen's _switchEngine does, in order.
      final resumeAt = mpv.snapshot.value.position;
      watcher.attach(vlc);
      await mpv.dispose();
      await vlc.open('http://127.0.0.1/proxy/master.m3u8', start: resumeAt);

      expect(vlc.calls, <String>['open http://127.0.0.1/proxy/master.m3u8 @754']);
      expect(events, <String>['position 754']);
      events.clear();
      // The new engine's first picture is this media's, and is dispatched.
      vlc.set((c) => c.copyWith(videoWidth: 1920, videoHeight: 1080));
      expect(events, <String>['size 1920x1080']);
    });

    test('detach after the old backend was disposed does not throw', () async {
      final mpv = FakeBackend(PlaybackEngine.mediaKit);
      watcher.attach(mpv);
      await mpv.dispose();
      expect(watcher.detach, returnsNormally);
      expect(watcher.backend, isNull);
    });
  });
}

import 'package:aether/features/player/data/vlc_backend.dart';
import 'package:aether/features/player/domain/engine_failover.dart';
import 'package:aether/features/player/presentation/engine/vlc_engine_setup.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_vlc_engine.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeVlcEngine engine;

  setUp(() {
    engine = FakeVlcEngine()..install();
  });

  tearDown(() => engine.dispose());

  /// A backend on a controller attached to the fake engine. Disposed in the
  /// body, before the fake (see [FakeVlcEngine]).
  Future<VlcBackend> backend({List<String> Function(Uri)? options}) async {
    final controller = await engine.attach();
    return VlcBackend(controller, mediaOptionsFor: options);
  }

  test('reports itself as the VLC engine', () async {
    final b = await backend();
    expect(b.engine, PlaybackEngine.vlc);
    await engine.emit(<String, Object?>{'state': 'paused'});
    await b.dispose();
  });

  test('isPlaying is the play intent: true while buffering, as mpv reports',
      () async {
    final b = await backend();
    await engine.emit(<String, Object?>{'state': 'buffering'});
    expect(b.snapshot.value.isPlaying, isTrue);
    expect(b.snapshot.value.isBuffering, isTrue);

    await engine.emit(<String, Object?>{'state': 'paused'});
    expect(b.snapshot.value.isPlaying, isFalse);
    expect(b.snapshot.value.isBuffering, isFalse);
    await b.dispose();
  });

  test('position, duration and the ended state carry over', () async {
    final b = await backend();
    await engine.emit(<String, Object?>{
      'state': 'paused',
      'position': 61000,
      'duration': 2400000,
    });
    expect(b.snapshot.value.position, const Duration(seconds: 61));
    expect(b.snapshot.value.duration, const Duration(minutes: 40));
    // libVLC has no buffered-ahead figure; it follows the position.
    expect(b.snapshot.value.bufferedPosition, const Duration(seconds: 61));

    await engine.emit(<String, Object?>{'state': 'ended'});
    expect(b.snapshot.value.isCompleted, isTrue);
    await b.dispose();
  });

  test('track lists are re-read when the revision moves, "Disable" dropped',
      () async {
    final b = await backend();
    engine
      ..audio = <Map<String, Object?>>[
        <String, Object?>{'id': -1, 'name': 'Disable'},
        <String, Object?>{'id': 1, 'name': 'English', 'language': 'en'},
        <String, Object?>{'id': 2, 'name': 'Français', 'language': 'fr'},
      ]
      ..subtitle = <Map<String, Object?>>[
        <String, Object?>{'id': -1, 'name': 'Disable'},
        <String, Object?>{'id': 5, 'name': 'Track 1', 'language': 'en'},
      ]
      ..activeAudioId = 1;
    await engine.bumpTracks(<String, Object?>{'state': 'paused'});
    await pumpEventQueue();

    final s = b.snapshot.value;
    expect(s.audioTracks.map((t) => t.id), <String>['1', '2']);
    expect(s.audioTracks.first.label, 'English');
    expect(s.subtitleTracks.single.id, '5');
    expect(s.activeAudioId, '1');
    expect(s.activeSubtitleId, isNull);
    // libVLC chooses renditions itself; there are none to list.
    expect(s.videoTracks, isEmpty);
    await b.dispose();
  });

  test('track selection goes to the engine by numeric id; null turns off',
      () async {
    final b = await backend();
    engine.subtitle = <Map<String, Object?>>[
      <String, Object?>{'id': 5, 'name': 'English'},
    ];
    await engine.emit(<String, Object?>{'state': 'paused'});
    await b.setSubtitleTrack('5');
    await b.setSubtitleTrack(null);
    expect(engine.methods, containsAllInOrder(<String>[
      'setSubtitleTrack',
      'disableSubtitle',
    ]));
    expect(engine.callsTo('setSubtitleTrack').single.arguments,
        containsPair('id', 5));
    await b.dispose();
  });

  test('every new error is delivered on the errors stream', () async {
    final b = await backend();
    final errors = <String>[];
    final sub = b.errors.listen(errors.add);
    await engine.emit(<String, Object?>{
      'state': 'error',
      'errorDescription': 'VLC could not open the media.',
    });
    await pumpEventQueue();
    expect(errors, hasLength(1));
    expect(b.snapshot.value.error, isNotNull);
    await sub.cancel();
    await b.dispose();
  });

  test('open hands libVLC the start, headers and per-media options',
      () async {
    final b = await backend(
      options: (uri) => <String>[':network-caching=800', ':test=${uri.host}'],
    );
    await engine.emit(<String, Object?>{'state': 'paused'});
    await b.open(
      'http://127.0.0.1:8080/proxy/master.m3u8',
      headers: const <String, String>{'Referer': 'https://example.org'},
      start: const Duration(seconds: 754),
    );
    final call = engine.callsTo('setSource').last;
    final args = (call.arguments as Map).cast<String, Object?>();
    expect(args.toString(), contains('master.m3u8'));
    expect(args.toString(), contains(':network-caching=800'));
    expect(args.toString(), contains(':test=127.0.0.1'));
    expect(args.toString(), contains('754'));
    expect(b.snapshot.value.position, const Duration(seconds: 754));
    expect(b.snapshot.value.hasVideo, isFalse);
    await b.dispose();
  });

  group('vlcMediaOptions', () {
    test('the ceiling rides on the media only once it is lowered', () {
      final atCap = vlcMediaOptions(
        isLive: false,
        maxHeight: 1080,
        instanceMaxHeight: 1080,
        windows: true,
      );
      expect(atCap.any((o) => o.startsWith(':adaptive-maxheight')), isFalse);

      final lowered = vlcMediaOptions(
        isLive: false,
        maxHeight: 720,
        instanceMaxHeight: 1080,
        windows: true,
      );
      expect(lowered, contains(':adaptive-maxheight=720'));
    });

    test('live gets the live caching, VOD the short network caching', () {
      expect(
        vlcMediaOptions(
          isLive: true,
          maxHeight: 1080,
          instanceMaxHeight: 1080,
          windows: false,
        ),
        contains(':live-caching=$kVlcNetworkCachingMs'),
      );
      expect(
        vlcMediaOptions(
          isLive: false,
          maxHeight: 1080,
          instanceMaxHeight: 1080,
          windows: false,
        ),
        contains(':network-caching=1500'),
      );
    });
  });
}

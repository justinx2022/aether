import 'package:aether/features/player/domain/playback_backend.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('BackendSnapshot', () {
    test('progress is 0 while the duration is unknown', () {
      const s = BackendSnapshot(position: Duration(seconds: 30));
      expect(s.hasDuration, isFalse);
      expect(s.progress, 0);
    });

    test('progress is position over duration and clamps to 1', () {
      const half = BackendSnapshot(
        position: Duration(seconds: 30),
        duration: Duration(seconds: 60),
      );
      expect(half.progress, closeTo(0.5, 1e-9));

      const past = BackendSnapshot(
        position: Duration(seconds: 90),
        duration: Duration(seconds: 60),
      );
      expect(past.progress, 1);
    });

    test('hasVideo needs both dimensions', () {
      expect(const BackendSnapshot().hasVideo, isFalse);
      expect(const BackendSnapshot(videoWidth: 1920).hasVideo, isFalse);
      expect(
        const BackendSnapshot(videoWidth: 1920, videoHeight: 1080).hasVideo,
        isTrue,
      );
    });

    test('copyWith keeps untouched fields and can clear ids and error', () {
      const base = BackendSnapshot(
        activeAudioId: 'a1',
        activeSubtitleId: 's1',
        error: 'boom',
        volume: 40,
      );
      final changed = base.copyWith(isPlaying: true);
      expect(changed.isPlaying, isTrue);
      expect(changed.activeAudioId, 'a1');
      expect(changed.activeSubtitleId, 's1');
      expect(changed.error, 'boom');
      expect(changed.volume, 40);

      final cleared = base.copyWith(
        clearActiveAudio: true,
        clearActiveSubtitle: true,
        clearError: true,
      );
      expect(cleared.activeAudioId, isNull);
      expect(cleared.activeSubtitleId, isNull);
      expect(cleared.error, isNull);
    });
  });

  group('BackendTrack', () {
    test('compares by value', () {
      expect(
        const BackendTrack(id: '1', label: 'English', language: 'en'),
        const BackendTrack(id: '1', label: 'English', language: 'en'),
      );
      expect(
        const BackendTrack(id: '1', label: 'English'),
        isNot(const BackendTrack(id: '2', label: 'English')),
      );
    });
  });
}

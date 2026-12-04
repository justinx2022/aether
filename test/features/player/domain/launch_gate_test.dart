import 'package:aether/features/player/domain/launch_gate.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('LaunchGate', () {
    test('a second press while the first launch is pending is refused', () {
      var now = DateTime(2026, 12, 2, 18, 33, 36);
      final gate = LaunchGate(now: () => now);
      expect(gate.tryBegin(), isTrue);
      now = now.add(const Duration(milliseconds: 2400));
      expect(gate.tryBegin(), isFalse);
      gate.end();
      expect(gate.tryBegin(), isTrue);
    });

    test('no launch while a player is already on top', () {
      final gate = LaunchGate();
      expect(gate.tryBegin(playerOnTop: true), isFalse);
      expect(gate.tryBegin(), isTrue);
    });

    test('a launch that never reports back stops blocking after the hold', () {
      var now = DateTime(2026);
      final gate = LaunchGate(now: () => now);
      expect(gate.tryBegin(), isTrue);
      now = now.add(const Duration(seconds: 6));
      expect(gate.tryBegin(), isTrue);
    });
  });

  group('playbackCacheKey', () {
    test('JSON episode urls match regardless of key order and empty fields',
        () {
      const a =
          '{"imdbId":"tt5651844","tmdbId":67744,"type":"series","season":2,'
          '"episode":10,"title":"Travelers","epTitle":null}';
      const b =
          '{"type":"series","imdbId":"tt5651844","season":2,"episode":10,'
          '"tmdbId":67744,"title":"Travelers"}';
      expect(playbackCacheKey(a), playbackCacheKey(b));
    });

    test('different episodes keep different keys', () {
      const e10 = '{"imdbId":"tt1","season":2,"episode":10}';
      const e11 = '{"imdbId":"tt1","season":2,"episode":11}';
      expect(playbackCacheKey(e10), isNot(playbackCacheKey(e11)));
    });

    test('ordinary urls are used as they are', () {
      expect(playbackCacheKey(' https://x/y.m3u8 '), 'https://x/y.m3u8');
      expect(playbackCacheKey('{not json'), '{not json');
    });
  });
}

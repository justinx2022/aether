import 'package:aether/features/player/domain/startup_clock.dart';
import 'package:flutter_test/flutter_test.dart';

Duration _ms(int ms) => Duration(milliseconds: ms);

void main() {
  test('a picture that never advances never counts as started', () {
    // The stuck case: dimensions arrived, the clock sits at 0:00.
    final clock = StartupClock();
    for (var i = 0; i < 50; i++) {
      expect(clock.observe(Duration.zero), isFalse);
    }
  });

  test('steady playback counts once 1.5 s has played', () {
    final clock = StartupClock();
    var moving = false;
    for (var ms = 0; ms <= 1400; ms += 100) {
      moving = clock.observe(_ms(ms));
    }
    expect(moving, isFalse);
    expect(clock.observe(_ms(1500)), isTrue);
    expect(clock.isMoving, isTrue);
  });

  test('a resume seek is a jump, not playback', () {
    final clock = StartupClock();
    clock.observe(Duration.zero);
    expect(clock.observe(const Duration(minutes: 42)), isFalse);
    // Playing on from the resume point does count.
    for (var s = 1; s <= 2; s++) {
      clock.observe(const Duration(minutes: 42) + Duration(seconds: s));
    }
    expect(clock.isMoving, isTrue);
  });

  test('backward steps and repeats add nothing; reset starts over', () {
    final clock = StartupClock();
    clock.observe(_ms(1000));
    clock.observe(_ms(900));
    clock.observe(_ms(900));
    expect(clock.isMoving, isFalse);
    clock
      ..observe(_ms(1900))
      ..observe(_ms(2900));
    expect(clock.isMoving, isTrue);
    clock.reset();
    expect(clock.isMoving, isFalse);
    expect(clock.observe(_ms(5000)), isFalse);
  });

  test('image codecs are recognised, real video codecs are not', () {
    for (final c in ['png', 'PNG', 'mjpeg', 'gif', 'webp']) {
      expect(isImageCodec(c), isTrue, reason: c);
    }
    for (final c in ['h264', 'hevc', 'av1', 'vp9', null, '']) {
      expect(isImageCodec(c), isFalse, reason: '$c');
    }
  });

  group('isRealEnd', () {
    const hour = Duration(hours: 1);
    test('a source that never played has not finished', () {
      // The jump: a failed open reported "completed" 0.85 s in.
      expect(
        isRealEnd(played: false, position: Duration.zero, duration: hour),
        isFalse,
      );
      expect(
        isRealEnd(played: false, position: hour, duration: hour),
        isFalse,
      );
    });

    test('an unknown duration is never a real end', () {
      expect(
        isRealEnd(
          played: true,
          position: const Duration(minutes: 3),
          duration: Duration.zero,
        ),
        isFalse,
      );
    });

    test('stopping mid-episode is a failure, the last seconds are the end', () {
      expect(
        isRealEnd(
          played: true,
          position: const Duration(minutes: 20),
          duration: hour,
        ),
        isFalse,
      );
      expect(
        isRealEnd(
          played: true,
          position: hour - const Duration(seconds: 5),
          duration: hour,
        ),
        isTrue,
      );
      // Credits cut short: past 90 % counts.
      expect(
        isRealEnd(
          played: true,
          position: const Duration(minutes: 55),
          duration: hour,
        ),
        isTrue,
      );
    });
  });

  test('decoder glitches are told apart from open failures', () {
    expect(isDecodeGlitch('Error decoding audio.'), isTrue);
    expect(isDecodeGlitch('Error decoding video.'), isTrue);
    expect(isDecodeGlitch('Failed to recognize file format.'), isFalse);
    expect(isDecodeGlitch('Failed to open https://x/y.m3u8.'), isFalse);
  });

  test('only the broken fMP4 seek fingerprint counts, not a slow start', () {
    // Lines the engine logged after a resume on JC2's Nebula (2026-12-03).
    expect(isBrokenSeekSignature('Invalid NAL unit size (1730325627 > 91).'),
        isTrue);
    expect(
      isBrokenSeekSignature('missing picture in access unit with size 95'),
      isTrue,
    );
    // A healthy but slow start logs nothing of the kind.
    expect(isBrokenSeekSignature('Failed to create file cache.'), isFalse);
    expect(isBrokenSeekSignature('hr-seek, skipping to 300.000000'), isFalse);
  });
}

import 'package:flutter_test/flutter_test.dart';

import 'package:aether/features/player/domain/network_buffer.dart';

/// Torrent read-ahead split, restored after the engine-driven half of this
/// file went away with libVLC.
void main() {
  group('torrentReadAheadPercent', () {
    /// How much of a cache is left behind the playhead at this split.
    double behindMb(int cacheMb) =>
        cacheMb * (100 - torrentReadAheadPercent(cacheMb)) / 100;

    test('a quarter of the cache is held behind the playhead', () {
      for (final cacheMb in kNetworkBufferChoicesMb) {
        final behind = behindMb(cacheMb);
        expect(
          behind,
          greaterThan(0),
          reason: '$cacheMb MB kept nothing behind the read point',
        );
        // The split is a whole percent, so on the one cache large enough for
        // a single percent to overshoot the cap, one percent is the tightest
        // the window can be expressed and the cap gives.
        final cap = cacheMb ~/ 100 > kMaxTorrentBehindMb
            ? cacheMb / 100
            : kMaxTorrentBehindMb.toDouble();
        expect(
          behind,
          lessThanOrEqualTo(cap),
          reason: 'the behind window is capped; the rest is what plays',
        );
      }
    });

    test('and it is enough for the step the seek buttons take', () {
      // A ten second step at 1080p is roughly 10 MB - 8 Mbit/s is 1 MB/s. The
      // 95 % this replaced left about 3 MB behind a 64 MB cache, so every
      // back-step of any size re-fetched pieces the reader had just released.
      for (final cacheMb in kNetworkBufferChoicesMb) {
        expect(
          behindMb(cacheMb),
          greaterThanOrEqualTo(8),
          reason: '$cacheMb MB leaves too little behind for a 10 s step back',
        );
      }
    });

    test('the cap stops a large cache spending all of it on history', () {
      // 512 MB at a flat quarter would be 128 MB of data already watched.
      expect(behindMb(512), lessThanOrEqualTo(kMaxTorrentBehindMb.toDouble()));
      expect(
        torrentReadAheadPercent(512),
        greaterThan(torrentReadAheadPercent(128)),
        reason: 'a bigger cache spends proportionally more of it ahead',
      );
    });

    test('read-ahead never drops low enough to starve playback', () {
      for (final cacheMb in <int>[1, 8, 32, 64, 128, 256, 512, 2048]) {
        expect(torrentReadAheadPercent(cacheMb), inInclusiveRange(60, 99));
      }
    });

    test('a nonsense cache falls back rather than dividing by zero', () {
      expect(torrentReadAheadPercent(0), 95);
      expect(torrentReadAheadPercent(-1), 95);
    });
  });
}

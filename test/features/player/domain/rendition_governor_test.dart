import 'package:aether/core/providers/device_info_provider.dart';
import 'package:aether/features/player/domain/playback_recovery.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final t0 = DateTime(2026, 12, 3, 20);
  DateTime at(int seconds) => t0.add(Duration(seconds: seconds));

  group('RenditionGovernor', () {
    test('starts at the device cap', () {
      final g = RenditionGovernor(deviceCap: 1080);
      expect(g.cap, 1080);
    });

    test('a network stall never lowers the ceiling', () {
      final g = RenditionGovernor(deviceCap: 1080);
      for (var i = 0; i < 10; i++) {
        g.noteStall(at(i * 30));
        expect(g.onWindow(VideoHealth.ok, windowStartedAt: at(i * 30 + 12),
            at: at(i * 30 + 20)), isNull);
      }
      expect(g.cap, 1080);
    });

    test('dropped pictures right after a stall are the network, not the decoder',
        () {
      final g = RenditionGovernor(deviceCap: 1080);
      g.noteStall(at(100));
      // Windows opening inside the grace period: the rebuffer's late-frame
      // burst. Many of them, still no step down.
      for (var i = 0; i < 5; i++) {
        expect(
          g.onWindow(
            VideoHealth.overwhelmed,
            windowStartedAt: at(100 + i * 2),
            at: at(108 + i * 2),
          ),
          isNull,
        );
      }
      expect(g.cap, 1080);
    });

    test('sustained decoder lag away from stalls steps down one rung', () {
      final g = RenditionGovernor(deviceCap: 1080);
      expect(
        g.onWindow(VideoHealth.overwhelmed, windowStartedAt: at(0), at: at(8)),
        isNull,
      );
      expect(
        g.onWindow(VideoHealth.overwhelmed, windowStartedAt: at(8), at: at(16)),
        720,
      );
      expect(g.cap, 720);
    });

    test('one bad window between good ones costs nothing', () {
      final g = RenditionGovernor(deviceCap: 1080);
      g.onWindow(VideoHealth.overwhelmed, windowStartedAt: at(0), at: at(8));
      g.onWindow(VideoHealth.ok, windowStartedAt: at(8), at: at(16));
      expect(
        g.onWindow(VideoHealth.overwhelmed, windowStartedAt: at(16), at: at(24)),
        isNull,
      );
      expect(g.cap, 1080);
    });

    test('a stall clears strikes already counted', () {
      final g = RenditionGovernor(deviceCap: 1080);
      g.onWindow(VideoHealth.overwhelmed, windowStartedAt: at(0), at: at(8));
      g.noteStall(at(9));
      expect(g.strikes, 0);
    });

    test('never goes below the 720 floor, and reset returns to the cap', () {
      final g = RenditionGovernor(deviceCap: 1080, strikesToStepDown: 1);
      expect(
        g.onWindow(VideoHealth.overwhelmed, windowStartedAt: at(0), at: at(8)),
        720,
      );
      expect(
        g.onWindow(VideoHealth.overwhelmed, windowStartedAt: at(8), at: at(16)),
        isNull,
      );
      expect(g.cap, kMinRenditionHeight);
      g.reset();
      expect(g.cap, 1080);
    });
  });

  group('device cap', () {
    test('a capable Windows PC starts VLC at 1080p', () {
      // Windows renders through vmem, so libVLC decodes in software; the
      // software cap for a capable machine is still 1080p.
      final cap = adaptiveMaxHeightFor(
        tier: DeviceTier.high,
        panelHeightPx: 0,
        hardwareDecode: hardwareDecodeAvailable(
          platform: TargetPlatform.windows,
          preference: true,
        ),
      );
      expect(cap, 1080);
    });
  });
}

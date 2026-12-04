import 'package:aether/features/player/domain/frame_rate_match.dart';
import 'package:flutter_test/flutter_test.dart';

DisplayModeOption _m(int id, double hz, {int w = 1920, int h = 1080}) =>
    DisplayModeOption(id: id, width: w, height: h, refreshRate: hz);

void main() {
  final tv1080 = [_m(1, 60), _m(2, 50), _m(3, 24), _m(4, 30), _m(5, 59.94)];

  test('a film on a 60 Hz panel switches to 24 Hz', () {
    final pick = pickDisplayModeFor(
      fps: 23.976,
      current: tv1080.first,
      modes: tv1080,
    );
    expect(pick?.refreshRate, 24);
  });

  test('25 fps (PAL) picks 50 Hz; 29.97 stays at 60', () {
    expect(
      pickDisplayModeFor(fps: 25, current: tv1080.first, modes: tv1080)
          ?.refreshRate,
      50,
    );
    // 60 Hz is already a whole multiple of 29.97 (x2): smooth as it is, so no
    // switch and no resync blank.
    expect(
      pickDisplayModeFor(fps: 29.97, current: tv1080.first, modes: tv1080),
      isNull,
    );
  });

  test('already at the exact rate: no switch', () {
    expect(
      pickDisplayModeFor(fps: 24, current: _m(3, 24), modes: tv1080),
      isNull,
    );
  });

  test('never changes resolution to match a rate', () {
    final modes = [_m(1, 60), _m(9, 24, w: 3840, h: 2160)];
    expect(
      pickDisplayModeFor(fps: 23.976, current: modes.first, modes: modes),
      isNull,
    );
  });

  test('a panel with no fitting mode is left alone', () {
    final modes = [_m(1, 60), _m(2, 75)];
    expect(
      pickDisplayModeFor(fps: 23.976, current: modes.first, modes: modes),
      isNull,
    );
  });

  test('nonsense frame rates are ignored', () {
    expect(
      pickDisplayModeFor(fps: 0, current: tv1080.first, modes: tv1080),
      isNull,
    );
    expect(
      pickDisplayModeFor(
        fps: double.nan,
        current: tv1080.first,
        modes: tv1080,
      ),
      isNull,
    );
  });
}

import 'package:aether/core/logger/playback_trace.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a burst of identical warnings is written once plus a count', () {
    final lines = <String>[];
    final trace = PlaybackTrace(
      'mediakit',
      info: lines.add,
      warning: lines.add,
    );
    for (var i = 0; i < 300; i++) {
      trace.warn('engine-error', 'Error decoding audio.');
    }
    trace.lap('clock-moving');

    expect(lines, hasLength(3));
    expect(lines[0], contains('engine-error'));
    expect(lines[1], contains('engine-error repeated 299 more times'));
    expect(lines[2], contains('clock-moving'));
  });

  test('different warnings are all written', () {
    final lines = <String>[];
    final trace = PlaybackTrace('t', info: lines.add, warning: lines.add);
    trace
      ..warn('a', 'x')
      ..warn('a', 'y')
      ..warn('a', 'x');
    expect(lines, hasLength(3));
  });

  test('a quiet burst writes its count on its own', () async {
    final lines = <String>[];
    final trace = PlaybackTrace(
      't',
      info: lines.add,
      warning: lines.add,
      quiet: const Duration(milliseconds: 20),
    );
    trace
      ..warn('e')
      ..warn('e')
      ..warn('e');
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(lines.last, contains('repeated 2 more times'));
  });
}

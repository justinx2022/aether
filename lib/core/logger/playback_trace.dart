import 'dart:async';

import 'app_logger.dart';

/// Wall-clock stage timings for one playback start.
///
/// The log history is the only diagnostic a release build ships (`/logs`), so
/// a start that feels slow can be read off the device instead of guessed at.
/// Every line begins with `[perf]` and the same `<label> · <stage>` shape, so
/// filtering the log screen for `[perf]` shows the stages in order.
///
/// Laps are absolute since the trace was created, not since the previous lap:
/// the gaps are what a slow start is made of, and a reader should not have to
/// subtract.
///
/// A warning repeated word for word is written once, and the repeats are
/// summed into one "repeated N times" line when something else is logged or
/// the burst goes quiet. A decoder that rejects a stretch of audio reports it
/// hundreds of times a second, which otherwise pushes everything useful out
/// of the log screen.
class PlaybackTrace {
  PlaybackTrace(
    this.label, {
    void Function(String line)? info,
    void Function(String line)? warning,
    this.quiet = const Duration(seconds: 2),
  }) : _watch = Stopwatch()..start(),
       _info = info ?? talker.info,
       _warning = warning ?? talker.warning;

  final String label;
  final Stopwatch _watch;
  final void Function(String) _info;
  final void Function(String) _warning;

  /// How long a repeated warning has to stop before its count is written.
  final Duration quiet;

  String? _lastWarning;
  int _repeats = 0;
  int _firstRepeatMs = 0;
  Timer? _quietTimer;

  int get elapsedMs => _watch.elapsedMilliseconds;

  /// Records [stage] as a milestone, e.g. resolution answering.
  void lap(String stage, [String detail = '']) {
    flush();
    _lastWarning = null;
    _info('[perf] $label · $stage ${elapsedMs}ms${_detail(detail)}');
  }

  /// Records [stage] as a problem: a retry, a failure, a failover.
  void warn(String stage, [String detail = '']) {
    final key = '$stage${_detail(detail)}';
    if (key == _lastWarning) {
      if (_repeats == 0) _firstRepeatMs = elapsedMs;
      _repeats++;
      _quietTimer?.cancel();
      _quietTimer = Timer(quiet, flush);
      return;
    }
    flush();
    _lastWarning = key;
    _warning('[perf] $label · $stage ${elapsedMs}ms${_detail(detail)}');
  }

  /// Writes the count of warnings held back since the last line, if any.
  void flush() {
    _quietTimer?.cancel();
    _quietTimer = null;
    if (_repeats == 0) return;
    final stage = _lastWarning!.split(' · ').first;
    _warning(
      '[perf] $label · $stage repeated $_repeats more times '
      '$_firstRepeatMs-${elapsedMs}ms',
    );
    _repeats = 0;
  }

  String _detail(String detail) => detail.isEmpty ? '' : ' · $detail';
}

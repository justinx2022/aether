/// Whether a freshly opened source is actually playing, judged by the clock.
///
/// Video dimensions are not proof of playback: an HLS segment disguised as an
/// image (a PNG header in front of MPEG-TS) is probed by FFmpeg as a still
/// picture, which reports a width and height and then never advances. The
/// startup watchdog used to stand down on those dimensions and left the viewer
/// at 0:00 for good. Playback that has really begun moves the clock, so that is
/// what this counts.
///
/// Only small forward steps count. A resume seek, or a late position from the
/// source that was open before, jumps the clock in one go and proves nothing.
class StartupClock {
  StartupClock({
    this.required = const Duration(milliseconds: 1500),
    this.maxStep = const Duration(seconds: 2),
  });

  /// How much continuous playback counts as "started".
  final Duration required;

  /// Larger forward jumps are seeks, not playback.
  final Duration maxStep;

  Duration? _last;
  Duration _played = Duration.zero;

  /// Whether the clock has moved far enough for the source to count as playing.
  bool get isMoving => _played >= required;

  /// Starts counting again for a new open.
  void reset() {
    _last = null;
    _played = Duration.zero;
  }

  /// Feeds one position report. Returns [isMoving] afterwards.
  bool observe(Duration position) {
    final last = _last;
    _last = position;
    if (last != null) {
      final step = position - last;
      if (step > Duration.zero && step <= maxStep) _played += step;
    }
    return isMoving;
  }
}

/// Codecs FFmpeg reports when it has read a disguised media segment as a
/// still image. An HLS source decoding as one of these is a stream whose
/// segments carry an image header, never a real picture stream.
const Set<String> kImageCodecs = {
  'png',
  'apng',
  'mjpeg',
  'jpeg',
  'jpegls',
  'gif',
  'bmp',
  'webp',
};

/// Whether mpv's `video-format` (the codec name) is a still-image codec.
bool isImageCodec(String? codec) {
  if (codec == null) return false;
  return kImageCodecs.contains(codec.trim().toLowerCase());
}

/// Whether an mpv error line is a decoder rejecting some packets (bad or
/// misaligned data), as opposed to the stream failing to open or read.
bool isDecodeGlitch(String error) {
  final lower = error.toLowerCase();
  return lower.contains('error decoding audio') ||
      lower.contains('error decoding video') ||
      lower.contains('error while decoding');
}

/// Whether a "completed" report from the engine is the real end of the video.
///
/// mpv also reports completion when a source dies: a failed open reaches end
/// of file at once, a dropped stream ends where it broke. Treating those as the
/// end of the episode skipped viewers to the next one less than a second after
/// opening the one they chose. Only a source whose clock moved and that got
/// within [tail] (or 90%) of a known duration has really finished.
bool isRealEnd({
  required bool played,
  required Duration position,
  required Duration duration,
  Duration tail = const Duration(seconds: 20),
}) {
  if (!played || duration <= Duration.zero) return false;
  final remaining = duration - position;
  return remaining <= tail ||
      position.inMilliseconds >= duration.inMilliseconds * 0.9;
}

/// Whether an mpv log line is the fingerprint of the fragmented-MP4 seek that
/// libmpv's FFmpeg (n6.0) gets wrong: after the jump the decoder is handed
/// misaligned data and says so on every packet. Measured 2026-12-03 on JC2's
/// Nebula and Light; a slow but healthy start never logs these.
bool isBrokenSeekSignature(String line) {
  return line.contains('Invalid NAL unit size') ||
      line.contains('missing picture in access unit');
}

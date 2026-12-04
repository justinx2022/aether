/// The playing engine as the overlaid subtitles' clock.
///
/// Reads whichever [PlaybackBackend] is current through a getter, so an
/// engine hand-off mid-playback keeps the same clock object (and the
/// overlays bound to it) while the engine underneath changes.
library;

import 'package:flutter/foundation.dart';

import '../../domain/playback_backend.dart';
import '../../domain/subtitle_playback.dart';

class BackendSubtitlePlayback extends ChangeNotifier
    implements SubtitlePlayback {
  BackendSubtitlePlayback(this._backend);

  final PlaybackBackend Function() _backend;
  Duration _cachedPosition = Duration.zero;

  /// The delay the subtitles sheet set, applied to the overlaid files.
  final ValueNotifier<Duration> delayListenable = ValueNotifier<Duration>(
    Duration.zero,
  );

  BackendSnapshot get _state => _backend().snapshot.value;

  @override
  Duration get position =>
      _cachedPosition > Duration.zero ? _cachedPosition : _state.position;

  @override
  bool get isPlaying => _state.isPlaying;

  @override
  double get speed => _state.rate;

  @override
  Duration get delay => delayListenable.value;

  void setDelay(Duration value) {
    if (value == delayListenable.value) return;
    delayListenable.value = value;
    notifyListeners();
  }

  /// Called on every position or playing change; [currentPosition] is the
  /// engine's latest position when the caller has it.
  void tick([Duration? currentPosition]) {
    _cachedPosition = currentPosition ?? _state.position;
    notifyListeners();
  }

  @override
  void dispose() {
    delayListenable.dispose();
    super.dispose();
  }
}

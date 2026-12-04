/// Auto-translate for the media_kit player: keeps one [SubtitleTranslation]
/// pointed at whichever subtitle is on, and fed with where playback is.
///
/// The viewer picks a language once; it then follows them from track to
/// track - a file, a track inside the video, the next episode's - until they
/// turn it off. Which track is on is read from the same two places the
/// subtitles sheet reads it from, so the two never disagree.
library;

import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import '../domain/playback_backend.dart';

import '../domain/side_car_subtitles.dart';
import '../domain/subtitle_playback.dart';
import '../domain/subtitle_translation.dart';
import '../domain/track_language.dart';

/// Languages offered to translate into: the app's own languages and the
/// ones most streams are watched in. Each must have a name in
/// [languageNameForCode]; one without is left out rather than shown as a code.
const List<String> kSubtitleTranslationTargets = [
  'en', 'es', 'fr', 'de', 'it', 'pt', 'ru', 'uk', 'pl', 'nl', 'sv', 'cs', //
  'ro', 'hu', 'el', 'tr', 'ar', 'he', 'fa', 'ur', 'hi', 'bn', 'ta', 'te', //
  'kn', 'ml', 'mr', 'gu', 'pa', 'ja', 'ko', 'zh', 'id', 'ms', 'vi', 'th', //
  'tl', 'sw',
];

/// [kSubtitleTranslationTargets] that can be named, with [first] - the
/// viewer's own languages - moved to the top in the order given.
List<String> subtitleTranslationTargets({Iterable<String?> first = const []}) {
  final named = kSubtitleTranslationTargets
      .where((code) => languageNameForCode(code) != null)
      .toList();
  final top = <String>[];
  for (final tag in first) {
    final code = languageCodeOf(tag);
    if (code != null && named.contains(code) && !top.contains(code)) {
      top.add(code);
    }
  }
  return [...top, ...named.where((code) => !top.contains(code))];
}

/// What the player hands auto-translate, and what it reads back.
class SubtitleAutoTranslate extends ChangeNotifier {
  SubtitleAutoTranslate({
    required this.translation,
    required SideCarSubtitles sideCars,
    required SubtitlePlayback playback,
    required ValueListenable<List<BackendTrack>> embeddedTracks,
    required ValueListenable<String?> activeEmbeddedId,
    required String Function() mediaKey,
  }) : _sideCars = sideCars,
       _playback = playback,
       _embeddedTracks = embeddedTracks,
       _activeEmbeddedId = activeEmbeddedId,
       _mediaKey = mediaKey {
    _sideCars.addListener(_follow);
    _embeddedTracks.addListener(_follow);
    _activeEmbeddedId.addListener(_follow);
    _playback.addListener(_onClock);
    translation.addListener(notifyListeners);
  }

  final SubtitleTranslation translation;
  final SideCarSubtitles _sideCars;
  final SubtitlePlayback _playback;
  final ValueListenable<List<BackendTrack>> _embeddedTracks;
  final ValueListenable<String?> _activeEmbeddedId;
  final String Function() _mediaKey;

  String? _target;
  bool _disposed = false;

  /// The language the viewer asked for, or null while auto-translate is off.
  String? get target => _target;

  /// Whether a subtitle is on to translate.
  bool get hasTrack => _current() != null;

  /// Whether the line on screen comes from a track inside the video and is
  /// being translated - in which case the player draws it, translated, in
  /// place of media_kit's own subtitle view.
  bool get coversEmbedded =>
      _target != null &&
      _sideCars.active == null &&
      _embeddedOn &&
      translation.isOn;

  /// Turns auto-translate on into [target], or off for null.
  void choose(String? target) {
    if (_target == target &&
        translation.status != SubtitleTranslationStatus.failed) {
      return;
    }
    _target = target;
    _follow(retry: true);
  }

  /// The line a track inside the video has on screen, translated when that
  /// is ready, as it is meanwhile.
  String embeddedLine(String text) => translation.lineFor(text) ?? text;

  @override
  void dispose() {
    _disposed = true;
    _sideCars.removeListener(_follow);
    _embeddedTracks.removeListener(_follow);
    _activeEmbeddedId.removeListener(_follow);
    _playback.removeListener(_onClock);
    translation.removeListener(notifyListeners);
    translation.dispose();
    super.dispose();
  }

  bool get _embeddedOn {
    final id = _activeEmbeddedId.value;
    return id != null && id != 'no' && id != 'auto';
  }

  /// The subtitle on now, as the key its translations are kept under and the
  /// language it says it is in.
  ({String key, String? language})? _current() {
    final file = _sideCars.active;
    if (file != null) {
      return (key: 'file:${file.url}', language: file.languageCode);
    }
    if (!_embeddedOn) return null;
    final id = _activeEmbeddedId.value!;
    final track = _embeddedTracks.value.firstWhereOrNull((t) => t.id == id);
    return (
      key: 'embedded:${_mediaKey()}#$id',
      language: languageCodeOf(track?.language) ?? languageCodeOf(track?.title),
    );
  }

  void _follow({bool retry = false}) {
    if (_disposed) return;
    final target = _target;
    final current = _current();
    if (target == null || current == null) {
      translation.stop();
    } else {
      translation.start(
        track: current.key,
        source: current.language,
        target: target,
        retry: retry,
      );
      _onClock();
    }
    notifyListeners();
  }

  void _onClock() {
    if (_disposed || _target == null || _sideCars.active == null) return;
    translation.ahead(_sideCars.timeline, _playback.position - _playback.delay);
  }
}

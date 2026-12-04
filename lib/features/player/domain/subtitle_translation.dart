/// Auto-translated subtitles: the line on screen, in a language the viewer
/// picked rather than the one the track is in.
///
/// The translating itself is a [SubtitleTranslator]'s job - an on-device model
/// or a web service, chosen per platform in the data layer. This file is the
/// part that does not care which: what to translate next, how much at once,
/// and what has already been translated, so a line is never sent twice and a
/// seek back is instant.
///
/// A subtitle file's cues are all known up front, so they are translated in
/// batches ahead of the playhead and are usually ready before they are due. A
/// track inside the video is different: the engine hands over one line at a
/// time, as it goes on screen, so those are translated as they arrive and the
/// original stands in for the moment that takes.
library;

import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';

import 'subtitle_cues.dart';

/// Why a translation could not be had. Each one is shown to the viewer as it
/// is, rather than as a generic error, because each asks something different
/// of them.
enum SubtitleTranslationFailure {
  /// Nothing on this device can translate.
  unsupportedPlatform,

  /// The translator does not do this pair of languages.
  unsupportedLanguage,

  /// The track does not say what language it is in, and the translator
  /// cannot work it out.
  unknownSourceLanguage,

  /// The translator needs the network - to fetch a language model or to
  /// translate at all - and could not reach it.
  offline,

  /// The service is refusing requests for now.
  rateLimited,

  /// Anything else.
  failed,
}

/// Thrown by a [SubtitleTranslator] that cannot translate.
class SubtitleTranslationException implements Exception {
  const SubtitleTranslationException(this.reason, [this.detail]);

  final SubtitleTranslationFailure reason;
  final String? detail;

  @override
  String toString() =>
      'SubtitleTranslationException(${reason.name}'
      '${detail == null ? '' : ': $detail'})';
}

/// Something that turns lines of one language into another.
abstract interface class SubtitleTranslator {
  /// Whether this translator can work on this device at all. A false here
  /// means the menu says so rather than offering a choice that will fail.
  bool get isSupported;

  /// Whether the lines leave this device to be translated - true for a web
  /// service. Read after [prepare], since a translator that falls back from
  /// on-device to online only knows then. The menu says so when it is.
  bool get translatesOnline;

  /// Gets ready to translate [source] into [target] - downloading a language
  /// model, say. [source] is an ISO 639-1 code, or null when the track does
  /// not say. Throws a [SubtitleTranslationException] when it cannot.
  Future<void> prepare({required String? source, required String target});

  /// [lines] translated, in order, one for one. Throws a
  /// [SubtitleTranslationException] when it cannot.
  Future<List<String>> translate(
    List<String> lines, {
    required String? source,
    required String target,
  });

  /// Lets go of whatever [prepare] took hold of.
  Future<void> close();
}

/// Translations already made, per track and target language, so turning a
/// translation off and on again, or seeking back over translated lines, costs
/// nothing.
///
/// Keyed by the line's own text within a track: the same line said twice is
/// translated once, and a playlist whose cues arrive in segments needs no
/// renumbering. Holds the most recently used [maxTracks] tracks.
class SubtitleTranslationCache {
  SubtitleTranslationCache({this.maxTracks = 12});

  final int maxTracks;

  // A LinkedHashMap keeps insertion order; re-inserting on use makes the
  // first key the least recently used.
  final LinkedHashMap<String, Map<String, String>> _buckets =
      LinkedHashMap<String, Map<String, String>>();

  static String _key(String track, String target) => '$target\u0000$track';

  /// The translations of [track] into [target], created on first use.
  Map<String, String> bucket(String track, String target) {
    final key = _key(track, target);
    final existing = _buckets.remove(key);
    final bucket = existing ?? <String, String>{};
    _buckets[key] = bucket;
    while (_buckets.length > maxTracks) {
      _buckets.remove(_buckets.keys.first);
    }
    return bucket;
  }

  /// Whether anything is held for [track] into [target].
  bool has(String track, String target) =>
      _buckets[_key(track, target)]?.isNotEmpty ?? false;

  int get trackCount => _buckets.length;
}

/// Where a translation stands.
enum SubtitleTranslationStatus {
  /// Off: lines are shown as the track has them.
  off,

  /// Getting the translator ready - fetching a language model, say.
  preparing,

  /// On, and translating.
  active,

  /// On, but the translator gave up; lines are shown as the track has them.
  failed,
}

/// The text a line is sent for translation as: its spans run together, line
/// breaks made spaces - a translation reorders words across them anyway - and
/// the ends trimmed.
String translationSourceOf(SubtitleCue cue) =>
    cue.text.replaceAll(RegExp(r'\s*\n\s*'), ' ').trim();

/// Translates one track into one language at a time, for the player.
///
/// The player tells it what is on - [start] - and where playback is - [ahead]
/// for a file, [lineFor] for a track inside the video - and reads translated
/// lines back from [timelineFor] and [lineFor]. Listeners hear about every
/// batch that lands and every change of status.
class SubtitleTranslation extends ChangeNotifier {
  SubtitleTranslation({
    required SubtitleTranslator translator,
    SubtitleTranslationCache? cache,
    this.lookahead = const Duration(seconds: 90),
    this.maxCuesAhead = 60,
    this.batchSize = 24,
    this.maxBatchChars = 3000,
  }) : _translator = translator,
       _cache = cache ?? SubtitleTranslationCache();

  final SubtitleTranslator _translator;
  final SubtitleTranslationCache _cache;

  /// How far past the playhead a file's lines are translated.
  final Duration lookahead;

  /// How many of a file's lines ahead are translated at most, whatever
  /// [lookahead] says - a dense track's ninety seconds can be a lot of lines.
  final int maxCuesAhead;

  /// Most lines in one request.
  final int batchSize;

  /// Most characters in one request; a long line is still sent alone.
  final int maxBatchChars;

  SubtitleTranslationStatus _status = SubtitleTranslationStatus.off;
  SubtitleTranslationFailure? _failure;
  String? _track;
  String? _source;
  String? _target;
  Map<String, String> _done = const {};

  /// Bumped by every [start] and [stop], so the answer to a request made for
  /// an earlier choice is dropped rather than shown.
  int _generation = 0;
  Future<void>? _ready;

  /// Lines waiting to be sent, most urgent first; [_queued] mirrors it.
  final List<String> _queue = [];
  final Set<String> _queued = {};
  bool _sending = false;

  /// Set by [ahead]: the file and position to fill from when the current
  /// batch lands.
  SubtitleTimeline? _aheadTimeline;
  Duration _aheadFrom = Duration.zero;

  SubtitleTimeline? _translatedFrom;
  SubtitleTimeline? _translated;
  int _translatedCount = -1;

  bool _disposed = false;

  SubtitleTranslationStatus get status => _status;
  SubtitleTranslationFailure? get failure => _failure;

  /// Whether a translation is on - ready, getting ready, or failed and
  /// showing the original.
  bool get isOn => _status != SubtitleTranslationStatus.off;

  /// The language lines are being translated into, while on.
  String? get target => _target;

  /// Whether this device can translate at all.
  bool get isSupported => _translator.isSupported;

  /// Whether the current translation sends lines off the device.
  bool get translatesOnline => isOn && _translator.translatesOnline;

  /// How many of the current track's lines have been translated.
  int get translatedCount => _done.length;

  /// Translates [track] - any key that names one track for as long as it
  /// lasts - from [source] into [target]. Translations already made for the
  /// pair are used at once.
  ///
  /// Asking again for what is already on does nothing - the player asks on
  /// every change it hears of - unless [retry] is set and it failed: that is
  /// the viewer choosing it again.
  void start({
    required String track,
    String? source,
    required String target,
    bool retry = false,
  }) {
    final failedRetry = retry && _status == SubtitleTranslationStatus.failed;
    if (_status != SubtitleTranslationStatus.off &&
        !failedRetry &&
        track == _track &&
        target == _target &&
        source == _source) {
      return;
    }
    _reset();
    final generation = _generation;
    _track = track;
    _source = source;
    _target = target;
    _done = _cache.bucket(track, target);
    if (!_translator.isSupported) {
      _fail(SubtitleTranslationFailure.unsupportedPlatform);
      return;
    }
    if (source != null && source == target) {
      // Already in the language asked for: nothing to translate, nothing to
      // fail. Lines show as they are.
      _status = SubtitleTranslationStatus.active;
      _ready = Future.value();
      _notify();
      return;
    }
    _status = SubtitleTranslationStatus.preparing;
    _notify();
    _ready = _translator
        .prepare(source: source, target: target)
        .then((_) {
          if (generation != _generation) return;
          _status = SubtitleTranslationStatus.active;
          _notify();
          _pump();
        })
        .catchError((Object error) {
          if (generation != _generation) return;
          _fail(_reasonOf(error));
        });
  }

  /// Turns translation off; lines show as the track has them. What was
  /// translated stays cached.
  void stop() {
    if (_status == SubtitleTranslationStatus.off && _track == null) return;
    _reset();
    _notify();
  }

  /// Queues the lines of [timeline] from [position] up to [lookahead] ahead
  /// - the ones on screen first - that are not translated yet.
  ///
  /// Cheap to call on every position report: it only walks the cues in the
  /// window, and does nothing while a batch is out except remember where to
  /// carry on from.
  void ahead(SubtitleTimeline timeline, Duration position) {
    if (!_translating) return;
    _aheadTimeline = timeline;
    _aheadFrom = position;
    if (_sending) return;
    _fillFrom(timeline, position);
    _pump();
  }

  /// The translation of [text] - a line a track inside the video just put on
  /// screen - or null while there is none yet, in which case it is asked for,
  /// ahead of anything a file queued.
  String? lineFor(String text) {
    final source = text.replaceAll(RegExp(r'\s*\n\s*'), ' ').trim();
    if (source.isEmpty) return null;
    if (_sameLanguage) return null;
    final done = _done[source];
    if (done != null) return done;
    if (!_translating) return null;
    if (_queued.add(source)) _queue.insert(0, source);
    _pump();
    return null;
  }

  /// [timeline] with every translated line in its translation. Lines not
  /// translated yet keep their own text, so nothing goes blank while a batch
  /// is out.
  ///
  /// The same timeline object comes back until another line lands, so a
  /// renderer can compare by identity.
  SubtitleTimeline timelineFor(SubtitleTimeline timeline) {
    if (!isOn || _done.isEmpty || _sameLanguage) return timeline;
    if (identical(timeline, _translatedFrom) &&
        _translatedCount == _done.length &&
        _translated != null) {
      return _translated!;
    }
    _translatedFrom = timeline;
    _translatedCount = _done.length;
    _translated = SubtitleTimeline([
      for (final cue in timeline.cues) _translateCue(cue),
    ]);
    return _translated!;
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    unawaited(_translator.close().catchError((Object _) {}));
    super.dispose();
  }

  bool get _translating =>
      _status == SubtitleTranslationStatus.active ||
      _status == SubtitleTranslationStatus.preparing;

  bool get _sameLanguage => _source != null && _source == _target;

  SubtitleCue _translateCue(SubtitleCue cue) {
    final translated = _done[translationSourceOf(cue)];
    if (translated == null) return cue;
    // Spans do not survive translation - the words move - so the line keeps
    // a style only when all of it had that style.
    final italic = cue.spans.isNotEmpty && cue.spans.every((s) => s.italic);
    final bold = cue.spans.isNotEmpty && cue.spans.every((s) => s.bold);
    return SubtitleCue(
      start: cue.start,
      end: cue.end,
      placement: cue.placement,
      spans: [SubtitleSpan(translated, italic: italic, bold: bold)],
    );
  }

  void _fillFrom(SubtitleTimeline timeline, Duration position) {
    if (_sameLanguage) return;
    final until = position + lookahead;
    final wanted = <String>[];
    // What is on screen now, then what follows, in order.
    for (final cue in timeline.at(position)) {
      wanted.add(translationSourceOf(cue));
    }
    var counted = 0;
    for (final cue in timeline.cues) {
      if (cue.start <= position) continue;
      if (cue.start > until || counted >= maxCuesAhead) break;
      wanted.add(translationSourceOf(cue));
      counted++;
    }
    for (final line in wanted) {
      if (line.isEmpty || _done.containsKey(line)) continue;
      if (_queued.add(line)) _queue.add(line);
    }
  }

  List<String> _nextBatch() {
    final batch = <String>[];
    var chars = 0;
    while (_queue.isNotEmpty && batch.length < batchSize) {
      final line = _queue.first;
      if (batch.isNotEmpty && chars + line.length > maxBatchChars) break;
      _queue.removeAt(0);
      if (_done.containsKey(line)) {
        _queued.remove(line);
        continue;
      }
      batch.add(line);
      chars += line.length;
    }
    return batch;
  }

  /// Sends the next batch, if nothing is out and the translator is ready.
  void _pump() {
    if (_sending || _status != SubtitleTranslationStatus.active) return;
    final batch = _nextBatch();
    if (batch.isEmpty) return;
    _sending = true;
    final generation = _generation;
    final done = _done;
    final source = _source;
    final target = _target!;
    unawaited(
      _send(batch, source, target).then((translated) {
        if (generation != _generation) return;
        for (var i = 0; i < batch.length; i++) {
          _queued.remove(batch[i]);
          final line = translated[i].trim();
          if (line.isNotEmpty) done[batch[i]] = line;
        }
        _sending = false;
        _notify();
        final timeline = _aheadTimeline;
        if (timeline != null) _fillFrom(timeline, _aheadFrom);
        _pump();
      }).catchError((Object error) {
        if (generation != _generation) return;
        _sending = false;
        _fail(_reasonOf(error));
      }),
    );
  }

  Future<List<String>> _send(
    List<String> batch,
    String? source,
    String target,
  ) async {
    await _ready;
    final translated = await _translator.translate(
      batch,
      source: source,
      target: target,
    );
    if (translated.length != batch.length) {
      throw const SubtitleTranslationException(
        SubtitleTranslationFailure.failed,
        'translator answered with the wrong number of lines',
      );
    }
    return translated;
  }

  void _reset() {
    _generation++;
    _status = SubtitleTranslationStatus.off;
    _failure = null;
    _track = null;
    _source = null;
    _target = null;
    _done = const {};
    _ready = null;
    _queue.clear();
    _queued.clear();
    _sending = false;
    _aheadTimeline = null;
    _translatedFrom = null;
    _translated = null;
    _translatedCount = -1;
  }

  void _fail(SubtitleTranslationFailure reason) {
    _status = SubtitleTranslationStatus.failed;
    _failure = reason;
    _queue.clear();
    _queued.clear();
    _notify();
  }

  static SubtitleTranslationFailure _reasonOf(Object error) =>
      error is SubtitleTranslationException
      ? error.reason
      : SubtitleTranslationFailure.failed;

  void _notify() {
    if (!_disposed) notifyListeners();
  }
}

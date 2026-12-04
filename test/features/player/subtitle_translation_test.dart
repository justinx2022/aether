import 'dart:async';

import 'package:aether/features/player/data/subtitle_translators.dart';
import 'package:aether/features/player/domain/subtitle_cues.dart';
import 'package:aether/features/player/domain/subtitle_translation.dart';
import 'package:flutter_test/flutter_test.dart';

/// Upper-cases lines, recording every batch, and answers when told to.
class _FakeTranslator implements SubtitleTranslator {
  _FakeTranslator({this.supported = true, this.prepareError, this.online = false});

  final bool supported;
  final SubtitleTranslationException? prepareError;
  final bool online;
  final List<List<String>> batches = [];
  final List<Completer<void>> _gates = [];
  bool autoAnswer = true;
  SubtitleTranslationException? translateError;
  int prepares = 0;
  bool closed = false;

  /// Lets the oldest waiting batch answer.
  void release() => _gates.removeAt(0).complete();

  @override
  bool get isSupported => supported;

  @override
  bool get translatesOnline => online;

  @override
  Future<void> prepare({required String? source, required String target}) async {
    prepares++;
    if (prepareError != null) throw prepareError!;
  }

  @override
  Future<List<String>> translate(
    List<String> lines, {
    required String? source,
    required String target,
  }) async {
    batches.add(List.of(lines));
    if (!autoAnswer) {
      final gate = Completer<void>();
      _gates.add(gate);
      await gate.future;
    }
    if (translateError != null) throw translateError!;
    return [for (final line in lines) '$target:${line.toUpperCase()}'];
  }

  @override
  Future<void> close() async => closed = true;
}

SubtitleCue _cue(int startSeconds, String text, {bool italic = false}) =>
    SubtitleCue(
      start: Duration(seconds: startSeconds),
      end: Duration(seconds: startSeconds + 2),
      spans: [SubtitleSpan(text, italic: italic)],
    );

SubtitleTimeline _timeline(int count, {int every = 3}) => SubtitleTimeline([
  for (var i = 0; i < count; i++) _cue(i * every, 'line $i'),
]);

Future<void> _settle() => Future<void>.delayed(Duration.zero);

void main() {
  group('SubtitleTranslationCache', () {
    test('keeps a bucket per track and language, evicting the oldest', () {
      final cache = SubtitleTranslationCache(maxTracks: 2);
      cache.bucket('a', 'hi')['x'] = 'X';
      cache.bucket('a', 'kn')['x'] = 'Y';
      expect(cache.bucket('a', 'hi')['x'], 'X');
      expect(cache.bucket('a', 'kn')['x'], 'Y');
      // `a/hi` was used last, so `a/kn` goes when a third arrives.
      cache.bucket('a', 'hi');
      cache.bucket('b', 'hi')['z'] = 'Z';
      expect(cache.trackCount, 2);
      expect(cache.has('a', 'hi'), isTrue);
      expect(cache.has('a', 'kn'), isFalse);
      expect(cache.has('b', 'hi'), isTrue);
    });
  });

  group('SubtitleTranslation', () {
    test('translates the lines on screen and ahead, in batches', () async {
      final translator = _FakeTranslator();
      final translation = SubtitleTranslation(
        translator: translator,
        lookahead: const Duration(seconds: 30),
        batchSize: 4,
      );
      translation.start(track: 't', source: 'en', target: 'hi');
      await _settle();
      expect(translation.status, SubtitleTranslationStatus.active);

      // Lines every 3 s: at 10 s, line 3 (9-11 s) is on screen and lines 4..13
      // start within the 30 s ahead.
      translation.ahead(_timeline(40), const Duration(seconds: 10));
      await pumpEventQueue();

      expect(translator.batches.first.first, 'line 3');
      expect(translator.batches.every((b) => b.length <= 4), isTrue);
      final sent = translator.batches.expand((b) => b).toList();
      expect(sent, [for (var i = 3; i <= 13; i++) 'line $i']);
      expect(translation.translatedCount, 11);
    });

    test('never sends a line twice, and seeking back costs nothing', () async {
      final translator = _FakeTranslator();
      final translation = SubtitleTranslation(
        translator: translator,
        lookahead: const Duration(seconds: 10),
      );
      translation.start(track: 't', source: 'en', target: 'hi');
      await _settle();
      final timeline = _timeline(20);
      translation.ahead(timeline, Duration.zero);
      await pumpEventQueue();
      final first = translator.batches.length;
      translation.ahead(timeline, const Duration(seconds: 3));
      translation.ahead(timeline, Duration.zero);
      await pumpEventQueue();
      final sent = translator.batches.expand((b) => b).toList();
      expect(sent.toSet().length, sent.length);
      // Moving 3 s on only adds the one line that came into the window.
      expect(translator.batches.length, first + 1);
    });

    test('caps how many lines ahead are translated', () async {
      final translator = _FakeTranslator();
      final translation = SubtitleTranslation(
        translator: translator,
        lookahead: const Duration(minutes: 10),
        maxCuesAhead: 5,
      );
      translation.start(track: 't', source: 'en', target: 'hi');
      await _settle();
      translation.ahead(_timeline(100), Duration.zero);
      await pumpEventQueue();
      // Line 0 is on screen at 0 s; then five ahead.
      expect(translator.batches.expand((b) => b).length, 6);
    });

    test('keeps one batch out at a time, continuing from the latest position',
        () async {
      final translator = _FakeTranslator()..autoAnswer = false;
      final translation = SubtitleTranslation(
        translator: translator,
        lookahead: const Duration(seconds: 6),
        batchSize: 50,
      );
      translation.start(track: 't', source: 'en', target: 'hi');
      await _settle();
      final timeline = _timeline(100);
      translation.ahead(timeline, Duration.zero);
      await _settle();
      // A seek while the first batch is out queues nothing yet ...
      translation.ahead(timeline, const Duration(seconds: 150));
      await _settle();
      expect(translator.batches, hasLength(1));
      // ... and when it lands, the next batch is from where playback now is.
      translator.release();
      await pumpEventQueue();
      expect(translator.batches, hasLength(2));
      expect(translator.batches[1].first, 'line 50');
      translator.release();
      await pumpEventQueue();
    });

    test('splits a batch by characters', () async {
      final translator = _FakeTranslator();
      final translation = SubtitleTranslation(
        translator: translator,
        lookahead: const Duration(seconds: 30),
        maxBatchChars: 20,
      );
      translation.start(track: 't', source: 'en', target: 'hi');
      await _settle();
      translation.ahead(_timeline(10), Duration.zero);
      await pumpEventQueue();
      for (final batch in translator.batches) {
        expect(batch.join().length, lessThanOrEqualTo(20));
      }
    });

    test('timelineFor substitutes translated lines and keeps the rest',
        () async {
      final translator = _FakeTranslator()..autoAnswer = false;
      final translation = SubtitleTranslation(
        translator: translator,
        lookahead: Duration.zero,
      );
      final timeline = SubtitleTimeline([
        _cue(0, 'one', italic: true),
        _cue(5, 'two'),
      ]);
      translation.start(track: 't', source: 'en', target: 'hi');
      await _settle();
      // Nothing translated yet: the original comes back as it is.
      expect(identical(translation.timelineFor(timeline), timeline), isTrue);
      translation.ahead(timeline, Duration.zero);
      await _settle();
      translator.release();
      await pumpEventQueue();

      final translated = translation.timelineFor(timeline);
      expect(translated.cues[0].text, 'hi:ONE');
      expect(translated.cues[0].spans.single.italic, isTrue);
      expect(translated.cues[0].start, Duration.zero);
      expect(translated.cues[1].text, 'two');
      // Same object until another line lands.
      expect(identical(translation.timelineFor(timeline), translated), isTrue);
    });

    test('reuses the cache for the same track and language', () async {
      final cache = SubtitleTranslationCache();
      final timeline = _timeline(3);
      final first = _FakeTranslator();
      final a = SubtitleTranslation(
        translator: first,
        cache: cache,
        lookahead: const Duration(seconds: 30),
      );
      a.start(track: 't', source: 'en', target: 'hi');
      await _settle();
      a.ahead(timeline, Duration.zero);
      await pumpEventQueue();
      expect(first.batches, isNotEmpty);

      final second = _FakeTranslator();
      final b = SubtitleTranslation(
        translator: second,
        cache: cache,
        lookahead: const Duration(seconds: 30),
      );
      b.start(track: 't', source: 'en', target: 'hi');
      await _settle();
      b.ahead(timeline, Duration.zero);
      await pumpEventQueue();
      expect(second.batches, isEmpty);
      expect(b.timelineFor(timeline).cues.first.text, 'hi:LINE 0');

      // Another language is its own translation.
      b.start(track: 't', source: 'en', target: 'kn');
      await _settle();
      b.ahead(timeline, Duration.zero);
      await pumpEventQueue();
      expect(second.batches, isNotEmpty);
    });

    test('an answer for an earlier choice is dropped', () async {
      final translator = _FakeTranslator()..autoAnswer = false;
      final translation = SubtitleTranslation(
        translator: translator,
        lookahead: const Duration(seconds: 30),
      );
      final timeline = _timeline(3);
      translation.start(track: 't', source: 'en', target: 'hi');
      await _settle();
      translation.ahead(timeline, Duration.zero);
      await _settle();
      translation.start(track: 't', source: 'en', target: 'kn');
      await _settle();
      translator.release();
      await pumpEventQueue();
      expect(translation.target, 'kn');
      expect(
        translation.timelineFor(timeline).cues.first.text,
        isNot(startsWith('hi:')),
      );
    });

    test('lineFor asks for a line once, ahead of queued file lines', () async {
      final translator = _FakeTranslator()..autoAnswer = false;
      final translation = SubtitleTranslation(translator: translator);
      translation.start(track: 'e', source: null, target: 'hi');
      await _settle();
      expect(translation.lineFor('Hello\nthere'), isNull);
      expect(translation.lineFor('Hello\nthere'), isNull);
      await _settle();
      expect(translator.batches.single, ['Hello there']);
      translator.release();
      await pumpEventQueue();
      expect(translation.lineFor('Hello\nthere'), 'hi:HELLO THERE');
    });

    test('a track already in the target language is left as it is', () async {
      final translator = _FakeTranslator();
      final translation = SubtitleTranslation(translator: translator);
      final timeline = _timeline(3);
      translation.start(track: 't', source: 'hi', target: 'hi');
      await _settle();
      translation.ahead(timeline, Duration.zero);
      await pumpEventQueue();
      expect(translator.batches, isEmpty);
      expect(translator.prepares, 0);
      expect(translation.status, SubtitleTranslationStatus.active);
      expect(identical(translation.timelineFor(timeline), timeline), isTrue);
    });

    test('reports a device that cannot translate, without asking it', () async {
      final translator = _FakeTranslator(supported: false);
      final translation = SubtitleTranslation(translator: translator);
      translation.start(track: 't', source: 'en', target: 'hi');
      expect(translation.status, SubtitleTranslationStatus.failed);
      expect(
        translation.failure,
        SubtitleTranslationFailure.unsupportedPlatform,
      );
      expect(translator.prepares, 0);
    });

    test('a failed batch fails the translation and keeps the original',
        () async {
      final translator = _FakeTranslator()
        ..translateError = const SubtitleTranslationException(
          SubtitleTranslationFailure.rateLimited,
        );
      final translation = SubtitleTranslation(translator: translator);
      final timeline = _timeline(3);
      translation.start(track: 't', source: 'en', target: 'hi');
      await _settle();
      translation.ahead(timeline, Duration.zero);
      await pumpEventQueue();
      expect(translation.status, SubtitleTranslationStatus.failed);
      expect(translation.failure, SubtitleTranslationFailure.rateLimited);
      expect(translation.timelineFor(timeline).cues.first.text, 'line 0');
      // Being asked again for the same thing does not retry ...
      translator.translateError = null;
      translation.start(track: 't', source: 'en', target: 'hi');
      expect(translation.status, SubtitleTranslationStatus.failed);
      // ... the viewer choosing it again does.
      translation.start(track: 't', source: 'en', target: 'hi', retry: true);
      await _settle();
      translation.ahead(timeline, Duration.zero);
      await pumpEventQueue();
      expect(translation.status, SubtitleTranslationStatus.active);
      expect(translation.translatedCount, greaterThan(0));
    });

    test('stop turns it off but keeps what was translated', () async {
      final cache = SubtitleTranslationCache();
      final translator = _FakeTranslator();
      final translation = SubtitleTranslation(
        translator: translator,
        cache: cache,
      );
      final timeline = _timeline(2);
      translation.start(track: 't', source: 'en', target: 'hi');
      await _settle();
      translation.ahead(timeline, Duration.zero);
      await pumpEventQueue();
      translation.stop();
      expect(translation.isOn, isFalse);
      expect(identical(translation.timelineFor(timeline), timeline), isTrue);
      expect(cache.has('t', 'hi'), isTrue);
    });
  });

  group('FallbackSubtitleTranslator', () {
    test('falls back when the primary cannot name the source language',
        () async {
      final primary = _FakeTranslator(
        prepareError: const SubtitleTranslationException(
          SubtitleTranslationFailure.unknownSourceLanguage,
        ),
      );
      final fallback = _FakeTranslator(online: true);
      final chain = FallbackSubtitleTranslator(
        primary: primary,
        fallback: fallback,
      );
      await chain.prepare(source: null, target: 'hi');
      expect(chain.translatesOnline, isTrue);
      expect(await chain.translate(['a'], source: null, target: 'hi'), [
        'hi:A',
      ]);
      expect(fallback.batches, hasLength(1));
      expect(primary.batches, isEmpty);
    });

    test('does not fall back for being offline', () async {
      final chain = FallbackSubtitleTranslator(
        primary: _FakeTranslator(
          prepareError: const SubtitleTranslationException(
            SubtitleTranslationFailure.offline,
          ),
        ),
        fallback: _FakeTranslator(online: true),
      );
      await expectLater(
        chain.prepare(source: 'en', target: 'hi'),
        throwsA(
          isA<SubtitleTranslationException>().having(
            (e) => e.reason,
            'reason',
            SubtitleTranslationFailure.offline,
          ),
        ),
      );
    });

    test('stays on-device when the primary is ready', () async {
      final chain = FallbackSubtitleTranslator(
        primary: _FakeTranslator(),
        fallback: _FakeTranslator(online: true),
      );
      await chain.prepare(source: 'en', target: 'hi');
      expect(chain.translatesOnline, isFalse);
    });
  });

  group('parseGoogleWebTranslation', () {
    test('runs the sentences together, keeping line breaks', () {
      const body =
          '[[["Uno\\n","One\\n",null,null,10],["Dos","Two",null,null,10]],'
          'null,"en"]';
      expect(parseGoogleWebTranslation(body), 'Uno\nDos');
    });

    test('an unreadable answer is a failure, not text', () {
      expect(
        () => parseGoogleWebTranslation('<html>'),
        throwsA(isA<SubtitleTranslationException>()),
      );
    });
  });
}

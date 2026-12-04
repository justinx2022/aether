import 'package:aether/features/player/domain/side_car_subtitles.dart';
import 'package:aether/features/player/domain/subtitle_playback.dart';
import 'package:aether/features/player/domain/subtitle_translation.dart';
import 'package:aether/features/player/presentation/subtitle_auto_translate.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:aether/features/player/domain/playback_backend.dart';

class _Translator implements SubtitleTranslator {
  final List<({String? source, String target})> prepared = [];
  final List<List<String>> batches = [];

  @override
  bool get isSupported => true;
  @override
  bool get translatesOnline => false;
  @override
  Future<void> prepare({required String? source, required String target}) async =>
      prepared.add((source: source, target: target));
  @override
  Future<List<String>> translate(
    List<String> lines, {
    required String? source,
    required String target,
  }) async {
    batches.add(lines);
    return [for (final l in lines) '[$target] $l'];
  }

  @override
  Future<void> close() async {}
}

class _Clock extends ChangeNotifier implements SubtitlePlayback {
  @override
  Duration position = Duration.zero;
  @override
  bool get isPlaying => true;
  @override
  double get speed => 1;
  @override
  Duration delay = Duration.zero;
  void at(Duration p) {
    position = p;
    notifyListeners();
  }
}

const _srt = '1\n00:00:01,000 --> 00:00:02,000\nHello\n\n'
    '2\n00:00:03,000 --> 00:00:04,000\nGoodbye\n';

void main() {
  late _Translator translator;
  late SideCarSubtitles sideCars;
  late _Clock clock;
  late ValueNotifier<List<BackendTrack>> tracks;
  late ValueNotifier<String?> activeEmbedded;
  late SubtitleAutoTranslate auto;

  setUp(() {
    translator = _Translator();
    sideCars = SideCarSubtitles(fetch: (url, headers) async => _srt.codeUnits);
    clock = _Clock();
    tracks = ValueNotifier([
      const BackendTrack(id: '3', label: 'Commentary', title: 'Commentary', language: 'fre'),
    ]);
    activeEmbedded = ValueNotifier('no');
    auto = SubtitleAutoTranslate(
      translation: SubtitleTranslation(translator: translator),
      sideCars: sideCars,
      playback: clock,
      embeddedTracks: tracks,
      activeEmbeddedId: activeEmbedded,
      mediaKey: () => 'movie',
    );
  });

  tearDown(() {
    auto.dispose();
    sideCars.dispose();
  });

  test('stays off until a language is chosen and a subtitle is on', () async {
    auto.choose('hi');
    await pumpEventQueue();
    expect(auto.hasTrack, isFalse);
    expect(auto.translation.isOn, isFalse);
    expect(translator.prepared, isEmpty);
  });

  test('translates a side-car file from its declared language, ahead of the '
      'playhead', () async {
    final file = sideCars.addViewerTrack(
      Uri.parse('https://example.test/a.srt'),
      language: 'English',
    );
    await sideCars.select(file);
    auto.choose('hi');
    clock.at(Duration.zero);
    await pumpEventQueue();
    expect(translator.prepared.single, (source: 'en', target: 'hi'));
    expect(translator.batches.expand((b) => b), ['Hello', 'Goodbye']);
    final shown = auto.translation.timelineFor(sideCars.timeline);
    expect(shown.cues.map((c) => c.text), ['[hi] Hello', '[hi] Goodbye']);
    expect(auto.coversEmbedded, isFalse);
  });

  test('follows a track inside the video and draws it in place of mpv',
      () async {
    auto.choose('en');
    activeEmbedded.value = '3';
    await pumpEventQueue();
    expect(translator.prepared.single, (source: 'fr', target: 'en'));
    expect(auto.coversEmbedded, isTrue);
    expect(auto.embeddedLine('Bonjour'), 'Bonjour');
    await pumpEventQueue();
    expect(auto.embeddedLine('Bonjour'), '[en] Bonjour');

    auto.choose(null);
    expect(auto.coversEmbedded, isFalse);
    expect(auto.translation.isOn, isFalse);
  });

  test('lists the viewer\'s own languages first, once each', () {
    final targets = subtitleTranslationTargets(first: ['kn', 'en-US', 'kn', null]);
    expect(targets.take(2), ['kn', 'en']);
    expect(targets.where((c) => c == 'kn'), hasLength(1));
    expect(targets.toSet().length, targets.length);
  });
}

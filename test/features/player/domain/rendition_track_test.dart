import 'package:aether/features/player/domain/playback_backend.dart';
import 'package:aether/features/player/domain/rendition_track.dart';
import 'package:flutter_test/flutter_test.dart';

BackendTrack _t(String id, int? height) =>
    BackendTrack(id: id, label: id, height: height);

void main() {
  final ladder = [
    _t('1080', 1080),
    _t('720', 720),
    _t('480', 480),
    _t('360', 360),
  ];

  test('picks the tallest rendition no taller than the ceiling', () {
    expect(renditionTrackFor(ladder, 1080), '1080');
    expect(renditionTrackFor(ladder, 900), '720');
    expect(renditionTrackFor(ladder, 720), '720');
    expect(renditionTrackFor(ladder, 500), '480');
  });

  test('nothing under the ceiling means no change', () {
    expect(renditionTrackFor(ladder, 200), isNull);
    expect(renditionTrackFor(const [], 1080), isNull);
  });

  test('a track with no reported height is never chosen', () {
    final tracks = [_t('unknown', null), _t('720', 720)];
    expect(renditionTrackFor(tracks, 1080), '720');
    expect(renditionTrackFor([_t('unknown', null)], 1080), isNull);
  });
}

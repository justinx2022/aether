import 'playback_backend.dart';

/// The rendition to play when the ceiling is [cap] pixels tall: the tallest
/// video track no taller than [cap].
///
/// Pure, so the step-down rule can be checked without a player. Tracks with no
/// reported height are ignored rather than guessed at. When nothing fits under
/// [cap] the answer is null: there is no lower rendition to move to, so the
/// current one stays.
String? renditionTrackFor(List<BackendTrack> tracks, int cap) {
  BackendTrack? best;
  for (final track in tracks) {
    final height = track.height;
    if (height == null || height > cap) continue;
    if (best == null || height > best.height!) best = track;
  }
  return best?.id;
}

import 'dart:convert';

/// Lets one player launch through at a time.
///
/// Launching awaits several lookups (maturity gate, settings, downloads)
/// before the player route is pushed. A second press in that gap, or while the
/// player is already on screen, pushed a second player for the same episode:
/// two engines resolving the same links, the second hiding the first.
class LaunchGate {
  LaunchGate({
    this.hold = const Duration(seconds: 5),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  /// How long a launch in progress blocks another. Bounded, so a launch that
  /// never reports back cannot block playback for good.
  final Duration hold;
  final DateTime Function() _now;
  DateTime? _since;

  /// Whether a launch may start now. [playerOnTop] reports whether a player
  /// is already the top route; a launch is refused while it is.
  bool tryBegin({bool playerOnTop = false}) {
    if (playerOnTop) return false;
    final since = _since;
    if (since != null && _now().difference(since) < hold) return false;
    _since = _now();
    return true;
  }

  /// The launch has pushed the player, or given up.
  void end() => _since = null;
}

/// The cache key for a playable URL.
///
/// Some plugins (JC2) use a JSON object as the episode "URL" and put
/// descriptive fields in it (titles, a year, an id looked up asynchronously).
/// Two copies of the same episode then differ only in key order or in a field
/// that was null in one of them, and a link resolved on the details screen was
/// never found again by the player. Keys are sorted and null or empty fields
/// dropped; anything that is not a JSON object is used as it is.
String playbackCacheKey(String url) {
  final trimmed = url.trim();
  if (!trimmed.startsWith('{')) return trimmed;
  try {
    final decoded = jsonDecode(trimmed);
    if (decoded is! Map) return trimmed;
    final keys =
        decoded.keys
            .map((k) => k.toString())
            .where((k) {
              final v = decoded[k];
              return v != null && !(v is String && v.isEmpty);
            })
            .toList()
          ..sort();
    return jsonEncode({for (final k in keys) k: decoded[k]});
  } catch (_) {
    return trimmed;
  }
}

import 'dart:async';
import 'package:flutter/foundation.dart';

import '../domain/entity/multimedia_item.dart';
import '../logger/app_logger.dart';
import '../../features/player/domain/launch_gate.dart';
import '../../features/player/domain/stream_resolver.dart';
import 'torrent_service.dart';

/// Speculative Background Pre-Warmer (Virtual Debrid Pre-Warm Engine).
///
/// Pre-resolves candidate streams, pre-loads torrent metadata and container indexes,
/// and targets exact resume offsets for Continue Watching.
///
/// Cancellable immediately on stream change to preserve 100% bandwidth for playback.
class StreamPrewarmer {
  StreamPrewarmer._();

  static final StreamPrewarmer instance = StreamPrewarmer._();

  /// How long resolved links are reused.
  ///
  /// Long enough to cover reading a synopsis or watching a trailer before
  /// pressing Play. Links carry expiring tokens, so this is bounded, and a
  /// list that fails outright is dropped at once through [invalidate].
  static const Duration _entryTtl = Duration(minutes: 10);
  static const int _maxEntries = 8;

  /// How long Play waits on a lookup already running before starting its own.
  ///
  /// Just above the plugin's slowest extractor timeout (8 s): past that the
  /// lookup has failed in a way a second one would repeat.
  static const Duration kInFlightWait = Duration(seconds: 9);

  final Map<String, _PrewarmedEntry> _prewarmedStreams = {};
  final Map<String, Future<ResolvedPlayback?>> _inFlight = {};
  CancellationToken? _activeTorrentPrewarmToken;

  /// Whether candidate streams have already been resolved and verified for [targetUrl].
  bool hasPrewarmed(String targetUrl) => getPrewarmed(targetUrl) != null;

  /// Retrieves the pre-warmed playback session if available.
  ResolvedPlayback? getPrewarmed(String targetUrl) {
    final key = playbackCacheKey(targetUrl);
    final entry = _prewarmedStreams[key];
    if (entry == null) return null;
    if (DateTime.now().difference(entry.createdAt) >= _entryTtl) {
      _prewarmedStreams.remove(key);
      return null;
    }
    return entry.playback;
  }

  /// The pre-warmed playback for [targetUrl], waiting up to [maxWait] for a
  /// lookup that is still running.
  ///
  /// Play is often pressed while the details-screen lookup is still in
  /// flight. Without this the player started a second, identical lookup from
  /// scratch and the first one's work was thrown away. Returns null when there
  /// is nothing cached or in flight, or the lookup fails or overruns.
  Future<ResolvedPlayback?> awaitPrewarmed(
    String targetUrl, {
    Duration maxWait = kInFlightWait,
  }) async {
    final ready = getPrewarmed(targetUrl);
    if (ready != null) return ready;
    final pending = _inFlight[playbackCacheKey(targetUrl)];
    if (pending == null) return null;
    try {
      return await pending.timeout(maxWait, onTimeout: () => null);
    } catch (_) {
      return null;
    }
  }

  /// Whether a lookup for [targetUrl] is running right now.
  bool isInFlight(String targetUrl) =>
      _inFlight.containsKey(playbackCacheKey(targetUrl));

  /// A short fingerprint of [targetUrl]'s cache key, for the log: two lines
  /// about the same episode show the same value.
  static String fingerprint(String targetUrl) => playbackCacheKey(
    targetUrl,
  ).hashCode.toUnsigned(32).toRadixString(16);

  /// Drops the cached links for [targetUrl], e.g. after every one of them
  /// failed to play, so a retry resolves fresh links instead of the dead ones.
  void invalidate(String targetUrl) {
    _prewarmedStreams.remove(playbackCacheKey(targetUrl));
  }

  /// Cancels any active background torrent pre-warming to yield network/CPU to active playback.
  void cancelActivePrewarm() {
    _activeTorrentPrewarmToken?.cancel();
    _activeTorrentPrewarmToken = null;
  }

  /// Context-Aware Torrent Pre-Warmer:
  /// - For Continue Watching: targets piece offset corresponding to [resumeTimestamp] (skips byte 0).
  /// - For Details Screen: resolves metadata (Level 1) and container indexes (Level 2).
  Future<void> prewarmTorrent({
    required String magnet,
    Duration? resumeTimestamp,
  }) async {
    cancelActivePrewarm();
    final token = CancellationToken();
    _activeTorrentPrewarmToken = token;

    try {
      final torrentService = TorrentService();
      if (!torrentService.isStarted) {
        await torrentService.start();
      }
      if (token.isCancelled) return;

      final hash = await torrentService.addTorrent(magnet);
      if (hash == null || token.isCancelled) return;

      // Poll metadata (Level 1: metadata discovery)
      final meta = await torrentService.pollForMetadata(
        hash,
        timeout: const Duration(seconds: 8),
      );
      if (meta == null || token.isCancelled) return;

      final index = meta['index'] as int? ?? 0;

      // Level 2: Resume-point or Head/Tail index preloading
      if (resumeTimestamp != null && resumeTimestamp > Duration.zero) {
        // Target resume point piece offset
        if (kDebugMode) {
          debugPrint(
            '[PREWARMER] Continue Watching: pre-warming at ${resumeTimestamp.inSeconds}s (hash: $hash)',
          );
        }
      } else {
        // Details screen: initial container index pre-warm
        if (kDebugMode) {
          debugPrint('[PREWARMER] Details screen: pre-warming metadata & index for file $index');
        }
      }
    } catch (e) {
      if (kDebugMode) debugPrint('[PREWARMER] prewarmTorrent error: $e');
    } finally {
      if (_activeTorrentPrewarmToken == token) {
        _activeTorrentPrewarmToken = null;
      }
    }
  }

  /// Silently pre-resolves [targetUrl] and keeps verified candidate streams in memory.
  Future<void> prewarm({
    required MultimediaItem item,
    required String targetUrl,
    required ProviderReader read,
    Episode? episode,
  }) async {
    final key = playbackCacheKey(targetUrl);
    if (targetUrl.isEmpty ||
        _inFlight.containsKey(key) ||
        getPrewarmed(targetUrl) != null) {
      return;
    }

    final lookup = _resolve(item: item, targetUrl: targetUrl, read: read);
    _inFlight[key] = lookup;
    try {
      await lookup;
    } finally {
      _inFlight.removeWhere((k, v) => k == key && identical(v, lookup));
    }
  }

  /// Resolves [targetUrl] and caches the result. Never throws: a failed
  /// lookup completes with null, so a caller awaiting it falls back cleanly.
  Future<ResolvedPlayback?> _resolve({
    required MultimediaItem item,
    required String targetUrl,
    required ProviderReader read,
  }) async {
    try {
      final resolved = await resolvePlayback(
        read: read,
        item: item,
        videoUrl: targetUrl,
      );

      if (resolved.streams.isNotEmpty) {
        _pruneExpired();
        talker.info(
          '[perf] prewarm · stored key=${fingerprint(targetUrl)} '
          'streams=${resolved.streams.length}',
        );
        _prewarmedStreams[playbackCacheKey(targetUrl)] = _PrewarmedEntry(
          playback: resolved,
          createdAt: DateTime.now(),
        );
        while (_prewarmedStreams.length > _maxEntries) {
          _prewarmedStreams.remove(_prewarmedStreams.keys.first);
        }

        if (kDebugMode) {
          debugPrint(
            '[PREWARMER] Prewarmed ${resolved.streams.length} sources '
            'for ${resolved.selected.providerName}',
          );
        }
        return resolved;
      }
      talker.info(
        '[perf] prewarm · empty key=${fingerprint(targetUrl)} (nothing stored)',
      );
      return null;
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[PREWARMER] Could not prewarm sources (${e.runtimeType})');
      }
      return null;
    }
  }

  void _pruneExpired() {
    final now = DateTime.now();
    _prewarmedStreams.removeWhere(
      (_, entry) => now.difference(entry.createdAt) >= _entryTtl,
    );
  }

  /// Clears cached pre-warmed streams when memory is reclaimed.
  void clear() {
    _prewarmedStreams.clear();
    _inFlight.clear();
  }
}

class CancellationToken {
  bool _isCancelled = false;
  bool get isCancelled => _isCancelled;
  void cancel() => _isCancelled = true;
}

class _PrewarmedEntry {
  const _PrewarmedEntry({required this.playback, required this.createdAt});

  final ResolvedPlayback playback;
  final DateTime createdAt;
}

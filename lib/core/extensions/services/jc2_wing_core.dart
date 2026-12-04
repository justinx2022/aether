/// The wing.st (Cinejoy) resolve, in Dart, for where the Node sidecar cannot
/// run - Android phones and TVs have no Node, and a Windows PC may not have
/// it installed.
///
/// It does what `assets/plugins/jc2-sidecar.js` does, step for step: fetch the
/// server list, ask every server that is up for the title through the sealed
/// `/g` endpoint, keep the playlists that answer, order them, cache them until
/// their tokens expire. The two pieces Dart cannot do itself - running the
/// site's own `crush.wasm` to seal a request, and AES-GCM-opening the reply -
/// sit behind [Jc2Crypto] (a hidden WebView in the app; a fake in tests).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';



/// Seals wing.st requests and opens their replies.
abstract class Jc2Crypto {
  /// Seals `{path, payload}` the way the site's `crush.wasm` does.
  Future<Jc2Sealed> seal(String pathName, Map<String, String> payload);

  /// Opens a `/g` reply sealed for [sealed]: 12-byte IV then ciphertext.
  Future<String> open(Jc2Sealed sealed, Uint8List reply);
}

/// One sealed request and what is needed to open its reply.
class Jc2Sealed {
  const Jc2Sealed({
    required this.body,
    required this.responseKey,
    required this.keyId,
    required this.ephemeralPublic,
  });

  /// Raw request body; sent as bytes, never re-encoded.
  final Uint8List body;
  final Uint8List responseKey;
  final int keyId;
  final Uint8List ephemeralPublic;
}

/// A minimal HTTP surface, so the resolve can be tested without a network.
abstract class Jc2Http {
  Future<Jc2Response> get(
    Uri url, {
    Map<String, String> headers,
    Duration timeout,
  });

  Future<Jc2Response> head(
    Uri url, {
    Map<String, String> headers,
    Duration timeout,
  });

  Future<Jc2Response> post(
    Uri url, {
    required Uint8List body,
    Map<String, String> headers,
    Duration timeout,
  });
}

class Jc2Response {
  const Jc2Response(this.status, this.body);
  final int status;
  final Uint8List body;
  bool get ok => status >= 200 && status < 300;
}

/// What the player must send with every request for a JC2 stream: several of
/// the site's CDNs answer 404 without the site's own Origin (2026-12-02).
const Map<String, String> kJc2SiteHeaders = {
  'User-Agent':
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36',
  'Origin': 'https://cinejoy.pk',
  'Referer': 'https://cinejoy.pk/',
};

/// Default start order; the viewer can pick any. Polaris is MPEG-TS, which
/// the player can seek; the others are fragmented MP4 (see the sidecar).
const List<String> kJc2ServerOrder = ['Polaris', 'Nebula', 'Light', 'Sirius'];

/// One playable stream, in the sidecar's JSON shape.
class Jc2Stream {
  const Jc2Stream({
    required this.server,
    required this.serverOrder,
    required this.playlist,
    this.captions = const [],
    this.thumbnails,
    this.chapters,
  });

  final String server;
  final int serverOrder;
  final String playlist;
  final List<Object?> captions;
  final Object? thumbnails;
  final Object? chapters;

  Map<String, Object?> toJson() => {
    'server': server,
    'serverOrder': serverOrder,
    'playlist': playlist,
    'captions': captions,
    'thumbnails': thumbnails,
    'chapters': chapters,
    'headers': kJc2SiteHeaders,
  };
}

/// Orders streams by [kJc2ServerOrder]; unknown servers go last.
List<Jc2Stream> orderJc2Streams(List<Jc2Stream> found) {
  int rank(String name) {
    final i = kJc2ServerOrder.indexOf(name);
    return i < 0 ? kJc2ServerOrder.length : i;
  }

  return [...found]..sort((a, b) => rank(a.server) - rank(b.server));
}

/// When a result stops being reusable: 30 minutes, or two minutes before the
/// earliest playlist token expires, whichever comes first.
DateTime jc2CacheUntil(List<Jc2Stream> results, DateTime now) {
  var until = now.add(const Duration(minutes: 30));
  for (final r in results) {
    try {
      final token = Uri.parse(r.playlist).queryParameters['token'];
      if (token == null) continue;
      final part = base64Url.normalize(token.split('.').first);
      final payload = jsonDecode(utf8.decode(base64Url.decode(part)));
      final expires = payload is Map ? payload['expires'] : null;
      if (expires is num) {
        final limit = DateTime.fromMillisecondsSinceEpoch(
          (expires * 1000).round(),
        ).subtract(const Duration(minutes: 2));
        if (limit.isBefore(until)) until = limit;
      }
    } catch (_) {
      // An unreadable token keeps the default.
    }
  }
  return until;
}

/// The resolve itself, with the sidecar's deadlines, cache and coalescing.
class Jc2WingResolver {
  Jc2WingResolver({
    required this.crypto,
    required this.http,
    DateTime Function()? now,
    this.base = 'https://api2.wing.st',
    this.wingTimeout = const Duration(seconds: 7),
    this.playableTimeout = const Duration(seconds: 4),
    this.serversTimeout = const Duration(seconds: 5),
    this.deadline = const Duration(seconds: 9),
  }) : _now = now ?? DateTime.now;

  final Jc2Crypto crypto;
  final Jc2Http http;
  final String base;
  final Duration wingTimeout;
  final Duration playableTimeout;
  final Duration serversTimeout;
  final Duration deadline;
  final DateTime Function() _now;

  final Map<String, ({DateTime until, List<Jc2Stream> results})> _cache = {};
  final Map<String, Future<List<Jc2Stream>>> _inFlight = {};
  ({DateTime at, List<Map<String, Object?>> list})? _servers;

  /// Resolves [kind] (`movie` or `series`) with the sidecar's parameters.
  /// Returns the results and whether they came from the cache.
  Future<({List<Jc2Stream> results, bool cached})> resolve(
    String kind,
    Map<String, String> params,
  ) async {
    final key = [
      kind,
      params['tmdb'] ?? '',
      params['season'] ?? '',
      params['episode'] ?? '',
    ].join('|');
    final hit = _cache[key];
    if (hit != null && hit.until.isAfter(_now())) {
      return (results: hit.results, cached: true);
    }
    final pending = _inFlight[key];
    if (pending != null) return (results: await pending, cached: true);
    final future = _resolveFresh(kind, params);
    _inFlight[key] = future;
    try {
      final results = await future;
      if (results.isNotEmpty) {
        _cache[key] = (until: jc2CacheUntil(results, _now()), results: results);
        if (_cache.length > 200) _cache.remove(_cache.keys.first);
      }
      return (results: results, cached: false);
    } finally {
      _inFlight.remove(key)?.ignore();
    }
  }

  Future<List<Map<String, Object?>>> _serverList() async {
    final cached = _servers;
    if (cached != null &&
        _now().difference(cached.at) < const Duration(minutes: 10)) {
      return cached.list;
    }
    try {
      final r = await http.get(
        Uri.parse('$base/servers'),
        timeout: serversTimeout,
      );
      final decoded = jsonDecode(utf8.decode(r.body));
      final list = (decoded is Map ? decoded['servers'] : decoded) as List;
      final servers = [
        for (final s in list)
          if (s is Map) Map<String, Object?>.from(s),
      ];
      _servers = (at: _now(), list: servers);
      return servers;
    } catch (_) {
      if (cached != null) return cached.list;
      rethrow;
    }
  }

  Future<List<Jc2Stream>> _resolveFresh(
    String kind,
    Map<String, String> params,
  ) async {
    final servers = await _serverList();
    final found = <Jc2Stream>[];
    final work = Future.wait([
      for (final srv in servers)
        if (srv['status'] == 'ok') _tryServer(srv, kind, params, found),
    ]);
    // Answer with what is in by the deadline rather than wait on a straggler.
    await Future.any<void>([work, Future<void>.delayed(deadline)]);
    return orderJc2Streams(List.of(found));
  }

  Future<void> _tryServer(
    Map<String, Object?> srv,
    String kind,
    Map<String, String> params,
    List<Jc2Stream> found,
  ) async {
    try {
      final name = '${srv['name']}';
      final sealed = await crypto.seal('/$name/$kind', params);
      final reply = await http.post(
        Uri.parse('$base/g'),
        body: sealed.body,
        headers: const {'Content-Type': 'text/plain;charset=UTF-8'},
        timeout: wingTimeout,
      );
      if (!reply.ok) return;
      final res = jsonDecode(await crypto.open(sealed, reply.body));
      if (res is! Map || res['status'] != 200) return;
      final data = res['data'];
      final rawStream = data is Map ? data['stream'] : null;
      final stream = rawStream is List
          ? (rawStream.isEmpty ? null : rawStream.first)
          : rawStream;
      if (stream is! Map) return;
      final playlist = stream['playlist'];
      if (playlist is! String || playlist.isEmpty) return;
      if (!await _playable(playlist)) return;
      found.add(
        Jc2Stream(
          server: name,
          serverOrder: (srv['serverOrder'] as num?)?.toInt() ?? 0,
          playlist: playlist,
          captions: stream['captions'] is List
              ? List<Object?>.from(stream['captions'] as List)
              : const [],
          thumbnails: stream['thumbnails'],
          chapters: stream['chapters'],
        ),
      );
    } catch (_) {
      // That server failed or timed out; the others still count.
    }
  }

  Future<bool> _playable(String url) async {
    final uri = Uri.parse(url);
    try {
      final head = await http.head(
        uri,
        headers: kJc2SiteHeaders,
        timeout: playableTimeout,
      );
      if (head.ok) return true;
    } catch (_) {}
    try {
      final r = await http.get(
        uri,
        headers: {...kJc2SiteHeaders, 'Range': 'bytes=0-2048'},
        timeout: playableTimeout,
      );
      return r.status == 200 || r.status == 206;
    } catch (_) {
      return false;
    }
  }
}

/// The sidecar's `/resolve` reply body for [results].
Map<String, Object?> jc2ResolveReply(List<Jc2Stream> results, bool cached) => {
  'ok': results.isNotEmpty,
  'cached': cached,
  'results': [for (final r in results) r.toJson()],
  'result': results.isEmpty ? null : results.first.toJson(),
};

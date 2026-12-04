import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:aether/core/extensions/services/jc2_inapp_server.dart';
import 'package:aether/core/extensions/services/jc2_wing_core.dart';
import 'package:flutter_test/flutter_test.dart';

/// "Seals" by tagging the body with the path, and "opens" by returning the
/// reply as text: enough to drive the resolve without the site's module.
class _FakeCrypto implements Jc2Crypto {
  int seals = 0;

  @override
  Future<Jc2Sealed> seal(String pathName, Map<String, String> payload) async {
    seals++;
    return Jc2Sealed(
      body: Uint8List.fromList(utf8.encode(pathName)),
      responseKey: Uint8List(32),
      keyId: 1,
      ephemeralPublic: Uint8List(65),
    );
  }

  @override
  Future<String> open(Jc2Sealed sealed, Uint8List reply) async =>
      utf8.decode(reply);
}

class _FakeHttp implements Jc2Http {
  _FakeHttp(this.playlists, {this.dead = const {}, this.slow = const {}});

  /// Server name -> playlist it hands out.
  final Map<String, String> playlists;

  /// Playlists whose HEAD/GET fail (not playable).
  final Set<String> dead;

  /// Servers whose `/g` reply never comes.
  final Set<String> slow;

  final List<Map<String, String>> playableHeaders = [];

  Jc2Response _json(Object o) =>
      Jc2Response(200, Uint8List.fromList(utf8.encode(jsonEncode(o))));

  @override
  Future<Jc2Response> get(
    Uri url, {
    Map<String, String> headers = const {},
    Duration timeout = const Duration(seconds: 10),
  }) async {
    if (url.path == '/servers') {
      return _json({
        'servers': [
          for (final name in ['Light', 'Nebula', 'Sirius', 'Polaris', 'Down'])
            {'name': name, 'status': name == 'Down' ? 'down' : 'ok'},
        ],
      });
    }
    playableHeaders.add(headers);
    return Jc2Response(dead.contains('$url') ? 404 : 206, Uint8List(0));
  }

  @override
  Future<Jc2Response> head(
    Uri url, {
    Map<String, String> headers = const {},
    Duration timeout = const Duration(seconds: 10),
  }) async {
    playableHeaders.add(headers);
    return Jc2Response(dead.contains('$url') ? 404 : 200, Uint8List(0));
  }

  @override
  Future<Jc2Response> post(
    Uri url, {
    required Uint8List body,
    Map<String, String> headers = const {},
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final path = utf8.decode(body); // "/Nebula/series"
    final name = path.split('/')[1];
    if (slow.contains(name)) return Completer<Jc2Response>().future;
    final playlist = playlists[name];
    if (playlist == null) return _json({'status': 404, 'error': 'Not Found'});
    return _json({
      'status': 200,
      'data': {
        'stream': [
          {'type': 'hls', 'playlist': playlist, 'captions': []},
        ],
      },
    });
  }
}

String _token(DateTime expires) {
  final payload = base64Url
      .encode(
        utf8.encode(
          jsonEncode({'expires': expires.millisecondsSinceEpoch ~/ 1000}),
        ),
      )
      .replaceAll('=', '');
  return '$payload.sig';
}

void main() {
  const params = {'tmdb': '291084', 'season': '2', 'episode': '1'};

  test('returns every playable server in the default order', () async {
    final http = _FakeHttp({
      'Light': 'https://l/x.m3u8',
      'Nebula': 'https://n/master.m3u8',
      'Polaris': 'https://p/1080p.m3u8',
      'Sirius': 'https://s/1.m3u8',
    }, dead: {'https://l/x.m3u8'});
    final resolver = Jc2WingResolver(crypto: _FakeCrypto(), http: http);

    final out = await resolver.resolve('series', params);

    expect(out.cached, isFalse);
    expect([for (final r in out.results) r.server], [
      'Polaris',
      'Nebula',
      'Sirius',
    ]);
    // The playability check carries the site's Origin, or some CDNs 404.
    expect(
      http.playableHeaders.every((h) => h['Origin'] == 'https://cinejoy.pk'),
      isTrue,
    );
  });

  test('every result tells the player to send the site headers', () {
    final reply = jc2ResolveReply([
      const Jc2Stream(server: 'Polaris', serverOrder: 0, playlist: 'https://p'),
    ], false);
    final first = (reply['results'] as List).first as Map;
    expect(reply['ok'], isTrue);
    expect((first['headers'] as Map)['Origin'], 'https://cinejoy.pk');
    expect(reply['result'], isNotNull);
  });

  test('a repeat is served from the cache until the token is nearly due',
      () async {
    var now = DateTime(2026, 12, 4, 10);
    final playlist =
        'https://p/1080p.m3u8?token=${_token(now.add(const Duration(hours: 1)))}';
    final crypto = _FakeCrypto();
    final resolver = Jc2WingResolver(
      crypto: crypto,
      http: _FakeHttp({'Polaris': playlist}),
      now: () => now,
    );

    await resolver.resolve('series', params);
    final sealsAfterFirst = crypto.seals;
    now = now.add(const Duration(minutes: 29));
    expect((await resolver.resolve('series', params)).cached, isTrue);
    expect(crypto.seals, sealsAfterFirst);

    // Past 30 minutes (and well before the hour's token runs out) it resolves
    // again rather than hand out a link close to expiry.
    now = now.add(const Duration(minutes: 2));
    expect((await resolver.resolve('series', params)).cached, isFalse);
  });

  test('the cache never outlives a token that expires sooner', () {
    final now = DateTime(2026, 12, 4, 10);
    final soon =
        'https://p/x.m3u8?token=${_token(now.add(const Duration(minutes: 10)))}';
    final until = jc2CacheUntil([
      Jc2Stream(server: 'Polaris', serverOrder: 0, playlist: soon),
    ], now);
    expect(until, now.add(const Duration(minutes: 8)));
  });

  test('simultaneous requests for one episode share one lookup', () async {
    final crypto = _FakeCrypto();
    final resolver = Jc2WingResolver(
      crypto: crypto,
      http: _FakeHttp({'Polaris': 'https://p/a.m3u8'}),
    );
    final both = await Future.wait([
      resolver.resolve('series', params),
      resolver.resolve('series', params),
    ]);
    expect(both[0].results.single.playlist, 'https://p/a.m3u8');
    expect(both[1].results.single.playlist, 'https://p/a.m3u8');
    // One seal per server that is up (four), not eight.
    expect(crypto.seals, 4);
  });

  test('a server that never answers does not hold the rest past the deadline',
      () async {
    final resolver = Jc2WingResolver(
      crypto: _FakeCrypto(),
      http: _FakeHttp({'Nebula': 'https://n/m.m3u8'}, slow: {'Sirius'}),
      deadline: const Duration(milliseconds: 200),
    );
    final watch = Stopwatch()..start();
    final out = await resolver.resolve('series', params);
    expect(out.results.single.server, 'Nebula');
    expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
  });

  test('the in-app server answers /health and /resolve like the sidecar',
      () async {
    final server = Jc2InAppServer(
      Jc2WingResolver(
        crypto: _FakeCrypto(),
        http: _FakeHttp({'Polaris': 'https://p/1080p.m3u8'}),
      ),
    );
    final port = await server.start();
    expect(port, isNotNull);
    final client = HttpClient();
    try {
      Future<Map<String, dynamic>> get(String path) async {
        final res = await (await client.getUrl(
          Uri.parse('http://127.0.0.1:$port$path'),
        )).close();
        return jsonDecode(await res.transform(utf8.decoder).join())
            as Map<String, dynamic>;
      }

      final health = await get('/health');
      expect(health['sidecar'], 'jc2');
      expect(health['version'], greaterThanOrEqualTo(4));

      final resolved = await get(
        '/resolve?kind=series&tmdb=291084&season=2&episode=1&title=X',
      );
      expect(resolved['ok'], isTrue);
      expect((resolved['results'] as List).single['server'], 'Polaris');

      final missing = await get('/resolve?kind=movie');
      expect(missing['ok'], isFalse);
    } finally {
      client.close(force: true);
      await server.stop();
    }
  });
}

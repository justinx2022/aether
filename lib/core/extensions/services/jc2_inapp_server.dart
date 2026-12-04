import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'jc2_wing_core.dart';

/// The Node sidecar's HTTP face, served from inside the app.
///
/// The JC2 plugin asks `http://127.0.0.1:8791-8795/resolve` for a title and
/// knows nothing of what answers. On Android (and on a PC without Node) this
/// server answers instead of `jc2-sidecar.js`, with the same `/health` and
/// `/resolve` shapes, so the plugin works unchanged on every platform.
class Jc2InAppServer {
  Jc2InAppServer(this.resolver);

  static const ports = [8791, 8792, 8793, 8794, 8795];

  /// Same version the current Node sidecar reports, so the plugin prefers
  /// this server over a stale copy of either kind.
  static const version = 4;

  final Jc2WingResolver resolver;
  HttpServer? _server;

  int? get port => _server?.port;

  /// Binds the first free port. Returns it, or null when every port is taken.
  Future<int?> start() async {
    if (_server != null) return _server!.port;
    for (final p in ports) {
      try {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, p);
        _server = server;
        server.listen(_handle, onError: (Object _) {});
        if (kDebugMode) debugPrint('[jc2-inapp] listening on $p');
        return p;
      } on SocketException {
        // Taken; try the next.
      }
    }
    return null;
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
  }

  Future<void> _handle(HttpRequest request) async {
    final res = request.response;
    try {
      final path = request.uri.path;
      if (path == '/health') {
        return await _send(res, 200, {
          'ok': true,
          'ready': true,
          'sidecar': 'jc2',
          'version': version,
          'pid': pid,
          'inApp': true,
        });
      }
      if (path != '/resolve') {
        return await _send(res, 404, {'ok': false, 'error': 'not found'});
      }
      final q = request.uri.queryParameters;
      final kind = q['kind'] == 'series' ? 'series' : 'movie';
      final tmdb = q['tmdb'];
      if (tmdb == null || tmdb.isEmpty) {
        return await _send(res, 400, {'ok': false, 'error': 'missing tmdb'});
      }
      final params = kind == 'series'
          ? {
              'tmdb': tmdb,
              'season': q['season'] ?? '1',
              'episode': q['episode'] ?? '1',
              'title': ?q['title'],
            }
          : {'tmdb': tmdb, 'title': ?q['title']};
      final out = await resolver.resolve(kind, params);
      return await _send(res, 200, jc2ResolveReply(out.results, out.cached));
    } catch (e) {
      return await _send(res, 200, {'ok': false, 'error': '$e'});
    }
  }

  Future<void> _send(HttpResponse res, int status, Object body) async {
    res.statusCode = status;
    res.headers.contentType = ContentType.json;
    res.write(jsonEncode(body));
    await res.close();
  }
}

/// [Jc2Http] on dart:io.
class Jc2IoHttp implements Jc2Http {
  Jc2IoHttp() : _client = HttpClient()..connectionTimeout = _connect;

  static const _connect = Duration(seconds: 6);
  final HttpClient _client;

  Future<Jc2Response> _send(
    String method,
    Uri url,
    Map<String, String> headers,
    Uint8List? body,
    Duration timeout,
  ) async {
    Future<Jc2Response> run() async {
      final req = await _client.openUrl(method, url);
      headers.forEach(req.headers.set);
      if (body != null) {
        req.contentLength = body.length;
        req.add(body);
      }
      final res = await req.close();
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in res) {
        bytes.add(chunk);
      }
      return Jc2Response(res.statusCode, bytes.takeBytes());
    }

    return run().timeout(timeout);
  }

  @override
  Future<Jc2Response> get(
    Uri url, {
    Map<String, String> headers = const {},
    Duration timeout = const Duration(seconds: 10),
  }) => _send('GET', url, headers, null, timeout);

  @override
  Future<Jc2Response> head(
    Uri url, {
    Map<String, String> headers = const {},
    Duration timeout = const Duration(seconds: 10),
  }) => _send('HEAD', url, headers, null, timeout);

  @override
  Future<Jc2Response> post(
    Uri url, {
    required Uint8List body,
    Map<String, String> headers = const {},
    Duration timeout = const Duration(seconds: 10),
  }) => _send('POST', url, headers, body, timeout);
}

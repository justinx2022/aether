import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'jc2_inapp_server.dart';
import 'jc2_webview_crypto.dart';
import 'jc2_wing_core.dart';

/// Manages the JC2 wing.st resolver sidecar: a zero-dependency Node script
/// (`assets/plugins/jc2-sidecar.js`) that seals requests with the bundled
/// `crush.wasm` module and decrypts wing.st's AES-256-GCM responses.
///
/// Aether's QuickJS engine cannot run WASM or WebCrypto, so the sealing and
/// decryption happen in this Node child process, which the JC2 plugin then
/// reaches over HTTP on 127.0.0.1:8791-8795.
class Jc2SidecarService {
  static const _ports = [8791, 8792, 8793, 8794, 8795];
  static const _scriptAsset = 'assets/plugins/jc2-sidecar.js';
  static const _wasmAsset = 'assets/plugins/crush.wasm';
  static const _maxRestarts = 3;

  Process? _process;
  StreamSubscription<String>? _stdoutSub;
  StreamSubscription<String>? _stderrSub;
  int _activePort = _ports.first;
  int _restartCount = 0;
  bool _started = false;
  bool _disposed = false;

  /// The in-app resolver, when Node is not available (always on Android).
  Jc2InAppServer? _inApp;
  Jc2WebViewCrypto? _inAppCrypto;

  /// Whether the in-app resolver is the one answering.
  bool get isInApp => _inApp?.port != null;

  /// HTTP client for talking to the sidecar on 127.0.0.1.
  ///
  /// This must never route through the system proxy: on machines with an
  /// `HTTP_PROXY` set, dart:io's default `findProxyFromEnvironment` would send
  /// the localhost health/resolve requests to the proxy, which typically
  /// refuses direct-IP access ("Direct IP access is not allowed") and the
  /// sidecar would never be seen as healthy. A `DIRECT`-only client keeps the
  /// whole loopback conversation off the proxy.
  late final http.Client _client = IOClient(
    HttpClient()..findProxy = (_) => 'DIRECT',
  );

  /// Base URL the sidecar listens on (or will listen on).
  String get baseUrl => 'http://127.0.0.1:$_activePort';

  /// Whether a Node child process is currently alive.
  bool get isRunning => _process != null;

  /// Extracts the sidecar script + wasm to `<appSupport>/jc2/` and starts the
  /// Node process. Safe to call repeatedly; only starts once.
  Future<void> ensureStarted() async {
    if (_started || _disposed) return;
    _started = true;
    // Android and iOS have no Node: resolve in the app from the start.
    if (Platform.isAndroid || Platform.isIOS) {
      await _startInApp();
      return;
    }
    try {
      final dir = await _ensureDir();
      await _extractAssets(dir);
      await _spawn(dir);
    } on ProcessException catch (e) {
      // No Node on this PC (most viewers' machines): same resolve, in the app.
      if (kDebugMode) debugPrint('[jc2-sidecar] node unavailable: ${e.message}');
      await _startInApp();
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[jc2-sidecar] failed to start: $e');
      }
    }
  }

  /// Serves the sidecar's `/health` and `/resolve` from inside the app, with
  /// the site's `crush.wasm` run in a hidden WebView. See [Jc2InAppServer].
  Future<void> _startInApp() async {
    if (_inApp != null || _disposed) return;
    try {
      final crypto = Jc2WebViewCrypto();
      _inAppCrypto = crypto;
      final server = Jc2InAppServer(
        Jc2WingResolver(crypto: crypto, http: Jc2IoHttp()),
      );
      final port = await server.start();
      if (port == null) {
        if (kDebugMode) debugPrint('[jc2-inapp] no free port');
        return;
      }
      _inApp = server;
      _activePort = port;
      // On a PC without Node, load the module now so the first title does
      // not pay for it. Never on Android or iOS: the hidden WebView is a
      // whole browser process, and starting one seconds after launch on a
      // low-memory TV can get the app killed. There it starts the first
      // time a JC2 title is resolved.
      if (!Platform.isAndroid && !Platform.isIOS) {
        unawaited(
          crypto.ensureReady().catchError((Object e) {
            if (kDebugMode) debugPrint('[jc2-inapp] WebView failed: $e');
          }),
        );
      }
    } catch (e) {
      if (kDebugMode) debugPrint('[jc2-inapp] failed to start: $e');
    }
  }

  Future<Directory> _ensureDir() async {
    final appDir = await getApplicationSupportDirectory();
    final dir = Directory(p.join(appDir.path, 'jc2'));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<void> _extractAssets(Directory dir) async {
    final scriptFile = File(p.join(dir.path, 'jc2-sidecar.js'));
    final wasmFile = File(p.join(dir.path, 'crush.wasm'));

    // Load the script, preferring rootBundle (bundled app asset) with a plain
    // File fallback for `flutter run` from source, matching
    // PluginStorageService._ensureBuiltinPlugins.
    String scriptContent;
    try {
      scriptContent = await rootBundle.loadString(_scriptAsset);
    } catch (_) {
      final f = File(_scriptAsset);
      scriptContent = await f.exists() ? await f.readAsString() : '';
    }
    if (scriptContent.isNotEmpty &&
        (!await scriptFile.exists() ||
            await scriptFile.readAsString() != scriptContent)) {
      await scriptFile.writeAsString(scriptContent);
    }

    Uint8List wasmBytes;
    try {
      final data = await rootBundle.load(_wasmAsset);
      wasmBytes = data.buffer.asUint8List(
        data.offsetInBytes,
        data.lengthInBytes,
      );
    } catch (_) {
      final f = File(_wasmAsset);
      wasmBytes = await f.exists() ? await f.readAsBytes() : Uint8List(0);
    }
    if (wasmBytes.isNotEmpty &&
        (!await wasmFile.exists() ||
            !_bytesEqual(await wasmFile.readAsBytes(), wasmBytes))) {
      await wasmFile.writeAsBytes(wasmBytes);
    }
  }

  bool _bytesEqual(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// Clears sidecars left behind by earlier app runs.
  ///
  /// Before 2026-12-02 the sidecar did not exit with the app, so every run
  /// left a node process holding a port, and the plugin, which tries the
  /// ports in order, kept reaching the oldest one. A current copy is asked
  /// to exit over `/shutdown`. One too old to have that endpoint (its
  /// `/health` carries no `sidecar` field) is stopped by its script path,
  /// which is this app's own data folder.
  Future<void> _retireStaleCopies(String scriptPath) async {
    var sawOldCopy = false;
    for (final port in _ports) {
      try {
        final resp = await _client
            .get(Uri.parse('http://127.0.0.1:$port/health'))
            .timeout(const Duration(milliseconds: 400));
        final body = jsonDecode(resp.body);
        if (body is! Map) continue;
        if (body['sidecar'] == 'jc2') {
          await _client
              .get(Uri.parse('http://127.0.0.1:$port/shutdown'))
              .timeout(const Duration(milliseconds: 400));
        } else if (body['ok'] == true && body.containsKey('ready')) {
          sawOldCopy = true;
        }
      } catch (_) {
        // Nothing listening there.
      }
    }
    if (!sawOldCopy || !Platform.isWindows) return;
    final escaped = scriptPath.replaceAll("'", "''");
    try {
      await Process.run('powershell', [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        "Get-CimInstance Win32_Process -Filter \"name='node.exe'\" | "
            "Where-Object { \$_.CommandLine -like '*$escaped*' } | "
            'ForEach-Object { Stop-Process -Id \$_.ProcessId -Force }',
      ]).timeout(const Duration(seconds: 8));
    } catch (e) {
      if (kDebugMode) debugPrint('[jc2-sidecar] could not clear old copies: $e');
    }
  }

  Future<void> _spawn(Directory dir) async {
    final scriptPath = p.join(dir.path, 'jc2-sidecar.js');
    if (_restartCount == 0) await _retireStaleCopies(scriptPath);
    // The sidecar watches this pid and exits when the app does.
    final process = await Process.start('node', [
      scriptPath,
      '--parent-pid',
      '$pid',
    ]);
    _process = process;

    _stdoutSub = process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
      if (kDebugMode) debugPrint('[jc2-sidecar] $line');
    });
    _stderrSub = process.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
      if (kDebugMode) debugPrint('[jc2-sidecar] $line');
    });

    unawaited(process.exitCode.then((code) {
      _process = null;
      if (_disposed) return;
      if (_restartCount < _maxRestarts) {
        _restartCount++;
        if (kDebugMode) {
          debugPrint(
            '[jc2-sidecar] exited ($code) - restart $_restartCount/$_maxRestarts',
          );
        }
        Future<void>.delayed(const Duration(milliseconds: 800), () async {
          if (_disposed) return;
          try {
            await _spawn(dir);
          } catch (e) {
            if (kDebugMode) debugPrint('[jc2-sidecar] restart failed: $e');
          }
        });
      }
    }));

    await _waitHealthy();
  }

  Future<void> _waitHealthy() async {
    for (var i = 0; i < 20; i++) {
      for (final port in _ports) {
        try {
          final resp = await _client
              .get(Uri.parse('http://127.0.0.1:$port/health'))
              .timeout(const Duration(milliseconds: 400));
          if (resp.statusCode == 200) {
            final body = jsonDecode(resp.body) as Map<String, dynamic>;
            if (body['ok'] == true && body['ready'] == true) {
              _activePort = port;
              if (kDebugMode) {
                debugPrint('[jc2-sidecar] healthy on port $port');
              }
              return;
            }
          }
        } catch (_) {
          // Port not up yet; try the next one.
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    if (kDebugMode) {
      debugPrint('[jc2-sidecar] not healthy after retries');
    }
  }

  /// Convenience resolve against the sidecar. Returns the parsed JSON body on
  /// success (`ok == true`), otherwise null. The JC2 plugin performs its own
  /// resolve over HTTP; this is a convenience for tests and tooling.
  Future<Map<String, dynamic>?> resolve({
    required String kind,
    required String tmdb,
    String? season,
    String? episode,
    String? title,
  }) async {
    final query = <String, String>{
      'kind': kind,
      'tmdb': tmdb,
      'season': ?season,
      'episode': ?episode,
      'title': ?title,
    };
    try {
      final resp = await _client
          .get(Uri.parse('$baseUrl/resolve').replace(queryParameters: query))
          .timeout(const Duration(seconds: 20));
      if (resp.statusCode != 200) return null;
      final body = jsonDecode(resp.body) as Map<String, dynamic>;
      return body['ok'] == true ? body : null;
    } catch (e) {
      if (kDebugMode) debugPrint('[jc2-sidecar] resolve failed: $e');
      return null;
    }
  }

  /// Stops the child process. Called at app teardown.
  Future<void> dispose() async {
    _disposed = true;
    await _inApp?.stop();
    _inApp = null;
    await _inAppCrypto?.dispose();
    _inAppCrypto = null;
    await _stdoutSub?.cancel();
    await _stderrSub?.cancel();
    _stdoutSub = null;
    _stderrSub = null;
    _client.close();
    try {
      _process?.kill();
    } catch (_) {}
    _process = null;
  }
}

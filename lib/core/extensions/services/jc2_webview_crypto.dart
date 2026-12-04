import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../../network/cloudflare_bypass.dart';
import 'jc2_wing_core.dart';
import 'package:aether/core/diagnostics/crash_report.dart';

/// [Jc2Crypto] on a hidden WebView.
///
/// The app's QuickJS engine has neither WebAssembly nor WebCrypto, and Android
/// has no Node to run the sidecar. The system WebView has both, so the site's
/// own `crush.wasm` seals each request here and WebCrypto opens the reply -
/// the same two steps `jc2-sidecar.js` performs in Node, byte for byte. All
/// networking stays in Dart; the page only does arithmetic.
class Jc2WebViewCrypto implements Jc2Crypto {
  static const _wasmAsset = 'assets/plugins/crush.wasm';

  HeadlessInAppWebView? _view;
  InAppWebViewController? _controller;
  Future<void>? _ready;

  /// Starts the page and loads the module. Safe to call more than once.
  Future<void> ensureReady() => _ready ??= _start();

  Future<void> _start() async {
    final data = await rootBundle.load(_wasmAsset);
    final wasm = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    final loaded = Completer<void>();
    final view = HeadlessInAppWebView(
      // On Windows, the app's own writable WebView2 data folder (the default
      // one under Program Files is not); null elsewhere.
      webViewEnvironment: await CloudflareBypass.instance.cookieEnvironment(),
      // A secure origin, so `crypto.subtle` exists.
      initialData: InAppWebViewInitialData(
        data: _page,
        baseUrl: WebUri('https://localhost/'),
      ),
      initialSettings: InAppWebViewSettings(javaScriptEnabled: true),
      onWebViewCreated: (c) => _controller = c,
      onLoadStop: (c, _) {
        if (!loaded.isCompleted) loaded.complete();
      },
      onConsoleMessage: (_, _) {},
    );
    _view = view;
    StartupTrail.instance.step('jc2 webview starting');
    await view.run().timeout(const Duration(seconds: 20));
    StartupTrail.instance.step('jc2 webview running');
    await loaded.future.timeout(const Duration(seconds: 20));
    final result = await _call('return await jc2Init(w);', {
      'w': base64Encode(wasm),
    });
    if (result != true) {
      throw StateError('crush.wasm did not load in the WebView: $result');
    }
  }

  Future<Object?> _call(String body, Map<String, Object?> args) async {
    final controller = _controller;
    if (controller == null) throw StateError('WebView not ready');
    final result = await controller.callAsyncJavaScript(
      functionBody: body,
      arguments: args,
    );
    if (result == null) throw StateError('no result from the WebView');
    if (result.error != null) throw StateError(result.error!);
    return result.value;
  }

  @override
  Future<Jc2Sealed> seal(String pathName, Map<String, String> payload) async {
    await ensureReady();
    final raw = await _call('return jc2Seal(p, j);', {
      'p': pathName,
      'j': jsonEncode(payload),
    });
    final m = jsonDecode(raw as String) as Map<String, dynamic>;
    return Jc2Sealed(
      body: base64Decode(m['body'] as String),
      responseKey: base64Decode(m['responseKey'] as String),
      keyId: (m['keyId'] as num).toInt(),
      ephemeralPublic: base64Decode(m['ephemeralPublic'] as String),
    );
  }

  @override
  Future<String> open(Jc2Sealed sealed, Uint8List reply) async {
    await ensureReady();
    final text = await _call('return await jc2Open(k, i, e, b);', {
      'k': base64Encode(sealed.responseKey),
      'i': sealed.keyId,
      'e': base64Encode(sealed.ephemeralPublic),
      'b': base64Encode(reply),
    });
    return text as String;
  }

  Future<void> dispose() async {
    try {
      await _view?.dispose();
    } catch (e) {
      if (kDebugMode) debugPrint('[jc2-webview] dispose: $e');
    }
    _view = null;
    _controller = null;
    _ready = null;
  }

  /// The page: the sidecar's `seal` and response decrypt, for a browser.
  static const String _page = r'''<!doctype html><html><head><meta charset="utf-8"></head><body><script>
"use strict";
var wasm = null;
var enc = new TextEncoder(), dec = new TextDecoder();
function b64(u8) {
  var s = "";
  for (var i = 0; i < u8.length; i += 0x8000) {
    s += String.fromCharCode.apply(null, u8.subarray(i, i + 0x8000));
  }
  return btoa(s);
}
function unb64(s) {
  var b = atob(s), u = new Uint8Array(b.length);
  for (var i = 0; i < b.length; i++) u[i] = b.charCodeAt(i);
  return u;
}
async function jc2Init(wasmB64) {
  var inst = await WebAssembly.instantiate(unb64(wasmB64), {});
  wasm = inst.instance.exports;
  return true;
}
function jc2Seal(pathName, payloadJson) {
  var r = enc.encode(JSON.stringify({ path: pathName, payload: JSON.parse(payloadJson) }));
  var nonce = new Uint8Array(44);
  crypto.getRandomValues(nonce);
  var outLen = r.byteLength + 512;
  var a = wasm.alloc(r.byteLength), f = wasm.alloc(nonce.length), b = wasm.alloc(outLen);
  try {
    var mem = new Uint8Array(wasm.memory.buffer);
    mem.set(r, a); mem.set(nonce, f);
    var t = wasm.seal_request(a, r.byteLength, f, nonce.length, b, outLen);
    mem = new Uint8Array(wasm.memory.buffer);
    var u = mem.slice(b, b + t);
    return JSON.stringify({
      responseKey: b64(u.slice(0, 32)),
      keyId: u[32],
      ephemeralPublic: b64(u.slice(33, 98)),
      body: b64(u.slice(98))
    });
  } finally {
    wasm.dealloc(a, r.byteLength);
    wasm.dealloc(f, nonce.length);
    wasm.dealloc(b, outLen);
  }
}
function aad(keyId, ephem) {
  var e = enc.encode("lumen-gate-v2");
  var out = new Uint8Array(e.length + 3 + ephem.length);
  out.set(e);
  out.set([0, 2, keyId], e.length);
  out.set(ephem, e.length + 3);
  return out;
}
async function jc2Open(keyB64, keyId, ephemB64, bufB64) {
  var buf = unb64(bufB64);
  var key = await crypto.subtle.importKey("raw", unb64(keyB64), "AES-GCM", false, ["decrypt"]);
  var pt = await crypto.subtle.decrypt(
    { name: "AES-GCM", iv: buf.slice(0, 12), additionalData: aad(keyId, unb64(ephemB64)), tagLength: 128 },
    key,
    buf.slice(12)
  );
  return dec.decode(pt);
}
</script></body></html>''';
}

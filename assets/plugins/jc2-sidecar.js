// jc2-sidecar.js — wing.st (cinejoy) stream resolver sidecar for Aether.
// Node >= 20, zero dependencies. HTTP server on 127.0.0.1 (ports 8791-8795).
//
// Endpoints:
//   GET /health                                  -> {"ok":true,"ready":bool,"sidecar":"jc2","version":N,"pid":N}
//   GET /shutdown                                -> exits (an older copy is told to make way)
//   GET /resolve?kind=movie&tmdb=550&title=...   -> {"ok":true,"result":{server,playlist,captions,thumbnails,chapters}}
//   GET /resolve?kind=series&tmdb=1399&season=1&episode=1&title=...
//
// Protocol source of truth: cinejoy teardown (api2.wing.st), verified live 2026-12-01.
'use strict';

const http = require('http');
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');

const BASE = 'https://api2.wing.st';
const PORTS = [8791, 8792, 8793, 8794, 8795];
const VERSION = 4;

// Server order, best first. Measured 2026-12-02 through the app's proxy with
// its own libmpv: Nebula and Polaris start in about 3 s and buffer minutes
// ahead; Light starts in about 10 s; Sirius (ru.ferb.st) answers parallel
// requests with 503 and can stall at 0:00. Every server that has the title is
// returned - the viewer chooses in the source list (or before playing, with
// that setting on) - and this order only decides what starts by default.
// Polaris leads because it is MPEG-TS: the player's FFmpeg seeks it fine,
// while it cannot seek the fragmented-MP4 servers (Nebula, Light, Sirius) -
// a resume or a skip there stalls (measured 2026-12-03). It also buffered the
// most. The player falls over to the next server when a seek stalls.
const SERVER_ORDER = ['Polaris', 'Nebula', 'Light', 'Sirius'];

function pickServers(found) {
  const rank = (name) => {
    const i = SERVER_ORDER.indexOf(name);
    return i < 0 ? SERVER_ORDER.length : i;
  };
  return found.slice().sort((a, b) => rank(a.server) - rank(b.server));
}

// The site's own origin. Several of its CDNs (Sirius on ru.ferb.st, newer
// Nebula titles) answer 404 to any request without it - master playlist,
// variants and segments alike - which is why a title can play on the site and
// not in the app. Verified 2026-12-02: Sirius needs Origin, Nebula takes
// either; streams that never needed it still answer 200 with it.
const SITE_HEADERS = {
  'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36',
  Origin: 'https://cinejoy.pk',
  Referer: 'https://cinejoy.pk/',
};

// Deadlines. One slow wing.st server used to hold the whole answer (there
// were no timeouts at all), which is what made a resolve take 15 s and more.
const WING_TIMEOUT_MS = 7000;
const PLAYABLE_TIMEOUT_MS = 4000;
const SERVERS_TIMEOUT_MS = 5000;
const RESOLVE_DEADLINE_MS = 9000;

// Resolved playlists are reused for a while: the details screen, the player
// and an engine hand-off all ask for the same episode within seconds.
const CACHE_MAX_MS = 30 * 60 * 1000;
const TOKEN_MARGIN_MS = 2 * 60 * 1000;
const cache = new Map(); // key -> { until, results }
const inFlight = new Map(); // key -> Promise<results>
let serversCache = null; // { at, list }
const enc = new TextEncoder();
const dec = new TextDecoder();
const J = (o) => o.buffer.slice(o.byteOffset, o.byteOffset + o.byteLength);

let wasm = null;

async function loadWasm() {
  // Prefer the bundled copy next to this script; fall back to fetching it.
  const local = path.join(__dirname, 'crush.wasm');
  let bytes;
  try {
    bytes = fs.readFileSync(local);
  } catch {
    const r = await fetch(BASE + '/crush.wasm', { cache: 'no-cache' });
    bytes = Buffer.from(await r.arrayBuffer());
    try { fs.writeFileSync(local, bytes); } catch { /* read-only dir is fine */ }
  }
  const inst = await WebAssembly.instantiate(bytes, {});
  wasm = inst.instance.exports;
}

async function seal(pathName, payload) {
  const r = enc.encode(JSON.stringify({ path: pathName, payload }));
  const nonce = new Uint8Array(44);
  crypto.getRandomValues(nonce);
  const outLen = r.byteLength + 512;
  const a = wasm.alloc(r.byteLength), f = wasm.alloc(nonce.length), b = wasm.alloc(outLen);
  try {
    let mem = new Uint8Array(wasm.memory.buffer);
    mem.set(r, a); mem.set(nonce, f);
    const t = wasm.seal_request(a, r.byteLength, f, nonce.length, b, outLen);
    mem = new Uint8Array(wasm.memory.buffer);
    const u = mem.slice(b, b + t);
    return {
      responseKey: u.slice(0, 32),
      keyId: u[32],
      ephemeralPublic: u.slice(33, 98),
      body: u.slice(98),
    };
  } finally {
    wasm.dealloc(a, r.byteLength);
    wasm.dealloc(f, nonce.length);
    wasm.dealloc(b, outLen);
  }
}

function aad(keyId, ephem) {
  const e = enc.encode('lumen-gate-v2');
  const out = new Uint8Array(e.length + 3 + ephem.length);
  out.set(e);
  out.set([0, 2, keyId], e.length);
  out.set(ephem, e.length + 3);
  return out;
}

async function wingPost(pathName, params) {
  const s = await seal(pathName, params);
  const resp = await fetch(BASE + '/g', {
    method: 'POST',
    signal: AbortSignal.timeout(WING_TIMEOUT_MS),
    headers: { 'Content-Type': 'text/plain;charset=UTF-8' },
    body: J(s.body), // RAW BYTES — never JSON.stringify this
  });
  if (!resp.ok) throw new Error('protection HTTP ' + resp.status);
  const buf = new Uint8Array(await resp.arrayBuffer());
  const key = await crypto.subtle.importKey('raw', J(s.responseKey), 'AES-GCM', false, ['decrypt']);
  const pt = await crypto.subtle.decrypt(
    {
      name: 'AES-GCM',
      iv: J(buf.slice(0, 12)),
      additionalData: J(aad(s.keyId, s.ephemeralPublic)),
      tagLength: 128,
    },
    key,
    J(buf.slice(12))
  );
  return JSON.parse(dec.decode(pt));
}

async function playable(url) {
  const ua = SITE_HEADERS;
  const signal = AbortSignal.timeout(PLAYABLE_TIMEOUT_MS);
  const head = await fetch(url, { headers: ua, method: 'HEAD', signal }).catch(() => null);
  if (head && head.ok) return true;
  const r = await fetch(url, {
    headers: { ...ua, Range: 'bytes=0-2048' },
    signal: AbortSignal.timeout(PLAYABLE_TIMEOUT_MS),
  }).catch(() => null);
  if (r && (r.status === 200 || r.status === 206)) return true;
  return false;
}

// Resolve on every status:"ok" server (Light, Nebula, Sirius, Polaris) and
// return ALL streams that actually play — redundancy: the player gets a
// fallback list, ordered by serverOrder (best first).
async function serverList() {
  if (serversCache && Date.now() - serversCache.at < 10 * 60 * 1000) return serversCache.list;
  try {
    const r = await fetch(BASE + '/servers', { signal: AbortSignal.timeout(SERVERS_TIMEOUT_MS) });
    const sr = await r.json();
    serversCache = { at: Date.now(), list: sr.servers || sr };
  } catch (e) {
    if (!serversCache) throw e; // nothing to fall back on
  }
  return serversCache.list;
}

async function resolve(kind, params) {
  const all = await serverList();
  const servers = all.slice().sort((a, b) => (a.serverOrder ?? 0) - (b.serverOrder ?? 0));
  const found = [];
  const work = Promise.all(servers.filter((s) => s.status === 'ok').map(async (srv) => {
    try {
      const pathName = '/' + srv.name + '/' + kind; // "/Light/movie" | "/Nebula/series"
      const res = await wingPost(pathName, params);
      if (res.status !== 200) return;
      const stream = Array.isArray(res.data.stream) ? res.data.stream[0] : res.data.stream;
      if (!stream || !stream.playlist) return;
      if (await playable(stream.playlist)) {
        found.push({
          server: srv.name,
          serverOrder: srv.serverOrder ?? 0,
          playlist: stream.playlist,
          captions: stream.captions || [],
          thumbnails: stream.thumbnails || null,
          chapters: stream.chapters || null,
          // What the player must send with every request for this stream.
          headers: SITE_HEADERS,
        });
      }
    } catch { /* server failed or timed out, skip it */ }
  }));
  // Answer with what is in by the deadline rather than wait on a straggler.
  let timer;
  await Promise.race([work, new Promise((r) => { timer = setTimeout(r, RESOLVE_DEADLINE_MS); })]);
  clearTimeout(timer);
  return pickServers(found);
}

// How long a result may be reused: never past the earliest playlist token.
function cacheUntil(results) {
  let until = Date.now() + CACHE_MAX_MS;
  for (const r of results) {
    try {
      const token = new URL(r.playlist).searchParams.get('token');
      if (!token) continue;
      const payload = JSON.parse(Buffer.from(token.split('.')[0], 'base64url').toString());
      if (payload && payload.expires) {
        until = Math.min(until, payload.expires * 1000 - TOKEN_MARGIN_MS);
      }
    } catch { /* unreadable token: keep the default */ }
  }
  return until;
}

// One resolve per episode at a time, and reuse while the links are fresh.
function resolveCached(kind, params) {
  const key = [kind, params.tmdb, params.season || '', params.episode || ''].join('|');
  const hit = cache.get(key);
  if (hit && hit.until > Date.now()) return Promise.resolve({ results: hit.results, cached: true });
  const pending = inFlight.get(key);
  if (pending) return pending.then((results) => ({ results, cached: true }));
  const p = resolve(kind, params)
    .then((results) => {
      if (results.length > 0) {
        cache.set(key, { until: cacheUntil(results), results });
        if (cache.size > 200) cache.delete(cache.keys().next().value);
      }
      return results;
    })
    .finally(() => inFlight.delete(key));
  inFlight.set(key, p);
  return p.then((results) => ({ results, cached: false }));
}

function send(res, code, obj) {
  const body = JSON.stringify(obj);
  res.writeHead(code, { 'Content-Type': 'application/json', 'Access-Control-Allow-Origin': '*' });
  res.end(body);
}

const server = http.createServer((req, res) => {
  const u = new URL(req.url, 'http://127.0.0.1');
  if (u.pathname === '/health') {
    return send(res, 200, { ok: true, ready: !!wasm, sidecar: 'jc2', version: VERSION, pid: process.pid });
  }
  if (u.pathname === '/shutdown') {
    send(res, 200, { ok: true });
    setTimeout(() => process.exit(0), 50);
    return;
  }
  if (u.pathname !== '/resolve') {
    return send(res, 404, { ok: false, error: 'not found' });
  }
  if (!wasm) return send(res, 503, { ok: false, error: 'sidecar not ready' });
  const q = u.searchParams;
  const kind = q.get('kind') === 'series' ? 'series' : 'movie';
  const tmdb = q.get('tmdb');
  if (!tmdb) return send(res, 400, { ok: false, error: 'missing tmdb' });
  const params = kind === 'series'
    ? { tmdb: String(tmdb), season: String(q.get('season') || '1'), episode: String(q.get('episode') || '1'), title: q.get('title') }
    : { tmdb: String(tmdb), title: q.get('title') };
  resolveCached(kind, params)
    .then(({ results: out, cached }) => send(res, 200, {
      ok: Array.isArray(out) && out.length > 0,
      cached,
      results: out || [],
      result: (out && out[0]) || null, // best (first playable by serverOrder)
    }))
    .catch((e) => send(res, 200, { ok: false, error: e.message }));
});

// Bind to the first free port in the range. Retrying listen() on the same
// server stacks one callback per try, so the report reads the bound address
// once instead of trusting the try that registered it.
server.once('listening', () => {
  const port = server.address().port;
  console.log('jc2-sidecar: listening on ' + port);
  retireOtherCopies(port);
});
let bindTry = 0;
server.on('error', (e) => {
  if (e.code !== 'EADDRINUSE') throw e;
  bindTry++;
  if (bindTry >= PORTS.length) {
    console.error('jc2-sidecar: no free port in ' + PORTS.join(','));
    process.exit(1);
  }
  server.listen(PORTS[bindTry], '127.0.0.1');
});
server.listen(PORTS[0], '127.0.0.1');

// Ask any other copy on the range to exit, so the plugin (which tries the
// ports in order) never lands on a stale one left by an earlier app run.
// Copies from before /shutdown existed are cleared by the app at startup.
function retireOtherCopies(ownPort) {
  for (const port of PORTS) {
    if (port === ownPort) continue;
    fetch('http://127.0.0.1:' + port + '/health', { signal: AbortSignal.timeout(800) })
      .then((r) => r.json())
      .then((h) => {
        if (h && h.sidecar === 'jc2' && h.pid !== process.pid) {
          return fetch('http://127.0.0.1:' + port + '/shutdown', { signal: AbortSignal.timeout(800) });
        }
      })
      .catch(() => { /* nothing there */ });
  }
}

// Exit with the app. Without this every app run left a node process behind,
// and the oldest kept answering on the first port.
(function watchParent() {
  const i = process.argv.indexOf('--parent-pid');
  const pid = i >= 0 ? Number(process.argv[i + 1]) : 0;
  if (!pid) return;
  setInterval(() => {
    try { process.kill(pid, 0); } catch { process.exit(0); }
  }, 3000).unref();
})();

loadWasm().catch((e) => console.error('jc2-sidecar: wasm load failed: ' + e.message));

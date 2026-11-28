# Aether engineering audit — 2026-11-28

Scope and honesty note. This audit was produced by reading source, not by running the app. The audit sandbox had no Flutter/Dart toolchain (pub.dev and the SDK host were unreachable), so **nothing here has been analysed, tested or built by the auditor**. Changes listed under "Changed in this pass" are verified only to the extent that the repository's own CI (`.github/workflows/ci.yml`) passes on the branch. Areas marked *not reviewed* were not read in depth and no claim is made about them.

Baseline: commit `965d6cc` (v2.2.1+21), ~115k lines of hand-written Dart, 213 test files, CI pinned to Flutter 3.47.5.

## 1. What exists (implemented, by reading code)

| Area | Where | Status from code |
|---|---|---|
| Extension runtime (QuickJS via `packages/flutter_js_ng`) | `lib/core/extensions/engine/*`, `providers/js_based_provider.dart` | Real. Per-plugin identity tokens, serialized invocations, bytecode cache, result-size caps (5000 items, 200 streams). |
| Plugin HTTP bridge | `engine/js_engine.dart` `_handleHttp` | Real. http(s) only; blocks loopback/LAN/CGNAT addresses; body size capped; UA and encoding normalised. |
| Stream resolution | `features/player/domain/stream_resolver.dart` | Real. Treats `videoUrl` as an opaque token for the plugin, ranks candidates by health, races probes, orders failover. Torrents are deliberately dropped. |
| Link probing | `core/network/link_probe_service.dart` | Real. HEAD then ranged GET, web-page sniffing, HLS variant/resolution read. |
| Local proxy | `core/services/local_proxy_service.dart` (1.6k lines) | Real. Pooled TLS-validating upstream clients, HLS playlist rewriting, ClearKey CENC DASH decrypt, disguised-segment relabelling, prefetch fast path. |
| Segment prefetch | `core/services/segment_prefetch_manager.dart` | Real. 4 segments ahead, 16-segment in-memory cache, max 4 sessions. |
| Players | `features/player/presentation/{vlc,mediakit}` | Real, two engines with failover (`engine_failover.dart`) and recovery (`playback_recovery.dart`). |
| Subtitles | `features/player/data/subtitle_providers.dart`, `domain/subtitle_*` | Present, large. *Not reviewed in depth.* |
| Metadata | `core/services/tmdb_service.dart`, AniList repository | Present. TMDB key was removed from the repo in v2.2.1 (user-supplied now). *Not reviewed in depth.* |
| Profiles/PIN, recommendations (ADI), trackers (Trakt/Simkl/MAL/AniList) | `core/profile`, `core/recommendations`, `features/tracking` | Present. *Not reviewed in depth.* |

I found no stubbed controls in the areas I read. The only "Coming soon" strings are a real AniList `NOT_YET_RELEASED` shelf, not a placeholder.

## 2. Findings

Severity: **H** fix soon, **M** should fix, **L** hygiene.

### F1 (H) Local proxy was an unauthenticated open relay on loopback — FIXED in this pass
`/proxy?url=` fetched any http(s) URL for any peer on 127.0.0.1, with no secret and no `Host` check. On Android any other app can connect to a loopback port; on desktop any local process can; a DNS-rebinding page can reach it under its own hostname. Combined with the deliberate allowance of private/loopback upstreams (needed for LAN media servers and the local torrent server), this is a relay into the user's LAN.
Fix: per-instance 128-bit token required as `t=` on `/proxy` and `/cenc`; `Host` must be a loopback name on the proxy's own port. All URLs the app builds already go through `getProxyUrl` / `getDecryptingDashUrl` / the CENC rewriter, which now add the token.
Residual: (a) the relative-asset fallback (`_handleRequest`, unrewritten relative playlist entries) and `/torrent/hls/<id>/…` are still reachable without the token; the fallback only reaches the last proxied origin, and torrent HLS session ids are `hls_<millis>_<n>` and so guessable. Both are listed under F8. (b) If any external player is handed a proxy URL, it gets the token in the URL — acceptable, the URL is the capability.

### F2 (M) Plugin HTTP bridge followed redirects into the private network — FIXED in this pass
The allow-list judged the URL the plugin named, then `followRedirects: true` let a public host 302 to `127.0.0.1`/LAN and returned the body to the plugin.
Fix: the final URL is re-checked and the response withheld if it is non-public.
Residual: the request itself still reaches the internal host (side effects on a GET are possible), and the check resolves DNS separately from the request (TOCTOU / rebinding). A complete fix needs manual redirect following with a per-hop check and a pinned-address connection in the Dio adapter. Not attempted blind.

### F3 (M) Link probe cached transient failures forever and was unbounded — FIXED in this pass
A timeout marked a source dead for the whole session; the map grew with every unique signed URL.
Fix: only answered probes (an HTTP status was received) are cached; capacity 256 with oldest-first eviction.

### F4 (M) Documentation does not match the code
- README says Flutter 3.29; `pubspec.yaml` requires Dart ^3.13 and CI pins 3.47.5.
- README/CHANGELOG advertise a "Torrent-to-HLS fallback engine (Virtual Debrid)". The resolver drops every torrent source ("playback is direct-only"), and `vlc_player_screen.dart` / `mediakit_player_screen.dart` still contain torrent preparation branches, `TorrentHlsBridge`, `TorrentSeekController`, `TorrentHlsSessionManager`, a Go torrent server package and a proxy route. Either that code is unreachable or sources reach it by a path I did not find. This needs a decision, not a deletion: confirm whether torrent playback is intended to return. Until then the README claim is inaccurate.
- CHANGELOG ordering is wrong (v2.8.1 sits below v2.2.x).
- README "Highlights" use marketing terms ("Debrid-Grade", "Unmetered"); the prefetcher is a 4-segment in-memory read-ahead, not bandwidth saturation.
README version/prerequisite line corrected in this pass; the torrent and changelog items are left for the owner.

### F5 (M) Cloudflare challenge bypass — needs an explicit decision
`core/network/cloudflare_bypass.dart` (890 lines) loads a challenged page in a headless WebView to obtain clearance cookies, then replays them for the plugin's HTTP calls. It does not exploit anything — it does what a browser does — but its purpose is to get past a site operator's bot-protection on the user's behalf, which is the "bypass access controls" category the project rules exclude. I did not extend it. Options: keep it behind an off-by-default per-extension opt-in with a visible disclosure; or restrict it to hosts the user has added themselves. This is the owner's call.

### F6 (L) Error handling
98 `catch (_) {}`-style swallowed errors in `lib/`. Many are justified (best-effort cleanup), but none log, so field diagnostics lose them. Recommend a `swallow(tag, e)` helper that writes to `AppLogger` at debug level, applied to the player, proxy and extension paths first.

### F7 (L) Very large files
`vlc_player_screen.dart` 4.5k, `mediakit_player_screen.dart` 4.0k, `settings_dialogs.dart` 3.4k, `local_proxy_service.dart` 1.6k. They are covered by tests (the controls/panel suites are large) so I did not touch them; splitting is risky without a running toolchain.

### F8 (M) Open items on the proxy
- Add the token to (or otherwise authenticate) the relative-asset fallback and `/torrent/hls/*`; make torrent HLS session ids random.
- `_lastProxiedOrigin` / `_lastStickyHeaders` are single global slots: two simultaneous streams (PiP, prewarm + playback) can cross-wire relative assets and headers.
- Sticky headers arrive base64 in the URL; they appear in the VLC/mpv process list and any player log. Prefer a server-side header registry keyed by an opaque id.

## 3. Not reviewed (no claims)
Subtitle provider correctness and sync, buffering heuristics (`network_buffer.dart`, `buffered_ahead.dart`), QuickJS native layer, Android TV D-pad behaviour, tracker OAuth flows, recommendation quality, PIN hashing implementation beyond the changelog statement, iOS/macOS builds (CI notes the VLCKit asset 404s).

## 4. Changed in this pass
| File | Change |
|---|---|
| `lib/core/services/local_proxy_service.dart` | token + Host gate (F1) |
| `lib/core/extensions/engine/js_engine.dart` | redirect re-validation (F2) |
| `lib/core/network/link_probe_service.dart` | cache semantics and bound (F3) |
| `test/core/services/local_proxy_service_test.dart` | 5 access-control tests |
| `test/core/network/link_probe_service_test.dart` | 3 cache tests |
| `README.md`, `CHANGELOG.md` | prerequisite version; entry for this pass |

## 5. Verification status
- `flutter analyze`: **not run by the auditor.**
- `flutter test`: **not run by the auditor.**
- Builds: **not run by the auditor.**
- The branch must pass CI (`analyze-and-test`, Android and Linux builds) before merge. If CI reports a failure in the three new/changed test groups, treat the test as suspect first: they were written without being executed.

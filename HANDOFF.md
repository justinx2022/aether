# Aether — hand-off (2026-11-29)

Read this first. It summarises a long session run in a cloud sandbox that had
**no Flutter and no pub.dev access**, so almost nothing here was compiled or run
locally. Verification happened only through GitHub Actions. If you can run
`flutter`, start by running `flutter analyze` and `flutter test`.

## Standing rules from the owner
- Inspect before changing. Preserve working functionality. Fix root causes.
- No placeholder UI, fake buttons or mock data shown as live.
- Explain existing situation, proposed change and consequences before major
  architectural changes. Do not silently discard established functionality.
- No DRM circumvention. Owner is in Kenya: consider local context.
- Report honestly what works, what does not, what is untested.

## Branch / rollback points
- `master` = `a48fa115` (single engine, VLC removed).
- Pre-redesign playback fix: `9bc175f8` (Cinejoy removal; Android + Windows
  builds green). Reset master there to roll back.

## Done
1. **Playback regression fixed** (9bc175f8): a lingering installed Cinejoy plugin
   stayed the active provider. `PluginStorageService._removeRetiredPlugins`
   deletes `dev.justin.cinejoy` at startup.
2. **VLC removed**: `packages/vlc_player`, pubspec/lock entries, desktop plugin
   registrants, ProGuard keep rules, iOS/macOS Podfiles + vendor podspecs, deb
   deps, `libvlc-dev` in CI, ~47 VLC-driven tests, and VLC-only domain modules
   (engine_failover, playback_recovery, buffered_ahead, smoothness, clear_key).
   The engine toggle and cross-engine failover settings UI are gone
   (provider fields `useMediaKitOnWindows` / `autoEngineFailover` still exist).
3. **Engine-neutral layer**: `domain/playback_backend.dart`,
   `data/media_kit_backend.dart` (adapter, not yet the screen's main path).
4. **Player (media_kit) screen**: gestures (`gestures/player_gesture_controller.dart`),
   resume hint, ended card, track memory types. mpv tuning extracted to
   `mediakit/mpv_tuning.dart` (per-platform option tables; Windows uses
   `hwdec=auto-copy` for hybrid AMD/Intel/NVIDIA laptops). Overlays split to
   `widgets/player_chrome_overlays.dart`. Quality sheet tabs split into
   `_sourceRows` / `_qualityRows`. Screen is ~3,900 lines (was 4,187).
5. **Desktop keyboard**: J/K/L, Up/Down volume (desktop only, never TV), 0-9
   jump to tenths. Arrow keys on TV stay D-pad.
6. **a11y**: `SectionHeaderAction` is now a 48 dp target; quality-sheet tabs 48 dp.

## CI status at hand-off
- Android, Windows, Linux builds: green on 92b28264.
- `Aether Core (Rust)` Clippy: fails, **pre-existing**.
- macOS / iOS: fail (VLCKit asset 404 before; now also no media_kit native libs
  wired for them). Owner said to ignore.
- `Analyze & Test`: analyze clean. **48 tests were already failing on master
  before this work** (see below); the branch added none that remained after
  fixes. The final test run for a48fa115 was not observed to completion.

### Pre-existing failing tests (not caused by this work)
account_settings_tracking_login (9), continue_watching_card (7; finder uses
`.single` and finds several), playback_launcher (6; external-player hand-off),
full_screen_mode (5), settings_inset (2), search_screen_history (2),
search_history_provider (2), details_hero_decode (2), justin_catalogue_builtin
(2), android_platform_config (2; expects `dev/akash/cloudstream/MainActivity.kt`
which does not exist), app_boot (2), and one each: shell_bottom_clearance,
player_settings_provider, search_scope_switcher, stream_resolver. Triage each:
stale test vs real bug. The Home/search ones may be real.

## Not done
- **App-screen redesign** (Home, Details, Search, navigation). Deliberately not
  rewritten blind: the app already has a design system (tokens, SKY/GROUND
  worlds, FocusRing, 64 dp floating bottom nav, TV scaling). Needs owner
  feedback on what feels wrong per device (phone / Windows / Android TV).
- Further splitting of `mediakit_player_screen.dart` (`build` ~450 lines,
  `_listenPlayerStreams` ~320, `_pollTorrentStatus` area ~290).
- Wiring `PlaybackBackend` and `track_memory` into the screen.
- Re-adding coverage for deleted VLC-driven tests (only network_buffer's pure
  half and the new overlay helpers were restored).
- Rust Clippy failures; iOS/macOS media_kit libs.
- Android TV D-pad focus audit of the new widgets (never run on a TV).

## Suggested first steps
1. `flutter pub get && flutter analyze && flutter test` — compare to the list above.
2. Run on Windows and an Android phone; play a title end to end (tap, swipe
   brightness/volume, long-press 2x, resume hint, next-episode, quality sheet).
3. Triage the 48 failing tests.
4. Ask the owner what to change on Home, then redesign one screen at a time.

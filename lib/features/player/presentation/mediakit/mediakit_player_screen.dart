import 'dart:async';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart'
    show ProviderListenable;
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:window_manager/window_manager.dart';

import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/logger/app_logger.dart';
import '../../../../core/logger/playback_trace.dart';
import '../../../../core/network/dio_client_provider.dart';
import '../../data/subtitle_providers.dart';
import '../../../../core/providers/device_info_provider.dart';
import '../../../../core/services/buffered_video_saver.dart';
import '../../../../core/services/local_proxy_service.dart';
import '../../../../core/services/provider_health_service.dart';
import '../../../../core/services/stream_prewarmer.dart';
import '../../../../core/services/segment_prefetch_manager.dart';
import '../../../settings/presentation/ai_settings_provider.dart';
import '../../../../core/utils/app_utils.dart';
import '../../../../core/utils/stream_quality_sorter.dart';
import '../../../../core/extensions/providers.dart';
import '../../../../l10n/generated/app_localizations.dart';
import '../../../../core/storage/history_repository.dart';
import '../../../details/presentation/details_controller.dart';
import '../../../settings/presentation/player_settings_provider.dart';
import '../../domain/episode_navigator.dart';
import '../../domain/engine_failover.dart';
import '../../domain/hls_video_length.dart';
import '../../domain/startup_clock.dart';
import '../../domain/network_buffer.dart';
import '../../domain/playback_progress.dart';
import '../../domain/playback_tracker.dart';
import '../../domain/side_car_subtitles.dart';
import '../../domain/skip_segments.dart';
import '../../../skip/data/skip_service.dart';
import '../../domain/stream_resolver.dart';
import '../../domain/subtitle_search_target.dart';
import '../player_platform_service.dart';
import '../subtitle_search_provider.dart' show subtitleLanguageProvider;
import '../../domain/volume_routing.dart';
import '../gestures/player_gesture_controller.dart';
import '../overlays/ended_card.dart';
import '../overlays/next_episode_countdown.dart';
import '../overlays/resume_hint.dart';
import '../overlays/player_rail.dart';
import '../overlays/transient_overlay.dart';
import '../overlays/panel/player_panel_metrics.dart';
import '../overlays/panel/player_panel_row.dart';
import '../overlays/panel/player_panel_labels.dart';
import '../overlays/panel/player_episodes_tab.dart';
import '../overlays/panel/player_subtitle_search_page.dart';
import '../overlays/player_startup_view.dart';
import '../overlays/side_car_fetch.dart';
import '../overlays/side_car_subtitle_view.dart';
import '../overlays/translated_embedded_subtitle_view.dart';
import '../subtitle_auto_translate.dart';
import '../../data/subtitle_translators.dart';
import '../../domain/subtitle_translation.dart';
import 'subtitle_translate_sheet.dart';
import '../widgets/hotstar_player_style.dart';
import '../widgets/player_chrome_overlays.dart';
import '../widgets/player_control_components.dart';
import '../widgets/player_sheet_header.dart';
import '../widgets/player_stream_widgets.dart';
import 'mediakit_more_sheet.dart';
import 'mediakit_subtitle_sheet.dart';
import 'backend_subtitle_playback.dart';
import '../engine/backend_video_surface.dart';
import '../engine/vlc_engine_setup.dart';
import '../../data/media_kit_backend.dart';
import '../../data/vlc_backend.dart';
import '../../domain/backend_watcher.dart';
import '../../domain/playback_backend.dart';
import '../../domain/rendition_track.dart';
import '../../domain/playback_recovery.dart'
    show
        RenditionGovernor,
        adaptiveMaxHeightFor,
        hardwareDecodeAvailable,
        kVideoHealthWindow,
        videoHealthFor;
import 'mpv_tuning.dart';
import '../../../../shared/widgets/maturity_rating.dart';
import 'package:aether/core/performance/performance_mode.dart';
import 'package:aether/core/performance/performance_mode_provider.dart';

/// High-Performance Desktop Player Engine powered by `media_kit` (libmpv).
///
/// Provides zero-copy Direct3D 11 GPU surface sharing, native hardware decoding
/// (D3D11VA/DXVA2), and HDR tone mapping on Windows with near-zero CPU overhead.
class MediaKitPlayerScreen extends ConsumerStatefulWidget {
  final MultimediaItem item;
  final String videoUrl;
  final Episode? episode;
  final List<StreamResult>? preloadedStreams;

  /// Where a cross-engine hand-off should pick up, in place of the stored
  /// resume point. Null on a normal open.
  final Duration? resumeAt;

  /// Whether this screen was opened by the other engine's failover. A
  /// hand-off engine never hands back automatically, so one dead stream
  /// cannot bounce the viewer between two engines that both cannot play it.
  final bool isEngineHandoff;

  /// The engine to start on. A failover or the viewer's "try the other
  /// engine" swaps it in place, under the same controls.
  final PlaybackEngine initialEngine;

  const MediaKitPlayerScreen({
    super.key,
    required this.item,
    required this.videoUrl,
    this.episode,
    this.preloadedStreams,
    this.resumeAt,
    this.isEngineHandoff = false,
    this.initialEngine = PlaybackEngine.mediaKit,
  });

  @override
  ConsumerState<MediaKitPlayerScreen> createState() =>
      _MediaKitPlayerScreenState();
}

class _MediaKitPlayerScreenState extends ConsumerState<MediaKitPlayerScreen>
    with WidgetsBindingObserver {
  /// The engine playing now. Not final: an engine hand-off replaces it in
  /// place (see [_switchEngine]), and everything below reads it through
  /// [_state] and the [PlaybackBackend] methods.
  late PlaybackBackend _backend;

  /// media_kit's picture; null while libVLC plays.
  VideoController? _videoController;

  /// mpv's one-time tuning, awaited before the first open on that engine.
  Future<void> _mpvConfig = Future<void>.value();

  /// Set once an engine hand-off has happened in this screen: the one
  /// automatic hop per playback.
  bool _handedOffEngine = false;

  /// libVLC's rendition ceiling. Created with the first VLC engine.
  RenditionGovernor? _rendition;

  /// The current engine's changes, field by field. Re-attached to the new
  /// engine on a hand-off; see [BackendWatcher].
  late final BackendWatcher _watcher = BackendWatcher(
    onPosition: _onEnginePosition,
    onDuration: _onEngineDuration,
    onVideoSize: _onEngineVideoSize,
    onBuffer: _onEngineBuffer,
    onPlaying: _onEnginePlaying,
    onTracks: _onEngineTracks,
    onActiveTracks: _onEngineTrack,
    onBuffering: _onEngineBuffering,
    onCompleted: _onEngineCompleted,
    onError: _onEngineError,
    onLog: _onEngineLog,
    onAny: _onEngineSnapshot,
  );

  /// libVLC decoder-counter sampling, for [_rendition].
  Timer? _decoderHealthTimer;
  ({int displayed, int lost})? _decoderBaseline;
  DateTime? _decoderWindowStart;

  BackendSnapshot get _state => _backend.snapshot.value;

  MediaKitBackend? get _mpv {
    final b = _backend;
    return b is MediaKitBackend ? b : null;
  }

  /// Swipe brightness / volume, scrub and hold-for-2x. Engine-free.
  late final PlayerGestureController _gestures;

  late MultimediaItem _item;
  late String _currentVideoUrl;
  Episode? _currentEpisode;
  Episode? _nextEpisodeOffer;
  bool _nextEpisodeDeclined = false;
  bool _hasPrewarmedNextEpisode = false;
  bool _viewerChoseAudio = false;

  /// What the end of playback means once the episode list has been consulted,
  /// or null while something is playing. Drives the [EndedCard].
  EndedKind? _ended;

  /// Where this viewing was resumed from, for the [ResumeHint]. Null when it
  /// started from the beginning or the viewer picked the start themselves.
  Duration? _resumeHintPosition;
  bool _showResumeHint = false;
  bool _resumeHintOffered = false;
  double _savedVolume = 100.0;

  final List<StreamSubscription<Object?>> _subscriptions = [];
  Duration? _dragPosition;
  bool _isDragging = false;

  bool _disposed = false;
  bool _isLoading = true;
  bool _isBuffering = false;
  bool _isSwitching = false;
  bool _hasPlayedOnce = false;
  bool _advancing = false;
  String _error = '';
  String _lastEngineError = '';
  List<StreamResult> _candidates = const [];
  ResolvedPlayback? _resolved;
  int _attemptIndex = 0;
  int _openToken = 0;
  Timer? _errorRecoveryTimer;
  Timer? _trackSwitchWatchdog;
  DateTime? _trackSettlingUntil;
  Timer? _startupWatchdog;
  Timer? _midstreamStallWatchdog;

  /// Armed by every jump of the clock - a seek, or a start at a resume point.
  /// See [_armSeekStallCheck].
  Timer? _seekStallTimer;

  /// Engine log lines that mark the broken fragmented-MP4 seek (see
  /// [isBrokenSeekSignature]), counted so a seek can be judged by what
  /// arrived after it.
  int _brokenSeekSignatures = 0;
  DateTime? _attemptOpenedAt;
  Duration _attemptStartAt = Duration.zero;
  bool _hasAppliedResumeSeek = false;
  bool _attemptHasVideoTrack = false;
  bool _attemptSawVideoParamsReset = false;
  String _attemptProviderId = '';

  /// Whether this attempt's clock has really started moving. Video
  /// dimensions alone are not enough: see [StartupClock].
  final StartupClock _startupClock = StartupClock();

  /// Whether the current source has already been reopened through the local
  /// proxy after opening without drawing. One turn per source: a silent open
  /// is retried once through the proxy, never in a loop.
  bool _attemptTriedProxy = false;

  /// Whether the current source has been opened directly. Direct is the
  /// normal first path; the proxy gets one fallback turn when needed.
  bool _attemptTriedDirect = false;

  /// "Failed to recognize file format" errors for the current open path. mpv
  /// emits one per segment after it falls back to reading an unopenable
  /// playlist as plain text; three errors trigger the other path before the
  /// source is marked dead.
  int _unrecognizedFormatErrors = 0;

  /// The leash the current attempt was given, kept so the record made when it
  /// runs out can say how long the wait was.
  Duration _attemptWatchdogWait = _kSilentOpenWatchdog;

  /// How long a progressive source may open without drawing before the proxy
  /// gets its turn.
  ///
  /// Nine seconds without the clock moving is well past a cold start and far
  /// short of the engine's own patience; when another mirror exists, moving
  /// to it beats leaving the viewer on a spinner.
  static const Duration _kSilentOpenWatchdog = Duration(seconds: 24);

  /// The same leash for an HLS source.
  ///
  /// Multi-variant master playlists require resolving child variants (360p, 720p, 1080p)
  /// and downloading the first segment chunk over TLS. 22 seconds provides sufficient
  /// runway to prevent premature watchdog cancellation on slower networks.
  static const Duration _kSilentOpenWatchdogHls = Duration(seconds: 22);

  /// Stage timings for the current start, so `/logs` can say where the time
  /// went without a debugger attached.
  PlaybackTrace? _trace;

  /// The engine's own last words, kept for the silent-open report.
  ///
  /// mpv writes its diagnostics to the debug console, which a shipped build
  /// does not keep. A source that opens and never draws leaves no other trace,
  /// so the tail is dumped into the app log at the moment the watchdog fires -
  /// the one place a viewer can read it (`/logs`).
  final List<String> _mpvLogTail = <String>[];

  /// The subtitle files of what is playing - the source's and any the viewer
  /// added - which Aether draws over the picture rather than handing to
  /// mpv. See [SideCarSubtitles].
  late final SideCarSubtitles _sideCars;

  /// The clock the overlaid files are timed off: media_kit's position and
  /// playing state, plus the delay set in the subtitles sheet.
  late final BackendSubtitlePlayback _subtitlePlayback =
      BackendSubtitlePlayback(() => _backend);

  /// Auto-translate of whichever subtitle is on. See [SubtitleAutoTranslate].
  late final SubtitleAutoTranslate _autoTranslate;

  /// Whether auto-translate is drawing a track inside the video, in place of
  /// media_kit's own subtitle view.
  bool _coversEmbedded = false;

  /// Whether the video has put its first frame on screen.
  bool _firstFrameShown = false;

  /// Subtitles of every kind - Aether's files, mpv's tracks, translations -
  /// wait for the picture: none is drawn over the startup screen, or before
  /// the first frame of what is opening.
  bool get _subtitlesMayShow =>
      _firstFrameShown && !_isLoading && !_isSwitching;

  /// The tracks inside the video, mirrored for the sheet. media_kit owns both
  /// the list and the selection; these only echo what it last said.
  final ValueNotifier<List<BackendTrack>> _embeddedSubtitles = ValueNotifier(
    const <BackendTrack>[],
  );
  final ValueNotifier<String?> _activeEmbeddedSubtitle = ValueNotifier(null);

  /// The video tracks inside the media (e.g. HLS renditions), mirrored for manual quality choice.
  final ValueNotifier<List<BackendTrack>> _videoTracks = ValueNotifier(
    const <BackendTrack>[],
  );
  final ValueNotifier<BackendTrack?> _currentVideoTrack = ValueNotifier(null);

  /// Manual quality override chosen by the viewer (e.g. '1080p', '720p', 'Auto')
  String? _manualQualitySelection;

  /// Set while media is opened with the Subtitles setting at Off: mpv selects
  /// a subtitle for itself as the file opens, and one selected behind a viewer
  /// who asked for none is turned off again - see [_applySubtitleDefault].
  bool _subtitlesOffPending = false;
  String? _subtitleOffAsked;

  /// Whether the viewer has opened the subtitles sheet on this episode, which
  /// is where every subtitle choice is made. The Off default and Auto never
  /// override one.
  bool _viewerChoseSubtitle = false;

  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  Duration _buffer = Duration.zero;
  bool _playing = false;
  bool _controlsVisible = true;
  Timer? _hideControlsTimer;
  double _playbackSpeed = 1.0;
  bool _isFullscreen = false;
  bool _isPipMode = false;
  Size? _prePipWindowSize;
  Offset? _prePipWindowPosition;
  BoxFit _fit = BoxFit.contain;
  PlayerSettings? _settings;
  bool _startedTorrent = false;
  Timer? _torrentStatusTimer;
  String _torrentStatusText = '';
  int _torrentSpeedWatchdogTicks = 0;

  static BoxFit _fitFromSettings(String mode) => switch (mode.toLowerCase()) {
    'zoom' => BoxFit.cover,
    'stretch' => BoxFit.fill,
    _ => BoxFit.contain,
  };

  int get _seekStep => _settings?.seekDuration ?? 10;

  /// How this device is driven, derived per build from the device profile -
  /// a television is handed the ten-foot ramp and a wrapped action row, and
  /// everything else the two-line bar a pointer can drag. [unknown] until the
  /// profile resolves, which reads as "not a television": the smaller chrome
  /// is the one that looks right on every form factor that has not been
  /// narrowed yet.
  PlayerFormFactor _form = PlayerFormFactor.unknown;

  bool get _isTv => _form == PlayerFormFactor.tv;

  /// Swipe gestures are for touch screens, and are off while the screen is
  /// locked.
  bool get _useTouchGestures =>
      !_isScreenLocked &&
      !kIsWeb &&
      (Platform.isAndroid || Platform.isIOS);

  PlaybackProgressRecorder? _recorder;
  PlaybackTracker? _tracker;
  int _token = 0;
  DateTime _lastProgressSave = DateTime.now();

  // Advanced playback additions (Netflix tier)
  bool _isScreenLocked = false;
  bool _showUnlockButton = false;
  Timer? _unlockButtonTimer;

  bool _isDialogueBoostEnabled = false;

  Timer? _sleepTimer;
  int? _sleepTimerMinutes;

  List<SkipSegment> _skipSegments = const [];

  SkipSegment? get _currentSkipSegment {
    if (_skipSegments.isEmpty) return null;
    return segmentAt(_skipSegments, _position);
  }

  Future<void> _loadSkipSegments(Episode? episode) async {
    if (episode == null) return;
    try {
      final segments = await fetchSkipSegments(
        read: _read,
        item: _item,
        episode: episode,
        durationSeconds:
            _duration.inSeconds > 0 ? _duration.inSeconds.toDouble() : null,
      );
      if (_disposed || !mounted || segments.isEmpty) return;
      setState(() => _skipSegments = segments);
    } catch (_) {}
  }

  NativePlayer? get _native => _mpv?.native;

  Future<void> _toggleDialogueBoost() async {
    final native = _native;
    if (native == null) return;
    setState(() => _isDialogueBoostEnabled = !_isDialogueBoostEnabled);
    if (_isDialogueBoostEnabled) {
      await native.setProperty('af', 'lavfi=[dynaudnorm=f=75:g=25:p=0.55]');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Dialogue Boost (Night Mode) Enabled'),
            duration: Duration(seconds: 2),
          ),
        );
      }
    } else {
      await native.setProperty('af', '');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Dialogue Boost Disabled'),
            duration: Duration(seconds: 2),
          ),
        );
      }
    }
  }

  void _showSleepTimerDialog() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF0D0F18),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Padding(
                padding: EdgeInsets.only(bottom: 12),
                child: Text(
                  'Sleep Timer',
                  style: TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                    fontSize: 17,
                  ),
                ),
              ),
              _buildSleepOption(ctx, 'Off', null),
              _buildSleepOption(ctx, '15 Minutes', 15),
              _buildSleepOption(ctx, '30 Minutes', 30),
              _buildSleepOption(ctx, '45 Minutes', 45),
              _buildSleepOption(ctx, '60 Minutes', 60),
              _buildSleepOption(ctx, 'End of Current Episode', -1),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSleepOption(BuildContext ctx, String label, int? minutes) {
    final isSelected = _sleepTimerMinutes == minutes;
    return ListTile(
      title: Text(
        label,
        style: TextStyle(
          color: isSelected ? const Color(0xFF818CF8) : Colors.white,
          fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
        ),
      ),
      trailing:
          isSelected ? const Icon(Icons.check, color: Color(0xFF818CF8)) : null,
      onTap: () {
        Navigator.pop(ctx);
        _setSleepTimer(minutes);
      },
    );
  }

  void _setSleepTimer(int? minutes) {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepTimerMinutes = minutes;
    if (minutes == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Sleep timer turned off')),
      );
    } else if (minutes == -1) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Playback will pause at end of episode'),
        ),
      );
    } else {
      _sleepTimer = Timer(Duration(minutes: minutes), () {
        if (!_disposed && mounted) {
          _backend.pause();
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Sleep timer paused playback')),
          );
        }
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Sleep timer set for $minutes minutes')),
      );
    }
    setState(() {});
  }

  final FocusNode _focusNode = FocusNode();

  /// The play/pause control. A remote's arrows start from here when the
  /// screen itself holds focus: the screen node has no controls in its
  /// direction, so focusInDirection from it never reaches the bar.
  final FocusNode _playFocusNode = FocusNode(debugLabel: 'tv-play');

  /// The top bar's right-most episode button. Up from the bottom bar lands
  /// here when nothing sits directly above the control, which is most of the
  /// bottom bar: the top-right button is far right of the bottom-left ones.
  final FocusNode _topFocusNode = FocusNode(debugLabel: 'tv-top');

  ProviderContainer? _container;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _container = ProviderScope.containerOf(context, listen: false);
  }

  T _read<T>(ProviderListenable<T> provider) {
    final container = _container;
    if (container != null) {
      return container.read(provider);
    }
    return ref.read(provider);
  }

  @override
  void initState() {
    super.initState();
    // One line per screen, so a log can tell a second player screen from a
    // second start inside the same one.
    talker.info(
      '[perf] mediakit · screen-init id=${identityHashCode(this)} '
      'key=${StreamPrewarmer.fingerprint(widget.videoUrl)} '
      'handoff=${widget.isEngineHandoff}',
    );
    WidgetsBinding.instance.addObserver(this);
    _gestures = PlayerGestureController(
      readSettings: () => _settings ?? const PlayerSettings(),
      readPosition: () => _position,
      readDuration: () => _duration,
      canSeek: () => _duration > Duration.zero,
      seekTo: (target) => unawaited(_backend.seekTo(target)),
      readEngineVolume: () => _state.volume,
      setEngineVolume: (v) => unawaited(_backend.setVolume(v)),
      readRate: () => _state.rate,
      setRate: (r) => unawaited(_backend.setRate(r)),
      routing: () => VolumeRouting.of(_form),
      isDesktop:
          !kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS),
      isLive: () => isLiveSource(_item, _currentVideoUrl),
      onActivity: _onUserActivity,
    );

    if (!kIsWeb && Platform.isAndroid) {
      try {
        WakelockPlus.enable();
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
        SystemChrome.setPreferredOrientations([
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]);
      } catch (_) {}
    }

    _item = widget.item;
    if ((_item.episodes == null || _item.episodes!.isEmpty) &&
        widget.item.url.isNotEmpty) {
      try {
        final cached = _read(detailsControllerProvider(widget.item.url))
            .details
            .asData
            ?.value;
        if (cached != null &&
            cached.episodes != null &&
            cached.episodes!.isNotEmpty) {
          _item = cached;
        }
      } catch (_) {}
      if ((_item.episodes == null || _item.episodes!.isEmpty) &&
          (_item.contentType == MultimediaContentType.series ||
              _item.contentType == MultimediaContentType.anime)) {
        unawaited(_fetchEpisodesIfMissing());
      }
    }

    _currentVideoUrl = widget.videoUrl;
    _settings = _read(playerSettingsProvider).asData?.value;
    _fit = _fitFromSettings(_settings?.defaultResizeMode ?? 'Fit');
    _currentEpisode =
        widget.episode ??
        _item.episodes?.firstWhereOrNull((e) {
          final u1 = e.url.trim().replaceAll(RegExp(r'/+$'), '');
          final u2 = widget.videoUrl.trim().replaceAll(RegExp(r'/+$'), '');
          return e.url == widget.videoUrl || (u1.isNotEmpty && u1 == u2);
        });

    _backend = _createBackend(widget.initialEngine);

    _sideCars = SideCarSubtitles(
      fetch: (url, headers) => _read(sideCarFetchProvider)(url, headers),
      onUnreadable: _handSideCarToEngine,
    );
    _sideCars.addListener(_onSideCars);

    _autoTranslate = SubtitleAutoTranslate(
      translation: SubtitleTranslation(
        translator: _read(subtitleTranslatorProvider)(),
        cache: _read(subtitleTranslationCacheProvider),
      ),
      sideCars: _sideCars,
      playback: _subtitlePlayback,
      embeddedTracks: _embeddedSubtitles,
      activeEmbeddedId: _activeEmbeddedSubtitle,
      mediaKey: () => _currentVideoUrl,
    )..addListener(_onAutoTranslate);
    _listenPlayerStreams();
    _startPlayback();
    _startControlsTimer();
  }

  Future<void> _fetchEpisodesIfMissing() async {
    try {
      final detailsNotifier = _read(
        detailsControllerProvider(widget.item.url).notifier,
      );
      await detailsNotifier.loadDetails(widget.item);
      if (_disposed || !mounted) return;
      final fetched = _read(
        detailsControllerProvider(widget.item.url),
      ).details.asData?.value;
      if (fetched != null &&
          fetched.episodes != null &&
          fetched.episodes!.isNotEmpty) {
        setState(() {
          _item = _item.copyWith(episodes: fetched.episodes);
          _currentEpisode ??= _effectiveCurrentEpisode;
        });
      }
    } catch (_) {}
  }

  /// Android can freeze or kill a backgrounded process at any moment, so the
  /// last five-second sample is written on the way out rather than on the next
  /// tick. The tracker session carries on: a viewer who comes back is still
  /// watching the same episode, and [_recordFinalProgress] is what ends it.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_disposed) return;
    if (state == AppLifecycleState.resumed) {
      if (!kIsWeb && Platform.isAndroid) unawaited(WakelockPlus.enable());
      return;
    }
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.inactive) {
      _flushProgress();
      // `inactive` also means a PiP transition or a permission dialog, so the
      // screen flag only goes with the app actually leaving the foreground.
      if ((state == AppLifecycleState.paused ||
              state == AppLifecycleState.hidden) &&
          !kIsWeb &&
          Platform.isAndroid) {
        unawaited(WakelockPlus.disable());
      }
    }
  }

  /// The buffer the viewer asked for, resolved exactly as the settings row and
  /// the VLC engine resolve it, so the number shown and the number used are
  /// the same one.
  ({int megabytes, int seconds}) _bufferPlan() {
    final settings = _read(playerSettingsProvider).asData?.value ?? _settings;
    final tier =
        _read(effectiveDeviceTierProvider);
    return (
      megabytes: resolveNetworkBufferMb(
        settings?.networkBufferMb,
        tier,
        chosenDurationMinutes: settings?.bufferDurationMinutes,
      ),
      seconds: resolveReadAheadSeconds(settings?.bufferDurationMinutes, tier),
    );
  }

  Future<void> _applyMpvOptimizations(Player player) {
    final plan = _bufferPlan();
    SegmentPrefetchManager.instance.configureFor(
      _read(effectiveDeviceTierProvider),
    );
    return applyMpvTuning(
      player,
      settings: _settings,
      buffer: plan,
      ai: _read(aiSettingsProvider).asData?.value,
      cacheBehindBytes: resolveCacheBehindBytes(plan.megabytes),
    );
  }

  Episode? get _effectiveCurrentEpisode {
    if (_currentEpisode != null) return _currentEpisode;
    final episodes = _item.episodes ?? widget.item.episodes;
    if (episodes == null || episodes.isEmpty) return null;
    final cleanVideo = _currentVideoUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final cleanWidgetVideo = widget.videoUrl.trim().replaceAll(
      RegExp(r'/+$'),
      '',
    );
    return episodes.firstWhereOrNull((e) {
      final cleanE = e.url.trim().replaceAll(RegExp(r'/+$'), '');
      return e.url == _currentVideoUrl ||
          e.url == widget.videoUrl ||
          (cleanE.isNotEmpty &&
              (cleanE == cleanVideo || cleanE == cleanWidgetVideo));
    });
  }

  Episode? get _nextEpisode {
    final cur = _effectiveCurrentEpisode;
    final lookup = nextEpisodeFor(
      item: _item,
      current: cur,
      videoUrl: _currentVideoUrl,
    );
    return lookup.next;
  }

  Episode? get _previousEpisode {
    final cur = _effectiveCurrentEpisode;
    return previousEpisodeFor(
      item: _item,
      current: cur,
      videoUrl: _currentVideoUrl,
    );
  }

  bool get _hasNextEpisode => _nextEpisode != null;
  bool get _hasPreviousEpisode => _previousEpisode != null;

  /// Moves to the next episode once.
  ///
  /// Three things ask for this at the end of an episode - the countdown, the
  /// completion event and the Next button - and a second advance would skip an
  /// episode nobody asked to skip. The latch covers the window while the first
  /// one is stopping the old media.
  Future<void> _advance() async {
    if (_advancing) return;
    final next = _nextEpisode;
    if (next == null) return;
    _advancing = true;
    try {
      _recorder?.record(
        ProgressSample(position: _position, duration: _duration, token: _token),
        force: true,
      );
      _recorder = null;
      _tracker?.finish();
      _tracker = null;

      rollForwardHistory(read: _read, item: _item, next: next);
      _trace?.lap(
        'advance',
        'to=S${next.season}E${next.episode} at=${_position.inSeconds}s '
            'of=${_duration.inSeconds}s',
      );
      await _startEpisode(next, isAdvance: true);
    } finally {
      _advancing = false;
    }
  }

  /// Plays the current source again from the beginning, after the end card.
  void _startOver() {
    if (_disposed) return;
    _nextEpisodeDeclined = false;
    _nextEpisodeOffer = null;
    _showResumeHint = false;
    setState(() => _ended = null);
    unawaited(_openCandidate(_attemptIndex));
  }

  /// What to call the episode a viewer declined to move on from: its own name,
  /// else its numbers, else the series title.
  String _declinedTitle(AppLocalizations l10n, Episode? episode) {
    final name = episode?.name.trim() ?? '';
    if (name.isNotEmpty) return name;
    final season = episode?.season ?? 0;
    final number = episode?.episode ?? 0;
    if (season > 0 && number > 0) {
      return l10n.playerSeasonEpisode(season, number);
    }
    if (number > 0) return l10n.playerEpisodeNumber(number);
    return _item.title;
  }

  /// `Next S2 E5`, or a plain `Next` when the numbers are unknown.
  String _nextEpisodeLabel(AppLocalizations l10n, Episode next) {
    if (next.season > 0 && next.episode > 0) {
      return l10n.playEpisode(l10n.next, next.season, next.episode);
    }
    if (next.episode > 0) return l10n.playEpisodeOnly(l10n.next, next.episode);
    return l10n.next;
  }

  Widget _buildEndedCard(EndedKind kind) {
    final l10n = AppLocalizations.of(context)!;
    final episode = _effectiveCurrentEpisode;
    final next = kind == EndedKind.declinedNext ? _nextEpisode : null;
    // The card asserts the pair, so a declined kind with nothing to offer
    // degrades to Start Over rather than asserting.
    final effective = next == null ? EndedKind.finished : kind;
    return EndedCard(
      key: endedCardKey,
      kind: effective,
      isTv: _isTv,
      title: effective == EndedKind.declinedNext
          ? _declinedTitle(l10n, episode)
          : _item.title,
      nextLabel: next == null ? null : _nextEpisodeLabel(l10n, next),
      onNextEpisode: next == null
          ? null
          : () {
              setState(() => _ended = null);
              unawaited(_advance());
            },
      onStartOver: _startOver,
      onClose: _exitPlayer,
    );
  }

  Future<void> _startEpisode(Episode next, {bool isAdvance = false}) async {
    if (!isAdvance) {
      _recorder?.record(
        ProgressSample(position: _position, duration: _duration, token: _token),
        force: true,
      );
      _tracker?.finish();
    }
    _recorder = null;
    _tracker = null;

    setState(() {
      _ended = null;
      _showResumeHint = false;
      _resumeHintOffered = false;
      _resumeHintPosition = null;
      _currentEpisode = next;
      _currentVideoUrl = next.url;
      _position = Duration.zero;
      _duration = Duration.zero;
      _buffer = Duration.zero;
      _isLoading = true;
      _isSwitching = false;
      _hasPlayedOnce = false;
      _error = '';
      _candidates = const [];
      _resolved = null;
      _attemptIndex = 0;
      _nextEpisodeOffer = null;
      _nextEpisodeDeclined = false;
      _hasPrewarmedNextEpisode = false;
    });

    await _backend.stop();
    // A new title starts at the device's rendition ceiling again.
    _rendition?.reset();
    // The viewer can leave while the engine is stopping; the fields below are
    // rebuilt state, and touching them after dispose is a crash.
    if (_disposed || !mounted) return;

    _errorRecoveryTimer?.cancel();
    _trackSwitchWatchdog?.cancel();
    _startupWatchdog?.cancel();
    _seekStallTimer?.cancel();
    _midstreamStallWatchdog?.cancel();
    _torrentStatusTimer?.cancel();
    _torrentStatusTimer?.cancel();
    _startupWatchdog = null;
    _attemptOpenedAt = null;
    _attemptHasVideoTrack = false;
    _startupClock.reset();
    _hasViewerPausedDuringStartup = false;
    _attemptSawVideoParamsReset = !_state.hasVideo;
    _attemptProviderId = '';
    _attemptTriedProxy = false;
    _attemptTriedDirect = false;
    _trackSettlingUntil = null;
    _openToken++;
    // A file the viewer added belonged to the last episode as much as the
    // source's did, and the next episode's sheet starts unopened.
    _sideCars.clear();
    _viewerChoseSubtitle = false;
    _viewerChoseAudio = false;

    await _startPlayback(isAdvance: isAdvance);
  }

  /// Subscribes to the current engine. Every handler below receives what
  /// changed in the [PlaybackBackend] snapshot, whichever engine produced it,
  /// so the recovery logic (startup watchdog, seek-stall check, early-end,
  /// stall failover) runs unchanged on media_kit and libVLC.
  void _listenPlayerStreams() {
    _watcher.attach(_backend);
    _startDecoderHealth();
  }

  /// The reverse of [_listenPlayerStreams], before the engine is replaced or
  /// disposed.
  void _unlistenPlayerStreams() {
    _watcher.detach();
    _decoderHealthTimer?.cancel();
    _decoderHealthTimer = null;
  }

  void _onEngineSnapshot(BackendSnapshot s) {
    if (_disposed) return;
    // libVLC has no first-frame future: a known picture size on a moving
    // clock is the first frame.
    if (!_firstFrameShown &&
        _backend is VlcBackend &&
        s.hasVideo &&
        _startupClock.isMoving &&
        mounted) {
      setState(() => _firstFrameShown = true);
    }
  }

  void _onEnginePosition(Duration pos) {
    if (_disposed || !mounted) return;
    // Kept current for seeking, resume and progress either way; only the
    // chrome draws it, so with the chrome away there is nothing to repaint.
    // The player emits this several times a second, and rebuilding the
    // whole screen for a number nobody can see is the most expensive thing
    // an idle video does.
    if ((pos - _position).abs() > const Duration(seconds: 3)) {
      _armSeekStallCheck(pos);
    }
    _position = pos;
    if (_attemptOpenedAt != null &&
        !_startupClock.isMoving &&
        _startupClock.observe(pos)) {
      _onStartupClockMoving();
    }
    _subtitlePlayback.tick(pos);
    _maybeRecordProgress(pos);

    final remaining = _duration - pos;

    // Speculatively pre-warm next episode at 80% progress (Netflix Warm Start)
    if (_hasNextEpisode &&
        !_hasPrewarmedNextEpisode &&
        _duration > const Duration(minutes: 3) &&
        pos.inMilliseconds / _duration.inMilliseconds >= 0.80) {
      _hasPrewarmedNextEpisode = true;
      final next = _nextEpisode;
      if (next != null) {
        unawaited(
          StreamPrewarmer.instance.prewarm(
            item: _item,
            targetUrl: next.url,
            read: _read,
            episode: next,
          ),
        );
      }
    }

    // Offer Next Episode for the same fifteen seconds its countdown shows.
    // Offering it earlier left the card counting down from fifteen while
    // twenty seconds of the episode were still to play, so the advance it
    // took was a skip.
    if (_hasNextEpisode &&
        !_nextEpisodeDeclined &&
        (_settings?.showEpisodes ?? true) &&
        _duration > const Duration(minutes: 5)) {
      if (remaining > Duration.zero &&
          remaining <= const Duration(seconds: 15)) {
        if (_nextEpisodeOffer == null) {
          setState(() => _nextEpisodeOffer = _nextEpisode);
        }
      }
    }

    if (_controlsVisible || _isDragging) {
      setState(() {});
    }
  }

  void _onEngineDuration(Duration dur) {
    if (_disposed || !mounted) return;
    setState(() => _duration = dur);
    if (dur > Duration.zero &&
        _attemptStartAt > Duration.zero &&
        !_hasAppliedResumeSeek &&
        _position < const Duration(seconds: 3) &&
        dur > _attemptStartAt) {
      _hasAppliedResumeSeek = true;
      unawaited(_backend.seekTo(_attemptStartAt));
    }
  }

  void _onEngineBuffer(Duration buf) {
    if (_disposed || !mounted) return;
    setState(() => _buffer = buf);
  }

  void _onEnginePlaying(bool isPlaying) {
    if (_disposed || !mounted) return;
    _subtitlePlayback.tick();
    setState(() {
      _playing = isPlaying;
      if (isPlaying) {
        _isLoading = false;
        _isBuffering = false;
        _isSwitching = false;
        _hasPlayedOnce = true;
        _ended = null;
        if (_resumeHintPosition != null && !_resumeHintOffered) {
          _resumeHintOffered = true;
          _showResumeHint = true;
        }

        if (_attemptStartAt > Duration.zero &&
            !_hasAppliedResumeSeek &&
            _position < const Duration(seconds: 3) &&
            _duration > _attemptStartAt) {
          _hasAppliedResumeSeek = true;
          unawaited(_backend.seekTo(_attemptStartAt));
        }
      }
    });
  }

  void _onEngineBuffering(bool isBuffering) {
    if (_disposed || !mounted) return;
    if (isBuffering) {
      // A wait for data never lowers libVLC's ceiling, and voids the decoder
      // window it falls in. See [RenditionGovernor].
      _rendition?.noteStall(DateTime.now());
      _decoderBaseline = null;
    }
    // Rebuilding the demuxer for a newly chosen audio rendition briefly
    // empties the buffer. Painting a spinner over the picture for that
    // makes a normal track change look like a stall.
    if (isBuffering && _isSettlingTrackChange) return;
    setState(() => _isBuffering = isBuffering);

    if (isBuffering &&
        _attemptHasVideoTrack &&
        !_isLoading &&
        !_isSwitching) {
      _midstreamStallWatchdog?.cancel();
      _midstreamStallWatchdog = Timer(const Duration(milliseconds: 12000), () {
        if (_disposed || !mounted) return;
        if (_isBuffering && _state.isPlaying) {
          if (kDebugMode) {
            debugPrint(
              '[MediaKit] Mid-stream socket stall (>12000ms). Hot-swapping to shadow mirror at $_position...',
            );
          }
          _recordProviderHealth(success: false, reason: 'mid-stream stall');
          _failoverNext();
        }
      });
    } else {
      _midstreamStallWatchdog?.cancel();
    }
  }

  void _onEngineCompleted(bool completed) {
    if (_disposed || !mounted) return;
    if (!completed) return;
    // A completed event arriving while a new source is opening is the
    // stream we are leaving, not the one we are on.
    if (_isLoading || _isSwitching || _isSettlingTrackChange) return;
    // A source that never played, or stopped well short of its end, has
    // failed rather than finished. Moving on to the next episode then is
    // the "episode jumping" viewers saw; try the next source for this
    // episode instead, from where it broke.
    if (!isRealEnd(
      played: _startupClock.isMoving,
      position: _position,
      duration: _duration,
    )) {
      _trace?.warn(
        'early-end',
        'attempt=$_attemptIndex at=${_position.inSeconds}s '
            'of=${_duration.inSeconds}s played=${_startupClock.isMoving}',
      );
      _recordProviderHealth(
        success: false,
        reason: 'ended early at ${_position.inSeconds}s',
      );
      _failoverNext();
      return;
    }
    _recordFinalProgress();
    if (_hasNextEpisode && !_nextEpisodeDeclined) {
      _advance();
    } else if (_hasPlayedOnce) {
      // Nothing follows, or the viewer turned the auto-advance down. Say
      // so, rather than leaving a dead last frame.
      setState(
        () => _ended = _hasNextEpisode
            ? EndedKind.declinedNext
            : EndedKind.finished,
      );
    }
  }

  void _onEngineError(String err) {
    if (_disposed || !mounted) return;
    if (kDebugMode) debugPrint('[MediaKit] Player Error: $err');
    // Kept for the health score and the final message: "playback error"
    // alone says nothing about whether the link 404'd or the decoder
    // refused the codec.
    _lastEngineError = err.trim();
    _trace?.warn('engine-error', _lastEngineError);
    // libmpv reports an error while it rebuilds the demuxer for a track
    // change. Failing over on that is what made track switching reload
    // the whole link.
    if (_isSettlingTrackChange) return;
    // A decoder rejecting some packets on a stream that is already
    // playing reports it hundreds of times a second while playback
    // carries on. That is not a dead source: no recovery is armed and the
    // provider is not scored for it. A stream that really stops is still
    // caught by the stall watchdog.
    if (_startupClock.isMoving && isDecodeGlitch(err)) return;
    // mpv falls back to reading an HLS playlist as plain text when the
    // stream cannot be opened, then tries every segment as its own file
    // and reports this error for each. Three in a row before video track
    // parameters appear means this open path is unusable: try the other
    // path before moving on to another source.
    if (!_attemptHasVideoTrack &&
        err.contains('Failed to recognize file format')) {
      _unrecognizedFormatErrors++;
      if (_unrecognizedFormatErrors >= 3) {
        _unrecognizedFormatErrors = 0;
        // A proxied HLS playlist can be readable while the CDN rejects
        // the rewritten segment requests. The direct reopen is cheap and
        // has recovered these sources in a few seconds; don't score the
        // provider as dead or wait for the silent-open watchdog first.
        if (!_attemptTriedProxy) {
          _errorRecoveryTimer?.cancel();
          unawaited(_retryProxyAfterBadFormat(_openToken));
        } else if (!_attemptTriedDirect) {
          _errorRecoveryTimer?.cancel();
          unawaited(_retryDirectAfterBadFormat(_openToken));
        } else {
          _trace?.warn('bad-format', 'attempt=$_attemptIndex');
          _recordProviderHealth(
            success: false,
            reason: 'stream not recognised',
          );
          _failoverNext();
        }
        return;
      }
    }
    _scheduleErrorRecovery();
  }

  /// The picture size changed; [params] is the snapshot carrying it. An empty
  /// size is the engine resetting for newly opened media.
  void _onEngineVideoSize(BackendSnapshot params) {
    if (_disposed || _attemptOpenedAt == null) return;
    // libmpv emits empty video parameters when a new file is opened. Wait
    // for that reset before accepting dimensions, so a late event from
    // the previous source cannot satisfy this attempt's startup check.
    if (!params.hasVideo) {
      _attemptSawVideoParamsReset = true;
      return;
    }
    if (!_attemptSawVideoParamsReset || _attemptHasVideoTrack) return;
    final openedAt = _attemptOpenedAt!;
    final elapsed = DateTime.now().difference(openedAt);
    _attemptHasVideoTrack = true;
    // The startup watchdog stays armed: dimensions are not playback. It
    // stands down when the clock moves (see _onStartupClockMoving).
    _trace?.lap(
      'video-ready',
      'attempt=$_attemptIndex ${params.videoWidth}x${params.videoHeight} '
          'since-open=${elapsed.inMilliseconds}ms',
    );
    unawaited(_checkForImageDisguise(_openToken));

    // Fallback: If player began rendering at 0 despite an explicit resume position, seek now
    if (_attemptStartAt > Duration.zero &&
        !_hasAppliedResumeSeek &&
        _position < const Duration(seconds: 3) &&
        _duration > _attemptStartAt) {
      _hasAppliedResumeSeek = true;
      unawaited(_backend.seekTo(_attemptStartAt));
    }
  }

  void _onEngineTracks(BackendSnapshot tracks) {
    if (_disposed) return;
    // Real tracks only: the backend has already dropped the engine's own
    // "no" / "auto" entries; the sheet offers Off itself.
    final list = tracks.subtitleTracks;
    _embeddedSubtitles.value = list;
    _videoTracks.value = tracks.videoTracks;

    // Auto-select preferred embedded subtitle if none is active and user didn't disable
    if (!_viewerChoseSubtitle &&
        _sideCars.active == null &&
        !_subtitlesOffPending &&
        list.isNotEmpty) {
      final prefCode = _read(subtitleLanguageProvider);
      final preferred = preferredSubtitleIndex([
        for (final t in list) t.language ?? t.title ?? '',
      ], prefCode);
      if (preferred != null &&
          preferred < list.length &&
          tracks.activeSubtitleId != list[preferred].id) {
        unawaited(_backend.setSubtitleTrack(list[preferred].id));
      }
    }

    // Auto-select English audio track by default if multiple audio tracks exist and user hasn't chosen
    final audio = tracks.audioTracks;
    if (!_viewerChoseAudio && audio.length > 1) {
      final curAudio = audio.firstWhereOrNull(
        (t) => t.id == tracks.activeAudioId,
      );
      final isEnglish =
          (curAudio?.language?.toLowerCase().startsWith('en') ?? false) ||
          (curAudio?.title?.toLowerCase().contains('eng') ?? false);
      if (!isEnglish) {
        final engTrack = audio.firstWhereOrNull((t) {
          final lang = t.language?.toLowerCase() ?? '';
          final title = t.title?.toLowerCase() ?? '';
          return lang.startsWith('en') ||
              title.contains('english') ||
              title.contains('eng');
        });
        if (engTrack != null && engTrack.id != tracks.activeAudioId) {
          _holdThroughTrackChange();
          unawaited(_backend.setAudioTrack(engTrack.id));
        }
      }
    }
  }

  void _onEngineTrack(BackendSnapshot track) {
    if (_disposed) return;
    final subtitleId = track.activeSubtitleId;
    _activeEmbeddedSubtitle.value = subtitleId;
    _currentVideoTrack.value = track.videoTracks.firstWhereOrNull(
      (t) => t.id == track.activeVideoId,
    );
    _applySubtitleDefault(subtitleId ?? 'no');
  }

  void _onEngineLog(String line) {
    if (_disposed) return;
    if (isBrokenSeekSignature(line)) _brokenSeekSignatures++;
    _rememberMpvLine(line);
  }

  bool get _isSettlingTrackChange {
    final until = _trackSettlingUntil;
    return until != null && DateTime.now().isBefore(until);
  }

  Future<void> _retryDirectAfterBadFormat(int token) async {
    final streams = _resolved?.streams ?? _candidates;
    if (_attemptIndex < 0 || _attemptIndex >= streams.length) return;
    final stream = streams[_attemptIndex];
    final url = AppUtils.normalizeUrl(stream.url);
    final headers = playbackHeaders(stream);
    final at = _attemptStartAt > Duration.zero ? _attemptStartAt : null;

    _trace?.warn('bad-format', 'proxy attempt=$_attemptIndex; retrying direct');
    if (await _tryDirectOpen(url, headers, at, token)) return;
    if (_disposed || !mounted || token != _openToken) return;

    _recordProviderHealth(success: false, reason: 'stream not recognised');
    _failoverNext();
  }

  Future<void> _retryProxyAfterBadFormat(int token) async {
    final streams = _resolved?.streams ?? _candidates;
    if (_attemptIndex < 0 || _attemptIndex >= streams.length) return;
    final stream = streams[_attemptIndex];
    final url = AppUtils.normalizeUrl(stream.url);
    final headers = playbackHeaders(stream);
    final at = _attemptStartAt > Duration.zero ? _attemptStartAt : null;

    _trace?.warn('bad-format', 'direct attempt=$_attemptIndex; retrying proxy');
    if (await _tryProxyFallback(url, headers, at, token)) return;
    if (_disposed || !mounted || token != _openToken) return;

    _recordProviderHealth(success: false, reason: 'stream not recognised');
    _failoverNext();
  }

  void _holdThroughTrackChange() {
    _trackSettlingUntil = DateTime.now().add(const Duration(seconds: 3));
    final wasPlaying = _state.isPlaying;
    _trackSwitchWatchdog?.cancel();
    if (!wasPlaying) return;
    // If the engine comes out of a rendition change stopped rather than
    // playing, nudge it once. A fatal rendition error re-reports outside the
    // settle window and is handled by _scheduleErrorRecovery.
    _trackSwitchWatchdog = Timer(const Duration(seconds: 3), () {
      if (_disposed || !mounted) return;
      if (_state.isPlaying) return;
      unawaited(_backend.play());
    });
  }

  /// Gives the engine a moment to recover from an error on its own, then
  /// fails over only if it is genuinely stopped. A dropped segment often
  /// produces an error and recovers; the old immediate failover turned that
  /// into a visible reload.
  void _scheduleErrorRecovery() {
    _errorRecoveryTimer?.cancel();
    _errorRecoveryTimer = Timer(const Duration(milliseconds: 2500), () {
      if (_disposed || !mounted) return;
      final state = _state;
      // "Playing" only means not paused: after "Failed to open" mpv keeps that
      // flag with nothing loaded, and this check used to stand down there and
      // leave the viewer on a spinner. A clock that has moved is real
      // playback; one that never did is a failed source.
      if (state.isPlaying && _startupClock.isMoving) return;
      _recordProviderHealth(
        success: false,
        reason: _lastEngineError.isEmpty
            ? 'playback error'
            : 'playback error: $_lastEngineError',
      );
      _failoverNext();
    });
  }

  /// Arms the backstop for a source that opens but never draws.
  ///
  /// The wait depends on what was opened - a progressive file gets the longer
  /// leash, a playlist the shorter one - because the two fail in different
  /// shapes (see [_kSilentOpenWatchdogHls]). Either way the source gets one
  /// turn on each open path before it is abandoned (see
  /// [_recoverFromSilentOpen]).
  void _armStartupWatchdog(int token) {
    _startupWatchdog?.cancel();
    final openedAt = _attemptOpenedAt ??= DateTime.now();
    final wait = _attemptWatchdogWait = _watchdogWait;
    final remaining = wait - DateTime.now().difference(openedAt);
    _startupWatchdog = Timer(
      remaining.isNegative ? Duration.zero : remaining,
      () {
        if (_disposed || !mounted || token != _openToken) return;
        // A video track is not enough to stand down: a segment FFmpeg read
        // as a still image has one and sits at 0:00 forever. Only a clock
        // that moved proves playback.
        // A clock that is moving means playback is running. Any loading or
        // switching veil left over from the open is stale, and it must not
        // outlive the picture: an engine swap that starts playing without a
        // fresh playing event used to leave "Switching to …" on screen over
        // a video that was playing underneath it.
        if (_startupClock.isMoving) {
          if (mounted && (_isSwitching || _isLoading)) {
            setState(() {
              _isSwitching = false;
              _isLoading = false;
            });
          }
          return;
        }
        if (_isSettlingTrackChange) return;
        // The viewer paused before the first second played; that is not a
        // dead source. Give them a fresh leash from now.
        if (!_state.isPlaying && _hasViewerPausedDuringStartup) {
          _attemptOpenedAt = DateTime.now();
          _armStartupWatchdog(token);
          return;
        }
        _trace?.warn(
          'no-picture',
          'watchdog-${wait.inSeconds}s attempt=$_attemptIndex '
              'video-track=$_attemptHasVideoTrack '
              'proxy-tried=$_attemptTriedProxy direct-tried=$_attemptTriedDirect',
        );
        unawaited(_recoverFromSilentOpen(token));
      },
    );
  }

  /// Catches a seek the source cannot do.
  ///
  /// The FFmpeg inside libmpv (n6.0) cannot seek in fragmented-MP4 HLS such
  /// as JC2's Nebula and Light: after the jump it feeds the decoder misaligned
  /// data ("Invalid NAL unit size"), the core goes idle and the clock never
  /// leaves the target - measured 2026-12-03 with this build's libmpv, while
  /// MPEG-TS sources (Polaris) seek fine. A resume start is the same jump, so
  /// "exit, then play again" landed here too. Playing on, buffering or paused,
  /// the source is left alone; otherwise the next source opens at the same
  /// spot (and, with none left, the other engine takes over).
  void _armSeekStallCheck(Duration target) {
    _seekStallTimer?.cancel();
    final token = _openToken;
    final signaturesAtJump = _brokenSeekSignatures;
    _seekStallTimer = Timer(const Duration(seconds: 10), () {
      if (_disposed || !mounted || token != _openToken) return;
      if (_isSettlingTrackChange || _isBuffering) return;
      if (!_state.isPlaying) return;
      if (_position > target + const Duration(seconds: 1)) return;
      // Only the broken fMP4 seek's own fingerprint counts. A source that is
      // merely slow to start at a resume point (a paced CDN can take more
      // than ten seconds) used to be failed here too, and the next source,
      // opened at the same point, got the same ten seconds - so a resume ran
      // through every source and ended in the other engine. Slow starts are
      // the startup watchdog's to judge.
      if (_brokenSeekSignatures == signaturesAtJump) return;
      _trace?.warn(
        'seek-stall',
        'attempt=$_attemptIndex at=${target.inSeconds}s; next source',
      );
      _recordProviderHealth(
        success: false,
        reason: 'could not seek to ${target.inSeconds}s',
      );
      _failoverNext();
    });
  }

  /// Set when the viewer pauses before the startup clock has moved, so the
  /// watchdog can tell a held start from a stuck one.
  bool _hasViewerPausedDuringStartup = false;

  /// The source is really playing: stand the startup watchdog down and score
  /// the provider on time to moving picture, the number a viewer feels.
  void _onStartupClockMoving() {
    _startupWatchdog?.cancel();
    _startupWatchdog = null;
    _hasViewerPausedDuringStartup = false;
    final openedAt = _attemptOpenedAt;
    final elapsed = openedAt == null
        ? null
        : DateTime.now().difference(openedAt);
    _trace?.lap(
      'clock-moving',
      'attempt=$_attemptIndex since-open=${elapsed?.inMilliseconds}ms',
    );
    _recordProviderHealth(success: true, responseTime: elapsed);
    unawaited(_reportDecoder(_openToken));
  }

  /// Writes which decoder is really in use to the log - the one fact that
  /// tells a smooth TV box from one quietly decoding in software.
  ///
  /// The player never changes the television's display mode: on a TV that is
  /// a full mode switch (the set blanks and resyncs), which is worse than the
  /// judder it would fix.
  Future<void> _reportDecoder(int token) async {
    final native = _native;
    if (native == null) return;
    Future<String> read(String key) async {
      try {
        return await native.getProperty(key, waitForInitialization: false);
      } catch (_) {
        return '';
      }
    }

    final hwdec = await read('hwdec-current');
    final codec = await read('video-codec');
    final fpsText = await read('container-fps');
    if (_disposed || !mounted || token != _openToken) return;
    _trace?.lap(
      'decoder',
      'hwdec=${hwdec.isEmpty ? 'no (software)' : hwdec} codec=$codec '
          'fps=$fpsText',
    );
  }

  /// An HLS source whose video decodes as a still-image codec is a stream
  /// whose segments carry a fake image header (PNG in front of MPEG-TS). The
  /// direct open can never play it; the proxy strips the header. Reopen
  /// through it now rather than after the watchdog's full wait.
  Future<void> _checkForImageDisguise(int token) async {
    if (_attemptTriedProxy) return;
    final platform = _native;
    if (platform == null) return;
    final streams = _resolved?.streams ?? _candidates;
    if (_attemptIndex < 0 || _attemptIndex >= streams.length) return;
    final uri = Uri.tryParse(AppUtils.normalizeUrl(streams[_attemptIndex].url));
    if (uri == null || !looksLikeHls(uri)) return;
    String? codec;
    try {
      codec = await platform.getProperty(
        'video-format',
        waitForInitialization: false,
      );
    } catch (_) {
      return;
    }
    if (_disposed || !mounted || token != _openToken) return;
    if (!isImageCodec(codec)) return;
    _trace?.warn(
      'image-disguise',
      'attempt=$_attemptIndex codec=$codec; reopening through proxy',
    );
    _errorRecoveryTimer?.cancel();
    unawaited(_retryProxyAfterBadFormat(token));
  }

  void _rememberMpvLine(String line) {
    _mpvLogTail.add(line);
    if (_mpvLogTail.length > 24) {
      _mpvLogTail.removeAt(0);
    }
  }

  /// Writes what the engine was waiting on into the app log.
  ///
  /// A silent open is the one failure with no error to report: mpv accepted
  /// the URL and then either never fetched, fetched and refused to demux, or
  /// reached the end. Those three look identical from the outside and each
  /// asks for a different fix, so the properties that tell them apart - plus
  /// the engine's own last messages and what the proxy did for this source -
  /// go into `/logs` before anything is retried.
  Future<void> _describeSilentOpen() async {
    final native = _native;
    if (native == null) return;
    const keys = <String>[
      'idle-active',
      'core-idle',
      'eof-reached',
      'paused',
      'paused-for-cache',
      'cache-buffering-state',
      'cache-speed',
      'demuxer-cache-duration',
      'demuxer-cache-idle',
      'video-format',
      'audio-format',
      'width',
      'height',
      'time-pos',
    ];
    final parts = <String>[];
    for (final key in keys) {
      try {
        final value = await native.getProperty(
          key,
          waitForInitialization: false,
        );
        parts.add('$key=$value');
      } catch (_) {}
    }
    if (parts.isNotEmpty) _trace?.warn('engine-state', parts.join(' '));
    final tail = _mpvLogTail.length > 12
        ? _mpvLogTail.sublist(_mpvLogTail.length - 12)
        : _mpvLogTail;
    for (final line in tail) {
      _trace?.warn('mpv', line);
    }
    final proxied = LocalProxyService.recentEvents;
    if (proxied.isNotEmpty) _trace?.warn('proxy', proxied.join(' ; '));
  }

  /// What to do about a source that opened and never drew.
  ///
  /// A direct open that never produced a video track gets one proxy retry,
  /// whose playlist rewriting and segment relabelling help with some CDNs.
  /// Direct is the normal first path because it avoids an unnecessary local
  /// HTTP hop for streams that mpv can open itself.
  Future<void> _recoverFromSilentOpen(int token) async {
    final streams = _resolved?.streams ?? _candidates;
    if (_attemptIndex < 0 || _attemptIndex >= streams.length) return;
    final stream = streams[_attemptIndex];
    final at = _attemptStartAt > Duration.zero ? _attemptStartAt : null;
    final url = AppUtils.normalizeUrl(stream.url);
    final headers = playbackHeaders(stream);

    await _describeSilentOpen();
    if (_disposed || !mounted || token != _openToken) return;

    final isTorrent = isTorrentSource(stream);
    if (!isTorrent && !_attemptTriedProxy) {
      if (await _tryProxyFallback(url, headers, at, token)) return;
    } else if (!_attemptTriedDirect) {
      if (await _tryDirectOpen(url, headers, at, token)) return;
    }
    if (_disposed || !mounted || token != _openToken) return;

    // The last source gets the same two turns, and then the viewer is told
    // what happened instead of being left on a spinner that never answers.
    final reason =
        'no picture within ${_attemptWatchdogWait.inSeconds} seconds';
    _recordProviderHealth(success: false, reason: reason);
    if (_attemptIndex + 1 >= streams.length) {
      _lastEngineError = reason;
    }
    _failoverNext();
  }

  /// Which leash the source on screen has earned.
  ///
  /// Read off the URL rather than the engine: a source that redirects to a
  /// playlist is opened by its original address, and a `.m3u8` there is still
  /// a playlist on the other side.
  Duration get _watchdogWait {
    final streams = _resolved?.streams ?? _candidates;
    if (_attemptIndex < 0 || _attemptIndex >= streams.length) {
      return _kSilentOpenWatchdog;
    }
    final stream = streams[_attemptIndex];
    if (isTorrentSource(stream)) {
      return const Duration(seconds: 60);
    }
    final uri = Uri.tryParse(AppUtils.normalizeUrl(stream.url));
    return uri != null && looksLikeHls(uri)
        ? _kSilentOpenWatchdogHls
        : _kSilentOpenWatchdog;
  }

  /// Feeds the source-selection ranking what actually happened. Elapsed time
  /// here is time to first picture, which is the number a viewer feels - not
  /// how quickly the add-on listed the link.
  void _recordProviderHealth({
    required bool success,
    Duration? responseTime,
    String? reason,
  }) {
    final id = _attemptProviderId;
    if (id.isEmpty) return;
    final enabled =
        _read(playerSettingsProvider).asData?.value.autoHealthScoringEnabled ??
        true;
    if (!enabled) return;
    try {
      final health = _read(providerHealthServiceProvider);
      if (success) {
        health.recordSuccess(id, responseTime: responseTime);
      } else {
        health.recordFailure(id, reason: reason);
      }
    } catch (_) {}
  }

  double get _bufferRatio {
    if (_duration.inMilliseconds <= 0) return 0.0;
    // mpv reports buffer either as forward duration ahead or absolute timestamp
    Duration bufferedEnd = _buffer;
    if (_buffer < _position) {
      bufferedEnd = _position + _buffer;
    }
    if (bufferedEnd < _position) {
      bufferedEnd = _position;
    }
    return (bufferedEnd.inMilliseconds / _duration.inMilliseconds).clamp(
      0.0,
      1.0,
    );
  }

  Future<void> _startPlayback({bool isAdvance = false}) async {
    _trace = PlaybackTrace('mediakit');
    setState(() {
      _isLoading = true;
      _error = '';
    });

    try {
      final ep = _effectiveCurrentEpisode;
      unawaited(_loadSkipSegments(ep));

      ResumePoint? resumePoint;
      if (!isAdvance) {
        final resumeLookup = resolveResumePoint(
          read: _read,
          item: _item,
          episode: ep,
          videoUrl: _currentVideoUrl,
        );

        final localResume = resumePointFor(
          read: _read,
          item: _item,
          episode: ep,
          videoUrl: _currentVideoUrl,
        );

        resumePoint = localResume;
        try {
          resumePoint = await resumeLookup.timeout(
            const Duration(milliseconds: 300),
            onTimeout: () => localResume,
          );
        } catch (_) {
          resumePoint = localResume;
        }
      } else {
        final repo = _read(historyRepositoryProvider);
        final epPos = repo.getEpisodePosition(
          _currentVideoUrl,
          mainUrl: _item.url,
          season: ep?.season,
          episode: ep?.episode,
        );
        final epDur = repo.getEpisodeDuration(
          _currentVideoUrl,
          mainUrl: _item.url,
          season: ep?.season,
          episode: ep?.episode,
        );
        if (epPos > 0 &&
            epDur > 0 &&
            (epPos / epDur) < kCompletedFraction &&
            (epPos / epDur) >= 0.01) {
          resumePoint = ResumePoint(
            position: Duration(milliseconds: epPos),
            total: Duration(milliseconds: epDur),
          );
        }
      }
      _trace?.lap('resume');

      // The details screen starts resolving links as soon as it opens, and
      // Play is often pressed before that lookup has finished. Wait on it
      // rather than starting a second, identical one from scratch.
      final handedIn = _currentVideoUrl == widget.videoUrl
          ? widget.preloadedStreams
          : null;
      List<StreamResult>? warm;
      if (handedIn == null) {
        final wasInFlight = StreamPrewarmer.instance.isInFlight(
          _currentVideoUrl,
        );
        warm = (await StreamPrewarmer.instance.awaitPrewarmed(
          _currentVideoUrl,
        ))?.streams;
        if (_disposed) return;
        _trace?.lap(
          'prewarm',
          warm == null
              ? 'miss in-flight=$wasInFlight '
                    'key=${StreamPrewarmer.fingerprint(_currentVideoUrl)}'
              : 'hit streams=${warm.length} waited=$wasInFlight',
        );
      }

      final resolved = await resolvePlayback(
        read: _read,
        item: _item,
        videoUrl: _currentVideoUrl,
        preloadedStreams: handedIn ?? warm,
        // A tapped row opens at once - its check runs behind the open and only
        // steers failover. An auto-picked list is speed-raced instead, so a
        // slow first mirror does not hold the screen.
        //
        // That check is a handful of range requests nobody asked for, so it is
        // skipped on a metered link: the preferred source opens as it stands,
        // and failover still covers one that turns out dead.
        // When AI Intent Pre-Fetch is active, bypass the 1.6s speed probe delay
        // to achieve instant time-to-first-frame handshake.
        probeCandidates:
            (_read(aiSettingsProvider).asData?.value.aiEnabled == true &&
                _read(aiSettingsProvider).asData?.value.intentPreFetch == true)
            ? 1
            : (await isOnMeteredNetwork() ? 1 : kSpeedProbeCandidates),
        probeBudget:
            (_read(aiSettingsProvider).asData?.value.aiEnabled == true &&
                _read(aiSettingsProvider).asData?.value.intentPreFetch == true)
            ? const Duration(milliseconds: 250)
            : kSpeedProbeBudget,
        isCancelled: () => _disposed,
        onCandidates: (streams) {
          if (mounted) setState(() => _candidates = streams);
        },
      );

      if (_disposed) return;
      _resolved = resolved;
      _candidates = resolved.streams;
      _attemptIndex = resolved.index;
      _trace?.lap(
        'resolved',
        'streams=${resolved.streams.length} index=${resolved.index}',
      );

      _token++;
      _recorder = PlaybackProgressRecorder(
        read: _read,
        item: _item,
        episode: ep,
        videoUrl: _currentVideoUrl,
        token: _token,
      );

      _tracker = PlaybackTracker(
        read: _read,
        item: _item,
        episode: ep,
        videoUrl: _currentVideoUrl,
        token: _token,
      );

      final startPosition =
          widget.resumeAt ?? resumePoint?.position ?? Duration.zero;
      // A silent resume deserves a way to notice it and undo it. Only when the
      // saved position chose the start: an explicit resumeAt (a hand-off or a
      // retry) is not news to the viewer.
      _resumeHintPosition =
          widget.resumeAt == null && startPosition > Duration.zero
          ? startPosition
          : null;
      // mpv reads its hwdec, cache and demuxer limits when the media opens.
      // These used to be applied without waiting, so the first open raced them
      // and could start with defaults. Resolution has been running meanwhile,
      // so awaiting here normally costs nothing.
      await _mpvConfig;
      if (_disposed) return;
      await _openCandidate(_attemptIndex, startAt: startPosition);
    } catch (e) {
      if (_disposed || !mounted) return;
      setState(() {
        _isLoading = false;
        _error = '$e';
      });
    }
  }

  /// Opens [index] on the engine.
  ///
  /// Resolution has already picked it: a tapped source that answered opens as
  // ---------------------------------------------------------------------------
  // Torrent status polling — shows live speed/peers during "Preparing torrent…"
  // and acts as a speed watchdog: if after 30 s the download speed is still
  // below 50 KB/s the source is abandoned.
  // ---------------------------------------------------------------------------

  void _startTorrentStatusPolling() {
    _stopTorrentStatusPolling();
    _torrentSpeedWatchdogTicks = 0;
    _torrentStatusText = '';
    _torrentStatusTimer = Timer.periodic(
      const Duration(seconds: 2),
      (_) => _pollTorrentStatus(),
    );
  }

  void _stopTorrentStatusPolling() {
    _torrentStatusTimer?.cancel();
    _torrentStatusTimer = null;
    _torrentSpeedWatchdogTicks = 0;
    if (mounted && _torrentStatusText.isNotEmpty) {
      setState(() => _torrentStatusText = '');
    }
  }

  Future<void> _pollTorrentStatus() async {
    if (_disposed || !mounted) {
      _stopTorrentStatusPolling();
      return;
    }
    final torrentService = _read(torrentServiceProvider);
    final status = await torrentService.getCurrentStatus();
    if (_disposed || !mounted) return;

    if (status != null) {
      final dlSpeed = status.downloadSpeed; // bytes/s
      final dlKbps = (dlSpeed / 1024).toStringAsFixed(0);
      final seeds = status.seeds;
      final peers = status.peers;

      setState(() {
        _torrentStatusText =
            'Torrent: $dlKbps KB/s · $seeds seeds · $peers peers';
      });

      // Speed watchdog: 30 s = 15 ticks at 2 s intervals
      _torrentSpeedWatchdogTicks++;
      if (_torrentSpeedWatchdogTicks >= 15 && dlSpeed < 50 * 1024) {
        // 30 seconds of < 50 KB/s — this swarm is too slow
        if (kDebugMode) {
          debugPrint('Torrent speed watchdog: $dlKbps KB/s after '
              '${_torrentSpeedWatchdogTicks * 2}s — failing over');
        }
        _stopTorrentStatusPolling();
        _failoverNext();
      }
    }
  }

  /// tapped, and only one that left the check waiting was replaced by a
  /// quicker mirror. A URL the engine rejects gets one retry through the
  /// local proxy before failover.
  Future<void> _openCandidate(
    int index, {
    Duration startAt = Duration.zero,
  }) async {
    final streams = _resolved?.streams ?? _candidates;
    if (streams.isEmpty) return;
    if (index < 0 || index >= streams.length) {
      if (_maybeHandOffToOtherEngine()) return;
      if (mounted) {
        setState(() {
          _isLoading = false;
          _isSwitching = false;
          _error = _lastEngineError.isEmpty
              ? 'All available sources failed to play.'
              : 'Playback failed: $_lastEngineError';
        });
      }
      return;
    }

    final stream = streams[index];

    final switching = _hasPlayedOnce;
    _attemptIndex = index;
    _errorRecoveryTimer?.cancel();
    _lastEngineError = '';
    final token = ++_openToken;

    if (mounted) {
      setState(() {
        if (switching) {
          _isSwitching = true;
        } else {
          _isLoading = true;
        }
        _error = '';
      });
    }

    String? playableUrl;
    if (isTorrentSource(stream)) {
      final torrentService = _read(torrentServiceProvider);
      _startedTorrent = true;
      _startTorrentStatusPolling();
      playableUrl = await torrentService.getStreamUrl(
        stream.url,
        fileIndex: stream.fileIndex,
        season: _effectiveCurrentEpisode?.season,
        episode: _effectiveCurrentEpisode?.episode,
      );
      if (_disposed || token != _openToken) return;
      if (playableUrl == null) {
        _stopTorrentStatusPolling();
        _failoverNext();
        return;
      }
    } else {
      playableUrl = AppUtils.normalizeUrl(stream.url);
    }

    final headers = playbackHeaders(stream);
    final url = playableUrl;
    final at = startAt > Duration.zero && !isLiveSource(_item, _currentVideoUrl)
        ? startAt
        : null;

    _startupWatchdog?.cancel();
    _startupWatchdog = null;
    _attemptOpenedAt = null;
    _attemptStartAt = at ?? Duration.zero;
    _hasAppliedResumeSeek = false;
    _attemptHasVideoTrack = false;
    _startupClock.reset();
    _hasViewerPausedDuringStartup = false;
    _attemptSawVideoParamsReset = !_state.hasVideo;
    _attemptTriedProxy = false;
    _attemptTriedDirect = true;
    _unrecognizedFormatErrors = 0;
    _attemptProviderId = providerIdForStream(
      stream,
      fallback: _item.provider ?? '',
    );
    _trace?.lap(
      'open',
      'attempt=$index source=${stream.providerName} quality=${stream.source}',
    );
    _autoSubtitlesFetched = false;
    _loadSourceSubtitles(stream, headers, at ?? Duration.zero);

    // HLS goes through the local proxy first while its parallel prefetcher
    // is on. Several CDNs (JC2's Nebula among them, measured 2026-12-02) pace
    // every connection to about real time after a short burst; FFmpeg's HLS
    // reader fetches one segment at a time, so a direct open can never get
    // ahead of playback however large mpv's cache is. Eight parallel fetches
    // of the same segments ran about six times faster. Direct stays the
    // fallback: the silent-open and bad-format recovery try it next.
    final openUri = Uri.tryParse(url);
    if (!isTorrentSource(stream) &&
        openUri != null &&
        looksLikeHls(openUri) &&
        SegmentPrefetchManager.instance.enabled) {
      _attemptTriedDirect = false;
      _trace?.lap('open-proxy-first', 'attempt=$index');
      if (await _tryProxyFallback(url, headers, at, token)) return;
      if (_disposed || !mounted || token != _openToken) return;
      _attemptTriedDirect = true;
    }

    try {
      // Open the provider URL on mpv directly. playbackHeaders() always
      // supplies a User-Agent, so treating any non-empty header map as a
      // reason to use the local proxy routed every normal HTTP stream through
      // an extra hop. The proxy remains the fallback for other streams that
      // need playlist rewriting, header repair, or disguised-segment
      // relabelling.
      await _applyRequestHeaders(headers);

      _attemptOpenedAt = DateTime.now();
      await _backend.open(url, headers: headers, start: at ?? Duration.zero);
      if (_disposed || !mounted || token != _openToken) return;
      _armStartupWatchdog(token);
      _markPlayingIfStarted();
    } catch (e) {
      if (kDebugMode) debugPrint('[MediaKit] Failed to open stream $index: $e');
      _trace?.warn('open-failed', 'attempt=$index error=${e.runtimeType}');
      if (_disposed || !mounted || token != _openToken) return;
      if (await _tryProxyFallback(url, headers, at, token)) return;
      _recordProviderHealth(success: false, reason: 'could not open: $e');
      _failoverNext();
    }
  }

  /// Hands the source's own headers to mpv. The User-Agent is set once at
  /// startup and the Referer has its own property, so neither goes in the
  /// free-form field list.
  Future<void> _applyRequestHeaders(Map<String, String> headers) async {
    final native = _native;
    if (native == null) return;
    await native.setProperty(
      'referer',
      headers['Referer'] ?? headers['referer'] ?? '',
    );
    final fields = [
      for (final e in headers.entries)
        if (!const {'referer', 'user-agent'}.contains(e.key.toLowerCase()))
          '${e.key}: ${e.value}',
    ];
    await native.setProperty('http-header-fields', fields.join(','));
  }

  void _markPlayingIfStarted() {
    setState(() {
      if (_state.isPlaying) {
        _isLoading = false;
        _isSwitching = false;
        _hasPlayedOnce = true;
        _stopTorrentStatusPolling();
      }
    });
  }

  /// Retries an engine-rejected URL through the local proxy, which can hand
  /// mpv a URL shape it accepts and carries the source's own headers on every
  /// request.
  Future<bool> _tryProxyFallback(
    String url,
    Map<String, String> headers,
    Duration? at,
    int token,
  ) async {
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.scheme.startsWith('http')) return false;
    if (uri.host == '127.0.0.1' ||
        uri.host == 'localhost' ||
        _attemptTriedProxy) {
      return false;
    }
    _attemptTriedProxy = true;
    try {
      _unrecognizedFormatErrors = 0;
      await LocalProxyService.instance.startServer();
      final proxyUrl = LocalProxyService.instance.getProxyUrl(
        url,
        headers: headers,
      );
      final native = _native;
      if (native != null) {
        await native.setProperty('referer', '');
        await native.setProperty('http-header-fields', 'X-Local-Proxy: 1');
      }
      _attemptOpenedAt = DateTime.now();
      _attemptHasVideoTrack = false;
      _startupClock.reset();
      _hasViewerPausedDuringStartup = false;
      _attemptSawVideoParamsReset = !_state.hasVideo;
      await _backend.open(proxyUrl, headers: headers, start: at ?? Duration.zero);
      if (_disposed || !mounted || token != _openToken) return true;
      _trace?.lap('proxy-retry', 'reopened attempt=$_attemptIndex');
      _armStartupWatchdog(token);
      _markPlayingIfStarted();
      return true;
    } catch (e) {
      if (kDebugMode) debugPrint('[MediaKit] Proxy fallback failed: $e');
      _trace?.warn('proxy-retry', 'failed ${e.runtimeType}');
      return false;
    }
  }

  /// Retries a source that was opened through the proxy directly on the
  /// engine's own HTTP stack.
  ///
  /// The direct path is the control for a silent proxied open: it removes the
  /// local listener, the URL rewrite, the header sanitiser and the DoH answer
  /// in one step, so a source that plays this way was failed by the proxy and
  /// one that does not was failed by itself. The source's own headers still go
  /// with it, since some mirrors refuse a bare request.
  Future<bool> _tryDirectOpen(
    String url,
    Map<String, String> headers,
    Duration? at,
    int token,
  ) async {
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.scheme.startsWith('http')) return false;
    if (uri.host == '127.0.0.1' ||
        uri.host == 'localhost' ||
        _attemptTriedDirect) {
      return false;
    }
    _attemptTriedDirect = true;
    try {
      _unrecognizedFormatErrors = 0;
      await _applyRequestHeaders(headers);
      _attemptOpenedAt = DateTime.now();
      _attemptHasVideoTrack = false;
      _startupClock.reset();
      _hasViewerPausedDuringStartup = false;
      _attemptSawVideoParamsReset = !_state.hasVideo;
      await _backend.open(url, headers: headers, start: at ?? Duration.zero);
      if (_disposed || !mounted || token != _openToken) return true;
      _trace?.lap('direct-retry', 'reopened attempt=$_attemptIndex');
      _armStartupWatchdog(token);
      _markPlayingIfStarted();
      return true;
    } catch (e) {
      if (kDebugMode) debugPrint('[MediaKit] Direct fallback failed: $e');
      _trace?.warn('direct-retry', 'failed ${e.runtimeType}');
      return false;
    }
  }

  /// Whether this engine should give up and hand the stream to the other one.
  ///
  /// Called only when this engine has nothing left: every source failed, or
  /// the list ran out. One automatic hop per playback - a hand-off screen
  /// never hands back - keeps two engines that both cannot play a stream from
  /// bouncing the viewer forever.
  bool _maybeHandOffToOtherEngine() {
    if (_disposed) return false;
    final settings =
        _read(playerSettingsProvider).asData?.value ?? const PlayerSettings();
    if (!shouldHandOffToOtherEngine(
      settingEnabled: settings.autoEngineFailover,
      alreadyHandedOff: _handedOffEngine || widget.isEngineHandoff,
      platformSupported: engineFailoverPlatformSupported(defaultTargetPlatform),
    )) {
      return false;
    }
    final target = _backend.engine.other;
    _trace?.warn('engine-handoff', 'to ${target.label}');
    unawaited(_switchEngine(target, fromFailover: true));
    return true;
  }

  /// The failed frame's "try the other engine" button. User-driven, so it
  /// overrides the one-hop rule; the swap still counts as the hop, so the
  /// new engine cannot bounce straight back on its own.
  void _switchEngineManually() {
    if (_disposed) return;
    final target = _backend.engine.other;
    _trace?.warn('engine-handoff', 'manual to ${target.label}');
    unawaited(_switchEngine(target));
  }

  /// Replaces the engine under the same screen and resumes where playback
  /// was. Nothing above the backend is rebuilt: controls, sheets, subtitles,
  /// next-episode and resume state all carry over.
  ///
  /// A failover hand-off starts the other engine on the first source (this
  /// engine has failed them all); a manual switch keeps the current one.
  Future<void> _switchEngine(
    PlaybackEngine target, {
    bool fromFailover = false,
  }) async {
    if (_disposed || _backend.engine == target) return;
    if (target == PlaybackEngine.vlc &&
        !engineFailoverPlatformSupported(defaultTargetPlatform)) {
      return;
    }
    _handedOffEngine = true;
    final resumeAt = _position;
    final old = _backend;
    final volume = old.snapshot.value.volume;
    final rate = old.snapshot.value.rate;

    // Nothing from the outgoing engine may act on the incoming one.
    _openToken++;
    _errorRecoveryTimer?.cancel();
    _trackSwitchWatchdog?.cancel();
    _startupWatchdog?.cancel();
    _startupWatchdog = null;
    _seekStallTimer?.cancel();
    _midstreamStallWatchdog?.cancel();
    _unlistenPlayerStreams();

    final next = _createBackend(target);
    setState(() {
      _backend = next;
      _firstFrameShown = false;
      _isSwitching = _hasPlayedOnce;
      _isLoading = !_hasPlayedOnce;
      _error = '';
    });
    _listenPlayerStreams();
    // The outgoing surface leaves the tree with this frame; free its engine
    // after that, never under a widget still drawing it.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(old.dispose());
    });

    unawaited(next.setVolume(volume));
    if (rate != 1.0) unawaited(next.setRate(rate));
    await _mpvConfig;
    if (_disposed || !mounted || !identical(_backend, next)) return;
    final index = handoffStartIndex(
      fromFailover: fromFailover,
      attemptIndex: _attemptIndex,
      sourceCount: (_resolved?.streams ?? _candidates).length,
    );
    _trace?.lap(
      'engine-ready',
      '${target.label} attempt=$index at=${resumeAt.inSeconds}s',
    );
    await _openCandidate(index, startAt: resumeAt);
  }

  /// Builds the engine for [engine]. libVLC is only built where the plugin
  /// ships (Windows, Android); anywhere else media_kit plays.
  PlaybackBackend _createBackend(PlaybackEngine engine) {
    if (engine == PlaybackEngine.vlc &&
        engineFailoverPlatformSupported(defaultTargetPlatform)) {
      final settings =
          _read(playerSettingsProvider).asData?.value ??
          _settings ??
          const PlayerSettings();
      final rendition = _rendition ??= RenditionGovernor(
        deviceCap: adaptiveMaxHeightFor(
          // Unresolved is not "capable": the conservative answer is right
          // when nothing is known.
          tier:
              _read(deviceProfileProvider).asData?.value.tier ??
              DeviceTier.standard,
          panelHeightPx: _panelHeightPx(),
          hardwareDecode: hardwareDecodeAvailable(
            platform: defaultTargetPlatform,
            preference: settings.hardwareDecoding,
          ),
        ),
      );
      _videoController = null;
      _mpvConfig = Future<void>.value();
      _trace?.lap('engine', 'vlc ceiling=${rendition.cap}p');
      return createVlcBackend(
        settings: settings,
        adaptiveMaxHeight: rendition.cap,
        bufferMb: _bufferPlan().megabytes,
        isLive: (_) => isLiveSource(_item, _currentVideoUrl),
        currentMaxHeight: () => rendition.cap,
      );
    }
    // Auto steps the rendition down when the decoder cannot keep up; Fixed
    // never does. The governor is kept across reopens and reset per title.
    if (_read(performanceModeProvider) == PerformanceMode.auto) {
      _rendition ??= RenditionGovernor(deviceCap: _deviceRenditionCap());
    }
    final player = Player(
      configuration: PlayerConfiguration(
        title: 'Aether',
        bufferSize: _bufferPlan().megabytes * 1024 * 1024,
        // `info`, not `error`: a source that opens and then draws nothing
        // usually has no error to report, only messages about what it was
        // waiting on. They are kept in [_mpvLogTail] and surfaced in-app when
        // the startup watchdog fires.
        logLevel: MPVLogLevel.info,
      ),
    );
    final video = VideoController(
      player,
      configuration: VideoControllerConfiguration(
        enableHardwareAcceleration: _settings?.hardwareDecoding ?? true,
        // auto-safe on Android resolves to mediacodec-copy, the hardware
        // decoder that works with media_kit's GL texture (see mpv_tuning).
        hwdec: Platform.isWindows
            ? 'auto-copy'
            : (Platform.isAndroid ? 'auto-safe' : 'auto'),
      ),
    );
    _videoController = video;
    unawaited(
      video.waitUntilFirstFrameRendered.then((_) {
        if (_disposed || !mounted || !identical(_videoController, video)) {
          return;
        }
        setState(() => _firstFrameShown = true);
      }),
    );
    _mpvConfig = _applyMpvOptimizations(player);
    return MediaKitBackend(player);
  }

  /// The shortest side of the screen in physical pixels, or 0 on a desktop,
  /// where the window is resized mid-playback and its size caps nothing.
  int _panelHeightPx() {
    if (_read(deviceProfileProvider).asData?.value.isDesktopOS ?? false) {
      return 0;
    }
    final view = WidgetsBinding.instance.platformDispatcher.implicitView;
    return view?.physicalSize.shortestSide.round() ?? 0;
  }

  /// Samples libVLC's decoder counters while it plays, so [_rendition] can
  /// tell a decoder that cannot keep up (lower the ceiling) from a network
  /// that cannot (leave it).
  void _startDecoderHealth() {
    _decoderHealthTimer?.cancel();
    _decoderHealthTimer = null;
    _decoderBaseline = null;
    // Fixed is a pin: nothing steps the rendition down under it.
    if (_read(performanceModeProvider) == PerformanceMode.fixed) return;
    final b = _backend;
    final read = switch (b) {
      VlcBackend() => b.pictureCounters,
      MediaKitBackend() => b.pictureCounters,
      _ => null,
    };
    if (read == null) return;
    _decoderHealthTimer = Timer.periodic(
      const Duration(seconds: 4),
      (_) => unawaited(_sampleDecoderHealth(b, read)),
    );
  }

  Future<void> _sampleDecoderHealth(
    PlaybackBackend b,
    Future<({bool available, int displayed, int lost})?> Function() read,
  ) async {
    if (_disposed || !identical(_backend, b)) return;
    if (!_startupClock.isMoving || _isBuffering || !_state.isPlaying) {
      _decoderBaseline = null;
      return;
    }
    final counters = await read();
    if (_disposed || !identical(_backend, b) || counters == null) return;
    final now = DateTime.now();
    final base = _decoderBaseline;
    final startedAt = _decoderWindowStart;
    if (base == null || startedAt == null) {
      _decoderBaseline = (displayed: counters.displayed, lost: counters.lost);
      _decoderWindowStart = now;
      return;
    }
    final measured = now.difference(startedAt);
    if (measured < kVideoHealthWindow) return;
    _decoderBaseline = null;
    final health = videoHealthFor(
      statsAvailable: counters.available,
      hasVideoTrack: _state.hasVideo,
      measuredFor: measured,
      displayed: counters.displayed - base.displayed,
      lost: counters.lost - base.lost,
    );
    final ceiling = _rendition?.onWindow(
      health,
      windowStartedAt: startedAt,
      at: now,
    );
    if (ceiling == null) return;
    if (b is MediaKitBackend) {
      // libmpv switches rendition in place, so the stream is not reopened.
      _trace?.warn(
        'rendition',
        'decoder behind (${health.name}); ceiling ${ceiling}p, switching',
      );
      _applyMediaKitCeiling(ceiling);
      return;
    }
    _trace?.warn(
      'rendition',
      'decoder behind (${health.name}); ceiling ${ceiling}p, reopening',
    );
    unawaited(_openCandidate(_attemptIndex, startAt: _position));
  }

  /// Moves libmpv to the tallest rendition under [cap]. A viewer's own quality
  /// choice always wins over the governor.
  void _applyMediaKitCeiling(int cap) {
    final manual = _manualQualitySelection;
    if (manual != null && manual != 'Auto') return;
    final id = renditionTrackFor(_videoTracks.value, cap);
    if (id == null) return;
    unawaited(_backend.setVideoTrack(id));
  }

  /// The highest rendition this device starts at, from its tier, the panel and
  /// whether hardware decoding is on.
  int _deviceRenditionCap() {
    final settings =
        _read(playerSettingsProvider).asData?.value ??
        _settings ??
        const PlayerSettings();
    return adaptiveMaxHeightFor(
      tier: _read(effectiveDeviceTierProvider),
      panelHeightPx: _panelHeightPx(),
      hardwareDecode: hardwareDecodeAvailable(
        platform: defaultTargetPlatform,
        preference: settings.hardwareDecoding,
      ),
    );
  }

  void _failoverNext() {
    final streams = _resolved?.streams ?? _candidates;
    if (_attemptIndex + 1 < streams.length) {
      _trace?.warn(
        'failover',
        'attempt=$_attemptIndex -> ${_attemptIndex + 1}/${streams.length}',
      );
      _openCandidate(_attemptIndex + 1, startAt: _position);
    } else {
      _trace?.warn('gave-up', 'no source left');
      // This engine is out of road. Before raising the failed frame, offer
      // the stream to the other engine once - it may simply play what this
      // one could not.
      if (_maybeHandOffToOtherEngine()) return;
      // Every cached link failed in both engines: a retry must resolve fresh
      // ones rather than reopen the same dead list.
      StreamPrewarmer.instance.invalidate(_currentVideoUrl);
      if (mounted) {
        setState(() {
          _isLoading = false;
          _error = _lastEngineError.isEmpty
              ? 'Playback failed. No more available streams.'
              : 'Playback failed: $_lastEngineError';
        });
      }
    }
  }

  /// The URL of the stream the engine is on, or null before a stream is
  /// chosen. The attempt index is advanced by failover and replaced on a retry,
  /// and a progress sample should never be the thing that indexes past the
  /// list.
  String? get _currentStreamUrl {
    final streams = _resolved?.streams ?? _candidates;
    if (_attemptIndex < 0 || _attemptIndex >= streams.length) return null;
    return streams[_attemptIndex].url;
  }

  void _maybeRecordProgress(Duration pos) {
    final now = DateTime.now();
    if (now.difference(_lastProgressSave).inSeconds >= 5) {
      _lastProgressSave = now;
      final dur = _duration;
      if (dur > Duration.zero) {
        final sample = ProgressSample(
          position: pos,
          duration: dur,
          token: _token,
        );
        _recorder?.record(sample, lastStreamUrl: _currentStreamUrl);
        _tracker?.onPlaying(sample);
      }
    }
  }

  /// Writes the position now, without ending the session.
  void _flushProgress() {
    final dur = _duration;
    if (dur <= Duration.zero) return;
    _recorder?.record(
      ProgressSample(position: _position, duration: dur, token: _token),
      lastStreamUrl: _currentStreamUrl,
      force: true,
    );
  }

  void _recordFinalProgress() {
    if (_duration <= Duration.zero) return;
    _flushProgress();
    _tracker?.finish();
  }

  void _startControlsTimer() {
    _hideControlsTimer?.cancel();
    _hideControlsTimer = Timer(const Duration(seconds: 4), () {
      if (mounted && _playing) {
        setState(() => _controlsVisible = false);
        _reclaimRemoteFocus();
      }
    });
  }

  /// On a television, focus left on a control that has just faded out would
  /// keep the D-pad walking around invisible buttons; it goes back to the
  /// player, where Left/Right seek and OK or Up brings the controls back.
  void _reclaimRemoteFocus() {
    if (_isTv && !_focusNode.hasPrimaryFocus) _focusNode.requestFocus();
  }

  /// A remote's play/pause, transport and episode keys, and the D-pad, on a
  /// television. Returns null for a key it leaves to the rest of the handler.
  ///
  /// The shape follows the VLC controls, which were tuned on a remote: with
  /// nothing focused the arrows are transport (Left/Right seek, Up/Down and
  /// OK bring up the controls), and once a control has focus they are left
  /// to focus traversal, so every button in the player can be reached.
  KeyEventResult? _handleRemoteKey(FocusNode node, LogicalKeyboardKey key) {
    // Media keys mean the same thing everywhere, focused control or not.
    if (key == LogicalKeyboardKey.mediaPlayPause) {
      _togglePlayPause();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.mediaPlay) {
      if (!_playing) unawaited(_backend.play());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.mediaPause) {
      if (_playing) unawaited(_backend.pause());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.mediaFastForward ||
        key == LogicalKeyboardKey.gameButtonRight1) {
      _seekRelative(_seekStep, reveal: !_isTv);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.mediaRewind ||
        key == LogicalKeyboardKey.gameButtonLeft1) {
      _seekRelative(-_seekStep, reveal: !_isTv);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.mediaTrackNext ||
        key == LogicalKeyboardKey.channelUp) {
      if (_hasNextEpisode) unawaited(_advance());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.mediaTrackPrevious ||
        key == LogicalKeyboardKey.channelDown) {
      final prev = _previousEpisode;
      if (prev != null) {
        rollForwardHistory(read: _read, item: _item, next: prev);
        unawaited(_startEpisode(prev));
      }
      return KeyEventResult.handled;
    }
    if (!_isTv) return null;

    final isOk =
        key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.gameButtonA;
    final direction = switch (key) {
      LogicalKeyboardKey.arrowLeft => TraversalDirection.left,
      LogicalKeyboardKey.arrowRight => TraversalDirection.right,
      LogicalKeyboardKey.arrowUp => TraversalDirection.up,
      LogicalKeyboardKey.arrowDown => TraversalDirection.down,
      _ => null,
    };
    if (!isOk && direction == null) return null;

    // A control has focus: OK presses it and the arrows move between
    // controls. Only keep the controls from fading while the viewer is busy.
    if (!node.hasPrimaryFocus) {
      _startControlsTimer();
      // Up from a bottom control: if nothing is directly above it, go to the
      // top bar instead of stopping dead.
      if (direction == TraversalDirection.up) {
        // Below the middle of the screen is the bottom bar: Up always goes to
        // the top bar's right-most button. Directional movement from there
        // would pick the nearest thing above, which is the back button.
        final focusBox =
            FocusManager.instance.primaryFocus?.context?.findRenderObject();
        final inBottomHalf = focusBox is RenderBox &&
            focusBox.attached &&
            focusBox.localToGlobal(Offset.zero).dy >
                MediaQuery.sizeOf(context).height / 2;
        if (inBottomHalf && _topFocusNode.context != null) {
          _topFocusNode.requestFocus();
        } else {
          FocusManager.instance.primaryFocus?.focusInDirection(
            TraversalDirection.up,
          );
        }
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    if (!_controlsVisible) {
      if (direction == TraversalDirection.left) {
        _seekRelative(-_seekStep, reveal: false);
        return KeyEventResult.handled;
      }
      if (direction == TraversalDirection.right) {
        _seekRelative(_seekStep, reveal: false);
        return KeyEventResult.handled;
      }
      // Up, Down or OK: bring the controls up with a control focused, so the
      // very next press already moves through them.
      _onUserActivity();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_disposed || !mounted) return;
        if (_focusNode.hasPrimaryFocus) _focusNode.nextFocus();
      });
      return KeyEventResult.handled;
    }

    // Controls up but nothing focused yet: OK is play/pause (as on most TV
    // players), an arrow steps into the controls.
    _startControlsTimer();
    if (isOk) {
      _togglePlayPause();
      return KeyEventResult.handled;
    }
    // Hand focus to the transport; the next arrow moves from there.
    _playFocusNode.requestFocus();
    return KeyEventResult.handled;
  }

  void _toggleControlsVisibility() {
    setState(() => _controlsVisible = !_controlsVisible);
    if (_controlsVisible) {
      _startControlsTimer();
    } else {
      _hideControlsTimer?.cancel();
      _reclaimRemoteFocus();
    }
  }

  void _onUserActivity() {
    if (_isScreenLocked) return;
    if (!_controlsVisible) {
      setState(() => _controlsVisible = true);
    }
    _startControlsTimer();
  }

  void _togglePlayPause() {
    _onUserActivity();
    if (_state.isPlaying && !_startupClock.isMoving) {
      _hasViewerPausedDuringStartup = true;
    }
    _backend.togglePlay();
  }

  /// Seeks by [seconds]. [reveal] brings up the controls, as a click or a
  /// keyboard shortcut should; a remote's transport press must not, or the
  /// next arrow is spent moving focus around the controls instead of seeking.
  void _seekRelative(int seconds, {bool reveal = true}) {
    if (reveal) {
      _onUserActivity();
    } else {
      _showToast(seconds > 0 ? '+${seconds}s' : '${seconds}s');
    }
    try {
      HapticFeedback.lightImpact();
    } catch (_) {}
    final newPos = _position + Duration(seconds: seconds);
    final clamped = newPos < Duration.zero
        ? Duration.zero
        : (newPos > _duration ? _duration : newPos);
    _backend.seekTo(clamped);
  }

  Future<void> _toggleFullscreen() async {
    _onUserActivity();
    if (!kIsWeb &&
        (Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
      final isFull = await windowManager.isFullScreen();
      await windowManager.setFullScreen(!isFull);
      if (mounted) {
        setState(() => _isFullscreen = !isFull);
      }
    } else if (!kIsWeb && Platform.isAndroid) {
      final isLandscape =
          MediaQuery.of(context).orientation == Orientation.landscape;
      if (isLandscape) {
        await SystemChrome.setPreferredOrientations([
          DeviceOrientation.portraitUp,
        ]);
      } else {
        await SystemChrome.setPreferredOrientations([
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]);
      }
    }
  }

  Future<void> _togglePip() async {
    _onUserActivity();
    if (kIsWeb) return;
    if (Platform.isAndroid || Platform.isIOS) {
      final platformService = PlayerPlatformService();
      await platformService.enterPip(_state.isPlaying);
      return;
    }
    if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
      if (!_isPipMode) {
        if (_isFullscreen) {
          await _toggleFullscreen();
        }
        try {
          _prePipWindowSize = await windowManager.getSize();
          _prePipWindowPosition = await windowManager.getPosition();
          await windowManager.setAlwaysOnTop(true);
          await windowManager.setSize(const Size(460, 258));
        } catch (_) {}
        if (mounted) {
          setState(() {
            _isPipMode = true;
            _controlsVisible = false;
          });
        }
      } else {
        try {
          await windowManager.setAlwaysOnTop(false);
          if (_prePipWindowSize != null) {
            await windowManager.setSize(_prePipWindowSize!);
          }
          if (_prePipWindowPosition != null) {
            await windowManager.setPosition(_prePipWindowPosition!);
          }
        } catch (_) {}
        if (mounted) {
          setState(() {
            _isPipMode = false;
          });
        }
      }
    }
  }

  /// Replaces the picture's fit - chosen in the More sheet, since it changes
  /// the shape of the picture rather than the playback.
  void _setFit(BoxFit fit) {
    if (fit == _fit) return;
    setState(() => _fit = fit);
  }

  /// Replaces the source's subtitle files for the media that has just been
  /// opened, and puts one on under Auto: the file the viewer was reading
  /// before a reopen, else the source's file in their language.
  ///
  /// Called per attempt, as libVLC's player does, because a failover, a
  /// recovery and a step-down are new media with their own files.
  void _loadSourceSubtitles(
    StreamResult stream,
    Map<String, String> headers,
    Duration startAt,
  ) {
    final previous = _sideCars.active;
    final tracks = _sideCars.replaceSourceTracks([
      for (final sub in stream.subtitles ?? const <SubtitleFile>[])
        if (_playableSubtitleUri(sub.url) case final url?)
          (
            url: url,
            label: sub.label,
            language: sub.lang,
            // A source's subtitles usually sit behind the same checks as its
            // video; a local file has no use for them.
            headers: url.scheme.startsWith('http') ? headers : null,
          ),
    ]);

    final carried = previous?.origin == SideCarOrigin.source
        ? matchSideCar(tracks, previous!)
        : null;
    if (carried != null) {
      _subtitlesOffPending = false;
      unawaited(_sideCars.select(carried, from: startAt));
      return;
    }

    _viewerChoseSubtitle = false;
    _subtitleOffAsked = null;
    final settings =
        _read(playerSettingsProvider).asData?.value ?? const PlayerSettings();
    _subtitlesOffPending = settings.subtitleDefault == SubtitleDefault.off;
    if (_subtitlesOffPending || _sideCars.active != null) return;

    final preferred = preferredSubtitleIndex([
      for (final track in tracks) track.languageCode,
    ], _read(subtitleLanguageProvider));
    if (preferred != null) {
      unawaited(_sideCars.select(tracks[preferred], from: startAt));
    } else {
      unawaited(_autoFetchSubtitlesAsync(startAt));
    }
  }

  bool _autoSubtitlesFetched = false;

  /// Automatically discovers and attaches subtitles from OpenSubtitles v3 in the background
  /// when source streams do not bundle any subtitle tracks.
  Future<void> _autoFetchSubtitlesAsync(Duration startAt) async {
    if (_autoSubtitlesFetched || _viewerChoseSubtitle || _subtitlesOffPending) return;
    _autoSubtitlesFetched = true;

    final target = SubtitleSearchTarget.of(_item, _effectiveCurrentEpisode);
    final prefLang = _read(subtitleLanguageProvider);

    try {
      final dio = _read(dioClientProvider);
      final provider = StremioOpenSubtitlesProvider(dio);
      final results = await provider.search(
        query: target.title,
        imdbId: target.imdbId,
        tmdbId: target.tmdbId,
        season: target.season,
        episode: target.episode,
        language: prefLang,
      );

      if (_disposed || !mounted || _viewerChoseSubtitle || results.isEmpty) return;

      final currentStream = _currentStreamUrl?.toLowerCase() ?? '';
      results.sort((a, b) {
        int scoreA = 0;
        int scoreB = 0;
        if (!a.isHearingImpaired) scoreA += 10;
        if (!b.isHearingImpaired) scoreB += 10;
        final nameA = a.name.toLowerCase();
        final nameB = b.name.toLowerCase();
        if (currentStream.contains('web') && nameA.contains('web')) scoreA += 5;
        if (currentStream.contains('web') && nameB.contains('web')) scoreB += 5;
        if (currentStream.contains('1080') && nameA.contains('1080')) scoreA += 3;
        if (currentStream.contains('1080') && nameB.contains('1080')) scoreB += 3;
        if (currentStream.contains('720') && nameA.contains('720')) scoreA += 2;
        if (currentStream.contains('720') && nameB.contains('720')) scoreB += 2;
        return scoreB.compareTo(scoreA);
      });

      SideCarTrack? firstMatchingTrack;
      for (final sub in results) {
        final subUri = Uri.tryParse(sub.downloadUrl);
        if (subUri != null) {
          final added = _sideCars.addViewerTrack(
            subUri,
            label: sub.name,
            language: sub.language,
          );
          firstMatchingTrack ??= added;
        }
      }

      if (_sideCars.active == null && firstMatchingTrack != null && !_subtitlesOffPending) {
        await _sideCars.select(firstMatchingTrack, from: _position);
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[AutoSubtitles] Background discovery failed: $e');
      }
    }
  }

  /// Turns off a subtitle mpv selected for itself while one of Aether's own
  /// files is on - two on screen at once is never what anyone chose - or while
  /// the setting says Off.
  ///
  /// A standing rule rather than a single call, because mpv can select a
  /// subtitle at the open, when its streams arrive, and again after a seek.
  /// The Off half stands down for the rest of the media the moment the
  /// subtitles sheet is opened.
  void _applySubtitleDefault(String activeId) {
    if (_sideCars.active != null) {
      if (activeId == 'no') {
        _subtitleOffAsked = null;
        return;
      }
      if (activeId == _subtitleOffAsked) return;
      _subtitleOffAsked = activeId;
      unawaited(_backend.setSubtitleTrack(null));
      return;
    }
    if (_viewerChoseSubtitle || !_subtitlesOffPending) return;
    if (activeId == 'no') {
      // Nothing is selected, so the last request landed.
      _subtitleOffAsked = null;
      return;
    }
    if (activeId == _subtitleOffAsked) return;
    _subtitleOffAsked = activeId;
    unawaited(_backend.setSubtitleTrack(null));
  }

  /// A file went on: mpv's own subtitle goes off now, so only one is on
  /// screen.
  void _onSideCars() {
    if (_disposed) return;
    if (_sideCars.active == null) return;
    if (_state.activeSubtitleId == null) return;
    unawaited(_backend.setSubtitleTrack(null));
  }

  /// A file arrived in a format Aether does not read. mpv can be handed
  /// files a different way, but not from here, so the viewer is told rather
  /// than left wondering why the row disappeared.
  void _handSideCarToEngine(SideCarTrack track) {
    if (!mounted) return;
    final l10n = AppLocalizations.of(context);
    if (l10n == null) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(l10n.failedToLoadSubtitles)));
  }

  Uri? _playableSubtitleUri(String value) {
    final uri = Uri.tryParse(value.trim());
    if (uri == null) return null;
    if (uri.scheme == 'file') return uri;
    return uri.scheme.startsWith('http') ? uri : null;
  }

  /// The tracks inside the video, in the panel's rows so a remote can reach
  /// them. mpv's own `no` and `auto` entries are not tracks a viewer picks.
  Future<void> _showAudioTrackDialog() async {
    _onUserActivity();
    final l10n = AppLocalizations.of(context);
    final audioTracks = _state.audioTracks;
    final currentId = _state.activeAudioId;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: HotstarPlayerStyle.panelElevated,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (sheetContext) {
        return PlayerPanelMetricsScope(
          metrics: PlayerPanelMetrics.forTv(_isTv),
          child: SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.72,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  PlayerSheetHeader(
                    title: l10n?.audioTracks ?? 'Audio',
                    isTv: _isTv,
                  ),
                  // One audio track is the norm, and the engine reports it -
                  // there is simply nothing to choose between.
                  if (audioTracks.isEmpty)
                    const PanelEmpty(text: 'Default Audio')
                  else
                    Flexible(
                      child: ListView(
                        shrinkWrap: true,
                        padding: const EdgeInsets.only(bottom: 12),
                        children: [
                          for (final (index, track) in audioTracks.indexed)
                            PanelRow(
                              label:
                                  track.title ??
                                  track.language ??
                                  l10n?.playerTrackNumber(index + 1) ??
                                  'Track ${index + 1}',
                              selected: track.id == currentId,
                              autofocus: track.id == currentId,
                              onTap: () {
                                Navigator.of(sheetContext).maybePop();
                                _viewerChoseAudio = true;
                                if (track.id != currentId) {
                                  _holdThroughTrackChange();
                                  unawaited(_backend.setAudioTrack(track.id));
                                }
                              },
                            ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Future<void> _showSubtitleTrackDialog() async {
    _onUserActivity();
    // Every subtitle choice is made here, so from now on neither the Off
    // default nor Auto touches the track.
    _viewerChoseSubtitle = true;
    _subtitlesOffPending = false;
    _subtitleOffAsked = null;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: HotstarPlayerStyle.panelElevated,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (context) => MediaKitSubtitleSheet(
        sideCars: _sideCars,
        delay: _subtitlePlayback.delayListenable,
        embeddedTracks: _embeddedSubtitles,
        activeEmbeddedId: _activeEmbeddedSubtitle,
        isTv: _isTv,
        onOff: _turnSubtitlesOff,
        onEmbedded: _selectEmbeddedSubtitle,
        onSideCar: (file) => unawaited(_sideCars.select(file, from: _position)),
        onDelay: _setSubtitleDelay,
        onLoadFile: _isTv ? null : () => unawaited(_loadSubtitleFile()),
        onSearch: () => unawaited(_openSubtitleSearch()),
        autoTranslate: _autoTranslate,
        onAutoTranslate: () {
          Navigator.of(context).pop();
          unawaited(_openAutoTranslate());
        },
      ),
    );
  }

  /// Auto-translate's language list, over the player.
  Future<void> _openAutoTranslate() {
    _onUserActivity();
    return showSubtitleTranslateSheet(
      context: context,
      autoTranslate: _autoTranslate,
      isTv: _isTv,
      embeddedOn:
          _sideCars.active == null &&
          !const {null, 'no', 'auto'}.contains(_activeEmbeddedSubtitle.value),
      preferred: [
        Localizations.localeOf(context).languageCode,
        _read(subtitleLanguageProvider),
      ],
    );
  }

  /// Auto-translate took over drawing a track inside the video, or gave it
  /// back to media_kit.
  void _onAutoTranslate() {
    final covers = _autoTranslate.coversEmbedded;
    if (_disposed || !mounted || covers == _coversEmbedded) return;
    setState(() => _coversEmbedded = covers);
  }

  void _turnSubtitlesOff() {
    _viewerChoseSubtitle = true;
    _subtitlesOffPending = true;
    unawaited(_sideCars.select(null));
    unawaited(_backend.setSubtitleTrack(null));
  }

  void _selectEmbeddedSubtitle(BackendTrack track) {
    _viewerChoseSubtitle = true;
    _subtitlesOffPending = false;
    unawaited(_sideCars.select(null));
    unawaited(_backend.setSubtitleTrack(track.id));
  }

  /// Moves the lines against the picture, for both Aether's files and the
  /// tracks mpv draws.
  void _setSubtitleDelay(Duration delay) {
    _subtitlePlayback.setDelay(delay);
    unawaited(_backend.setSubtitleDelay(delay));
  }

  Future<void> _loadSubtitleFile() async {
    final picked = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: const <String>['srt', 'vtt', 'ass', 'ssa', 'sub'],
    );
    final path = picked?.path;
    if (path == null) return;
    await _useSubtitleFile(Uri.file(path), label: picked?.name);
  }

  /// Lists a file the viewer brought and puts it on, filling in as it is read.
  Future<bool> _useSubtitleFile(
    Uri file, {
    String? label,
    String? language,
  }) async {
    _viewerChoseSubtitle = true;
    _subtitlesOffPending = false;
    await _backend.addSubtitle(file, title: label, language: language);
    final track = _sideCars.addViewerTrack(
      file,
      label: label,
      language: language,
    );
    return _sideCars.select(track, from: _position);
  }

  /// The online search, on the same page the libVLC player opens.
  Future<void> _openSubtitleSearch() async {
    _viewerChoseSubtitle = true;
    final target = SubtitleSearchTarget.of(_item, _effectiveCurrentEpisode);
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (context) {
          final l10n = AppLocalizations.of(context)!;
          return Scaffold(
            backgroundColor: const Color(0xFF141414),
            appBar: AppBar(
              backgroundColor: Colors.transparent,
              foregroundColor: Colors.white,
              title: Text(l10n.searchSubtitlesOnline),
            ),
            body: SafeArea(
              child: SubtitleSearchPage(
                target: target,
                onFile: (file, subtitle) => _useSubtitleFile(
                  file,
                  label: subtitle.name.isEmpty ? null : subtitle.name,
                  language: subtitle.language,
                ),
                onDone: () => Navigator.of(context).maybePop(),
              ),
            ),
          );
        },
      ),
    );
  }

  /// The badge the control bar shows for what is playing.
  String get _currentQualityLabel {
    if (_manualQualitySelection != null && _manualQualitySelection != 'Auto') {
      return _manualQualitySelection!;
    }
    // libVLC picks the rendition itself and lists none, so its picture
    // height is what is playing.
    final h = _currentVideoTrack.value?.height ??
        (_mpv == null ? _state.videoHeight : null);
    if (h != null && h > 0) {
      if (h >= 1800) return '4K';
      if (h >= 1260) return '2K';
      if (h >= 900) return '1080p';
      if (h >= 600) return '720p';
      if (h >= 420) return '480p';
      if (h >= 240) return '360p';
    }
    final streams = _resolved?.streams ?? _candidates;
    if (_attemptIndex >= 0 && _attemptIndex < streams.length) {
      final badge = qualityBadgeLabel(streams[_attemptIndex]);
      if (badge != 'Auto') return badge;
    }
    return 'Quality';
  }

  Future<void> _switchSource(int index) async {
    if (_disposed || !mounted) return;
    if (index == _attemptIndex && _state.isPlaying) return;
    await _openCandidate(index, startAt: _position);
  }

  void _showSourcesDialog() => _showQualityAndSourcesDialog();

  /// Quality and Source picker: lets the user explicitly lock a desired quality
  /// (Auto, 4K, 1080p, 720p, 480p, 360p) or switch specific HLS renditions,
  /// and pick individual provider mirrors.
  void _showQualityAndSourcesDialog() {
    _onUserActivity();
    final streams = _resolved?.streams ?? _candidates;
    final playingIndex = _attemptIndex;
    final videoTracks = _videoTracks.value;
    final activeTrack = _currentVideoTrack.value;
    int selectedTab = 0; // 0 = Sources, 1 = Quality & Tracks

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: HotstarPlayerStyle.panelElevated,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (sheetContext) {
        final l10n = AppLocalizations.of(sheetContext)!;
        return StatefulBuilder(
          builder: (context, setSheetState) {
            return PlayerPanelMetricsScope(
              metrics: PlayerPanelMetrics.forTv(_isTv),
              child: SafeArea(
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.78,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      PlayerSheetHeader(
                        title: l10n.playerQualityAndSources,
                        isTv: _isTv,
                      ),
                      PlayerSegmentedTabs(
                        labels: ['Sources (${streams.length})', 'Quality & Tracks'],
                        selected: selectedTab,
                        onSelected: (i) => setSheetState(() => selectedTab = i),
                        background: HotstarPlayerStyle.glassPillBackground,
                        activeColor: HotstarPlayerStyle.accent,
                      ),
                      Flexible(
                        child: ListView(
                          shrinkWrap: true,
                          padding: const EdgeInsets.only(bottom: 16),
                          children: [
                            if (selectedTab == 0)
                              ..._sourceRows(sheetContext, streams, playingIndex)
                            else
                              ..._qualityRows(
                                sheetContext,
                                l10n,
                                streams,
                                playingIndex,
                                videoTracks,
                                activeTrack,
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  List<Widget> _sourceRows(
    BuildContext sheetContext,
    List<StreamResult> streams,
    int playingIndex,
  ) => [
                              // TAB 0: PROVIDER SERVERS & SOURCES
                              const PanelSubheader(
                                title: 'Provider Servers & Mirrors',
                              ),
                              if (streams.isEmpty)
                                const PanelEmpty(
                                  text: 'No sources were found for this title.',
                                )
                              else
                                for (final (index, stream) in streams.indexed)
                                  () {
                                    final facts = sourceFactsOf(stream);
                                    final isTorrent = isTorrentStream(stream);
                                    final label = facts.title.isNotEmpty
                                        ? facts.title
                                        : stream.displaySource;
                                    final detail = [
                                      if (stream.providerName.isNotEmpty &&
                                          stream.providerName.toLowerCase() !=
                                              'unknown')
                                        stream.providerName,
                                      if (stream.url.contains('.m3u8'))
                                        'HLS Adaptive'
                                      else if (stream.url.contains('.mp4') ||
                                          stream.url.contains('.mkv'))
                                        'Direct Container'
                                      else if (isTorrent)
                                        'P2P Torrent Stream',
                                    ].join(' • ');

                                    return PanelRow(
                                      label: label,
                                      detail: detail,
                                      badges: <String>[
                                        qualityBadgeLabel(stream),
                                        if (facts.size != null) facts.size!,
                                        if (facts.seeders != null)
                                          '${facts.seeders} seeds',
                                      ],
                                      selected: index == playingIndex,
                                      selectedLabel: 'Now playing',
                                      autofocus: index == playingIndex,
                                      onTap: () {
                                        Navigator.of(sheetContext).maybePop();
                                        if (index != playingIndex) {
                                          unawaited(_switchSource(index));
                                        }
                                      },
                                    );
                                  }(),

                              const SizedBox(height: 12),
                              const PanelSubheader(
                                title: 'Save & Export Video',
                              ),
                              () {
                                final bufferMs = _state.bufferedPosition.inMilliseconds;
                                final durationMs = _state.duration.inMilliseconds;
                                final pct = durationMs > 0 ? (bufferMs / durationMs).clamp(0.0, 1.0) : 0.0;
                                final isFull = pct >= 0.95;
                                return PanelRow(
                                  label: 'Save Video to Downloads',
                                  detail: isFull
                                      ? 'Fully buffered (100%) • Direct instant save to Downloads/Aether'
                                      : '${(pct * 100).toInt()}% buffered • Save current stream to Downloads/Aether',
                                  icon: isFull ? Icons.download_done_rounded : Icons.save_alt_rounded,
                                  badges: isFull ? const <String>['Ready to Save'] : const <String>[],
                                  onTap: () {
                                    Navigator.of(sheetContext).maybePop();
                                    unawaited(_saveBufferedVideoToDownloads());
                                  },
                                );
                              }(),
  ];

  List<Widget> _qualityRows(
    BuildContext sheetContext,
    AppLocalizations l10n,
    List<StreamResult> streams,
    int playingIndex,
    List<BackendTrack> videoTracks,
    BackendTrack? activeTrack,
  ) => [
                              // TAB 1: RESOLUTION / STREAM QUALITY
                              const PanelSubheader(title: 'Quality & Resolution'),

                              // 1. Auto (Adaptive)
                              PanelRow(
                                label: l10n.playerAutoAdaptive,
                                detail: 'Automatically matches connection speed',
                                badges: const <String>['Adaptive'],
                                icon: Icons.auto_awesome_rounded,
                                selected:
                                    _manualQualitySelection == null ||
                                    _manualQualitySelection == 'Auto',
                                selectedLabel: 'Active',
                                onTap: () {
                                  setState(() {
                                    _manualQualitySelection = 'Auto';
                                  });
                                  unawaited(_backend.setVideoTrack(null));
                                  Navigator.of(sheetContext).maybePop();
                                },
                              ),

                              // 2. Direct HLS Renditions (if demuxed by mpv)
                              if (videoTracks.length > 1) ...[
                                for (final track in videoTracks)
                                  PanelRow(
                                    label: track.height != null
                                        ? '${track.height}p ${track.height! >= 1080 ? 'Full HD' : (track.height! >= 720 ? 'HD' : 'SD')}'
                                        : (track.title ?? 'Track ${track.id}'),
                                    detail: [
                                      if (track.width != null && track.height != null)
                                        '${track.width}x${track.height}',
                                      if (track.bitrate != null && track.bitrate! > 0)
                                        '${(track.bitrate! / 1000000).toStringAsFixed(1)} Mbps',
                                      if (track.fps != null && track.fps! > 0)
                                        '${track.fps!.toStringAsFixed(0)} fps',
                                      if (track.codec != null) track.codec!,
                                    ].join(' • '),
                                    badges: <String>[
                                      if (track.height != null) '${track.height}p',
                                    ],
                                    selected: activeTrack?.id == track.id,
                                    selectedLabel: 'Selected',
                                    onTap: () {
                                      setState(() {
                                        _manualQualitySelection = track.height != null
                                            ? '${track.height}p'
                                            : track.id;
                                      });
                                      unawaited(_backend.setVideoTrack(track.id));
                                      Navigator.of(sheetContext).maybePop();
                                    },
                                  ),
                              ] else ...[
                                // 3. Discrete Target Tiers (only when no multiple demuxed video tracks)
                                for (final targetTier in const [
                                  (QualityTier.q4k, '4K Ultra HD', '4K'),
                                  (QualityTier.q1080, '1080p Full HD', '1080p'),
                                  (QualityTier.q720, '720p High Definition', '720p'),
                                  (
                                    QualityTier.q480,
                                    '480p Standard Definition',
                                    '480p',
                                  ),
                                  (QualityTier.q360, '360p Data Saver', '360p'),
                                ]) ...[
                                  () {
                                    final tier = targetTier.$1;
                                    final title = targetTier.$2;
                                    final badge = targetTier.$3;

                                    final matchingTrack = videoTracks.firstWhereOrNull(
                                      (t) => t.height != null && tierForHeight(t.height!) == tier,
                                    );

                                    final matchingCandidates = streams
                                        .asMap()
                                        .entries
                                        .where(
                                          (e) =>
                                              detectQualityTier(e.value.source) == tier,
                                        )
                                        .toList();

                                    final isAvailable =
                                        matchingTrack != null ||
                                        matchingCandidates.isNotEmpty;
                                    final isCurrentlyActive =
                                        _currentQualityLabel == badge ||
                                        (activeTrack != null &&
                                            activeTrack.height != null &&
                                            tierForHeight(activeTrack.height!) == tier);

                                    if (!isAvailable) {
                                      return const SizedBox.shrink();
                                    }

                                    return PanelRow(
                                      label: title,
                                      detail: isAvailable
                                          ? (matchingTrack != null
                                                ? 'Stream video track'
                                                : '${matchingCandidates.length} server mirror${matchingCandidates.length > 1 ? 's' : ''}')
                                          : 'No server reported this exact resolution',
                                      badges: <String>[badge],
                                      icon: Icons.high_quality_rounded,
                                      selected: isCurrentlyActive,
                                      selectedLabel: 'Active',
                                      enabled: isAvailable,
                                      onTap: () {
                                        setState(() {
                                          _manualQualitySelection = badge;
                                        });
                                        Navigator.of(sheetContext).maybePop();

                                        if (matchingTrack != null) {
                                          unawaited(
                                            _backend.setVideoTrack(matchingTrack.id),
                                          );
                                        } else if (matchingCandidates.isNotEmpty) {
                                          final bestIndex =
                                              matchingCandidates.first.key;
                                          if (bestIndex != playingIndex) {
                                            unawaited(_switchSource(bestIndex));
                                          }
                                        }
                                      },
                                    );
                                  }(),
                                ],
                              ],
  ];

  Future<void> _saveBufferedVideoToDownloads() async {
    final streams = _resolved?.streams ?? _candidates;
    if (_attemptIndex < 0 || _attemptIndex >= streams.length) return;
    final stream = streams[_attemptIndex];

    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Saving video to Downloads/Aether...')),
    );

    final savedFile = await BufferedVideoSaver.instance.exportStreamToFile(
      streamUrl: stream.url,
      item: _item,
      episode: _effectiveCurrentEpisode,
      headers: stream.headers,
    );

    if (!mounted) return;
    if (savedFile != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Saved to Downloads/Aether/${savedFile.uri.pathSegments.last}'),
          backgroundColor: const Color(0xFF10B981),
        ),
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not export stream to file.')),
      );
    }
  }

  void _cleanupPlatformOnExit() {
    try {
      _backend.stop();
    } catch (_) {}
    if (!kIsWeb && Platform.isAndroid) {
      try {
        WakelockPlus.disable();
        SystemChrome.setEnabledSystemUIMode(
          SystemUiMode.manual,
          overlays: SystemUiOverlay.values,
        );
        SystemChrome.setPreferredOrientations([
          DeviceOrientation.portraitUp,
          DeviceOrientation.portraitDown,
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]);
      } catch (_) {}
    }
    if (!kIsWeb &&
        (Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
      try {
        if (_isPipMode) {
          windowManager.setAlwaysOnTop(false);
          if (_prePipWindowSize != null) {
            windowManager.setSize(_prePipWindowSize!);
          }
          if (_prePipWindowPosition != null) {
            windowManager.setPosition(_prePipWindowPosition!);
          }
        }
        windowManager
            .isFullScreen()
            .then((isFull) {
              if (isFull) windowManager.setFullScreen(false);
            })
            .catchError((_) {});
      } catch (_) {}
    }
  }

  Future<void> _exitPlayer() async {
    _cleanupPlatformOnExit();
    if (mounted) {
      Navigator.of(context).maybePop();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    talker.info('[perf] mediakit · screen-dispose id=${identityHashCode(this)}');
    try {
      WidgetsBinding.instance.removeObserver(this);
    } catch (_) {}
    _hideControlsTimer?.cancel();
    _gestures.dispose();
    _sleepTimer?.cancel();
    _unlockButtonTimer?.cancel();
    _seekStallTimer?.cancel();
    _errorRecoveryTimer?.cancel();
    _trackSwitchWatchdog?.cancel();
    _startupWatchdog?.cancel();
    _midstreamStallWatchdog?.cancel();
    _torrentStatusTimer?.cancel();
    for (final s in _subscriptions) {
      try {
        s.cancel();
      } catch (_) {}
    }
    _subscriptions.clear();
    try {
      _recordFinalProgress();
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint('Error during _recordFinalProgress in dispose: $e\n$st');
      }
    }
    try {
      _tracker?.finish();
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint('Error during _tracker.finish in dispose: $e\n$st');
      }
    }
    try {
      _cleanupPlatformOnExit();
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint('Error during _cleanupPlatformOnExit in dispose: $e\n$st');
      }
    }
    try {
      _autoTranslate.removeListener(_onAutoTranslate);
      _autoTranslate.dispose();
    } catch (_) {}
    try {
      _sideCars.removeListener(_onSideCars);
      _sideCars.dispose();
    } catch (_) {}
    try {
      _subtitlePlayback.dispose();
    } catch (_) {}
    try {
      _embeddedSubtitles.dispose();
    } catch (_) {}
    try {
      _activeEmbeddedSubtitle.dispose();
    } catch (_) {}
    try {
      _videoTracks.dispose();
    } catch (_) {}
    try {
      _currentVideoTrack.dispose();
    } catch (_) {}
    try {
      _unlistenPlayerStreams();
      unawaited(_backend.dispose());
    } catch (_) {}
    try {
      _focusNode.dispose();
    _playFocusNode.dispose();
    _topFocusNode.dispose();
    } catch (_) {}
    if (_startedTorrent) {
      unawaited(_read(torrentServiceProvider).stop());
    }
    super.dispose();
  }

  static int? _digitOf(LogicalKeyboardKey key) {
    const keys = [
      LogicalKeyboardKey.digit0,
      LogicalKeyboardKey.digit1,
      LogicalKeyboardKey.digit2,
      LogicalKeyboardKey.digit3,
      LogicalKeyboardKey.digit4,
      LogicalKeyboardKey.digit5,
      LogicalKeyboardKey.digit6,
      LogicalKeyboardKey.digit7,
      LogicalKeyboardKey.digit8,
      LogicalKeyboardKey.digit9,
    ];
    final i = keys.indexOf(key);
    return i < 0 ? null : i;
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;

    if (_isScreenLocked) {
      if (event.logicalKey == LogicalKeyboardKey.escape) {
        setState(() {
          _isScreenLocked = false;
          _showUnlockButton = false;
          _controlsVisible = true;
        });
        _startControlsTimer();
        return KeyEventResult.handled;
      }
      return KeyEventResult.handled;
    }

    final key = event.logicalKey;
    final remote = _handleRemoteKey(node, key);
    if (remote != null) return remote;
    // Desktop-only extras. On a television the arrow keys are the D-pad and
    // belong to focus traversal, so up/down never change volume there.
    if (!_isTv && !kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
      if (key == LogicalKeyboardKey.arrowUp ||
          key == LogicalKeyboardKey.arrowDown) {
        final step = key == LogicalKeyboardKey.arrowUp ? 5 : -5;
        final level = (_state.volume + step).clamp(0.0, 100.0);
        unawaited(_backend.setVolume(level));
        _showToast('Volume ${level.round()}%');
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.keyJ) {
        _seekRelative(-10);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.keyL) {
        _seekRelative(10);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.keyK) {
        _togglePlayPause();
        return KeyEventResult.handled;
      }
      // 0-9 jump to that tenth of the video, as on the web players.
      final digit = _digitOf(key);
      if (digit != null && _duration > Duration.zero) {
        unawaited(_backend.seekTo(_duration * (digit / 10)));
        return KeyEventResult.handled;
      }
    }

    if (event.logicalKey == LogicalKeyboardKey.space) {
      _togglePlayPause();
      return KeyEventResult.handled;
    } else if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
      _seekRelative(_seekStep);
      return KeyEventResult.handled;
    } else if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
      _seekRelative(-_seekStep);
      return KeyEventResult.handled;
    } else if (event.logicalKey == LogicalKeyboardKey.keyF) {
      _toggleFullscreen();
      return KeyEventResult.handled;
    } else if (event.logicalKey == LogicalKeyboardKey.keyG ||
        event.logicalKey == LogicalKeyboardKey.bracketLeft) {
      _nudgeSubtitleDelay(const Duration(milliseconds: -250));
      return KeyEventResult.handled;
    } else if (event.logicalKey == LogicalKeyboardKey.keyH ||
        event.logicalKey == LogicalKeyboardKey.bracketRight) {
      _nudgeSubtitleDelay(const Duration(milliseconds: 250));
      return KeyEventResult.handled;
    } else if (event.logicalKey == LogicalKeyboardKey.keyN) {
      if (_hasNextEpisode) {
        unawaited(_advance());
      }
      return KeyEventResult.handled;
    } else if (event.logicalKey == LogicalKeyboardKey.keyP) {
      final prev = _previousEpisode;
      if (prev != null) {
        rollForwardHistory(read: _read, item: _item, next: prev);
        unawaited(_startEpisode(prev));
      }
      return KeyEventResult.handled;
    } else if (event.logicalKey == LogicalKeyboardKey.keyM) {
      _toggleMute();
      return KeyEventResult.handled;
    } else if (event.logicalKey == LogicalKeyboardKey.keyI) {
      _togglePip();
      return KeyEventResult.handled;
    } else if (event.logicalKey == LogicalKeyboardKey.escape) {
      if (_isFullscreen) {
        _toggleFullscreen();
      } else {
        _exitPlayer();
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _showToast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          message,
          textAlign: TextAlign.center,
          style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
        ),
        duration: const Duration(milliseconds: 1400),
        behavior: SnackBarBehavior.floating,
        width: 260,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        backgroundColor: Colors.black87,
      ),
    );
  }

  void _nudgeSubtitleDelay(Duration delta) {
    final current = _subtitlePlayback.delay;
    final newDelay = current + delta;
    _setSubtitleDelay(newDelay);
    _showToast('Subtitle delay: ${_delayLabel(newDelay)}');
  }

  static String _delayLabel(Duration delay) {
    final ms = delay.inMilliseconds;
    final sign = ms < 0 ? '-' : '+';
    final magnitude = ms.abs();
    if (magnitude < 1000) return '$sign${magnitude}ms';
    return '$sign${(magnitude / 1000).toStringAsFixed(1)}s';
  }

  void _toggleMute() {
    final curVol = _state.volume;
    if (curVol > 0) {
      _savedVolume = curVol;
      unawaited(_backend.setVolume(0));
      _showToast('Muted');
    } else {
      unawaited(_backend.setVolume(_savedVolume > 0 ? _savedVolume : 100));
      _showToast('Unmuted');
    }
  }

  @override
  Widget build(BuildContext context) {
    final playerSettings = ref.watch(playerSettingsProvider).asData?.value;
    final stremioTheme = playerSettings?.stremioLoadScreen ?? true;
    final seamlessMode = playerSettings?.seamlessPlayback ?? true;
    // Watched, so a profile that resolves after the first frame - the usual
    // case on a television - re-lays the chrome out at ten-foot size.
    _form = playerFormFactorOf(ref.watch(deviceProfileProvider).asData?.value);

    return PopScope(
      canPop: true,
      onPopInvokedWithResult: (didPop, result) {
        _cleanupPlatformOnExit();
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Focus(
          focusNode: _focusNode,
          autofocus: true,
          onKeyEvent: _handleKeyEvent,
          child: MouseRegion(
            onHover: (_) => _isScreenLocked ? null : _onUserActivity(),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () {
                if (_isScreenLocked) {
                  setState(() => _showUnlockButton = true);
                  _unlockButtonTimer?.cancel();
                  _unlockButtonTimer = Timer(const Duration(seconds: 3), () {
                    if (mounted) setState(() => _showUnlockButton = false);
                  });
                  return;
                }
                _toggleControlsVisibility();
              },
              // Touch-only gestures: edge swipes (brightness / volume), a
              // horizontal scrub and hold-for-2x. A desktop has none of them
              // (the controller ignores them there too), so no recognizer is
              // registered to compete with the window.
              onVerticalDragStart: _useTouchGestures
                  ? (d) => unawaited(
                      _gestures.verticalDragStart(d.localPosition, context.size ?? Size.zero),
                    )
                  : null,
              onVerticalDragUpdate: _useTouchGestures
                  ? (d) => _gestures.verticalDragUpdate(
                      d.primaryDelta ?? 0,
                      context.size?.height ?? 0,
                    )
                  : null,
              onVerticalDragEnd: _useTouchGestures
                  ? (_) => _gestures.verticalDragEnd()
                  : null,
              onVerticalDragCancel:
                  _useTouchGestures ? _gestures.verticalDragEnd : null,
              onHorizontalDragStart: _useTouchGestures
                  ? (d) => _gestures.horizontalDragStart(d.globalPosition.dx)
                  : null,
              onHorizontalDragUpdate: _useTouchGestures
                  ? (d) => _gestures.horizontalDragUpdate(
                      d.globalPosition.dx,
                      MediaQuery.sizeOf(context).width,
                    )
                  : null,
              onHorizontalDragEnd: _useTouchGestures
                  ? (_) => _gestures.horizontalDragEnd()
                  : null,
              onHorizontalDragCancel:
                  _useTouchGestures ? _gestures.horizontalDragEnd : null,
              onLongPressStart: _useTouchGestures
                  ? (_) => _gestures.speedBoostStart()
                  : null,
              onLongPressEnd: _useTouchGestures
                  ? (_) => _gestures.speedBoostEnd()
                  : null,
              onLongPressCancel:
                  _useTouchGestures ? _gestures.speedBoostEnd : null,
              onDoubleTapDown: (details) {
                if (_isScreenLocked) return;
                if (!kIsWeb &&
                    (Platform.isWindows ||
                        Platform.isLinux ||
                        Platform.isMacOS)) {
                  _toggleFullscreen();
                } else {
                  final screenWidth = MediaQuery.of(context).size.width;
                  if (details.localPosition.dx < screenWidth / 2) {
                    _seekRelative(-_seekStep);
                  } else {
                    _seekRelative(_seekStep);
                  }
                }
              },
              child: Stack(
                children: [
                  // Video Surface (Direct3D 11 / MediaCodec GPU)
                  Center(
                    child: RepaintBoundary(
                      child: BackendVideoSurface(
                        backend: _backend,
                        videoController: _videoController,
                        fit: _fit,
                        // mpv's own lines wait for the first frame too, and
                        // step aside while auto-translate draws them.
                        engineSubtitlesVisible:
                            _subtitlesMayShow && !_coversEmbedded,
                      ),
                    ),
                  ),

                  // The source's and the viewer's subtitle files, drawn over
                  // the picture so Zoom and Stretch never touch them - the
                  // same renderer libVLC's player uses.
                  Positioned.fill(
                    child: Consumer(
                      builder: (context, ref, _) {
                        final settings =
                            ref.watch(playerSettingsProvider).asData?.value ??
                            const PlayerSettings();
                        if (!_subtitlesMayShow) return const SizedBox.shrink();
                        // Lifted over the bar while it is up, by the same
                        // clearance every other overlay in the player uses.
                        final bottomInset = _controlsVisible
                            ? HotstarPlayerStyle.bottomChromeHeightFor(
                                isTv: _isTv,
                              )
                            : 0.0;
                        final mpv = _mpv;
                        // mpv hands over the embedded lines' text; libVLC
                        // draws them into the picture, untranslated.
                        if (_coversEmbedded && mpv != null) {
                          return TranslatedEmbeddedSubtitleView(
                            player: mpv.player,
                            autoTranslate: _autoTranslate,
                            settings: settings,
                            bottomInset: bottomInset,
                          );
                        }
                        return SideCarSubtitleView(
                          playback: _subtitlePlayback,
                          subtitles: _sideCars,
                          settings: settings,
                          translation: _autoTranslate.translation,
                          bottomInset: bottomInset,
                        );
                      },
                    ),
                  ),

                  // Edge rail (brightness / volume) and the scrub / 2x toast.
                  // Always in the tree and empty when idle, so the Stack never
                  // changes shape.
                  Positioned.fill(
                    child: TransientOverlay<PlayerRail>(
                      value: _gestures.rail,
                      builder: (context, rail) => rail,
                    ),
                  ),
                  Positioned.fill(
                    child: TransientOverlay<String>(
                      value: _gestures.toast,
                      builder: (context, message) => PlayerToast(message),
                    ),
                  ),

                  // Subtle Buffering Indicator
                  if (_isBuffering &&
                      !_isLoading &&
                      !_isSwitching &&
                      _error.isEmpty)
                    const Center(
                      child: SizedBox(
                        width: 48,
                        height: 48,
                        child: CircularProgressIndicator(
                          strokeWidth: 3,
                          color: Colors.white,
                        ),
                      ),
                    ),

                  // Mid-session source change: the picture stays up, so this
                  // says what is happening without replacing the frame with
                  // the full startup screen.
                  if (_isSwitching && _error.isEmpty)
                    PlayerSwitchingPill(
                      label: _currentQualityLabel == 'Sources'
                          ? 'Switching source…'
                          : 'Switching to $_currentQualityLabel…',
                    ),

                  // Seamless / Stremio Startup Overlay
                  if ((_isLoading || _error.isNotEmpty) && !_isSwitching)
                    PlayerStartupView(
                      title: _item.title,
                      onPick: (index) =>
                          _openCandidate(index, startAt: _position),
                      episodeLine: switch (_effectiveCurrentEpisode) {
                        final e? => episodeLine(
                          season: e.season,
                          episode: e.episode,
                          name: e.name,
                        ),
                        null => null,
                      },
                      logoUrl: _item.logoUrl,
                      backdropUrl: _item.backdropImageUrl,
                      sourceName:
                          _candidates.isNotEmpty &&
                              _attemptIndex < _candidates.length
                          ? _candidates[_attemptIndex].source
                          : null,
                      status: _isLoading
                          ? (_candidates.isNotEmpty &&
                                    _attemptIndex < _candidates.length
                                ? (isTorrentSource(_candidates[_attemptIndex])
                                    ? (_torrentStatusText.isNotEmpty
                                        ? _torrentStatusText
                                        : (AppLocalizations.of(context)?.playerPreparingTorrent ?? 'Preparing torrent…'))
                                    : 'Connecting to ${_candidates[_attemptIndex].source}…')
                                : 'Loading high-performance stream…')
                          : null,
                      reason: _error.isNotEmpty ? _error : null,
                      failed: _error.isNotEmpty && !_isLoading,
                      attempt: _candidates.isNotEmpty
                          ? (
                              index: (_attemptIndex + 1).clamp(
                                1,
                                _candidates.length,
                              ),
                              total: _candidates.length,
                            )
                          : null,
                      onBack: _exitPlayer,
                      onRetry: _startPlayback,
                      onSwitchEngine:
                          (_error.isNotEmpty &&
                              !_isLoading &&
                              engineFailoverPlatformSupported(
                                defaultTargetPlatform,
                              ))
                          ? _switchEngineManually
                          : null,
                      switchEngineLabel:
                          'Try the ${_backend.engine.other.label} engine',
                      stremioTheme: stremioTheme,
                      seamlessMode: seamlessMode,
                    ),

                  // Up Next Episode Countdown Card
                  if (_nextEpisodeOffer != null &&
                      !_nextEpisodeDeclined &&
                      (_settings?.showEpisodes ?? true))
                    Positioned(
                      bottom: 90,
                      right: 24,
                      child: NextEpisodeCountdown(
                        title: _nextEpisodeOffer!.name,
                        season: _nextEpisodeOffer!.season,
                        episode: _nextEpisodeOffer!.episode,
                        posterUrl:
                            _nextEpisodeOffer!.posterUrl ??
                            _item.posterImageUrl,
                        rating: _nextEpisodeOffer!.rating,
                        runtime: _nextEpisodeOffer!.runtime != null
                            ? Duration(minutes: _nextEpisodeOffer!.runtime!)
                            : null,
                        description: _nextEpisodeOffer!.description,
                        countdown: const Duration(seconds: 15),
                        paused: !_playing,
                        onPlayNext: () {
                          setState(() => _nextEpisodeOffer = null);
                          _advance();
                        },
                        onCancel: () {
                          setState(() {
                            _nextEpisodeOffer = null;
                            _nextEpisodeDeclined = true;
                          });
                        },
                      ),
                    ),

                  // A paused frame offers the one press it is waiting for, in
                  // the middle of the picture. While the film runs the bar's
                  // transport is enough - a cluster over the picture is chrome
                  // on a face, and it was the same four buttons twice.
                  if (!_playing &&
                      !_isBuffering &&
                      !_isLoading &&
                      _error.isEmpty &&
                      !_isScreenLocked)
                    Center(
                      child: PlayerCenterPlayButton(
                        playing: false,
                        label: AppLocalizations.of(context)?.play ?? 'Play',
                        onPressed: _togglePlayPause,
                      ),
                    ),

                  // Skip Intro / Outro / Recap Floating Pill Button
                  if (!_isScreenLocked &&
                      _currentSkipSegment != null &&
                      !_isLoading &&
                      _error.isEmpty)
                    Positioned(
                      bottom: _controlsVisible ? 90 : 36,
                      right: 24,
                      child: PlayerFloatingPill(
                        icon: Icons.fast_forward_rounded,
                        label: _skipLabel(_currentSkipSegment!),
                        onTap: () {
                          _backend.seekTo(
                            Duration(
                              milliseconds:
                                  (_currentSkipSegment!.endTime * 1000).round(),
                            ),
                          );
                          _onUserActivity();
                        },
                      ),
                    ),

                  // Netflix-style age badge on start, then fades. Informational
                  // only — enforcement lives in the playback launcher.
                  if (!_isLoading && _error.isEmpty && !_isPipMode)
                    MaturityBadgeOverlay(certification: _item.contentRating),

                  // Floating Unlock Button when Screen is Locked
                  if (_isScreenLocked && _showUnlockButton)
                    Center(
                      child: PlayerFloatingPill(
                        icon: Icons.lock_open_rounded,
                        label: 'Screen Locked. Tap to Unlock',
                        large: true,
                        onTap: () {
                          setState(() {
                            _isScreenLocked = false;
                            _showUnlockButton = false;
                            _controlsVisible = true;
                          });
                          _startControlsTimer();
                        },
                      ),
                    ),

                  // "Resumed from 12:34 - start over?" Alongside playback, never
                  // gating it; expires on its own.
                  if (_showResumeHint &&
                      _resumeHintPosition != null &&
                      !_isScreenLocked &&
                      !_isPipMode &&
                      _ended == null)
                    ResumeHint(
                      position: _resumeHintPosition!,
                      isTv: _isTv,
                      onStartOver: () {
                        _resumeHintPosition = null;
                        unawaited(_backend.seekTo(Duration.zero));
                      },
                      onDismissed: () {
                        if (mounted) setState(() => _showResumeHint = false);
                      },
                    ),

                  // What the media ending means, instead of a dead frame.
                  if (_ended case final kind? when !_isPipMode)
                    _buildEndedCard(kind),

                  // Player Controls Layer (Top & Bottom Bars)
                  if (!_isLoading && _error.isEmpty && !_isScreenLocked && !_isPipMode)
                    AnimatedOpacity(
                      opacity: _controlsVisible ? 1.0 : 0.0,
                      duration: const Duration(milliseconds: 200),
                      child: IgnorePointer(
                        ignoring: !_controlsVisible,
                        child: Stack(
                          children: [_buildTopBar(), _buildBottomBar()],
                        ),
                      ),
                    ),

                  // Desktop / Mobile PiP HUD Overlay
                  if (_isPipMode)
                    Positioned.fill(
                      child: PlayerPipHud(
                        playing: _playing,
                        onTogglePlay: _togglePlayPause,
                        onExitPip: _togglePip,
                        onClose: _exitPlayer,
                        exitPipLabel: AppLocalizations.of(context)!.pip,
                        closeLabel: AppLocalizations.of(context)!.close,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// The top zone: Back, what is playing, and the one press worth having while
  /// an episode is queued.
  ///
  /// No engine badge. What decodes the picture is a fact about this device,
  /// not a control, and it sat where a viewer looks for a title.
  /// The top zone: Back, what is playing, and previous / next episode navigation.
  Widget _buildTopBar() {
    final l10n = AppLocalizations.of(context);
    final ep = _effectiveCurrentEpisode;
    final prev = _previousEpisode;
    final next = _nextEpisode;
    final String? epText = ep == null
        ? null
        : episodeLine(
            season: ep.season,
            episode: ep.episode,
            name: ep.name,
            separator: ' — ',
          );

    final hasEpNav = prev != null || next != null;

    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: PlayerTopBar(
        title: _item.title,
        subtitle: epText,
        onBack: _exitPlayer,
        isTv: _isTv,
        trailing: !hasEpNav
            ? null
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (prev != null)
                    Padding(
                      padding: const EdgeInsets.only(left: 8),
                      child: PlayerActionButton(
                        icon: Icons.skip_previous_rounded,
                        label: prev.episode > 0
                            ? '${l10n?.previous ?? 'Prev'} E${prev.episode}'
                            : (l10n?.previous ?? 'Prev'),
                        isTv: _isTv,
                        focusNode: next == null ? _topFocusNode : null,
                        onTap: () {
                          _onUserActivity();
                          rollForwardHistory(read: _read, item: _item, next: prev);
                          unawaited(_startEpisode(prev));
                        },
                      ),
                    ),
                  if (next != null)
                    Padding(
                      padding: const EdgeInsets.only(left: 8),
                      child: PlayerActionButton(
                        icon: Icons.skip_next_rounded,
                        label: next.episode > 0
                            ? '${l10n?.next ?? 'Next'} E${next.episode}'
                            : (l10n?.next ?? 'Next'),
                        isTv: _isTv,
                        focusNode: _topFocusNode,
                        onTap: () {
                          _onUserActivity();
                          unawaited(_advance());
                        },
                      ),
                    ),
                ],
              ),
      ),
    );
  }

  /// The bottom zone: scrubber, transport (play, prev, next, 10s skips, clock),
  /// and organized controls (episodes, speed, fit, quality, audio, subtitles, fullscreen, options).
  Widget _buildBottomBar() {
    final l10n = AppLocalizations.of(context);
    final String speedLabel =
        '${_playbackSpeed == 1.0 ? '1' : _playbackSpeed.toString()}x';
    final String fitTooltip = '${l10n?.fit ?? 'Fit'}: ${_fitLabel(_fit)}';
    final displayPos = _isDragging && _dragPosition != null
        ? _dragPosition!
        : _position;
    final live = isLiveSource(_item, _currentVideoUrl);
    final hasEpisodes = (_item.episodes ?? widget.item.episodes)?.isNotEmpty ?? false;

    return Positioned(
      bottom: 0,
      left: 0,
      right: 0,
      child: PlayerBottomBar(
        isTv: _isTv,
        scrollingActions: !_isTv,
        progressBar: RepaintBoundary(
          child: PlayerScrubber(
            position: displayPos,
            duration: _duration,
            hasDuration: _duration > Duration.zero,
            bufferRatio: _bufferRatio,
            canSeek: !live && _duration > Duration.zero,
            isTv: _isTv,
            onChangeStart: (ms) {
              _onUserActivity();
              setState(() {
                _isDragging = true;
                _dragPosition = Duration(milliseconds: ms.round());
              });
            },
            onChanged: (ms) {
              _onUserActivity();
              setState(() {
                _dragPosition = Duration(milliseconds: ms.round());
              });
            },
            onChangeEnd: (ms) {
              _onUserActivity();
              final target = Duration(milliseconds: ms.round());
              setState(() {
                _isDragging = false;
                _dragPosition = null;
              });
              _backend.seekTo(target);
            },
          ),
        ),
        leading: [
          // 1. Play / Pause
          PlayerIconButton(
            icon: _playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
            tooltip: _playing
                ? (l10n?.pause ?? 'Pause')
                : (l10n?.play ?? 'Play'),
            isTv: _isTv,
            iconSize: _isTv ? 34 : 30,
            autofocus: _isTv,
            focusNode: _playFocusNode,
            onPressed: _togglePlayPause,
          ),

          // 2. Previous Episode (Must-have for series)
          if (hasEpisodes)
            PlayerIconButton(
              icon: Icons.skip_previous_rounded,
              tooltip: _hasPreviousEpisode
                  ? (_previousEpisode != null && _previousEpisode!.episode > 0
                      ? '${l10n?.previous ?? 'Previous'} (E${_previousEpisode!.episode})'
                      : (l10n?.previous ?? 'Previous Episode'))
                  : (l10n?.previous ?? 'Previous Episode'),
              isTv: _isTv,
              onPressed: _hasPreviousEpisode
                  ? () {
                      _onUserActivity();
                      final prev = _previousEpisode;
                      if (prev != null) {
                        rollForwardHistory(read: _read, item: _item, next: prev);
                        unawaited(_startEpisode(prev));
                      }
                    }
                  : null,
            ),

          // 3. Next Episode (Must-have for series)
          if (hasEpisodes)
            PlayerIconButton(
              icon: Icons.skip_next_rounded,
              tooltip: _hasNextEpisode
                  ? (_nextEpisode != null && _nextEpisode!.episode > 0
                      ? '${l10n?.next ?? 'Next'} (E${_nextEpisode!.episode})'
                      : (l10n?.next ?? 'Next Episode'))
                  : (l10n?.next ?? 'Next Episode'),
              isTv: _isTv,
              onPressed: _hasNextEpisode
                  ? () {
                      _onUserActivity();
                      unawaited(_advance());
                    }
                  : null,
            ),

          // 4. Rewind 10s
          if (!live)
            PlayerIconButton(
              icon: Icons.replay_10_rounded,
              tooltip: l10n?.playerRewindSeconds(10) ?? 'Rewind 10s',
              isTv: _isTv,
              onPressed: () => _seekRelative(-10),
            ),

          // 5. Forward 10s
          if (!live)
            PlayerIconButton(
              icon: Icons.forward_10_rounded,
              tooltip: l10n?.playerForwardSeconds(10) ?? 'Forward 10s',
              isTv: _isTv,
              onPressed: () => _seekRelative(10),
            ),

          // 6. Time Label
          Padding(
            padding: const EdgeInsets.only(left: 8, right: 4),
            child: RepaintBoundary(
              child: PlayerTimeLabel(
                position: displayPos,
                duration: _duration,
                hasDuration: _duration > Duration.zero,
                isLive: live,
              ),
            ),
          ),
        ],
        actions: [
          // 1. Episodes Dialog
          if (hasEpisodes)
            PlayerIconButton(
              icon: Icons.video_library_rounded,
              tooltip: l10n?.episodes ?? 'Episodes',
              isTv: _isTv,
              onPressed: _showEpisodesDialog,
            ),

          // 2. Playback Speed
          PlayerActionButton(
            label: speedLabel,
            icon: Icons.speed_rounded,
            isTv: _isTv,
            onTap: _cyclePlaybackSpeed,
          ),

          // 3. Aspect Ratio / Fit
          PlayerIconButton(
            icon: Icons.aspect_ratio_rounded,
            tooltip: fitTooltip,
            isTv: _isTv,
            onPressed: _cycleFit,
          ),

          // 4. Quality & Sources
          ListenableBuilder(
            listenable: Listenable.merge([_videoTracks, _currentVideoTrack]),
            builder: (context, _) => PlayerActionButton(
              label: _currentQualityLabel,
              icon: Icons.high_quality_rounded,
              isTv: _isTv,
              onTap: _showQualityAndSourcesDialog,
            ),
          ),

          // 5. Audio Tracks
          PlayerIconButton(
            icon: Icons.audiotrack_rounded,
            tooltip: l10n?.audioTracks ?? 'Audio',
            isTv: _isTv,
            onPressed: _showAudioTrackDialog,
          ),

          // 6. Subtitles
          ListenableBuilder(
            listenable: Listenable.merge([_sideCars, _activeEmbeddedSubtitle]),
            builder: (context, _) => PlayerIconButton(
              icon: Icons.subtitles_rounded,
              tooltip: l10n?.subtitles ?? 'Subtitles',
              isTv: _isTv,
              highlight:
                  _sideCars.active != null ||
                  _activeEmbeddedSubtitle.value != null,
              onPressed: _showSubtitleTrackDialog,
            ),
          ),

          // 7. Fullscreen
          if (!kIsWeb &&
              (Platform.isWindows || Platform.isLinux || Platform.isMacOS))
            PlayerIconButton(
              icon: _isFullscreen
                  ? Icons.fullscreen_exit_rounded
                  : Icons.fullscreen_rounded,
              tooltip: _isFullscreen ? 'Exit Fullscreen' : 'Fullscreen',
              isTv: _isTv,
              onPressed: _toggleFullscreen,
            ),

          // 8. Options Menu (for extra features: PiP, Dialogue Boost, Sleep Timer, Screen Lock)
          PlayerIconButton(
            icon: Icons.tune_rounded,
            tooltip: l10n?.options ?? 'Options',
            isTv: _isTv,
            onPressed: _showMoreSheet,
          ),
        ],
      ),
    );
  }

  String _skipLabel(SkipSegment seg) {
    final l10n = AppLocalizations.of(context);
    return switch (seg.type) {
      SkipType.intro => l10n?.skipIntro ?? 'Skip Intro',
      SkipType.outro => l10n?.skipOutro ?? 'Skip Outro',
      _ => l10n?.skipRecap ?? 'Skip Recap',
    };
  }

  void _cyclePlaybackSpeed() {
    _onUserActivity();
    const speeds = [0.75, 1.0, 1.25, 1.5, 1.75, 2.0];
    int nextIdx = 0;
    for (int i = 0; i < speeds.length; i++) {
      if ((speeds[i] - _playbackSpeed).abs() < 0.05) {
        nextIdx = (i + 1) % speeds.length;
        break;
      }
    }
    _setPlaybackSpeed(speeds[nextIdx]);
  }

  void _cycleFit() {
    _onUserActivity();
    final next = switch (_fit) {
      BoxFit.contain => BoxFit.cover,
      BoxFit.cover => BoxFit.fill,
      _ => BoxFit.contain,
    };
    setState(() => _fit = next);
  }

  String _fitLabel(BoxFit fit) => switch (fit) {
    BoxFit.cover => 'Zoom',
    BoxFit.fill => 'Stretch',
    _ => 'Fit',
  };

  Future<void> _showEpisodesDialog() async {
    _onUserActivity();
    final episodes = _item.episodes ?? widget.item.episodes ?? [];
    if (episodes.isEmpty) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: HotstarPlayerStyle.panelElevated,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (sheetContext) => PlayerPanelMetricsScope(
        metrics: PlayerPanelMetrics.forTv(_isTv),
        child: SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.75,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                PlayerSheetHeader(
                  title: 'Episodes (${episodes.length})',
                  isTv: _isTv,
                ),
                Flexible(
                  child: PlayerEpisodesTab(
                    episodes: episodes,
                    currentEpisode: _effectiveCurrentEpisode,
                    onPick: (ep) {
                      Navigator.of(sheetContext).maybePop();
                      rollForwardHistory(read: _read, item: _item, next: ep);
                      unawaited(_startEpisode(ep));
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Speed, fit, fullscreen and the source picker: the controls that change
  /// how the film is played rather than what is playing.
  Future<void> _showMoreSheet() async {
    _onUserActivity();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: HotstarPlayerStyle.panelElevated,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (sheetContext) => MediaKitMoreSheet(
        speed: _playbackSpeed,
        fit: _fit,
        isFullscreen: _isFullscreen,
        quality: _currentQualityLabel,
        isTv: _isTv,
        isLive: isLiveSource(_item, _currentVideoUrl),
        onSpeed: _setPlaybackSpeed,
        onFit: _setFit,
        onFullscreen: _toggleFullscreen,
        onSources: () {
          Navigator.of(sheetContext).maybePop();
          _showSourcesDialog();
        },
        onPip: !kIsWeb &&
                (Platform.isWindows ||
                    Platform.isLinux ||
                    Platform.isMacOS ||
                    Platform.isAndroid)
            ? () {
                Navigator.of(sheetContext).maybePop();
                _togglePip();
              }
            : null,
        isPipMode: _isPipMode,
        onToggleDialogueBoost: _toggleDialogueBoost,
        isDialogueBoostEnabled: _isDialogueBoostEnabled,
        onSleepTimer: () {
          Navigator.of(sheetContext).maybePop();
          _showSleepTimerDialog();
        },
        sleepTimerMinutes: _sleepTimerMinutes,
        onLockScreen: () {
          Navigator.of(sheetContext).maybePop();
          setState(() {
            _isScreenLocked = true;
            _controlsVisible = false;
            _showUnlockButton = false;
          });
        },
      ),
    );
  }

  void _setPlaybackSpeed(double speed) {
    if (speed == _playbackSpeed) return;
    setState(() => _playbackSpeed = speed);
    unawaited(_backend.setRate(speed));
  }
}

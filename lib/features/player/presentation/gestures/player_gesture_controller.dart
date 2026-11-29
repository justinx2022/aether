/// Touch gestures for the player: swipe an edge for brightness or volume,
/// swipe across for a scrub, hold for 2x.
///
/// Engine-free. The controller reads and writes the player only through the
/// callbacks it is given, so the same gestures run on whatever engine the
/// screen wraps, and the arithmetic is testable without one.
///
/// It owns two [TransientValue]s (the edge rail and the toast). Writing to
/// those at pointer rate rebuilds only the overlays that show them, never the
/// screen's State, which is the rule the original controls were built on.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:screen_brightness/screen_brightness.dart';

import '../../../settings/presentation/player_settings_provider.dart';
import '../../domain/volume_routing.dart';
import '../system_volume.dart';
import '../overlays/player_rail.dart';
import '../overlays/transient_overlay.dart';

/// How far a full-width horizontal swipe moves the playhead.
const int kSwipeSeekRangeMs = 90000;

/// The scrub target for a horizontal swipe.
///
/// [deltaFraction] is the finger's travel as a fraction of the screen width
/// (negative is leftwards). The result is held inside the media.
Duration swipeSeekTarget({
  required Duration start,
  required double deltaFraction,
  required Duration duration,
  int rangeMs = kSwipeSeekRangeMs,
}) {
  var target = start + Duration(milliseconds: (deltaFraction * rangeMs).round());
  if (target < Duration.zero) target = Duration.zero;
  if (duration > Duration.zero && target > duration) target = duration;
  return target;
}

/// The level after a vertical drag.
///
/// [travel] is the finger's upward travel as a fraction of the height, so a
/// full-height swipe covers the whole 0..[max] range.
double dragLevel({
  required double start,
  required double travel,
  required double max,
}) => (start + travel * max).clamp(0.0, max).toDouble();

/// `1.5` -> `1.5`, `2.0` -> `2`, `1.25` -> `1.25`.
String formatSpeed(double speed) {
  final text = speed.toStringAsFixed(2);
  if (text.endsWith('00')) return text.substring(0, text.length - 3);
  return text.endsWith('0') ? text.substring(0, text.length - 1) : text;
}

String formatClock(Duration d) {
  final h = d.inHours;
  final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
  final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
  return h > 0 ? '$h:$m:$s' : '$m:$s';
}

bool _never() => false;

class PlayerGestureController {
  PlayerGestureController({
    required this.readSettings,
    required this.readPosition,
    required this.readDuration,
    required this.canSeek,
    required this.seekTo,
    required this.readEngineVolume,
    required this.setEngineVolume,
    required this.readRate,
    required this.setRate,
    required this.routing,
    required this.isDesktop,
    this.isLive = _never,
    this.onActivity,
    SystemVolume Function()? systemVolumeFactory,
  }) : _systemVolumeFactory = systemVolumeFactory ?? PlatformSystemVolume.new;

  final PlayerSettings Function() readSettings;
  final Duration Function() readPosition;
  final Duration Function() readDuration;
  final bool Function() canSeek;
  final void Function(Duration target) seekTo;

  /// The engine's own gain, 0..100.
  final double Function() readEngineVolume;
  final void Function(double volume) setEngineVolume;

  final double Function() readRate;
  final void Function(double rate) setRate;

  /// Where a volume request lands. A function because the form factor
  /// resolves a frame or two into the session.
  final VolumeRouting Function() routing;

  /// Desktops have no touch rails; their volume and seek live on the keyboard
  /// and the bar.
  final bool isDesktop;

  /// Whether the media is live (not seekable, no 2x).
  final bool Function() isLive;

  /// Called on every gesture, so the screen can keep its bars up.
  final VoidCallback? onActivity;

  final SystemVolume Function() _systemVolumeFactory;

  /// The edge rail (brightness or volume), shown while a finger is on it.
  final TransientValue<PlayerRail> rail = TransientValue<PlayerRail>();

  /// The centred message: scrub delta, or the 2x boost.
  final TransientValue<String> toast = TransientValue<String>();

  // The scale the rail and the drag work in.
  static const double _maxLevel = 100;

  // ---- vertical edge drag -------------------------------------------------

  bool? _dragIsVolume;
  double _dragStart = 0;
  double _brightness = 0.5;
  bool _brightnessOverridden = false;

  SystemVolume? _system;
  double? _systemLevel;

  void _ensureSystemVolume() {
    if (!routing().touchesSystem || _system != null) return;
    final system = _systemVolumeFactory();
    _system = system;
    // The rail is the player's own readout; the platform HUD on top of it is
    // the same number twice.
    unawaited(setSystemVolumeUiShown(false));
    unawaited(
      system.read().then((level) {
        if (level != null) _systemLevel = level;
      }),
    );
    system.changes.listen((level) {
      _systemLevel = level;
      _showVolumeRail(_currentLevel());
    });
  }

  int _currentLevel() => joinVolume(
    routing: routing(),
    engine: readEngineVolume().round(),
    system: _systemLevel,
  );

  /// Begins an edge drag at [local] inside a surface of [size].
  Future<void> verticalDragStart(Offset local, Size size) async {
    if (isDesktop || size.width <= 0) return;
    onActivity?.call();
    final settings = readSettings();
    final isRight = local.dx >= size.width / 2;
    final gesture = isRight ? settings.rightGesture : settings.leftGesture;
    // A television's volume belongs to the set; the app only amplifies, and
    // this engine has no gain above unity to amplify with.
    final tvVolume = routing() == VolumeRouting.boostOnly;
    if (gesture == PlayerGesture.none ||
        (gesture == PlayerGesture.volume && tvVolume)) {
      _dragIsVolume = null;
      return;
    }
    final isVolume = gesture == PlayerGesture.volume;
    _dragIsVolume = isVolume;
    if (isVolume) {
      _ensureSystemVolume();
      final system = _system;
      if (system != null) {
        final level = await system.read();
        if (level != null) _systemLevel = level;
      }
      _dragStart = _currentLevel().toDouble();
    } else {
      try {
        _brightness = await ScreenBrightness().application;
      } catch (_) {
        // Unsupported platform: carry on from the mirrored value.
      }
      _dragStart = _brightness;
    }
  }

  void verticalDragUpdate(double primaryDelta, double height) {
    final isVolume = _dragIsVolume;
    if (isVolume == null || height <= 0) return;
    onActivity?.call();
    final travel = -primaryDelta / height;
    if (isVolume) {
      _dragStart = dragLevel(start: _dragStart, travel: travel, max: _maxLevel);
      setVolumeLevel(_dragStart.round(), hideAfter: null);
    } else {
      _dragStart = dragLevel(start: _dragStart, travel: travel, max: 1);
      _brightness = _dragStart;
      _brightnessOverridden = true;
      unawaited(
        ScreenBrightness()
            .setApplicationScreenBrightness(_brightness)
            .catchError((_) {}),
      );
      rail.show(
        PlayerRail(
          icon: Icons.brightness_6_rounded,
          value: _brightness,
          label: '${(_brightness * 100).round()}%',
          onLeft: false,
        ),
      );
    }
  }

  void verticalDragEnd() {
    _dragIsVolume = null;
    rail.clearAfter(const Duration(milliseconds: 500));
  }

  /// Applies a volume level (0..100) through the routing and shows the rail.
  /// Every route into the level (drag, keyboard, remote) should come here so
  /// the feedback is the same.
  void setVolumeLevel(
    int level, {
    Duration? hideAfter = const Duration(milliseconds: 900),
  }) {
    final r = routing();
    final clamped = level.clamp(r.minimum, _maxLevel.toInt());
    final split = splitVolume(clamped, routing: r);
    setEngineVolume(split.engine.toDouble());
    final system = split.system;
    if (system != null) {
      _ensureSystemVolume();
      // Mirrored at once so the rail follows the finger rather than waiting
      // for the platform's echo.
      _systemLevel = system;
      unawaited(_system?.write(system) ?? Future<void>.value());
    }
    _showVolumeRail(clamped, hideAfter: hideAfter);
  }

  void _showVolumeRail(
    int level, {
    Duration? hideAfter = const Duration(milliseconds: 900),
  }) {
    rail.show(
      PlayerRail(
        icon: level == 0
            ? Icons.volume_off_rounded
            : Icons.volume_down_rounded,
        value: level / _maxLevel,
        label: '$level%',
      ),
      hideAfter: hideAfter,
    );
  }

  // ---- horizontal scrub ---------------------------------------------------

  double? _hStartX;
  Duration? _hStartPosition;
  Duration? _hTarget;

  void horizontalDragStart(double globalX) {
    final settings = readSettings();
    if (isLive() || isDesktop || !settings.swipeSeekEnabled || !canSeek()) {
      return;
    }
    onActivity?.call();
    _hStartX = globalX;
    _hStartPosition = readPosition();
    _hTarget = _hStartPosition;
  }

  void horizontalDragUpdate(double globalX, double width) {
    final startX = _hStartX;
    final startPos = _hStartPosition;
    if (startX == null || startPos == null || width <= 0) return;
    onActivity?.call();
    final target = swipeSeekTarget(
      start: startPos,
      deltaFraction: (globalX - startX) / width,
      duration: readDuration(),
    );
    _hTarget = target;
    final diff = (target - startPos).inSeconds;
    toast.show(
      '${diff < 0 ? '' : '+'}${diff}s (${formatClock(target)})',
    );
  }

  void horizontalDragEnd() {
    final target = _hTarget;
    _hStartX = null;
    _hStartPosition = null;
    _hTarget = null;
    toast.clearAfter(const Duration(milliseconds: 400));
    if (target != null) {
      seekTo(target);
      onActivity?.call();
    }
  }

  // ---- hold for 2x --------------------------------------------------------

  double? _rateBeforeBoost;

  void speedBoostStart() {
    if (isLive() || _rateBeforeBoost != null) return;
    _rateBeforeBoost = readRate();
    setRate(2.0);
    toast.show('2x');
  }

  void speedBoostEnd() {
    final previous = _rateBeforeBoost;
    if (previous == null) return;
    _rateBeforeBoost = null;
    setRate(previous);
    toast.clear();
  }

  // ---- lifetime -----------------------------------------------------------

  void dispose() {
    // Brightness is a process-wide override: leaving the player without
    // clearing it dims the whole app until the process dies.
    if (_brightnessOverridden) {
      unawaited(
        ScreenBrightness().resetApplicationScreenBrightness().catchError(
          (_) {},
        ),
      );
    }
    try {
      speedBoostEnd();
    } catch (e) {
      if (kDebugMode) debugPrint('Failed to end speed boost: $e');
    }
    if (_system != null) unawaited(setSystemVolumeUiShown(true));
    _system?.dispose();
    rail.dispose();
    toast.dispose();
  }
}

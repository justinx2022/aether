/// Translating the app's subtitle preferences into one style.
///
/// Aether draws subtitle files itself, and the settings preview reads the
/// same numbers, so a file, an embedded track and the preview all look alike.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../settings/presentation/player_settings_provider.dart';

/// The relative font size is inverted and scale-free: the rendered height is
/// roughly `videoHeight / relativeFontSize`, so a smaller number produces
/// larger text. Presets run 20 (smaller) to 6 (largest), with 16 as the
/// customary default.
///
/// [PlayerSettings.subtitleSize] is a Flutter font size in logical pixels,
/// defaulting to 22. This numerator maps the two so the app default lands just
/// below that default while still tracking the slider in the right direction.
/// It is a calibration, not a derivation.
const double _kRelativeSizeNumerator = 528;

/// How subtitles are drawn.
@immutable
class SubtitleStyle {
  const SubtitleStyle({
    required this.relativeFontSize,
    required this.color,
    this.backgroundColor,
    this.outlineColor = const Color(0xFF000000),
    this.outlineThickness = 2,
  });

  /// Size relative to the frame height: smaller numbers mean larger text.
  final int relativeFontSize;

  final Color color;

  /// The box behind the text, or null for none.
  final Color? backgroundColor;

  final Color outlineColor;

  /// Outline thickness in logical pixels.
  final int outlineThickness;
}

/// Builds the subtitle style from the user's preferences.
SubtitleStyle subtitleStyleFrom(PlayerSettings settings) {
  final size = settings.subtitleSize;
  final relative = size <= 0
      ? 24
      : (_kRelativeSizeNumerator / size).round().clamp(8, 60);

  final background = Color(settings.subtitleBackgroundColor)
      .withValues(alpha: settings.subtitleBackgroundOpacity.clamp(0.0, 1.0));

  return SubtitleStyle(
    relativeFontSize: relative,
    color: Color(settings.subtitleColor),
    // The stored colour's own alpha is discarded above, so opacity 0 is the
    // only way to ask for no box at all. The outline is unconditional either
    // way: it keeps white text legible over a bright scene with no box behind
    // it.
    backgroundColor: background.a == 0 ? null : background,
    outlineColor: const Color(0xFF000000),
    outlineThickness: 2,
  );
}

/// Height of the video frame subtitles are scaled against.
///
/// Playback is landscape, so the frame is as tall as the *short* edge of the
/// window no matter which way it is held. On a television the window is
/// already landscape and this is simply its height.
double subtitleFrameHeight(Size window) =>
    math.min(window.width, window.height);

/// The font size [style] is drawn at in a player [area] big: the frame height
/// over the relative size.
double subtitleFontSize(SubtitleStyle style, Size area) =>
    subtitleFrameHeight(area) / style.relativeFontSize;

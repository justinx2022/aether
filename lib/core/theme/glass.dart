import 'package:flutter/material.dart';

/// How opaque a translucent glass surface is. Chrome that sits over busy
/// artwork wants more fill than a settings card on a plain page.
enum GlassLevel {
  /// Cards and groups on a plain page.
  low(0.58),

  /// Bars, pills and controls.
  medium(0.72),

  /// Dialogs, sheets and anything that must be read over artwork.
  high(0.88);

  const GlassLevel(this.fillAlpha);

  final double fillAlpha;
}

/// Whether the glass theme is switched on, as a [ThemeExtension].
///
/// Carried by the theme - the way [AppWorldTokens] and [AppSurfaceTokens] are -
/// so `GlassSurface` can read it from any context with no provider, and so a
/// widget test that builds a bare theme gets the solid, blur-free surface the
/// app shipped with. `main.dart` fills it in from the two Settings switches.
///
/// Glass here is **paint, not compositing**: a translucent fill, a faint
/// top-left sheen and a hairline edge. [blur] adds one small backdrop blur on
/// the few surfaces that ask for it, and is the only part that costs GPU time,
/// which is why it is a switch of its own and off by default.
@immutable
class AppGlassTokens extends ThemeExtension<AppGlassTokens> {
  const AppGlassTokens({required this.enabled, this.blur = false});

  /// Translucent rounded surfaces. Off means solid ones in the same shapes.
  final bool enabled;

  /// A soft backdrop blur behind surfaces that request it. Only meaningful
  /// when [enabled]; [of] never returns blur without it.
  final bool blur;

  /// The blur radius, deliberately small. A frosted-window blur is 20-40; this
  /// is a hint of softness that a mid-range GPU absorbs.
  static const double softBlurSigma = 6;

  /// The tokens in effect for [context]; solid and blur-free when the theme
  /// carries none (a bare [MaterialApp] in a test).
  static AppGlassTokens of(BuildContext context) {
    final tokens = Theme.of(context).extension<AppGlassTokens>();
    if (tokens == null || !tokens.enabled) {
      return const AppGlassTokens(enabled: false);
    }
    return tokens;
  }

  @override
  AppGlassTokens copyWith({bool? enabled, bool? blur}) =>
      AppGlassTokens(enabled: enabled ?? this.enabled, blur: blur ?? this.blur);

  @override
  AppGlassTokens lerp(covariant ThemeExtension<AppGlassTokens>? other, double t) {
    if (other is! AppGlassTokens) return this;
    return t < 0.5 ? this : other;
  }
}

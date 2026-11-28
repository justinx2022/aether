import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

import '../../core/theme/app_world.dart';
import '../../core/theme/design_tokens.dart';
import '../../core/theme/glass.dart';

/// The app's raised surface: a rounded panel with one hairline edge and a soft
/// shadow.
///
/// Everything that wants a lifted panel - the sidebar dock, the phone
/// navigation pill, player sheets, dialogs, the details action bar, the
/// settings cards - composes this rather than reaching for its own
/// decoration, so the fill, edge and radius cannot drift apart.
///
/// Two looks, one shape, chosen by the **Glass theme** switch in Settings
/// (carried by the theme as [AppGlassTokens]):
///  * off, or a theme that carries no tokens (every widget test): a solid
///    elevated fill. No translucency, no blur. This is what the app shipped
///    with, unchanged;
///  * on: a translucent fill ([level]), a faint top-left sheen and the
///    hairline - three paints into the layer the panel is already in, so it
///    costs a slow device nothing.
///
/// A backdrop blur is the one expensive thing, so it is a separate switch
/// ("Soft glass blur", off by default) and a separate opt-in per surface
/// ([blur]). It is honoured only when both are on, uses a small fixed sigma,
/// and must never be requested over video: the player's chrome sits on a
/// platform view, so it keeps `blur: false` and stays translucent paint.
///
/// Rules, enforced here:
///  * panels are chrome, not content: never wrap a scrolling list or a card
///    grid in this;
///  * the fill comes from the active world, so a panel on GROUND is warm and a
///    panel on SKY is cool without the caller naming a colour;
///  * the edge is a hairline, not a border, and it is the same on every panel.
class GlassSurface extends StatelessWidget {
  const GlassSurface({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(AppSpace.lg),
    this.borderRadius,
    this.fill,
    this.border,
    this.shadow = true,
    this.clipBehavior = Clip.antiAlias,
    this.level = GlassLevel.medium,
    this.blur = false,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final BorderRadius? borderRadius;

  /// Overrides the world's elevated fill, in both looks. For the rare panel
  /// that needs to be darker or lighter - a player scrim, for instance.
  final Color? fill;

  /// Overrides the hairline. Null keeps the world's hairline edge.
  final BoxBorder? border;

  final bool shadow;
  final Clip clipBehavior;

  /// How opaque the translucent look is. Ignored while glass is off.
  final GlassLevel level;

  /// Ask for a soft backdrop blur. Honoured only when the viewer turned on
  /// both the Glass theme and Soft glass blur. Never over video.
  final bool blur;

  @override
  Widget build(BuildContext context) {
    final colors = AppWorldTokens.colorsOf(context);
    final glass = AppGlassTokens.of(context);
    final radius = borderRadius ?? AppRadius.panel;
    final edge = colors.isDark ? Colors.white : Colors.black;

    final baseFill = fill ?? colors.elevated;
    final decoration = BoxDecoration(
      color: glass.enabled && fill == null
          ? baseFill.withValues(alpha: level.fillAlpha)
          : baseFill,
      borderRadius: radius,
      border:
          border ??
          Border.all(
            color: glass.enabled
                ? edge.withValues(alpha: colors.isDark ? 0.14 : 0.09)
                : colors.hairline,
            width: glass.enabled ? 0.75 : 1,
          ),
    );

    Widget content = Padding(padding: padding, child: child);

    if (glass.enabled) {
      // A BoxDecoration carrying both a colour and a gradient paints only the
      // gradient, so the sheen is its own box over the fill.
      content = DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: <Color>[
              edge.withValues(alpha: colors.isDark ? 0.09 : 0.05),
              edge.withValues(alpha: colors.isDark ? 0.02 : 0.01),
              edge.withValues(alpha: 0),
            ],
            stops: const <double>[0, 0.4, 1],
          ),
        ),
        child: content,
      );
      if (glass.blur && blur) {
        content = Stack(
          children: <Widget>[
            Positioned.fill(
              child: BackdropFilter(
                filter: ImageFilter.blur(
                  sigmaX: AppGlassTokens.softBlurSigma,
                  sigmaY: AppGlassTokens.softBlurSigma,
                ),
                child: const SizedBox.expand(),
              ),
            ),
            content,
          ],
        );
      }
    }

    Widget panel = DecoratedBox(decoration: decoration, child: content);

    // Clipped to the same shape, so the sheen and the blur never leave it.
    panel = ClipRRect(
      borderRadius: radius,
      clipBehavior: clipBehavior,
      child: panel,
    );

    if (!shadow) return panel;
    return Container(
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: colors.isDark ? 0.34 : 0.10),
            blurRadius: 24,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: panel,
    );
  }
}

/// A glass panel that fills the width of its parent. The settings screens and
/// the details action bar use this shape repeatedly.
class GlassPanel extends StatelessWidget {
  const GlassPanel({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.symmetric(
      horizontal: AppSpace.lg,
      vertical: AppSpace.md,
    ),
    this.borderRadius,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final BorderRadius? borderRadius;

  @override
  Widget build(BuildContext context) {
    return GlassSurface(
      padding: padding,
      borderRadius: borderRadius ?? AppRadius.panel,
      child: child,
    );
  }
}

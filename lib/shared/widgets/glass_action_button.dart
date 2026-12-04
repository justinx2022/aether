import 'package:flutter/material.dart';

import '../../core/theme/app_world.dart';
import '../../core/theme/design_tokens.dart';
import '../focus/app_focus.dart';

/// The streaming layout's action: a flat rounded rectangle with an icon and a
/// bold label.
///
/// Two variants. [primary] is the white Play slab with black type - the one
/// action a hero or a title page is about. Everything else is the translucent
/// grey secondary (More Info, Trailer) that reads over any artwork. [large] is
/// the billboard size.
///
/// Focus is the app's existing language, unchanged: a neutral ring drawn
/// outside the shape. It is composed from [FocusRing] rather than
/// reimplemented, so a D-pad sees the same affordance it sees on a card.
class GlassActionButton extends StatefulWidget {
  const GlassActionButton({
    super.key,
    required this.label,
    this.icon,
    this.onPressed,
    this.primary = false,
    this.expanded = false,
    this.tooltip,
    this.autofocus = false,
    this.large = false,
  });

  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;

  /// The white Play fill. Reserve for the one action a screen is about.
  final bool primary;

  final bool expanded;
  final String? tooltip;
  final bool autofocus;

  /// Billboard size: taller, with a larger icon and label.
  final bool large;

  @override
  State<GlassActionButton> createState() => _GlassActionButtonState();
}

class _GlassActionButtonState extends State<GlassActionButton> {
  final FocusNode _node = FocusNode(debugLabel: 'GlassActionButton');
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    _node.addListener(_onFocus);
  }

  @override
  void dispose() {
    _node.removeListener(_onFocus);
    _node.dispose();
    super.dispose();
  }

  void _onFocus() {
    if (!mounted) return;
    setState(() => _focused = _node.hasFocus);
  }

  @override
  Widget build(BuildContext context) {
    final colors = AppWorldTokens.colorsOf(context);
    final enabled = widget.onPressed != null;
    // The primary is always black type on white; the secondary is white on a
    // translucent grey at night, and the page's own ink in daylight.
    final foreground = widget.primary
        ? const Color(0xFF000000)
        : (colors.isDark ? Colors.white : colors.textPrimary);
    final fill = widget.primary
        ? const Color(0xFFFFFFFF)
        : (colors.isDark
              ? const Color(0xB36D6D6E)
              : colors.elevatedHigh.withValues(alpha: 0.92));
    final radius = BorderRadius.circular(AppRadius.button);
    final height = widget.large ? 52.0 : 44.0;
    final iconSize = widget.large ? 28.0 : 22.0;

    // One label, not two. The Semantics node below names the action; without
    // this the InkWell's own label would be merged in and a screen reader (or
    // a television's voice guide) would say "Play, Play".
    final content = ExcludeSemantics(
      child: Row(
        mainAxisSize: widget.expanded ? MainAxisSize.max : MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (widget.icon != null) ...[
            Icon(widget.icon, size: iconSize, color: foreground),
            const SizedBox(width: AppSpace.sm),
          ],
          Flexible(
            child: Text(
              widget.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelLarge?.copyWith(
                color: foreground,
                fontWeight: FontWeight.w700,
                fontSize: widget.large ? 17 : 15,
              ),
            ),
          ),
        ],
      ),
    );

    final Widget base = DecoratedBox(
      decoration: BoxDecoration(color: fill, borderRadius: radius),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: widget.large ? AppSpace.xl : AppSpace.lg + 2,
        ),
        child: SizedBox(
          height: height,
          child: Center(widthFactor: 1, child: content),
        ),
      ),
    );

    Widget button = Semantics(
      button: true,
      enabled: enabled,
      label: widget.label,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          focusNode: _node,
          autofocus: widget.autofocus,
          onTap: widget.onPressed,
          borderRadius: radius,
          focusColor: Colors.transparent,
          hoverColor: Colors.white.withValues(alpha: 0.10),
          splashColor: Colors.white.withValues(alpha: 0.16),
          child: widget.expanded
              ? SizedBox(width: double.infinity, height: height, child: base)
              : SizedBox(height: height, child: base),
        ),
      ),
    );

    button = FocusRing(
      focused: _focused,
      borderRadius: radius,
      child: Opacity(opacity: enabled ? 1 : 0.45, child: button),
    );

    if (widget.tooltip == null) return button;
    return Tooltip(message: widget.tooltip!, child: button);
  }
}

/// The phone billboard's flanking action: an icon over a small label, no
/// fill - "+ My List" and "Info" either side of Play.
class HeroIconAction extends StatefulWidget {
  const HeroIconAction({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;

  @override
  State<HeroIconAction> createState() => _HeroIconActionState();
}

class _HeroIconActionState extends State<HeroIconAction> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(AppRadius.button);
    return FocusRing(
      focused: _focused,
      borderRadius: radius,
      child: Semantics(
        button: true,
        label: widget.label,
        excludeSemantics: true,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: widget.onPressed,
            onFocusChange: (f) => setState(() => _focused = f),
            borderRadius: radius,
            focusColor: Colors.transparent,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(widget.icon, color: Colors.white, size: 26),
                  const SizedBox(height: 4),
                  Text(
                    widget.label,
                    maxLines: 1,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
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
}

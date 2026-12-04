import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:aether/l10n/generated/app_localizations.dart';

import '../../core/theme/app_world.dart';
import '../../core/theme/design_tokens.dart';
import '../focus/app_focus.dart';

/// One shell destination: the same five, in `StatefulShellRoute` branch
/// order, for the phone's bottom bar and the large-screen rail alike.
class ShellDestination {
  final IconData icon;
  final IconData selectedIcon;
  final String label;

  const ShellDestination({
    required this.icon,
    required this.selectedIcon,
    required this.label,
  });

  static List<ShellDestination> all(AppLocalizations l10n) => [
    ShellDestination(
      icon: Icons.home_outlined,
      selectedIcon: Icons.home_rounded,
      label: l10n.home,
    ),
    ShellDestination(
      icon: Icons.search_rounded,
      selectedIcon: Icons.search_rounded,
      label: l10n.search,
    ),
    ShellDestination(
      icon: Icons.explore_outlined,
      selectedIcon: Icons.explore_rounded,
      label: l10n.explore,
    ),
    ShellDestination(
      icon: Icons.video_library_outlined,
      selectedIcon: Icons.video_library_rounded,
      label: l10n.library,
    ),
    ShellDestination(
      icon: Icons.settings_outlined,
      selectedIcon: Icons.settings_rounded,
      label: l10n.settings,
    ),
  ];
}

/// The phone's tab bar: docked to the bottom edge, full width, black, with a
/// label under every icon - the streaming layout - and rounded top corners
/// where it meets the page instead of a sharp edge.
class CustomBottomNavBar extends StatelessWidget {
  final int currentIndex;
  final void Function(int) onTap;

  const CustomBottomNavBar({
    super.key,
    required this.currentIndex,
    required this.onTap,
  });

  /// The bar's own height, above the system gesture inset.
  static const double height = 64;

  /// The system inset the docked bar extends down over. The bar paints all
  /// the way to the screen edge, so this is exactly the platform's own
  /// bottom view padding.
  static double bottomInsetFor(BuildContext context) =>
      MediaQuery.viewPaddingOf(context).bottom;

  @override
  Widget build(BuildContext context) {
    final destinations = ShellDestination.all(AppLocalizations.of(context)!);
    final world = AppWorldTokens.colorsOf(context);
    final inset = bottomInsetFor(context);

    return DecoratedBox(
      decoration: BoxDecoration(
        color: world.isDark
            ? world.background.withValues(alpha: 0.96)
            : world.elevated,
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(AppRadius.xl),
        ),
        border: Border(top: BorderSide(color: world.hairline, width: 0.5)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: world.isDark ? 0.6 : 0.08),
            blurRadius: 24,
            offset: const Offset(0, -6),
          ),
        ],
      ),
      child: Padding(
        padding: EdgeInsets.only(bottom: inset),
        child: SizedBox(
          height: height,
          child: Row(
            children: [
              for (final (i, d) in destinations.indexed)
                Expanded(
                  child: _NavTabCell(
                    destination: d,
                    isSelected: i == currentIndex,
                    onTap: () {
                      HapticFeedback.selectionClick();
                      onTap(i);
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _NavTabCell extends StatefulWidget {
  final ShellDestination destination;
  final bool isSelected;
  final VoidCallback onTap;

  const _NavTabCell({
    required this.destination,
    required this.isSelected,
    required this.onTap,
  });

  @override
  State<_NavTabCell> createState() => _NavTabCellState();
}

class _NavTabCellState extends State<_NavTabCell> {
  bool _isFocused = false;

  @override
  Widget build(BuildContext context) {
    final world = AppWorldTokens.colorsOf(context);
    final color = widget.isSelected ? world.textPrimary : world.textSecondary;

    return Semantics(
      button: true,
      selected: widget.isSelected,
      label: widget.destination.label,
      excludeSemantics: true,
      child: Focus(
        onFocusChange: (focused) => setState(() => _isFocused = focused),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
          child: AnimatedContainer(
            duration: AppFocus.duration,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppRadius.lg),
              border: AppFocus.border(
                context,
                focused: showFocusIndicator(context, _isFocused),
              ),
            ),
            child: InkWell(
              borderRadius: BorderRadius.circular(AppRadius.lg),
              focusColor: Colors.transparent,
              onTap: widget.onTap,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  AnimatedScale(
                    duration: AppMotion.fast,
                    scale: widget.isSelected ? 1.06 : 1.0,
                    child: Icon(
                      widget.isSelected
                          ? widget.destination.selectedIcon
                          : widget.destination.icon,
                      color: color,
                      size: 24,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    widget.destination.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: color,
                      fontSize: 10.5,
                      fontWeight: widget.isSelected
                          ? FontWeight.w700
                          : FontWeight.w500,
                      letterSpacing: 0.1,
                    ),
                  ),
                  const SizedBox(height: 2),
                  // The current tab's mark: a short rounded bar in the
                  // accent, the only colour in the bar.
                  AnimatedContainer(
                    duration: AppMotion.base,
                    curve: AppMotion.standard,
                    width: widget.isSelected ? 16 : 0,
                    height: 3,
                    decoration: BoxDecoration(
                      color: world.accent,
                      borderRadius: BorderRadius.circular(2),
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

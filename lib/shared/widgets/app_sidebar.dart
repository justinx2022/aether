import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:aether/l10n/generated/app_localizations.dart';
import 'package:aether/core/utils/layout_constants.dart';

import '../../core/theme/app_world.dart';
import '../../core/theme/design_tokens.dart';
import '../focus/app_focus.dart';
import 'custom_bottom_nav.dart' show ShellDestination;

/// Global provider to track whether the D-pad/keyboard navigation mode is active.
/// This prevents cursor hover effects from fighting with focus effects,
/// especially during focus resets or Alt+Tab.
class DpadActiveNotifier extends Notifier<bool> {
  @override
  bool build() => false;

  void set(bool val) => state = val;
}

final isDpadActiveProvider = NotifierProvider<DpadActiveNotifier, bool>(
  DpadActiveNotifier.new,
);

/// Number of destinations rendered by [AppSidebar].
const int kSidebarDestinationCount = 5;

/// The rail's focus nodes, one per destination. Owned by the provider so the
/// content beside the rail can hand focus to the rail when a remote's Left
/// finds nothing to its left (see [ShellNavFrame]).
final sidebarFocusNodesProvider = Provider<List<FocusNode>>((ref) {
  final nodes = List.generate(
    kSidebarDestinationCount,
    (i) => FocusNode(debugLabel: 'shell-rail-$i'),
  );
  ref.onDispose(() {
    for (final node in nodes) {
      node.dispose();
    }
  });
  return nodes;
});

/// The large-screen navigation: a left rail, the way a streaming app on a
/// television or a desktop window lays it out.
///
/// Collapsed it is a column of icons on the black canvas, [collapsedWidth]
/// wide, and the shell pads its content by exactly that. When the remote
/// moves onto it (Left from the first card of a row) or a mouse hovers it, it
/// opens to [expandedWidth] *over* the content - labels beside every icon on
/// a black-to-transparent wash - so nothing behind it reflows.
///
/// D-pad: Up/Down move between destinations, Select/Enter opens one, Right
/// leaves the rail for the content through ordinary directional traversal.
class AppSidebar extends ConsumerStatefulWidget {
  final int currentIndex;
  final ValueChanged<int> onItemTapped;

  const AppSidebar({
    super.key,
    required this.currentIndex,
    required this.onItemTapped,
  });

  static const double collapsedWidth = LayoutConstants.sidebarWidthCompact;
  static const double expandedWidth = LayoutConstants.sidebarWidthExpanded;

  @override
  ConsumerState<AppSidebar> createState() => _AppSidebarState();
}

class _AppSidebarState extends ConsumerState<AppSidebar> {
  late final List<FocusNode> _nodes = ref.read(sidebarFocusNodesProvider);
  bool _hasFocus = false;
  bool _hovered = false;

  @override
  void dispose() {
    super.dispose();
  }

  bool get _expanded => _hasFocus || _hovered;

  @override
  Widget build(BuildContext context) {
    final destinations = ShellDestination.all(AppLocalizations.of(context)!);
    assert(
      destinations.length == kSidebarDestinationCount,
      'kSidebarDestinationCount must match the destinations list length',
    );
    final world = AppWorldTokens.colorsOf(context);
    final reduced = AppMotion.reduced(context);
    final duration = reduced ? Duration.zero : AppMotion.base;

    return FocusTraversalGroup(
      policy: WidgetOrderTraversalPolicy(),
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onFocusChange: (focused) {
          if (focused == _hasFocus) return;
          setState(() => _hasFocus = focused);
        },
        child: MouseRegion(
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: AnimatedContainer(
            duration: duration,
            curve: AppMotion.standard,
            width: _expanded
                ? AppSidebar.expandedWidth
                : AppSidebar.collapsedWidth,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.centerLeft,
                end: Alignment.centerRight,
                colors: _expanded
                    ? [
                        world.background,
                        world.background.withValues(alpha: 0.94),
                        world.background.withValues(alpha: 0.0),
                      ]
                    : [
                        world.background,
                        world.background,
                        world.background.withValues(alpha: 0.0),
                      ],
                stops: _expanded
                    ? const [0.0, 0.72, 1.0]
                    : const [0.0, 0.85, 1.0],
              ),
            ),
            child: ClipRect(
              child: OverflowBox(
                alignment: Alignment.topLeft,
                minWidth: AppSidebar.expandedWidth,
                maxWidth: AppSidebar.expandedWidth,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: AppSpace.xl),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const _RailLogo(),
                      Expanded(
                        child: Center(
                          child: SingleChildScrollView(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                for (final (i, d) in destinations.indexed)
                                  FocusTraversalOrder(
                                    order: NumericFocusOrder(i.toDouble()),
                                    child: _RailItem(
                                      focusNode: _nodes[i],
                                      destination: d,
                                      isSelected: i == widget.currentIndex,
                                      showLabel: _expanded,
                                      onTap: () => widget.onItemTapped(i),
                                      onUp: i > 0
                                          ? _nodes[i - 1].requestFocus
                                          : null,
                                      onDown: i < _nodes.length - 1
                                          ? _nodes[i + 1].requestFocus
                                          : null,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 36),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Aether's own mark at the top of the rail.
class _RailLogo extends StatelessWidget {
  const _RailLogo();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: 22),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppRadius.sm),
        child: Image.asset(
          'assets/images/aether_logo.jpg',
          width: 36,
          height: 36,
          fit: BoxFit.cover,
          errorBuilder: (context, error, stackTrace) =>
              const SizedBox(width: 36, height: 36),
        ),
      ),
    );
  }
}

class _RailItem extends ConsumerStatefulWidget {
  final FocusNode focusNode;
  final ShellDestination destination;
  final bool isSelected;
  final bool showLabel;
  final VoidCallback onTap;
  final VoidCallback? onUp;
  final VoidCallback? onDown;

  const _RailItem({
    required this.focusNode,
    required this.destination,
    required this.isSelected,
    required this.showLabel,
    required this.onTap,
    this.onUp,
    this.onDown,
  });

  @override
  ConsumerState<_RailItem> createState() => _RailItemState();
}

class _RailItemState extends ConsumerState<_RailItem> {
  bool _isFocused = false;
  bool _isHovered = false;

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    ref.read<DpadActiveNotifier>(isDpadActiveProvider.notifier).set(true);
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.space ||
        key == LogicalKeyboardKey.gameButtonA) {
      if (event is KeyDownEvent) widget.onTap();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      widget.onUp?.call();
      // Swallowed at the top too: Up off the first destination has nowhere
      // useful to go and should not wander into the content.
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      widget.onDown?.call();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final world = AppWorldTokens.colorsOf(context);
    final focused = showFocusIndicator(context, _isFocused);

    // Focused: the streaming rail's white tile with black content - the one
    // thing on screen the remote is pointing at. Selected: full-strength
    // white with the accent mark. Everything else is secondary grey.
    final Color fill;
    final Color fg;
    if (focused) {
      fill = world.textPrimary;
      fg = world.background;
    } else if (_isHovered) {
      fill = world.elevatedHigh;
      fg = world.textPrimary;
    } else {
      fill = Colors.transparent;
      fg = widget.isSelected ? world.textPrimary : world.textSecondary;
    }

    return Semantics(
      button: true,
      selected: widget.isSelected,
      label: widget.destination.label,
      excludeSemantics: true,
      child: Focus(
        focusNode: widget.focusNode,
        onFocusChange: (f) => setState(() => _isFocused = f),
        onKeyEvent: _onKey,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _isHovered = true),
          onExit: (_) => setState(() => _isHovered = false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              widget.focusNode.requestFocus();
              widget.onTap();
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: AnimatedContainer(
                duration: AppFocus.duration,
                height: 52,
                decoration: BoxDecoration(
                  color: fill,
                  borderRadius: BorderRadius.circular(AppRadius.button),
                ),
                child: Row(
                  children: [
                    // The current destination's mark: a short accent bar on
                    // the rail's inner edge, visible collapsed or open.
                    AnimatedContainer(
                      duration: AppMotion.base,
                      width: 3,
                      height: widget.isSelected && !focused ? 20 : 0,
                      margin: const EdgeInsets.only(left: 2),
                      decoration: BoxDecoration(
                        color: world.accent,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    SizedBox(
                      width: 51,
                      child: Icon(
                        widget.isSelected
                            ? widget.destination.selectedIcon
                            : widget.destination.icon,
                        color: fg,
                        size: 26,
                      ),
                    ),
                    Expanded(
                      child: AnimatedOpacity(
                        duration: AppMotion.fast,
                        opacity: widget.showLabel ? 1 : 0,
                        child: Text(
                          widget.destination.label,
                          maxLines: 1,
                          overflow: TextOverflow.fade,
                          softWrap: false,
                          style: TextStyle(
                            color: fg,
                            fontSize: 17,
                            fontWeight: widget.isSelected || focused
                                ? FontWeight.w700
                                : FontWeight.w500,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

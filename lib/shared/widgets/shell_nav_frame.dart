import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:aether/core/providers/device_info_provider.dart';
import 'package:aether/core/theme/app_backdrop_layer.dart';
import 'package:aether/core/utils/responsive_breakpoints.dart';
import 'package:aether/shared/widgets/app_sidebar.dart';
import 'package:aether/shared/widgets/custom_bottom_nav.dart';

/// Whether the shell navigates with the side rail rather than the phone's
/// bottom tab bar.
///
/// - Television: always the rail. A 1080p panel is 960x540 dp, so no size
///   rule would get this right.
/// - Desktop: the window's width, since the person resizing it chose it.
/// - Phone and tablet: the *short* side. The manifest does not lock
///   orientation, so a phone turned sideways (or handed back by the player
///   still in landscape) is 800+ dp wide; going by width took its tab bar away
///   until it was turned back. The short side does not change on rotation, so
///   a phone is a phone in either orientation. Split-screen still makes a
///   tablet narrow enough to get the bar, which is the point.
bool usesSideRail(DeviceProfile profile, Size size) {
  if (profile.isTv) return true;
  final measure = profile.isDesktopOS ? size.width : size.shortestSide;
  return measure >= ResponsiveBreakpoints.tabletBreakpoint;
}

/// Which shell branch is current, and a way for pages pushed *over* the shell
/// to move it.
///
/// Details, TMDB details and View-all are top-level routes: they cover the
/// shell, so they cannot reach its `StatefulNavigationShell`. `AppScaffold`
/// publishes the index here and attaches its branch switch, and
/// [ShellNavPage] reads both.
class ShellBranchNotifier extends Notifier<int> {
  void Function(int index)? _goBranch;

  @override
  int build() => 0;

  /// Called by the shell whenever its branch changes.
  void setIndex(int index) => state = index;

  /// The shell's branch switch. Only the shell calls this.
  void attach(void Function(int index) goBranch) => _goBranch = goBranch;

  /// Forgets [goBranch] if it is still the attached one, so a shell being
  /// replaced cannot detach its successor.
  void detach(void Function(int index) goBranch) {
    if (_goBranch == goBranch) _goBranch = null;
  }

  /// Switches the shell to [index]. Going to a branch replaces the router's
  /// whole match list, so any page pushed over the shell goes with it.
  void goBranch(int index) => _goBranch?.call(index);
}

final shellBranchProvider = NotifierProvider<ShellBranchNotifier, int>(
  ShellBranchNotifier.new,
);

/// The shell's navigation around a page: the rail on the left for large
/// screens, the docked tab bar at the bottom for phones.
///
/// One copy of the layout, used by the shell itself and by [ShellNavPage], so
/// a pushed page's navigation cannot drift from the shell's.
class ShellNavFrame extends StatelessWidget {
  const ShellNavFrame({
    super.key,
    required this.useRail,
    required this.currentIndex,
    required this.onTap,
    required this.child,
  });

  final bool useRail;
  final int currentIndex;
  final ValueChanged<int> onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (useRail) {
      // Transparent: [AppBackdropLayer] is what the shell is painted on.
      return Material(
        color: Colors.transparent,
        child: SafeArea(
          bottom: false,
          // One group for the rail and the content, so an arrow can move from
          // the first card of a row onto the rail. In a group of its own the
          // content could only move between its own cards.
          child: FocusTraversalGroup(
            policy: WidgetOrderTraversalPolicy(),
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                // Content sits to the right of the collapsed rail; the rail
                // opens over it, never pushing it.
                Positioned.fill(
                  left: AppSidebar.collapsedWidth,
                  child: Consumer(
                    builder: (context, ref, _) {
                      final rail = ref.watch(sidebarFocusNodesProvider);
                      return Focus(
                        canRequestFocus: false,
                        skipTraversal: true,
                        // Left from content goes to the rail when nothing
                        // lies to the left of the focused card: a row whose
                        // card sits below the selected destination has no
                        // rail item in its leftward direction.
                        onKeyEvent: (node, event) {
                          if (event is! KeyDownEvent &&
                              event is! KeyRepeatEvent) {
                            return KeyEventResult.ignored;
                          }
                          if (event.logicalKey !=
                              LogicalKeyboardKey.arrowLeft) {
                            return KeyEventResult.ignored;
                          }
                          final focused = FocusManager.instance.primaryFocus;
                          if (focused != null &&
                              focused.focusInDirection(
                                TraversalDirection.left,
                              )) {
                            return KeyEventResult.handled;
                          }
                          rail[currentIndex.clamp(0, rail.length - 1)]
                              .requestFocus();
                          return KeyEventResult.handled;
                        },
                        child: child,
                      );
                    },
                  ),
                ),
                // The streaming layout's left rail. Left from the first card of
                // a row lands here.
                Positioned(
                  left: 0,
                  top: 0,
                  bottom: 0,
                  child: AppSidebar(
                    currentIndex: currentIndex,
                    onItemTapped: onTap,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final bottomInset = CustomBottomNavBar.bottomInsetFor(context);
    final navBarTotalHeight = CustomBottomNavBar.height + bottomInset;
    final mq = MediaQuery.of(context);
    return Scaffold(
      // Transparent so the backdrop layer above shows through; the tab
      // screens are transparent for the same reason.
      backgroundColor: Colors.transparent,
      resizeToAvoidBottomInset: false,
      extendBody: true,
      body: MediaQuery(
        data: mq.copyWith(
          // The docked bar already covers the system inset, so the content
          // clears the bar's full height - no more, no less.
          padding: mq.padding.copyWith(bottom: navBarTotalHeight),
          viewPadding: mq.viewPadding.copyWith(bottom: navBarTotalHeight),
        ),
        child: child,
      ),
      bottomNavigationBar: CustomBottomNavBar(
        currentIndex: currentIndex,
        onTap: onTap,
      ),
    );
  }
}

/// A page pushed over the shell that keeps the shell's navigation.
///
/// The tab it was opened from stays lit; Back still pops the page, and a tab
/// leaves the page for that tab.
class ShellNavPage extends ConsumerWidget {
  const ShellNavPage({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Never a spinner here: the shell underneath has already resolved the
    // profile, and a page must not lose its navigation to a reload.
    final profile =
        ref.watch(deviceProfileProvider).value ?? const DeviceProfile();
    return AppBackdropLayer(
      child: ShellNavFrame(
        useRail: usesSideRail(profile, MediaQuery.sizeOf(context)),
        currentIndex: ref.watch(shellBranchProvider),
        onTap: ref.read(shellBranchProvider.notifier).goBranch,
        child: child,
      ),
    );
  }
}

/// Which navigation the shell shows, and that it stays put.
///
/// The phone's tab bar "sometimes disappeared": the shell picked bar or rail
/// from the window *width*, and the manifest does not lock orientation, so a
/// phone turned sideways (or handed back by the player still in landscape) is
/// 800+ dp wide and lost its bar to the large-screen rail. A phone is a phone
/// in either orientation; only a device whose *short* side is tablet-sized
/// gets the rail.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart' show StateProvider;
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:aether/core/providers/device_info_provider.dart';
import 'package:aether/features/settings/presentation/general_settings_provider.dart';
import 'package:aether/l10n/generated/app_localizations.dart';
import 'package:aether/shared/widgets/app_scaffold.dart';
import 'package:aether/shared/widgets/app_sidebar.dart';
import 'package:aether/shared/widgets/custom_bottom_nav.dart';
import 'package:aether/core/performance/performance_mode_provider.dart';
import '../support/auto_performance_mode.dart';

/// A typical phone at devicePixelRatio 3: 390x844 dp.
const Size _phonePortrait = Size(1170, 2532);
final Size _phoneLandscape = _phonePortrait.flipped;

/// A 10" tablet at devicePixelRatio 2: 800x1280 dp.
const Size _tabletPortrait = Size(1600, 2560);

void main() {
  Future<void> setView(WidgetTester tester, Size physical, double dpr) async {
    tester.view.physicalSize = physical;
    tester.view.devicePixelRatio = dpr;
    await tester.pumpAndSettle();
  }

  Future<void> pumpShell(
    WidgetTester tester, {
    required Size physical,
    required double dpr,
    Override? profile,
    DeviceProfile device = const DeviceProfile(),
  }) async {
    tester.view.physicalSize = physical;
    tester.view.devicePixelRatio = dpr;
    addTearDown(tester.view.reset);

    final router = GoRouter(
      initialLocation: '/home',
      routes: [
        StatefulShellRoute.indexedStack(
          builder: (context, state, shell) =>
              AppScaffold(navigationShell: shell),
          branches: [
            for (final path in const [
              '/home',
              '/search',
              '/explore',
              '/library',
              '/settings',
            ])
              StatefulShellBranch(
                routes: [
                  GoRoute(path: path, builder: (_, _) => const SizedBox()),
                ],
              ),
          ],
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          performanceModeProvider.overrideWith(AutoPerformanceMode.new),
          profile ?? deviceProfileProvider.overrideWithValue(AsyncValue.data(device)),
          generalSettingsProvider.overrideWithValue(const GeneralSettings()),
        ],
        child: MaterialApp.router(
          routerConfig: router,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  void expectBar() {
    expect(find.byType(CustomBottomNavBar), findsOneWidget);
    expect(find.byType(AppSidebar), findsNothing);
  }

  void expectRail() {
    expect(find.byType(AppSidebar), findsOneWidget);
    expect(find.byType(CustomBottomNavBar), findsNothing);
  }

  testWidgets('a phone keeps its tab bar when it is turned sideways', (
    tester,
  ) async {
    await pumpShell(tester, physical: _phonePortrait, dpr: 3);
    expectBar();

    await setView(tester, _phoneLandscape, 3);
    expectBar();

    await setView(tester, _phonePortrait, 3);
    expectBar();
  });

  testWidgets('a tablet keeps the rail in both orientations', (tester) async {
    await pumpShell(
      tester,
      physical: _tabletPortrait,
      dpr: 2,
      device: const DeviceProfile(isTablet: true),
    );
    expectRail();

    await setView(tester, _tabletPortrait.flipped, 2);
    expectRail();
  });

  testWidgets('a television always gets the rail', (tester) async {
    // 960x540 dp: the short side is under 600, which must not matter.
    await pumpShell(
      tester,
      physical: const Size(1920, 1080),
      dpr: 2,
      device: const DeviceProfile(isTv: true),
    );
    expectRail();
  });

  testWidgets('a desktop window follows its width', (tester) async {
    // Wide and short: rail, even though the short side is under 600.
    await pumpShell(
      tester,
      physical: const Size(1000, 500),
      dpr: 1,
      device: const DeviceProfile(isDesktopOS: true),
    );
    expectRail();

    // Dragged narrow: the phone layout.
    await setView(tester, const Size(500, 900), 1);
    expectBar();
  });

  testWidgets('the bar survives the device profile reloading', (tester) async {
    // A dependency the profile watches. Changing it is a *reload*, which is
    // the case `AsyncValue.when` shows `loading:` for by default.
    final generation = StateProvider<int>((_) => 0);
    final pending = Completer<DeviceProfile>();
    var builds = 0;

    await pumpShell(
      tester,
      physical: _phonePortrait,
      dpr: 3,
      profile: deviceProfileProvider.overrideWith((ref) {
        ref.watch(generation);
        builds++;
        return builds == 1
            ? Future.value(const DeviceProfile())
            : pending.future;
      }),
    );
    expectBar();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(AppScaffold)),
    );
    container.read(generation.notifier).state++;
    await tester.pump();
    await tester.pump();
    expect(builds, 2, reason: 'the profile should be reloading');
    expectBar();

    pending.complete(const DeviceProfile());
    await tester.pumpAndSettle();
    expectBar();
  });
}

/// Pages pushed over the shell keep the shell's navigation.
///
/// Details, TMDB details and View-all are top-level routes, so they cover the
/// whole shell. Without [ShellNavPage] the tab bar (phone) or rail (desktop and
/// TV) vanished on every one of them and came back on Back - the "sometimes it
/// disappears" report on every platform.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:aether/core/providers/device_info_provider.dart';
import 'package:aether/features/settings/presentation/general_settings_provider.dart';
import 'package:aether/l10n/generated/app_localizations.dart';
import 'package:aether/shared/widgets/app_scaffold.dart';
import 'package:aether/shared/widgets/app_sidebar.dart';
import 'package:aether/shared/widgets/custom_bottom_nav.dart';
import 'package:aether/shared/widgets/shell_nav_frame.dart';
import 'package:aether/core/performance/performance_mode_provider.dart';
import '../support/auto_performance_mode.dart';

const _branches = ['/home', '/search', '/explore', '/library', '/settings'];

void main() {
  Future<GoRouter> pumpApp(
    WidgetTester tester, {
    required Size physical,
    required double dpr,
    required DeviceProfile device,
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
            for (final path in _branches)
              StatefulShellBranch(
                routes: [
                  GoRoute(path: path, builder: (_, _) => Text('tab $path')),
                ],
              ),
          ],
        ),
        GoRoute(
          path: '/details',
          builder: (_, _) =>
              const ShellNavPage(child: Text('details page')),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          performanceModeProvider.overrideWith(AutoPerformanceMode.new),
          deviceProfileProvider.overrideWithValue(AsyncValue.data(device)),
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
    return router;
  }

  testWidgets('a phone keeps its tab bar on a details page, and a tab there '
      'leaves the page for that tab', (tester) async {
    final router = await pumpApp(
      tester,
      physical: const Size(1170, 2532),
      dpr: 3,
      device: const DeviceProfile(),
    );
    router.go('/explore');
    await tester.pumpAndSettle();

    unawaited(router.push('/details'));
    await tester.pumpAndSettle();
    expect(find.text('details page'), findsOneWidget);
    final bar = tester.widget<CustomBottomNavBar>(
      find.byType(CustomBottomNavBar).hitTestable(),
    );
    // The tab the page was opened from stays lit.
    expect(bar.currentIndex, 2);

    bar.onTap(1);
    await tester.pumpAndSettle();
    expect(find.text('details page'), findsNothing);
    expect(find.text('tab /search'), findsOneWidget);
  });

  testWidgets('a desktop keeps its rail on a details page', (tester) async {
    final router = await pumpApp(
      tester,
      physical: const Size(1280, 800),
      dpr: 1,
      device: const DeviceProfile(isDesktopOS: true),
    );
    unawaited(router.push('/details'));
    await tester.pumpAndSettle();
    expect(find.text('details page'), findsOneWidget);
    expect(find.byType(AppSidebar).hitTestable(), findsOneWidget);

    // Back still goes back to where the page was opened from.
    router.pop();
    await tester.pumpAndSettle();
    expect(find.text('tab /home'), findsOneWidget);
  });
}

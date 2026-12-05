// On a television the side rail is the only way to change section. From the
// first card of the content, Left must reach a rail item, and the rail's own
// items must be reachable from it without a search first.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:aether/core/providers/device_info_provider.dart';
import 'package:aether/l10n/generated/app_localizations.dart';
import 'package:aether/shared/widgets/shell_nav_frame.dart';
import 'package:aether/core/performance/performance_mode_provider.dart';
import '../support/auto_performance_mode.dart';

const Size _tv = Size(1920, 1080);

void main() {
  testWidgets('Left from the first content card reaches the TV rail', (tester) async {
    tester.view.physicalSize = _tv;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final card = FocusNode(debugLabel: 'card');
    addTearDown(card.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          performanceModeProvider.overrideWith(AutoPerformanceMode.new),
          deviceProfileProvider.overrideWithValue(
            const AsyncValue.data(DeviceProfile(isTv: true)),
          ),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: ShellNavFrame(
            useRail: true,
            currentIndex: 0,
            onTap: (_) {},
            child: Padding(
              padding: const EdgeInsets.only(top: 200),
              child: Align(
                alignment: Alignment.topLeft,
                child: Focus(
                  focusNode: card,
                  child: const SizedBox(width: 300, height: 170),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    card.requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();

    // Can a rail item take focus at all? Request the first one directly.
    final rail0 = FocusManager.instance.rootScope.traversalDescendants
        .where((n) => n.debugLabel == 'shell-rail-0')
        .toList();
    expect(rail0, isNotEmpty, reason: 'the rail has no item node 0 in the tree');
    rail0.first.requestFocus();
    await tester.pumpAndSettle();
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'shell-rail-0',
      reason: 'rail item 0 cannot take focus when requested directly',
    );

    card.requestFocus();
    await tester.pumpAndSettle();
    final cardBox = card.context!.findRenderObject()! as RenderBox;
    final railBox = rail0.first.context!.findRenderObject()! as RenderBox;
    // ignore: avoid_print
    print('CARD ${cardBox.localToGlobal(Offset.zero)} ${cardBox.size}; '
        'RAIL0 ${railBox.localToGlobal(Offset.zero)} ${railBox.size}');
    final reached = card.focusInDirection(TraversalDirection.left);
    // ignore: avoid_print
    print('focusInDirection(left) returned $reached');
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();

    final focused = FocusManager.instance.primaryFocus?.debugLabel;
    expect(
      focused?.startsWith('shell-rail-'),
      isTrue,
      reason: 'Left from the first card landed on $focused',
    );
  });
}

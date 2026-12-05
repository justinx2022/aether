// Reproduces "on the TV only the top row can be reached": every control on the
// bottom bar must sit on screen, and the remote's arrows must reach all of them.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:aether/features/player/presentation/widgets/player_control_components.dart';

const Size _tv = Size(1920, 1080);

void main() {
  testWidgets('every bottom-bar control is on a 1080p TV screen', (tester) async {
    tester.view.physicalSize = _tv;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final nodes = List.generate(9, (_) => FocusNode());
    addTearDown(() {
      for (final n in nodes) {
        n.dispose();
      }
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(
            children: [
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: PlayerBottomBar(
                  isTv: true,
                  progressBar: const SizedBox(height: 40),
                  leading: [
                    PlayerIconButton(
                      icon: Icons.play_arrow_rounded,
                      tooltip: 'Play',
                      isTv: true,
                      autofocus: true,
                      focusNode: nodes[0],
                      onPressed: () {},
                    ),
                    PlayerIconButton(
                      icon: Icons.skip_previous_rounded,
                      tooltip: 'Previous',
                      isTv: true,
                      focusNode: nodes[1],
                      onPressed: () {},
                    ),
                    PlayerIconButton(
                      icon: Icons.skip_next_rounded,
                      tooltip: 'Next',
                      isTv: true,
                      focusNode: nodes[2],
                      onPressed: () {},
                    ),
                  ],
                  actions: [
                    for (var i = 3; i < 9; i++)
                      PlayerIconButton(
                        icon: Icons.settings_rounded,
                        tooltip: 'Action $i',
                        isTv: true,
                        focusNode: nodes[i],
                        onPressed: () {},
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    for (var i = 0; i < nodes.length; i++) {
      final ctx = nodes[i].context;
      expect(ctx, isNotNull, reason: 'control $i is not in the tree');
      final box = ctx!.findRenderObject()! as RenderBox;
      final topLeft = box.localToGlobal(Offset.zero);
      final rect = topLeft & box.size;
      expect(
        rect.top >= 0 && rect.bottom <= _tv.height && rect.left >= 0 &&
            rect.right <= _tv.width,
        isTrue,
        reason: 'control $i is off screen at $rect',
      );
    }
  });

  testWidgets('arrow keys reach every bottom-bar control on the TV', (tester) async {
    tester.view.physicalSize = _tv;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final nodes = List.generate(9, (_) => FocusNode());
    addTearDown(() {
      for (final n in nodes) {
        n.dispose();
      }
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(
            children: [
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: PlayerBottomBar(
                  isTv: true,
                  progressBar: const SizedBox(height: 40),
                  leading: [
                    for (var i = 0; i < 3; i++)
                      PlayerIconButton(
                        icon: Icons.play_arrow_rounded,
                        tooltip: 'L$i',
                        isTv: true,
                        autofocus: i == 0,
                        focusNode: nodes[i],
                        onPressed: () {},
                      ),
                  ],
                  actions: [
                    for (var i = 3; i < 9; i++)
                      PlayerIconButton(
                        icon: Icons.settings_rounded,
                        tooltip: 'A$i',
                        isTv: true,
                        focusNode: nodes[i],
                        onPressed: () {},
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    nodes[0].requestFocus();
    await tester.pumpAndSettle();

    final reached = <int>{0};
    for (var step = 0; step < 40; step++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      final idx = nodes.indexWhere((n) => n.hasPrimaryFocus);
      if (idx >= 0) reached.add(idx);
    }
    expect(
      reached,
      containsAll(List.generate(9, (i) => i)),
      reason: 'arrow-right never reached these controls',
    );
  });
}

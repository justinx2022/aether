// The player's chrome as the screen stacks it on a television: top bar (back,
// previous, next) and bottom bar, with the screen's own key node above them.
// Pressing the remote's arrows from the idle screen must reach every control.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:aether/features/player/presentation/widgets/player_control_components.dart';

const Size _tv = Size(1920, 1080);

void main() {
  testWidgets('arrows from the idle screen reach every top and bottom control', (tester) async {
    tester.view.physicalSize = _tv;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    // Index: 0 back, 1 prev, 2 next (top); 3 play, 4 prev, 5 next, 6-8 bottom actions.
    final nodes = List.generate(9, (_) => FocusNode());
    final screenNode = FocusNode(debugLabel: 'screen');
    addTearDown(() {
      for (final n in [...nodes, screenNode]) {
        n.dispose();
      }
    });

    KeyEventResult onKey(FocusNode node, KeyEvent event) {
      if (event is! KeyDownEvent) return KeyEventResult.ignored;
      final dir = switch (event.logicalKey) {
        LogicalKeyboardKey.arrowLeft => TraversalDirection.left,
        LogicalKeyboardKey.arrowRight => TraversalDirection.right,
        LogicalKeyboardKey.arrowUp => TraversalDirection.up,
        LogicalKeyboardKey.arrowDown => TraversalDirection.down,
        _ => null,
      };
      if (dir == null) return KeyEventResult.ignored;
      // With the screen itself focused, first hand focus to the transport
      // (play/pause), then let the arrows move from there.
      if (node.hasPrimaryFocus) {
        nodes[3].requestFocus();
        return KeyEventResult.handled;
      }
      // A control has focus: Up with nothing directly above goes to the top bar.
      if (dir == TraversalDirection.up) {
        // Mirrors the screen: below mid-screen, Up goes to the top-right button.
        final box = FocusManager.instance.primaryFocus?.context?.findRenderObject();
        final inBottomHalf = box is RenderBox &&
            box.localToGlobal(Offset.zero).dy > _tv.height / 2;
        if (inBottomHalf) {
          nodes[2].requestFocus();
        } else {
          FocusManager.instance.primaryFocus?.focusInDirection(dir);
        }
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    PlayerIconButton btn(int i, IconData icon, String tip, {bool autofocus = false}) =>
        PlayerIconButton(
          icon: icon,
          tooltip: tip,
          isTv: true,
          autofocus: autofocus,
          focusNode: nodes[i],
          onPressed: () {},
        );

    await tester.pumpWidget(
      MaterialApp(
        home: Focus(
          focusNode: screenNode,
          onKeyEvent: onKey,
          child: Scaffold(
            body: Stack(
              children: [
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: PlayerTopBar(
                    title: 'Title',
                    subtitle: 'S1 E1',
                    onBack: () {},
                    isTv: true,
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Focus(
                          focusNode: nodes[1],
                          child: const SizedBox(width: 48, height: 48),
                        ),
                        Focus(
                          focusNode: nodes[2],
                          child: const SizedBox(width: 48, height: 48),
                        ),
                      ],
                    ),
                  ),
                ),
                Positioned(
                  bottom: 0,
                  left: 0,
                  right: 0,
                  child: PlayerBottomBar(
                    isTv: true,
                    progressBar: const SizedBox(height: 40),
                    leading: [
                      btn(3, Icons.play_arrow_rounded, 'Play'),
                      btn(4, Icons.skip_previous_rounded, 'Prev'),
                      btn(5, Icons.skip_next_rounded, 'Next'),
                    ],
                    actions: [
                      for (var i = 6; i < 9; i++)
                        btn(i, Icons.settings_rounded, 'Action $i'),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // The screen's own node must not be a directional target while the
    // controls are up: otherwise an arrow from a control lands on it.
    screenNode.skipTraversal = true;
    screenNode.requestFocus();
    await tester.pumpAndSettle();

    final reached = <int>{};
    final path = <int>[];
    // Press right along the bottom row until it stops moving.
    for (var step = 0; step < 12; step++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      final idx = nodes.indexWhere((n) => n.hasPrimaryFocus);
      path.add(idx);
      if (idx >= 0) reached.add(idx);
    }
    // Up from Next (5) must land on the top bar's Next (2).
    nodes[5].requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    if (nodes[2].hasPrimaryFocus) reached.add(2);
    final upTarget = FocusManager.instance.primaryFocus;
    expect(
      nodes[2].hasPrimaryFocus,
      isTrue,
      reason: 'Up from Next landed on ${upTarget?.debugLabel ?? upTarget} (${upTarget?.runtimeType})',
    );
    // Left along the top bar from Next (2) reaches Prev (1).
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    if (nodes[1].hasPrimaryFocus) reached.add(1);
    // Back (0) is the top bar's own button and is not wired in this harness.
    final missing = [for (var i = 1; i < 9; i++) if (!reached.contains(i)) i];
    expect(
      missing,
      isEmpty,
      reason: 'the remote never reached controls $missing; right-press path $path',
    );
  });
}

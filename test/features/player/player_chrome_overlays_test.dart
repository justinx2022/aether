import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:aether/features/player/presentation/mediakit/mpv_tuning.dart';
import 'package:aether/features/player/presentation/widgets/player_chrome_overlays.dart';

void main() {
  group('episodeLine', () {
    test('season, episode and name', () {
      expect(
        episodeLine(season: 2, episode: 3, name: 'Pilot'),
        'S2 E3 - Pilot',
      );
    });

    test('no season falls back to Episode N', () {
      expect(
        episodeLine(season: 0, episode: 3, name: 'Pilot'),
        'Episode 3 - Pilot',
      );
    });

    test('no name', () {
      expect(episodeLine(season: 2, episode: 3, name: ''), 'Season 2 Episode 3');
      expect(episodeLine(season: 0, episode: 3, name: ''), 'Episode 3');
    });

    test('custom separator', () {
      expect(
        episodeLine(season: 1, episode: 1, name: 'A', separator: ' — '),
        'S1 E1 — A',
      );
    });
  });

  test('mpvColor writes ARGB hex with a leading #', () {
    expect(mpvColor(const Color(0xFF112233)), '#ff112233');
    expect(mpvColor(const Color(0x80000000)), '#80000000');
  });

  testWidgets('PlayerSegmentedTabs reports taps and meets 48 dp', (t) async {
    int? picked;
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PlayerSegmentedTabs(
            labels: const ['One', 'Two'],
            selected: 0,
            onSelected: (i) => picked = i,
            background: Colors.black,
            activeColor: Colors.red,
          ),
        ),
      ),
    );
    expect(t.getSize(find.text('Two')).height, greaterThan(0));
    final box = t.getSize(
      find.ancestor(of: find.text('Two'), matching: find.byType(Container)).first,
    );
    expect(box.height, greaterThanOrEqualTo(48));
    await t.tap(find.text('Two'));
    expect(picked, 1);
  });

  testWidgets('PlayerFloatingPill is tappable', (t) async {
    var taps = 0;
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PlayerFloatingPill(
            icon: Icons.fast_forward_rounded,
            label: 'Skip Intro',
            onTap: () => taps++,
          ),
        ),
      ),
    );
    await t.tap(find.text('Skip Intro'));
    expect(taps, 1);
  });
}

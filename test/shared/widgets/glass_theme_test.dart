import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:aether/core/theme/app_theme.dart';
import 'package:aether/shared/widgets/glass_surface.dart';

/// The Glass theme and Soft glass blur switches, as the theme carries them.
///
/// Three promises: with the switches off the panel is the solid one the app
/// shipped with; with glass on it is translucent but still free of blur; and
/// blur appears only when the viewer turned it on *and* the surface asked.
void main() {
  Widget host({
    required bool glass,
    required bool glassBlur,
    required bool surfaceBlur,
  }) {
    return MaterialApp(
      theme: AppTheme.createDarkTheme(
        null,
        glass: glass,
        glassBlur: glassBlur,
      ),
      home: Scaffold(
        body: Center(
          child: GlassSurface(blur: surfaceBlur, child: const Text('panel')),
        ),
      ),
    );
  }

  double fillAlpha(WidgetTester tester) {
    final fills = tester
        .widgetList<DecoratedBox>(
          find.descendant(
            of: find.byType(GlassSurface),
            matching: find.byType(DecoratedBox),
          ),
        )
        .map((box) => box.decoration)
        .whereType<BoxDecoration>()
        .map((decoration) => decoration.color)
        .whereType<Color>();
    return fills.first.a;
  }

  testWidgets('glass off: a solid panel and no blur', (tester) async {
    await tester.pumpWidget(
      host(glass: false, glassBlur: true, surfaceBlur: true),
    );

    expect(fillAlpha(tester), 1.0);
    expect(find.byType(BackdropFilter), findsNothing);
  });

  testWidgets('glass on: translucent, still no blur', (tester) async {
    await tester.pumpWidget(
      host(glass: true, glassBlur: false, surfaceBlur: true),
    );

    expect(fillAlpha(tester), lessThan(1.0));
    expect(find.byType(BackdropFilter), findsNothing);
  });

  testWidgets('blur needs the switch and the surface to agree', (tester) async {
    await tester.pumpWidget(
      host(glass: true, glassBlur: true, surfaceBlur: true),
    );
    expect(find.byType(BackdropFilter), findsOneWidget);

    await tester.pumpWidget(
      host(glass: true, glassBlur: true, surfaceBlur: false),
    );
    expect(find.byType(BackdropFilter), findsNothing);
  });

  testWidgets('dialogs, sheets and menus are rounded in both looks', (
    tester,
  ) async {
    for (final glass in <bool>[false, true]) {
      final theme = AppTheme.createDarkTheme(null, glass: glass);
      for (final shape in <ShapeBorder?>[
        theme.dialogTheme.shape,
        theme.bottomSheetTheme.shape,
        theme.cardTheme.shape,
        theme.popupMenuTheme.shape,
        theme.chipTheme.shape,
      ]) {
        expect(shape, isNotNull);
        expect(shape, isNot(isA<BeveledRectangleBorder>()));
      }
    }
  });
}

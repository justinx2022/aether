import 'package:flutter/material.dart';

import 'app_world.dart';

/// The spacing scale. Every gap the overhaul introduces comes from here, so
/// density is a decision made once rather than per widget.
abstract final class AppSpace {
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 24;
  static const double xxl = 32;
  static const double xxxl = 48;
  static const double huge = 64;

  /// Between a screen edge and its content, on a phone.
  static const double page = 20;

  /// The same, on a widescreen layout.
  static const double pageWide = 32;

  /// Between two rails on Home.
  static const double rail = 28;
}

/// Corner radii. The layout is a streaming service's - dense rows of artwork,
/// rectangular actions, flat black - with one deliberate difference: nothing
/// is sharp. Posters and tiles take a soft 10, buttons a 10, panels a 14,
/// sheets and dialogs a 20. A 999 radius is reserved for chips and avatars;
/// a primary action is a rounded rectangle, not a pill.
abstract final class AppRadius {
  static const double xs = 6;
  static const double sm = 8;
  static const double md = 10;
  static const double lg = 14;
  static const double xl = 20;
  static const double pill = 999;

  /// Play, My List and every other rectangular action.
  static const double button = 10;

  static BorderRadius get card => BorderRadius.circular(md);
  static BorderRadius get panel => BorderRadius.circular(lg);
  static BorderRadius get sheet => BorderRadius.circular(xl);
  static BorderRadius get action => BorderRadius.circular(button);

  /// A modal bottom sheet: rounded where it meets the page, flush at the
  /// screen edge.
  static const BorderRadius sheetTop = BorderRadius.vertical(
    top: Radius.circular(xl),
  );
}

/// Motion. One fast duration for feedback, one for layout changes, one for a
/// full-surface transition. Anything longer than [slow] is an entrance, and
/// entrances stand down under reduced motion.
abstract final class AppMotion {
  static const Duration fast = Duration(milliseconds: 120);
  static const Duration base = Duration(milliseconds: 200);
  static const Duration slow = Duration(milliseconds: 320);
  static const Curve standard = Curves.easeOutCubic;
  static const Curve emphasized = Curves.easeOutQuart;

  /// What [showFocusIndicator] and every entrance animation must ask before
  /// running. The platform's own "reduce motion" switch is honoured rather
  /// than second-guessed.
  static bool reduced(BuildContext context) =>
      MediaQuery.maybeDisableAnimationsOf(context) ?? false;
}

/// A small accent rule that sits above a section title. The pack's "restrained
/// gold line" idea, in both worlds.
class SectionRule extends StatelessWidget {
  const SectionRule({super.key, this.width = 18});

  final double width;

  @override
  Widget build(BuildContext context) {
    final colors = AppWorldTokens.colorsOf(context);
    return Container(
      width: width,
      height: 2,
      margin: const EdgeInsets.only(bottom: AppSpace.sm),
      decoration: BoxDecoration(
        color: colors.accent.withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(1),
      ),
    );
  }
}

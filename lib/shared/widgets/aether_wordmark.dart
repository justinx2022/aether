import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';
import '../../core/theme/app_world.dart';
import '../../core/theme/design_tokens.dart';

/// The product name. A brand, not a phrase, so it is not translated.
const String kAetherWordmark = 'AETHER';

/// The name a screen reader says for the wordmark.
const String kAetherBrandName = 'Aether';

/// Aether's mark for the top of a streaming screen: the rounded logo tile and
/// the wordmark in the accent, heavy and tightly tracked. Used by the phone
/// Home bar and the wide Home header so the two never drift apart.
class AetherWordmark extends StatelessWidget {
  const AetherWordmark({super.key, this.size = 22, this.showLogo = true});

  /// The wordmark's font size; the logo tile scales with it.
  final double size;
  final bool showLogo;

  @override
  Widget build(BuildContext context) {
    final world = AppWorldTokens.colorsOf(context);
    final tile = size * 1.3;
    return Semantics(
      label: kAetherBrandName,
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showLogo) ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(AppRadius.sm),
              child: Image.asset(
                'assets/images/aether_logo.jpg',
                width: tile,
                height: tile,
                fit: BoxFit.cover,
                errorBuilder: (context, error, stackTrace) =>
                    SizedBox(width: tile, height: tile),
              ),
            ),
            SizedBox(width: size * 0.4),
          ],
          Text(
            kAetherWordmark,
            style: TextStyle(
              fontFamily: AppTheme.fontFamily,
              color: world.accent,
              fontSize: size,
              fontWeight: FontWeight.w900,
              letterSpacing: size * 0.06,
              height: 1,
            ),
          ),
        ],
      ),
    );
  }
}

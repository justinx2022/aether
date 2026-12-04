import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:intl/intl.dart';

import '../../core/theme/app_world.dart';
import '../../core/theme/design_tokens.dart';
import '../../core/utils/image_utils.dart';
import '../../core/utils/responsive_breakpoints.dart';
import '../../features/settings/presentation/general_settings_provider.dart';
import 'cards_wrapper.dart';
import 'shimmer_placeholder.dart';
import 'thumbnail_error_placeholder.dart';

class MultimediaCard extends ConsumerWidget {
  final String? imageUrl;
  final String title;
  final VoidCallback onTap;
  final String heroTag;
  final bool isPortrait;
  final FocusNode? focusNode;
  final int? rankIndex;

  /// The release/first-air date, shown as a quiet line under the title.
  /// Accepts an ISO date (`2024-05-31`) or a bare year (`2024`).
  final String? releaseDate;

  const MultimediaCard({
    super.key,
    required this.imageUrl,
    required this.title,
    required this.onTap,
    required this.heroTag,
    this.isPortrait = true,
    this.focusNode,
    this.rankIndex,
    this.releaseDate,
  });

  /// `2024-05-31` → `May 31, 2024`; `2024` → `2024`. Anything unparsable is
  /// shown as it arrived rather than dropped.
  static String formatReleaseDate(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return trimmed;
    if (trimmed.length == 4 && int.tryParse(trimmed) != null) return trimmed;
    try {
      final parsed = DateTime.tryParse(trimmed);
      if (parsed != null) return DateFormat.yMMMd().format(parsed);
    } catch (_) {}
    return trimmed;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isDesktop = context.isDesktop;
    final cardWidth = isDesktop
        ? (isPortrait ? 190.0 : 300.0)
        : (isPortrait ? 116.0 : 200.0);

    final titlePosition = ref.watch(
      generalSettingsProvider.select((s) => s.titlePosition),
    );
    final ambientGlass = ref.watch(
      generalSettingsProvider.select((s) => s.ambientGlassAura),
    );
    final isInside = titlePosition == 'inside';

    // LayoutBuilder, and above the Hero rather than inside it.
    //
    // Above the Hero because a hero flight animates its child's box from card
    // size to full-screen size; a LayoutBuilder inside would recompute the
    // decode bound on every frame of the flight, and every distinct
    // memCacheWidth is a distinct image-cache key, so the flight would decode
    // the poster afresh frame after frame.
    //
    // LayoutBuilder because `cardWidth` is only a request: a grid cell or a
    // rail with an itemExtent hands this card TIGHT constraints, the SizedBox
    // below is overridden, and the card is then painted at a width nobody
    // passed in. Bounding the decode to the width we were actually given is
    // the whole point, so it has to come from the constraints.
    final imageWidget = LayoutBuilder(
      builder: (context, constraints) {
        final boxWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : cardWidth;
        return Hero(
          tag: heroTag,
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppRadius.md),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: ambientGlass ? 0.35 : 0.20),
                  blurRadius: ambientGlass ? 14 : 8,
                  offset: const Offset(0, 4),
                ),
                if (ambientGlass)
                  BoxShadow(
                    color: Colors.white.withValues(alpha: 0.05),
                    blurRadius: 1,
                    offset: const Offset(0, -1),
                  ),
              ],
            ),
            // Painted over the artwork, not around it: a border in
            // [decoration] would inset the image by 1.5 dp and the decode
            // width is measured from the cell.
            foregroundDecoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(
                color: Colors.white.withValues(alpha: ambientGlass ? 0.18 : 0.06),
                width: ambientGlass ? 1.0 : 0.5,
              ),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(AppRadius.md - 0.75),
              child: CachedNetworkImage(
                imageUrl: imageUrl ?? '',
                fit: BoxFit.cover,
                width: double.infinity,
                // Without this the source decodes whole: a `w780` TV/desktop
                // poster is 780x1170 = 3.65 MB of bitmap for a card painted
                // 400 px wide, and a plugin that serves a 2000x3000 poster is
                // 24 MB — half the 50 MB image cache for one card.
                memCacheWidth: ImageUtils.coverDecodeWidth(
                  context,
                  width: boxWidth,
                  height: constraints.maxHeight,
                  sourceAspectRatio: isPortrait
                      ? ImageUtils.posterAspectRatio
                      : ImageUtils.backdropAspectRatio,
                ),
                placeholder: (context, url) =>
                    ShimmerPlaceholder(borderRadius: AppRadius.md),
                errorWidget: (_, _, _) =>
                    ThumbnailErrorPlaceholder(label: title),
              ),
            ),
          ),
        );
      },
    );

    final world = AppWorldTokens.colorsOf(context);
    final titleTextStyle = TextStyle(
      color: isInside
          ? world.textPrimary
          : world.textPrimary.withValues(alpha: 0.88),
      fontSize: isDesktop ? 15 : 12.5,
      fontWeight: isInside ? FontWeight.w600 : FontWeight.w500,
      letterSpacing: -0.1,
      height: 1.25,
      shadows: isInside
          ? [
              const Shadow(
                color: Colors.black87,
                blurRadius: 6,
                offset: Offset(0, 1),
              ),
            ]
          : null,
    );

    final hasDate = releaseDate != null && releaseDate!.trim().isNotEmpty;
    final dateTextStyle = TextStyle(
      color: world.textPrimary.withValues(alpha: isInside ? 0.78 : 0.55),
      fontSize: isDesktop ? 12.5 : 10.5,
      fontWeight: FontWeight.w500,
      letterSpacing: 0.2,
      height: 1.2,
      shadows: isInside
          ? [
              const Shadow(
                color: Colors.black87,
                blurRadius: 6,
                offset: Offset(0, 1),
              ),
            ]
          : null,
    );

    final cardContent = RepaintBoundary(
      child: CardsWrapper(
        onTap: onTap,
        focusNode: focusNode,
        scaleFactor: 1.05,
        child: SizedBox(
          width: cardWidth,
          child: isInside
              ? _buildInsideMode(
                  context, imageWidget, titleTextStyle, dateTextStyle, hasDate)
              : _buildBelowMode(
                  imageWidget, titleTextStyle, dateTextStyle, hasDate),
        ),
      ),
    );

    if (rankIndex != null && rankIndex! > 0) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Padding(
            padding: const EdgeInsets.only(right: 6.0, bottom: 18.0),
            child: Text(
              '$rankIndex',
              style: TextStyle(
                fontSize: isDesktop ? 88 : 58,
                fontWeight: FontWeight.w900,
                letterSpacing: -5.0,
                height: 0.85,
                foreground: Paint()
                  ..style = PaintingStyle.stroke
                  ..strokeWidth = isDesktop ? 2.8 : 2.0
                  ..color = Colors.white.withValues(alpha: 0.85),
                shadows: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.85),
                    blurRadius: 10,
                    offset: const Offset(2, 2),
                  ),
                ],
              ),
            ),
          ),
          cardContent,
        ],
      );
    }

    return cardContent;
  }

  Widget _buildBelowMode(
    Widget imageWidget,
    TextStyle titleTextStyle,
    TextStyle dateTextStyle,
    bool hasDate,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: imageWidget),
        const SizedBox(height: 8),
        Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: titleTextStyle,
        ),
        if (hasDate) ...[
          const SizedBox(height: 2),
          Text(
            formatReleaseDate(releaseDate!),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: dateTextStyle,
          ),
        ],
        const SizedBox(height: 2),
      ],
    );
  }

  Widget _buildInsideMode(
    BuildContext context,
    Widget imageWidget,
    TextStyle titleTextStyle,
    TextStyle dateTextStyle,
    bool hasDate,
  ) {
    return Stack(
      children: [
        Positioned.fill(child: imageWidget),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: Container(
            decoration: BoxDecoration(
              borderRadius: const BorderRadius.only(
                bottomLeft: Radius.circular(AppRadius.md),
                bottomRight: Radius.circular(AppRadius.md),
              ),
              gradient: AppWorldTokens.colorsOf(context).artworkScrim,
            ),
            padding: const EdgeInsets.fromLTRB(10, 28, 10, 10),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: titleTextStyle,
                ),
                if (hasDate) ...[
                  const SizedBox(height: 2),
                  Text(
                    formatReleaseDate(releaseDate!),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: dateTextStyle,
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

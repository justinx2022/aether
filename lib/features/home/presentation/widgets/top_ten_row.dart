import 'package:flutter/material.dart';

import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../core/utils/layout_constants.dart';
import '../../../../core/utils/responsive_breakpoints.dart';
import '../../../../shared/widgets/multimedia_card.dart';
import '../../../../shared/widgets/section_header.dart';

/// The ranked row: the first ten titles of a list the provider already ranks
/// (its Trending category), each with a large outlined numeral beside the
/// poster - the streaming home's Top 10 shelf.
///
/// The ranking is the provider's own order, nothing re-sorted or invented;
/// the title says "Trending" because that is what the list is. A list with
/// fewer than three titles is not a top ten, so it renders nothing.
class TopTenRow extends StatelessWidget {
  const TopTenRow({
    super.key,
    required this.title,
    required this.items,
    required this.onTap,
  });

  final String title;
  final List<MultimediaItem> items;
  final void Function(MultimediaItem) onTap;

  @override
  Widget build(BuildContext context) {
    final ranked = items.take(10).toList();
    if (ranked.length < 3) return const SizedBox.shrink();

    final isDesktop = context.isDesktop;
    final horizontal = isDesktop
        ? LayoutConstants.dashboardContentPadding
        : LayoutConstants.spacingMd;
    // MultimediaCard's own poster width for this form factor, and its 2:3
    // poster plus the line of title under it.
    final cardWidth = isDesktop ? 190.0 : 116.0;
    final listHeight = cardWidth * 3 / 2 + 38;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
            horizontal,
            LayoutConstants.spacingLg,
            horizontal,
            LayoutConstants.spacingSm,
          ),
          child: SectionHeader(title: title, compact: !isDesktop),
        ),
        SizedBox(
          height: listHeight,
          child: ListView.separated(
            clipBehavior: Clip.none,
            scrollDirection: Axis.horizontal,
            padding: EdgeInsets.symmetric(horizontal: horizontal),
            itemCount: ranked.length,
            separatorBuilder: (_, _) => SizedBox(width: isDesktop ? 14 : 8),
            itemBuilder: (context, index) {
              final item = ranked[index];
              return MultimediaCard(
                imageUrl: item.posterImageUrl,
                title: item.title,
                releaseDate: item.releaseDate,
                heroTag: 'top10_${item.id}_${item.title.hashCode}_$index',
                rankIndex: index + 1,
                onTap: () => onTap(item),
              );
            },
          ),
        ),
      ],
    );
  }
}

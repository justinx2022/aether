/// The text the side panel puts in front of the viewer.
///
/// Pure functions over data the app already has, kept out of the widgets so the
/// awkward half — what a plugin's source string actually looks like — is
/// testable without a tree.
library;

import '../../../../../core/domain/entity/multimedia_item.dart';
import '../../../../../core/utils/stream_quality_sorter.dart';
import '../../../../../l10n/generated/app_localizations.dart';
import '../../../domain/source_row_status.dart';

/// The word a source row shows for what the reachability check found. Shared
/// by the startup screen's list and the Sources tab, which render it
/// differently but must never name it differently.
String sourceReachabilityLabel(
  AppLocalizations l10n,
  SourceReachability reachability,
) => switch (reachability) {
  SourceReachability.checking => l10n.playerSourceChecking,
  SourceReachability.reachable => l10n.playerSourceReachable,
  SourceReachability.unseekable => l10n.playerSourceCannotSeek,
  // "Unknown", not "unreachable": the check got no answer, which a slow host
  // or one that refuses test requests gives too, and such a link can still
  // play. The word claims no more than the check knows.
  SourceReachability.unreachable => l10n.unknown,
  SourceReachability.notVideo => l10n.playerSourceNotVideo,
  SourceReachability.notChecked => l10n.playerSourceNotChecked,
};

/// The word a source row shows for how playing it went, or null for a source
/// nobody has opened, which has nothing to say about it.
String? sourcePlayStateLabel(AppLocalizations l10n, SourcePlayState state) =>
    switch (state) {
      SourcePlayState.untried => null,
      SourcePlayState.opening => l10n.playerSourceOpening,
      SourcePlayState.playing => l10n.playing,
      SourcePlayState.failed => l10n.playerSourceUnplayable,
    };

/// What a source row can say about itself.
///
/// Everything but [title] is optional because a plugin owes us nothing: some
/// return `1080p`, some return four lines of release-group noise, and some
/// return the word `Server 2`.
class SourceFacts {
  const SourceFacts({
    required this.title,
    this.quality,
    this.size,
    this.seeders,
  });

  /// The source label with the facts below lifted out of it, so a row does not
  /// print `2.1 GB` twice.
  final String title;

  /// `1080p`, `4K` … or null where the label carries no resolution at all.
  /// [qualityBadgeLabel]'s `Auto` is not a quality and is dropped here.
  final String? quality;

  /// Human-readable size, normalised to one decimal and an upper-case unit.
  final String? size;

  final int? seeders;
}

/// Anything that looks like a file size in a source label. Torrent indexers
/// write `2.1 GB`, `2,1GiB` and `700 mb` interchangeably.
final RegExp _sizeExpression = RegExp(
  r'(\d+(?:[.,]\d+)?)\s*(?:([KMGT])i?B)\b',
  caseSensitive: false,
);

/// Seeder counts, in the three shapes the indexers actually use: the person
/// emoji Torrentio prefers, a spelled-out word, or an `S:` prefix. Deliberately
/// not a bare `S12` — that matches season numbers.
final RegExp _seederExpression = RegExp(
  r'(?:\u{1F464}|\u{1F465}|\u{1F331})\s*(\d+)'
  r'|(\d+)\s*seed(?:er)?s?\b'
  r'|\bseed(?:er)?s?\s*[:=]?\s*(\d+)'
  r'|\bS\s*[:=]\s*(\d+)',
  caseSensitive: false,
  unicode: true,
);

/// Reads what a row can show out of [stream]'s label.
SourceFacts sourceFactsOf(StreamResult stream) {
  final raw = stream.source;
  final size = _sizeExpression.firstMatch(raw);
  final seeders = _seederExpression.firstMatch(raw);
  final badge = qualityBadgeLabel(stream);

  var title = raw;
  // Longest match first: removing the earlier one shifts the later one's
  // offsets, and these two overlap often enough on a torrent label to matter.
  for (final match in <RegExpMatch?>[
    size,
    seeders,
  ].nonNulls.toList()..sort((a, b) => b.start.compareTo(a.start))) {
    title = title.replaceRange(match.start, match.end, ' ');
  }

  return SourceFacts(
    title: _tidy(title).isEmpty ? _tidy(raw) : _tidy(title),
    quality: badge == 'Auto' ? null : badge,
    size: size == null ? null : _formatSize(size),
    seeders: seeders == null ? null : _firstGroup(seeders),
  );
}

int? _firstGroup(RegExpMatch match) {
  for (var i = 1; i <= match.groupCount; i++) {
    final value = match.group(i);
    if (value != null) return int.tryParse(value);
  }
  return null;
}

String _formatSize(RegExpMatch match) {
  final value = double.tryParse(match.group(1)!.replaceAll(',', '.'));
  final unit = '${match.group(2)!.toUpperCase()}B';
  if (value == null) return '${match.group(1)}$unit';
  // Whole numbers keep no decimal: `2 GB`, not `2.0 GB`.
  final rounded = value >= 100 || value == value.roundToDouble()
      ? value.round().toString()
      : value.toStringAsFixed(1);
  return '$rounded $unit';
}

/// Collapses the wreckage left by lifting facts out of a label: newlines,
/// double spaces, and separators that now separate nothing.
String _tidy(String value) {
  return value
      .replaceAll(RegExp(r'\s+'), ' ')
      .replaceAll(RegExp(r'(\s*[·•|/-]\s*){2,}'), ' · ')
      .replaceAll(RegExp(r'^(\s*[·•|/-]\s*)+'), '')
      .replaceAll(RegExp(r'(\s*[·•|/-]\s*)+$'), '')
      .trim();
}

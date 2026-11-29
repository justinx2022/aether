import 'package:flutter/material.dart';

/// "S2 E3 - Name" / "Episode 3 - Name" / "Season 2 Episode 3" / "Episode 3".
String episodeLine({
  required int season,
  required int episode,
  required String name,
  String separator = ' - ',
}) {
  if (name.isNotEmpty) {
    return season > 0
        ? 'S$season E$episode$separator$name'
        : 'Episode $episode$separator$name';
  }
  return season > 0 ? 'Season $season Episode $episode' : 'Episode $episode';
}

/// Shown over the still-visible picture while a different source loads.
class PlayerSwitchingPill extends StatelessWidget {
  const PlayerSwitchingPill({super.key, required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: BoxDecoration(
          color: Colors.black54,
          borderRadius: BorderRadius.circular(24),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: Colors.white,
              ),
            ),
            const SizedBox(width: 10),
            Text(
              label,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 13,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A floating pill: Skip Intro / Outro / Recap, or Unlock.
class PlayerFloatingPill extends StatelessWidget {
  const PlayerFloatingPill({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.large = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  /// The lock screen's unlock prompt is bigger than the skip chip.
  final bool large;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(large ? 30 : 24);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: radius,
        onTap: onTap,
        child: Container(
          padding: EdgeInsets.symmetric(
            horizontal: large ? 24 : 18,
            vertical: large ? 14 : 10,
          ),
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: large ? 0.9 : 0.85),
            borderRadius: radius,
            border: Border.all(
              color: Colors.white.withValues(alpha: large ? 0.3 : 0.35),
              width: large ? 1.5 : 1.2,
            ),
            boxShadow: const [
              BoxShadow(
                color: Colors.black54,
                blurRadius: 14,
                offset: Offset(0, 4),
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, color: Colors.white, size: large ? 22 : 20),
              SizedBox(width: large ? 10 : 8),
              Text(
                label,
                style: TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w600,
                  fontSize: large ? 14 : 13,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The minimal HUD inside a picture-in-picture window.
class PlayerPipHud extends StatelessWidget {
  const PlayerPipHud({
    super.key,
    required this.playing,
    required this.onTogglePlay,
    required this.onExitPip,
    required this.onClose,
    required this.exitPipLabel,
    required this.closeLabel,
  });

  final String exitPipLabel;
  final String closeLabel;
  final bool playing;
  final VoidCallback onTogglePlay;
  final VoidCallback onExitPip;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Center(
          child: IconButton(
            iconSize: 44,
            icon: Icon(
              playing
                  ? Icons.pause_circle_filled_rounded
                  : Icons.play_circle_fill_rounded,
              color: Colors.white.withValues(alpha: 0.85),
            ),
            onPressed: onTogglePlay,
          ),
        ),
        Positioned(
          top: 8,
          right: 8,
          child: Container(
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.7),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: Colors.white24, width: 0.5),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  icon: const Icon(
                    Icons.open_in_full_rounded,
                    color: Colors.white,
                    size: 16,
                  ),
                  tooltip: exitPipLabel,
                  onPressed: onExitPip,
                ),
                IconButton(
                  icon: const Icon(
                    Icons.close_rounded,
                    color: Colors.white,
                    size: 16,
                  ),
                  tooltip: closeLabel,
                  onPressed: onClose,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// Two-or-more-way pill switcher used at the top of the player's sheets.
class PlayerSegmentedTabs extends StatelessWidget {
  const PlayerSegmentedTabs({
    super.key,
    required this.labels,
    required this.selected,
    required this.onSelected,
    required this.background,
    required this.activeColor,
  });

  final List<String> labels;
  final int selected;
  final ValueChanged<int> onSelected;
  final Color background;
  final Color activeColor;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
      child: Container(
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(
          color: background,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          children: [
            for (final (i, label) in labels.indexed) ...[
              if (i > 0) const SizedBox(width: 4),
              Expanded(
                child: InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () => onSelected(i),
                  child: Container(
                    // 48 dp: the sheet is the one place a thumb has to hit
                    // a narrow target one-handed.
                    constraints: const BoxConstraints(minHeight: 48),
                    decoration: BoxDecoration(
                      color: i == selected ? activeColor : Colors.transparent,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      label,
                      style: TextStyle(
                        color: i == selected ? Colors.white : Colors.white70,
                        fontWeight:
                            i == selected ? FontWeight.w700 : FontWeight.w500,
                        fontSize: 13,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

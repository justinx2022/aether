/// Choosing the display mode a television should switch to for a video.
///
/// Films are 23.976 or 24 frames a second; a television left at 60 Hz shows
/// them with uneven frame times (3:2 pulldown), which reads as judder on every
/// slow pan. Matching the panel's refresh rate to the video - what the TV's
/// own apps do - removes it. Pure, so it can be tested without a display.
library;

/// One mode a display offers.
class DisplayModeOption {
  const DisplayModeOption({
    required this.id,
    required this.width,
    required this.height,
    required this.refreshRate,
  });

  final int id;
  final int width;
  final int height;
  final double refreshRate;
}

/// The mode to switch to for a video at [fps], keeping [current]'s resolution,
/// or null when nothing better than [current] exists.
///
/// A mode fits when its refresh rate is a whole multiple of the frame rate
/// (within 1%: 23.976 fits 24, 29.97 fits 60). Among fitting modes the lowest
/// multiple wins - 24 Hz over 48 or 120 for a film - since that is the
/// cadence the panel's own motion handling is tuned for.
DisplayModeOption? pickDisplayModeFor({
  required double fps,
  required DisplayModeOption current,
  required List<DisplayModeOption> modes,
}) {
  if (!fps.isFinite || fps < 10 || fps > 121) return null;
  double? multipleOf(double rate) {
    final k = rate / fps;
    final whole = k.roundToDouble();
    if (whole < 1) return null;
    return (k - whole).abs() <= 0.01 * whole ? whole : null;
  }

  // Already a whole multiple (24 at 24 Hz, 29.97 or 59.94 at 60 Hz): frames
  // land evenly, so a switch would cost the panel's resync blank for nothing.
  if (multipleOf(current.refreshRate) != null) return null;
  DisplayModeOption? best;
  double? bestMultiple;
  for (final m in modes) {
    if (m.width != current.width || m.height != current.height) continue;
    final k = multipleOf(m.refreshRate);
    if (k == null) continue;
    if (bestMultiple == null || k < bestMultiple) {
      best = m;
      bestMultiple = k;
    }
  }
  if (best == null || best.id == current.id) return null;
  return best;
}

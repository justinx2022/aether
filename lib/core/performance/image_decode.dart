import 'dart:math' as math;

import 'package:flutter/widgets.dart';

/// The largest edge, in pixels, the app ever decodes an image to.
///
/// A 1080p television needs nothing wider; decoding a 3840 px backdrop at full
/// size costs four times the memory and decode time for no visible gain.
const int kMaxDecodePx = 1920;

/// Pixels to decode an image to that is drawn [logical] dp along one edge.
///
/// Images handed to Flutter without a decode size are decoded at their full
/// resolution, whatever size they are drawn at. On a television box that is
/// most of the memory pressure and decode jank while scrolling a row.
int decodePx(BuildContext context, double logical) {
  final px = (logical * MediaQuery.devicePixelRatioOf(context)).round();
  return math.max(1, math.min(px, kMaxDecodePx));
}

/// Decode width for an image that spans the screen's width.
int screenDecodeWidth(BuildContext context) =>
    decodePx(context, MediaQuery.sizeOf(context).width);

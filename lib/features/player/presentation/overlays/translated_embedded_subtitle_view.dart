/// A track inside the video, translated: the line mpv has on screen, drawn by
/// Aether in the viewer's language in place of media_kit's own view of it.
///
/// mpv hands over only the line that is on screen, so there is nothing to
/// translate ahead: each line is asked for as it appears, shown as it is for
/// the moment that takes, and replaced the moment its translation lands. A
/// line said again is already translated.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';

import '../../../settings/presentation/player_settings_provider.dart';
import '../../domain/subtitle_cues.dart';
import '../subtitle_auto_translate.dart';
import 'side_car_subtitle_view.dart';

class TranslatedEmbeddedSubtitleView extends StatefulWidget {
  const TranslatedEmbeddedSubtitleView({
    required this.player,
    required this.autoTranslate,
    required this.settings,
    this.bottomInset = 0,
    super.key,
  });

  final Player player;
  final SubtitleAutoTranslate autoTranslate;
  final PlayerSettings settings;
  final double bottomInset;

  @override
  State<TranslatedEmbeddedSubtitleView> createState() =>
      _TranslatedEmbeddedSubtitleViewState();
}

class _TranslatedEmbeddedSubtitleViewState
    extends State<TranslatedEmbeddedSubtitleView> {
  StreamSubscription<List<String>>? _lines;
  String _text = '';

  @override
  void initState() {
    super.initState();
    _listen();
    widget.autoTranslate.addListener(_rebuild);
  }

  @override
  void didUpdateWidget(TranslatedEmbeddedSubtitleView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.player != widget.player) _listen();
    if (oldWidget.autoTranslate != widget.autoTranslate) {
      oldWidget.autoTranslate.removeListener(_rebuild);
      widget.autoTranslate.addListener(_rebuild);
    }
  }

  @override
  void dispose() {
    unawaited(_lines?.cancel());
    widget.autoTranslate.removeListener(_rebuild);
    super.dispose();
  }

  void _listen() {
    unawaited(_lines?.cancel());
    _text = _primary(widget.player.state.subtitle);
    _lines = widget.player.stream.subtitle.listen((lines) {
      final text = _primary(lines);
      if (text != _text && mounted) setState(() => _text = text);
    });
  }

  static String _primary(List<String> lines) =>
      lines.isEmpty ? '' : lines.first.trim();

  void _rebuild() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    if (_text.isEmpty) return const SizedBox.shrink();
    final line = widget.autoTranslate.embeddedLine(_text);
    return SubtitleLines(
      cues: [
        // Untimed: it is on screen for exactly as long as mpv says it is.
        SubtitleCue(
          start: Duration.zero,
          end: Duration.zero,
          spans: [SubtitleSpan(line)],
        ),
      ],
      settings: widget.settings,
      bottomInset: widget.bottomInset,
    );
  }
}

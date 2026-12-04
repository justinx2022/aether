/// Auto-translate's language list, opened from the subtitles sheet: Off, then
/// every language subtitles can be translated into, the viewer's own first.
///
/// Says up front where the lines go to be translated - on this device or to
/// Google Translate - because that is the viewer's business before they pick,
/// not after.
library;

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../../l10n/generated/app_localizations.dart';
import '../../domain/subtitle_translation.dart';
import '../../domain/track_language.dart';
import '../overlays/panel/player_panel_metrics.dart';
import '../overlays/panel/player_panel_row.dart';
import '../subtitle_auto_translate.dart';
import '../widgets/hotstar_player_style.dart';
import '../widgets/player_sheet_header.dart';

/// What auto-translate is doing, for the subtitles sheet's row: null while it
/// is off or simply working, else the one thing the viewer should know.
String? subtitleTranslateStatus(
  SubtitleAutoTranslate autoTranslate,
  AppLocalizations l10n,
) {
  if (autoTranslate.target == null) return null;
  if (!autoTranslate.hasTrack) return l10n.subtitleTranslateNeedsTrack;
  final translation = autoTranslate.translation;
  return switch (translation.status) {
    SubtitleTranslationStatus.off => null,
    SubtitleTranslationStatus.preparing => l10n.subtitleTranslatePreparing,
    SubtitleTranslationStatus.active =>
      translation.translatesOnline
          ? l10n.subtitleTranslatingOnline
          : l10n.subtitleTranslatingOnDevice,
    SubtitleTranslationStatus.failed => switch (translation.failure) {
      SubtitleTranslationFailure.unsupportedPlatform =>
        l10n.subtitleTranslateErrorDevice,
      SubtitleTranslationFailure.unsupportedLanguage =>
        l10n.subtitleTranslateErrorLanguage,
      SubtitleTranslationFailure.unknownSourceLanguage =>
        l10n.subtitleTranslateErrorUnknownSource,
      SubtitleTranslationFailure.offline => l10n.subtitleTranslateErrorOffline,
      SubtitleTranslationFailure.rateLimited => l10n.subtitleTranslateErrorBusy,
      SubtitleTranslationFailure.failed ||
      null => l10n.subtitleTranslateErrorFailed,
    },
  };
}

/// Opens the language list over the player.
Future<void> showSubtitleTranslateSheet({
  required BuildContext context,
  required SubtitleAutoTranslate autoTranslate,
  required bool isTv,
  required bool embeddedOn,
  Iterable<String?> preferred = const [],
}) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  backgroundColor: HotstarPlayerStyle.panelElevated,
  shape: const RoundedRectangleBorder(
    borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
  ),
  builder: (context) => SubtitleTranslateSheet(
    autoTranslate: autoTranslate,
    isTv: isTv,
    embeddedOn: embeddedOn,
    preferred: preferred,
  ),
);

class SubtitleTranslateSheet extends StatelessWidget {
  const SubtitleTranslateSheet({
    required this.autoTranslate,
    required this.isTv,
    required this.embeddedOn,
    this.preferred = const [],
    super.key,
  });

  final SubtitleAutoTranslate autoTranslate;
  final bool isTv;

  /// Whether the subtitle on is a track inside the video, which is
  /// translated line by line rather than ahead.
  final bool embeddedOn;

  /// The viewer's own languages - the app's and their subtitle preference -
  /// listed first.
  final Iterable<String?> preferred;

  static bool get _onDeviceFirst =>
      !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final targets = subtitleTranslationTargets(first: preferred);
    return PlayerPanelMetricsScope(
      metrics: PlayerPanelMetrics.forTv(isTv),
      child: SafeArea(
        child: ListenableBuilder(
          listenable: autoTranslate,
          builder: (context, _) {
            final current = autoTranslate.target;
            return ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * 0.72,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  PlayerSheetHeader(
                    title: l10n.subtitleTranslateTo,
                    isTv: isTv,
                  ),
                  _Note(
                    text: _onDeviceFirst
                        ? l10n.subtitleTranslateOnDeviceNote
                        : l10n.subtitleTranslateOnlineNote,
                  ),
                  if (embeddedOn) _Note(text: l10n.subtitleTranslateEmbeddedNote),
                  Flexible(
                    child: ListView(
                      shrinkWrap: true,
                      padding: const EdgeInsets.only(bottom: 12),
                      children: [
                        PanelRow(
                          label: l10n.off,
                          icon: Icons.translate_rounded,
                          selected: current == null,
                          autofocus: current == null,
                          onTap: () {
                            autoTranslate.choose(null);
                            Navigator.of(context).pop();
                          },
                        ),
                        for (final code in targets)
                          PanelRow(
                            label: languageNameForCode(code)!,
                            selected: current == code,
                            autofocus: current == code,
                            onTap: () {
                              autoTranslate.choose(code);
                              Navigator.of(context).pop();
                            },
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

class _Note extends StatelessWidget {
  const _Note({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
    child: Text(
      text,
      style: const TextStyle(
        color: HotstarPlayerStyle.secondaryText,
        fontSize: 13,
        height: 1.35,
      ),
    ),
  );
}

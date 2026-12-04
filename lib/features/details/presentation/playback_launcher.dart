import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/router/app_router.dart';
import '../../../core/services/external_player_service.dart';
import '../../../core/extensions/extension_manager.dart';
import '../../../core/extensions/base_provider.dart';
import '../../settings/presentation/player_settings_provider.dart';

import 'package:collection/collection.dart';

import 'details_controller.dart';
import '../../../core/services/download_service.dart';
import '../../../shared/widgets/loading_dialog.dart';
import '../../../core/utils/app_utils.dart';
import '../../../core/services/stream_prewarmer.dart';
import '../../../core/profile/profile_service.dart';
import '../../../shared/widgets/maturity_rating.dart';

import 'package:aether/l10n/generated/app_localizations.dart';

import '../../../core/services/notification_service.dart';
import '../../../core/logger/app_logger.dart';
import '../../player/domain/launch_gate.dart';
import 'package:go_router/go_router.dart';

part 'playback_launcher.g.dart';

@Riverpod(keepAlive: true)
PlaybackLauncher playbackLauncher(Ref ref) {
  return PlaybackLauncher(ref);
}

class PlaybackLauncher {
  final Ref _ref;

  PlaybackLauncher(this._ref);

  /// Shared by every launcher instance: the provider may hand out a new one
  /// per read, and the double launch it prevents spans two reads.
  static final LaunchGate _gate = LaunchGate();

  bool _playerOnTop(BuildContext context) {
    try {
      return playerRouteIsOnTop(GoRouter.of(context));
    } catch (_) {
      return false;
    }
  }

  /// Claims the launch slot, or says why not in the log.
  bool _beginLaunch(BuildContext context, String url) {
    if (_gate.tryBegin(playerOnTop: _playerOnTop(context))) return true;
    talker.info(
      '[perf] launch · ignored repeat key=${StreamPrewarmer.fingerprint(url)}',
    );
    return false;
  }

  Future<void> play(
    BuildContext context,
    String url, {
    required MultimediaItem baseItem,
    MultimediaItem? detailedItem,
    Episode? episode,
  }) async {
    // Maturity gate first: refuse before any resolution work so a blocked
    // title costs no network round trips.
    if (!_beginLaunch(context, url)) return;
    try {
      await _play(
        context,
        url,
        baseItem: baseItem,
        detailedItem: detailedItem,
        episode: episode,
      );
    } finally {
      _gate.end();
    }
  }

  Future<void> _play(
    BuildContext context,
    String url, {
    required MultimediaItem baseItem,
    MultimediaItem? detailedItem,
    Episode? episode,
  }) async {
    final itemToGate = detailedItem ?? baseItem;
    if (!await _gateMaturity(context, itemToGate)) return;

    final settings = await _ref.read(playerSettingsProvider.future);
    if (!context.mounted) return;

    // Smart Intercept: Check if this item/episode is downloaded
    final itemToCheck = detailedItem ?? baseItem;
    final resolvedEpisode =
        episode ?? itemToCheck.episodes?.firstWhereOrNull((e) => e.url == url);
    final downloadService = _ref.read(downloadServiceProvider);
    final localFile = await downloadService.getDownloadedFile(
      itemToCheck,
      episode: resolvedEpisode,
    );
    if (!context.mounted) return;

    final String finalUrl = AppUtils.normalizeUrl(localFile?.path ?? url);

    if (settings.preferredPlayer != null) {
      if (baseItem.url.isNotEmpty) {
        _ref
            .read(detailsControllerProvider(baseItem.url).notifier)
            .setLaunching(true);
      }
      await _launchExternal(
        context,
        finalUrl,
        detailedItem ?? baseItem,
        settings.preferredPlayer!,
      ).whenComplete(() {
        if (baseItem.url.isNotEmpty) {
          _ref
              .read(detailsControllerProvider(baseItem.url).notifier)
              .setLaunching(false);
        }
      });
    } else if (settings.chooseSourceBeforePlaying) {
      _gate.end();
      await _chooseThenOpen(
        context,
        detailedItem ?? baseItem,
        finalUrl,
        episode: resolvedEpisode,
      );
    } else {
      final prewarmed = StreamPrewarmer.instance.getPrewarmed(finalUrl);
      talker.info(
        '[perf] launch · key=${StreamPrewarmer.fingerprint(finalUrl)} '
        'prewarmed=${prewarmed?.streams.length ?? 0} '
        'in-flight=${StreamPrewarmer.instance.isInFlight(finalUrl)}',
      );
      // The push future completes when the player closes; the slot is only
      // needed until the route is on top, which the gate checks itself.
      _gate.end();
      await _openInternal(
        context,
        detailedItem ?? baseItem,
        finalUrl,
        episode: resolvedEpisode,
        preloadedStreams: prewarmed?.streams ?? const <StreamResult>[],
      );
    }
  }

  /// Resolves [url], lets the viewer pick the source, and opens the player
  /// with that source first and the rest behind it as failover.
  ///
  /// The lookup goes through the prewarmer, so one the details screen already
  /// made is reused instead of repeated.
  Future<void> _chooseThenOpen(
    BuildContext context,
    MultimediaItem item,
    String url, {
    Episode? episode,
  }) async {
    var cancelled = false;
    var dialogOpen = true;
    unawaited(
      LoadingDialog.show(
        context,
        message: AppLocalizations.of(context)!.resolving,
        onCancel: () {
          cancelled = true;
          dialogOpen = false;
        },
      ),
    );
    var streams = StreamPrewarmer.instance.getPrewarmed(url)?.streams;
    if (streams == null) {
      await StreamPrewarmer.instance.prewarm(
        item: item,
        targetUrl: url,
        read: _ref.read,
        episode: episode,
      );
      streams = StreamPrewarmer.instance.getPrewarmed(url)?.streams;
    }
    if (!context.mounted) return;
    if (dialogOpen) {
      Navigator.of(context).pop();
      dialogOpen = false;
    }
    if (cancelled) return;
    talker.info(
      '[perf] launch · choose key=${StreamPrewarmer.fingerprint(url)} '
      'sources=${streams?.length ?? 0}',
    );
    final list = streams ?? const <StreamResult>[];
    if (list.length <= 1) {
      // Nothing to choose between: open as usual (the player resolves again
      // if the lookup came back empty, and says so if it still is).
      await _openInternal(context, item, url, episode: episode, preloadedStreams: list);
      return;
    }
    final picked = await showModalBottomSheet<StreamResult>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.6,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.all(16.0),
                child: Text(
                  'Choose a source',
                  style: Theme.of(ctx).textTheme.titleMedium
                      ?.copyWith(fontWeight: FontWeight.bold),
                ),
              ),
              const Divider(height: 1),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: list.length,
                  itemBuilder: (_, index) {
                    final stream = list[index];
                    final label = stream.source != 'Auto'
                        ? stream.source
                        : 'Source ${index + 1}';
                    final host = Uri.tryParse(stream.url)?.host ?? '';
                    return ListTile(
                      autofocus: index == 0,
                      leading: const Icon(Icons.play_circle_outline),
                      title: Text(label),
                      subtitle: host.isNotEmpty ? Text(host) : null,
                      onTap: () => Navigator.pop(ctx, stream),
                    );
                  },
                ),
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
    if (picked == null || !context.mounted) return;
    await _openInternal(
      context,
      item,
      url,
      episode: episode,
      preloadedStreams: [picked, ...list.where((s) => !identical(s, picked))],
    );
  }

  /// Opens an already-resolved link in whichever player the user chose.
  ///
  /// [play] is for a URL that still has to go through a provider; this is for
  /// the source sheets, which have done that themselves. [streams] is the
  /// picker's list with the tapped row first: an external player only ever
  /// receives that first entry, the internal one keeps the rest as failover
  /// candidates. Callers with nothing resolved — a livestream whose item URL
  /// is the link — pass an empty list and a playable [videoUrl].
  Future<void> playResolved(
    BuildContext context, {
    required MultimediaItem item,
    required String videoUrl,
    Episode? episode,
    List<StreamResult> streams = const <StreamResult>[],
  }) async {
    // Read through the snapshot when the provider is already warm. Callers pop
    // themselves before handing over, and an await here would resume against a
    // context on its way out.
    final PlayerSettings settings =
        _ref.read(playerSettingsProvider).value ??
        await _ref.read(playerSettingsProvider.future);
    if (!context.mounted) return;

    // Same maturity gate as [play]: source sheets resolved their own streams,
    // so this is the last funnel a blocked title passes through.
    if (!await _gateMaturity(context, item)) return;
    if (!context.mounted) return;

    final playerId = settings.preferredPlayer;
    if (playerId == null) {
      await _openInternal(
        context,
        item,
        videoUrl,
        episode: episode,
        preloadedStreams: streams,
      );
      return;
    }

    await _launchStream(
      context,
      streams.isEmpty
          ? StreamResult(url: videoUrl, source: 'Direct')
          : streams.first,
      item,
      videoUrl,
      playerId,
      episode: episode,
      preloadedStreams: streams,
    );
  }

  /// Maturity gate: refuses playback of a title whose certification sits
  /// above the active profile's allowed rating.
  ///
  /// Returns true when playback may proceed. A blocked profile with a PIN
  /// can still unlock the title — the PIN is the same one that guards the
  /// profile itself.
  Future<bool> _gateMaturity(BuildContext context, MultimediaItem item) async {
    final profile = _ref.read(profileControllerProvider).activeProfile;
    final allowed = profile?.maturityRating ?? '18+';
    final cert = item.contentRating;
    if (!exceedsMaturityRating(cert, allowed)) return true;
    if (!context.mounted) return false;

    final tier = maturityTier(cert);
    var unlocked = false;

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => _MaturityGateDialog(
        heading: 'Rated $tier',
        body:
            '${maturityDescription(cert)}\n\n"${item.title}" is above this '
            "profile's $allowed limit.",
        hasPin: profile?.hasPin == true,
        verifyPin: (pin) => profile!.verifyPin(pin),
        onUnlocked: () => unlocked = true,
      ),
    );
    return unlocked;
  }

  /// Hands [videoUrl] to the built-in player.
  ///
  /// Every fallback in this class ends here, so a stream list resolved once is
  /// not thrown away when the external hand-off is the thing that failed.
  Future<void> _openInternal(
    BuildContext context,
    MultimediaItem item,
    String videoUrl, {
    Episode? episode,
    List<StreamResult> preloadedStreams = const <StreamResult>[],
  }) {
    return PlayerRoute(
      $extra: PlayerRouteExtra(
        item: item,
        videoUrl: videoUrl,
        episode: episode,
        preloadedStreams: preloadedStreams.isEmpty ? null : preloadedStreams,
      ),
    ).push<void>(context);
  }

  Future<void> _launchExternal(
    BuildContext context,
    String episodeDataUrl,
    MultimediaItem item,
    String playerId,
  ) async {
    // If it's a local file, we can skip stream resolution
    if (AppUtils.isLocalFile(episodeDataUrl)) {
      final stream = StreamResult(url: episodeDataUrl, source: 'Local');
      await _launchStream(context, stream, item, episodeDataUrl, playerId);
      return;
    }

    bool isCanceled = false;
    bool isSkipped = false;
    bool dialogDismissed = false;
    unawaited(
      LoadingDialog.show(
        context,
        message: AppLocalizations.of(context)!.resolving,
        onCancel: () {
          isCanceled = true;
          dialogDismissed = true;
        },
        onSkip: () {
          isSkipped = true;
          dialogDismissed = true;
          unawaited(_openInternal(context, item, episodeDataUrl));
        },
      ),
    );

    try {
      final manager = _ref.read(extensionManagerProvider.notifier);
      AetherProvider? provider;
      if (item.provider != null) {
        try {
          final val = item.provider!;
          provider = manager.getAllProviders().firstWhere(
            (p) => p.packageName == val || p.name == val,
          );
        } catch (e) {
          if (kDebugMode) debugPrint('PlaybackLauncher.launch: $e');
        }
      }
      provider ??= _ref.read(activeProviderProvider);
      if (provider == null) throw Exception('No active provider');

      final streams = await provider.loadStreams(episodeDataUrl);
      if (isCanceled || isSkipped || !context.mounted) return;

      if (!dialogDismissed) {
        Navigator.of(context).pop(); // Dismiss loading dialog
        dialogDismissed = true;
      }

      if (streams.isEmpty) {
        final playerName =
            ExternalPlayerService.instance
                .getPlayerById(playerId)
                ?.displayName ??
            playerId;
        _ref
            .read(notificationServiceProvider)
            .showError(
              AppLocalizations.of(context)!.playerNotDetected(playerName),
              title: playerName,
              icon: Icons.play_circle_outline_rounded,
            );
        unawaited(_openInternal(context, item, episodeDataUrl));
        return;
      }

      if (streams.length == 1) {
        await _launchStream(
          context,
          streams.first,
          item,
          episodeDataUrl,
          playerId,
        );
      } else {
        if (item.url.isNotEmpty) {
          _ref
              .read(detailsControllerProvider(item.url).notifier)
              .setLaunching(false);
        }
        _showSourcePicker(context, streams, item, episodeDataUrl, playerId);
      }
    } catch (e) {
      if (!context.mounted) return;
      if (!isCanceled && !dialogDismissed) {
        Navigator.of(context).pop(); // Dismiss if still there
        dialogDismissed = true;
      }
      _ref
          .read(notificationServiceProvider)
          .showError(
            AppLocalizations.of(context)!
                .usingInternalPlayerError(e.toString()),
            title: 'Playback Fallback',
            icon: Icons.play_circle_outline_rounded,
          );
      unawaited(_openInternal(context, item, episodeDataUrl));
    }
  }

  Future<void> _launchStream(
    BuildContext context,
    StreamResult stream,
    MultimediaItem item,
    String episodeDataUrl,
    String playerId, {
    Episode? episode,
    List<StreamResult> preloadedStreams = const <StreamResult>[],
  }) async {
    final service = ExternalPlayerService.instance;
    final player = service.getPlayerById(playerId);
    final playerName = player?.displayName ?? playerId;

    // A scraped link that only answers to its Referer, User-Agent or Cookie
    // is not guaranteed to survive every hand-off: the desktop CLIs take
    // only what their flags admit, and the Android intent attaches the
    // headers as extras the receiving player may or may not honour. Say
    // what cannot be guaranteed here, before the hand-off — but warn only.
    // The setting names an external player, so that player still gets the
    // attempt; the built-in one takes over only if the launch fails.
    final dropped = player == null
        ? const <String>[]
        : service.unsupportedHeaders(player, stream.headers);
    if (dropped.isNotEmpty) {
      _ref
          .read(notificationServiceProvider)
          .showError(
            AppLocalizations.of(
              context,
            )!.externalPlayerCannotSendHeaders(playerName, dropped.join(', ')),
            title: playerName,
            icon: Icons.play_circle_outline_rounded,
          );
    }

    // Scrapers occasionally emit links padded with whitespace, and the URL
    // is the whole request the other app makes — it goes out trimmed.
    final playUrl = stream.url.trim();

    final success = await service.launch(
      playUrl,
      headers: stream.headers,
      playerId: playerId,
      title: item.title,
    );

    if (!success && context.mounted) {
      // When the warning above already explained why the hand-off is
      // suspect, a second "not detected" toast would claim a different
      // reason for the same fallback — the silent one is the honest one.
      if (dropped.isEmpty) {
        _ref
            .read(notificationServiceProvider)
            .showError(
              AppLocalizations.of(context)!.playerNotDetected(playerName),
              title: playerName,
              icon: Icons.play_circle_outline_rounded,
            );
      }
      unawaited(
        _openInternal(
          context,
          item,
          episodeDataUrl,
          episode: episode,
          preloadedStreams: preloadedStreams,
        ),
      );
    }
  }

  void _showSourcePicker(
    BuildContext context,
    List<StreamResult> streams,
    MultimediaItem item,
    String episodeDataUrl,
    String playerId,
  ) {
    final playerName =
        ExternalPlayerService.instance.getPlayerById(playerId)?.displayName ??
        playerId;

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.5,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.all(16.0),
                child: Text(
                  AppLocalizations.of(context)!
                      .selectSourceForPlayer(playerName),
                  style: Theme.of(context).textTheme.titleMedium
                      ?.copyWith(fontWeight: FontWeight.bold),
                ),
              ),
              const Divider(height: 1),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: streams.length,
                  itemBuilder: (context, index) {
                    final stream = streams[index];
                    final label = stream.source != 'Auto'
                        ? stream.source
                        : 'Source ${index + 1}';
                    final host = Uri.tryParse(stream.url)?.host ?? '';

                    return ListTile(
                      leading: const Icon(Icons.play_circle_outline),
                      title: Text(label),
                      subtitle: host.isNotEmpty ? Text(host) : null,
                      onTap: () {
                        Navigator.pop(ctx);
                        _launchStream(
                          context,
                          stream,
                          item,
                          episodeDataUrl,
                          playerId,
                        );
                      },
                    );
                  },
                ),
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }
}

/// The maturity gate, as its own widget so the PIN controller it owns dies
/// with the dialog instead of with the function that showed it — the dialog
/// is still mounted for its exit transition when the showing `await` returns.
class _MaturityGateDialog extends StatefulWidget {
  const _MaturityGateDialog({
    required this.heading,
    required this.body,
    required this.hasPin,
    required this.verifyPin,
    required this.onUnlocked,
  });

  /// "Rated $tier" — the lock row's text.
  final String heading;

  /// The certification description and the "above this profile's limit" line.
  final String body;

  /// Whether the active profile guards itself with a PIN; without one the
  /// dialog is informational only and can only be dismissed.
  final bool hasPin;

  /// Checks the entered PIN against the profile's own.
  final bool Function(String pin) verifyPin;

  /// Called when the entered PIN verifies, just before the dialog pops.
  final VoidCallback onUnlocked;

  @override
  State<_MaturityGateDialog> createState() => _MaturityGateDialogState();
}

class _MaturityGateDialogState extends State<_MaturityGateDialog> {
  final TextEditingController _pinController = TextEditingController();

  @override
  void dispose() {
    _pinController.dispose();
    super.dispose();
  }

  void _verify() {
    final l10n = AppLocalizations.of(context)!;
    if (widget.verifyPin(_pinController.text.trim())) {
      widget.onUnlocked();
      Navigator.pop(context);
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(l10n.incorrectPinTryAgain)),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return AlertDialog(
      backgroundColor: const Color(0xFF0F121C),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: const BorderSide(color: Color(0xFF1E2638), width: 1),
      ),
      title: Row(
        children: [
          const Icon(Icons.lock_rounded, color: Color(0xFFF59E0B), size: 20),
          const SizedBox(width: 10),
          Text(
            widget.heading,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 18,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            widget.body,
            style: const TextStyle(color: Colors.white70, fontSize: 14),
          ),
          if (widget.hasPin) ...[
            const SizedBox(height: 16),
            TextField(
              controller: _pinController,
              obscureText: true,
              keyboardType: TextInputType.number,
              maxLength: 4,
              autofocus: true,
              onSubmitted: (_) => _verify(),
              style: const TextStyle(
                color: Colors.white,
                letterSpacing: 8,
                fontSize: 20,
              ),
              decoration: InputDecoration(
                counterText: '',
                hintText: l10n.enterProfilePinToUnlock,
                hintStyle: const TextStyle(
                  color: Colors.white30,
                  letterSpacing: 0,
                  fontSize: 13,
                ),
                filled: true,
                fillColor: Colors.white.withValues(alpha: 0.05),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(
            l10n.cancel,
            style: const TextStyle(color: Colors.white60),
          ),
        ),
        if (widget.hasPin)
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFE50914),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            onPressed: _verify,
            child: Text(l10n.unlock, style: const TextStyle(color: Colors.white)),
          ),
      ],
    );
  }
}

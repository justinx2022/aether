import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/utils/layout_constants.dart';
import '../../../core/theme/theme_provider.dart';
import '../../../core/theme/theme_presets.dart';
import '../../../core/network/doh_service.dart';
import '../../../core/profile/profile_service.dart';
import '../../../core/profile/character_avatar_widget.dart';
import '../../../core/providers/update_provider.dart';
import '../../../core/widgets/update_dialog.dart';
import '../../../core/services/notification_service.dart';

import 'widgets/settings_widgets.dart';
import 'widgets/settings_dialogs.dart';
import 'widgets/subtitle_appearance_settings.dart';
import 'full_screen_mode_provider.dart';
import 'general_settings_provider.dart';
import 'player_settings_provider.dart';
import 'app_version_provider.dart';

import 'package:aether/l10n/generated/app_localizations.dart';

import '../../../core/providers/locale_provider.dart';
import '../../../core/router/app_router.dart';
import 'cache_provider.dart';
import '../../profile/presentation/profiles_screen.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  final String? initialCategory;
  const SettingsScreen({super.key, this.initialCategory});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  int _selectedCategory = 0;

  @override
  void initState() {
    super.initState();
    if (widget.initialCategory != null) {
      final initial = widget.initialCategory!.toLowerCase();
      if (initial.contains('appear') || initial.contains('display')) {
        _selectedCategory = 1;
      } else if (initial.contains('sub')) {
        _selectedCategory = 2;
      } else if (initial.contains('ext') || initial.contains('addon')) {
        _selectedCategory = 3;
      } else if (initial.contains('sync') || initial.contains('net')) {
        _selectedCategory = 4;
      } else if (initial.contains('about') || initial.contains('update')) {
        _selectedCategory = 5;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;

    final versionAsync = ref.watch(appVersionProvider);
    final themeMode = ref.watch(appThemeModeProvider);
    final generalSettings = ref.watch(generalSettingsProvider);
    final playerSettings =
        ref.watch(playerSettingsProvider).asData?.value ??
        const PlayerSettings();
    final profileState = ref.watch(profileControllerProvider);
    final updateState = ref.watch(updateControllerProvider);
    final dohState =
        ref.watch(dohSettingsProvider).asData?.value ?? const DohSettings();

    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: AppBar(
        title: Text(l10n.settings),
        elevation: 0,
        backgroundColor: Colors.transparent,
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final isWidescreen = constraints.maxWidth >= 760;
          if (isWidescreen) {
            return Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1100),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // macOS Style Glass Categories Sidebar
                      SizedBox(
                        width: 260,
                        child: _buildCategorySidebar(context, l10n),
                      ),
                      const SizedBox(width: 24),
                      // Detail Content Pane
                      Expanded(
                        child: SingleChildScrollView(
                          padding: EdgeInsets.only(
                            bottom: LayoutConstants.shellBottomContentPadding(context),
                          ),
                          child: _buildCategoryPanel(
                            context,
                            ref,
                            l10n,
                            _selectedCategory,
                            playerSettings,
                            generalSettings,
                            themeMode,
                            profileState,
                            dohState,
                            versionAsync,
                            updateState,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          }

          // Compact Single-Column Layout
          return Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 800),
              child: FocusTraversalGroup(
                policy: ReadingOrderTraversalPolicy(),
                child: ListView(
                  padding: const EdgeInsets.symmetric(
                    vertical: LayoutConstants.spacingSm,
                  ).copyWith(
                    bottom: LayoutConstants.shellBottomContentPadding(context),
                  ),
                  children: [
                    _buildPlaybackEngineGroup(context, ref, l10n, playerSettings),
                    const SizedBox(height: LayoutConstants.spacingLg),
                    _buildPerformanceExperienceGroup(context, ref, l10n, generalSettings),
                    const SizedBox(height: LayoutConstants.spacingLg),
                    _buildAppearanceDisplayGroup(context, ref, l10n, themeMode, generalSettings),
                    const SizedBox(height: LayoutConstants.spacingLg),
                    _buildSubtitlesStylingGroup(context, ref, l10n, playerSettings),
                    const SizedBox(height: LayoutConstants.spacingLg),
                    _buildExtensionsAddonsGroup(context, l10n),
                    const SizedBox(height: LayoutConstants.spacingLg),
                    _buildProfilesCloudSyncGroup(context, ref, l10n, generalSettings, playerSettings, profileState),
                    const SizedBox(height: LayoutConstants.spacingLg),
                    _buildNetworkDebridGroup(context, ref, l10n, generalSettings, dohState),
                    const SizedBox(height: LayoutConstants.spacingLg),
                    _buildAboutUpdatesGroup(context, ref, l10n, versionAsync, updateState),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildCategorySidebar(BuildContext context, AppLocalizations l10n) {
    final categories = [
      (Icons.play_circle_fill_rounded, 'Playback & Engine', const Color(0xFF3B82F6)),
      (Icons.palette_rounded, 'Appearance & Display', const Color(0xFF8B5CF6)),
      (Icons.subtitles_rounded, 'Subtitles & Styling', const Color(0xFF10B981)),
      (Icons.extension_rounded, 'Extensions & Catalog', const Color(0xFFF59E0B)),
      (Icons.cloud_sync_rounded, 'Network & Cloud Sync', const Color(0xFFEC4899)),
      (Icons.info_rounded, 'About & Updates', const Color(0xFF6B7280)),
    ];

    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return Container(
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.04)
            : Colors.black.withValues(alpha: 0.03),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: Colors.white.withValues(alpha: isDark ? 0.08 : 0.12),
          width: 0.8,
        ),
      ),
      padding: const EdgeInsets.all(8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (i, cat) in categories.indexed)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => setState(() => _selectedCategory = i),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: _selectedCategory == i
                        ? theme.colorScheme.primary.withValues(alpha: isDark ? 0.22 : 0.12)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(12),
                    border: _selectedCategory == i
                        ? Border.all(
                            color: theme.colorScheme.primary.withValues(alpha: 0.4),
                            width: 1,
                          )
                        : null,
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 30,
                        height: 30,
                        decoration: BoxDecoration(
                          color: cat.$3.withValues(alpha: 0.2),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Icon(cat.$1, size: 18, color: cat.$3),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          cat.$2,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: _selectedCategory == i
                                ? FontWeight.w700
                                : FontWeight.w500,
                            color: _selectedCategory == i
                                ? Colors.white
                                : Colors.white.withValues(alpha: 0.75),
                          ),
                        ),
                      ),
                      if (_selectedCategory == i)
                        Icon(
                          Icons.chevron_right_rounded,
                          size: 16,
                          color: theme.colorScheme.primary,
                        ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildCategoryPanel(
    BuildContext context,
    WidgetRef ref,
    AppLocalizations l10n,
    int categoryIndex,
    PlayerSettings playerSettings,
    GeneralSettings generalSettings,
    ThemeMode themeMode,
    ProfileState profileState,
    DohSettings dohState,
    AsyncValue<String> versionAsync,
    UpdateState updateState,
  ) {
    switch (categoryIndex) {
      case 0:
        return Column(
          children: [
            _buildPlaybackEngineGroup(context, ref, l10n, playerSettings),
            const SizedBox(height: LayoutConstants.spacingLg),
            _buildPerformanceExperienceGroup(context, ref, l10n, generalSettings),
          ],
        );
      case 1:
        return _buildAppearanceDisplayGroup(context, ref, l10n, themeMode, generalSettings);
      case 2:
        return _buildSubtitlesStylingGroup(context, ref, l10n, playerSettings);
      case 3:
        return _buildExtensionsAddonsGroup(context, l10n);
      case 4:
        return Column(
          children: [
            _buildNetworkDebridGroup(context, ref, l10n, generalSettings, dohState),
            const SizedBox(height: LayoutConstants.spacingLg),
            _buildProfilesCloudSyncGroup(context, ref, l10n, generalSettings, playerSettings, profileState),
          ],
        );
      case 5:
      default:
        return _buildAboutUpdatesGroup(context, ref, l10n, versionAsync, updateState);
    }
  }

  // --- 1. Playback & Engine ---
  Widget _buildPlaybackEngineGroup(
    BuildContext context,
    WidgetRef ref,
    AppLocalizations l10n,
    PlayerSettings playerSettings,
  ) {
    return SettingsGroup(
      title: 'Playback & Engine',
      children: [
        SettingsTile(
          icon: Icons.smart_display_rounded,
          title: l10n.defaultPlayer,
          subtitle: getPlayerDisplayName(playerSettings.preferredPlayer, l10n),
          onTap: () => showDefaultPlayerDialog(
            context,
            ref,
            playerSettings.preferredPlayer,
          ),
        ),
        SettingsTile(
          icon: Icons.flash_on_rounded,
          title: 'Multi-Connection Speed Booster',
          subtitle: playerSettings.multiConnectionBooster
              ? 'Parallel segment prefetching active (Fast multi-stream buffering)'
              : 'Disabled (single connection download)',
          trailing: Switch(
            value: playerSettings.multiConnectionBooster,
            onChanged: (val) => ref
                .read(playerSettingsProvider.notifier)
                .setMultiConnectionBooster(val),
          ),
          onTap: () => ref
              .read(playerSettingsProvider.notifier)
              .setMultiConnectionBooster(!playerSettings.multiConnectionBooster),
        ),
        SettingsTile(
          icon: Icons.movie_filter_rounded,
          title: 'Seamless One-Click Play',
          subtitle: playerSettings.seamlessPlayback
              ? 'Dives into playback immediately from Continue Watching'
              : 'Opens details screen and provider selector first',
          trailing: Switch(
            value: playerSettings.seamlessPlayback,
            onChanged: (val) => ref
                .read(playerSettingsProvider.notifier)
                .setSeamlessPlayback(val),
          ),
          onTap: () => ref
              .read(playerSettingsProvider.notifier)
              .setSeamlessPlayback(!playerSettings.seamlessPlayback),
        ),
        SettingsTile(
          icon: Icons.blur_on_rounded,
          title: 'Stremio-style Loading Screen',
          subtitle: playerSettings.stremioLoadScreen
              ? 'Pulsating title & backdrop while resolving sources'
              : 'Classic minimal spinner',
          trailing: Switch(
            value: playerSettings.stremioLoadScreen,
            onChanged: (val) => ref
                .read(playerSettingsProvider.notifier)
                .setStremioLoadScreen(val),
          ),
          onTap: () => ref
              .read(playerSettingsProvider.notifier)
              .setStremioLoadScreen(!playerSettings.stremioLoadScreen),
        ),
        SettingsTile(
          icon: Icons.tune_rounded,
          title: 'Player Controls, Audio & Gestures',
          subtitle: 'Buffer timing, decoder, volume boost & gestures',
          onTap: () => const PlayerSettingsRoute().go(context),
        ),
        SettingsTile(
          icon: Icons.psychology_rounded,
          title: 'AI Neural Engine',
          subtitle: 'Dahl autonomous healing, shaders & stream acceleration',
          isLast: true,
          onTap: () => const AiSettingsRoute().go(context),
        ),
      ],
    );
  }

  // --- 2. Subtitles & Styling ---
  Widget _buildSubtitlesStylingGroup(
    BuildContext context,
    WidgetRef ref,
    AppLocalizations l10n,
    PlayerSettings playerSettings,
  ) {
    return SettingsGroup(
      title: 'Subtitles & Styling',
      children: [
        SettingsTile(
          icon: Icons.subtitles_rounded,
          title: l10n.subtitleDefault,
          subtitle: subtitleDefaultLabel(playerSettings.subtitleDefault, l10n),
          onTap: () => showSubtitleDefaultDialog(
            context,
            ref,
            playerSettings.subtitleDefault,
          ),
        ),
        SettingsTile(
          icon: Icons.style_rounded,
          title: 'Subtitle Appearance & Styling',
          subtitle:
              'Size ${playerSettings.subtitleSize.round()}, ${subtitleColorLabel(l10n, playerSettings.subtitleColor)}, background ${subtitleBackgroundLabel(l10n, playerSettings)}',
          onTap: () {
            showModalBottomSheet<void>(
              context: context,
              isScrollControlled: true,
              backgroundColor: Theme.of(context).scaffoldBackgroundColor,
              shape: const RoundedRectangleBorder(
                borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
              ),
              builder: (ctx) => DraggableScrollableSheet(
                initialChildSize: 0.75,
                minChildSize: 0.5,
                maxChildSize: 0.95,
                expand: false,
                builder: (ctx, scrollController) => ListView(
                  controller: scrollController,
                  padding: const EdgeInsets.symmetric(
                    vertical: LayoutConstants.spacingSm,
                  ),
                  children: [
                    SubtitleAppearanceGroup(settings: playerSettings),
                  ],
                ),
              ),
            );
          },
        ),
        SettingsTile(
          icon: Icons.vpn_key_rounded,
          title: l10n.openSubtitles,
          subtitle: !playerSettings.hasOpenSubtitlesKey
              ? l10n.keyNotSet
              : (playerSettings.osUsername.isNotEmpty
                  ? l10n.loggedInAs(playerSettings.osUsername)
                  : l10n.notLoggedIn),
          onTap: () => showOpenSubtitlesAuthDialog(
            context,
            ref,
            playerSettings,
          ),
        ),
        SettingsTile(
          icon: Icons.cloud_download_rounded,
          title: 'SubDL & SubSource Accounts',
          subtitle: playerSettings.subdlApiKey.isNotEmpty ||
                  playerSettings.subsourceApiKey.isNotEmpty
              ? 'External subtitle API keys configured'
              : 'Add API keys for SubDL and SubSource',
          isLast: true,
          onTap: () => const AccountSettingsRoute().go(context),
        ),
      ],
    );
  }

  // --- 3. Extensions ---
  Widget _buildExtensionsAddonsGroup(
    BuildContext context,
    AppLocalizations l10n,
  ) {
    return SettingsGroup(
      title: 'Extensions',
      children: [
        SettingsTile(
          icon: Icons.extension_rounded,
          title: 'Aether Providers',
          subtitle: l10n.installRemoveProviders,
          isLast: true,
          onTap: () => const ExtensionsRoute().go(context),
        ),
      ],
    );
  }

  // --- 4. Profiles & Cloud Sync ---
  Widget _buildProfilesCloudSyncGroup(
    BuildContext context,
    WidgetRef ref,
    AppLocalizations l10n,
    GeneralSettings generalSettings,
    PlayerSettings playerSettings,
    ProfileState profileState,
  ) {
    final activeProfile = profileState.activeProfile;

    return SettingsGroup(
      title: 'Profiles & Cloud Sync',
      children: [
        SettingsTile(
          icon: Icons.account_circle_rounded,
          leading: activeProfile != null
              ? SizedBox(
                  width: 32,
                  height: 32,
                  child: CharacterAvatarWidget(
                    avatarId: activeProfile.avatarId,
                    size: 32,
                    showGlow: false,
                  ),
                )
              : null,
          title: 'Profiles & Persona',
          subtitle: activeProfile != null
              ? 'Active: ${activeProfile.name} • Tap to switch or edit profiles'
              : 'Tap to setup your profile',
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute<void>(
              builder: (_) => const ProfilesScreen(isSwitching: true),
            ),
          ),
        ),
        SettingsTile(
          icon: Icons.history_rounded,
          title: l10n.recordWatchHistory,
          subtitle: generalSettings.watchHistoryEnabled
              ? l10n.enabled
              : l10n.disabled,
          trailing: Switch(
            value: generalSettings.watchHistoryEnabled,
            onChanged: (val) => ref
                .read(generalSettingsProvider.notifier)
                .setWatchHistoryEnabled(val),
          ),
          onTap: () => ref
              .read(generalSettingsProvider.notifier)
              .setWatchHistoryEnabled(!generalSettings.watchHistoryEnabled),
        ),
        SettingsTile(
          icon: Icons.sync_rounded,
          title: 'Local Network Watch Sync',
          subtitle: playerSettings.lanSync
              ? 'Auto-syncs watch progress across PC, TV & phone on home Wi-Fi'
              : 'Disabled',
          trailing: Switch(
            value: playerSettings.lanSync,
            onChanged: (val) =>
                ref.read(playerSettingsProvider.notifier).setLanSync(val),
          ),
          onTap: () => ref
              .read(playerSettingsProvider.notifier)
              .setLanSync(!playerSettings.lanSync),
        ),
        SettingsTile(
          icon: Icons.cloud_sync_rounded,
          title: 'Cloud Tracking & Scrobble',
          subtitle: 'Connect Trakt, Simkl, MyAnimeList & AniList accounts',
          isLast: true,
          onTap: () => const AccountSettingsRoute().go(context),
        ),
      ],
    );
  }

  // --- 5. Network & Debrid ---
  Widget _buildNetworkDebridGroup(
    BuildContext context,
    WidgetRef ref,
    AppLocalizations l10n,
    GeneralSettings generalSettings,
    DohSettings dohState,
  ) {
    return SettingsGroup(
      title: '${l10n.network} & Debrid',
      children: [
        SettingsTile(
          icon: Icons.dns_rounded,
          title: l10n.dnsOverHttps,
          subtitle: dohState.enabled
              ? '${l10n.on} (${getDohProviderLabel(dohState.provider, dohState.customUrl, l10n)})'
              : l10n.off,
          trailing: Switch(
            value: dohState.enabled,
            onChanged: (val) {
              ref.read(dohSettingsProvider.notifier).setEnabled(val);
            },
          ),
          onTap: () {
            ref
                .read(dohSettingsProvider.notifier)
                .setEnabled(!dohState.enabled);
          },
        ),
        if (dohState.enabled)
          SettingsTile(
            icon: Icons.cloud_rounded,
            title: l10n.dohProvider,
            subtitle: getDohProviderLabel(
              dohState.provider,
              dohState.customUrl,
              l10n,
            ),
            onTap: () => showDohProviderDialog(context, ref),
          ),
        SettingsTile(
          icon: Icons.alt_route_rounded,
          title: l10n.githubProxy,
          subtitle: l10n.githubProxySubtitle,
          trailing: Switch(
            value: generalSettings.githubProxyEnabled,
            onChanged: (val) {
              ref
                  .read(generalSettingsProvider.notifier)
                  .setGithubProxyEnabled(val);
            },
          ),
          onTap: () {
            ref.read(generalSettingsProvider.notifier).setGithubProxyEnabled(
                  !generalSettings.githubProxyEnabled,
                );
          },
        ),
        SettingsTile(
          icon: Icons.download_rounded,
          title: l10n.downloads,
          subtitle:
              '${generalSettings.downloadDirectory ?? "System Downloads/Aether"} • ${generalSettings.downloadConcurrency} parallel',
          onTap: () => showDownloadLocationDialog(
            context,
            ref,
            generalSettings,
          ),
        ),
        SettingsTile(
          icon: Icons.integration_instructions_rounded,
          title: 'Integrations & Metadata',
          subtitle: 'Inbuilt metadata, AnimeSkip & IntroDB skip segments',
          isLast: true,
          onTap: () => const AccountSettingsRoute().go(context),
        ),
      ],
    );
  }

  // --- 6. Appearance & Display ---
  Widget _buildAppearanceDisplayGroup(
    BuildContext context,
    WidgetRef ref,
    AppLocalizations l10n,
    ThemeMode themeMode,
    GeneralSettings generalSettings,
  ) {
    final fullScreenModeEnabled = ref.watch(fullScreenModeProvider);
    final customization = ref.watch(themeCustomizationProvider);
    final modeLabel = themeMode == ThemeMode.system
        ? l10n.system
        : (themeMode == ThemeMode.dark ? l10n.dark : l10n.light);

    final themeLabel = <String>[
      modeLabel,
      if (customization.palette != AppPalette.dynamic)
        appearancePaletteLabel(customization.palette, l10n),
      if (customization.surface != AppSurfaceStyle.automatic)
        appearanceSurfaceLabel(customization.surface, l10n),
    ].join(' · ');

    final supportsFullScreen = _supportsFullScreenMode(context);

    return SettingsGroup(
      title: 'Appearance & Display',
      children: [
        SettingsTile(
          icon: Icons.dark_mode_rounded,
          title: l10n.appTheme,
          subtitle: themeLabel,
          onTap: () => showThemeDialog(context, ref, themeMode),
        ),
        SettingsTile(
          icon: Icons.translate_rounded,
          title: l10n.language,
          subtitle: l10n.languageName,
          onTap: () => showLanguageDialog(
            context,
            ref,
            ref.read(localeProvider),
          ),
        ),
        SettingsTile(
          icon: Icons.home_rounded,
          title: l10n.defaultHomeScreen,
          subtitle: getHomeScreenLabel(generalSettings.defaultHomeScreen, l10n),
          onTap: () => showDefaultHomeScreenDialog(
            context,
            ref,
            generalSettings.defaultHomeScreen,
          ),
        ),
        SettingsTile(
          icon: Icons.title_rounded,
          title: l10n.titlePosition,
          subtitle: getTitlePositionLabel(generalSettings.titlePosition, l10n),
          onTap: () => showTitlePositionDialog(
            context,
            ref,
            generalSettings.titlePosition,
          ),
        ),
        if (supportsFullScreen)
          SettingsTile(
            icon: Icons.tv_rounded,
            title: l10n.fullScreenMode,
            subtitle: l10n.fullScreenModeSubtitle,
            trailing: Switch(
              value: fullScreenModeEnabled,
              onChanged: (val) =>
                  ref.read(fullScreenModeProvider.notifier).setEnabled(val),
            ),
            onTap: () => ref
                .read(fullScreenModeProvider.notifier)
                .setEnabled(!fullScreenModeEnabled),
          ),
        SettingsTile(
          icon: Icons.blur_on_rounded,
          title: 'Glass theme',
          subtitle: generalSettings.glassTheme
              ? 'Rounded translucent surfaces everywhere, player included'
              : 'Solid rounded surfaces',
          trailing: Switch(
            value: generalSettings.glassTheme,
            onChanged: (val) =>
                ref.read(generalSettingsProvider.notifier).setGlassTheme(val),
          ),
          onTap: () => ref
              .read(generalSettingsProvider.notifier)
              .setGlassTheme(!generalSettings.glassTheme),
        ),
        SettingsTile(
          icon: Icons.lens_blur_rounded,
          title: 'Soft glass blur',
          subtitle: !generalSettings.glassTheme
              ? 'Needs Glass theme'
              : generalSettings.glassBlur
              ? 'A light blur behind the nav bar and search. Never over video'
              : 'Off - recommended on slower devices',
          trailing: Switch(
            value: generalSettings.glassTheme && generalSettings.glassBlur,
            onChanged: generalSettings.glassTheme
                ? (val) => ref
                      .read(generalSettingsProvider.notifier)
                      .setGlassBlur(val)
                : null,
          ),
          onTap: generalSettings.glassTheme
              ? () => ref
                    .read(generalSettingsProvider.notifier)
                    .setGlassBlur(!generalSettings.glassBlur)
              : null,
        ),
        SettingsTile(
          icon: Icons.nightlight_round,
          title: 'Celestial backdrop',
          subtitle: generalSettings.celestialBackdrop
              ? 'Nebula, Black Hole, Deep Starfield or Obsidian Void behind the app'
              : 'Plain background',
          trailing: Switch(
            value: generalSettings.celestialBackdrop,
            onChanged: (val) => ref
                .read(generalSettingsProvider.notifier)
                .setCelestialBackdrop(val),
          ),
          onTap: () => ref
              .read(generalSettingsProvider.notifier)
              .setCelestialBackdrop(!generalSettings.celestialBackdrop),
        ),
        SettingsTile(
          icon: Icons.palette_outlined,
          title: 'Backdrop scene',
          subtitle: generalSettings.celestialBackdrop
              ? 'Choose which celestial scene is shown'
              : 'Turn on Celestial backdrop to use a scene',
          isLast: true,
          onTap: generalSettings.celestialBackdrop
              ? () => showThemeDialog(context, ref, themeMode)
              : null,
        ),
      ],
    );
  }

  // --- 7. Performance & Fluid Motion ---
  Widget _buildPerformanceExperienceGroup(
    BuildContext context,
    WidgetRef ref,
    AppLocalizations l10n,
    GeneralSettings generalSettings,
  ) {
    return SettingsGroup(
      title: 'Performance & Fluid Motion',
      children: [
        SettingsTile(
          icon: Icons.speed_rounded,
          title: 'Ultra-Fluid 120Hz Motion',
          subtitle: generalSettings.ultraFluidMotion
              ? 'ProMotion high-refresh pacing & inertial spring scroll physics enabled'
              : 'Standard frame pacing',
          trailing: Switch(
            value: generalSettings.ultraFluidMotion,
            onChanged: (val) => ref
                .read(generalSettingsProvider.notifier)
                .setUltraFluidMotion(val),
          ),
          onTap: () => ref
              .read(generalSettingsProvider.notifier)
              .setUltraFluidMotion(!generalSettings.ultraFluidMotion),
        ),
        SettingsTile(
          icon: Icons.auto_awesome_rounded,
          title: 'Ambient Specular Glass Aura',
          subtitle: generalSettings.ambientGlassAura
              ? 'iOS 27-style rim highlights & glass depth with zero compositor lag'
              : 'Solid matte high-contrast surfaces',
          trailing: Switch(
            value: generalSettings.ambientGlassAura,
            onChanged: (val) => ref
                .read(generalSettingsProvider.notifier)
                .setAmbientGlassAura(val),
          ),
          onTap: () => ref
              .read(generalSettingsProvider.notifier)
              .setAmbientGlassAura(!generalSettings.ambientGlassAura),
        ),
        SettingsTile(
          icon: Icons.bolt_rounded,
          title: 'Predictive Artwork Pre-warming',
          subtitle: generalSettings.predictivePrewarm
              ? 'Pre-caches next-view posters in memory for instant pop-in-free browsing'
              : 'Lazy load on viewport entry only',
          trailing: Switch(
            value: generalSettings.predictivePrewarm,
            onChanged: (val) => ref
                .read(generalSettingsProvider.notifier)
                .setPredictivePrewarm(val),
          ),
          onTap: () => ref
              .read(generalSettingsProvider.notifier)
              .setPredictivePrewarm(!generalSettings.predictivePrewarm),
        ),
        SettingsTile(
          icon: Icons.manage_search_rounded,
          title: 'Typo-Tolerant Smart Search',
          subtitle: generalSettings.smartFuzzySearch
              ? 'Damerau-Levenshtein typo forgiveness and case-insensitive matching'
              : 'Strict literal substring matching only',
          isLast: true,
          trailing: Switch(
            value: generalSettings.smartFuzzySearch,
            onChanged: (val) => ref
                .read(generalSettingsProvider.notifier)
                .setSmartFuzzySearch(val),
          ),
          onTap: () => ref
              .read(generalSettingsProvider.notifier)
              .setSmartFuzzySearch(!generalSettings.smartFuzzySearch),
        ),
      ],
    );
  }

  // --- 8. About & Updates ---
  Widget _buildAboutUpdatesGroup(
    BuildContext context,
    WidgetRef ref,
    AppLocalizations l10n,
    AsyncValue<String> versionAsync,
    UpdateState updateState,
  ) {
    return SettingsGroup(
      title: '${l10n.about} & Updates',
      children: [
        SettingsTile(
          icon: Icons.auto_awesome_rounded,
          title: 'Aether v1.0.0',
          subtitle: 'Celestial Streaming Experience',
          onTap: () => showDeveloperDialog(context),
        ),
        SettingsTile(
          icon: Icons.system_update_rounded,
          title: 'Check for Updates',
          subtitle: switch (updateState) {
            UpdateChecking() => 'Checking GitHub for releases...',
            UpdateAvailable(:final release) =>
              'New version ${release.tagName} available! Tap to install',
            UpdateDownloading(:final progress) =>
              'Downloading update: ${(progress * 100).toStringAsFixed(0)}%',
            UpdateDownloaded() => 'Update downloaded. Tap to install',
            UpdateError(:final message) => 'Error checking updates: $message',
            _ => 'Push updates directly in-app without re-downloading',
          },
          trailing: updateState is UpdateChecking
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : (updateState is UpdateAvailable
                  ? const Icon(
                      Icons.download_rounded,
                      color: Colors.greenAccent,
                    )
                  : null),
          onTap: () async {
            if (updateState is UpdateAvailable) {
              unawaited(UpdateDialog.show(
                context,
                updateState.release,
              ));
            } else {
              await ref
                  .read(updateControllerProvider.notifier)
                  .checkForUpdates();
              final updated = ref.read(updateControllerProvider);
              if (updated is UpdateAvailable && context.mounted) {
                unawaited(UpdateDialog.show(context, updated.release));
              } else if (updated is UpdateInitial && context.mounted) {
                ref.read(notificationServiceProvider).showSuccess(
                      'Aether v1.0.0 is up to date!',
                      title: 'Updates',
                      icon: Icons.check_circle_rounded,
                    );
              }
            }
          },
        ),
        if (!kIsWeb)
          SettingsTile(
            icon: Icons.cleaning_services_rounded,
            title: l10n.clearCache,
            subtitle: ref.watch(cacheSizeProvider).when(
                  data: (bytes) =>
                      '${l10n.clearCacheSubtitle} • ${_formatBytes(bytes)}',
                  loading: () => l10n.calculating,
                  error: (_, _) => l10n.clearCacheSubtitle,
                ),
            onTap: () => showClearCacheDialog(context, ref),
          ),
        SettingsTile(
          icon: Icons.restore_rounded,
          title: l10n.resetDataKeepExtensions,
          subtitle: l10n.resetDataSubtitle,
          onTap: () => showResetDataDialog(context, ref),
        ),
        SettingsTile(
          icon: Icons.delete_forever_rounded,
          title: l10n.factoryReset,
          subtitle: l10n.factoryResetSubtitle,
          onTap: () => showFactoryResetDialog(context, ref),
        ),
        SettingsTile(
          icon: Icons.developer_mode_rounded,
          title: l10n.developerOptions,
          subtitle: l10n.developerOptionsSubtitle,
          isLast: true,
          onTap: () => const DeveloperOptionsRoute().go(context),
        ),
      ],
    );
  }
}

String _formatBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var size = bytes.toDouble();
  var unitIndex = 0;
  while (size >= 1024 && unitIndex < units.length - 1) {
    size /= 1024;
    unitIndex++;
  }
  final value = unitIndex == 0
      ? size.toStringAsFixed(0)
      : size.toStringAsFixed(1);
  return '$value ${units[unitIndex]}';
}

bool _supportsFullScreenMode(BuildContext context) {
  if (kIsWeb) return false;
  return switch (Theme.of(context).platform) {
    TargetPlatform.windows ||
    TargetPlatform.linux ||
    TargetPlatform.macOS => true,
    _ => false,
  };
}

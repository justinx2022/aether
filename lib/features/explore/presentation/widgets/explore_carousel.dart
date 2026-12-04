import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';

import '../../../../core/router/app_router.dart';
import '../../../../l10n/generated/app_localizations.dart';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../../../../core/utils/image_utils.dart';
import '../../../../core/utils/layout_constants.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/theme/app_world.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../shared/widgets/thumbnail_error_placeholder.dart';
import '../../../../core/theme/design_tokens.dart';
import '../../../../shared/focus/app_focus.dart';
import '../../../library/presentation/library_provider.dart';
import '../../../library/presentation/library_state.dart';
import '../../../../shared/widgets/glass_action_button.dart';
import '../../../../core/domain/entity/multimedia_item.dart';
import 'package:aether/core/performance/image_decode.dart';

/// Lightweight controller for the hero carousel.
/// API-compatible with the old CarouselSliderController (nextPage/previousPage).
class HeroCarouselController {
  VoidCallback? onNextPage;
  VoidCallback? onPreviousPage;

  void nextPage({Duration? duration, Curve? curve}) => onNextPage?.call();
  void previousPage({Duration? duration, Curve? curve}) =>
      onPreviousPage?.call();
}

class ExploreCarousel extends ConsumerStatefulWidget {
  final List<MultimediaItem> movies;
  final ScrollController? scrollController;
  final void Function(MultimediaItem)? onTap;
  final VoidCallback? onNavigateUp;

  /// Called once after initState with the internal [HeroCarouselController]
  /// so the parent can drive prev/next from an external UI (e.g. header arrows).
  final void Function(HeroCarouselController controller)? onControllerReady;

  const ExploreCarousel({
    super.key,
    required this.movies,
    this.scrollController,
    this.onTap,
    this.onNavigateUp,
    this.onControllerReady,
  });

  @override
  ConsumerState<ExploreCarousel> createState() => _ExploreCarouselState();
}

// Intents used by the carousel's keyboard shortcuts. Defined at file scope so
// they're const-constructible and stable across rebuilds.
class _CarouselUpIntent extends Intent {
  const _CarouselUpIntent();
}

class _CarouselPrevIntent extends Intent {
  const _CarouselPrevIntent();
}

class _CarouselNextIntent extends Intent {
  const _CarouselNextIntent();
}

class _ExploreCarouselState extends ConsumerState<ExploreCarousel>
    with TickerProviderStateMixin {
  final ValueNotifier<int> _currentIndexNotifier = ValueNotifier<int>(0);
  final HeroCarouselController _heroCarouselController =
      HeroCarouselController();
  final ValueNotifier<double> _scrollOffset = ValueNotifier(0.0);
  // Single anchor focus node so the carousel acts as ONE focus target on TV/
  // keyboard. Otherwise each slide is independently focusable and pages cause
  // focus to drop into the next row when slides unmount.
  final FocusNode _carouselFocusNode = FocusNode(debugLabel: 'carousel_anchor');
  bool _isFocusHighlighted = false;
  // True while the carousel occupies any visible viewport. Drives autoPlay
  // so the 5s slide loop pauses when the user scrolls past it — eliminates
  // off-screen frame work and the resulting battery / raster drain.
  bool _isVisibleOnScreen = true;

  // Crossfade + scale transition
  late final AnimationController _transitionController;
  late final Animation<double> _transitionAnimation;
  int _currentSlide = 0;
  int? _previousSlide;
  bool _isTransitioning = false;

  // Progress bar fill — also serves as the auto-advance timer (5s).
  late final AnimationController _fillController;

  @override
  void initState() {
    super.initState();

    _transitionController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 400),
    );
    _transitionAnimation = CurvedAnimation(
      parent: _transitionController,
      curve: Curves.fastOutSlowIn,
    );
    _transitionController.addStatusListener((status) {
      if (status == AnimationStatus.completed && mounted) {
        setState(() {
          _isTransitioning = false;
          _previousSlide = null;
        });
      }
    });

    _fillController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 5),
      // A clock, not an animation. On the default behaviour Flutter runs a
      // controller at 5% of its duration while the platform asks for
      // animations to be removed - Android's "Animation off" transition scale,
      // and the fast animation modes some phones map onto it - and the
      // five-second dwell became a quarter of a second. The slide transition
      // above may still collapse under that setting; the dwell may not.
      animationBehavior: AnimationBehavior.preserve,
    );
    _fillController.addStatusListener((status) {
      if (status == AnimationStatus.completed && mounted) {
        _goToNextSlide();
      }
    });

    _heroCarouselController.onNextPage = _goToNextSlide;
    _heroCarouselController.onPreviousPage = _goToPreviousSlide;

    widget.scrollController?.addListener(_onParentScroll);
    // Expose the internal controller to the parent so header arrows can
    // drive carousel navigation. Deferred to post-frame to avoid calling
    // setState on an ancestor while the widget tree is still building.
    if (widget.onControllerReady != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        widget.onControllerReady!(_heroCarouselController);
      });
    }

    _fillController.forward();
  }

  void _goToNextSlide() {
    if (widget.movies.length <= 1) return;
    final next = (_currentSlide + 1) % widget.movies.length;
    _startTransitionTo(next);
  }

  void _goToPreviousSlide() {
    if (widget.movies.length <= 1) return;
    final prev =
        (_currentSlide - 1 + widget.movies.length) % widget.movies.length;
    _startTransitionTo(prev);
  }

  void _startTransitionTo(int nextIndex) {
    if (_isTransitioning || nextIndex == _currentSlide || !mounted) return;
    setState(() {
      _previousSlide = _currentSlide;
      _currentSlide = nextIndex;
      _isTransitioning = true;
    });
    _currentIndexNotifier.value = nextIndex;
    _transitionController.forward(from: 0.0);
    _restartFill();
  }

  void _restartFill() {
    _fillController.reset();
    if (_isVisibleOnScreen) {
      _fillController.forward();
    }
  }

  void _onParentScroll() {
    // Always update — do NOT gate on _isVisibleOnScreen. Earlier we tried
    // to skip rebuilds while the carousel was off-screen, but that left
    // _scrollOffset frozen at a stale value; when the user scrolled back
    // up, syncing the offset on visibility-change caused a visible snap
    // (VisibilityDetector throttles, so the catch-up frame lands after
    // the user has already scrolled past it). The rebuild cost here is
    // negligible — Transform/RenderTransform reuses its RenderObject, the
    // CachedNetworkImage is cache-hit, and the whole carousel page is
    // wrapped in a RepaintBoundary so off-screen rebuilds don't ripple.
    if (widget.scrollController!.hasClients) {
      _scrollOffset.value = widget.scrollController!.offset;
    }
  }

  void _activateCurrent() {
    final movie = widget.movies[_currentSlide];
    if (widget.onTap != null) {
      widget.onTap!(movie);
    } else {
      _navigateToDetails(context, movie);
    }
  }

  @override
  void dispose() {
    _transitionController.dispose();
    _fillController.dispose();
    widget.scrollController?.removeListener(_onParentScroll);
    _scrollOffset.dispose();
    _currentIndexNotifier.dispose();
    _carouselFocusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.movies.isEmpty) return const SizedBox.shrink();

    final size = MediaQuery.sizeOf(context);
    // The wide hero layout is a size decision. A television reports 960 dp,
    // which is already past this 900 dp breakpoint, so the device clause that
    // used to be OR-ed in here could never change the answer for one.
    final isDesktop =
        size.width > LayoutConstants.exploreCarouselDesktopBreakpoint;
    // The billboard. Wide: a full-bleed backdrop most of a screen tall, the
    // way a streaming home opens on a television. Phone: an inset artwork
    // card, rounded, under the top bar.
    const phoneGutter = 16.0;
    final phoneTop = MediaQuery.paddingOf(context).top + kToolbarHeight + 4;
    final heroHeight = isDesktop
        ? (size.height * 0.78).clamp(360.0, 900.0)
        : ((size.width - phoneGutter * 2) * 1.32).clamp(
            320.0,
            size.height * 0.68,
          );
    final heroRadius = BorderRadius.circular(AppRadius.lg);
    final focusRing = _isFocusHighlighted
        ? BoxDecoration(
            borderRadius: heroRadius,
            border: Border.all(
              color: AppFocus.ringColor(context),
              width: 3,
            ),
          )
        : null;

    return VisibilityDetector(
      key: const Key('explore-carousel-visibility'),
      // Visibility is still tracked — but only to gate the 5s auto-advance
      // timer (so we don't fire page transitions for an audience that
      // isn't watching). Parallax offset updates ignore this flag; see
      // [_onParentScroll] for the rationale.
      onVisibilityChanged: (info) {
        final visible = info.visibleFraction > 0.1;
        if (visible != _isVisibleOnScreen && mounted) {
          setState(() => _isVisibleOnScreen = visible);
          if (visible) {
            _fillController.forward();
          } else {
            _fillController.stop();
          }
        }
      },
      child: FocusableActionDetector(
        focusNode: _carouselFocusNode,
        // Only auto-focus on TV where D-pad is the primary input. On desktop
        // we skip autofocus so the focus ring doesn't appear on app launch
        // (Flutter defaults to 'traditional' highlight mode until a mouse
        // event arrives, which would show the ring immediately).
        autofocus: false,
        mouseCursor: SystemMouseCursors.click,
        // Arrow keys are wired as explicit Shortcuts/Actions at this level so
        // they fire when _carouselFocusNode has focus. Using a nested
        // Focus(onKeyEvent:) for arrows is unreliable here — that child Focus
        // is a descendant of _carouselFocusNode, and key events only propagate
        // UP from the focused node, so the child's handler never runs. Worse,
        // unhandled arrow keys fall through to Flutter's default ScrollAction
        // which then scrolls the outer vertical CustomScrollView — exactly the
        // "Right pages carousel AND scrolls page vertically" bug we saw.
        shortcuts: const <ShortcutActivator, Intent>{
          SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.arrowUp): _CarouselUpIntent(),
          SingleActivator(LogicalKeyboardKey.arrowLeft): _CarouselPrevIntent(),
          SingleActivator(LogicalKeyboardKey.arrowRight): _CarouselNextIntent(),
        },
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              _activateCurrent();
              return null;
            },
          ),
          _CarouselUpIntent: CallbackAction<_CarouselUpIntent>(
            onInvoke: (_) {
              widget.onNavigateUp?.call();
              return null;
            },
          ),
          _CarouselPrevIntent: CallbackAction<_CarouselPrevIntent>(
            onInvoke: (_) {
              _goToPreviousSlide();
              return null;
            },
          ),
          _CarouselNextIntent: CallbackAction<_CarouselNextIntent>(
            onInvoke: (_) {
              _goToNextSlide();
              return null;
            },
          ),
        },
        onShowFocusHighlight: (show) =>
            setState(() => _isFocusHighlighted = show),
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onHorizontalDragEnd: (details) {
            if (details.primaryVelocity == null) return;
            if (details.primaryVelocity! < -300) {
              _goToNextSlide();
            } else if (details.primaryVelocity! > 300) {
              _goToPreviousSlide();
            }
          },
          child: isDesktop
              ? RepaintBoundary(
                  child: Container(
                    height: heroHeight,
                    // Full bleed, with the focus ring inset so a remote can
                    // still see the billboard is the thing it is on. The
                    // bottom corners round off into the page.
                    foregroundDecoration: focusRing,
                    child: ClipRRect(
                      borderRadius: const BorderRadius.vertical(
                        bottom: Radius.circular(AppRadius.xl),
                      ),
                      child: _buildCarouselStack(
                        heroHeight,
                        isDesktop: isDesktop,
                      ),
                    ),
                  ),
                )
              : Padding(
                  padding: EdgeInsets.fromLTRB(
                    phoneGutter,
                    phoneTop,
                    phoneGutter,
                    AppSpace.sm,
                  ),
                  child: Container(
                    height: heroHeight,
                    foregroundDecoration: focusRing,
                    decoration: BoxDecoration(
                      borderRadius: heroRadius,
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.12),
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.55),
                          blurRadius: 32,
                          offset: const Offset(0, 14),
                        ),
                      ],
                    ),
                    child: ClipRRect(
                      borderRadius: heroRadius,
                      child: _buildCarouselStack(
                        heroHeight,
                        isDesktop: isDesktop,
                      ),
                    ),
                  ),
                ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Custom carousel with crossfade + scale transition
  // Entry: scale 0.8→1, opacity 0→1  |  Exit: scale 1→1.2, opacity 1→0  |  400ms
  // ---------------------------------------------------------------------------

  Widget _buildCarouselStack(double height, {required bool isDesktop}) {
    return Stack(
      children: [
        // Previous slide (exiting) — only during transition
        if (_isTransitioning && _previousSlide != null)
          AnimatedBuilder(
            animation: _transitionAnimation,
            builder: (context, _) {
              final t = _transitionAnimation.value;
              return Opacity(
                opacity: 1.0 - t,
                child: Transform.scale(
                  scale: 1.0 + 0.2 * t,
                  child: _buildSlideForIndex(
                    height,
                    _previousSlide!,
                    isDesktop: isDesktop,
                  ),
                ),
              );
            },
          ),

        // Current slide (entering or static)
        _isTransitioning
            ? AnimatedBuilder(
                animation: _transitionAnimation,
                builder: (context, _) {
                  final t = _transitionAnimation.value;
                  return Opacity(
                    opacity: t,
                    child: Transform.scale(
                      scale: 0.8 + 0.2 * t,
                      child: _buildSlideForIndex(
                        height,
                        _currentSlide,
                        isDesktop: isDesktop,
                      ),
                    ),
                  );
                },
              )
            : _buildSlideForIndex(height, _currentSlide, isDesktop: isDesktop),

        // Progress bar indicators
        if (widget.movies.length > 1)
          isDesktop
              ? Positioned(
                  right: 48,
                  bottom: 92,
                  child: RepaintBoundary(child: _buildProgressIndicators()),
                )
              : Positioned(
                  bottom: 10,
                  left: 0,
                  right: 0,
                  child: RepaintBoundary(child: _buildProgressIndicators()),
                ),
      ],
    );
  }

  Widget _buildProgressIndicators() {
    return ValueListenableBuilder<int>(
      valueListenable: _currentIndexNotifier,
      builder: (context, currentIndex, _) {
        return Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            for (final entry in widget.movies.asMap().entries)
              _ProgressDot(
                key: ValueKey('hcd_${entry.key}'),
                isActive: currentIndex == entry.key,
                fillController: _fillController,
              ),
          ],
        );
      },
    );
  }

  Widget _buildSlideForIndex(
    double height,
    int index, {
    required bool isDesktop,
  }) {
    final movie = widget.movies[index];
    if (widget.scrollController == null) {
      return _buildStaticItem(context, movie, height, isDesktop: isDesktop);
    }
    return _buildCarouselItem(context, movie, height, isDesktop: isDesktop);
  }

  void _navigateToDetails(BuildContext context, MultimediaItem movie) {
    final itemToOpen = movie.url.isNotEmpty
        ? movie
        : movie.copyWith(
            url: 'aether:explore:${movie.id}:${Uri.encodeComponent(movie.title)}',
          );
    DetailsRoute($extra: DetailsRouteExtra(item: itemToOpen)).push<void>(context);
  }

  Widget _buildCarouselItem(
    BuildContext context,
    MultimediaItem movie,
    double height, {
    bool isDesktop = false,
  }) {
    final theme = Theme.of(context);
    final scaffoldColor = theme.scaffoldBackgroundColor;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        if (widget.onTap != null) {
          widget.onTap!(movie);
        } else {
          _navigateToDetails(context, movie);
        }
      },
      child: RepaintBoundary(
        child: ValueListenableBuilder<double>(
          valueListenable: _scrollOffset,
          builder: (context, scrollOffset, child) {
            final parallaxOffset = scrollOffset * 0.1;
            final contentOffset = -scrollOffset * 0.2;
            final opacity = (1.0 - (scrollOffset / (height * 0.5))).clamp(
              0.0,
              1.0,
            );

            return _buildSlideBase(
              context: context,
              movie: movie,
              height: height,
              isDesktop: isDesktop,
              parallaxOffset: parallaxOffset,
              contentOffset: contentOffset,
              opacity: opacity,
              scaffoldColor: scaffoldColor,
              theme: theme,
            );
          },
        ),
      ),
    );
  }

  Widget _buildStaticItem(
    BuildContext context,
    MultimediaItem movie,
    double height, {
    bool isDesktop = false,
  }) {
    final theme = Theme.of(context);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        if (widget.onTap != null) {
          widget.onTap!(movie);
        } else {
          _navigateToDetails(context, movie);
        }
      },
      child: _buildSlideBase(
        context: context,
        movie: movie,
        height: height,
        isDesktop: isDesktop,
        parallaxOffset: 0,
        contentOffset: 0,
        opacity: 1.0,
        scaffoldColor: theme.scaffoldBackgroundColor,
        theme: theme,
      ),
    );
  }

  Widget _buildSlideBase({
    required BuildContext context,
    required MultimediaItem movie,
    required double height,
    required bool isDesktop,
    required double parallaxOffset,
    required double contentOffset,
    required double opacity,
    required Color scaffoldColor,
    required ThemeData theme,
  }) {
    final imageUrl = movie.backdropImageUrl;
    final title = movie.title;
    final world = AppWorldTokens.colorsOf(context);

    // The scrim is the world's page colour, darkened, rather than pure black:
    // a SKY hero settles into midnight blue and a GROUND hero into graphite,
    // so the slide belongs to the page it scrolls into. Black is still mixed
    // in underneath, because artwork needs a neutral shadow to sit on.
    final shade = Color.alphaBlend(
      world.background.withValues(alpha: 0.5),
      Colors.black,
    );

    const bleed = 60.0;

    return ClipRect(
      child: Stack(
        fit: StackFit.expand,
        children: [
          // 1. Background Image
          Positioned(
            top: -bleed + parallaxOffset,
            bottom: -bleed - parallaxOffset,
            left: 0,
            right: 0,
            // The box is the slide plus its parallax bleed, and it is not the
            // window: the wide layout pads the carousel, so only the
            // constraints know how big this backdrop is actually painted.
            // They are stable while a slide is up — parallax moves `top` and
            // `bottom` by the same amount, so the height does not change —
            // which matters because a decode bound that changed per frame
            // would be a new image-cache key per frame.
            child: LayoutBuilder(
              builder: (context, constraints) => CachedNetworkImage(
                imageUrl: imageUrl,
                fit: BoxFit.cover,
                // TV and desktop fetch `original` backdrops (tmdb_config.dart
                // :78-80) — 1920x1080 at best, 3840x2160 for popular titles,
                // i.e. 8.3-33 MB decoded each, seven of them cycling every
                // 5 s against a 50 MB image cache. Bound to what is painted.
                memCacheWidth: ImageUtils.coverDecodeWidth(
                  context,
                  width: constraints.maxWidth,
                  height: constraints.maxHeight,
                  sourceAspectRatio: ImageUtils.backdropAspectRatio,
                ),
                placeholder: (context, url) =>
                    Container(color: theme.colorScheme.surfaceContainerHighest),
                errorWidget: (_, _, _) =>
                    ThumbnailErrorPlaceholder(label: title, isBackdrop: true),
              ),
            ),
          ),

          // 2. Parallax Gradients
          Positioned(
            top: -bleed + parallaxOffset,
            bottom: -bleed - parallaxOffset,
            left: 0,
            right: 0,
            child: Container(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: isDesktop
                      ? [
                          shade.withValues(alpha: 0.35),
                          Colors.transparent,
                          shade.withValues(alpha: 0.40),
                          shade.withValues(alpha: 0.95),
                        ]
                      : [
                          shade.withValues(alpha: 0.10),
                          Colors.transparent,
                          shade.withValues(alpha: 0.70),
                          shade.withValues(alpha: 0.96),
                        ],
                  stops: isDesktop
                      ? const [0.0, 0.30, 0.70, 1.0]
                      : const [0.0, 0.40, 0.72, 1.0],
                ),
              ),
            ),
          ),

          // 2.2. The wide billboard's left vignette: the title, synopsis and
          // actions sit on black at the left edge, the artwork opens up to
          // the right.
          if (isDesktop)
            Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.centerLeft,
                      end: Alignment.centerRight,
                      colors: [
                        shade.withValues(alpha: 0.92),
                        shade.withValues(alpha: 0.55),
                        Colors.transparent,
                      ],
                      stops: const [0.0, 0.38, 0.72],
                    ),
                  ),
                ),
              ),
            ),

          // 2.5. Fixed Bottom Feather (eased page transition scrim). Only the
          // full-bleed billboard melts into the page; the phone card keeps
          // its own rounded edge.
          if (isDesktop)
          Positioned(
            bottom: -1,
            left: 0,
            right: 0,
            height: 120,
            child: IgnorePointer(
              child: Container(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      scaffoldColor.withValues(alpha: 0.0),
                      scaffoldColor.withValues(alpha: 0.15),
                      scaffoldColor.withValues(alpha: 0.45),
                      scaffoldColor.withValues(alpha: 0.8),
                      scaffoldColor,
                    ],
                    stops: const [0.0, 0.5, 0.75, 0.9, 1.0],
                  ),
                ),
              ),
            ),
          ),

          // 3. Content
          Positioned(
            left: isDesktop ? 48 : 16,
            right: isDesktop ? null : 16,
            width: isDesktop ? 560 : null,
            bottom: isDesktop ? 72 : 26,
            child: Transform.translate(
              offset: Offset(0, contentOffset),
              child: opacity >= 0.999
                  ? _buildCarouselContent(
                      isDesktop: isDesktop,
                      movie: movie,
                      theme: theme,
                      context: context,
                    )
                  : Opacity(
                      opacity: opacity,
                      child: _buildCarouselContent(
                        isDesktop: isDesktop,
                        movie: movie,
                        theme: theme,
                        context: context,
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCarouselContent({
    required bool isDesktop,
    required MultimediaItem movie,
    required ThemeData theme,
    required BuildContext context,
  }) {
    final l10n = AppLocalizations.of(context)!;
    final logoUrl = movie.logoUrl;
    final title = movie.title;
    final year = movie.year?.toString() ?? '';
    final genres = movie.tags?.take(4).join('  •  ') ?? '';
    final provider = movie.provider;

    String? type;
    final mType = movie.mediaType.toLowerCase();
    if (mType == 'movie') {
      type = "Movie";
    } else if (mType == 'series' || mType == 'tv') {
      type = "TV Show";
    } else if (mType == 'anime') {
      type = "Anime";
    } else if (mType == 'livestream') {
      type = "Live Stream";
    } else {
      type = mType.isNotEmpty
          ? mType[0].toUpperCase() + mType.substring(1)
          : null;
    }

    final align = isDesktop ? CrossAxisAlignment.start : CrossAxisAlignment.center;
    final textAlign = isDesktop ? TextAlign.left : TextAlign.center;
    // The metadata line: plain grey type, separated by dots - year, kind,
    // where it streams from - and the genres under it, the way a billboard
    // reads, rather than a row of bordered badges.
    final meta = <String>[
      if (year.isNotEmpty) year,
      ?type,
      if (provider != null && provider.isNotEmpty) provider,
    ].join('  •  ');
    final overview = movie.overview.trim();

    void open() {
      if (widget.onTap != null) {
        widget.onTap!(movie);
      } else {
        _navigateToDetails(context, movie);
      }
    }

    // My List is the real library: the same store the details page's
    // bookmark and the Home "My List" row read. An item with no stable URL
    // cannot be bookmarked, so it gets no button rather than a dead one.
    final libraryState = ref.watch(libraryProvider);
    final canList = movie.url.isNotEmpty;
    final inList = canList &&
        libraryState is LibrarySuccess &&
        libraryState.items.any((i) => i.url == movie.url);
    void toggleList() {
      final notifier = ref.read(libraryProvider.notifier);
      if (inList) {
        notifier.removeItem(movie.url);
      } else {
        notifier.addItem(movie);
      }
    }

    final titleBlock = logoUrl != null
        ? Padding(
            padding: EdgeInsets.only(bottom: isDesktop ? 18 : 12),
            child: _buildLogo(logoUrl, title, isDesktop: isDesktop),
          )
        : _buildTitleFallback(title, isDesktop: isDesktop);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: align,
      children: [
        titleBlock,
        if (meta.isNotEmpty)
          Text(
            meta,
            textAlign: textAlign,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.92),
              fontSize: isDesktop ? 15 : 13,
              fontWeight: FontWeight.w600,
              shadows: const [Shadow(color: Colors.black54, blurRadius: 8)],
            ),
          ),
        if (genres.isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(
            genres,
            textAlign: textAlign,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.72),
              fontSize: isDesktop ? 14 : 12.5,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
        if (isDesktop && overview.isNotEmpty) ...[
          const SizedBox(height: 14),
          Text(
            overview,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.88),
              fontSize: 16,
              height: 1.4,
              shadows: const [Shadow(color: Colors.black54, blurRadius: 10)],
            ),
          ),
        ],
        SizedBox(height: isDesktop ? 22 : 16),
        if (isDesktop)
          // A Wrap, not a Row: the labels are localized, and a long
          // translation drops a button to its own line instead of overflowing.
          Wrap(
            spacing: 12,
            runSpacing: 10,
            children: [
              GlassActionButton(
                label: l10n.watchNow,
                icon: Icons.play_arrow_rounded,
                primary: true,
                large: true,
                onPressed: open,
              ),
              GlassActionButton(
                label: l10n.moreInfo,
                icon: Icons.info_outline_rounded,
                large: true,
                onPressed: open,
              ),
              if (canList)
                GlassActionButton(
                  label: l10n.myList,
                  icon: inList ? Icons.check_rounded : Icons.add_rounded,
                  large: true,
                  onPressed: toggleList,
                ),
            ],
          )
        else
          Row(
            children: [
              Expanded(
                child: GlassActionButton(
                  label: l10n.watchNow,
                  icon: Icons.play_arrow_rounded,
                  primary: true,
                  expanded: true,
                  onPressed: open,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: canList
                    ? GlassActionButton(
                        label: l10n.myList,
                        icon: inList ? Icons.check_rounded : Icons.add_rounded,
                        expanded: true,
                        onPressed: toggleList,
                      )
                    : GlassActionButton(
                        label: l10n.moreInfo,
                        icon: Icons.info_outline_rounded,
                        expanded: true,
                        onPressed: open,
                      ),
              ),
            ],
          ),
      ],
    );
  }

  Widget _buildLogo(String logoUrl, String title, {bool isDesktop = false}) {
    if (logoUrl.toLowerCase().endsWith('.svg')) {
      return SvgPicture.network(
        logoUrl,
        height: 140,
        width: 300,
        fit: BoxFit.contain,
        placeholderBuilder: (context) =>
            const SizedBox(height: 140, width: 300),
        errorBuilder: (context, error, stackTrace) =>
            _buildTitleFallback(title, isDesktop: isDesktop),
      );
    }
    return CachedNetworkImage(
      memCacheHeight: decodePx(context, 140),
      imageUrl: logoUrl,
      height: 140,
      width: 300,
      fit: BoxFit.contain,
      alignment: Alignment.bottomCenter,
      placeholder: (context, url) => const SizedBox(height: 140, width: 300),
      errorWidget: (context, url, error) =>
          _buildTitleFallback(title, isDesktop: isDesktop),
    );
  }

  Widget _buildTitleFallback(String title, {bool isDesktop = false}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: LayoutConstants.spacingXs),
      child: Text(
        title.toUpperCase(),
        textAlign: isDesktop ? TextAlign.left : TextAlign.center,
        maxLines: isDesktop ? 2 : 3,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(
          // Over artwork, in either world, the title is near-white. The
          // bundled family, not a Roboto variant the bundle does not contain:
          // that name was resolving to whatever the platform had.
          color: Color(0xFFF7F9FC),
          fontSize: 40,
          fontFamily: AppTheme.fontFamily,
          fontWeight: FontWeight.w800,
          letterSpacing: -0.6,
          height: 1.05,
          shadows: [Shadow(color: Colors.black87, blurRadius: 12)],
        ),
      ),
    );
  }
}

/// A single progress dot whose width animates with spring physics.
///
/// When [isActive] toggles the dot springs between inactive (11 px) and active
/// (35 px) width. The active dot also renders a fill bar driven by
/// [fillController] that grows from 0 % → 100 % over the auto-advance interval.
///
/// Each dot manages its own [AnimationController] for the spring width
/// transition — only two dots tick per toggle. The fill bar is a separate
/// [AnimatedBuilder] that exists only on the active dot, so per-frame fill
/// rebuilds are limited to exactly one dot.
class _ProgressDot extends StatefulWidget {
  final bool isActive;
  final AnimationController fillController;

  const _ProgressDot({
    super.key,
    required this.isActive,
    required this.fillController,
  });

  @override
  State<_ProgressDot> createState() => _ProgressDotState();
}

class _ProgressDotState extends State<_ProgressDot>
    with SingleTickerProviderStateMixin {
  static const double _activeWidth = 35.0;
  static const double _inactiveWidth = 11.0;
  static const double _height = 4.0;

  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this);
    _controller.value = widget.isActive ? 1.0 : 0.0;
  }

  @override
  void didUpdateWidget(_ProgressDot old) {
    super.didUpdateWidget(old);
    if (widget.isActive != old.isActive) {
      _animateToTarget();
    }
  }

  void _animateToTarget() {
    _controller.animateWith(
      SpringSimulation(
        const SpringDescription(mass: 1, stiffness: 300, damping: 30),
        _controller.value,
        widget.isActive ? 1.0 : 0.0,
        0,
      ),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final accent = AppWorldTokens.colorsOf(context).accent;
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final t = _controller.value;
        final width = _inactiveWidth + (_activeWidth - _inactiveWidth) * t;

        return Container(
          width: width,
          height: _height,
          margin: const EdgeInsets.symmetric(horizontal: 3.0),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(2),
            color: Colors.white.withValues(alpha: widget.isActive ? 0.3 : 0.2),
          ),
          child: widget.isActive
              ? ClipRRect(
                  borderRadius: BorderRadius.circular(2),
                  child: AnimatedBuilder(
                    animation: widget.fillController,
                    builder: (context, _) {
                      return Align(
                        alignment: Alignment.centerLeft,
                        child: Container(
                          width: _activeWidth * widget.fillController.value,
                          height: _height,
                          color: accent,
                        ),
                      );
                    },
                  ),
                )
              : null,
        );
      },
    );
  }
}

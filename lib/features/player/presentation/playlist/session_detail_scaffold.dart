import '../../../../core/widgets/top_page_header.dart';
import '../playback_providers.dart';
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui show DisplayFeatureType, Image;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/physics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../app/presentation/windows_window_title_bar.dart';
import '../../../../app/state/app_runtime_providers.dart';
import '../../../../app/state/subtitle_settings_provider.dart';
import '../../../../app/theme/app_styles.dart';
import '../../../../core/ui/app_design_tokens.dart';
import '../../../../core/ui/permission_action_controller.dart';
import '../../../../core/ui/ui_interaction_coordinator.dart';
import '../../../../core/widgets/app_feedback.dart';
import '../../../../core/widgets/app_transitions.dart';
import '../../../../core/widgets/app_buttons.dart';
import '../../application/playback_session_snapshot.dart';
import '../../application/playback_subtitle_service.dart';
import '../../application/subtitle_overlay_controller.dart';
import 'playlist_media_widgets.dart';
import 'playlist_progress_widgets.dart';
import '../../../../core/media/music_track.dart';
import '../../../library/presentation/library_providers.dart';
import 'playlist_shared_helpers.dart';
import 'session_detail_background.dart';
import 'session_detail_content.dart';
import 'session_detail_controls.dart';
import 'session_cover_transition.dart';

export 'session_detail_background.dart'
    show RenderSessionDetailBlurredCover, SessionDetailBlurredCoverSurface;

class SessionDetailScaffold extends ConsumerStatefulWidget {
  final ValueListenable<bool> transitionActive;
  final PlaybackSessionSnapshot session;
  final MusicTrack? track;
  final Future<String?> coverPathFuture;
  final String? initialCoverPath;
  final GlobalKey<SessionCoverAnchorState>? detailCoverKey;
  final ui.Image? coverPreview;
  final bool deferCoverOverlays;
  final VoidCallback onClose;
  final ValueNotifier<bool> segmentPanelExpandedNotifier;

  const SessionDetailScaffold({
    super.key,
    required this.transitionActive,
    required this.session,
    required this.track,
    required this.coverPathFuture,
    this.initialCoverPath,
    required this.onClose,
    this.detailCoverKey,
    this.coverPreview,
    this.deferCoverOverlays = false,
    required this.segmentPanelExpandedNotifier,
  });

  @override
  ConsumerState<SessionDetailScaffold> createState() =>
      _SessionDetailScaffoldState();
}

class _SessionDetailScaffoldState extends ConsumerState<SessionDetailScaffold>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  static const double _dragDismissThreshold = 110;
  static const double _dragDismissVelocity = 650;
  final Object _dragDismissInteraction = Object();
  final PermissionActionController _permissionActionController =
      PermissionActionController();
  late final PlaybackSubtitleService _subtitles;
  late bool _hasSubtitle;
  late final ValueNotifier<bool> _coverOverlaysVisible;
  late final String _subtitlePresenceCommitKey =
      'detail_subtitle_presence_${identityHashCode(this)}';
  late final AnimationController _dragResetController;
  Animation<double>? _dragResetAnimation;
  final ValueNotifier<double> _dragOffset = ValueNotifier(0);
  late final _dragBlur = Animation<double>.fromValueListenable(
    _dragOffset,
    transformer: (offset) => 1.0 - (offset / 320.0).clamp(0.0, 1.0),
  );
  bool _dragThresholdReached = false;
  bool _dragDismissClosing = false;
  bool _dragDismissCanStart = false;
  bool _dragDismissInteractionActive = false;
  bool _wasAllowVerticalDismiss = false;
  SessionDetailControls? _detailRoute;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = readAppRoute(context);
    _detailRoute = route is SessionDetailControls ? route : null;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _dragResetController =
        AnimationController(vsync: this, duration: kAppMotionStandard)
          ..addListener(() {
            final animation = _dragResetAnimation;
            if (animation != null && mounted) {
              _dragOffset.value = animation.value;
            }
          })
          ..addStatusListener((status) {
            if (status == AnimationStatus.completed && mounted) {
              _dragOffset.value = 0;
              _detailRoute?.endInteractiveDismiss();
            }
          });
    _subtitles = ref.read(playbackSubtitleServiceProvider)
      ..addListener(_handleSubtitlePresenceChanged);
    _hasSubtitle = _subtitles.hasKnownSubtitle(widget.session.currentTrackPath);
    // Offstage route measurement temporarily reports a completed animation.
    _coverOverlaysVisible = ValueNotifier<bool>(!widget.deferCoverOverlays);
    widget.transitionActive.addListener(_handleTransitionChanged);
  }

  @override
  void didUpdateWidget(covariant SessionDetailScaffold oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.transitionActive != widget.transitionActive) {
      oldWidget.transitionActive.removeListener(_handleTransitionChanged);
      widget.transitionActive.addListener(_handleTransitionChanged);
      _handleTransitionChanged();
    }
    // Metadata can add a remote subtitle URL without changing the track path.
    _hasSubtitle = _subtitles.hasKnownSubtitle(widget.session.currentTrackPath);
  }

  void _handleTransitionChanged() {
    // The flying cover paints above these overlays. Reveal them after landing,
    // then retain them so the route owns their fade on exit.
    if (!_coverOverlaysVisible.value && !widget.transitionActive.value) {
      _coverOverlaysVisible.value = true;
    }
    _handleSubtitlePresenceChanged();
  }

  void _handleSubtitlePresenceChanged() {
    // Generation progress and other tracks do not change this page's controls.
    if (widget.transitionActive.value ||
        _hasSubtitle ==
            _subtitles.hasKnownSubtitle(widget.session.currentTrackPath)) {
      return;
    }
    UiInteractionCoordinator.instance.scheduleCommit(
      key: _subtitlePresenceCommitKey,
      commit: () {
        if (!mounted || widget.transitionActive.value) return;
        final hasSubtitle = _subtitles.hasKnownSubtitle(
          widget.session.currentTrackPath,
        );
        if (_hasSubtitle != hasSubtitle) {
          setState(() => _hasSubtitle = hasSubtitle);
        }
      },
    );
  }

  @override
  void dispose() {
    _dragDismissInteractionActive = false;
    UiInteractionCoordinator.instance.cancelInteraction(
      _dragDismissInteraction,
    );
    _dragResetController.dispose();
    _dragOffset.dispose();
    _coverOverlaysVisible.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _subtitles.removeListener(_handleSubtitlePresenceChanged);
    widget.transitionActive.removeListener(_handleTransitionChanged);
    UiInteractionCoordinator.instance.cancelCommit(_subtitlePresenceCommitKey);
    _permissionActionController.dispose();
    super.dispose();
  }

  bool _shouldAllowDragDismissPointer(PointerEvent event) {
    return !widget.transitionActive.value &&
        !_dragDismissClosing &&
        !widget.segmentPanelExpandedNotifier.value &&
        !SessionProgressBar.isInteracting &&
        !SessionProgressBar.isInProgressOrBottomControlsZone(event.position);
  }

  void _handleDragDismissStart(DragStartDetails details) {
    if (widget.transitionActive.value ||
        _dragDismissClosing ||
        widget.segmentPanelExpandedNotifier.value ||
        SessionProgressBar.isInteracting ||
        SessionProgressBar.isInProgressOrBottomControlsZone(
          details.globalPosition,
        )) {
      _dragDismissCanStart = false;
      return;
    }
    _dragDismissCanStart = true;
    _dragResetController.stop();
  }

  void _handleDragDismissUpdate(DragUpdateDetails details) {
    if (!_dragDismissCanStart ||
        widget.transitionActive.value ||
        _dragDismissClosing ||
        (_dragOffset.value == 0 &&
            (widget.segmentPanelExpandedNotifier.value ||
                SessionProgressBar.isInteracting))) {
      return;
    }
    final delta = details.delta.dy;
    final offset = _dragOffset.value;
    final maxOffset = MediaQuery.sizeOf(context).height * 0.65;
    final double nextOffset;
    if (offset >= _dragDismissThreshold && delta > 0) {
      final overDrag = (offset - _dragDismissThreshold).clamp(0.0, 400.0);
      final damping = 1.0 + (overDrag / 180.0);
      nextOffset = (offset + delta / damping).clamp(0.0, maxOffset);
    } else {
      nextOffset = (offset + delta).clamp(0.0, maxOffset);
    }
    if (nextOffset == offset) return;
    if (nextOffset > 0 && offset == 0) {
      if (!_dragDismissInteractionActive) {
        _dragDismissInteractionActive = true;
        UiInteractionCoordinator.instance.beginInteraction(
          _dragDismissInteraction,
        );
      }
      _detailRoute?.beginInteractiveDismiss(_dragBlur);
    }
    final crossed = nextOffset >= _dragDismissThreshold;
    if (crossed != _dragThresholdReached) {
      _dragThresholdReached = crossed;
      if (crossed) {
        unawaited(
          AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection),
        );
      }
    }
    _dragOffset.value = nextOffset;
  }

  void _handleDragDismissEnd(DragEndDetails details) {
    final wasCanStart = _dragDismissCanStart;
    _dragDismissCanStart = false;
    if (_dragDismissInteractionActive) {
      _dragDismissInteractionActive = false;
      UiInteractionCoordinator.instance.endInteraction(_dragDismissInteraction);
    }
    if (!wasCanStart && _dragOffset.value == 0) {
      return;
    }
    if (widget.transitionActive.value || _dragDismissClosing) {
      _animateDragDismissBack();
      return;
    }
    final velocity = details.velocity.pixelsPerSecond.dy;
    final offset = _dragOffset.value;
    final shouldDismiss =
        offset >= _dragDismissThreshold ||
        (offset > 20 && velocity >= _dragDismissVelocity);
    if (shouldDismiss) {
      _dragDismissClosing = true;
      final detailRoute = _detailRoute;
      final viewportHeight = MediaQuery.sizeOf(context).height;
      if (detailRoute != null && viewportHeight > 0 && velocity > 0) {
        detailRoute.setExitReleaseVelocity(
          (velocity / viewportHeight).clamp(0.4, 6.0),
        );
      }
      widget.onClose();
      return;
    }
    _animateDragDismissBack(velocity: velocity);
  }

  void _handleDragDismissCancel({bool immediate = false}) {
    _dragDismissCanStart = false;
    if (_dragDismissInteractionActive) {
      _dragDismissInteractionActive = false;
      UiInteractionCoordinator.instance.endInteraction(_dragDismissInteraction);
    }
    _animateDragDismissBack(immediate: immediate);
  }

  void _animateDragDismissBack({double velocity = 0.0, bool immediate = false}) {
    _dragThresholdReached = false;
    final start = _dragOffset.value;
    if (start == 0) {
      _detailRoute?.endInteractiveDismiss();
      return;
    }
    if (immediate ||
        MediaQuery.disableAnimationsOf(context) ||
        !TickerMode.valuesOf(context).enabled) {
      _dragResetController.stop();
      _dragOffset.value = 0;
      _detailRoute?.endInteractiveDismiss();
      return;
    }
    final spring = SpringDescription.withDampingRatio(
      mass: 1.0,
      stiffness: 520.0,
      ratio: 0.92,
    );
    final normalizedVelocity = start > 0
        ? (-velocity / start).clamp(-8.0, 8.0)
        : 0.0;
    _dragResetAnimation = _dragResetController.drive(
      Tween<double>(begin: start, end: 0),
    );
    unawaited(
      _dragResetController.animateWith(
        SpringSimulation(
          spring,
          0.0,
          1.0,
          normalizedVelocity,
          tolerance: const Tolerance(velocity: 0.01),
        ),
      ),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_permissionActionController.handleAppResumed());
    }
  }

  Future<void> _toggleGlobalSubtitleDisplay(
    SubtitleSettingsNotifier notifier,
    SubtitleSettingsState settings,
    String sessionId,
  ) async {
    final isEnabling = !settings.isGlobalEnabled(sessionId);
    if (!isEnabling) {
      notifier.toggleGlobalSubtitles(sessionId);
      return;
    }
    if (!shouldRequestSubtitleOverlayPermission(
      isAndroid: Platform.isAndroid,
    )) {
      notifier.toggleGlobalSubtitles(sessionId);
      return;
    }

    final i18n = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(appLanguageProviderInstanceProvider);
    await _permissionActionController.ensureGrantedAndRun(
      context: context,
      title: i18n.tr('overlay_permission_title'),
      message: i18n.tr('overlay_permission_message'),
      confirmLabel: i18n.tr('go_settings'),
      cancelLabel: i18n.tr('cancel'),
      isGranted: ref.read(subtitleOverlayControllerProvider).canDrawOverlays,
      openSettings: ref
          .read(subtitleOverlayControllerProvider)
          .openOverlaySettings,
      onGranted: () async {
        notifier.toggleGlobalSubtitles(sessionId);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(appLanguageStateProvider);
    final session = widget.session;
    final i18n = ref.read(appLanguageProviderInstanceProvider);
    final coverPathFuture = widget.coverPathFuture;
    final onClose = widget.onClose;
    final isWindows = defaultTargetPlatform == TargetPlatform.windows;
    final isLandscape =
        isWindows || MediaQuery.orientationOf(context) == Orientation.landscape;
    final viewSize = MediaQuery.sizeOf(context);
    final phoneLandscape =
        !isWindows && isLandscape && viewSize.shortestSide < 600;
    final compactLandscape =
        isLandscape && (phoneLandscape || viewSize.height < 520);
    // Only landscape non-Windows layouts use left system padding; avoid
    // subscribing portrait detail to transient immersive-bar inset ticks.
    final landscapeLeftPadding = !isWindows && isLandscape
        ? MediaQuery.paddingOf(context).left
        : 0.0;
    final topCutoutInset = !isWindows && !isLandscape
        ? MediaQuery.displayFeaturesOf(context)
              .where(
                (feature) =>
                    feature.type == ui.DisplayFeatureType.cutout &&
                    feature.bounds.top <= 4,
              )
              .fold<double>(
                0.0,
                (maxBottom, feature) =>
                    math.max(maxBottom, feature.bounds.bottom),
              )
        : 0.0;
    // Portrait and Android landscape detail routes are immersive; ignore
    // transient status-bar insets while still clearing physical top cutouts.
    final portraitCoverTop = topCutoutInset > 0 ? topCutoutInset + 8.0 : 12.0;
    final closeButtonTop = isWindows
        ? WindowsWindowTitleBar.height + AppPageHeaderMetrics.padding.top
        : !isLandscape
        ? portraitCoverTop + AppSpacing.xs
        : phoneLandscape
        ? AppPageHeaderMetrics.padding.top
        : AppSpacing.sm;
    final closeButtonLeft = isWindows
        ? math.max(AppSpacing.xl, (viewSize.width - 1680.0) / 2)
        : !isLandscape
        ? AppSpacing.xl
        : landscapeLeftPadding + AppPageHeaderMetrics.padding.left;
    final landscapeContentTop = isWindows
        ? WindowsWindowTitleBar.height + (compactLandscape ? 8.0 : 16.0)
        : (phoneLandscape ? 12.0 : 20.0);
    final closeButtonSize = isWindows ? AppPageHeaderMetrics.buttonSize : 44.0;
    final closeButtonCorner = AppDesignTokens.of(
      context,
    ).iconButtonRadiusFor(closeButtonSize);
    final closeButton = DecoratedBox(
      key: const ValueKey('session_detail_close_overlay_plate'),
      decoration: BoxDecoration(
        shape: closeButtonCorner == null ? BoxShape.circle : BoxShape.rectangle,
        borderRadius: closeButtonCorner == null
            ? null
            : BorderRadius.circular(closeButtonCorner),
        color: Colors.black.withValues(alpha: 0.54),
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.24),
          width: 0.75,
        ),
      ),
      child: AppOverlayIconButton(
        key: const ValueKey('session_detail_close_button'),
        onPressed: onClose,
        tooltip: i18n.tr('close'),
        buttonSize: closeButtonSize,
        icon: const Icon(Icons.keyboard_arrow_down_rounded),
      ),
    );

    final track = widget.track;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final library = ref.read(libraryFacadeProvider);
    final allowVerticalDismiss = !isWindows && !isLandscape;
    if (_wasAllowVerticalDismiss && !allowVerticalDismiss) {
      _wasAllowVerticalDismiss = false;
      _dragDismissCanStart = false;
      if (_dragDismissInteractionActive || _dragOffset.value > 0) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !_wasAllowVerticalDismiss) {
            _handleDragDismissCancel(immediate: true);
          }
        });
      }
    } else {
      _wasAllowVerticalDismiss = allowVerticalDismiss;
    }
    Widget subtitleIndicator(bool visible) {
      final icon = Padding(
        padding: EdgeInsets.only(left: isLandscape ? 8 : 6),
        child: Tooltip(
          message: i18n.tr('subtitles'),
          child: Icon(
            Icons.subtitles_rounded,
            size: isLandscape && !compactLandscape ? 20 : 18,
          ),
        ),
      );
      if (MediaQuery.disableAnimationsOf(context)) {
        return visible ? icon : const SizedBox.shrink();
      }
      return TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: visible ? 1 : 0),
        duration: kAppFadeDuration,
        curve: kAppFadeCurve,
        child: icon,
        builder: (context, progress, child) => progress == 0
            ? const SizedBox.shrink()
            : ClipRect(
                child: Align(
                  alignment: Alignment.centerRight,
                  widthFactor: progress,
                  heightFactor: 1,
                  child: Opacity(opacity: progress, child: child),
                ),
              ),
      );
    }
    final content = Material(
      color: cs.surface,
      animationDuration: Duration.zero,
      child: Stack(
        fit: StackFit.expand,
        children: [
          SessionDetailBlurredCoverBackground(
            isDark: isDark,
            requestKey: (session.id, track?.path ?? session.currentTrackPath),
            coverPathFuture: coverPathFuture,
            initialCoverPath: widget.initialCoverPath,
            coverPreview: widget.coverPreview,
            onImageError:
                library.coverArtworkCacheService.reportArtworkReadFailure,
          ),
          // This route covers the drawn title bar; blank space moves the window.
          if (isWindows) const WindowsWindowDragArea(child: SizedBox.expand()),
          SafeArea(
            top: false,
            child: AppPageContentTransition(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  return Stack(
                    fit: StackFit.expand,
                    children: [
                      Positioned.fill(
                        key: const ValueKey('session_detail_content_layer'),
                        top: isLandscape ? 0 : portraitCoverTop,
                        child: ValueListenableBuilder<bool>(
                          valueListenable: _coverOverlaysVisible,
                          builder: (context, coverOverlaysVisible, _) {
                            final effectiveCoverPreview =
                                _detailRoute?.coverPreviewFor(
                                  session.currentTrackPath,
                                ) ??
                                widget.coverPreview;
                            final coverPreviewHighRes =
                                _detailRoute?.hasHighResCoverPreview(
                                  session.currentTrackPath,
                                ) ??
                                false;
                            final artworkWidget = SessionHeroArtwork(
                              key: ValueKey('artwork_${session.id}'),
                              session: session,
                              height: constraints.maxHeight,
                              track: track,
                              coverPathFuture: coverPathFuture,
                              initialCoverPath: widget.initialCoverPath,
                              coverAnchorKey: widget.detailCoverKey,
                              coverPreview: effectiveCoverPreview,
                              coverPreviewHighRes: coverPreviewHighRes,
                              coverLanded: coverOverlaysVisible,
                              // Keep the poster through entry while the native
                              // surface is still unmounted. Retain it for exit.
                              mountVideoSurface: coverOverlaysVisible,
                            );

                            final landscapeHorizontalPadding =
                                compactLandscape
                                ? 16.0
                                : isWindows
                                ? 36.0
                                : 28.0;
                            final detailPadding = EdgeInsets.fromLTRB(
                              isLandscape ? landscapeHorizontalPadding : 20,
                              isLandscape ? landscapeContentTop : 0,
                              isLandscape ? landscapeHorizontalPadding : 20,
                              isLandscape ? (compactLandscape ? 12 : 24) : 16,
                            );
                            return Consumer(
                              builder: (context, ref, _) {
                                final subtitleSettings = ref.watch(
                                  subtitleSettingsProvider.select(
                                    (state) => (
                                      state.isShowEnabled(session.id),
                                      state.isGlobalEnabled(session.id),
                                    ),
                                  ),
                                );
                                return SessionDetailContent(
                                  transitionActive: widget.transitionActive,
                                  showCoverOverlays: coverOverlaysVisible,
                                  session: session,
                                  segmentPanelExpandedNotifier:
                                      widget.segmentPanelExpandedNotifier,
                                  isLandscape: isLandscape,
                                  compactLandscape: compactLandscape,
                                  artworkWidget: artworkWidget,
                                  statusIndicators: subtitleIndicator(
                                    _hasSubtitle &&
                                        subtitleSettings.$1 &&
                                        subtitleSettings.$2,
                                  ),
                                  detailPadding: detailPadding,
                                  hasSubtitle: _hasSubtitle,
                                  subtitleEnabled: subtitleSettings.$1,
                                  subtitleGlobalEnabled: subtitleSettings.$2,
                                  onToggleSubtitle: _hasSubtitle
                                      ? () {
                                          ref
                                              .read(
                                                subtitleSettingsProvider.notifier,
                                              )
                                              .toggleShowSubtitles(session.id);
                                        }
                                      : null,
                                  onToggleGlobalSubtitle: () {
                                    final notifier = ref.read(
                                      subtitleSettingsProvider.notifier,
                                    );
                                    unawaited(
                                      _toggleGlobalSubtitleDisplay(
                                        notifier,
                                        ref.read(subtitleSettingsProvider),
                                        session.id,
                                      ),
                                    );
                                  },
                                );
                              },
                            );
                          },
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
          Positioned(
            top: closeButtonTop,
            left: closeButtonLeft,
            child: ValueListenableBuilder<bool>(
              valueListenable: _coverOverlaysVisible,
              child: closeButton,
              builder: (context, coverOverlaysVisible, child) =>
                  ValueListenableBuilder<bool>(
                    valueListenable: widget.segmentPanelExpandedNotifier,
                    child: child,
                    builder: (context, expanded, child) {
                      final visible = coverOverlaysVisible;
                      return IgnorePointer(
                        ignoring: !visible,
                        child: ExcludeFocus(
                          excluding: !visible,
                          child: ExcludeSemantics(
                            excluding: !visible,
                            child: AppAnimatedOpacity(
                              key: const ValueKey('session_detail_close_fade'),
                              opacity: visible ? 1 : 0,
                              duration: MediaQuery.disableAnimationsOf(context)
                                  ? Duration.zero
                                  : kAppMotionSlow,
                              curve: Curves.easeOutQuad,
                              child: AnimatedSwitcher(
                                duration: MediaQuery.disableAnimationsOf(context)
                                    ? Duration.zero
                                    : kAppMotionFast,
                                switchInCurve: Curves.easeOutCubic,
                                switchOutCurve: Curves.easeInCubic,
                                layoutBuilder:
                                    (currentChild, previousChildren) => Stack(
                                      alignment: Alignment.center,
                                      children: [
                                        for (final child in previousChildren)
                                          ExcludeFocus(
                                            child: ExcludeSemantics(
                                              child: IgnorePointer(
                                                child: child,
                                              ),
                                            ),
                                          ),
                                        ?currentChild,
                                      ],
                                    ),
                                child: isLandscape || expanded
                                    ? HeaderFloatingButton(
                                        key: const ValueKey(
                                          'session_detail_close_floating',
                                        ),
                                        child: IconButton(
                                          key: const ValueKey(
                                            'session_detail_close_button',
                                          ),
                                          onPressed: onClose,
                                          tooltip: i18n.tr('close'),
                                          color: sessionDetailForeground(
                                            cs,
                                            SessionDetailForegroundLevel.strong,
                                          ),
                                          icon: const Icon(
                                            Icons.keyboard_arrow_down_rounded,
                                          ),
                                        ),
                                      )
                                    : KeyedSubtree(
                                        key: const ValueKey(
                                          'session_detail_close_overlay',
                                        ),
                                        child: child!,
                                      ),
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
            ),
          ),
        ],
      ),
    );
    return RawGestureDetector(
      behavior: HitTestBehavior.translucent,
      gestures: allowVerticalDismiss
          ? <Type, GestureRecognizerFactory>{
              _DetailDismissVerticalDragGestureRecognizer:
                  GestureRecognizerFactoryWithHandlers<
                    _DetailDismissVerticalDragGestureRecognizer
                  >(
                    () => _DetailDismissVerticalDragGestureRecognizer(
                      shouldAllowPointer: _shouldAllowDragDismissPointer,
                      debugOwner: this,
                    ),
                    (instance) {
                      instance
                        ..shouldAllowPointer = _shouldAllowDragDismissPointer
                        ..onStart = _handleDragDismissStart
                        ..onUpdate = _handleDragDismissUpdate
                        ..onEnd = _handleDragDismissEnd
                        ..onCancel = _handleDragDismissCancel;
                    },
                  ),
            }
          : const <Type, GestureRecognizerFactory>{},
      child: ValueListenableBuilder<double>(
        valueListenable: _dragOffset,
        // Keep the subtitle scroll position and console state across drags and
        // orientation changes, and cache the full page inside ClipRRect so
        // animating the drag corner radius never repaints content.
        child: RepaintBoundary(
          key: const ValueKey('session_detail_content_cache'),
          child: content,
        ),
        builder: (context, offset, child) {
          const maxDragCornerRadius = 24.0;
          final effectiveOffset = allowVerticalDismiss ? offset : 0.0;
          final dragFraction = (effectiveOffset / 320.0).clamp(0.0, 1.0);
          return Transform.translate(
            offset: Offset(0, effectiveOffset),
            child: Transform.scale(
              scale: 1.0 - (0.045 * dragFraction),
              alignment: Alignment.topCenter,
              child: ClipRRect(
                clipBehavior: effectiveOffset > 0 ? Clip.antiAlias : Clip.none,
                borderRadius: BorderRadius.circular(
                  maxDragCornerRadius * dragFraction,
                ),
                child: child,
              ),
            ),
          );
        },
      ),
    );
  }
}

class _DetailDismissVerticalDragGestureRecognizer
    extends VerticalDragGestureRecognizer {
  _DetailDismissVerticalDragGestureRecognizer({
    required this.shouldAllowPointer,
    super.debugOwner,
  });

  bool Function(PointerEvent event) shouldAllowPointer;

  @override
  bool isPointerAllowed(PointerEvent event) {
    if (!shouldAllowPointer(event)) {
      return false;
    }
    return super.isPointerAllowed(event);
  }
}

import 'package:flutter/material.dart';
import '../../core/ui/ui_interaction_coordinator.dart';
import '../../core/widgets/app_glass_surface.dart';
import '../../core/widgets/app_transitions.dart';
import '../localization/app_language_provider.dart';
import 'app_dock_panel.dart';
import '../../features/player/application/playback_session_snapshot.dart';
import '../../features/player/presentation/active_session_carousel.dart';
import '../../features/player/presentation/playlist/session_detail_route.dart';

class MobileDockCapsuleContent extends StatefulWidget {
  const MobileDockCapsuleContent({
    super.key,
    required this.overlaySessions,
    required this.isPlaybackExpanded,
    required this.i18n,
    required this.mobilePlaybackGeometryKey,
    required this.onShowPlayback,
    required this.onShowDestinations,
    required this.onReportPlaybackCoverRect,
    required this.buildBottomBar,
    this.isPlaybackRaised = false,
    this.isPlaybackHidden = false,
    this.onTogglePlaybackRow,
    this.wrapDock,
  });

  final List<PlaybackSessionSnapshot> overlaySessions;
  final bool isPlaybackExpanded;
  final bool isPlaybackRaised;
  final bool isPlaybackHidden;
  final VoidCallback? onTogglePlaybackRow;
  final Widget Function(Widget dock, Animation<double> rowProgress)? wrapDock;
  final AppLanguageProvider i18n;
  final GlobalKey mobilePlaybackGeometryKey;
  final VoidCallback onShowPlayback;
  final VoidCallback onShowDestinations;
  final VoidCallback onReportPlaybackCoverRect;
  final Widget Function(
    BuildContext context, {
    required bool isPlaybackExpanded,
    required Animation<double> appearance,
    required Animation<double> expansion,
    required Animation<double> rowProgress,
    required double availableWidth,
    required VoidCallback onCurrentTap,
  })
  buildBottomBar;

  @override
  State<MobileDockCapsuleContent> createState() =>
      MobileDockCapsuleContentState();
}

class MobileDockCapsuleContentState extends State<MobileDockCapsuleContent>
    with TickerProviderStateMixin {
  late final AnimationController _appearanceController;
  late final CurvedAnimation _appearanceCurve;
  late final AnimationController _expandController;
  late final AnimationController _rowController;
  late final CurvedAnimation _rowCurve;
  late final Listenable _animationListenable;
  late bool _raisedTextLayout;
  late bool _expandedPlaybackLayout;

  bool get _shouldLockExpandedPlaybackWidth =>
      widget.isPlaybackExpanded ||
      widget.isPlaybackRaised ||
      _expandController.isAnimating ||
      _rowController.isAnimating ||
      _expandController.value > 0 ||
      _rowController.value > 0;

  static const rowTravel = kActiveSessionCarouselDockHeight;

  static double inlinePlaybackWidth(double width, double expansion) {
    const height = kActiveSessionCarouselDockHeight;
    final progress = kAppSpringCurve.transform(
      ((expansion - 0.25) / 0.5).clamp(0.0, 1.0),
    );
    return height + (width - height * 2).clamp(0.0, width) * progress;
  }

  List<PlaybackSessionSnapshot> _cachedSessions = const [];
  final Object _motionInteraction = Object();
  Object? _appearancePreparation;
  bool _tickerModeEnabled = true;
  bool _disableAnimations = false;

  static const Duration _appearanceDuration = Duration(milliseconds: 300);
  static const Duration _motionDuration = Duration(milliseconds: 340);

  @override
  void initState() {
    super.initState();
    final hasPlayback = widget.overlaySessions.isNotEmpty;
    if (hasPlayback) {
      _cachedSessions = widget.overlaySessions;
    }
    _raisedTextLayout = hasPlayback && widget.isPlaybackRaised;
    _expandedPlaybackLayout =
        hasPlayback && (widget.isPlaybackExpanded || widget.isPlaybackRaised);
    _appearanceController = AnimationController(
      vsync: this,
      duration: _appearanceDuration,
      value: hasPlayback ? 1.0 : 0.0,
    );
    _appearanceCurve = CurvedAnimation(
      parent: _appearanceController,
      curve: kAppSpringCurve,
      reverseCurve: Curves.easeInCubic,
    );
    _expandController = AnimationController(
      vsync: this,
      duration: _motionDuration,
      value: (hasPlayback && widget.isPlaybackExpanded) ? 1.0 : 0.0,
    );
    _rowController =
        AnimationController(
          vsync: this,
          duration: const Duration(milliseconds: 460),
          value: hasPlayback && widget.isPlaybackRaised ? 1 : 0,
        )..addStatusListener((status) {
          _syncMotionInteraction();
          if (status.isCompleted || status.isDismissed) {
            final raised = status.isCompleted;
            final expandedLayout = _shouldLockExpandedPlaybackWidth;
            if (raised != _raisedTextLayout ||
                expandedLayout != _expandedPlaybackLayout) {
              // Keep the existing text layout while the clip is moving.
              setState(() {
                _raisedTextLayout = raised;
                _expandedPlaybackLayout = expandedLayout;
              });
            }
          }
          widget.onReportPlaybackCoverRect();
        });
    _rowCurve = CurvedAnimation(
      parent: _rowController,
      curve: Curves.easeInOutSine,
    );
    _animationListenable = Listenable.merge([
      _appearanceCurve,
      _expandController,
      _rowController,
    ]);

    _appearanceController.addStatusListener((status) {
      _syncMotionInteraction();
      if (status == AnimationStatus.dismissed &&
          mounted &&
          widget.overlaySessions.isEmpty) {
        setState(() => _cachedSessions = const []);
        // Keep the upper row in place until the card has slid out.
        if (_disableAnimations) {
          _rowController.value = 0;
        } else {
          _rowController.reverse();
        }
      }
      widget.onReportPlaybackCoverRect();
    });
    _expandController.addStatusListener((_) {
      _syncMotionInteraction();
      final expandedLayout = _shouldLockExpandedPlaybackWidth;
      if (mounted && expandedLayout != _expandedPlaybackLayout) {
        setState(() => _expandedPlaybackLayout = expandedLayout);
      }
      widget.onReportPlaybackCoverRect();
    });
  }

  void _syncMotionInteraction() {
    final coordinator = UiInteractionCoordinator.instance;
    if (!_tickerModeEnabled || _disableAnimations) {
      coordinator.cancelInteraction(_motionInteraction);
    } else if (_appearancePreparation != null ||
        _appearanceController.isAnimating ||
        _expandController.isAnimating ||
        _rowController.isAnimating) {
      // Keep new image decodes out of the moving dock's frames. Already
      // decoded covers can still be reused by RetryingImage during motion.
      coordinator.beginInteraction(
        _motionInteraction,
        deferVisualUpdates: true,
      );
    } else {
      coordinator.cancelInteraction(_motionInteraction);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _tickerModeEnabled = TickerMode.valuesOf(context).enabled;
    _disableAnimations = MediaQuery.disableAnimationsOf(context);
    if (_disableAnimations) {
      _appearancePreparation = null;
      final hasPlayback = widget.overlaySessions.isNotEmpty;
      _appearanceController.value = hasPlayback ? 1 : 0;
      _rowController.value = hasPlayback && widget.isPlaybackRaised ? 1 : 0;
      _expandController.value = hasPlayback && widget.isPlaybackExpanded
          ? 1
          : 0;
      _raisedTextLayout = hasPlayback && widget.isPlaybackRaised;
      _expandedPlaybackLayout =
          hasPlayback && (widget.isPlaybackExpanded || widget.isPlaybackRaised);
    }
    _syncMotionInteraction();
  }

  @override
  void didUpdateWidget(covariant MobileDockCapsuleContent oldWidget) {
    super.didUpdateWidget(oldWidget);
    final hasPlayback = widget.overlaySessions.isNotEmpty;
    final hadPlayback = oldWidget.overlaySessions.isNotEmpty;
    // The routed card can start returning before the next frame. Lay out its
    // hidden landing card in place so the route never measures an entrance pose.
    final addedWhileHidden =
        hasPlayback && !hadPlayback && widget.isPlaybackHidden;

    final wasRaised =
        _cachedSessions.isNotEmpty && oldWidget.isPlaybackRaised;
    if (hasPlayback) {
      _cachedSessions = widget.overlaySessions;
    }

    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    _disableAnimations = disableAnimations;

    if (hasPlayback != hadPlayback) {
      _appearancePreparation = null;
      if (disableAnimations || addedWhileHidden) {
        _appearanceController.value = hasPlayback ? 1.0 : 0.0;
        if (!hasPlayback) {
          _cachedSessions = const [];
        }
      } else {
        if (hasPlayback) {
          if (_appearanceController.isDismissed) {
            _prepareAppearance();
          } else {
            _appearanceController.forward();
          }
        } else {
          _appearanceController.reverse();
          if (_appearanceController.isDismissed) _cachedSessions = const [];
        }
      }
      _syncMotionInteraction();
    }

    final raised = _cachedSessions.isNotEmpty && widget.isPlaybackRaised;
    if (raised != wasRaised) {
      // A new card starts offscreen in the selected row. Only a layout
      // toggle moves an already visible card between rows.
      if (disableAnimations || (raised && !hadPlayback)) {
        _rowController.value = raised ? 1 : 0;
      } else if (raised) {
        _rowController.forward();
      } else {
        _rowController.reverse();
      }
    }

    final isExpanded = hasPlayback && widget.isPlaybackExpanded;
    final wasExpanded = hadPlayback && oldWidget.isPlaybackExpanded;
    if (isExpanded != wasExpanded) {
      if (disableAnimations || addedWhileHidden) {
        _expandController.value = isExpanded ? 1.0 : 0.0;
      } else {
        if (isExpanded) {
          _expandController.forward();
        } else {
          _expandController.reverse();
        }
      }
    }
    _expandedPlaybackLayout = _shouldLockExpandedPlaybackWidth;
  }

  void _prepareAppearance() {
    final preparation = _appearancePreparation = Object();
    _syncMotionInteraction();
    // Mount and paint the offscreen card before starting its clock. A slow
    // first layout must not consume the visible entrance animation.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _appearancePreparation != preparation) return;
      _appearancePreparation = null;
      if (_disableAnimations || !_tickerModeEnabled) {
        _appearanceController.value = 1;
        _syncMotionInteraction();
      } else {
        _appearanceController.forward();
      }
    });
  }

  double _verticalDragDy = 0.0;

  void _handleVerticalDragStart(DragStartDetails _) {
    _verticalDragDy = 0.0;
  }

  void _handleVerticalDragUpdate(DragUpdateDetails details) {
    _verticalDragDy += details.delta.dy;
  }

  void _handleVerticalDragEnd(DragEndDetails details) {
    final toggle = widget.onTogglePlaybackRow;
    if (toggle == null) return;
    final velocity = details.primaryVelocity ?? 0.0;
    final dy = _verticalDragDy;
    _verticalDragDy = 0.0;
    final swipeUp = dy <= -26.0 || velocity <= -320.0;
    final swipeDown = dy >= 26.0 || velocity >= 320.0;
    if (!widget.isPlaybackRaised && swipeUp) {
      toggle();
    } else if (widget.isPlaybackRaised && swipeDown) {
      toggle();
    }
  }

  @override
  void dispose() {
    UiInteractionCoordinator.instance.cancelInteraction(_motionInteraction);
    _appearanceCurve.dispose();
    _appearanceController.dispose();
    _expandController.dispose();
    _rowCurve.dispose();
    _rowController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dock = LayoutBuilder(
      builder: (context, constraints) {
        // Safe-area and window changes can move the card without a dock animation.
        widget.onReportPlaybackCoverRect();
        final availableWidth = constraints.maxWidth;
        const compactWidth = kActiveSessionCarouselDockHeight;
        final inlineExpandedWidth = inlinePlaybackWidth(availableWidth, 1);
        final lockedPlaybackWidth = _raisedTextLayout
            ? availableWidth
            : inlineExpandedWidth;
        final playbackChild = _buildPlaybackChild(context, lockedPlaybackWidth);
        final navigationChild = widget.buildBottomBar(
          context,
          isPlaybackExpanded:
              widget.isPlaybackExpanded && !widget.isPlaybackRaised,
          appearance: _appearanceCurve,
          expansion: _expandController,
          rowProgress: _rowCurve,
          availableWidth: availableWidth,
          onCurrentTap: widget.onShowDestinations,
        );
        final navigationViewport = SizedBox.expand(
          key: const ValueKey<String>('mobile_dock_navigation'),
          child: ClipRect(
            child: OverflowBox(
              alignment: Alignment.centerRight,
              minWidth: availableWidth,
              maxWidth: availableWidth,
              child: RepaintBoundary(child: navigationChild),
            ),
          ),
        );
        final playbackViewport = playbackChild == null
            ? null
            : Visibility(
                visible: !widget.isPlaybackHidden,
                maintainSize: true,
                maintainAnimation: true,
                maintainState: true,
                child: TickerMode(
                  enabled: !widget.isPlaybackHidden,
                  child: RepaintBoundary(
                    child: SizedBox.expand(
                      key: const ValueKey<String>('mobile_dock_playback'),
                      child: SizedBox.expand(
                        key: widget.mobilePlaybackGeometryKey,
                        child: Semantics(
                          hint: widget.onTogglePlaybackRow != null
                              ? widget.i18n.tr('dock_toggle_layout_hint')
                              : null,
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onLongPress: widget.onTogglePlaybackRow,
                            onVerticalDragStart:
                                widget.onTogglePlaybackRow != null
                                ? _handleVerticalDragStart
                                : null,
                            onVerticalDragUpdate:
                                widget.onTogglePlaybackRow != null
                                ? _handleVerticalDragUpdate
                                : null,
                            onVerticalDragEnd:
                                widget.onTogglePlaybackRow != null
                                ? _handleVerticalDragEnd
                                : null,
                            child: AnimatedBuilder(
                              animation: _rowCurve,
                              // Lock carousel width to its target during
                              // collapsed <-> expanded clips so it does not
                              // relayout on every frame, and interpolate
                              // smoothly when shifting between inline-expanded
                              // and raised two-row widths so the play button
                              // never jumps at animation end.
                              child: playbackChild,
                              builder: (context, child) {
                                final layoutWidth = !_expandedPlaybackLayout
                                    ? compactWidth
                                    : (_rowController.isAnimating ||
                                          _rowController.value > 0)
                                    ? (_expandController.value == 0 &&
                                              !_expandController.isAnimating
                                          ? availableWidth
                                          : inlineExpandedWidth +
                                                (availableWidth -
                                                        inlineExpandedWidth) *
                                                    _rowCurve.value)
                                    : inlineExpandedWidth;
                                return ClipRRect(
                                  key: const ValueKey<String>(
                                    'mobile_dock_playback_viewport',
                                  ),
                                  borderRadius: BorderRadius.lerp(
                                    BorderRadius.circular(compactWidth / 2),
                                    BorderRadius.zero,
                                    _rowCurve.value,
                                  )!,
                                  child: OverflowBox(
                                    alignment: Alignment.centerLeft,
                                    minWidth: layoutWidth,
                                    maxWidth: layoutWidth,
                                    minHeight: compactWidth,
                                    maxHeight: compactWidth,
                                    child: child,
                                  ),
                                );
                              },
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              );
        return _MobileDockSurface(
          animation: _rowCurve,
          child: AnimatedBuilder(
            animation: _animationListenable,
            builder: (context, _) {
              final appearance = _appearanceCurve.value;
              final raised = _rowCurve.value;
              final lift = rowTravel * raised;
              final inlineWidth = inlinePlaybackWidth(
                availableWidth,
                _expandController.value,
              );
              final playbackWidth =
                  inlineWidth + (availableWidth - inlineWidth) * raised;
              final navigationOffset = inlineWidth * appearance * (1 - raised);
              final navigationWidth = availableWidth - navigationOffset;
              return SizedBox(
                height: compactWidth + lift,
                child: Stack(
                  children: [
                    Positioned(
                      right: 0,
                      bottom: 0,
                      width: navigationWidth,
                      height: compactWidth,
                      child: navigationViewport,
                    ),
                    if (playbackViewport != null)
                      Positioned(
                        left: -playbackWidth * (1 - appearance),
                        bottom: lift,
                        width: playbackWidth,
                        height: compactWidth,
                        child: playbackViewport,
                      ),
                  ],
                ),
              );
            },
          ),
        );
      },
    );
    return widget.wrapDock?.call(dock, _rowCurve) ?? dock;
  }

  Widget? _buildPlaybackChild(BuildContext context, double expandedWidth) {
    if (_cachedSessions.isEmpty) return null;
    return ActiveSessionCarousel(
      key: const ValueKey<String>('mobile_dock_carousel'),
      sessions: _cachedSessions,
      i18n: widget.i18n,
      viewportFraction: 1,
      expandedDockWidth: expandedWidth,
      retainDockPages: true,
      presentation: ActiveSessionCarouselPresentation.embedded,
      isPlaybackRaised: widget.isPlaybackRaised,
      onOpenSession: (sessionId, coverOrigin) {
        if (!widget.isPlaybackExpanded && !widget.isPlaybackRaised) {
          widget.onShowPlayback();
          return;
        }
        Navigator.of(context, rootNavigator: true).push(
          buildSessionDetailRoute(
            sessionId: sessionId,
            coverOrigin: coverOrigin,
          ),
        );
      },
    );
  }
}

// Only row changes resize the glass. Keep the original filter during
// horizontal motion and rebuild it only at the start and end of a resize.
class _MobileDockSurface extends StatusTransitionWidget {
  const _MobileDockSurface({required super.animation, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => AppDockPanel(
    key: const ValueKey<String>('mobile_bottom_capsule_surface'),
    radius: kActiveSessionCarouselDockHeight / 2,
    showTopHighlight: false,
    blurSigma: animation.isAnimating ? 8 : AppGlassSurface.defaultBlurSigma,
    child: child,
  );
}

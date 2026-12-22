import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import '../../core/ui/ui_interaction_coordinator.dart';
import '../../core/widgets/app_buttons.dart';
import '../../core/widgets/app_brand_icon.dart';
import '../../core/widgets/app_entry_ink_well.dart';
import '../../core/widgets/app_transitions.dart';
import '../../core/widgets/interaction_effects.dart';
import '../../core/widgets/moving_follower.dart';
import '../../core/widgets/sliding_selection_indicator.dart';
import '../localization/app_language_provider.dart';
import '../theme/app_design_tokens.dart';
import '../theme/app_styles.dart';
import '../../features/player/application/playback_session_snapshot.dart';
import '../../features/player/presentation/active_session_carousel.dart';
import '../../features/player/presentation/playlist/session_detail_route.dart';
import 'main_destination.dart';
import 'app_dock_panel.dart';

class DesktopMainNavigation extends StatefulWidget {
  const DesktopMainNavigation({
    super.key,
    required this.i18n,
    required this.overlaySessions,
    required this.destinations,
    required this.isMenuCollapsed,
    required this.activePageIndex,
    required this.menuIconKeys,
    required this.menuIconLinks,
    required this.collapseOffset,
    required this.onSwitchPage,
    required this.onToggleMenu,
    required this.playbackGeometryKey,
    required this.onReportPlaybackRect,
    this.expandAnimation,
    this.pageDragPosition,
    this.onOpenFloatingPlayer,
  });

  static const double landscapeCollapsedWidth = 80.0;
  static const double landscapeExpandedWidth = 260.0;
  static const double windowsExpandedWidth = 224.0;
  static const double windowsDestinationHeight = 56.0;
  static const double defaultDestinationHeight = 64.0;

  static double landscapeExpandedWidthFor(TargetPlatform platform) =>
      platform == TargetPlatform.windows
      ? windowsExpandedWidth
      : landscapeExpandedWidth;

  final AppLanguageProvider i18n;
  final List<PlaybackSessionSnapshot> overlaySessions;
  final List<MainDestination> destinations;
  final bool isMenuCollapsed;
  final Animation<double>? expandAnimation;
  final ValueListenable<int> activePageIndex;
  final ValueListenable<double?>? pageDragPosition;
  final List<GlobalKey> menuIconKeys;
  final List<LayerLink> menuIconLinks;
  final Offset Function(MainDestinationType source, MainDestinationType target)
  collapseOffset;
  final ValueChanged<int> onSwitchPage;
  final VoidCallback? onToggleMenu;
  final VoidCallback? onOpenFloatingPlayer;
  final GlobalKey playbackGeometryKey;
  final void Function({
    required bool dockCollapsed,
    required double dockAreaWidth,
    required double expandedDockWidth,
  })
  onReportPlaybackRect;

  @override
  State<DesktopMainNavigation> createState() => _DesktopMainNavigationState();
}

class _DesktopMainNavigationState extends State<DesktopMainNavigation>
    with TickerProviderStateMixin {
  static const double _landscapeCollapsedRailWidth = 64.0;
  static const double _portraitCollapsedWidth = 92.0;
  static const double _portraitExpandedWidth = 292.0;
  static const double _landscapeHorizontalPadding = 16.0;

  TargetPlatform _platform = defaultTargetPlatform;
  double get _landscapeExpandedWidth =>
      DesktopMainNavigation.landscapeExpandedWidthFor(_platform);
  double get _landscapeExpandedRailWidth =>
      _landscapeExpandedWidth - _landscapeHorizontalPadding;

  final Object _motionInteraction = Object();
  final GlobalKey _menuToggleKey = GlobalKey();
  final GlobalKey _railPaintKey = GlobalKey();
  final _railScroll = ValueNotifier(0.0);
  final _destinationStates = {
    for (final type in MainDestinationType.values)
      type: WidgetStatesController(),
  };
  AnimationController? _ownedWidthController;
  CurvedAnimation? _ownedWidthCurve;
  late Animation<double> _widthCurve;
  late Animation<double> _landscapeWidthAnimation;
  late Animation<double> _landscapeContainerWidthAnimation;
  late Animation<double> _portraitContainerWidthAnimation;
  late Animation<double> _landscapeLabelOpacity;
  late final AnimationController _collapseController;
  late final CurvedAnimation _collapseCurve;
  late final Animation<double> _inactiveFollowerOpacity;
  bool _motionActive = false;
  bool _tickerModeEnabled = true;
  bool _disableAnimations = false;
  bool? _landscapeLayout;
  late bool _expandedDockLayout;
  VoidCallback? _pendingReportPlaybackRect;

  bool get _shouldLockExpandedDockWidth =>
      !widget.isMenuCollapsed ||
      _widthCurve.isAnimating ||
      _widthCurve.value > 0;

  @override
  void initState() {
    super.initState();
    _expandedDockLayout = !widget.isMenuCollapsed;
    _attachWidthAnimation(widget.expandAnimation);
    _collapseController = AnimationController(
      vsync: this,
      duration: AppInteractionEffects.forPlatform(
        defaultTargetPlatform,
      ).navigationCollapseDuration,
      value: 0.0,
    );
    _collapseCurve = CurvedAnimation(
      parent: _collapseController,
      curve: kAppFadeCurve,
    );
    _inactiveFollowerOpacity = _collapseCurve.drive(
      Tween<double>(begin: 1.0, end: 0.0),
    );
  }

  void _rebuildWidthTweens() {
    _landscapeWidthAnimation = Tween<double>(
      begin: _landscapeCollapsedRailWidth,
      end: _landscapeExpandedRailWidth,
    ).animate(_widthCurve);
    _landscapeContainerWidthAnimation = Tween<double>(
      begin: DesktopMainNavigation.landscapeCollapsedWidth,
      end: _landscapeExpandedWidth,
    ).animate(_widthCurve);
    _portraitContainerWidthAnimation = Tween<double>(
      begin: _portraitCollapsedWidth,
      end: _portraitExpandedWidth,
    ).animate(_widthCurve);
    _landscapeLabelOpacity = _widthCurve.drive(
      CurveTween(curve: const Interval(0.35, 1.0)),
    );
  }

  void _attachWidthAnimation(Animation<double>? externalAnimation) {
    if (externalAnimation != null) {
      _widthCurve = externalAnimation;
    } else {
      final effects = AppInteractionEffects.forPlatform(_platform);
      final controller = AnimationController(
        vsync: this,
        duration: effects.navigationExpandDuration,
        reverseDuration: effects.navigationCollapseDuration,
        value: widget.isMenuCollapsed ? 0.0 : 1.0,
      );
      final curve = CurvedAnimation(
        parent: controller,
        curve: _platform == TargetPlatform.windows
            ? effects.overlayCurve
            : kAppSpringCurve,
        reverseCurve: effects.overlayReverseCurve,
      );
      _ownedWidthController = controller;
      _ownedWidthCurve = curve;
      _widthCurve = curve;
    }
    _rebuildWidthTweens();
    _widthCurve.addStatusListener(_handleWidthStatusChanged);
  }

  void _detachWidthAnimation() {
    _widthCurve.removeStatusListener(_handleWidthStatusChanged);
    _ownedWidthCurve?.dispose();
    _ownedWidthCurve = null;
    _ownedWidthController?.dispose();
    _ownedWidthController = null;
  }

  void _handleWidthStatusChanged(AnimationStatus status) {
    if (status == AnimationStatus.forward ||
        status == AnimationStatus.reverse) {
      if (!_motionActive && !_disableAnimations) {
        _motionActive = true;
        _syncMotionInteraction();
      }
      return;
    }
    if (status.isDismissed || status.isCompleted) {
      _finishMotion();
      _pendingReportPlaybackRect?.call();
      final expandedLayout = _shouldLockExpandedDockWidth;
      if (mounted &&
          widget.overlaySessions.isNotEmpty &&
          expandedLayout != _expandedDockLayout) {
        setState(() => _expandedDockLayout = expandedLayout);
      }
    }
  }

  void _syncCollapseAnimation() {
    final target = widget.isMenuCollapsed && _landscapeLayout == false
        ? 1.0
        : 0.0;
    if (_disableAnimations) {
      if (_collapseController.value != target ||
          _collapseController.isAnimating) {
        _collapseController.value = target;
      }
      return;
    }
    if (_collapseController.value != target ||
        _collapseController.isAnimating) {
      _collapseController.animateTo(target);
    }
  }

  void _syncWidthAnimation() {
    final controller = _ownedWidthController;
    if (controller == null) return;
    final target = widget.isMenuCollapsed ? 0.0 : 1.0;
    if (_disableAnimations) {
      if (controller.value != target || controller.isAnimating) {
        controller.value = target;
      }
      return;
    }
    if (controller.value != target || controller.isAnimating) {
      controller.animateTo(target);
    }
  }

  void _syncMotionInteraction() {
    final coordinator = UiInteractionCoordinator.instance;
    if (!_tickerModeEnabled || _disableAnimations) {
      coordinator.cancelInteraction(_motionInteraction);
    } else if (_motionActive) {
      coordinator.beginInteraction(_motionInteraction);
    } else {
      coordinator.cancelInteraction(_motionInteraction);
    }
  }

  @override
  void didUpdateWidget(covariant DesktopMainNavigation oldWidget) {
    super.didUpdateWidget(oldWidget);
    _disableAnimations = MediaQuery.disableAnimationsOf(context);
    if (oldWidget.expandAnimation != widget.expandAnimation) {
      _detachWidthAnimation();
      _attachWidthAnimation(widget.expandAnimation);
    }
    if (oldWidget.isMenuCollapsed != widget.isMenuCollapsed) {
      _syncWidthAnimation();
      _motionActive = !_disableAnimations && _widthCurve.isAnimating;
      _syncMotionInteraction();
      _syncCollapseAnimation();
    }
    _expandedDockLayout = _shouldLockExpandedDockWidth;
    final remaining = widget.destinations.map((item) => item.type).toSet();
    for (final item in oldWidget.destinations) {
      if (!remaining.contains(item.type)) {
        _clearDestinationFeedback(_destinationStates[item.type]!);
      }
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final platform = Theme.of(context).platform;
    final platformChanged = _platform != platform;
    _platform = platform;
    final effects = AppInteractionEffects.of(context);
    _collapseController.duration = effects.navigationCollapseDuration;
    _ownedWidthController
      ?..duration = effects.navigationExpandDuration
      ..reverseDuration = effects.navigationCollapseDuration;
    _ownedWidthCurve
      ?..curve = platform == TargetPlatform.windows
          ? effects.overlayCurve
          : kAppSpringCurve
      ..reverseCurve = effects.overlayReverseCurve;
    if (platformChanged) {
      _rebuildWidthTweens();
    }
    _tickerModeEnabled = TickerMode.valuesOf(context).enabled;
    _disableAnimations = MediaQuery.disableAnimationsOf(context);
    final landscape =
        defaultTargetPlatform == TargetPlatform.windows ||
        MediaQuery.orientationOf(context) == Orientation.landscape;
    if (_disableAnimations || _landscapeLayout != landscape) {
      _motionActive = false;
    }
    if (_landscapeLayout == true && !landscape) {
      _destinationStates.values.forEach(_clearDestinationFeedback);
    }
    _landscapeLayout = landscape;
    _syncWidthAnimation();
    _motionActive = !_disableAnimations && _widthCurve.isAnimating;
    _syncMotionInteraction();
    _syncCollapseAnimation();
    _expandedDockLayout = _shouldLockExpandedDockWidth;
  }

  @override
  void dispose() {
    _pendingReportPlaybackRect = null;
    UiInteractionCoordinator.instance.cancelInteraction(_motionInteraction);
    _detachWidthAnimation();
    _collapseCurve.dispose();
    _collapseController.dispose();
    _railScroll.dispose();
    for (final states in _destinationStates.values) {
      states.dispose();
    }
    super.dispose();
  }

  void _clearDestinationFeedback(WidgetStatesController states) {
    states.update(WidgetState.hovered, false);
    states.update(WidgetState.pressed, false);
  }

  @override
  Widget build(BuildContext context) {
    final DesktopMainNavigation(
      :i18n,
      :overlaySessions,
      :destinations,
      :isMenuCollapsed,
      :activePageIndex,
      :menuIconKeys,
      :menuIconLinks,
      :collapseOffset,
      :onSwitchPage,
      :onToggleMenu,
      :playbackGeometryKey,
      :onReportPlaybackRect,
    ) = widget;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isWindows = theme.platform == TargetPlatform.windows;
    final isLandscapeLayout =
        defaultTargetPlatform == TargetPlatform.windows ||
        MediaQuery.orientationOf(context) == Orientation.landscape;
    final double expandedWidth = isLandscapeLayout
        ? DesktopMainNavigation.landscapeExpandedWidthFor(theme.platform)
        : _portraitExpandedWidth;
    final double collapsedWidth = isLandscapeLayout
        ? DesktopMainNavigation.landscapeCollapsedWidth
        : _portraitCollapsedWidth;
    final double destinationHeight = isWindows
        ? DesktopMainNavigation.windowsDestinationHeight
        : DesktopMainNavigation.defaultDestinationHeight;
    final double slotHeight = isWindows ? 40.0 : 48.0;
    final double containerWidth = isMenuCollapsed
        ? collapsedWidth
        : expandedWidth;
    final horizontalPadding = isLandscapeLayout ? 16.0 : 20.0;
    final horizontalBorder = isLandscapeLayout ? 0.0 : 2.0;
    final railMinWidth = collapsedWidth - horizontalPadding - horizontalBorder;
    final railMinExtendedWidth =
        expandedWidth - horizontalPadding - horizontalBorder;
    final dockLeadingInset = isLandscapeLayout
        ? (railMinWidth - kActiveSessionCarouselDockHeight) / 2
        : 0.0;
    final expandedDockWidth = railMinExtendedWidth - dockLeadingInset;

    final sidebarColor = isLandscapeLayout
        ? landscapeNavigationBackground(cs)
        : cs.surfaceContainerLow;
    final tokens = AppDesignTokens.of(context);
    final showDivider = tokens.pureBlack || tokens.highContrast;
    final toggleLabel = i18n.tr(
      isMenuCollapsed ? 'sidebar_expand' : 'sidebar_collapse',
    );
    final indicatorColor = SlidingSelectionIndicator.fill(
      cs.primary,
      brightness: cs.brightness,
    );
    final sidebarDecoration = BoxDecoration(
      color: sidebarColor,
      borderRadius: isLandscapeLayout
          ? BorderRadius.zero
          : BorderRadius.circular(AppRadius.section),
      border: isLandscapeLayout
          ? (showDivider
                ? Border(
                    right: BorderSide(color: appOverlayBorderColor(cs, tokens)),
                  )
                : null)
          : Border.all(
              color: appOverlayBorderColor(cs, AppDesignTokens.of(context)),
            ),
    );
    if (overlaySessions.isEmpty) {
      _pendingReportPlaybackRect = null;
    }

    final sidebarContent = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: Builder(
            builder: (context) {
              Widget buildRail(
                ValueListenable<double>? landscapeWidthListenable,
              ) => ValueListenableBuilder<int>(
                valueListenable: activePageIndex,
                builder: (context, selectedIndex, _) {
                  final activeIndex = selectedIndex.clamp(
                    0,
                    destinations.length - 1,
                  );
                  Widget withIndicator(Widget rail) {
                    if (landscapeWidthListenable == null) return rail;
                    final indicator = RepaintBoundary(
                      child: SlidingSelectionIndicator(
                        index: activeIndex,
                        layoutKey: Object.hashAll(
                          destinations.map((item) => item.type),
                        ),
                        dragPosition: widget.pageDragPosition,
                        child: RepaintBoundary(child: rail),
                        builder: (context, position, child) => CustomPaint(
                          key: _railPaintKey,
                          painter: SlidingSelectionPainter(
                            containerKey: _railPaintKey,
                            position: position,
                            railWidth: landscapeWidthListenable,
                            railInset: railMinWidth - 48,
                            accentColor: cs.primary,
                            brightness: theme.brightness,
                            scrollOffset: _railScroll,
                            slots: [
                              for (final destination in destinations)
                                menuIconKeys[destination.type.index],
                            ],
                          ),
                          child: child,
                        ),
                      ),
                    );
                    return NotificationListener<ScrollNotification>(
                      key: const ValueKey('desktop_navigation_indicator'),
                      onNotification: (notification) {
                        _railScroll.value = notification.metrics.pixels;
                        return false;
                      },
                      child: indicator,
                    );
                  }

                  Widget buildDestinationFollower(int index) {
                    final item = destinations[index];
                    final selected = index == activeIndex;
                    final iconOffset = isLandscapeLayout
                        ? Offset(-(railMinWidth - 48) / 2, -8)
                        : Offset.zero;
                    final iconButton = _buildDestinationIcon(
                      landscapeWidthListenable: landscapeWidthListenable,
                      railMinWidth: railMinWidth,
                      destinationHeight: destinationHeight,
                      slotHeight: slotHeight,
                      isWindows: isWindows,
                      onPressed: () => onSwitchPage(index),
                      colorScheme: cs,
                      pointerStates: _destinationStates[item.type]!,
                      showPointerFill: isWindows || selected,

                      foregroundColor: selected
                          ? cs.primary
                          : cs.onSurfaceVariant,
                      icon: item.buildIcon(
                        key: ValueKey<String>(
                          'main_destination_${item.labelKey}',
                        ),
                        selected: selected,
                        size: selected ? 22 : 21,
                        color: landscapeWidthListenable == null
                            ? (selected ? cs.primary : cs.onSurfaceVariant)
                            : null,
                      ),
                    );
                    final travel = selected
                        ? Offset.zero
                        : collapseOffset(
                            item.type,
                            destinations[activeIndex].type,
                          );
                    // Keep one widget tree shape across selection changes so
                    // _DestinationPointerRow stays mounted and pointer hover
                    // or press states never orphan on tab switches.
                    return Positioned(
                      key: ValueKey(item.type),
                      left: 0,
                      top: 0,
                      child: MovingFollower(
                        link: menuIconLinks[item.type.index],
                        position: _collapseCurve,
                        travel: travel,
                        offset: iconOffset,
                        child: FadeTransition(
                          opacity: selected
                              ? kAlwaysCompleteAnimation
                              : _inactiveFollowerOpacity,
                          child: iconButton,
                        ),
                      ),
                    );
                  }

                  return Theme(
                    data: Theme.of(context).copyWith(
                      splashFactory: NoSplash.splashFactory,
                      highlightColor: Colors.transparent,
                      // NavigationRail derives its pointer ink from primary.
                      colorScheme: cs.copyWith(primary: Colors.transparent),
                      navigationRailTheme: Theme.of(context).navigationRailTheme
                          .copyWith(
                            indicatorShape: const CircleBorder(),
                            indicatorColor: indicatorColor,
                          ),
                    ),
                    child: Stack(
                      children: [
                        withIndicator(
                          NavigationRail(
                            scrollable: isLandscapeLayout,
                            // Its internal controllers have no duration option.
                            // Recreate only reduced motion states at their final
                            // layout so they stay aligned with the snapped shell.
                            key: _disableAnimations
                                ? ValueKey((isMenuCollapsed, activeIndex))
                                : null,
                            backgroundColor: Colors.transparent,
                            selectedIndex: activeIndex,
                            onDestinationSelected: (index) {
                              final iconKey =
                                  menuIconKeys[destinations[index].type.index];
                              final iconContext = iconKey.currentContext;
                              final restoreFocus =
                                  _disableAnimations &&
                                  iconContext != null &&
                                  Focus.of(iconContext).hasPrimaryFocus;
                              onSwitchPage(index);
                              if (restoreFocus) {
                                // Recreating the rail disposes its internal focus nodes.
                                WidgetsBinding.instance.addPostFrameCallback((
                                  _,
                                ) {
                                  final nextContext = iconKey.currentContext;
                                  if (mounted && nextContext != null) {
                                    Focus.of(nextContext).requestFocus();
                                  }
                                });
                              }
                            },
                            extended: isLandscapeLayout || !isMenuCollapsed,
                            minWidth: railMinWidth,
                            minExtendedWidth: railMinExtendedWidth,
                            useIndicator: !isLandscapeLayout,
                            groupAlignment: -1.0,
                            leading: isLandscapeLayout
                                ? Container(
                                    alignment: Alignment.centerLeft,
                                    child: SizedBox(
                                      width: railMinWidth,
                                      child: Center(
                                        child: Theme(
                                          data: Theme.of(
                                            context,
                                          ).copyWith(colorScheme: cs),
                                          child: IconButton(
                                            key: _menuToggleKey,
                                            tooltip: toggleLabel,
                                            style: appIconButtonStyle(
                                              IconButton.styleFrom(
                                                shape: const CircleBorder(),
                                                fixedSize: const Size.square(
                                                  48,
                                                ),
                                              ),
                                            ),
                                            icon: Icon(
                                              isMenuCollapsed
                                                  ? Icons.menu_rounded
                                                  : Icons.menu_open_rounded,
                                            ),
                                            onPressed: onToggleMenu,
                                          ),
                                        ),
                                      ),
                                    ),
                                  )
                                : Container(
                                    alignment: isMenuCollapsed
                                        ? Alignment.center
                                        : Alignment.centerLeft,
                                    child: Padding(
                                      padding: EdgeInsets.only(
                                        left: isMenuCollapsed ? 0 : 6,
                                      ),
                                      child: isMenuCollapsed
                                          ? Theme(
                                              data: Theme.of(
                                                context,
                                              ).copyWith(colorScheme: cs),
                                              child: IconButton(
                                                key: _menuToggleKey,
                                                tooltip: toggleLabel,
                                                style: appIconButtonStyle(
                                                  IconButton.styleFrom(
                                                    shape: const CircleBorder(),
                                                  ),
                                                ),
                                                icon: const Icon(
                                                  Icons.menu_rounded,
                                                ),
                                                onPressed: onToggleMenu,
                                              ),
                                            )
                                          : Row(
                                              children: [
                                                Container(
                                                  width: 38,
                                                  height: 38,
                                                  decoration: BoxDecoration(
                                                    color: cs.primaryContainer,
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                          AppRadius.medium,
                                                        ),
                                                  ),
                                                  child: const AppBrandIcon(
                                                    size: 38,
                                                  ),
                                                ),
                                                const SizedBox(
                                                  width: AppSpacing.sm,
                                                ),
                                                Expanded(
                                                  child: Text(
                                                    i18n.tr('app_title'),
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: Theme.of(context)
                                                        .textTheme
                                                        .titleMedium
                                                        ?.copyWith(
                                                          fontWeight:
                                                              FontWeight.w800,
                                                        ),
                                                  ),
                                                ),
                                                Theme(
                                                  data: Theme.of(
                                                    context,
                                                  ).copyWith(colorScheme: cs),
                                                  child: IconButton(
                                                    key: _menuToggleKey,
                                                    tooltip: toggleLabel,
                                                    style: appIconButtonStyle(
                                                      IconButton.styleFrom(
                                                        shape:
                                                            const CircleBorder(),
                                                      ),
                                                    ),
                                                    icon: const Icon(
                                                      Icons.menu_open_rounded,
                                                    ),
                                                    onPressed: onToggleMenu,
                                                  ),
                                                ),
                                              ],
                                            ),
                                    ),
                                  ),
                            destinations: destinations.asMap().entries.map((
                              entry,
                            ) {
                              final index = entry.key;
                              final item = entry.value;
                              final isSelected = activeIndex == index;
                              final label = i18n.tr(item.labelKey);
                              final labelStyle = isSelected
                                  ? TextStyle(
                                      color: cs.primary,
                                      fontWeight: isWindows
                                          ? FontWeight.w600
                                          : FontWeight.w700,
                                    )
                                  : null;

                              Widget iconTarget(bool selected) {
                                final target = CompositedTransformTarget(
                                  key: menuIconKeys[item.type.index],
                                  link: menuIconLinks[item.type.index],
                                  child: SizedBox(
                                    width: isLandscapeLayout
                                        ? 48
                                        : (selected ? 22 : 21),
                                    height: isLandscapeLayout
                                        ? slotHeight
                                        : (selected ? 22 : 21),
                                    child:
                                        isWindows &&
                                            landscapeWidthListenable != null
                                        ? Builder(
                                            builder: (context) {
                                              if (!Focus.of(context).hasFocus) {
                                                return const SizedBox.shrink();
                                              }
                                              return ValueListenableBuilder<
                                                double
                                              >(
                                                valueListenable:
                                                    landscapeWidthListenable,
                                                builder: (context, width, _) {
                                                  final pillWidth =
                                                      width - railMinWidth + 48;
                                                  return OverflowBox(
                                                    alignment:
                                                        Alignment.centerLeft,
                                                    minWidth: pillWidth,
                                                    maxWidth: pillWidth,
                                                    child: DecoratedBox(
                                                      decoration:
                                                          ShapeDecoration(
                                                            shape: StadiumBorder(
                                                              side: BorderSide(
                                                                color:
                                                                    cs.primary,
                                                                width: 2,
                                                              ),
                                                            ),
                                                          ),
                                                      child:
                                                          const SizedBox.expand(),
                                                    ),
                                                  );
                                                },
                                              );
                                            },
                                          )
                                        : null,
                                  ),
                                );
                                return isMenuCollapsed
                                    ? Tooltip(message: label, child: target)
                                    : target;
                              }

                              final states = _destinationStates[item.type]!;
                              final text = AppButtonText(
                                states: states,
                                hoverOnAndroid: true,
                                label: label,
                                style: labelStyle,
                                accentColor: cs.primary,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              );
                              return NavigationRailDestination(
                                icon: iconTarget(false),
                                selectedIcon: iconTarget(true),
                                label: landscapeWidthListenable != null
                                    ? SizedBox(
                                        height: slotHeight,
                                        child: Align(
                                          alignment:
                                              AlignmentDirectional.centerStart,
                                          widthFactor: 1,
                                          child: FadeTransition(
                                            opacity: _landscapeLabelOpacity,
                                            alwaysIncludeSemantics: true,
                                            child: text,
                                          ),
                                        ),
                                      )
                                    : AppButtonPointerRegion(
                                        statesController: states,
                                        builder: (context, _) => text,
                                      ),
                              );
                            }).toList(),
                          ),
                        ),
                        Positioned.fill(
                          child: IgnorePointer(
                            ignoring: !isLandscapeLayout,
                            child: ExcludeFocus(
                              child: ExcludeSemantics(
                                child: Stack(
                                  children: [
                                    for (final index in [
                                      for (
                                        var i = 0;
                                        i < destinations.length;
                                        i++
                                      )
                                        if (i != activeIndex) i,
                                      activeIndex,
                                    ])
                                      buildDestinationFollower(index),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              );

              if (!isLandscapeLayout) {
                final portraitRailWidth = isMenuCollapsed
                    ? railMinWidth
                    : railMinExtendedWidth;
                return ClipRect(
                  child: OverflowBox(
                    alignment: Alignment.topLeft,
                    minWidth: portraitRailWidth,
                    maxWidth: portraitRailWidth,
                    child: buildRail(null),
                  ),
                );
              }
              return ClipRect(
                key: const ValueKey('landscape_navigation_viewport'),
                // Keep the rail laid out at full width so its icon
                // column never moves as the shell width animates.
                child: OverflowBox(
                  alignment: Alignment.topLeft,
                  minWidth: railMinExtendedWidth,
                  maxWidth: railMinExtendedWidth,
                  child: buildRail(_landscapeWidthAnimation),
                ),
              );
            },
          ),
        ),
        if (isWindows)
          Builder(
            builder: (context) {
              final pillInset = (railMinWidth - 48) / 2;
              final expandedPillWidth = math.max(
                48.0,
                railMinExtendedWidth - pillInset * 2,
              );
              final enabled = widget.onOpenFloatingPlayer != null;
              final foreground = enabled
                  ? cs.onSurfaceVariant
                  : cs.onSurface.withValues(alpha: 0.38);
              final label = i18n.tr('open_floating_player');
              Widget buildPill(double width) {
                final pillWidth = (width - railMinWidth + 48).clamp(
                  48.0,
                  expandedPillWidth,
                );
                final button = Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Padding(
                    padding: EdgeInsetsDirectional.only(start: pillInset),
                    child: SizedBox(
                      width: pillWidth,
                      height: 44,
                      child: Material(
                        type: MaterialType.transparency,
                        child: AppEntryInkWell(
                          key: const ValueKey('open_floating_player'),
                          borderRadius: BorderRadius.circular(
                            tokens.radiusCapsule,
                          ),
                          onTap: widget.onOpenFloatingPlayer,
                          child: ClipRect(
                            child: OverflowBox(
                              alignment: AlignmentDirectional.centerStart,
                              minWidth: expandedPillWidth,
                              maxWidth: expandedPillWidth,
                              child: Row(
                                children: [
                                  SizedBox(
                                    width: 48,
                                    child: Center(
                                      child: Icon(
                                        Icons.picture_in_picture_alt_rounded,
                                        size: 20,
                                        color: foreground,
                                      ),
                                    ),
                                  ),
                                  Expanded(
                                    child: FadeTransition(
                                      opacity: isLandscapeLayout
                                          ? _landscapeLabelOpacity
                                          : AlwaysStoppedAnimation<double>(
                                              isMenuCollapsed ? 0.0 : 1.0,
                                            ),
                                      child: Padding(
                                        padding: const EdgeInsets.only(
                                          right: 12,
                                        ),
                                        child: Text(
                                          label,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: Theme.of(context)
                                              .textTheme
                                              .bodyMedium
                                              ?.copyWith(
                                                color: foreground,
                                                fontWeight: FontWeight.w500,
                                              ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                );
                return isMenuCollapsed
                    ? Tooltip(message: label, child: button)
                    : button;
              }

              if (!isLandscapeLayout) {
                return buildPill(
                  isMenuCollapsed ? railMinWidth : railMinExtendedWidth,
                );
              }
              return ValueListenableBuilder<double>(
                valueListenable: _landscapeWidthAnimation,
                builder: (context, width, _) => buildPill(width),
              );
            },
          ),
        if (overlaySessions.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.sm),
            child: Builder(
              builder: (context) {
                final collapsedLeadingInset = isLandscapeLayout
                    ? dockLeadingInset
                    : (railMinWidth - kActiveSessionCarouselDockHeight) / 2;
                final dockLayoutWidth = _expandedDockLayout
                    ? expandedDockWidth
                    : kActiveSessionCarouselDockHeight;
                final dockPanel = RepaintBoundary(
                  child: AppDockPanel(
                    showTopHighlight: false,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(
                        kActiveSessionCarouselDockHeight / 2,
                      ),
                      child: OverflowBox(
                        alignment: Alignment.centerLeft,
                        minWidth: dockLayoutWidth,
                        maxWidth: dockLayoutWidth,
                        minHeight: kActiveSessionCarouselDockHeight,
                        maxHeight: kActiveSessionCarouselDockHeight,
                        child: ActiveSessionCarousel(
                          sessions: overlaySessions,
                          i18n: i18n,
                          viewportFraction: 1,
                          expandedDockWidth: expandedDockWidth,
                          retainDockPages: true,
                          presentation:
                              ActiveSessionCarouselPresentation.embedded,
                          onOpenSession: (sessionId, coverOrigin) {
                            Navigator.of(context, rootNavigator: true).push(
                              buildSessionDetailRoute(
                                sessionId: sessionId,
                                coverOrigin: coverOrigin,
                              ),
                            );
                          },
                        ),
                      ),
                    ),
                  ),
                );
                return LayoutBuilder(
                  builder: (context, constraints) {
                    void reportPlaybackRect() {
                      onReportPlaybackRect(
                        dockCollapsed: isMenuCollapsed,
                        dockAreaWidth: constraints.maxWidth,
                        expandedDockWidth: expandedDockWidth,
                      );
                    }

                    _pendingReportPlaybackRect = reportPlaybackRect;
                    reportPlaybackRect();
                    return SizedBox(
                      height: kActiveSessionCarouselDockHeight,
                      child: CustomSingleChildLayout(
                        delegate: _PlaybackDockLayout(
                          _widthCurve,
                          expandedDockWidth,
                          collapsedLeadingInset,
                          dockLeadingInset,
                        ),
                        child: SizedBox(
                          key: playbackGeometryKey,
                          child: dockPanel,
                        ),
                      ),
                    );
                  },
                );
              },
            ),
          ),
      ],
    );
    // Animate the landscape shell width directly so the adjacent page expands
    // and contracts in lockstep with the rail, dock, and pane outline. Wide
    // portrait keeps a snapped outer slot and overlays the sidebar animation.
    final Widget sidebar = isLandscapeLayout
        ? ValueListenableBuilder<double>(
            valueListenable: _landscapeContainerWidthAnimation,
            child: sidebarContent,
            builder: (context, animatedWidth, child) => Container(
              key: const ValueKey<bool>(true),
              width: animatedWidth,
              padding: const EdgeInsets.all(8),
              decoration: sidebarDecoration,
              child: child,
            ),
          )
        : Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.md,
              18,
              AppSpacing.xs,
              18,
            ),
            child: SizedBox(
              width: containerWidth,
              child: Align(
                alignment: Alignment.topLeft,
                child: ValueListenableBuilder<double>(
                  valueListenable: _portraitContainerWidthAnimation,
                  child: sidebarContent,
                  builder: (context, animatedWidth, child) => OverflowBox(
                    alignment: Alignment.topLeft,
                    minWidth: animatedWidth,
                    maxWidth: animatedWidth,
                    child: Container(
                      key: const ValueKey<bool>(false),
                      width: animatedWidth,
                      padding: const EdgeInsets.all(10),
                      decoration: sidebarDecoration,
                      child: child,
                    ),
                  ),
                ),
              ),
            ),
          );
    return Listener(behavior: HitTestBehavior.opaque, child: sidebar);
  }

  void _finishMotion() {
    _motionActive = false;
    _syncMotionInteraction();
  }

  Widget _buildDestinationIcon({
    required ValueListenable<double>? landscapeWidthListenable,
    required double railMinWidth,
    required double destinationHeight,
    required double slotHeight,
    required bool isWindows,
    required ColorScheme colorScheme,
    required WidgetStatesController pointerStates,
    required bool showPointerFill,
    required Color foregroundColor,
    required Widget icon,
    required VoidCallback onPressed,
  }) {
    if (landscapeWidthListenable == null) return icon;
    final style = IconButton.styleFrom(
      fixedSize: Size(48, slotHeight),
      shape: isWindows ? const StadiumBorder() : const CircleBorder(),
      foregroundColor: foregroundColor,
    );
    return Theme(
      data: Theme.of(context).copyWith(colorScheme: colorScheme),
      child: _DestinationPointerRow(
        landscapeWidthListenable: landscapeWidthListenable,
        railMinWidth: railMinWidth,
        rowHeight: destinationHeight,
        pointerStates: pointerStates,
        showPointerFill: showPointerFill,
        onPressed: onPressed,
        iconButton: IconButton(
          style: showPointerFill || widget.isMenuCollapsed
              ? appIconButtonStyle(style, pointerStates)
              : style,
          onPressed: onPressed,
          icon: icon,
        ),
      ),
    );
  }
}

class _DestinationPointerRow extends StatelessWidget {
  const _DestinationPointerRow({
    required this.landscapeWidthListenable,
    required this.railMinWidth,
    required this.rowHeight,
    required this.pointerStates,
    required this.showPointerFill,
    required this.onPressed,
    required this.iconButton,
  });

  final ValueListenable<double> landscapeWidthListenable;
  final double railMinWidth;
  final double rowHeight;
  final WidgetStatesController pointerStates;
  final bool showPointerFill;
  final VoidCallback onPressed;
  final Widget iconButton;

  @override
  Widget build(BuildContext context) {
    const capsule = StadiumBorder();
    final colors = Theme.of(context).colorScheme;
    final inset = (railMinWidth - 48) / 2;
    final icon = Align(alignment: Alignment.centerLeft, child: iconButton);
    final interactiveRow = AppButtonPointerRegion(
      statesController: pointerStates,
      cursor: SystemMouseCursors.click,
      opaque: false,
      builder: (context, states) => GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTap: onPressed,
        child: IgnorePointer(
          child: ValueListenableBuilder<Set<WidgetState>>(
            valueListenable: states,
            child: icon,
            builder: (context, value, child) => DecoratedBox(
              decoration: ShapeDecoration(
                shape: capsule,
                color: appSurfaceHighlight(
                  colors,
                  Colors.transparent,
                  pressed:
                      showPointerFill && value.contains(WidgetState.pressed),
                  hovered:
                      showPointerFill && value.contains(WidgetState.hovered),
                ),
              ),
              child: child,
            ),
          ),
        ),
      ),
    );
    return ValueListenableBuilder<double>(
      valueListenable: landscapeWidthListenable,
      child: interactiveRow,
      builder: (context, landscapeWidth, child) => SizedBox(
        width: landscapeWidth,
        height: rowHeight,
        child: MouseRegion(
          cursor: SystemMouseCursors.basic,
          opaque: false,
          hitTestBehavior: HitTestBehavior.translucent,
          child: GestureDetector(
            // Consume taps in the margins before the rectangular rail
            // destination can activate. Let its scroll view receive drags.
            behavior: HitTestBehavior.translucent,
            onTap: () {},
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: inset, vertical: 8),
              child: ClipPath(
                clipper: landscapeWidth > railMinWidth
                    ? const ShapeBorderClipper(shape: capsule)
                    : null,
                clipBehavior: Clip.none,
                child: child,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PlaybackDockLayout extends SingleChildLayoutDelegate {
  _PlaybackDockLayout(
    this.progress,
    this.expandedWidth,
    this.collapsedInset,
    this.expandedInset,
  ) : super(relayout: progress);

  final Animation<double> progress;
  final double expandedWidth;
  final double collapsedInset;
  final double expandedInset;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints.tightFor(
        width: lerpDouble(
          kActiveSessionCarouselDockHeight,
          expandedWidth,
          progress.value,
        ),
        height: kActiveSessionCarouselDockHeight,
      );

  @override
  Offset getPositionForChild(Size size, Size childSize) => Offset(
    lerpDouble(collapsedInset, expandedInset, progress.value)!,
    (size.height - childSize.height) / 2,
  );

  @override
  bool shouldRelayout(_PlaybackDockLayout oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.expandedWidth != expandedWidth ||
      oldDelegate.collapsedInset != collapsedInset ||
      oldDelegate.expandedInset != expandedInset;
}

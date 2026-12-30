import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../localization/app_language_en.dart';
import '../localization/app_language_ja.dart';
import '../localization/app_language_zh.dart';
import '../state/app_runtime_providers.dart';
import '../theme/app_styles.dart';
import '../theme/app_design_tokens.dart';
import '../../core/ui/ui_interaction_coordinator.dart';
import '../../core/widgets/app_transitions.dart';
import '../../core/widgets/interaction_effects.dart';
import 'playback_dock_geometry.dart';
import 'work_detail_navigation.dart';
import 'main_tab_state_mixin.dart';
import 'routed_playback_dock_host.dart';

class MainContentNavigator extends StatefulWidget {
  const MainContentNavigator({
    super.key,
    required this.navigation,
    required this.isLandscape,
    this.isDesktop,
    required this.child,
    this.geometry,
    this.navigatorKey,
    this.observer,
    this.backgroundColor,
  });

  final WorkDetailNavigation navigation;
  final bool isLandscape;
  final bool? isDesktop;
  final Widget child;
  final PlaybackDockGeometryController? geometry;
  final GlobalKey<NavigatorState>? navigatorKey;
  final NavigatorObserver? observer;
  final Color? backgroundColor;

  @override
  State<MainContentNavigator> createState() => _MainContentNavigatorState();
}

class _MainContentNavigatorState extends State<MainContentNavigator> {
  final _interactionObserver = UiInteractionNavigatorObserver();

  @override
  void dispose() {
    _interactionObserver.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => WorkDetailNavigationScope(
    navigation: widget.navigation,
    isLandscape: widget.isLandscape,
    child: ClipRect(
      child: RoutedPlaybackDockHost(
        navigatorKey:
            widget.navigatorKey ?? widget.navigation.contentNavigatorKey,
        playbackNavigatorKey: widget.navigation.rootNavigatorKey,
        geometry: widget.geometry,
        enabled: !(widget.isDesktop ?? widget.isLandscape),
        menuDismiss: widget.navigation.menuDismiss,
        backgroundColor: widget.backgroundColor,
        builder: (context, observer, geometry, wrapNavigator) => wrapNavigator(
          context,
          Navigator(
            key: widget.navigatorKey ?? widget.navigation.contentNavigatorKey,
            observers: [
              widget.observer ?? widget.navigation.contentObserver,
              observer,
              _interactionObserver,
            ],
            pages: [
              MaterialPage<void>(
                key: const ValueKey('main_content_home'),
                child: widget.child,
              ),
            ],
            onDidRemovePage: (_) {},
          ),
        ),
      ),
    ),
  );
}

class WorkDetailPane extends StatefulWidget {
  static const mainWidthFraction = 5 / 8;
  static const detailWidthFraction = 3 / 8;
  static const _dividerWidth = 1.0;

  static (double, double) _detailWidthBoundsFor(double available) {
    // Keep both pages usable in compact windows while leaving room to resize.
    final minDetail = math.min(
      620.0,
      math.max(available * 0.30, math.min(300.0, available * 0.35)),
    );
    final minMain = math.max(
      available * 0.45,
      math.min(360.0, available * 0.50),
    );
    return (minDetail, available - minMain);
  }

  static double detailPaneWidthFor(
    double contentWidth, {
    double? detailFraction,
  }) {
    final available = math.max(0.0, contentWidth - WorkDetailPane._dividerWidth);
    if (detailFraction != null) {
      final (min, max) = _detailWidthBoundsFor(available);
      return (available * detailFraction).clamp(min, max);
    }
    final proportional = available * detailWidthFraction;
    if (available > 1200) {
      return math.min(proportional, 620.0);
    }
    if (available <= 560) return proportional;
    final targetMinUsable = math.min(340.0, available * 0.48);
    final t = ((available - 560.0) / 140.0).clamp(0.0, 1.0);
    final smoothMinUsable = proportional + (targetMinUsable - proportional) * t;
    return math.max(proportional, smoothMinUsable).clamp(0.0, available);
  }

  static double mainPaneWidthFor(
    double contentWidth, {
    double? detailFraction,
  }) {
    final available = math.max(0.0, contentWidth - WorkDetailPane._dividerWidth);
    return available -
        detailPaneWidthFor(contentWidth, detailFraction: detailFraction);
  }

  const WorkDetailPane({
    super.key,
    required this.child,
    required this.isLandscape,
    required this.sidebarWidth,
    this.sidebarWidthListenable,
    this.detailWidthPreference,
    this.geometry,
  });

  final Widget child;
  final bool isLandscape;
  final double sidebarWidth;
  final ValueListenable<double>? sidebarWidthListenable;
  final ValueNotifier<double?>? detailWidthPreference;
  final PlaybackDockGeometryController? geometry;

  @override
  State<WorkDetailPane> createState() => _WorkDetailPaneState();
}

class _WorkDetailPaneState extends State<WorkDetailPane> {
  final _detailWidthListenableCache = _WorkDetailListenableCache();
  final _outlineListenableCache = _WorkDetailListenableCache();

  Widget get child => widget.child;
  bool get isLandscape => widget.isLandscape;
  double get sidebarWidth => widget.sidebarWidth;
  ValueListenable<double>? get sidebarWidthListenable =>
      widget.sidebarWidthListenable;
  ValueNotifier<double?>? get detailWidthPreference =>
      widget.detailWidthPreference;
  PlaybackDockGeometryController? get geometry => widget.geometry;

  @override
  Widget build(BuildContext context) {
    final navigation = WorkDetailNavigationScope.maybeOf(context);
    if (navigation == null) return child;
    final roundCorners =
        isLandscape && defaultTargetPlatform != TargetPlatform.windows;
    final paneContent = ValueListenableBuilder<(bool, Animation<double>?)>(
      valueListenable: navigation.paneState,
      child: child,
      builder: (context, paneState, child) {
        final isOpen = paneState.$1;
        final coveringAnimation = paneState.$2;
        // The main body fills this MediaQuery. Update route metrics before
        // layout, so resizing cannot rebuild navigator overlays during layout.
        // When closed, the offstage pane and outline painter do not depend on
        // viewport size, so avoid rebuilding on every live window resize frame.
        final size = isOpen ? MediaQuery.sizeOf(context) : Size.zero;
        final preference = detailWidthPreference;
        double contentWidthFor(double currentSidebarWidth) =>
            (size.width - currentSidebarWidth).clamp(0.0, size.width);
        double paneWidthFor(double currentSidebarWidth) {
          return isLandscape
              ? WorkDetailPane.detailPaneWidthFor(
                  contentWidthFor(currentSidebarWidth),
                  detailFraction: preference?.value,
                )
              : size.width;
        }

        final detailNavigator = MainContentNavigator(
          key: const ValueKey('work_detail_pane'),
          navigation: navigation,
          navigatorKey: navigation.navigatorKey,
          observer: navigation.observer,
          isLandscape: isLandscape,
          geometry: geometry,
          backgroundColor: isLandscape ? null : Colors.transparent,
          child: const SizedBox.shrink(),
        );
        final detailWidthAnimation = isOpen && isLandscape
            ? _detailWidthListenableCache.merge(
                sidebarWidthListenable,
                preference,
              )
            : kAlwaysDismissedAnimation;
        final outlineAnimation = _outlineListenableCache.merge(
          isOpen ? detailWidthAnimation : sidebarWidthListenable,
          coveringAnimation ??
              (isOpen ? kAlwaysCompleteAnimation : kAlwaysDismissedAnimation),
        );
        // This PopScope owns both nested stacks. A child returning to its
        // first route must not tell Android to exit while the other stack
        // still has a page; only the owning route should publish back state.
        return NotificationListener<NavigationNotification>(
          onNotification: (_) => true,
          child: Stack(
            fit: StackFit.expand,
            children: [
              ValueListenableBuilder<bool>(
                valueListenable: navigation.detailCoversContent,
                child: child,
                builder: (context, covered, child) {
                  // The source page remains visible while a full-width route
                  // slides in or out. A side-by-side pane never covers it.
                  final obscured = !isLandscape && covered;
                  return MainTabVisibility(
                    covered: obscured,
                    child: TickerMode(
                      enabled: !obscured,
                      child: ExcludeFocus(
                        excluding: obscured,
                        child: ExcludeSemantics(
                          excluding: obscured,
                          child: IgnorePointer(
                            ignoring: obscured,
                            child: child,
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
              Positioned(
                key: const ValueKey('work_detail_pane_bounds'),
                right: 0,
                top: 0,
                bottom: 0,
                child: AnimatedBuilder(
                  animation: detailWidthAnimation,
                  child: detailNavigator,
                  builder: (context, detailChild) {
                    final currentSidebarWidth =
                        sidebarWidthListenable?.value ?? sidebarWidth;
                    final paneWidth = paneWidthFor(currentSidebarWidth);
                    return SizedBox(
                      width: paneWidth,
                      child: Offstage(
                        offstage: !isOpen,
                        child: Builder(
                          builder: (context) {
                            // Avoid subscribing to broad MediaQuery changes while the
                            // detail pane is closed and offstage, while keeping the
                            // MediaQuery wrapper in place so detailNavigator stays
                            // mounted across open/close transitions.
                            final mediaQuery = isOpen
                                ? MediaQuery.of(context)
                                : (context
                                          .getInheritedWidgetOfExactType<
                                            MediaQuery
                                          >()
                                          ?.data ??
                                      const MediaQueryData());
                            return MediaQuery(
                              data: mediaQuery.copyWith(
                                size: Size(paneWidth, size.height),
                                padding: isLandscape
                                    ? mediaQuery.padding.copyWith(left: 0)
                                    : mediaQuery.padding,
                                viewPadding: isLandscape
                                    ? mediaQuery.viewPadding.copyWith(left: 0)
                                    : mediaQuery.viewPadding,
                              ),
                              child: ColoredBox(
                                color: isLandscape
                                    ? landscapeNavigationBackground(
                                        Theme.of(context).colorScheme,
                                      )
                                    : Colors.transparent,
                                child: ClipRRect(
                                  key: const ValueKey('work_detail_pane_clip'),
                                  borderRadius: roundCorners
                                      ? BorderRadius.circular(
                                          AppDesignTokens.of(
                                            context,
                                          ).radiusSection,
                                        )
                                      : BorderRadius.zero,
                                  clipBehavior: roundCorners
                                      ? Clip.antiAlias
                                      : Clip.none,
                                  child: detailChild,
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    );
                  },
                ),
              ),
              if (isLandscape)
                Positioned.fill(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      IgnorePointer(
                        child: RepaintBoundary(
                          child: CustomPaint(
                            key: const ValueKey('content_pane_outline'),
                            painter: _ContentPaneOutlinePainter(
                              color: () {
                                final cs = Theme.of(context).colorScheme;
                                final tokens = AppDesignTokens.of(context);
                                return roundCorners &&
                                        !tokens.highContrast &&
                                        !tokens.pureBlack
                                    ? cs.outlineVariant
                                    : appOverlayBorderColor(cs, tokens);
                              }(),
                              sidebarWidth: sidebarWidth,
                              sidebarWidthListenable: sidebarWidthListenable,
                              isOpen: isOpen,
                              paneWidthFor: paneWidthFor,
                              coveringAnimation: navigation.coveringAnimation,
                              roundCorners: roundCorners,
                              sectionRadius: AppDesignTokens.of(
                                context,
                              ).radiusSection,
                              pixelRatio: MediaQuery.devicePixelRatioOf(
                                context,
                              ),
                              repaint: outlineAnimation,
                            ),
                          ),
                        ),
                      ),
                      if (isOpen && preference != null)
                        Builder(
                          builder: (context) {
                            final colors = Theme.of(context).colorScheme;
                            final coverAnim = navigation.coveringAnimation;
                            final isWindows =
                                Theme.of(context).platform ==
                                TargetPlatform.windows;
                            final handleWidth = isWindows
                                ? _WorkDetailResizeHandle.desktopWidth
                                : _WorkDetailResizeHandle.touchWidth;
                            void adjustByDelta(double dx) {
                              final currentSidebarWidth =
                                  sidebarWidthListenable?.value ?? sidebarWidth;
                              final contentWidth = contentWidthFor(
                                currentSidebarWidth,
                              );
                              final available = contentWidth - WorkDetailPane._dividerWidth;
                              if (available <= 1) return;
                              final (min, max) = WorkDetailPane._detailWidthBoundsFor(
                                available,
                              );
                              final currentWidth = paneWidthFor(
                                currentSidebarWidth,
                              );
                              preference.value =
                                  (currentWidth - dx).clamp(min, max) /
                                  available;
                            }

                            ({int current, int increased, int decreased})
                            semanticPercentages() {
                              final currentSidebarWidth =
                                  sidebarWidthListenable?.value ?? sidebarWidth;
                              final contentWidth = contentWidthFor(
                                currentSidebarWidth,
                              );
                              final available = math.max(
                                1.0,
                                contentWidth - WorkDetailPane._dividerWidth,
                              );
                              final (min, max) = WorkDetailPane._detailWidthBoundsFor(
                                available,
                              );
                              final currentWidth = paneWidthFor(
                                currentSidebarWidth,
                              );
                              int percentOf(double w) =>
                                  ((w / available) * 100).round();
                              return (
                                current: percentOf(currentWidth),
                                increased: percentOf(
                                  (currentWidth + 24.0).clamp(min, max),
                                ),
                                decreased: percentOf(
                                  (currentWidth - 24.0).clamp(min, max),
                                ),
                              );
                            }

                            final handle = _WorkDetailResizeHandle(
                              width: handleWidth,
                              fullHeight: isWindows,
                              color: colors.outline,
                              activeColor: colors.primary,
                              semanticsListenable: detailWidthAnimation,
                              semanticPercentages: semanticPercentages,
                              onDoubleTap: () => preference.value = null,
                              onStep: adjustByDelta,
                              onDragUpdate: (details) =>
                                  adjustByDelta(details.delta.dx),
                            );
                            final animatedHandle = RepaintBoundary(
                              child: coverAnim == null
                                  ? handle
                                  : FadeTransition(
                                      opacity: coverAnim.drive(
                                        CurveTween(
                                          curve: isWindows
                                              ? AppInteractionEffects.of(
                                                  context,
                                                ).overlayCurve
                                              : kAppSpringCurve,
                                        ),
                                      ),
                                      child: handle,
                                    ),
                            );
                            final positionedChild = isWindows
                                ? animatedHandle
                                : Center(child: animatedHandle);
                            return AnimatedBuilder(
                              animation: detailWidthAnimation,
                              child: positionedChild,
                              builder: (context, child) {
                                final currentSidebarWidth =
                                    sidebarWidthListenable?.value ??
                                    sidebarWidth;
                                final paneWidth = paneWidthFor(
                                  currentSidebarWidth,
                                );
                                if (paneWidth <= 0) {
                                  return const SizedBox.shrink();
                                }
                                return Positioned(
                                  right:
                                      paneWidth +
                                      (WorkDetailPane._dividerWidth - handleWidth) / 2,
                                  width: handleWidth,
                                  top: 0,
                                  bottom: 0,
                                  child: child!,
                                );
                              },
                            );
                          },
                        ),
                    ],
                  ),
                ),
            ],
          ),
        );
      },
    );
    return ValueListenableBuilder<bool>(
      valueListenable: navigation.canPopNotifier,
      child: paneContent,
      builder: (context, canPopNavigation, stackChild) =>
          ValueListenableBuilder<VoidCallback?>(
            valueListenable: navigation.menuDismiss,
            child: stackChild,
            builder: (context, dismissMenu, child) => PopScope<Object?>(
              canPop: canPopNavigation && dismissMenu == null,
              onPopInvokedWithResult: (didPop, _) {
                if (didPop ||
                    !UiInteractionCoordinator
                        .instance
                        .navigationAllowed
                        .value) {
                  return;
                }
                if (dismissMenu != null) {
                  dismissMenu();
                } else {
                  final navigator = navigation.preferredBackNavigator();
                  unawaited(navigator?.maybePop());
                }
              },
              child: child!,
            ),
          ),
    );
  }
}

class _WorkDetailResizeHandle extends StatefulWidget {
  const _WorkDetailResizeHandle({
    required this.width,
    required this.fullHeight,
    required this.color,
    required this.activeColor,
    required this.semanticsListenable,
    required this.semanticPercentages,
    required this.onDragUpdate,
    this.onStep,
    this.onDoubleTap,
  });

  // Desktop uses a narrower hit strip so it stays inside the 4px scrollbar
  // margin and never blocks dragging the main pane's scrollbar thumb.
  static const desktopWidth = 8.0;
  static const touchWidth = 48.0;
  final double width;
  final bool fullHeight;
  final Color color;
  final Color activeColor;
  final Listenable semanticsListenable;
  final ({int current, int increased, int decreased}) Function()
  semanticPercentages;
  final GestureDragUpdateCallback onDragUpdate;
  final ValueChanged<double>? onStep;
  final VoidCallback? onDoubleTap;

  @override
  State<_WorkDetailResizeHandle> createState() =>
      _WorkDetailResizeHandleState();
}

class _WorkDetailResizeHandleState extends State<_WorkDetailResizeHandle> {
  bool _hovered = false;
  bool _dragging = false;
  bool _focused = false;

  KeyEventResult _handleKeyEvent(FocusNode _, KeyEvent event) {
    if (!widget.fullHeight ||
        (event is! KeyDownEvent && event is! KeyRepeatEvent)) {
      return KeyEventResult.ignored;
    }
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    final step = keyboard.isShiftPressed ? 48.0 : 24.0;
    if (key == LogicalKeyboardKey.arrowLeft) {
      widget.onStep?.call(-step);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      widget.onStep?.call(step);
      return KeyEventResult.handled;
    }
    if (event is KeyDownEvent &&
        (key == LogicalKeyboardKey.home ||
            key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.numpadEnter ||
            key == LogicalKeyboardKey.space ||
            key == LogicalKeyboardKey.digit0 ||
            key == LogicalKeyboardKey.numpad0)) {
      widget.onDoubleTap?.call();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final active = _hovered || _dragging || _focused;
    final reducedMotion = MediaQuery.disableAnimationsOf(context);
    final duration = reducedMotion
        ? Duration.zero
        : AppInteractionEffects.of(
            context,
          ).buttonDuration(AppButtonFeedbackKind.icon, pressed: _dragging);
    final grip = AnimatedContainer(
      duration: duration,
      width: 4,
      height: active ? 38 : 32,
      decoration: BoxDecoration(
        color: active ? widget.activeColor : widget.color,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        border: _focused
            ? Border.all(color: Theme.of(context).colorScheme.onPrimary)
            : null,
      ),
    );
    final content = widget.fullHeight
        ? SizedBox(
            width: widget.width,
            height: double.infinity,
            child: Stack(
              alignment: Alignment.center,
              children: [
                AnimatedContainer(
                  duration: duration,
                  width: _dragging || _focused ? 2 : (_hovered ? 2 : 0),
                  height: double.infinity,
                  color: active
                      ? widget.activeColor.withValues(
                          alpha: _dragging || _focused ? 0.9 : 0.65,
                        )
                      : Colors.transparent,
                ),
                grip,
              ],
            ),
          )
        : SizedBox(
            width: widget.width,
            height: 48,
            child: Center(child: grip),
          );
    final semanticsLabel = _resolveResizeDetailPaneLabel(context);
    return AnimatedBuilder(
      animation: widget.semanticsListenable,
      builder: (context, child) {
        final percentages = widget.semanticPercentages();
        return Semantics(
          slider: true,
          label: semanticsLabel,
          value: '${percentages.current}%',
          increasedValue: '${percentages.increased}%',
          decreasedValue: '${percentages.decreased}%',
          onIncrease: widget.onStep == null
              ? null
              : () => widget.onStep!(-24.0),
          onDecrease: widget.onStep == null ? null : () => widget.onStep!(24.0),
          child: child!,
        );
      },
      child: Focus(
        canRequestFocus: widget.fullHeight,
        onFocusChange: (focused) {
          if (_focused == focused) return;
          setState(() => _focused = focused);
        },
        onKeyEvent: _handleKeyEvent,
        child: MouseRegion(
          cursor: SystemMouseCursors.resizeColumn,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: GestureDetector(
            key: const ValueKey('work_detail_divider'),
            behavior: HitTestBehavior.opaque,
            dragStartBehavior: DragStartBehavior.down,
            onDoubleTap: widget.onDoubleTap,
            onHorizontalDragStart: (_) => setState(() => _dragging = true),
            onHorizontalDragUpdate: widget.onDragUpdate,
            onHorizontalDragEnd: (_) => setState(() => _dragging = false),
            onHorizontalDragCancel: () => setState(() => _dragging = false),
            child: content,
          ),
        ),
      ),
    );
  }
}

String _resolveResizeDetailPaneLabel(BuildContext context) {
  if (context.findAncestorWidgetOfExactType<ProviderScope>() != null ||
      context.findAncestorWidgetOfExactType<UncontrolledProviderScope>() !=
          null) {
    return ProviderScope.containerOf(
      context,
      listen: false,
    ).read(appLanguageProviderInstanceProvider).tr('resize_detail_pane');
  }
  final labels = switch (Localizations.maybeLocaleOf(context)?.languageCode) {
    'zh' => appLanguageZh,
    'ja' => appLanguageJa,
    _ => appLanguageEn,
  };
  return labels['resize_detail_pane'] ??
      appLanguageEn['resize_detail_pane'] ??
      'resize_detail_pane';
}

class _WorkDetailListenableCache {
  Listenable? _first;
  Listenable? _second;
  Listenable? _merged;

  Listenable merge(Listenable? first, Listenable? second) {
    if (identical(first, _first) &&
        identical(second, _second) &&
        _merged != null) {
      return _merged!;
    }
    _first = first;
    _second = second;
    _merged = Listenable.merge(
      <Listenable?>[first, second].whereType<Listenable>(),
    );
    return _merged!;
  }
}

class _ContentPaneOutlinePainter extends CustomPainter {
  const _ContentPaneOutlinePainter({
    required this.color,
    required this.sidebarWidth,
    required this.sidebarWidthListenable,
    required this.isOpen,
    required this.paneWidthFor,
    required this.coveringAnimation,
    required this.roundCorners,
    required this.sectionRadius,
    required this.pixelRatio,
    super.repaint,
  });

  final Color color;
  final double sidebarWidth;
  final ValueListenable<double>? sidebarWidthListenable;
  final bool isOpen;
  final double Function(double currentSidebarWidth) paneWidthFor;
  final Animation<double>? coveringAnimation;
  final bool roundCorners;
  final double sectionRadius;
  final double pixelRatio;

  @override
  void paint(Canvas canvas, Size size) {
    final currentSidebarWidth = sidebarWidthListenable?.value ?? sidebarWidth;
    final detailWidth = isOpen ? paneWidthFor(currentSidebarWidth) : 0.0;
    final anim = coveringAnimation;
    final dividerOpacity = !isOpen
        ? 0.0
        : (anim == null
              ? 1.0
              : kAppSpringCurve.transform(anim.value.clamp(0.0, 1.0)));
    final left = currentSidebarWidth + 0.5;
    final right = size.width - 0.5;
    if (right <= left || size.height <= 1) return;
    const top = 0.5;
    final bottom = size.height - 0.5;
    final radius = math.min(sectionRadius, (bottom - top) / 2);
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    if (!roundCorners) {
      // Windows content meets the title bar and navigation without an outline.
      canvas.drawPath(
        Path()
          ..moveTo(left, bottom)
          ..lineTo(right, bottom)
          ..lineTo(right, top),
        paint,
      );
      if (detailWidth > 0 && dividerOpacity > 0) {
        // Snap to physical pixel centers, including at fractional Windows DPI.
        final center = (right - detailWidth) * pixelRatio;
        final divider = (center.floorToDouble() + 0.5) / pixelRatio;
        final dividerPaint = Paint()
          ..color = color.withValues(alpha: color.a * dividerOpacity)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1;
        canvas.drawLine(
          Offset(divider, top),
          Offset(divider, bottom),
          dividerPaint,
        );
      }
      return;
    }

    void drawSide(double x, {required bool leftSide, bool vertical = true}) {
      final endX = x + (leftSide ? radius : -radius);
      final path = Path()
        ..moveTo(endX, top)
        ..arcToPoint(
          Offset(x, top + radius),
          radius: Radius.circular(radius),
          clockwise: !leftSide,
        );
      if (vertical) {
        path.lineTo(x, bottom - radius);
      } else {
        path.moveTo(x, bottom - radius);
      }
      path.arcToPoint(
        Offset(endX, bottom),
        radius: Radius.circular(radius),
        clockwise: !leftSide,
      );
      canvas.drawPath(path, paint);
    }

    void drawHorizontalEdges(double start, double end) {
      if (end - start <= radius * 2) return;
      canvas.drawLine(
        Offset(start + radius, top),
        Offset(end - radius, top),
        paint,
      );
      canvas.drawLine(
        Offset(start + radius, bottom),
        Offset(end - radius, bottom),
        paint,
      );
    }

    drawSide(left, leftSide: true);
    drawSide(right, leftSide: false);
    if (detailWidth > 0) {
      final divider = size.width - detailWidth - 0.5;
      drawHorizontalEdges(left, divider);
      drawHorizontalEdges(divider, right);
      drawSide(divider, leftSide: false, vertical: false);
      drawSide(divider, leftSide: true, vertical: false);
      // Both inner corner pairs join the same one-pixel separator.
      canvas.drawLine(
        Offset(divider, top + radius),
        Offset(divider, bottom - radius),
        paint,
      );
    } else {
      drawHorizontalEdges(left, right);
    }
  }

  @override
  bool shouldRepaint(_ContentPaneOutlinePainter oldDelegate) =>
      color != oldDelegate.color ||
      sidebarWidth != oldDelegate.sidebarWidth ||
      sidebarWidthListenable != oldDelegate.sidebarWidthListenable ||
      isOpen != oldDelegate.isOpen ||
      coveringAnimation != oldDelegate.coveringAnimation ||
      pixelRatio != oldDelegate.pixelRatio ||
      sectionRadius != oldDelegate.sectionRadius ||
      roundCorners != oldDelegate.roundCorners;
}

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/app_styles.dart';
import '../../core/ui/ui_interaction_coordinator.dart';
import '../../core/widgets/app_search_page.dart';
import '../../core/widgets/app_transitions.dart';
import '../../core/widgets/interaction_effects.dart';
import '../../features/library/presentation/work_detail_page.dart';
import '../../features/player/presentation/playlist/session_detail_route.dart';
import 'main_screen.dart';
import 'main_tab_state_mixin.dart';
import 'routed_playback_dock_host.dart';

/// Owns page navigation only; library and playback state stay in their facades.
class WorkDetailNavigation extends ChangeNotifier {
  WorkDetailNavigation({required this.rootNavigatorKey}) {
    observer = _WorkDetailObserver(this);
    contentObserver = _WorkDetailObserver(this, content: true);
  }

  final GlobalKey<NavigatorState> rootNavigatorKey;
  final navigatorKey = GlobalKey<NavigatorState>();
  final contentNavigatorKey = GlobalKey<NavigatorState>();
  final menuDismiss = ValueNotifier<VoidCallback?>(null);
  late final NavigatorObserver observer;
  late final NavigatorObserver contentObserver;
  final List<Route<dynamic>> _routes = [];
  final List<Route<dynamic>> _contentRoutes = [];
  final Set<Route<dynamic>> _closing = {};
  final Set<Route<dynamic>> _contentClosing = {};
  final _detailCoversContent = ValueNotifier(false);
  final _isOpenNotifier = ValueNotifier(false);
  final _canPopNotifier = ValueNotifier(true);
  final _paneState = ValueNotifier<(bool, Animation<double>?)>((false, null));
  Animation<double>? _coveringAnimation;
  Object? _identity;
  Future<void>? _completion;
  bool _scheduled = false;
  bool _disposed = false;
  int _request = 0;

  bool get isOpen => _routes.length > 1 || _closing.isNotEmpty;
  ValueListenable<bool> get isOpenListenable => _isOpenNotifier;
  bool get isContentOpen =>
      _contentRoutes.length > 1 || _contentClosing.isNotEmpty;

  NavigatorState? preferredBackNavigator([BuildContext? focusContext]) {
    final detailNav = navigatorKey.currentState;
    final contentNav = contentNavigatorKey.currentState;
    final detailCanPop = detailNav?.canPop() ?? false;
    final contentCanPop = contentNav?.canPop() ?? false;
    if (!detailCanPop && !contentCanPop) return null;
    if (detailCanPop && contentCanPop) {
      final activeFocus =
          focusContext ?? FocusManager.instance.primaryFocus?.context;
      if (_isDescendantOfNavigator(activeFocus, contentNav)) {
        return contentNav;
      }
      if (_isDescendantOfNavigator(activeFocus, detailNav)) {
        return detailNav;
      }
    }
    if (detailCanPop) return detailNav;
    return contentNav;
  }

  static bool _isDescendantOfNavigator(
    BuildContext? descendant,
    NavigatorState? navigator,
  ) {
    if (descendant == null || !descendant.mounted || navigator == null) {
      return false;
    }
    final ancestorContext = navigator.context;
    if (identical(descendant, ancestorContext)) return true;
    var found = false;
    descendant.visitAncestorElements((element) {
      if (identical(element, ancestorContext)) {
        found = true;
        return false;
      }
      return true;
    });
    return found;
  }

  static Future<void> openFrom(
    BuildContext context,
    Object identity,
    PageRoute<void> Function(BuildContext context) buildRoute, {
    bool returnToMain = false,
  }) async {
    final navigator = Navigator.of(context);
    final origin = readAppRoute(context);
    final navigation = WorkDetailNavigationScope.maybeOf(context);
    final openingOverPlayback = returnToMain && origin is SessionDetailRoute;
    if (openingOverPlayback) {
      // Restore the phone layout while playback detail still covers the main
      // page, so the incoming work page can slide in at its final size.
      await origin.prepareForExit();
      await WidgetsBinding.instance.endOfFrame;
    }
    if (!navigator.mounted ||
        origin?.isCurrent == false ||
        (!openingOverPlayback && !context.mounted)) {
      return;
    }
    // Restoring portrait can replace the playback controls that opened this
    // page. The owning Navigator and the current route survive that reflow.
    final routeContext = openingOverPlayback ? navigator.context : context;
    if (navigation != null) {
      if (openingOverPlayback) {
        // Clear the main page's nested stacks while playback still covers them.
        final request = ++navigation._request;
        navigation.resetContent();
        navigation._removeSubpages(
          navigation.navigatorKey.currentState,
          navigation._routes,
        );
        if (defaultTargetPlatform == TargetPlatform.windows ||
            MediaQuery.orientationOf(routeContext) == Orientation.landscape) {
          navigator.popUntil((route) => route.isFirst);
          await origin.completed;
          if (!navigator.mounted ||
              navigation._disposed ||
              request != navigation._request) {
            return;
          }
          await navigation.open(identity, buildRoute, returnToMain: true);
          return;
        }
      } else if (returnToMain || navigation.canOpenInPane(context)) {
        await navigation.open(identity, buildRoute, returnToMain: returnToMain);
        return;
      }
    }
    final route = buildRoute(routeContext);
    if (returnToMain) {
      // The navigator keeps the previous page painted until the incoming
      // slide completes, then removes it without an exit animation.
      await navigator.pushAndRemoveUntil<void>(route, (route) => route.isFirst);
    } else {
      await navigator.push<void>(route);
    }
  }

  void resetContent({Route<dynamic>? keep}) {
    menuDismiss.value?.call();
    _removeSubpages(
      contentNavigatorKey.currentState,
      _contentRoutes,
      keep: keep,
    );
  }

  Future<void> openFromMain(
    PageRoute<void> Function(BuildContext context) buildRoute, {
    required bool keepDetailPane,
    ModalRoute<dynamic>? origin,
  }) async {
    final request = ++_request;
    // Keep the source detail above the main page until search takes over the
    // same dock. Older search pages still need to release their search session.
    final replacedDetail =
        !keepDetailPane &&
            origin?.isCurrent == true &&
            origin?.settings.name == workDetailRouteName
        ? origin
        : null;
    final sourceNavigator = replacedDetail?.navigator;
    final rootNavigator = rootNavigatorKey.currentState;
    if (!identical(sourceNavigator, rootNavigator)) {
      rootNavigator?.popUntil((route) => route.isFirst);
    }
    resetContent(keep: replacedDetail);
    if (!keepDetailPane) {
      _removeSubpages(navigatorKey.currentState, _routes, keep: replacedDetail);
    }
    // Dispose the previous search session before initializing the new one.
    await WidgetsBinding.instance.endOfFrame;
    if (_disposed || request != _request) return;
    final navigator = sourceNavigator ?? contentNavigatorKey.currentState;
    if (navigator == null ||
        !navigator.mounted ||
        replacedDetail?.isCurrent == false) {
      return;
    }
    final route = buildRoute(navigator.context);
    if (replacedDetail == null) {
      await navigator.push<void>(route);
      return;
    }
    if (identical(navigator, navigatorKey.currentState)) {
      _identity = null;
      _completion = null;
    }
    await navigator.pushAndRemoveUntil<void>(route, (route) => route.isFirst);
  }

  void _removeSubpages(
    NavigatorState? navigator,
    List<Route<dynamic>> routes, {
    Route<dynamic>? keep,
  }) {
    if (navigator == null) return;
    for (final route in routes.skip(1).toList().reversed) {
      if (!identical(route, keep)) navigator.removeRoute(route);
    }
  }

  bool canOpenInPane(BuildContext context) {
    final originNavigator = Navigator.of(context);
    final origin = readAppRoute(context);
    final isLandscape = WorkDetailNavigationScope.isLandscapeOf(context);
    // Pages on the root stack mute the main route's navigator tickers, so
    // their details must stay on that visible stack.
    return (originNavigator == navigatorKey.currentState &&
            (isLandscape || origin?.settings.name != appSearchRouteName)) ||
        (originNavigator == contentNavigatorKey.currentState &&
            (isLandscape || origin?.isFirst == true)) ||
        (originNavigator == rootNavigatorKey.currentState &&
            origin?.isFirst == true);
  }

  void updateIdentity(Object current, Object next) {
    if (_identity == current) _identity = next;
  }

  Future<T?> open<T>(
    Object identity,
    PageRoute<T> Function(BuildContext context) buildRoute, {
    bool returnToMain = false,
  }) async {
    final request = ++_request;
    if (returnToMain) {
      final rootNav = rootNavigatorKey.currentState!;
      final hadPoppedRoutes = rootNav.canPop() || isContentOpen;
      rootNav.popUntil((route) => route.isFirst);
      resetContent();
      if (hadPoppedRoutes) {
        await WidgetsBinding.instance.endOfFrame;
      }
    }
    if (_disposed || request != _request) return null;
    if (_identity == identity && _routes.length > 1) {
      await _completion;
      return null;
    }
    final navigator = navigatorKey.currentState!;
    _identity = identity;
    final routeContext = navigator.overlay!.context;
    if (!routeContext.mounted) return null;
    final route = buildRoute(routeContext);
    final completion = navigator.pushAndRemoveUntil<T>(
      route,
      (route) => route.isFirst,
    );
    _completion = completion;
    return completion;
  }

  void _changed() {
    if (_scheduled || _disposed) return;
    _scheduled = true;
    scheduleMicrotask(() {
      _scheduled = false;
      if (_disposed) return;
      if (!isOpen) {
        _identity = null;
        _completion = null;
      }
      _isOpenNotifier.value = isOpen;
      _canPopNotifier.value = !isOpen && !isContentOpen;
      _syncDetailCoverage();
      _paneState.value = (isOpen, _coveringAnimation);
      notifyListeners();
    });
  }

  void _syncDetailCoverage() {
    PageRoute<dynamic>? cover;
    for (var index = _routes.length - 1; index > 0; index--) {
      final route = _routes[index];
      if (route is PageRoute<dynamic> && route.opaque) {
        cover = route;
        break;
      }
    }
    final animation = cover?.animation;
    if (animation != _coveringAnimation) {
      _coveringAnimation?.removeStatusListener(_onCoverStatusChanged);
      _coveringAnimation = animation;
      animation?.addStatusListener(_onCoverStatusChanged);
    }
    _detailCoversContent.value =
        cover != null &&
        (animation == null || animation.status == AnimationStatus.completed);
  }

  void _onCoverStatusChanged(AnimationStatus status) {
    scheduleMicrotask(() {
      if (!_disposed) _syncDetailCoverage();
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _coveringAnimation?.removeStatusListener(_onCoverStatusChanged);
    _detailCoversContent.dispose();
    _isOpenNotifier.dispose();
    _canPopNotifier.dispose();
    _paneState.dispose();
    menuDismiss.value?.call();
    menuDismiss.value = null;
    menuDismiss.dispose();
    super.dispose();
  }
}

class _WorkDetailObserver extends NavigatorObserver {
  _WorkDetailObserver(this.navigation, {this.content = false});

  final WorkDetailNavigation navigation;
  final bool content;
  List<Route<dynamic>> get routes =>
      content ? navigation._contentRoutes : navigation._routes;
  Set<Route<dynamic>> get closing =>
      content ? navigation._contentClosing : navigation._closing;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    routes.add(route);
    navigation._changed();
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    routes.remove(route);
    // Retain pane bounds and dock ownership until the exit has finished.
    if (route is TransitionRoute<dynamic>) {
      closing.add(route);
      unawaited(
        route.completed.then((_) {
          closing.remove(route);
          navigation._changed();
        }),
      );
    }
    navigation._changed();
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    routes.remove(route);
    navigation._changed();
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    final index = oldRoute == null ? -1 : routes.indexOf(oldRoute);
    if (index >= 0 && newRoute != null) routes[index] = newRoute;
    navigation._changed();
  }
}

class WorkDetailNavigationScope extends InheritedWidget {
  const WorkDetailNavigationScope({
    super.key,
    required this.navigation,
    this.isLandscape = false,
    required super.child,
  });

  final WorkDetailNavigation navigation;
  final bool isLandscape;

  static bool isLandscapeOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<WorkDetailNavigationScope>()
          ?.isLandscape ??
      false;

  static WorkDetailNavigation? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<WorkDetailNavigationScope>()
      ?.navigation;

  @override
  bool updateShouldNotify(WorkDetailNavigationScope oldWidget) =>
      navigation != oldWidget.navigation ||
      isLandscape != oldWidget.isLandscape;
}

class MainContentNavigator extends StatefulWidget {
  const MainContentNavigator({
    super.key,
    required this.navigation,
    required this.isLandscape,
    required this.child,
    this.geometry,
    this.navigatorKey,
    this.observer,
    this.backgroundColor,
  });

  final WorkDetailNavigation navigation;
  final bool isLandscape;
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
        enabled: !widget.isLandscape,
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

class WorkDetailPane extends StatelessWidget {
  static const mainWidthFraction = 5 / 8;
  static const detailWidthFraction = 3 / 8;
  static const _dividerWidth = 1.0;

  static (double, double) _detailWidthBoundsFor(double available) {
    // Keep both pages usable in compact windows while leaving room to resize.
    final minDetail = math.max(
      available * 0.30,
      math.min(300.0, available * 0.35),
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
    final available = math.max(0.0, contentWidth - _dividerWidth);
    if (detailFraction != null) {
      final (min, max) = _detailWidthBoundsFor(available);
      return (available * detailFraction).clamp(min, max);
    }
    final proportional = available * detailWidthFraction;
    if (available < 600) return proportional;
    final minUsable = math.min(340.0, available * 0.48);
    return math.max(proportional, minUsable).clamp(0.0, available);
  }

  static double mainPaneWidthFor(
    double contentWidth, {
    double? detailFraction,
  }) {
    final available = math.max(0.0, contentWidth - _dividerWidth);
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
  Widget build(BuildContext context) {
    final navigation = WorkDetailNavigationScope.maybeOf(context);
    if (navigation == null) return child;
    final roundCorners =
        isLandscape && defaultTargetPlatform != TargetPlatform.windows;
    final paneContent = ValueListenableBuilder<(bool, Animation<double>?)>(
      valueListenable: navigation._paneState,
      child: child,
      builder: (context, paneState, child) {
        final isOpen = paneState.$1;
        final coveringAnimation = paneState.$2;
        // The main body fills this MediaQuery. Update route metrics before
        // layout, so resizing cannot rebuild navigator overlays during layout.
        final size = isOpen || isLandscape
            ? MediaQuery.sizeOf(context)
            : Size.zero;
        final preference = detailWidthPreference;
        double contentWidthFor(double currentSidebarWidth) =>
            (size.width - currentSidebarWidth).clamp(0.0, size.width);
        double paneWidthFor(double currentSidebarWidth) {
          return isLandscape
              ? detailPaneWidthFor(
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
            ? Listenable.merge([sidebarWidthListenable, preference])
            : kAlwaysDismissedAnimation;
        final outlineAnimation = Listenable.merge([
          isOpen ? detailWidthAnimation : sidebarWidthListenable,
          coveringAnimation ??
              (isOpen ? kAlwaysCompleteAnimation : kAlwaysDismissedAnimation),
        ]);
        // This PopScope owns both nested stacks. A child returning to its
        // first route must not tell Android to exit while the other stack
        // still has a page; only the owning route should publish back state.
        return NotificationListener<NavigationNotification>(
          onNotification: (_) => true,
          child: Stack(
            fit: StackFit.expand,
            children: [
              ValueListenableBuilder<bool>(
                valueListenable: navigation._detailCoversContent,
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
                                padding: mediaQuery.padding.copyWith(left: 0),
                                viewPadding: mediaQuery.viewPadding.copyWith(
                                  left: 0,
                                ),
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
                                      ? BorderRadius.circular(AppRadius.section)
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
                              color: Theme.of(context).colorScheme.outlineVariant,
                              sidebarWidth: sidebarWidth,
                              sidebarWidthListenable: sidebarWidthListenable,
                              isOpen: isOpen,
                              paneWidthFor: paneWidthFor,
                              coveringAnimation: navigation._coveringAnimation,
                              roundCorners: roundCorners,
                              repaint: outlineAnimation,
                            ),
                          ),
                        ),
                      ),
                      if (isOpen && preference != null)
                        AnimatedBuilder(
                          animation: detailWidthAnimation,
                          builder: (context, _) {
                            final currentSidebarWidth =
                                sidebarWidthListenable?.value ?? sidebarWidth;
                            final paneWidth = paneWidthFor(currentSidebarWidth);
                            if (paneWidth <= 0) return const SizedBox.shrink();
                            final colors = Theme.of(context).colorScheme;
                            final coverAnim = navigation._coveringAnimation;
                            final isWindows =
                                Theme.of(context).platform ==
                                TargetPlatform.windows;
                            final handleWidth = isWindows
                                ? _WorkDetailResizeHandle.desktopWidth
                                : _WorkDetailResizeHandle.touchWidth;
                            void adjustByDelta(double dx) {
                              final contentWidth = contentWidthFor(
                                currentSidebarWidth,
                              );
                              final available = contentWidth - _dividerWidth;
                              final (min, max) = _detailWidthBoundsFor(
                                available,
                              );
                              final currentWidth = paneWidthFor(
                                currentSidebarWidth,
                              );
                              preference.value =
                                  (currentWidth - dx).clamp(min, max) /
                                  available;
                            }

                            final handle = _WorkDetailResizeHandle(
                              width: handleWidth,
                              fullHeight: isWindows,
                              color: colors.outline,
                              activeColor: colors.primary,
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
                            return Positioned(
                              right:
                                  paneWidth + (_dividerWidth - handleWidth) / 2,
                              width: handleWidth,
                              top: 0,
                              bottom: 0,
                              child: isWindows
                                  ? animatedHandle
                                  : Center(child: animatedHandle),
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
      valueListenable: navigation._canPopNotifier,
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
    required this.onDragUpdate,
    this.onStep,
    this.onDoubleTap,
  });

  // Desktop uses a narrower hit strip so it stays inside the 4px scrollbar
  // margin and never blocks dragging the main pane's scrollbar thumb.
  static const desktopWidth = 8.0;
  static const touchWidth = 24.0;
  final double width;
  final bool fullHeight;
  final Color color;
  final Color activeColor;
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
      width: active ? 5 : 4,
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
                  width: _dragging || _focused ? 2.5 : (_hovered ? 2 : 0),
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
        : SizedBox(width: widget.width, height: 48, child: Center(child: grip));
    return Semantics(
      slider: true,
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

class _ContentPaneOutlinePainter extends CustomPainter {
  const _ContentPaneOutlinePainter({
    required this.color,
    required this.sidebarWidth,
    required this.sidebarWidthListenable,
    required this.isOpen,
    required this.paneWidthFor,
    required this.coveringAnimation,
    required this.roundCorners,
    super.repaint,
  });

  final Color color;
  final double sidebarWidth;
  final ValueListenable<double>? sidebarWidthListenable;
  final bool isOpen;
  final double Function(double currentSidebarWidth) paneWidthFor;
  final Animation<double>? coveringAnimation;
  final bool roundCorners;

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
    final radius = math.min(AppRadius.section, (bottom - top) / 2);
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
        final divider = (right - detailWidth).floorToDouble() + 0.5;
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
      roundCorners != oldDelegate.roundCorners;
}

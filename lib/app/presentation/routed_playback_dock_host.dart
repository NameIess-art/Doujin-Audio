import '../../core/widgets/app_search_page.dart';
import '../../core/widgets/app_transitions.dart';
import '../../core/widgets/interaction_effects.dart';
import '../../core/widgets/mobile_overlay_inset.dart';
import 'package:flutter/foundation.dart';
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/ui/ui_interaction_coordinator.dart';
import '../state/app_runtime_providers.dart';
import '../presentation/app_presentation_providers.dart';
import 'app_dock_panel.dart';
import 'playback_dock_geometry.dart';
import 'work_detail_navigation.dart';
import '../../features/player/presentation/active_session_carousel.dart';
import '../../features/player/presentation/playlist_tab.dart';
import '../../features/settings/presentation/settings_providers.dart';
import '../../features/work_collection/presentation/collection_actions.dart'
    show workCollectionRouteName;
import '../../core/widgets/app_edge_fade_mask.dart';
import '../../core/widgets/app_glass_surface.dart';
import '../theme/app_design_tokens.dart';
import '../theme/app_styles.dart'
    show
        AppShellMetrics,
        AppSpacing,
        appClassicBarBorderColor,
        appClassicBarSurfaceColor;
import 'main_destination.dart';
import 'mobile_classic_bottom_dock.dart';

const _playbackDockRouteNames = {
  workDetailRouteName,
  appSearchRouteName,
  workCollectionRouteName,
};

const _keyboardDockRouteNames = {appSearchRouteName, workCollectionRouteName};

typedef RoutedPlaybackDockAppBuilder =
    Widget Function(
      BuildContext context,
      NavigatorObserver observer,
      PlaybackDockGeometryController geometry,
      Widget Function(BuildContext context, Widget child) wrapNavigator,
    );

class RoutedPlaybackDockHost extends ConsumerStatefulWidget {
  const RoutedPlaybackDockHost({
    super.key,
    required this.navigatorKey,
    required this.builder,
    this.playbackNavigatorKey,
    this.geometry,
    this.enabled = true,
    this.menuDismiss,
    this.backgroundColor,
    this.onTopPageChanged,
  });

  final GlobalKey<NavigatorState> navigatorKey;
  final RoutedPlaybackDockAppBuilder builder;
  final GlobalKey<NavigatorState>? playbackNavigatorKey;
  final PlaybackDockGeometryController? geometry;
  final bool enabled;
  final ValueNotifier<VoidCallback?>? menuDismiss;
  final Color? backgroundColor;
  final ValueChanged<PageRoute<dynamic>?>? onTopPageChanged;

  @override
  ConsumerState<RoutedPlaybackDockHost> createState() =>
      _RoutedPlaybackDockHostState();
}

class _RoutedPlaybackDockHostState
    extends ConsumerState<RoutedPlaybackDockHost> {
  final _menuOverlayKey = GlobalKey<OverlayState>();
  final ValueNotifier<int> _routeRevision = ValueNotifier(0);
  final ValueNotifier<({String? dockRouteName, bool hasPopups})>
  _navigatorWrapState = ValueNotifier((dockRouteName: null, hasPopups: false));
  late final _RootPageRouteObserver _routeObserver;
  late final PlaybackDockGeometryController _playbackDockGeometry;
  final _dockKey = GlobalKey<_RoutedPlaybackDockState>();
  final _routedPlaybackDockEntries = <PageRoute<dynamic>, OverlayEntry>{};
  bool _routedPlaybackDockSyncScheduled = false;
  @override
  void initState() {
    super.initState();
    _routeObserver = _RootPageRouteObserver(
      _routeRevision,
      (route) => widget.onTopPageChanged?.call(route),
    );
    _routeRevision.addListener(_handleRouteRevisionChanged);
    _playbackDockGeometry = widget.geometry ?? PlaybackDockGeometryController();
  }

  @override
  void didUpdateWidget(RoutedPlaybackDockHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.enabled != widget.enabled) {
      if (widget.enabled) {
        _scheduleRoutedPlaybackDockSync();
      } else {
        _removeRoutedPlaybackDocks();
      }
    }
  }

  @override
  void dispose() {
    _removeRoutedPlaybackDocks();
    _routeObserver.dispose();
    if (widget.geometry == null) _playbackDockGeometry.dispose();
    _routeRevision.removeListener(_handleRouteRevisionChanged);
    _routeRevision.dispose();
    _navigatorWrapState.dispose();
    super.dispose();
  }

  void _handleRouteRevisionChanged() {
    _navigatorWrapState.value = (
      dockRouteName: _routeObserver.dockInsetRouteName,
      hasPopups: _routeObserver.hasPopups,
    );
    _syncRoutedPlaybackDock();
  }

  @override
  Widget build(BuildContext context) => widget.builder(
    context,
    _routeObserver,
    _playbackDockGeometry,
    _wrapNavigator,
  );

  void _scheduleRoutedPlaybackDockSync() {
    if (_routedPlaybackDockSyncScheduled) return;
    _routedPlaybackDockSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _routedPlaybackDockSyncScheduled = false;
      if (mounted) _syncRoutedPlaybackDock();
    });
  }

  void _syncRoutedPlaybackDock() {
    if (!widget.enabled) {
      _removeRoutedPlaybackDocks();
      return;
    }
    final routes = _routeObserver.dockRoutes.toSet();
    for (final route in _routedPlaybackDockEntries.keys.toList()) {
      if (!routes.contains(route)) _removeRoutedPlaybackDock(route);
    }

    final overlay = widget.navigatorKey.currentState?.overlay;
    for (final route in routes) {
      if (_routedPlaybackDockEntries.containsKey(route)) continue;
      if (overlay == null || route.overlayEntries.isEmpty) {
        _scheduleRoutedPlaybackDockSync();
        continue;
      }
      final entry = OverlayEntry(
        maintainState: true,
        builder: (context) => _buildRoutedPlaybackDockOverlay(context, route),
      );
      final pageEntry = route.overlayEntries.last;
      // Navigator keeps the dock beneath covering pages during transitions.
      route.overlayEntries.add(entry);
      _routedPlaybackDockEntries[route] = entry;
      overlay.insert(entry, above: pageEntry);
    }
    _playbackDockGeometry.setRoutedDockActive(
      this,
      _routedPlaybackDockEntries.isNotEmpty,
    );
  }

  void _removeRoutedPlaybackDocks() {
    _playbackDockGeometry.setRoutedDockActive(this, false);
    for (final route in _routedPlaybackDockEntries.keys.toList()) {
      _removeRoutedPlaybackDock(route);
    }
  }

  void _removeRoutedPlaybackDock(PageRoute<dynamic> route) {
    final entry = _routedPlaybackDockEntries.remove(route)!;
    // Popped/removed routes let Navigator remove and dispose their entries.
    if (route.isActive && route.overlayEntries.remove(entry)) {
      entry.remove();
      entry.dispose();
    }
  }

  Widget _buildRoutedPlaybackDockOverlay(
    BuildContext context,
    PageRoute<dynamic> route,
  ) {
    final size = MediaQuery.sizeOf(context);
    final supportsRoutedDock = AppShellMetrics.supportsShellChrome(size);
    final isSearch = route.settings.name == appSearchRouteName;
    final hasInlineKeyboard = _keyboardDockRouteNames.contains(
      route.settings.name,
    );
    return Positioned.fill(
      child: RepaintBoundary(
        child: ValueListenableBuilder<int>(
          valueListenable: _routeRevision,
          builder: (context, _, _) {
            // Transfer the mounted carousel to the top dock route. A route
            // without a dock can still cover it through normal overlay order.
            if (!identical(route, _routeObserver.dockRoute)) {
              return const SizedBox.shrink();
            }
            final routeDeparting = _routeObserver.isDeparting(route);
            final sharesDock = _routeObserver.sharesDock(route);
            final openedFromPlayback =
                !sharesDock &&
                identical(route, _routeObserver.workDetailFromPlayback);
            final fixedDockVisible = openedFromPlayback
                ? !routeDeparting &&
                      !route.offstage &&
                      route.animation?.status == AnimationStatus.completed
                : null;
            return Consumer(
              builder: (context, ref, _) => _RoutedPlaybackDock(
                key: _dockKey,
                active:
                    (route.isActive || routeDeparting) &&
                    supportsRoutedDock &&
                    ref.watch(
                      mainOverlayUiProvider.select(
                        (state) => state.overlaySessions.isNotEmpty,
                      ),
                    ),
                covered: _routeObserver.hasRouteAbove(route),
                departing: routeDeparting,
                navigatorKey:
                    widget.playbackNavigatorKey ?? widget.navigatorKey,
                hostNavigatorKey: widget.navigatorKey,
                currentRoute: _routeObserver.topRoute,
                dockRoute: route,
                routeAnimation: route.animation,
                fixedDockVisible: fixedDockVisible,
                sharesDock: sharesDock,
                isSearch: isSearch,
                hasInlineKeyboard: hasInlineKeyboard,
                geometry: _playbackDockGeometry,
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _wrapNavigator(BuildContext context, Widget child) {
    return ValueListenableBuilder<({String? dockRouteName, bool hasPopups})>(
      valueListenable: _navigatorWrapState,
      child: child,
      builder: (context, wrapState, navigatorChild) {
        final stack = Stack(
          fit: StackFit.expand,
          children: [
            ColoredBox(
              color:
                  widget.backgroundColor ??
                  Theme.of(context).colorScheme.surface,
              child: AppPageTransitionHost(
                enabled: !wrapState.hasPopups,
                child: navigatorChild!,
              ),
            ),
            Overlay(key: _menuOverlayKey),
          ],
        );
        return Consumer(
          child: stack,
          builder: (context, ref, stackChild) {
            if (!widget.enabled || wrapState.dockRouteName == null) {
              return _RoutedMobileOverlayInset(
                baseDockInset: 0.0,
                hasInlineKeyboard: false,
                menuOverlayKey: _menuOverlayKey,
                menuDismiss: widget.menuDismiss,
                child: stackChild!,
              );
            }
            final size = MediaQuery.sizeOf(context);
            final supportsRoutedDock = AppShellMetrics.supportsShellChrome(size);
            final hasOverlaySessions = supportsRoutedDock
                ? ref.watch(
                    mainOverlayUiProvider.select(
                      (state) => state.overlaySessions.isNotEmpty,
                    ),
                  )
                : false;
            if (!hasOverlaySessions) {
              return _RoutedMobileOverlayInset(
                baseDockInset: 0.0,
                hasInlineKeyboard: false,
                menuOverlayKey: _menuOverlayKey,
                menuDismiss: widget.menuDismiss,
                child: stackChild!,
              );
            }
            final hasInlineKeyboard = _keyboardDockRouteNames.contains(
              wrapState.dockRouteName,
            );
            final padding = hasInlineKeyboard
                ? MediaQuery.viewPaddingOf(context)
                : MediaQuery.paddingOf(context);
            final dockBottom = math.max(
              padding.bottom,
              kMobileDockBottomMargin,
            );
            final bar =
                defaultTargetPlatform == TargetPlatform.windows ||
                MediaQuery.orientationOf(context) == Orientation.landscape;
            final classicPortrait =
                !bar && AppDesignTokens.of(context).isClassicMenuBarStyle;
            final baseDockInset = classicPortrait
                ? kClassicMobilePlaybackBarHeight + padding.bottom
                : (bar
                          ? landscapePlaybackHeight
                          : kActiveSessionCarouselDockHeight) +
                      dockBottom +
                      6;
            return _RoutedMobileOverlayInset(
              baseDockInset: baseDockInset,
              hasInlineKeyboard: hasInlineKeyboard,
              menuOverlayKey: _menuOverlayKey,
              menuDismiss: widget.menuDismiss,
              child: stackChild!,
            );
          },
        );
      },
    );
  }
}

class _RoutedMobileOverlayInset extends StatelessWidget {
  const _RoutedMobileOverlayInset({
    required this.baseDockInset,
    required this.hasInlineKeyboard,
    required this.menuOverlayKey,
    required this.menuDismiss,
    required this.child,
  });

  final double baseDockInset;
  final bool hasInlineKeyboard;
  final GlobalKey<OverlayState> menuOverlayKey;
  final ValueNotifier<VoidCallback?>? menuDismiss;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    // Isolate viewInsets reads from the outer Consumer so IME frames do not
    // re-evaluate Riverpod watches, while keeping a constant widget tree shape
    // so Navigator and AppPageTransitionHost are never reparented on route changes.
    final bottomInset = hasInlineKeyboard
        ? math.max(0.0, baseDockInset - MediaQuery.viewInsetsOf(context).bottom)
        : baseDockInset;
    return MobileOverlayInset(
      bottomInset: bottomInset,
      menuOverlayKey: menuOverlayKey,
      menuDismiss: menuDismiss,
      child: child,
    );
  }
}

class _RootPageRouteObserver extends NavigatorObserver {
  _RootPageRouteObserver(this.revision, this.onTopPageChanged);

  final ValueNotifier<int> revision;
  final ValueChanged<PageRoute<dynamic>?> onTopPageChanged;
  final List<Route<dynamic>> _routes = <Route<dynamic>>[];
  final Map<
    TransitionRoute<dynamic>,
    (Animation<double>, AnimationStatusListener)
  >
  _routeAnimationListeners = {};
  final Set<PageRoute<dynamic>> _departingRoutes = {};
  final Set<PageRoute<dynamic>> _enteringWithDock = {};
  PageRoute<dynamic>? workDetailFromPlayback;
  bool get hasPopups => _routes.any((route) => route is PopupRoute<dynamic>);
  bool _syncScheduled = false;
  bool _disposed = false;

  PageRoute<dynamic>? get topRoute => _routes
      .whereType<PageRoute<dynamic>>()
      .where((route) => !isDeparting(route))
      .lastOrNull;
  Iterable<PageRoute<dynamic>> get dockRoutes =>
      _routes.whereType<PageRoute<dynamic>>().where(_hasPlaybackDock);
  PageRoute<dynamic>? get dockRoute => dockRoutes.lastOrNull;

  String? get dockInsetRouteName {
    final name = topRoute?.settings.name;
    return _playbackDockRouteNames.contains(name)
        ? name
        : _departingRoutes.where(_hasPlaybackDock).lastOrNull?.settings.name;
  }

  bool _hasPlaybackDock(Route<dynamic> route) =>
      _playbackDockRouteNames.contains(route.settings.name);

  bool isDeparting(PageRoute<dynamic> route) =>
      _departingRoutes.contains(route);

  bool hasRouteAbove(PageRoute<dynamic> route) =>
      _routes.indexOf(route) < _routes.length - 1;

  bool sharesDock(PageRoute<dynamic> route) {
    if (!isDeparting(route) && _enteringWithDock.contains(route)) return true;
    final previous = _routes
        .take(_routes.indexOf(route))
        .whereType<PageRoute<dynamic>>()
        .where((route) => !isDeparting(route))
        .lastOrNull;
    return previous != null && _hasPlaybackDock(previous);
  }

  void _sync() {
    if (_syncScheduled || _disposed) return;
    _syncScheduled = true;
    scheduleMicrotask(() {
      _syncScheduled = false;
      if (!_disposed) {
        onTopPageChanged(topRoute);
        revision.value++;
      }
    });
  }

  void _syncImmediately() {
    if (!_disposed) revision.value++;
  }

  void dispose() {
    _disposed = true;
    for (final listener in _routeAnimationListeners.values) {
      listener.$1.removeStatusListener(listener.$2);
    }
    _routeAnimationListeners.clear();
    _departingRoutes.clear();
    _enteringWithDock.clear();
  }

  void _trackAnimation(TransitionRoute<dynamic> route) {
    final animation = route.animation;
    if (animation == null || _routeAnimationListeners.containsKey(route)) {
      return;
    }
    void listener(AnimationStatus status) {
      // HeroController temporarily reports a completed animation while
      // measuring the incoming page offstage.
      if (status == AnimationStatus.completed &&
          route is ModalRoute<dynamic> &&
          route.offstage) {
        return;
      }
      if (status == AnimationStatus.completed ||
          status == AnimationStatus.dismissed) {
        _enteringWithDock.remove(route);
        if (status == AnimationStatus.dismissed) {
          if (_departingRoutes.remove(route)) _routes.remove(route);
          if (route is PopupRoute<dynamic> && !route.isActive) {
            // completed waits for overlay disposal; stop tracking the popup
            // as soon as Navigator finalizes it instead.
            _routes.remove(route);
          }
          onTopPageChanged(topRoute);
          _syncImmediately();
          return;
        }
        _sync();
      }
    }

    _routeAnimationListeners[route] = (animation, listener);
    animation.addStatusListener(listener);
  }

  void _untrackAnimation(TransitionRoute<dynamic> route) {
    final listener = _routeAnimationListeners.remove(route);
    listener?.$1.removeStatusListener(listener.$2);
    _enteringWithDock.remove(route);
    if (identical(route, workDetailFromPlayback)) {
      workDetailFromPlayback = null;
    }
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is PopupRoute<dynamic>) {
      _routes.add(route);
      _trackAnimation(route);
      _sync();
      unawaited(
        route.completed.then((_) {
          if (_disposed) return;
          _routes.remove(route);
          _untrackAnimation(route);
          _syncImmediately();
        }),
      );
    }
    if (route case final PageRoute<dynamic> pageRoute) {
      final source = topRoute;
      if (source != null &&
          _hasPlaybackDock(source) &&
          _hasPlaybackDock(pageRoute) &&
          pageRoute.animation?.isCompleted == false) {
        // A stack reset can remove the source before the incoming animation
        // finishes. The card is already expanded throughout that entrance.
        _enteringWithDock.add(pageRoute);
      }
      // A stack reset can already exclude playback from previousRoute.
      if (pageRoute.settings.name == workDetailRouteName &&
          source is SessionDetailRoute) {
        workDetailFromPlayback = pageRoute;
      }
      _routes.add(pageRoute);
      _trackAnimation(pageRoute);
      _sync();
    }
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is PopupRoute<dynamic>) {
      if (route.animation?.status == AnimationStatus.dismissed) {
        _routes.remove(route);
      }
      _sync();
    }
    if (route is PageRoute<dynamic>) {
      final dockIndex = _routes.indexWhere(_hasPlaybackDock);
      if (dockIndex >= 0 &&
          _routes.indexOf(route) >= dockIndex &&
          route.animation?.isDismissed == false &&
          route.reverseTransitionDuration > Duration.zero) {
        // The departing page keeps its overlay entry above the destination
        // until its last frame. Preserve the same order for dock ownership.
        _departingRoutes.add(route);
      } else {
        _routes.remove(route);
      }
      _sync();
      unawaited(
        route.completed.then((_) {
          if (_departingRoutes.remove(route)) _routes.remove(route);
          _untrackAnimation(route);
          _syncImmediately();
        }),
      );
    }
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is PopupRoute<dynamic>) {
      _routes.remove(route);
      _untrackAnimation(route);
      _sync();
    }
    if (route is PageRoute<dynamic>) {
      _routes.remove(route);
      _departingRoutes.remove(route);
      _untrackAnimation(route);
      _sync();
    }
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    if (oldRoute is TransitionRoute<dynamic>) {
      _untrackAnimation(oldRoute);
      _departingRoutes.remove(oldRoute);
      final index = _routes.indexOf(oldRoute);
      if (index >= 0) {
        if (newRoute is TransitionRoute<dynamic>) {
          _routes[index] = newRoute;
          _trackAnimation(newRoute);
        } else {
          _routes.removeAt(index);
        }
      }
    } else if (newRoute is TransitionRoute<dynamic>) {
      _routes.add(newRoute);
      _trackAnimation(newRoute);
    }
    _sync();
  }
}

class _RoutedPlaybackDock extends ConsumerStatefulWidget {
  const _RoutedPlaybackDock({
    super.key,
    required this.active,
    required this.covered,
    required this.navigatorKey,
    required this.hostNavigatorKey,
    required this.currentRoute,
    required this.dockRoute,
    required this.routeAnimation,
    required this.fixedDockVisible,
    required this.sharesDock,
    required this.isSearch,
    required this.hasInlineKeyboard,
    required this.geometry,
    this.departing = false,
  });

  final bool active;
  final bool covered;
  final bool departing;
  final GlobalKey<NavigatorState> navigatorKey;
  final GlobalKey<NavigatorState> hostNavigatorKey;
  final Route<dynamic>? currentRoute;
  final PageRoute<dynamic> dockRoute;
  final Animation<double>? routeAnimation;
  // Other entrances retain the motion from the main playback dock.
  final bool? fixedDockVisible;
  final bool sharesDock;
  final bool isSearch;
  final bool hasInlineKeyboard;
  final PlaybackDockGeometryController geometry;

  @override
  ConsumerState<_RoutedPlaybackDock> createState() =>
      _RoutedPlaybackDockState();
}

class _RoutedPlaybackDockState extends ConsumerState<_RoutedPlaybackDock> {
  bool _expanded = false;
  bool _expansionScheduled = false;
  bool _lastIsLandscapeDock = false;
  bool _raisedDockEntered = false;
  late bool _fixedDockShown = widget.active && widget.fixedDockVisible == true;
  (Size, Rect)? _returnGeometry;
  double _returnProgressStart = 1;
  CurvedAnimation? _routeSlideMotion;

  void _syncRouteSlideMotion() {
    final animation = widget.routeAnimation;
    if (identical(_routeSlideMotion?.parent, animation)) return;
    _routeSlideMotion?.dispose();
    _routeSlideMotion = animation == null
        ? null
        : CurvedAnimation(
            parent: animation,
            curve: kAppSpringCurve,
            reverseCurve: Curves.easeOutCubic.flipped,
          );
  }

  @override
  void initState() {
    super.initState();
    _syncRouteSlideMotion();
    widget.geometry.addListener(_handleGeometryChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final size = MediaQuery.sizeOf(context);
    _lastIsLandscapeDock =
        defaultTargetPlatform == TargetPlatform.windows ||
        MediaQuery.orientationOf(context) == Orientation.landscape ||
        size.width >= AppShellMetrics.desktopBreakpoint;
    if (widget.active && !_expanded) {
      _scheduleExpansion();
    }
  }

  void _handleGeometryChanged() {
    if (mounted &&
        widget.active &&
        !UiInteractionCoordinator.instance.isInteracting) {
      setState(() {});
    }
  }

  @override
  void didUpdateWidget(covariant _RoutedPlaybackDock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.geometry != widget.geometry) {
      oldWidget.geometry.removeListener(_handleGeometryChanged);
      widget.geometry.addListener(_handleGeometryChanged);
    }
    if (!identical(oldWidget.routeAnimation, widget.routeAnimation)) {
      _syncRouteSlideMotion();
    }
    if (widget.departing != oldWidget.departing) {
      _returnGeometry = null;
      // A replacement can start returning to the main page before its
      // entrance finishes, although the shared card was already expanded.
      _returnProgressStart =
          widget.departing && oldWidget.sharesDock && !widget.sharesDock
          ? widget.routeAnimation?.value ?? 1
          : 1;
      if (widget.departing && !widget.sharesDock) _expanded = false;
    }
    if (!widget.active || widget.fixedDockVisible == null) {
      _fixedDockShown = false;
    } else if (widget.fixedDockVisible == true) {
      _fixedDockShown = true;
    }
    if (!widget.active) _expanded = false;
    if (widget.active && !widget.departing) _scheduleExpansion();
  }

  void _scheduleExpansion() {
    if (_expansionScheduled ||
        _expanded ||
        !_lastIsLandscapeDock ||
        !widget.geometry.mainDockCollapsed ||
        widget.fixedDockVisible != null ||
        widget.sharesDock) {
      return;
    }
    _expansionScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _expansionScheduled = false;
      if (mounted &&
          widget.active &&
          !widget.departing &&
          _lastIsLandscapeDock &&
          widget.geometry.mainDockCollapsed &&
          !_expanded) {
        setState(() => _expanded = true);
      }
    });
  }

  Rect? _toLocalRect(Rect? globalRect, Size viewportSize) {
    if (globalRect == null) return null;
    final overlayObject = widget.hostNavigatorKey.currentState?.overlay?.context
        .findRenderObject();
    final RenderBox? box =
        overlayObject is RenderBox &&
            overlayObject.attached &&
            overlayObject.hasSize
        ? overlayObject
        : (context.findRenderObject() is RenderBox
              ? context.findRenderObject() as RenderBox
              : null);
    if (box == null ||
        !box.attached ||
        !box.hasSize ||
        box.size.isEmpty ||
        (box.size.width - viewportSize.width).abs() > 0.5) {
      return globalRect;
    }
    return box.globalToLocal(globalRect.topLeft) & globalRect.size;
  }

  Rect _returnTarget(Rect target, Size viewport) {
    if (!widget.departing) return target;
    // Main-page layout reports can arrive while it is being revealed. Keep
    // one landing point for this exit instead of extending/restarting motion.
    if (_returnGeometry?.$1 != viewport) {
      _returnGeometry = (viewport, target);
    }
    return _returnGeometry!.$2;
  }

  @override
  void dispose() {
    _routeSlideMotion?.dispose();
    widget.geometry.removeListener(_handleGeometryChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final sessions = ref.watch(
      mainOverlayUiProvider.select((state) => state.overlaySessions),
    );
    final size = MediaQuery.sizeOf(context);
    final landscape =
        defaultTargetPlatform == TargetPlatform.windows ||
        MediaQuery.orientationOf(context) == Orientation.landscape;
    final isLandscapeDock =
        landscape || size.width >= AppShellMetrics.desktopBreakpoint;
    // During rotation the previous dock geometry can survive one frame.
    final landscapeBar =
        landscape &&
        (widget.geometry.mainDockRect?.height ?? landscapePlaybackHeight) >=
            landscapePlaybackHeight;
    final supported = AppShellMetrics.supportsShellChrome(size);
    if (!widget.active || !supported || sessions.isEmpty) {
      return const SizedBox.shrink();
    }
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final transitionDuration = AppInteractionEffects.of(
      context,
    ).pagePushDuration;
    final duration = disableAnimations ? Duration.zero : transitionDuration;
    final hasFixedEntrance = widget.fixedDockVisible != null;
    final openedFromPlayback = hasFixedEntrance && !widget.departing;
    final stationary = widget.sharesDock || openedFromPlayback;
    final keyboardInset = widget.hasInlineKeyboard
        ? MediaQuery.viewInsetsOf(context).bottom
        : 0.0;
    final ignoreInput =
        widget.covered ||
        widget.departing ||
        keyboardInset > 0 ||
        (widget.isSearch && widget.routeAnimation?.isCompleted == false);
    Widget dockInteraction(Widget child) => IgnorePointer(
      key: const ValueKey('routed_playback_dock_interaction'),
      ignoring: ignoreInput,
      child: ExcludeFocus(
        excluding: ignoreInput,
        child: ExcludeSemantics(excluding: ignoreInput, child: child),
      ),
    );
    Widget reveal(Widget dock) => AppDeferredFade(
      visible: !hasFixedEntrance || _fixedDockShown,
      fadeInDuration: openedFromPlayback ? transitionDuration : Duration.zero,
      child: dock,
    );

    // The platform keyboard overlays screen-aligned docks on routes with inline search.
    final padding = widget.hasInlineKeyboard
        ? MediaQuery.viewPaddingOf(context)
        : MediaQuery.paddingOf(context);
    final bottom = math.max(padding.bottom, kMobileDockBottomMargin);
    ref.watch(appLanguageStateProvider);
    final i18n = ref.read(appLanguageProviderInstanceProvider);

    final isRaised = widget.geometry.mainDockRaised;
    final tokens = AppDesignTokens.of(context);
    final classicPortrait = !isLandscapeDock && tokens.isClassicMenuBarStyle;
    const dockBorderRadius = BorderRadius.all(
      Radius.circular(kActiveSessionCarouselDockHeight / 2),
    );

    Widget carousel({double? contentWidth}) => ActiveSessionCarousel(
      sessions: sessions,
      i18n: i18n,
      expandedDockWidth: contentWidth,
      viewportFraction: 1,
      retainDockPages: landscapeBar || classicPortrait,
      presentation: landscapeBar
          ? ActiveSessionCarouselPresentation.landscapeBar
          : classicPortrait
          ? ActiveSessionCarouselPresentation.classicBar
          : ActiveSessionCarouselPresentation.embedded,
      isRoutedDock: true,
      onOpenSession: (sessionId, coverOrigin) {
        if (widget.currentRoute is SessionDetailRoute) return;
        widget.navigatorKey.currentState?.push(
          buildSessionDetailRoute(
            sessionId: sessionId,
            coverOrigin: coverOrigin,
          ),
        );
      },
    );

    Widget dockContent() =>
        AppDockPanel(showTopHighlight: false, child: carousel());

    final localMainDockRect = _toLocalRect(widget.geometry.mainDockRect, size);
    final localExpandedDockRect = _toLocalRect(
      widget.geometry.mainExpandedDockRect,
      size,
    );

    if (isLandscapeDock) {
      final fallbackWidth = (size.width - 16).clamp(0.0, 244.0);
      final fallbackBar = Rect.fromLTWH(
        padding.left,
        size.height - bottom - landscapePlaybackHeight,
        size.width - padding.horizontal,
        landscapePlaybackHeight,
      );
      final sourceRect =
          localMainDockRect ??
          (landscapeBar
              ? fallbackBar
              : Rect.fromLTWH(
                  8,
                  size.height - kActiveSessionCarouselDockHeight - 8,
                  kActiveSessionCarouselDockHeight,
                  kActiveSessionCarouselDockHeight,
                ));
      final expandedRect =
          localExpandedDockRect ??
          (landscapeBar
              ? fallbackBar
              : Rect.fromLTWH(
                  sourceRect.left,
                  sourceRect.top,
                  fallbackWidth,
                  kActiveSessionCarouselDockHeight,
                ));
      final Rect dockRect;
      if (openedFromPlayback) {
        dockRect = expandedRect.shift(
          Offset(0, size.height - bottom - expandedRect.bottom),
        );
      } else {
        dockRect =
            widget.sharesDock ||
                (_expanded && !widget.departing) ||
                !widget.geometry.mainDockCollapsed
            ? expandedRect
            : sourceRect;
      }
      final bounds = _returnTarget(dockRect, size);
      final liveResize =
          widget.routeAnimation?.isCompleted == true &&
          !widget.departing &&
          (_expanded ||
              !widget.geometry.mainDockCollapsed ||
              widget.sharesDock);
      final dock = SizedBox(
        width: size.width,
        height: size.height,
        child: dockInteraction(
          Stack(
            fit: StackFit.expand,
            children: [
              AnimatedPositioned(
                duration: (stationary || liveResize) ? Duration.zero : duration,
                curve: Curves.easeOutCubic,
                left: bounds.left,
                top: bounds.top,
                width: bounds.width,
                height: bounds.height,
                child: SizedBox.expand(
                  key: const ValueKey<String>('routed_playback_dock_width'),
                  child: Listener(
                    behavior: HitTestBehavior.opaque,
                    child: ClipRRect(
                      key: const ValueKey('routed_playback_dock'),
                      borderRadius: landscapeBar
                          ? BorderRadius.zero
                          : dockBorderRadius,
                      child: landscapeBar
                          ? carousel()
                          : !widget.geometry.mainDockCollapsed
                          ? RepaintBoundary(child: dockContent())
                          : OverflowBox(
                              alignment: Alignment.centerLeft,
                              minWidth: expandedRect.width,
                              maxWidth: expandedRect.width,
                              minHeight: kActiveSessionCarouselDockHeight,
                              maxHeight: kActiveSessionCarouselDockHeight,
                              child: RepaintBoundary(child: dockContent()),
                            ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
      return reveal(dock);
    }

    if (classicPortrait) {
      final theme = Theme.of(context);
      final cs = theme.colorScheme;
      final isDark = theme.brightness == Brightness.dark;
      final surfaceColor = appClassicBarSurfaceColor(cs, tokens);
      final topBorder = Border(
        top: BorderSide(color: appClassicBarBorderColor(cs, tokens)),
      );
      final targetHeight = kClassicMobilePlaybackBarHeight + padding.bottom;
      final target = Rect.fromLTWH(
        0,
        size.height - targetHeight,
        size.width,
        targetHeight,
      );
      final source = _returnTarget(
        localMainDockRect != null
            ? Rect.fromLTWH(
                0,
                localMainDockRect.top,
                size.width,
                kClassicMobilePlaybackBarHeight,
              )
            : target,
        size,
      );
      final animation = stationary
          ? kAlwaysCompleteAnimation
          : widget.routeAnimation ??
                (widget.departing
                    ? kAlwaysDismissedAnimation
                    : kAlwaysCompleteAnimation);
      final barChild = RepaintBoundary(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: kClassicMobilePlaybackBarHeight,
              child: carousel(),
            ),
            if (padding.bottom > 0) SizedBox(height: padding.bottom),
          ],
        ),
      );
      final classicSurface = tokens.barGlassEnabled
          ? AppGlassSurface(
              backgroundColor: surfaceColor.withValues(
                alpha: isDark ? 0.82 : 0.86,
              ),
              child: DecoratedBox(
                decoration: BoxDecoration(border: topBorder),
                child: barChild,
              ),
            )
          : DecoratedBox(
              decoration: BoxDecoration(color: surfaceColor, border: topBorder),
              child: barChild,
            );
      final dock = dockInteraction(
        AnimatedBuilder(
          animation: animation,
          child: classicSurface,
          builder: (context, child) {
            final progress = disableAnimations
                ? 1.0
                : Curves.easeOutCubic.transform(
                    _returnProgressStart > 0
                        ? (animation.value / _returnProgressStart).clamp(
                            0.0,
                            1.0,
                          )
                        : animation.value,
                  );
            final top =
                source.top + (target.top - source.top) * progress;
            return Stack(
              fit: StackFit.expand,
              children: [
                Positioned(
                  left: 0,
                  right: 0,
                  top: top,
                  height: targetHeight,
                  child: SizedBox.expand(
                    key: const ValueKey<String>('routed_playback_dock_width'),
                    child: Listener(
                      behavior: HitTestBehavior.opaque,
                      child: KeyedSubtree(
                        key: const ValueKey('routed_playback_dock'),
                        child: child!,
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      );
      return reveal(dock);
    }

    var isNarrowFiveTab = false;
    if (size.width < 360) {
      final repository = ref.watch(settingsRepositoryProvider);
      isNarrowFiveTab = ref.watch(
        settingsStateProvider.select((state) {
          final settings = state.value ?? repository.slice.state;
          final destinations = resolveMainDestinations(
            showLocalLibrary: settings.showLocalLibrary,
            showAsmrOne: settings.showAsmrOne,
            showMyPage: settings.showMyPage,
          );
          return destinations.length >= 5;
        }),
      );
    }
    final dockHorizontalPadding = isNarrowFiveTab ? 4.0 : AppSpacing.sm;
    final dockWidthFactor = isNarrowFiveTab
        ? 1.0
        : AppShellMetrics.mobileDockWidthFactor;
    final usableWidth =
        size.width - padding.horizontal - dockHorizontalPadding * 2;
    final width =
        usableWidth.clamp(0.0, AppShellMetrics.mobileDockMaxWidth) *
        dockWidthFactor;
    final target = Rect.fromLTWH(
      padding.left + (size.width - padding.horizontal - width) / 2,
      size.height - bottom - kActiveSessionCarouselDockHeight,
      width,
      kActiveSessionCarouselDockHeight,
    );
    final source = _returnTarget(
      localMainDockRect ??
          Rect.fromLTWH(
            target.left,
            target.top,
            kActiveSessionCarouselDockHeight,
            target.height,
          ),
      size,
    );
    final animation = stationary
        ? kAlwaysCompleteAnimation
        : widget.routeAnimation ??
              (widget.departing
                  ? kAlwaysDismissedAnimation
                  : kAlwaysCompleteAnimation);
    final portraitContentWidth = widget.geometry.mainDockCollapsed
        ? null
        : width;
    final needsFixedPortraitWidth = widget.geometry.mainDockCollapsed;
    final hasRaisedBackdrop = isRaised && !widget.geometry.mainDockCollapsed;
    final preparedRoute = widget.dockRoute is AppPreparedPageRoute<dynamic>
        ? widget.dockRoute as AppPreparedPageRoute<dynamic>
        : null;
    final slidesHorizontally =
        preparedRoute != null &&
        preparedRoute.slide &&
        !preparedRoute.fullscreenDialog;
    final listenable = preparedRoute != null && !stationary
        ? Listenable.merge([animation, preparedRoute.useLinearSlideListenable])
        : animation;
    final dock = dockInteraction(
      AnimatedBuilder(
        animation: listenable,
        child: RepaintBoundary(
          child: isRaised
              ? carousel(contentWidth: portraitContentWidth)
              : AppDockPanel(
                  showTopHighlight: false,
                  child: carousel(contentWidth: portraitContentWidth),
                ),
        ),
        builder: (context, child) {
          final curve = isRaised ? Curves.easeInOutCubic : Curves.easeOutCubic;
          final progress = disableAnimations
              ? 1.0
              : curve.transform(
                  _returnProgressStart > 0
                      ? (animation.value / _returnProgressStart).clamp(0.0, 1.0)
                      : animation.value,
                );
          if (!stationary &&
              isRaised &&
              !widget.departing &&
              animation.status != AnimationStatus.reverse) {
            _raisedDockEntered = progress == 1;
          }
          // A completed detail page returns with the upward motion. An
          // interrupted entry retraces the fold from its current frame.
          final folding =
              !stationary &&
              isRaised &&
              !(widget.departing && (_raisedDockEntered || _fixedDockShown));
          final bounds = Rect.lerp(source, target, progress)!;
          // Narrow the visible height around the row boundary while keeping
          // the cover and controls laid out at their normal size.
          final inset = folding
              ? bounds.height * progress * (1 - progress)
              : 0.0;
          final rect = Rect.fromLTRB(
            bounds.left,
            bounds.top + inset,
            bounds.right,
            bounds.bottom - inset,
          );
          Widget content = child!;
          if (needsFixedPortraitWidth) {
            // Reveal a stable carousel from the left without per-frame relayout.
            content = OverflowBox(
              alignment: Alignment.centerLeft,
              minWidth: target.width,
              maxWidth: target.width,
              child: content,
            );
          }
          if (hasRaisedBackdrop) {
            final backdropOpacity = disableAnimations
                ? 1.0
                : const Interval(
                    0,
                    0.25,
                    curve: Curves.easeInOut,
                  ).transform(Curves.easeInOutCubic.transform(animation.value));
            // The home panel is already behind the card as it lands.
            // Modulate blur and tint directly to avoid wrapping BackdropFilter
            // inside an OpacityLayer (FadeTransition) saveLayer.
            content = Stack(
              fit: StackFit.expand,
              children: [
                if (backdropOpacity > 0.001)
                  AppDockPanel(
                    showTopHighlight: false,
                    blurProgress: backdropOpacity,
                    surfaceOpacity: backdropOpacity,
                    child: const SizedBox.expand(),
                  ),
                content,
              ],
            );
          }
          if (isRaised) {
            // Keep the carousel mounted as the clipping edge changes.
            content = OverflowBox(
              alignment: folding
                  ? Alignment.lerp(
                      Alignment.bottomCenter,
                      Alignment.topCenter,
                      progress,
                    )!
                  : Alignment.topCenter,
              minHeight: target.height,
              maxHeight: target.height,
              child: content,
            );
          }
          double maskLeft = 0;
          double maskOpacity = 1;
          if (!stationary && !disableAnimations) {
            if (slidesHorizontally) {
              final slideProgress =
                  (preparedRoute.useLinearSlideListenable.value
                          ? animation.value
                          : (_routeSlideMotion?.value ?? animation.value))
                      .clamp(0.0, 1.0);
              // AppPreparedPageRoute slides unconditionally along +X -> 0.
              maskLeft = size.width * (1 - slideProgress);
            } else {
              final reversing =
                  widget.departing ||
                  animation.status == AnimationStatus.reverse;
              maskOpacity =
                  (reversing
                          ? const Interval(0.85, 1.0, curve: Curves.easeOut)
                          : const Interval(0.75, 1.0, curve: Curves.easeIn))
                      .transform(animation.value.clamp(0.0, 1.0));
            }
          }
          final showMask = maskOpacity > 0.001 && maskLeft < size.width - 0.5;
          return Stack(
            fit: StackFit.expand,
            children: [
              Positioned(
                left: showMask ? maskLeft : size.width,
                right: 0,
                bottom: 0,
                height: target.height + bottom + 2,
                child: showMask
                    ? IgnorePointer(
                        child: AppEdgeFadeMask(
                          key: const ValueKey<String>(
                            'routed_playback_dock_fade_mask',
                          ),
                          direction: AppEdgeFadeDirection.towardBottom,
                          opacity: maskOpacity,
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
              // Reserve only the dock band. The fade above it passes taps through.
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: target.height + bottom,
                child: const Listener(behavior: HitTestBehavior.opaque),
              ),
              Positioned.fromRect(
                rect: rect,
                child: SizedBox.expand(
                  key: const ValueKey<String>('routed_playback_dock_width'),
                  child: Listener(
                    behavior: HitTestBehavior.opaque,
                    child: ClipRRect(
                      key: const ValueKey('routed_playback_dock'),
                      borderRadius: dockBorderRadius,
                      child: content,
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
    return reveal(dock);
  }
}

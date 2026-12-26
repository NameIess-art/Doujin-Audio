import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../core/widgets/app_search_page.dart';
import '../../core/widgets/app_transitions.dart';
import '../../features/player/presentation/playlist/session_detail_exit.dart';

const String workDetailRouteName = '/work-detail';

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

  ValueListenable<(bool, Animation<double>?)> get paneState => _paneState;
  ValueListenable<bool> get detailCoversContent => _detailCoversContent;
  Animation<double>? get coveringAnimation => _coveringAnimation;
  ValueListenable<bool> get canPopNotifier => _canPopNotifier;

  bool get isOpen => _routes.length > 1 || _closing.isNotEmpty;
  ValueListenable<bool> get isOpenListenable => _isOpenNotifier;
  bool get isContentOpen =>
      _contentRoutes.length > 1 || _contentClosing.isNotEmpty;
  bool get hasPopupRoute =>
      _routes.any((route) => route is PopupRoute<dynamic>) ||
      _contentRoutes.any((route) => route is PopupRoute<dynamic>);
  Route<dynamic>? get topGuardedContentRoute {
    if (_contentRoutes.length <= 1) return null;
    final top = _contentRoutes.last;
    return top.popDisposition == RoutePopDisposition.doNotPop ? top : null;
  }

  static Route<dynamic>? _topRouteOf(NavigatorState? navigator) {
    if (navigator == null || !navigator.mounted) return null;
    Route<dynamic>? top;
    navigator.popUntil((route) {
      top = route;
      return true;
    });
    return top;
  }

  /// Attempts to pop a guarded top content route (such as a form with unsaved
  /// edits using `PopScope(canPop: false)`) before clearing the content stack.
  ///
  /// Returns `true` once the guarded route is dismissed (or if none is active),
  /// and `false` if the route remained active (e.g., user cancelled discard).
  Future<bool> resolveGuardedContentBeforeReset() async {
    final navigator = contentNavigatorKey.currentState;
    if (navigator == null || !navigator.mounted) return true;
    final guardedRoute = topGuardedContentRoute;
    if (guardedRoute == null) return true;

    menuDismiss.value?.call();
    final rootNav = rootNavigatorKey.currentState;
    final outerRootNav = rootNav == null || !rootNav.mounted
        ? null
        : Navigator.maybeOf(rootNav.context, rootNavigator: true);
    final outerRootTopBefore = identical(outerRootNav, rootNav)
        ? null
        : _topRouteOf(outerRootNav);
    final rootTopBefore = _topRouteOf(rootNav);
    final contentTopBefore = _topRouteOf(navigator);
    await navigator.maybePop();
    if (_disposed) return false;
    if (!_contentRoutes.contains(guardedRoute) || !guardedRoute.isActive) {
      return true;
    }

    // `PopScope(canPop: false)` invokes its callback inside `maybePop` and
    // pushes any confirmation dialog synchronously or in a microtask.
    for (var i = 0; i < 4; i++) {
      await Future<void>.microtask(() {});
    }
    if (_disposed) return false;
    if (!_contentRoutes.contains(guardedRoute) || !guardedRoute.isActive) {
      return true;
    }

    final outerRootTopAfter = identical(outerRootNav, rootNav)
        ? null
        : _topRouteOf(outerRootNav);
    final rootTopAfter = _topRouteOf(rootNav);
    final contentTopAfter = _topRouteOf(navigator);
    final dialogRoute =
        (outerRootTopAfter != null &&
            !identical(outerRootTopAfter, outerRootTopBefore))
        ? outerRootTopAfter
        : (rootTopAfter != null && !identical(rootTopAfter, rootTopBefore))
        ? rootTopAfter
        : (contentTopAfter != null &&
              !identical(contentTopAfter, contentTopBefore))
        ? contentTopAfter
        : null;
    if (dialogRoute == null) {
      return false;
    }

    await Future.any<Object?>([guardedRoute.popped, dialogRoute.popped]);
    // Allow the confirmation caller to resume and invoke `Navigator.pop()`.
    for (var i = 0; i < 8; i++) {
      await Future<void>.microtask(() {});
    }
    if (_disposed) return false;
    return !_contentRoutes.contains(guardedRoute) || !guardedRoute.isActive;
  }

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
    final openingOverPlayback = returnToMain && origin is SessionDetailExit;
    if (openingOverPlayback) {
      // Restore the phone layout while playback detail still covers the main
      // page, so the incoming work page can slide in at its final size.
      await origin.prepareForExit();
      await WidgetsBinding.instance.endOfFrame;
    } else if (navigation == null) {
      // A standalone host may replace the source route in the same callback.
      await Future<void>.value();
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

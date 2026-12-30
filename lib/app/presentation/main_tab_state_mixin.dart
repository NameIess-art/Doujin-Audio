import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../core/widgets/scroll_to_top_transition.dart';
import '../theme/app_design_tokens.dart';
import '../theme/app_styles.dart';

class MainTabVisibility extends InheritedWidget {
  const MainTabVisibility({
    super.key,
    required this.covered,
    required super.child,
  });

  final bool covered;

  static bool isCovered(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<MainTabVisibility>()
          ?.covered ??
      false;

  @override
  bool updateShouldNotify(MainTabVisibility oldWidget) =>
      covered != oldWidget.covered;
}

mixin MainTabStateMixin<T extends StatefulWidget> on State<T> {
  final GlobalKey headerKey = GlobalKey();
  double _headerHeight = 0;
  Orientation? _lastOrientation;
  double? _lastSafeTop;
  double? _lastWidth;
  double? _lastTextScale;
  AppBarStyle? _lastBarStyle;
  bool _measurementScheduled = false;
  bool _forceMeasurement = false;
  final _scrollTransitionKey = GlobalKey<ScrollToTopTransitionState>();

  ValueListenable<int?> _scrollToTopListenable = ValueNotifier<int?>(null);
  ValueListenable<int?> _stopScrollListenable = ValueNotifier<int?>(null);

  /// The tab index this state responds to for scroll-to-top events.
  int get tabIndex;

  bool get canMeasureHeader => true;

  double get _minimumHeaderHeight => AppPageHeaderMetrics.headerHeight(
    context,
    contentHeight: AppPageHeaderMetrics.expandedContentHeight,
  );

  double get expandedHeaderInset =>
      (_headerHeight > 0 ? _headerHeight : _minimumHeaderHeight) +
      AppPageHeaderMetrics.firstContentSpacing;

  /// The primary scroll controller for this tab, used for scroll-to-top.
  ScrollController get mainScrollController;

  /// Whether this tab should respond to the current scroll-to-top signal.
  bool get handlesScrollToTop => true;

  /// Wrap only scrolling content so page headers stay live above the transition.
  Widget buildScrollToTopTransition(Widget child) => ScrollToTopTransition(
    key: _scrollTransitionKey,
    controller: () => mainScrollController,
    child: child,
  );

  /// Call this in `initState` after getting the listenable.
  void initTabState(
    ValueListenable<int?> scrollToTop, [
    ValueListenable<int?>? stopScroll,
  ]) {
    _scrollToTopListenable = scrollToTop;
    _scrollToTopListenable.addListener(handleScrollToTopSignal);
    if (stopScroll != null) {
      _stopScrollListenable = stopScroll;
      _stopScrollListenable.addListener(_handleStopScrollSignal);
    }
  }

  /// Call this in `dispose`.
  void disposeTabState() {
    _scrollToTopListenable.removeListener(handleScrollToTopSignal);
    _stopScrollListenable.removeListener(_handleStopScrollSignal);
  }

  void handleScrollToTopSignal() {
    if (!mounted) return;
    if (_scrollToTopListenable.value == tabIndex && handlesScrollToTop) {
      scrollToTop();
    }
  }

  void _handleStopScrollSignal() {
    if (!mounted) return;
    if (_stopScrollListenable.value == tabIndex) {
      stopScroll();
    }
  }

  void scrollToTop() {
    unawaited(_scrollTransitionKey.currentState?.scrollToTop());
  }

  /// Immediately stops any ongoing momentum/animated scroll.
  void stopScroll() {
    _scrollTransitionKey.currentState?.cancel();
    final controller = mainScrollController;
    if (!controller.hasClients) return;
    final position = controller.position;
    if (position.isScrollingNotifier.value) {
      controller.jumpTo(position.pixels);
    }
  }

  /// Reset the list inset before layout when rotation or system bars change.
  void updateExpandedHeader() {
    final orientation = MediaQuery.maybeOrientationOf(context);
    final safeTop = MediaQuery.paddingOf(context).top;
    final barStyle = AppDesignTokens.of(context).headerBarStyle;
    if (_lastOrientation != orientation ||
        _lastSafeTop != safeTop ||
        _lastBarStyle != barStyle) {
      _lastOrientation = orientation;
      _lastSafeTop = safeTop;
      _lastBarStyle = barStyle;
      _headerHeight = _minimumHeaderHeight;
      scheduleHeaderMeasurement(force: true);
    } else {
      _headerHeight = math.max(_headerHeight, _minimumHeaderHeight);
    }
  }

  /// Keep the previous inset until the active tab can measure its new layout.
  void updateResponsiveHeader() {
    final width = MediaQuery.sizeOf(context).width;
    final safeTop = MediaQuery.paddingOf(context).top;
    final textScale = MediaQuery.textScalerOf(context).scale(1);
    final barStyle = AppDesignTokens.of(context).headerBarStyle;
    final changed =
        _lastWidth == null ||
        (width - _lastWidth!).abs() > 0.5 ||
        (safeTop - _lastSafeTop!).abs() > 0.5 ||
        (textScale - _lastTextScale!).abs() > 0.01 ||
        _lastBarStyle != barStyle;
    _lastWidth = width;
    _lastSafeTop = safeTop;
    _lastTextScale = textScale;
    if (_lastBarStyle != barStyle) {
      _lastBarStyle = barStyle;
      _headerHeight = _minimumHeaderHeight;
    }
    if (changed) scheduleHeaderMeasurement(force: true);
  }

  void scheduleHeaderMeasurement({bool force = false}) {
    _forceMeasurement |= force;
    if (_measurementScheduled || !canMeasureHeader) return;
    _measurementScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _measurementScheduled = false;
      final forced = _forceMeasurement;
      _forceMeasurement = false;
      if (!mounted || !canMeasureHeader) return;
      final box = headerKey.currentContext?.findRenderObject() as RenderBox?;
      if (box == null || !box.hasSize) return;
      final height = math.max(box.size.height, _minimumHeaderHeight);
      if (height > 0 && (forced || (height - _headerHeight).abs() > 0.5)) {
        setState(() => _headerHeight = height);
      }
    });
  }
}

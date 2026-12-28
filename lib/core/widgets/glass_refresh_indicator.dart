// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found at https://github.com/flutter/flutter/blob/master/LICENSE.

library;

import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart' show clampDouble;
import 'package:flutter/material.dart';

import '../ui/app_design_tokens.dart';
import '../ui/app_styles.dart';
import '../ui/ui_interaction_coordinator.dart';
import 'app_feedback.dart';
import 'app_glass_surface.dart';
import 'app_transitions.dart';

// The over-scroll distance that moves the indicator to its maximum
// displacement, as a percentage of the scrollable's container extent.
const double _kDragContainerExtentPercentage = 0.25;

// How much the scroll's drag gesture can overshoot the RefreshIndicator's
// displacement; max displacement = _kDragSizeFactorLimit * displacement.
const double _kDragSizeFactorLimit = 1.5;

// When the scroll ends, the duration of the refresh indicator's animation
// to the RefreshIndicator's displacement.
const Duration _kIndicatorSnapDuration = Duration(milliseconds: 200);

// The duration of the ScaleTransition that starts when the refresh action
// has completed.
const Duration _kIndicatorScaleDuration = Duration(milliseconds: 260);

/// The signature for a function that's called when the user has dragged a
/// [RefreshIndicator] far enough to demonstrate that they want the app to
/// refresh. The returned [Future] must complete when the refresh operation is
/// finished.
///
/// Used by [RefreshIndicator.onRefresh].
typedef RefreshCallback = Future<void> Function();

/// Indicates current status of Material `RefreshIndicator`.
enum GlassGlassRefreshIndicatorStatus {
  /// Pointer is down.
  drag,

  /// Dragged far enough that an up event will run the onRefresh callback.
  armed,

  /// Animating to the indicator's final "displacement".
  snap,

  /// Running the refresh callback.
  refresh,

  /// Animating the indicator's fade-out after refreshing.
  done,

  /// Animating the indicator's fade-out after not arming.
  canceled,
}

/// Used to configure how [RefreshIndicator] can be triggered.
enum GlassRefreshIndicatorTriggerMode {
  /// The indicator can be triggered regardless of the scroll position
  /// of the [Scrollable] when the drag starts.
  anywhere,

  /// The indicator can only be triggered if the [Scrollable] is at the edge
  /// when the drag starts.
  onEdge,
}

enum _IndicatorType { material, adaptive, noSpinner }

/// Keeps a clamped list in place while its pull-to-refresh indicator is visible.
class GlassRefreshIndicatorScrollPhysics extends ClampingScrollPhysics {
  const GlassRefreshIndicatorScrollPhysics({
    super.parent,
    required this.isIndicatorVisible,
  });

  final bool Function() isIndicatorVisible;

  @override
  GlassRefreshIndicatorScrollPhysics applyTo(ScrollPhysics? ancestor) {
    return GlassRefreshIndicatorScrollPhysics(
      parent: buildParent(ancestor),
      isIndicatorVisible: isIndicatorVisible,
    );
  }

  @override
  double applyBoundaryConditions(ScrollMetrics position, double value) {
    if (isIndicatorVisible() && value > position.pixels) {
      return value - position.pixels;
    }
    return super.applyBoundaryConditions(position, value);
  }
}

/// A widget that supports the Material "swipe to refresh" idiom.
///
/// {@youtube 560 315 https://www.youtube.com/watch?v=ORApMlzwMdM}
///
/// When the child's [Scrollable] descendant overscrolls, an animated circular
/// progress indicator is faded into view. When the scroll ends, if the
/// indicator has been dragged far enough for it to become completely opaque,
/// the [onRefresh] callback is called. The callback is expected to update the
/// scrollable's contents and then complete the [Future] it returns. The refresh
/// indicator disappears after the callback's [Future] has completed.
///
/// The trigger mode is configured by [RefreshIndicator.triggerMode].
///
/// {@tool dartpad}
/// This example shows how [RefreshIndicator] can be triggered in different ways.
///
/// ** See code in examples/api/lib/material/refresh_indicator/refresh_indicator.0.dart **
/// {@end-tool}
///
/// {@tool dartpad}
/// This example shows how to trigger [RefreshIndicator] in a nested scroll view using
/// the [notificationPredicate] property.
///
/// ** See code in examples/api/lib/material/refresh_indicator/refresh_indicator.1.dart **
/// {@end-tool}
///
/// {@tool dartpad}
/// This example shows how to use [RefreshIndicator] without the spinner.
///
/// ** See code in examples/api/lib/material/refresh_indicator/refresh_indicator.2.dart **
/// {@end-tool}
///
/// ## Troubleshooting
///
/// ### Refresh indicator does not show up
///
/// The [RefreshIndicator] will appear if its scrollable descendant can be
/// overscrolled, i.e. if the scrollable's content is bigger than its viewport.
/// To ensure that the [RefreshIndicator] will always appear, even if the
/// scrollable's content fits within its viewport, set the scrollable's
/// [Scrollable.physics] property to [AlwaysScrollableScrollPhysics]:
///
/// ```dart
/// ListView(
///   physics: const AlwaysScrollableScrollPhysics(),
///   // ...
/// )
/// ```
///
/// A [RefreshIndicator] can only be used with a vertical scroll view.
///
/// See also:
///
///  * <https://material.io/design/platform-guidance/android-swipe-to-refresh.html>
///  * [GlassRefreshIndicatorState], can be used to programmatically show the refresh indicator.
///  * [RefreshProgressIndicator], widget used by [RefreshIndicator] to show
///    the inner circular progress spinner during refreshes.
///  * [CupertinoSliverRefreshControl], an iOS equivalent of the pull-to-refresh pattern.
///    Must be used as a sliver inside a [CustomScrollView] instead of wrapping
///    around a [ScrollView] because it's a part of the scrollable instead of
///    being overlaid on top of it.
class GlassRefreshIndicator extends StatefulWidget {
  /// Creates a refresh indicator.
  ///
  /// The [onRefresh], [child], and [notificationPredicate] arguments must be
  /// non-null. The default
  /// [displacement] is 40.0 logical pixels.
  ///
  /// The [semanticsLabel] is used to specify an accessibility label for this widget.
  /// If it is null, it will be defaulted to [MaterialLocalizations.refreshIndicatorSemanticLabel].
  /// An empty string may be passed to avoid having anything read by screen reading software.
  /// The [semanticsValue] may be used to specify progress on the widget.
  const GlassRefreshIndicator({
    super.key,
    this.displacement = 40.0,
    this.edgeOffset = 0.0,
    required this.onRefresh,
    this.color,
    this.backgroundColor,
    this.notificationPredicate = defaultScrollNotificationPredicate,
    this.semanticsLabel,
    this.semanticsValue,
    this.strokeWidth = RefreshProgressIndicator.defaultStrokeWidth,
    this.triggerMode = GlassRefreshIndicatorTriggerMode.onEdge,
    this.lockChildWhileRefreshing = false,
    required this.child,
  }) : _indicatorType = _IndicatorType.material,
       onStatusChange = null;

  /// Creates an adaptive [RefreshIndicator] based on whether the target
  /// platform is iOS or macOS, following Material design's
  /// [Cross-platform guidelines](https://material.io/design/platform-guidance/cross-platform-adaptation.html).
  ///
  /// When the descendant overscrolls, a different spinning progress indicator
  /// is shown depending on platform. On iOS and macOS,
  /// [CupertinoActivityIndicator] is shown, but on all other platforms,
  /// [CircularProgressIndicator] appears.
  ///
  /// If a [CupertinoActivityIndicator] is shown, the following parameters are ignored:
  /// [backgroundColor], [semanticsLabel], [semanticsValue], [strokeWidth].
  ///
  /// The target platform is based on the current [Theme]: [ThemeData.platform].
  ///
  /// Notably the scrollable widget itself will have slightly different behavior
  /// from [CupertinoSliverRefreshControl], due to a difference in structure.
  const GlassRefreshIndicator.adaptive({
    super.key,
    this.displacement = 40.0,
    this.edgeOffset = 0.0,
    required this.onRefresh,
    this.color,
    this.backgroundColor,
    this.notificationPredicate = defaultScrollNotificationPredicate,
    this.semanticsLabel,
    this.semanticsValue,
    this.strokeWidth = RefreshProgressIndicator.defaultStrokeWidth,
    this.triggerMode = GlassRefreshIndicatorTriggerMode.onEdge,
    this.lockChildWhileRefreshing = false,
    required this.child,
  }) : _indicatorType = _IndicatorType.adaptive,
       onStatusChange = null;

  /// Creates a [RefreshIndicator] with no spinner and calls `onRefresh` when
  /// successfully armed by a drag event.
  ///
  /// Events can be optionally listened by using the `onStatusChange` callback.
  const GlassRefreshIndicator.noSpinner({
    super.key,
    required this.onRefresh,
    this.onStatusChange,
    this.notificationPredicate = defaultScrollNotificationPredicate,
    this.semanticsLabel,
    this.semanticsValue,
    this.triggerMode = GlassRefreshIndicatorTriggerMode.onEdge,
    required this.child,
  }) : _indicatorType = _IndicatorType.noSpinner,
       // The following parameters aren't used because [_IndicatorType.noSpinner] is being used,
       // which involves showing no spinner, hence the following parameters are useless since
       // their only use is to change the spinner's appearance.
       displacement = 0.0,
       edgeOffset = 0.0,
       color = null,
       backgroundColor = null,
       strokeWidth = 0.0,
       lockChildWhileRefreshing = false;

  /// The widget below this widget in the tree.
  ///
  /// The refresh indicator will be stacked on top of this child. The indicator
  /// will appear when child's Scrollable descendant is over-scrolled.
  ///
  /// Typically a [ListView] or [CustomScrollView].
  final Widget child;

  /// Blocks child gestures from the refresh snap until the indicator closes.
  final bool lockChildWhileRefreshing;

  /// The distance from the child's top or bottom [edgeOffset] where
  /// the refresh indicator will settle. During the drag that exposes the refresh
  /// indicator, its actual displacement may significantly exceed this value.
  ///
  /// In most cases, [displacement] distance starts counting from the parent's
  /// edges. However, if [edgeOffset] is larger than zero then the [displacement]
  /// value is calculated from that offset instead of the parent's edge.
  final double displacement;

  /// The offset where [RefreshProgressIndicator] starts to appear on drag start.
  ///
  /// Depending whether the indicator is showing on the top or bottom, the value
  /// of this variable controls how far from the parent's edge the progress
  /// indicator starts to appear. This may come in handy when, for example, the
  /// UI contains a top [Widget] which covers the parent's edge where the progress
  /// indicator would otherwise appear.
  ///
  /// By default, the edge offset is set to 0.
  ///
  /// See also:
  ///
  ///  * [displacement], can be used to change the distance from the edge that
  ///    the indicator settles.
  final double edgeOffset;

  /// A function that's called when the user has dragged the refresh indicator
  /// far enough to demonstrate that they want the app to refresh. The returned
  /// [Future] must complete when the refresh operation is finished.
  final RefreshCallback onRefresh;

  /// Called to get the current status of the [RefreshIndicator] to update the UI as needed.
  /// This is an optional parameter, used to fine tune app cases.
  final ValueChanged<GlassGlassRefreshIndicatorStatus?>? onStatusChange;

  /// The progress indicator's foreground color. The current theme's
  /// [ColorScheme.primary] by default.
  final Color? color;

  /// The progress indicator's background color. The current theme's
  /// [ThemeData.canvasColor] by default.
  final Color? backgroundColor;

  /// A check that specifies whether a [ScrollNotification] should be
  /// handled by this widget.
  ///
  /// By default, checks whether `notification.depth == 0`. Set it to something
  /// else for more complicated layouts.
  final ScrollNotificationPredicate notificationPredicate;

  /// {@macro flutter.progress_indicator.ProgressIndicator.semanticsLabel}
  ///
  /// This will be defaulted to [MaterialLocalizations.refreshIndicatorSemanticLabel]
  /// if it is null.
  final String? semanticsLabel;

  /// {@macro flutter.progress_indicator.ProgressIndicator.semanticsValue}
  final String? semanticsValue;

  /// Defines [strokeWidth] for `RefreshIndicator`.
  ///
  /// By default, the value of [strokeWidth] is 2.0 pixels.
  final double strokeWidth;

  final _IndicatorType _indicatorType;

  /// Defines how this [RefreshIndicator] can be triggered when users overscroll.
  ///
  /// The [RefreshIndicator] can be pulled out in two cases,
  /// 1, Keep dragging if the scrollable widget at the edge with zero scroll position
  ///    when the drag starts.
  /// 2, Keep dragging after overscroll occurs if the scrollable widget has
  ///    a non-zero scroll position when the drag starts.
  ///
  /// If this is [GlassRefreshIndicatorTriggerMode.anywhere], both of the cases above can be triggered.
  ///
  /// If this is [GlassRefreshIndicatorTriggerMode.onEdge], only case 1 can be triggered.
  ///
  /// Defaults to [GlassRefreshIndicatorTriggerMode.onEdge].
  final GlassRefreshIndicatorTriggerMode triggerMode;

  @override
  GlassRefreshIndicatorState createState() => GlassRefreshIndicatorState();
}

/// Contains the state for a [RefreshIndicator]. This class can be used to
/// programmatically show the refresh indicator, see the [show] method.
class GlassRefreshIndicatorState extends State<GlassRefreshIndicator>
    with TickerProviderStateMixin<GlassRefreshIndicator> {
  bool get isIndicatorVisible =>
      _status != null &&
      (_status != GlassGlassRefreshIndicatorStatus.drag ||
          _positionController.value > 0);

  late AnimationController _positionController;
  late AnimationController _scaleController;
  late Animation<double> _positionFactor;
  late Animation<double> _scaleFactor;
  late Animation<double> _dragOpacity;
  late Listenable _indicatorListenable;
  late Animation<double> _value;
  late Animation<Color?> _valueColor;

  GlassGlassRefreshIndicatorStatus? _status;
  late Future<void> _pendingRefreshFuture;
  bool? _isIndicatorAtTop;
  double? _dragOffset;
  late Color _effectiveValueColor =
      widget.color ?? Theme.of(context).colorScheme.primary;

  static final Animatable<double> _threeQuarterTween = Tween<double>(
    begin: 0.0,
    end: 0.75,
  );

  static final Animatable<double> _kDragSizeFactorLimitTween = Tween<double>(
    begin: 0.0,
    end: _kDragSizeFactorLimit,
  );

  static final Animatable<double> _oneToZeroTween = Tween<double>(
    begin: 1.0,
    end: 0.0,
  );

  static final Animatable<double> _dragOpacityTween =
      Tween<double>(begin: 0.0, end: 1.0).chain(
        CurveTween(
          curve: const Interval(
            0.0,
            1.0 / _kDragSizeFactorLimit,
            curve: Curves.easeOut,
          ),
        ),
      );

  @protected
  @override
  void initState() {
    super.initState();
    _positionController = AnimationController(vsync: this);
    _positionFactor = _positionController.drive(_kDragSizeFactorLimitTween);
    _dragOpacity = _positionController.drive(_dragOpacityTween);

    // The "value" of the circular progress indicator during a drag.
    _value = _positionController.drive(_threeQuarterTween);

    _scaleController = AnimationController(vsync: this);
    _scaleFactor = _scaleController.drive(_oneToZeroTween);
    _indicatorListenable = Listenable.merge(<Listenable>[
      _positionController,
      _scaleController,
    ]);
  }

  @protected
  @override
  void didChangeDependencies() {
    _setupColorTween();
    super.didChangeDependencies();
    _syncRefreshInteraction();
  }

  void _syncRefreshInteraction() {
    final interaction = UiInteractionCoordinator.instance;
    if ((_status == GlassGlassRefreshIndicatorStatus.snap ||
            _status == GlassGlassRefreshIndicatorStatus.refresh ||
            _status == GlassGlassRefreshIndicatorStatus.done) &&
        TickerMode.valuesOf(context).enabled &&
        ModalRoute.isCurrentOf(context) != false) {
      interaction.beginInteraction(this);
    } else {
      interaction.cancelInteraction(this);
    }
  }

  @override
  void deactivate() {
    UiInteractionCoordinator.instance.cancelInteraction(this);
    super.deactivate();
  }

  @protected
  @override
  void didUpdateWidget(covariant GlassRefreshIndicator oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.color != widget.color) {
      _setupColorTween();
    }
  }

  Completer<void>? _pendingRefreshCompleter;

  void _completePendingRefresh() {
    final completer = _pendingRefreshCompleter;
    _pendingRefreshCompleter = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
  }

  @protected
  @override
  void dispose() {
    _completePendingRefresh();
    UiInteractionCoordinator.instance.cancelInteraction(this);
    _positionController.dispose();
    _scaleController.dispose();
    super.dispose();
  }

  void _setupColorTween() {
    // Reset the current value color.
    _effectiveValueColor =
        widget.color ?? Theme.of(context).colorScheme.primary;
    _valueColor = AlwaysStoppedAnimation<Color>(_effectiveValueColor);
  }

  bool _shouldStart(ScrollNotification notification) {
    // If the notification.dragDetails is null, this scroll is not triggered by
    // user dragging. It may be a result of ScrollController.jumpTo or ballistic scroll.
    // In this case, we don't want to trigger the refresh indicator.
    return ((notification is ScrollStartNotification &&
                notification.dragDetails != null) ||
            (notification is ScrollUpdateNotification &&
                notification.dragDetails != null &&
                widget.triggerMode ==
                    GlassRefreshIndicatorTriggerMode.anywhere)) &&
        ((notification.metrics.axisDirection == AxisDirection.up &&
                notification.metrics.extentAfter == 0.0) ||
            (notification.metrics.axisDirection == AxisDirection.down &&
                notification.metrics.extentBefore == 0.0)) &&
        _status == null &&
        _start(notification.metrics.axisDirection);
  }

  bool _handleScrollNotification(ScrollNotification notification) {
    if (!widget.notificationPredicate(notification)) {
      return false;
    }
    if (_shouldStart(notification)) {
      setState(() {
        _status = GlassGlassRefreshIndicatorStatus.drag;
        widget.onStatusChange?.call(_status);
      });
      return false;
    }
    final bool? indicatorAtTopNow =
        switch (notification.metrics.axisDirection) {
          AxisDirection.down || AxisDirection.up => true,
          AxisDirection.left || AxisDirection.right => null,
        };
    if (indicatorAtTopNow != _isIndicatorAtTop) {
      if (_status == GlassGlassRefreshIndicatorStatus.drag ||
          _status == GlassGlassRefreshIndicatorStatus.armed) {
        _dismiss(GlassGlassRefreshIndicatorStatus.canceled);
      }
    } else if (notification is ScrollUpdateNotification) {
      if (_status == GlassGlassRefreshIndicatorStatus.drag ||
          _status == GlassGlassRefreshIndicatorStatus.armed) {
        if (notification.metrics.axisDirection == AxisDirection.down) {
          _dragOffset = _dragOffset! - notification.scrollDelta!;
        } else if (notification.metrics.axisDirection == AxisDirection.up) {
          _dragOffset = _dragOffset! + notification.scrollDelta!;
        }
        _checkDragOffset(notification.metrics.viewportDimension);
      }
      if (_status == GlassGlassRefreshIndicatorStatus.armed &&
          notification.dragDetails == null) {
        // On iOS start the refresh when the Scrollable bounces back from the
        // overscroll (ScrollNotification indicating this don't have dragDetails
        // because the scroll activity is not directly triggered by a drag).
        _show();
      }
    } else if (notification is OverscrollNotification) {
      if (_status == GlassGlassRefreshIndicatorStatus.drag ||
          _status == GlassGlassRefreshIndicatorStatus.armed) {
        if (notification.metrics.axisDirection == AxisDirection.down) {
          _dragOffset = _dragOffset! - notification.overscroll;
        } else if (notification.metrics.axisDirection == AxisDirection.up) {
          _dragOffset = _dragOffset! + notification.overscroll;
        }
        _checkDragOffset(notification.metrics.viewportDimension);
      }
    } else if (notification is ScrollEndNotification) {
      switch (_status) {
        case GlassGlassRefreshIndicatorStatus.armed:
          if (_positionController.value < 1.0 / _kDragSizeFactorLimit) {
            _dismiss(GlassGlassRefreshIndicatorStatus.canceled);
          } else {
            _show();
          }
        case GlassGlassRefreshIndicatorStatus.drag:
          _dismiss(GlassGlassRefreshIndicatorStatus.canceled);
        case GlassGlassRefreshIndicatorStatus.canceled:
        case GlassGlassRefreshIndicatorStatus.done:
        case GlassGlassRefreshIndicatorStatus.refresh:
        case GlassGlassRefreshIndicatorStatus.snap:
        case null:
          // do nothing
          break;
      }
    }
    return false;
  }

  bool _handleIndicatorNotification(
    OverscrollIndicatorNotification notification,
  ) {
    if (notification.depth != 0 || !notification.leading) {
      return false;
    }
    if (_status == GlassGlassRefreshIndicatorStatus.drag) {
      notification.disallowIndicator();
      return true;
    }
    return false;
  }

  bool _start(AxisDirection direction) {
    assert(_status == null);
    assert(_isIndicatorAtTop == null);
    assert(_dragOffset == null);
    switch (direction) {
      case AxisDirection.down:
      case AxisDirection.up:
        _isIndicatorAtTop = true;
      case AxisDirection.left:
      case AxisDirection.right:
        _isIndicatorAtTop = null;
        // we do not support horizontal scroll views.
        return false;
    }
    _dragOffset = 0.0;
    _scaleController.value = 0.0;
    _positionController.value = 0.0;
    return true;
  }

  void _checkDragOffset(double containerExtent) {
    assert(
      _status == GlassGlassRefreshIndicatorStatus.drag ||
          _status == GlassGlassRefreshIndicatorStatus.armed,
    );
    final double newValue =
        _dragOffset! / (containerExtent * _kDragContainerExtentPercentage);
    const armThreshold = 1.0 / _kDragSizeFactorLimit;
    const unarmThreshold = armThreshold - 0.04;
    _positionController.value = clampDouble(
      newValue,
      0.0,
      1.0,
    ); // This triggers various rebuilds.
    if (_status == GlassGlassRefreshIndicatorStatus.drag &&
        _positionController.value >= armThreshold) {
      _status = GlassGlassRefreshIndicatorStatus.armed;
      unawaited(
        AppInteractionFeedback.trigger(AppInteractionFeedbackType.selection),
      );
      widget.onStatusChange?.call(_status);
    } else if (_status == GlassGlassRefreshIndicatorStatus.armed &&
        _positionController.value < unarmThreshold) {
      _status = GlassGlassRefreshIndicatorStatus.drag;
      widget.onStatusChange?.call(_status);
    }
  }

  // Stop showing the refresh indicator.
  Future<void> _dismiss(GlassGlassRefreshIndicatorStatus newMode) async {
    final fadeDuration =
        MediaQuery.disableAnimationsOf(context) ||
            !TickerMode.valuesOf(context).enabled
        ? Duration.zero
        : kAppFadeDuration;
    await Future<void>.value();
    if (!mounted) return;
    // This can only be called from _show() when refreshing and
    // _handleScrollNotification in response to a ScrollEndNotification or
    // direction change.
    assert(
      newMode == GlassGlassRefreshIndicatorStatus.canceled ||
          newMode == GlassGlassRefreshIndicatorStatus.done,
    );
    setState(() {
      _status = newMode;
      widget.onStatusChange?.call(_status);
    });
    switch (_status!) {
      case GlassGlassRefreshIndicatorStatus.done:
        await _scaleController.animateTo(
          1.0,
          duration: fadeDuration,
          curve: kAppFadeCurve,
        );
      case GlassGlassRefreshIndicatorStatus.canceled:
        await _positionController.animateTo(
          0.0,
          duration: fadeDuration == Duration.zero
              ? Duration.zero
              : _kIndicatorScaleDuration,
          curve: kAppSpringCurve,
        );
      case GlassGlassRefreshIndicatorStatus.armed:
      case GlassGlassRefreshIndicatorStatus.drag:
      case GlassGlassRefreshIndicatorStatus.refresh:
      case GlassGlassRefreshIndicatorStatus.snap:
        assert(false);
    }
    if (mounted && _status == newMode) {
      _dragOffset = null;
      _isIndicatorAtTop = null;
      setState(() {
        _status = null;
      });
      UiInteractionCoordinator.instance.endInteraction(this);
    }
  }

  void _show() {
    assert(_status != GlassGlassRefreshIndicatorStatus.refresh);
    assert(_status != GlassGlassRefreshIndicatorStatus.snap);
    // Keep prepared catalog updates out of the refresh/fade frames. Scanning
    // continues; the existing deferred streams publish after the indicator.
    final completer = Completer<void>();
    _completePendingRefresh();
    _pendingRefreshCompleter = completer;
    _pendingRefreshFuture = completer.future;
    setState(() {
      _status = GlassGlassRefreshIndicatorStatus.snap;
      widget.onStatusChange?.call(_status);
    });
    _syncRefreshInteraction();
    _positionController
        .animateTo(
          1.0 / _kDragSizeFactorLimit,
          duration: _kIndicatorSnapDuration,
          curve: kAppSpringCurve,
        )
        .then<void>(
          (void value) {
            if (!mounted || _status != GlassGlassRefreshIndicatorStatus.snap) {
              if (identical(_pendingRefreshCompleter, completer)) {
                _completePendingRefresh();
              }
              return;
            }
            setState(() {
              // Show the indeterminate progress indicator.
              _status = GlassGlassRefreshIndicatorStatus.refresh;
            });

            unawaited(
              AppInteractionFeedback.trigger(
                AppInteractionFeedbackType.confirmation,
              ),
            );
            final Future<void> refreshResult = widget.onRefresh();
            refreshResult.whenComplete(() {
              if (identical(_pendingRefreshCompleter, completer)) {
                _completePendingRefresh();
              }
              if (mounted &&
                  _status == GlassGlassRefreshIndicatorStatus.refresh) {
                _dismiss(GlassGlassRefreshIndicatorStatus.done);
              }
            });
          },
          onError: (Object _, StackTrace _) {
            if (identical(_pendingRefreshCompleter, completer)) {
              _completePendingRefresh();
            }
          },
        );
  }

  /// Show the refresh indicator and run the refresh callback as if it had
  /// been started interactively. If this method is called while the refresh
  /// callback is running, it quietly does nothing.
  ///
  /// Creating the [RefreshIndicator] with a [GlobalKey<GlassRefreshIndicatorState>]
  /// makes it possible to refer to the [GlassRefreshIndicatorState].
  ///
  /// The future returned from this method completes when the
  /// [RefreshIndicator.onRefresh] callback's future completes.
  ///
  /// If you await the future returned by this function from a [State], you
  /// should check that the state is still [mounted] before calling [setState].
  ///
  /// When initiated in this manner, the refresh indicator is independent of any
  /// actual scroll view. It defaults to showing the indicator at the top. To
  /// show it at the bottom, set `atTop` to false.
  Future<void> show({bool atTop = true}) {
    if (_status != GlassGlassRefreshIndicatorStatus.refresh &&
        _status != GlassGlassRefreshIndicatorStatus.snap) {
      if (_status == null) {
        _start(atTop ? AxisDirection.down : AxisDirection.up);
      }
      _show();
    }
    return _pendingRefreshFuture;
  }

  @protected
  @override
  Widget build(BuildContext context) {
    assert(debugCheckHasMaterialLocalizations(context));
    final lockChild =
        widget.lockChildWhileRefreshing &&
        (_status == GlassGlassRefreshIndicatorStatus.snap ||
            _status == GlassGlassRefreshIndicatorStatus.refresh ||
            _status == GlassGlassRefreshIndicatorStatus.done);
    final Widget child = NotificationListener<ScrollNotification>(
      onNotification: _handleScrollNotification,
      child: NotificationListener<OverscrollIndicatorNotification>(
        onNotification: _handleIndicatorNotification,
        child: widget.lockChildWhileRefreshing
            ? ScrollConfiguration(
                behavior: ScrollConfiguration.of(
                  context,
                ).copyWith(overscroll: false),
                child: IgnorePointer(ignoring: lockChild, child: widget.child),
              )
            : widget.child,
      ),
    );
    assert(() {
      if (_status == null) {
        assert(_dragOffset == null);
        assert(_isIndicatorAtTop == null);
      } else {
        assert(_dragOffset != null);
        assert(_isIndicatorAtTop != null);
      }
      return true;
    }());

    final bool showIndeterminateIndicator =
        _status == GlassGlassRefreshIndicatorStatus.refresh ||
        _status == GlassGlassRefreshIndicatorStatus.done;

    return Stack(
      children: <Widget>[
        child,
        if (_status != null)
          Positioned(
            top: _isIndicatorAtTop! ? widget.edgeOffset : null,
            bottom: !_isIndicatorAtTop! ? widget.edgeOffset : null,
            left: 0.0,
            right: 0.0,
            child: Align(
              alignment: _isIndicatorAtTop!
                  ? Alignment.topCenter
                  : Alignment.bottomCenter,
              child: AnimatedBuilder(
                animation: _indicatorListenable,
                builder: (BuildContext context, Widget? child) {
                  // A normal upward drag also prepares refresh state at the
                  // edge. Mount artwork only once the pull becomes visible.
                  if (_positionController.value == 0 &&
                      !showIndeterminateIndicator) {
                    return const SizedBox.shrink();
                  }
                  final opacity = (_scaleFactor.value * _dragOpacity.value)
                      .clamp(0.0, 1.0);
                  if (opacity <= 0.001) {
                    return const SizedBox.shrink();
                  }
                  final cs = Theme.of(context).colorScheme;
                  final baseIndicatorColor = _valueColor.value ?? cs.primary;
                  final effectiveValueColor = AlwaysStoppedAnimation<Color>(
                    baseIndicatorColor.withValues(
                      alpha: baseIndicatorColor.a * opacity,
                    ),
                  );
                  final Widget innerIndicator = RefreshProgressIndicator(
                    semanticsLabel:
                        widget.semanticsLabel ??
                        MaterialLocalizations.of(
                          context,
                        ).refreshIndicatorSemanticLabel,
                    semanticsValue: widget.semanticsValue,
                    value: showIndeterminateIndicator ? null : _value.value,
                    valueColor: effectiveValueColor,
                    backgroundColor: Colors.transparent,
                    strokeWidth: widget.strokeWidth,
                    elevation: 0.0,
                  );

                  final tokens = AppDesignTokens.of(context);
                  final surfaceColor =
                      widget.backgroundColor ?? cs.surfaceContainerHigh;
                  // Fade blur and surface alpha directly instead of wrapping
                  // BackdropFilter inside nested FadeTransition OpacityLayers.
                  final borderColor = appOverlayBorderColor(
                    cs,
                    tokens,
                    elevated: true,
                  );
                  final Widget materialIndicator = DecoratedBox(
                    position: DecorationPosition.foreground,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: borderColor.withValues(
                          alpha: borderColor.a * opacity,
                        ),
                      ),
                    ),
                    child: AppGlassSurface(
                      enabled: tokens.barGlassEnabled,
                      backgroundColor: surfaceColor.withValues(
                        alpha: surfaceColor.a * opacity,
                      ),
                      borderRadius: AppRadius.borderCapsule,
                      blurSigma: 4,
                      blurProgress: opacity,
                      child: innerIndicator,
                    ),
                  );

                  final Widget cupertinoIndicator = Opacity(
                    opacity: opacity,
                    child: CupertinoActivityIndicator(color: widget.color),
                  );

                  final Widget indicatorWidget =
                      switch (widget._indicatorType) {
                        _IndicatorType.material => materialIndicator,
                        _IndicatorType.adaptive =>
                          (Theme.of(context).platform == TargetPlatform.iOS ||
                                  Theme.of(context).platform ==
                                      TargetPlatform.macOS)
                              ? cupertinoIndicator
                              : materialIndicator,
                        _IndicatorType.noSpinner => const SizedBox.shrink(),
                      };

                  final double translationY =
                      (_isIndicatorAtTop! ? 1.0 : -1.0) *
                      (_positionFactor.value * widget.displacement);

                  return RepaintBoundary(
                    child: Transform.translate(
                      offset: Offset(0.0, translationY),
                      child: ScaleTransition(
                        scale: _scaleFactor,
                        child: indicatorWidget,
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
      ],
    );
  }
}

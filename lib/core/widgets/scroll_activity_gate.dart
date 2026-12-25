import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../ui/ui_interaction_coordinator.dart';

/// Dispatched by scrollbars while the user drags the thumb so scroll gates can
/// keep visible cover decoding active instead of treating thumb jumps as flings.
class ScrollbarDragNotification extends Notification
    with ViewportNotificationMixin {
  ScrollbarDragNotification({required this.isDragging});

  final bool isDragging;
}

class ScrollActivityGate extends StatefulWidget {
  const ScrollActivityGate({
    super.key,
    required this.child,
    this.axis = Axis.vertical,
    this.deferVisualUpdates = false,
    this.idleDelay = const Duration(milliseconds: 160),
    this.maxNotificationDepth = 0,
    this.onMetricsChanged,
  }) : assert(maxNotificationDepth >= 0);

  final Widget child;
  final Axis axis;
  final bool deferVisualUpdates;
  final Duration idleDelay;
  final int maxNotificationDepth;
  final VoidCallback? onMetricsChanged;

  static bool isScrollingOf(BuildContext context) {
    final scope = context
        .dependOnInheritedWidgetOfExactType<_ScrollActivityScope>();
    return scope?.notifier?.value ?? false;
  }

  static bool isScrollingWithoutDependencyOf(BuildContext context) {
    final scope = context.getInheritedWidgetOfExactType<_ScrollActivityScope>();
    return scope?.notifier?.value ?? false;
  }

  /// Animation owners can react directly without rebuilding their text/layout.
  static ValueListenable<bool>? scrollingListenableOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_ScrollActivityScope>()?.notifier;

  static ValueListenable<bool>? fastScrollingListenableOf(
    BuildContext context,
  ) => context
      .getInheritedWidgetOfExactType<_ScrollActivityScope>()
      ?.fastScrolling;

  static bool isFastScrollingWithoutDependencyOf(BuildContext context) =>
      fastScrollingListenableOf(context)?.value ?? false;

  @override
  State<ScrollActivityGate> createState() => _ScrollActivityGateState();
}

class _ScrollActivityGateState extends State<ScrollActivityGate> {
  late final ValueNotifier<bool> _isScrolling = ValueNotifier<bool>(false);
  final ValueNotifier<bool> _isFastScrolling = ValueNotifier<bool>(false);
  final Object _interactionSource = Object();
  Timer? _idleTimer;
  Timer? _slowTimer;
  Duration? _sampleTime;
  double? _samplePixels;
  bool _fastScrolling = false;
  bool _scrollbarDragging = false;
  bool _tickerModeEnabled = true;
  bool _scrolling = false;
  bool _scrollingUpdateScheduled = false;
  bool _fastScrollingUpdateScheduled = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _tickerModeEnabled = TickerMode.valuesOf(context).enabled;
    if (!_tickerModeEnabled) {
      _idleTimer?.cancel();
      _idleTimer = null;
      _scrolling = false;
      _scrollbarDragging = false;
      _resetSpeed(deferNotification: true);
      _publishScrolling(defer: true);
      UiInteractionCoordinator.instance.cancelInteraction(_interactionSource);
    }
  }

  @override
  void dispose() {
    _idleTimer?.cancel();
    _slowTimer?.cancel();
    UiInteractionCoordinator.instance.cancelInteraction(_interactionSource);
    _isScrolling.dispose();
    _isFastScrolling.dispose();
    super.dispose();
  }

  bool _handleScrollNotification(ScrollNotification notification) {
    if (!_tickerModeEnabled ||
        notification.depth > widget.maxNotificationDepth ||
        notification.metrics.axis != widget.axis) {
      return false;
    }

    if (notification is ScrollStartNotification ||
        notification is ScrollUpdateNotification ||
        notification is OverscrollNotification) {
      _idleTimer?.cancel();
      _idleTimer = null;
      _setScrolling(true);
      _sampleSpeed(notification);
    } else if (notification is ScrollEndNotification) {
      // A cancelled thumb drag ends the scroll position without calling
      // handleThumbPressEnd, so clear scrollbar-drag mode on scroll end too.
      _scrollbarDragging = false;
      // A held drag can pause between updates without ending the interaction.
      // Arm one quiet-window timer at the end, rather than on every frame.
      _scheduleIdle();
    }
    return false;
  }

  bool _handleScrollbarDragNotification(
    ScrollbarDragNotification notification,
  ) {
    if (!_tickerModeEnabled ||
        notification.depth > widget.maxNotificationDepth) {
      return false;
    }
    _scrollbarDragging = notification.isDragging;
    if (notification.isDragging) {
      _resetSpeed();
      // A scrollbar thumb can stay pressed indefinitely while browsing or
      // waiting at the bottom for pagination. Keep _isScrolling true for
      // decorative animations, but release coordinator deferral unless this
      // gate explicitly defers visual updates.
      if (!widget.deferVisualUpdates) {
        UiInteractionCoordinator.instance.cancelInteraction(_interactionSource);
      }
    } else {
      _sampleTime = null;
      _samplePixels = null;
    }
    return true;
  }

  void _sampleSpeed(ScrollNotification notification) {
    if (_scrollbarDragging || notification.metrics.axis != Axis.vertical) return;
    final time = SchedulerBinding.instance.currentSystemFrameTimeStamp;
    final pixels = notification.metrics.pixels;
    final previousTime = _sampleTime;
    final previousPixels = _samplePixels;
    if (notification is ScrollStartNotification || previousTime == null) {
      _sampleTime = time;
      _samplePixels = pixels;
      return;
    }
    final elapsed = (time - previousTime).inMicroseconds;
    if (elapsed <= 0) return;
    _sampleTime = time;
    _samplePixels = pixels;
    final extent = notification.metrics.viewportDimension;
    if (extent <= 0 || previousPixels == null) return;
    final speed = (pixels - previousPixels).abs() * 1000000 / elapsed / extent;
    if (speed >= 2) {
      _slowTimer?.cancel();
      _slowTimer = null;
      _setFastScrolling(true);
    } else if (speed < 0.5 && _fastScrolling) {
      _slowTimer ??= Timer(const Duration(milliseconds: 120), () {
        _slowTimer = null;
        _setFastScrolling(false);
      });
    } else {
      _slowTimer?.cancel();
      _slowTimer = null;
    }
  }

  void _resetSpeed({bool deferNotification = false}) {
    _slowTimer?.cancel();
    _slowTimer = null;
    _sampleTime = null;
    _samplePixels = null;
    _setFastScrolling(false, defer: deferNotification);
  }

  void _setFastScrolling(bool value, {bool defer = false}) {
    if (_fastScrolling == value) return;
    _fastScrolling = value;
    if (defer ||
        SchedulerBinding.instance.schedulerPhase ==
            SchedulerPhase.persistentCallbacks) {
      if (_fastScrollingUpdateScheduled) return;
      _fastScrollingUpdateScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _fastScrollingUpdateScheduled = false;
        if (mounted) _isFastScrolling.value = _fastScrolling;
      });
    } else {
      _isFastScrolling.value = value;
    }
  }

  void _setScrolling(bool value) {
    if (_scrolling == value) return;
    _scrolling = value;
    if (value) {
      if (!_scrollbarDragging || widget.deferVisualUpdates) {
        UiInteractionCoordinator.instance.beginInteraction(
          _interactionSource,
          deferVisualUpdates: widget.deferVisualUpdates,
        );
      }
    } else {
      // _scheduleIdle already waited widget.idleDelay; avoid stacking a second
      // coordinator idleDelay tail on top of it.
      UiInteractionCoordinator.instance.cancelInteraction(_interactionSource);
    }
    _publishScrolling();
  }

  void _publishScrolling({bool defer = false}) {
    if (!defer &&
        SchedulerBinding.instance.schedulerPhase !=
            SchedulerPhase.persistentCallbacks) {
      _isScrolling.value = _scrolling;
      return;
    }
    if (_scrollingUpdateScheduled) return;
    _scrollingUpdateScheduled = true;
    // Resizing columns can start a ballistic correction during viewport layout.
    // Protect interaction immediately, but notify dependent widgets after layout.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollingUpdateScheduled = false;
      if (mounted) _isScrolling.value = _scrolling;
    });
  }

  void _scheduleIdle() {
    _idleTimer?.cancel();
    _idleTimer = Timer(widget.idleDelay, () {
      _idleTimer = null;
      _resetSpeed();
      _setScrolling(false);
    });
  }

  @override
  Widget build(BuildContext context) {
    return _ScrollActivityScope(
      notifier: _isScrolling,
      fastScrolling: _isFastScrolling,
      child: NotificationListener<ScrollbarDragNotification>(
        onNotification: _handleScrollbarDragNotification,
        child: NotificationListener<ScrollNotification>(
          onNotification: _handleScrollNotification,
          child: widget.onMetricsChanged == null
              ? widget.child
              : NotificationListener<ScrollMetricsNotification>(
                  onNotification: (notification) {
                    if (notification.depth <= widget.maxNotificationDepth) {
                      widget.onMetricsChanged?.call();
                    }
                    return false;
                  },
                  child: widget.child,
                ),
        ),
      ),
    );
  }
}

class _ScrollActivityScope extends InheritedNotifier<ValueNotifier<bool>> {
  const _ScrollActivityScope({
    required super.notifier,
    required this.fastScrolling,
    required super.child,
  });

  final ValueNotifier<bool> fastScrolling;
}

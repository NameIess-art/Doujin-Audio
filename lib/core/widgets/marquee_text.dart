import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import 'horizontal_edge_fade_scroll.dart';
import 'scroll_activity_gate.dart';

class MarqueePauseScope extends StatefulWidget {
  const MarqueePauseScope({
    super.key,
    required this.isPaused,
    required this.child,
    this.hoverToRun = false,
  });

  final bool isPaused;
  final Widget child;
  final bool hoverToRun;

  static final ValueNotifier<int> _hoverLockCount = ValueNotifier<int>(0);

  /// Pauses the source item's marquees without unmounting the menu trigger.
  /// Hover layout swaps stay frozen until the context menu closes.
  static VoidCallback holdForContextMenu(BuildContext context) {
    final scope = context.findAncestorStateOfType<_MarqueePauseScopeState>();
    final menuLocks = scope?._ensureMenuLocks();
    _hoverLockCount.value++;
    if (menuLocks != null) menuLocks.value++;
    var released = false;
    return () {
      if (released) return;
      released = true;
      if (scope != null && scope.mounted) {
        final locks = scope._menuLocks;
        if (locks != null) locks.value--;
      }
      // Overlay removal reaches MouseTracker after the next layout. Keep the
      // hovered text tree until its underlying card receives pointer re-entry.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_hoverLockCount.value > 0) _hoverLockCount.value--;
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    };
  }

  static bool isPausedOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<_MarqueePauseScope>()
          ?.isPaused ??
      false;

  @override
  State<MarqueePauseScope> createState() => _MarqueePauseScopeState();
}

class _MarqueePauseScopeState extends State<MarqueePauseScope> {
  ValueNotifier<int>? _menuLocks;
  bool _hovered = false;
  bool _pointerInside = false;
  bool _pointerDown = false;
  bool _hoverActivatedThisFrame = false;
  bool _waitingForHoverUnlock = false;
  ValueListenable<bool>? _scrollActivity;

  ValueNotifier<int> _ensureMenuLocks() => _menuLocks ??= ValueNotifier<int>(0);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_scrollActivity != null || _pointerInside != _hovered) {
      _bindScrollActivity();
    }
  }

  @override
  void didUpdateWidget(covariant MarqueePauseScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.hoverToRun != oldWidget.hoverToRun) {
      _stopWaitingForHoverUnlock();
      _detachScrollActivity();
      _pointerInside = _hovered = _pointerDown = _hoverActivatedThisFrame =
          false;
    }
  }

  void _detachScrollActivity() {
    _scrollActivity?.removeListener(_syncHover);
    _scrollActivity = null;
  }

  void _bindScrollActivity() {
    final activity = widget.hoverToRun
        ? ScrollActivityGate.scrollingListenableOf(context)
        : null;
    if (!identical(activity, _scrollActivity)) {
      _scrollActivity?.removeListener(_syncHover);
      _scrollActivity = activity;
      _scrollActivity?.addListener(_syncHover);
    }
    _syncHover();
  }

  void _stopWaitingForHoverUnlock() {
    if (!_waitingForHoverUnlock) return;
    _waitingForHoverUnlock = false;
    MarqueePauseScope._hoverLockCount.removeListener(_handleHoverLockChanged);
  }

  void _handleHoverLockChanged() {
    if (MarqueePauseScope._hoverLockCount.value > 0) return;
    _stopWaitingForHoverUnlock();
    if (mounted) _syncHover();
  }

  void _syncHover() {
    // Wheel scrolling moves cards beneath a stationary pointer. Keep the
    // existing text tree until idle instead of mounting horizontal viewports
    // for every card the pointer crosses; their tickers already pause on scroll.
    // Also freeze layout swaps while a pointer press or context menu is active
    // so direct clicks and menu navigation never remount the menu trigger.
    if (!widget.hoverToRun || _hovered == _pointerInside) {
      _detachScrollActivity();
      return;
    }
    final isScrolling =
        _scrollActivity?.value ??
        ScrollActivityGate.isScrollingWithoutDependencyOf(context);
    if (isScrolling) {
      if (_scrollActivity == null) {
        _scrollActivity = ScrollActivityGate.scrollingListenableOf(context);
        _scrollActivity?.addListener(_syncHover);
      }
      return;
    }
    _detachScrollActivity();
    if (_pointerInside && _pointerDown && !_hovered) {
      return;
    }
    if (MarqueePauseScope._hoverLockCount.value > 0) {
      if (!_waitingForHoverUnlock) {
        _waitingForHoverUnlock = true;
        MarqueePauseScope._hoverLockCount.addListener(_handleHoverLockChanged);
      }
      return;
    }
    _stopWaitingForHoverUnlock();
    final activating = !_hovered && _pointerInside;
    setState(() {
      _hovered = _pointerInside;
      _hoverActivatedThisFrame = activating;
    });
  }

  void _setPointerInside(bool value) {
    _pointerInside = value;
    _syncHover();
  }

  void _handlePointerDown(PointerDownEvent _) {
    _pointerDown = true;
    // Pointer enter runs in MouseTracker right before Listener.onPointerDown
    // within the same event dispatch. Undo a pending idle->hovered flip before
    // the frame builds so nested recognizers stay mounted for this press.
    if (_hoverActivatedThisFrame && _hovered) {
      setState(() {
        _hovered = false;
        _hoverActivatedThisFrame = false;
      });
    }
  }

  void _handlePointerReleased() {
    if (!_pointerDown) return;
    _pointerDown = false;
    // GestureArena resolves secondary tap right after Listener.onPointerUp.
    // Sync hover in a microtask so an opening context menu can hold the lock.
    scheduleMicrotask(() {
      if (mounted) _syncHover();
    });
  }

  @override
  void dispose() {
    _stopWaitingForHoverUnlock();
    _scrollActivity?.removeListener(_syncHover);
    _menuLocks?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _hoverActivatedThisFrame = false;
    final parentScope = context
        .dependOnInheritedWidgetOfExactType<_MarqueePauseScope>();
    final child = _MarqueePauseScope(
      scopeState: this,
      isPaused:
          widget.isPaused ||
          (parentScope?.isPaused ?? false) ||
          (widget.hoverToRun && !_hovered),
      hoverToRun: widget.hoverToRun || (parentScope?.hoverToRun ?? false),
      child: widget.child,
    );
    return widget.hoverToRun
        ? _MarqueeHoverPointerRegion(
            onEnter: _setPointerInside,
            onPointerDown: _handlePointerDown,
            onPointerReleased: _handlePointerReleased,
            child: child,
          )
        : child;
  }
}

class _MarqueeHoverPointerRegion extends SingleChildRenderObjectWidget {
  const _MarqueeHoverPointerRegion({
    required this.onEnter,
    required this.onPointerDown,
    required this.onPointerReleased,
    required super.child,
  });

  final ValueChanged<bool> onEnter;
  final PointerDownEventListener onPointerDown;
  final VoidCallback onPointerReleased;

  @override
  _RenderMarqueeHoverPointerRegion createRenderObject(BuildContext context) =>
      _RenderMarqueeHoverPointerRegion(
        onEnter: onEnter,
        onPointerDown: onPointerDown,
        onPointerReleased: onPointerReleased,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderMarqueeHoverPointerRegion renderObject,
  ) {
    renderObject
      .._onEnter = onEnter
      .._onPointerDown = onPointerDown
      .._onPointerReleased = onPointerReleased;
  }
}

class _RenderMarqueeHoverPointerRegion extends RenderProxyBoxWithHitTestBehavior
    implements MouseTrackerAnnotation {
  _RenderMarqueeHoverPointerRegion({
    required ValueChanged<bool> onEnter,
    required PointerDownEventListener onPointerDown,
    required VoidCallback onPointerReleased,
  }) : _onEnter = onEnter,
       _onPointerDown = onPointerDown,
       _onPointerReleased = onPointerReleased,
       super(behavior: HitTestBehavior.translucent);

  ValueChanged<bool> _onEnter;
  PointerDownEventListener _onPointerDown;
  VoidCallback _onPointerReleased;

  @override
  bool get validForMouseTracker => attached;

  @override
  MouseCursor get cursor => MouseCursor.defer;

  @override
  PointerEnterEventListener get onEnter => (_) => _onEnter(true);

  @override
  PointerExitEventListener get onExit => (_) => _onEnter(false);

  @override
  void handleEvent(PointerEvent event, BoxHitTestEntry entry) {
    if (event is PointerDownEvent) {
      _onPointerDown(event);
    } else if (event is PointerUpEvent || event is PointerCancelEvent) {
      _onPointerReleased();
    }
  }
}

class _MarqueePauseScope extends InheritedWidget {
  const _MarqueePauseScope({
    required this.scopeState,
    required this.isPaused,
    required this.hoverToRun,
    required super.child,
  });
  final bool isPaused;
  final bool hoverToRun;
  final _MarqueePauseScopeState scopeState;

  ValueListenable<int> get menuLocks => scopeState._ensureMenuLocks();

  @override
  bool updateShouldNotify(_MarqueePauseScope oldWidget) =>
      isPaused != oldWidget.isPaused || hoverToRun != oldWidget.hoverToRun;
}

class MarqueeText extends StatefulWidget {
  const MarqueeText({
    super.key,
    required this.text,
    this.style,
    this.pauseDuration = const Duration(milliseconds: 1500),
    this.scrollSpeed = 30.0,
    this.edgePadding = 8.0,
    this.forceMarquee = false,
    this.animateOnAndroid = false,
    this.child,
  });

  final String text;
  final TextStyle? style;
  final Duration pauseDuration;
  final double scrollSpeed;
  final double edgePadding;
  final bool forceMarquee;
  final bool animateOnAndroid;
  final Widget? child;

  @override
  State<MarqueeText> createState() => _MarqueeTextState();
}

class _MarqueeController extends ScrollController {
  _MarqueeController() : super(keepScrollOffset: false);

  @override
  _MarqueePosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _MarqueePosition(
    physics: physics,
    context: context,
    oldPosition: oldPosition,
  );
}

class _MarqueePosition extends ScrollPositionWithSingleContext {
  _MarqueePosition({
    required super.physics,
    required super.context,
    super.oldPosition,
  }) : super(keepScrollOffset: false);

  // Notify viewport paint and edge fades without starting and ending a
  // separate scroll activity on every tick.
  void moveToFrame(double offset) {
    final previous = pixels;
    if (previous == offset) return;
    forcePixels(offset);
    if (previous <= minScrollExtent + 0.5 ||
        offset <= minScrollExtent + 0.5 ||
        previous >= maxScrollExtent - 0.5 ||
        offset >= maxScrollExtent - 0.5) {
      didUpdateScrollPositionBy(offset - previous);
    }
  }
}

class _MarqueeTextState extends State<MarqueeText>
    with SingleTickerProviderStateMixin {
  // Marquee progress must not share PageStorage offsets with the parent list.
  ScrollController? _controller;
  Ticker? _ticker;
  Timer? _pauseTimer;
  Duration? _previousTick;
  double? _returnFrom;
  Duration _returnElapsed = Duration.zero;
  bool _canAnimate = false;
  bool _pausedHoverScope = false;
  bool _pointerDown = false;
  bool _userScrolling = false;
  bool _needsDependencySync = false;
  String? _measuredText;
  TextStyle? _measuredStyle;
  TextDirection? _measuredDirection;
  TextScaler? _measuredScaler;
  double? _measuredWidth;
  ValueListenable<bool>? _scrollActivity;
  ValueListenable<TickerModeData>? _tickerMode;
  ValueListenable<int>? _menuLocks;

  ScrollController _ensureController() => _controller ??= _MarqueeController();

  Ticker _ensureTicker() => _ticker ??= createTicker(_tick);

  bool get _usesStaticAndroidText =>
      defaultTargetPlatform == TargetPlatform.android && !widget.animateOnAndroid;

  bool get _pauseRequested =>
      _usesStaticAndroidText || !_canAnimate || (_scrollActivity?.value ?? false);
  bool get _animationAllowed =>
      !_pauseRequested && (_tickerMode?.value.enabled ?? true);

  bool get _shouldRun {
    final controller = _controller;
    return _animationAllowed &&
        (_menuLocks?.value ?? 0) == 0 &&
        !_pointerDown &&
        !_userScrolling &&
        controller != null &&
        controller.hasClients &&
        controller.position.hasContentDimensions &&
        controller.position.maxScrollExtent > 0;
  }

  void _syncDependencies() {
    if (_usesStaticAndroidText) {
      _canAnimate = false;
      _pausedHoverScope = false;
      _menuLocks?.removeListener(_syncTicker);
      _menuLocks = null;
      _tickerMode?.removeListener(_syncTicker);
      _tickerMode = null;
      _scrollActivity?.removeListener(_handleScrollActivity);
      _scrollActivity = null;
      _cancelPauseTimer();
      _ticker?.stop();
      return;
    }
    final pauseScope = context
        .dependOnInheritedWidgetOfExactType<_MarqueePauseScope>();
    final isPaused = pauseScope?.isPaused ?? false;
    final hoverToRun = pauseScope?.hoverToRun ?? false;
    _pausedHoverScope = isPaused && hoverToRun;
    final menuLocks = _pausedHoverScope ? null : pauseScope?.menuLocks;
    if (!identical(menuLocks, _menuLocks)) {
      _menuLocks?.removeListener(_syncTicker);
      _menuLocks = menuLocks;
      _menuLocks?.addListener(_syncTicker);
    }
    if (_pausedHoverScope) {
      _canAnimate = false;
      _tickerMode?.removeListener(_syncTicker);
      _tickerMode = null;
      _scrollActivity?.removeListener(_handleScrollActivity);
      _scrollActivity = null;
      _cancelPauseTimer();
      _ticker?.stop();
      return;
    }
    _canAnimate = !MediaQuery.disableAnimationsOf(context) && !isPaused;
    final tickerMode = TickerMode.getValuesNotifier(context);
    if (!identical(tickerMode, _tickerMode)) {
      _tickerMode?.removeListener(_syncTicker);
      _tickerMode = tickerMode;
      tickerMode.addListener(_syncTicker);
    }
    final activity = ScrollActivityGate.scrollingListenableOf(context);
    if (!identical(activity, _scrollActivity)) {
      _scrollActivity?.removeListener(_handleScrollActivity);
      _scrollActivity = activity;
      _scrollActivity?.addListener(_handleScrollActivity);
    }
    _handleScrollActivity();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _needsDependencySync = false;
    _syncDependencies();
  }

  void _handleScrollActivity() {
    _syncTicker();
    final controller = _controller;
    if (_pauseRequested &&
        controller != null &&
        controller.hasClients &&
        controller.offset != 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final current = _controller;
        if (mounted &&
            _pauseRequested &&
            current != null &&
            current.hasClients) {
          current.jumpTo(0);
        }
      });
    }
  }

  @override
  void didUpdateWidget(MarqueeText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animateOnAndroid != widget.animateOnAndroid) {
      if (_usesStaticAndroidText) {
        _needsDependencySync = false;
        _syncDependencies();
      } else {
        _needsDependencySync = true;
      }
    }
    if (oldWidget.text != widget.text) {
      _cancelPauseTimer();
      _ticker?.stop();
      final controller = _controller;
      if (controller != null && controller.hasClients) controller.jumpTo(0);
      _returnFrom = null;
    }
    _syncTicker();
  }

  void _cancelPauseTimer() {
    _pauseTimer?.cancel();
    _pauseTimer = null;
  }

  void _schedulePause(Duration duration) {
    _ticker?.stop();
    _cancelPauseTimer();
    _pauseTimer = Timer(duration, () {
      _pauseTimer = null;
      if (!mounted || !_shouldRun) return;
      _previousTick = null;
      _ensureTicker().start();
    });
  }

  void _syncTicker() {
    if (!mounted) return;
    final shouldRun = _shouldRun;
    if (shouldRun && !(_ticker?.isActive ?? false) && _pauseTimer == null) {
      _previousTick = null;
      final hoverToRun =
          context
              .getInheritedWidgetOfExactType<_MarqueePauseScope>()
              ?.hoverToRun ??
          false;
      final controller = _controller!;
      final atEnd = controller.offset >= controller.position.maxScrollExtent;
      if (atEnd) {
        _beginReturn(controller.offset);
      } else if (controller.offset <= 0 || _returnElapsed == Duration.zero) {
        _returnFrom = null;
      }
      final initialPause =
          defaultTargetPlatform == TargetPlatform.windows && hoverToRun && !atEnd
          ? const Duration(milliseconds: 380)
          : widget.pauseDuration;
      if (initialPause > Duration.zero) {
        _schedulePause(initialPause);
      } else {
        _ensureTicker().start();
      }
    } else if (!shouldRun) {
      _cancelPauseTimer();
      _ticker?.stop();
    }
  }

  void _beginReturn(double offset) {
    _returnFrom = offset;
    _returnElapsed = Duration.zero;
  }

  void _tick(Duration elapsed) {
    final controller = _controller;
    if (controller == null || !controller.hasClients) {
      _ticker?.stop();
      return;
    }
    final previous = _previousTick;
    _previousTick = elapsed;
    if (previous == null) return;
    final delta = elapsed - previous;
    final position = controller.position as _MarqueePosition;
    final end = position.maxScrollExtent;
    final from = _returnFrom;
    if (from != null) {
      const duration = Duration(milliseconds: 360);
      _returnElapsed += delta;
      final progress = (_returnElapsed.inMicroseconds / duration.inMicroseconds)
          .clamp(0.0, 1.0);
      position.moveToFrame(
        (from * (1 - Curves.easeOutCubic.transform(progress))).clamp(0.0, end),
      );
      if (progress < 1) return;
      _returnFrom = null;
    } else {
      final seconds = delta.inMicroseconds / Duration.microsecondsPerSecond;
      final target = position.pixels + widget.scrollSpeed * seconds;
      position.moveToFrame(target.clamp(0.0, end));
      if (position.pixels < end) return;
      _beginReturn(end);
    }
    if (widget.pauseDuration > Duration.zero) {
      _schedulePause(widget.pauseDuration);
    }
  }

  static TextStyle _metricsStyle(TextStyle style) => TextStyle(
    fontFamily: style.fontFamily,
    fontFamilyFallback: style.fontFamilyFallback,
    fontSize: style.fontSize,
    fontWeight: style.fontWeight,
    fontStyle: style.fontStyle,
    letterSpacing: style.letterSpacing,
    wordSpacing: style.wordSpacing,
    height: style.height,
    leadingDistribution: style.leadingDistribution,
    locale: style.locale,
    fontFeatures: style.fontFeatures,
    fontVariations: style.fontVariations,
    textBaseline: style.textBaseline,
  );

  double _measureTextWidth(BuildContext context) {
    final direction = Directionality.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    final defaultStyle = DefaultTextStyle.of(context).style;
    final effectiveStyle = widget.style == null
        ? defaultStyle
        : defaultStyle.merge(widget.style);
    final metricsStyle = _metricsStyle(effectiveStyle);
    if (_measuredWidth != null &&
        _measuredText == widget.text &&
        _measuredStyle == metricsStyle &&
        _measuredDirection == direction &&
        _measuredScaler == scaler) {
      return _measuredWidth!;
    }
    final painter = TextPainter(
      text: TextSpan(text: widget.text, style: effectiveStyle),
      textDirection: direction,
      textScaler: scaler,
      maxLines: 1,
    )..layout();
    final width = painter.width;
    painter.dispose();
    _measuredText = widget.text;
    _measuredStyle = metricsStyle;
    _measuredDirection = direction;
    _measuredScaler = scaler;
    _measuredWidth = width;
    return width;
  }

  @override
  void dispose() {
    _cancelPauseTimer();
    _menuLocks?.removeListener(_syncTicker);
    _scrollActivity?.removeListener(_handleScrollActivity);
    _tickerMode?.removeListener(_syncTicker);
    _ticker?.dispose();
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_needsDependencySync) {
      _needsDependencySync = false;
      _syncDependencies();
    }
    if (_usesStaticAndroidText || _pausedHoverScope) {
      return widget.child ??
          Text(
            widget.text,
            style: widget.style,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        var needsMarquee = widget.forceMarquee;
        var displayText = widget.text;
        if (constraints.hasBoundedWidth) {
          final width = _measureTextWidth(context);
          if (width > constraints.maxWidth) {
            needsMarquee = true;
          } else if (widget.forceMarquee && width > 0) {
            displayText =
                '${widget.text}        ' *
                ((constraints.maxWidth / width).ceil() + 2);
          }
        }
        if (!needsMarquee) {
          return widget.child ??
              Text(
                widget.text,
                style: widget.style,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              );
        }
        return RepaintBoundary(
          child: NotificationListener<ScrollMetricsNotification>(
            onNotification: (_) {
              _syncTicker();
              return false;
            },
            child: Listener(
              onPointerDown: (_) {
                _pointerDown = true;
                _syncTicker();
              },
              onPointerUp: (_) {
                _pointerDown = false;
                _syncTicker();
              },
              onPointerCancel: (_) {
                _pointerDown = false;
                _syncTicker();
              },
              child: HorizontalEdgeFadeScroll(
                controller: _ensureController(),
                absorbScrollNotifications: true,
                builder: (controller) =>
                    NotificationListener<ScrollNotification>(
                      onNotification: (notification) {
                        if (notification is UserScrollNotification) {
                          _userScrolling =
                              notification.direction != ScrollDirection.idle;
                          _syncTicker();
                        }
                        return false;
                      },
                      child: SingleChildScrollView(
                        controller: controller,
                        scrollDirection: Axis.horizontal,
                        physics: const NeverScrollableScrollPhysics(),
                        padding: EdgeInsets.symmetric(
                          horizontal: widget.edgePadding,
                        ),
                        child:
                            widget.child ??
                            Text(displayText, style: widget.style),
                      ),
                    ),
              ),
            ),
          ),
        );
      },
    );
  }
}

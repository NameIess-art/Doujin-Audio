import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import 'app_buttons.dart';
import 'app_tap_highlight.dart';

/// Reports descendant [AppEntryInkWell] hover state to an enclosing surface
/// (such as a context menu region) so layered highlights never double-stack.
class AppEntryHoverScope extends InheritedWidget {
  const AppEntryHoverScope({
    super.key,
    required this.onHoverChanged,
    required super.child,
  });

  final void Function(Object token, bool hovered) onHoverChanged;

  static void Function(Object token, bool hovered)? maybeOf(
    BuildContext context,
  ) => context
      .getInheritedWidgetOfExactType<AppEntryHoverScope>()
      ?.onHoverChanged;

  @override
  bool updateShouldNotify(AppEntryHoverScope oldWidget) =>
      onHoverChanged != oldWidget.onHoverChanged;
}

/// Entry touch/click ripple with ticker-mute cleanup so covered pages do not
/// retain unfinished release ink when popped back into view.
class AppEntryInkWell extends InkWell {
  const AppEntryInkWell({
    super.key,
    super.splashColor,
    super.hoverColor,
    super.highlightColor = Colors.transparent,
    super.mouseCursor = WidgetStateMouseCursor.clickable,
    super.autofocus,
    super.onTap,
    super.onLongPress,
    super.onHover,
    super.borderRadius,
    super.customBorder,
    super.canRequestFocus,
    super.excludeFromSemantics,
    super.child,
    this.excludeMarkedRegions = false,
    this.lightweight = false,
  });

  final bool excludeMarkedRegions;

  /// Uses a single-RenderObject surface with lazy gesture recognizers for dense
  /// scrolling card lists, preserving [InteractiveInkFeature] and [InkHighlight].
  final bool lightweight;

  @override
  Widget build(BuildContext context) {
    if (lightweight) {
      return _CompactEntryInkWell(
        splashColor: splashColor,
        hoverColor: hoverColor,
        mouseCursor: mouseCursor,
        autofocus: autofocus,
        onTap: onTap,
        onLongPress: onLongPress,
        onHover: onHover,
        borderRadius: borderRadius,
        customBorder: customBorder,
        canRequestFocus: canRequestFocus,
        excludeFromSemantics: excludeFromSemantics,
        excludeMarkedRegions: excludeMarkedRegions,
        child: child,
      );
    }
    final theme = Theme.of(context);
    final animate = !MediaQuery.disableAnimationsOf(context);
    final resolvedHoverColor = hoverColor ?? appHoverTint(theme.colorScheme);
    final hoverObserver = AppEntryHoverScope.maybeOf(context);
    final tracksHover =
        hoverObserver != null &&
        (onTap != null || onLongPress != null) &&
        resolvedHoverColor.a > 0;

    Widget buildInkWell(
      ValueChanged<bool>? onHoverCallback, {
      ValueChanged<bool>? onFocusChange,
    }) => InkWell(
      mouseCursor: mouseCursor,
      splashFactory: excludeMarkedRegions
          ? AppTapHighlightFactory.forEntry(theme.platform, animate: animate)
          : AppTapHighlightFactory.forPlatform(
              theme.platform,
              animate: animate,
            ),
      highlightColor: Colors.transparent,
      hoverDuration: Duration.zero,
      splashColor: splashColor ?? appPressedTint(theme.colorScheme),
      hoverColor: resolvedHoverColor,
      focusColor: theme.platform == TargetPlatform.windows
          ? Colors.transparent
          : null,
      autofocus: autofocus,
      enableFeedback: false,
      onTap: onTap,
      onLongPress: onLongPress,
      onFocusChange: onFocusChange,
      onHover: onHoverCallback == null && onHover == null
          ? null
          : (hovered) {
              onHoverCallback?.call(hovered);
              onHover?.call(hovered);
            },
      borderRadius: borderRadius,
      customBorder: customBorder,
      canRequestFocus: canRequestFocus,
      excludeFromSemantics: excludeFromSemantics,
      child: child,
    );

    final showWindowsFocusRing =
        theme.platform == TargetPlatform.windows && canRequestFocus;
    Widget buildTracked(ValueChanged<bool>? onHoverCallback) {
      if (!showWindowsFocusRing) return buildInkWell(onHoverCallback);
      return _WindowsEntryFocusRing(
        borderRadius: borderRadius,
        customBorder: customBorder,
        builder: (onFocusChange) =>
            buildInkWell(onHoverCallback, onFocusChange: onFocusChange),
      );
    }

    if (!tracksHover) return buildTracked(null);
    return _AppEntryHoverReporter(
      onHoverChanged: hoverObserver,
      builder: buildTracked,
    );
  }

  static final Expando<ThemeData> _animatedEntryThemes = Expando<ThemeData>();
  static final Expando<ThemeData> _staticEntryThemes = Expando<ThemeData>();

  /// Applies entry feedback to Material controls that own their ink response.
  static ThemeData entryTheme(BuildContext context) {
    final theme = Theme.of(context);
    final animate = !MediaQuery.disableAnimationsOf(context);
    final cache = animate ? _animatedEntryThemes : _staticEntryThemes;
    final cached = cache[theme];
    if (cached != null) return cached;
    final resolved = theme.copyWith(
      splashFactory: AppTapHighlightFactory.forPlatform(
        theme.platform,
        animate: animate,
      ),
      splashColor: appPressedTint(theme.colorScheme),
      hoverColor: appHoverTint(theme.colorScheme),
      highlightColor: Colors.transparent,
    );
    cache[theme] = resolved;
    cache[resolved] = resolved;
    return resolved;
  }
}

class _WindowsEntryFocusRing extends StatefulWidget {
  const _WindowsEntryFocusRing({
    required this.borderRadius,
    required this.customBorder,
    required this.builder,
  });

  final BorderRadius? borderRadius;
  final ShapeBorder? customBorder;
  final Widget Function(ValueChanged<bool> onFocusChange) builder;

  @override
  State<_WindowsEntryFocusRing> createState() => _WindowsEntryFocusRingState();
}

class _WindowsEntryFocusRingState extends State<_WindowsEntryFocusRing> {
  bool _focused = false;

  void _handleFocusChange(bool focused) {
    if (_focused == focused) return;
    setState(() => _focused = focused);
  }

  @override
  Widget build(BuildContext context) {
    final child = widget.builder(_handleFocusChange);
    final Decoration decoration;
    if (!_focused) {
      decoration = const BoxDecoration();
    } else {
      final side = BorderSide(
        color: Theme.of(context).colorScheme.primary,
        width: 2,
      );
      final shape = widget.customBorder;
      if (shape is OutlinedBorder) {
        decoration = ShapeDecoration(shape: shape.copyWith(side: side));
      } else {
        decoration = BoxDecoration(
          borderRadius: widget.borderRadius,
          border: Border.fromBorderSide(side),
        );
      }
    }
    return DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: decoration,
      child: child,
    );
  }
}

class _AppEntryHoverReporter extends StatefulWidget {
  const _AppEntryHoverReporter({
    required this.onHoverChanged,
    required this.builder,
  });

  final void Function(Object token, bool hovered) onHoverChanged;
  final Widget Function(ValueChanged<bool> onHover) builder;

  @override
  State<_AppEntryHoverReporter> createState() => _AppEntryHoverReporterState();
}

class _AppEntryHoverReporterState extends State<_AppEntryHoverReporter> {
  final Object _token = Object();
  bool _hovered = false;

  void _handleHover(bool hovered) {
    if (_hovered == hovered) return;
    _hovered = hovered;
    widget.onHoverChanged(_token, hovered);
  }

  @override
  void didUpdateWidget(covariant _AppEntryHoverReporter oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.onHoverChanged != widget.onHoverChanged && _hovered) {
      oldWidget.onHoverChanged(_token, false);
      widget.onHoverChanged(_token, true);
    }
  }

  @override
  void dispose() {
    if (_hovered) {
      _hovered = false;
      widget.onHoverChanged(_token, false);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(_handleHover);
}

class _CompactEntryInkWell extends StatefulWidget {
  const _CompactEntryInkWell({
    this.splashColor,
    this.hoverColor,
    this.mouseCursor,
    required this.autofocus,
    this.onTap,
    this.onLongPress,
    this.onHover,
    this.borderRadius,
    this.customBorder,
    required this.canRequestFocus,
    required this.excludeFromSemantics,
    required this.excludeMarkedRegions,
    this.child,
  });

  final Color? splashColor;
  final Color? hoverColor;
  final MouseCursor? mouseCursor;
  final bool autofocus;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final ValueChanged<bool>? onHover;
  final BorderRadius? borderRadius;
  final ShapeBorder? customBorder;
  final bool canRequestFocus;
  final bool excludeFromSemantics;
  final bool excludeMarkedRegions;
  final Widget? child;

  @override
  State<_CompactEntryInkWell> createState() => _CompactEntryInkWellState();
}

class _CompactEntryInkWellState extends State<_CompactEntryInkWell> {
  final Object _hoverToken = Object();
  bool _hovered = false;
  bool _reportedHover = false;
  void Function(Object token, bool hovered)? _hoverObserver;
  InkHighlight? _hoverHighlight;
  InteractiveInkFeature? _currentSplash;
  final Set<InteractiveInkFeature> _splashes = <InteractiveInkFeature>{};
  FocusNode? _focusNode;
  FocusAttachment? _focusAttachment;
  bool _didAutoFocus = false;
  bool _focused = false;

  bool get _enabled => widget.onTap != null || widget.onLongPress != null;
  bool get _effectiveCanFocus => widget.canRequestFocus && _enabled;
  bool get _needsFocus => _effectiveCanFocus || (widget.autofocus && _enabled);

  void _handleFocusChanged() {
    final focused = _focusNode?.hasPrimaryFocus ?? false;
    if (_focused == focused || !mounted) return;
    setState(() => _focused = focused);
  }

  void _syncFocusNode() {
    final effectiveCanFocus = _effectiveCanFocus;
    if (!_needsFocus || !effectiveCanFocus) {
      if (_focusNode?.hasFocus == true) {
        _focusNode!.unfocus();
      }
      _focusNode?.removeListener(_handleFocusChanged);
      _focusAttachment?.detach();
      _focusAttachment = null;
      _focusNode?.dispose();
      _focusNode = null;
      _didAutoFocus = false;
      _focused = false;
      return;
    }
    final node = _focusNode ??= (FocusNode(
      canRequestFocus: effectiveCanFocus,
    )..addListener(_handleFocusChanged));
    node.canRequestFocus = effectiveCanFocus;
    _focusAttachment ??= node.attach(context, onKeyEvent: _handleKeyEvent);
    _focusAttachment!.reparent();
    if (widget.autofocus && !_didAutoFocus && effectiveCanFocus) {
      _didAutoFocus = true;
      FocusScope.of(context).autofocus(node);
    }
  }

  void _clearHover({bool notifyCallbacks = true}) {
    if (_hoverHighlight != null) {
      _hoverHighlight!.dispose();
      _hoverHighlight = null;
    }
    if (_reportedHover) {
      _reportedHover = false;
      _hoverObserver?.call(_hoverToken, false);
    }
    if (_hovered) {
      _hovered = false;
      if (notifyCallbacks) {
        widget.onHover?.call(false);
      }
    }
  }

  void _clearSplashes() {
    _currentSplash = null;
    if (_splashes.isEmpty) return;
    final active = _splashes.toList(growable: false);
    _splashes.clear();
    for (final splash in active) {
      splash.dispose();
    }
  }

  void _handleHoverChanged(bool hovered) {
    if (!hovered) {
      _clearHover();
      return;
    }
    if (!mounted || !_enabled || _hovered) {
      return;
    }
    final renderObject = context.findRenderObject();
    if (renderObject is! RenderBox || !renderObject.attached) return;
    final theme = Theme.of(context);
    final resolvedHoverColor =
        widget.hoverColor ?? appHoverTint(theme.colorScheme);
    _hovered = true;
    widget.onHover?.call(true);
    if (resolvedHoverColor.a > 0) {
      final observer = _hoverObserver ?? AppEntryHoverScope.maybeOf(context);
      _hoverObserver = observer;
      if (observer != null && !_reportedHover) {
        _reportedHover = true;
        observer(_hoverToken, true);
      }
      final material = Material.maybeOf(context);
      if (material != null) {
        _hoverHighlight?.dispose();
        final highlight = InkHighlight(
          controller: material,
          referenceBox: renderObject,
          color: resolvedHoverColor,
          borderRadius: widget.borderRadius,
          customBorder: widget.customBorder,
          textDirection: Directionality.maybeOf(context) ?? TextDirection.ltr,
          fadeDuration: Duration.zero,
          onRemoved: () {
            if (_hoverHighlight != null) {
              _hoverHighlight = null;
            }
          },
        );
        _hoverHighlight = highlight;
        highlight.activate();
      }
    }
  }

  void _startSplash(Offset localPosition) {
    if (!mounted || !_enabled) return;
    final renderObject = context.findRenderObject();
    final material = Material.maybeOf(context);
    if (renderObject is! RenderBox || !renderObject.attached || material == null) {
      return;
    }
    final theme = Theme.of(context);
    final animate = !MediaQuery.disableAnimationsOf(context);
    final factory = widget.excludeMarkedRegions
        ? AppTapHighlightFactory.forEntry(theme.platform, animate: animate)
        : AppTapHighlightFactory.forPlatform(theme.platform, animate: animate);
    late final InteractiveInkFeature splash;
    splash = factory.create(
      controller: material,
      referenceBox: renderObject,
      position: localPosition,
      color: widget.splashColor ?? appPressedTint(theme.colorScheme),
      textDirection: Directionality.maybeOf(context) ?? TextDirection.ltr,
      containedInkWell: true,
      borderRadius: widget.borderRadius,
      customBorder: widget.customBorder,
      onRemoved: () {
        _splashes.remove(splash);
        if (identical(_currentSplash, splash)) {
          _currentSplash = null;
        }
      },
    );
    if (splash is NoSplash) return;
    _splashes.add(splash);
    _currentSplash = splash;
  }

  void _confirmSplash() {
    _currentSplash?.confirm();
    _currentSplash = null;
  }

  void _cancelSplash() {
    _currentSplash?.cancel();
    _currentSplash = null;
  }

  void _handleTap() {
    _confirmSplash();
    widget.onTap?.call();
  }

  void _handleLongPress() {
    _confirmSplash();
    widget.onLongPress?.call();
  }

  KeyEventResult _handleKeyEvent(FocusNode _, KeyEvent event) {
    if (widget.onTap == null || event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    }
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed ||
        keyboard.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.space) {
      widget.onTap!();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  void didUpdateWidget(covariant _CompactEntryInkWell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_enabled) {
      if (_focusNode?.hasFocus == true) {
        _focusNode!.unfocus();
      }
      _clearHover();
      _cancelSplash();
    } else if (_hovered &&
        (oldWidget.hoverColor != widget.hoverColor ||
            oldWidget.borderRadius != widget.borderRadius ||
            oldWidget.customBorder != widget.customBorder)) {
      _clearHover(notifyCallbacks: false);
      _handleHoverChanged(true);
    }
  }

  @override
  void deactivate() {
    _clearHover(notifyCallbacks: false);
    _clearSplashes();
    super.deactivate();
  }

  @override
  void dispose() {
    _clearHover(notifyCallbacks: false);
    _clearSplashes();
    _focusNode?.removeListener(_handleFocusChanged);
    _focusAttachment?.detach();
    _focusAttachment = null;
    _focusNode?.dispose();
    _focusNode = null;
    super.dispose();
  }

  MouseCursor _resolveMouseCursor() {
    final states = _enabled
        ? const <WidgetState>{}
        : const <WidgetState>{WidgetState.disabled};
    return WidgetStateProperty.resolveAs<MouseCursor>(
      widget.mouseCursor ?? WidgetStateMouseCursor.clickable,
      states,
    );
  }

  @override
  Widget build(BuildContext context) {
    final nextObserver = AppEntryHoverScope.maybeOf(context);
    if (_hoverObserver != nextObserver) {
      if (_reportedHover) {
        _hoverObserver?.call(_hoverToken, false);
        nextObserver?.call(_hoverToken, true);
        _reportedHover = nextObserver != null;
      }
      _hoverObserver = nextObserver;
    }

    _syncFocusNode();

    final theme = Theme.of(context);
    final effectiveCanFocus = _effectiveCanFocus;
    final effectiveFocused = _focused && effectiveCanFocus;
    final focusOutlineColor =
        effectiveFocused && theme.platform == TargetPlatform.windows
        ? theme.colorScheme.primary
        : null;

    return _CompactEntryInkSurface(
      enabled: _enabled,
      focusable: effectiveCanFocus,
      focused: effectiveFocused,
      cursor: _resolveMouseCursor(),
      excludeFromSemantics: widget.excludeFromSemantics,
      textDirection: widget.excludeFromSemantics
          ? TextDirection.ltr
          : (Directionality.maybeOf(context) ?? TextDirection.ltr),
      focusOutlineColor: focusOutlineColor,
      borderRadius: widget.borderRadius,
      customBorder: widget.customBorder,
      onHoverChanged: _handleHoverChanged,
      onTapDown: _enabled ? _startSplash : null,
      onTapUp: _enabled ? _confirmSplash : null,
      onTapCancel: _enabled ? _cancelSplash : null,
      onTap: widget.onTap != null ? _handleTap : null,
      onLongPress: widget.onLongPress != null ? _handleLongPress : null,
      child: widget.child,
    );
  }
}

class _CompactEntryInkSurface extends SingleChildRenderObjectWidget {
  const _CompactEntryInkSurface({
    required this.enabled,
    required this.focusable,
    required this.focused,
    required this.cursor,
    required this.excludeFromSemantics,
    required this.textDirection,
    required this.focusOutlineColor,
    required this.borderRadius,
    required this.customBorder,
    required this.onHoverChanged,
    required this.onTapDown,
    required this.onTapUp,
    required this.onTapCancel,
    required this.onTap,
    required this.onLongPress,
    super.child,
  });

  final bool enabled;
  final bool focusable;
  final bool focused;
  final MouseCursor cursor;
  final bool excludeFromSemantics;
  final TextDirection textDirection;
  final Color? focusOutlineColor;
  final BorderRadius? borderRadius;
  final ShapeBorder? customBorder;
  final ValueChanged<bool> onHoverChanged;
  final ValueChanged<Offset>? onTapDown;
  final VoidCallback? onTapUp;
  final VoidCallback? onTapCancel;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  @override
  _RenderCompactEntryInkSurface createRenderObject(BuildContext context) =>
      _RenderCompactEntryInkSurface(
        enabled: enabled,
        focusable: focusable,
        focused: focused,
        cursor: cursor,
        excludeFromSemantics: excludeFromSemantics,
        textDirection: textDirection,
        focusOutlineColor: focusOutlineColor,
        borderRadius: borderRadius,
        customBorder: customBorder,
        onHoverChanged: onHoverChanged,
        onTapDown: onTapDown,
        onTapUp: onTapUp,
        onTapCancel: onTapCancel,
        onTap: onTap,
        onLongPress: onLongPress,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderCompactEntryInkSurface renderObject,
  ) {
    renderObject.update(
      enabled: enabled,
      focusable: focusable,
      focused: focused,
      cursor: cursor,
      excludeFromSemantics: excludeFromSemantics,
      textDirection: textDirection,
      focusOutlineColor: focusOutlineColor,
      borderRadius: borderRadius,
      customBorder: customBorder,
      onHoverChanged: onHoverChanged,
      onTapDown: onTapDown,
      onTapUp: onTapUp,
      onTapCancel: onTapCancel,
      onTap: onTap,
      onLongPress: onLongPress,
    );
  }
}

class _RenderCompactEntryInkSurface extends RenderProxyBox
    implements MouseTrackerAnnotation {
  _RenderCompactEntryInkSurface({
    required bool enabled,
    required bool focusable,
    required bool focused,
    required MouseCursor cursor,
    required bool excludeFromSemantics,
    required TextDirection textDirection,
    required Color? focusOutlineColor,
    required BorderRadius? borderRadius,
    required ShapeBorder? customBorder,
    required ValueChanged<bool> onHoverChanged,
    required ValueChanged<Offset>? onTapDown,
    required VoidCallback? onTapUp,
    required VoidCallback? onTapCancel,
    required VoidCallback? onTap,
    required VoidCallback? onLongPress,
  }) : _enabled = enabled,
       _focusable = focusable,
       _focused = focused,
       _cursor = cursor,
       _excludeFromSemantics = excludeFromSemantics,
       _textDirection = textDirection,
       _focusOutlineColor = focusOutlineColor,
       _borderRadius = borderRadius,
       _customBorder = customBorder,
       _onHoverChanged = onHoverChanged,
       _onTapDown = onTapDown,
       _onTapUp = onTapUp,
       _onTapCancel = onTapCancel,
       _onTap = onTap,
       _onLongPress = onLongPress;

  bool _enabled;
  bool _focusable;
  bool _focused;
  MouseCursor _cursor;
  bool _excludeFromSemantics;
  TextDirection _textDirection;
  Color? _focusOutlineColor;
  BorderRadius? _borderRadius;
  ShapeBorder? _customBorder;
  ValueChanged<bool> _onHoverChanged;
  ValueChanged<Offset>? _onTapDown;
  VoidCallback? _onTapUp;
  VoidCallback? _onTapCancel;
  VoidCallback? _onTap;
  VoidCallback? _onLongPress;
  TapGestureRecognizer? _tapRecognizer;
  LongPressGestureRecognizer? _longPressRecognizer;

  void update({
    required bool enabled,
    required bool focusable,
    required bool focused,
    required MouseCursor cursor,
    required bool excludeFromSemantics,
    required TextDirection textDirection,
    required Color? focusOutlineColor,
    required BorderRadius? borderRadius,
    required ShapeBorder? customBorder,
    required ValueChanged<bool> onHoverChanged,
    required ValueChanged<Offset>? onTapDown,
    required VoidCallback? onTapUp,
    required VoidCallback? onTapCancel,
    required VoidCallback? onTap,
    required VoidCallback? onLongPress,
  }) {
    final paintChanged =
        _focusOutlineColor != focusOutlineColor ||
        _borderRadius != borderRadius ||
        _customBorder != customBorder;
    final semanticsChanged =
        _enabled != enabled ||
        _focusable != focusable ||
        _focused != focused ||
        _excludeFromSemantics != excludeFromSemantics ||
        _textDirection != textDirection ||
        (_onTap == null) != (onTap == null) ||
        (_onLongPress == null) != (onLongPress == null);
    final disabledNow = _enabled && !enabled;
    _enabled = enabled;
    _focusable = focusable;
    _focused = focused;
    _cursor = cursor;
    _excludeFromSemantics = excludeFromSemantics;
    _textDirection = textDirection;
    _focusOutlineColor = focusOutlineColor;
    _borderRadius = borderRadius;
    _customBorder = customBorder;
    _onHoverChanged = onHoverChanged;
    _onTapDown = onTapDown;
    _onTapUp = onTapUp;
    _onTapCancel = onTapCancel;
    _onTap = onTap;
    _onLongPress = onLongPress;
    if (disabledNow) {
      _disposeRecognizers();
    } else {
      if (_onTap == null) {
        _tapRecognizer?.dispose();
        _tapRecognizer = null;
      }
      if (_onLongPress == null) {
        _longPressRecognizer?.dispose();
        _longPressRecognizer = null;
      }
    }
    if (paintChanged) {
      markNeedsPaint();
    }
    if (semanticsChanged) {
      markNeedsSemanticsUpdate();
    }
  }

  void _disposeRecognizers() {
    _tapRecognizer?.dispose();
    _tapRecognizer = null;
    _longPressRecognizer?.dispose();
    _longPressRecognizer = null;
  }

  @override
  void detach() {
    _disposeRecognizers();
    super.detach();
  }

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    final outlineColor = _focusOutlineColor;
    if (outlineColor == null || size.isEmpty) return;
    final rect = offset & size;
    final side = BorderSide(color: outlineColor, width: 2);
    final shape = _customBorder;
    if (shape is OutlinedBorder) {
      shape.copyWith(side: side).paint(
        context.canvas,
        rect,
        textDirection: _textDirection,
      );
      return;
    }
    final paint = Paint()
      ..color = outlineColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    final insetRect = rect.deflate(1);
    if (_borderRadius case final radius?) {
      context.canvas.drawRRect(
        radius.toRRect(insetRect),
        paint,
      );
    } else {
      context.canvas.drawRect(insetRect, paint);
    }
  }

  @override
  bool hitTestSelf(Offset position) => true;

  @override
  bool get validForMouseTracker => attached && _enabled;

  @override
  MouseCursor get cursor => _enabled ? _cursor : MouseCursor.defer;

  @override
  PointerEnterEventListener? get onEnter => _enabled ? _handleEnter : null;

  @override
  PointerExitEventListener? get onExit => _enabled ? _handleExit : null;

  void _handleEnter(PointerEnterEvent _) => _onHoverChanged(true);

  void _handleExit(PointerExitEvent _) => _onHoverChanged(false);

  @override
  void handleEvent(PointerEvent event, BoxHitTestEntry entry) {
    if (!_enabled) return;
    if (event is PointerDownEvent &&
        (event.kind != PointerDeviceKind.mouse ||
            event.buttons == kPrimaryMouseButton)) {
      if (_onTap != null) {
        final tap = _tapRecognizer ??= TapGestureRecognizer()
          ..onTapDown = (details) {
            _onTapDown?.call(details.localPosition);
          }
          ..onTapUp = (_) {
            _onTapUp?.call();
          }
          ..onTapCancel = () {
            _onTapCancel?.call();
          }
          ..onTap = () {
            _onTap?.call();
          };
        tap.addPointer(event);
      }
      if (_onLongPress != null) {
        final longPress = _longPressRecognizer ??= LongPressGestureRecognizer()
          ..onLongPressDown = (details) {
            if (_onTap == null) {
              _onTapDown?.call(details.localPosition);
            }
          }
          ..onLongPressCancel = () {
            if (_onTap == null) {
              _onTapCancel?.call();
            }
          }
          ..onLongPress = () {
            _onLongPress?.call();
          };
        longPress.addPointer(event);
      }
    }
  }

  @override
  void describeSemanticsConfiguration(SemanticsConfiguration config) {
    super.describeSemanticsConfiguration(config);
    if (_excludeFromSemantics) return;
    config
      ..isEnabled = _enabled
      ..isFocused = _focusable ? _focused : null;
    if (_onTap != null || _onLongPress != null) {
      config.textDirection = _textDirection;
      if (_onTap != null) {
        config.onTap = () {
          _onTap?.call();
        };
      }
      if (_onLongPress != null) {
        config.onLongPress = () {
          _onLongPress?.call();
        };
      }
    }
  }
}

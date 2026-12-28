part of '../app_transitions.dart';

/// Keeps the current badge until the preceding card motion has finished.
class AppDeferredFade extends StatefulWidget {
  const AppDeferredFade({
    super.key,
    required this.visible,
    required this.child,
    this.showDelay = Duration.zero,
    this.fadeInDuration = kAppFadeDuration,
    this.fadeOutDuration = kAppFadeDuration,
    this.waitFor,
    this.beginScale = 1,
    this.scaleCurve,
    this.animateInitial = false,
  });

  final bool visible;
  final Widget child;
  final Duration showDelay;
  final Duration fadeInDuration;
  final Duration fadeOutDuration;
  final Animation<double>? waitFor;
  final double beginScale;
  final Curve? scaleCurve;
  final bool animateInitial;

  @override
  State<AppDeferredFade> createState() => _AppDeferredFadeState();
}

class _AppDeferredFadeState extends State<AppDeferredFade>
    with SingleTickerProviderStateMixin {
  late final _contentKey = GlobalKey();
  late bool _visible;
  late bool _retained;
  AnimationController? _controller;
  Animation<double>? _opacity;
  CurvedAnimation? _scaleCurveAnimation;
  Animation<double>? _scale;
  bool _delayComplete = true;
  bool _finishingScale = false;
  bool _disableAnimations = false;
  Timer? _timer;

  Animation<double> _buildScaleAnimation(
    AnimationController controller,
    Animation<double> opacity,
  ) {
    _scaleCurveAnimation?.dispose();
    _scaleCurveAnimation = null;
    if (widget.beginScale == 1) return kAlwaysCompleteAnimation;
    final parent = widget.scaleCurve != null
        ? (_scaleCurveAnimation = CurvedAnimation(
            parent: controller,
            curve: widget.scaleCurve!,
            reverseCurve: Curves.easeInCubic,
          ))
        : opacity;
    return Tween<double>(begin: widget.beginScale, end: 1).animate(parent);
  }

  AnimationController _ensureController({required double initialValue}) {
    final existing = _controller;
    if (existing != null) return existing;
    final controller = AnimationController(
      vsync: this,
      duration: widget.fadeInDuration,
      reverseDuration: widget.fadeOutDuration,
      value: initialValue,
    )..addStatusListener(_handleFadeStatus);
    _controller = controller;
    final opacity = controller.drive(CurveTween(curve: kAppFadeCurve));
    _opacity = opacity;
    _scale = _buildScaleAnimation(controller, opacity);
    return controller;
  }

  @override
  void initState() {
    super.initState();
    _visible =
        !widget.animateInitial &&
        widget.visible &&
        widget.waitFor?.isAnimating != true;
    _retained = _visible;
    widget.waitFor?.addStatusListener(_handleMotionStatus);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _disableAnimations =
        MediaQuery.disableAnimationsOf(context) ||
        !TickerMode.valuesOf(context).enabled;
    if (_disableAnimations) {
      if (_controller?.isAnimating == true &&
          widget.visible &&
          widget.beginScale != 1) {
        // Snap the existing transform to its endpoint before removing it.
        _finishingScale = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) setState(() => _finishingScale = false);
        });
      }
      _timer?.cancel();
      _delayComplete = true;
      _visible = widget.visible;
      _retained = _visible;
      _controller?.value = _visible ? 1 : 0;
    } else if (widget.animateInitial && widget.visible && !_visible) {
      if (widget.showDelay > Duration.zero && _timer == null) {
        _delayComplete = false;
        _timer = Timer(widget.showDelay, () {
          _delayComplete = true;
          _updateWhenReady();
        });
      } else if (_delayComplete && widget.waitFor?.isAnimating != true) {
        final controller = _ensureController(initialValue: 0);
        _visible = true;
        _retained = true;
        controller.forward();
      }
    }
  }

  @override
  void didUpdateWidget(AppDeferredFade oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.fadeInDuration != widget.fadeInDuration) {
      _controller?.duration = widget.fadeInDuration;
      if (_visible && widget.fadeInDuration == Duration.zero) {
        _controller?.value = 1;
      }
    }
    if (oldWidget.fadeOutDuration != widget.fadeOutDuration) {
      _controller?.reverseDuration = widget.fadeOutDuration;
    }
    if ((oldWidget.beginScale != widget.beginScale ||
            oldWidget.scaleCurve != widget.scaleCurve) &&
        _controller != null &&
        _opacity != null) {
      _scale = _buildScaleAnimation(_controller!, _opacity!);
    }
    if (oldWidget.waitFor != widget.waitFor) {
      oldWidget.waitFor?.removeStatusListener(_handleMotionStatus);
      widget.waitFor?.addStatusListener(_handleMotionStatus);
    }
    if (oldWidget.visible != widget.visible) {
      _timer?.cancel();
      _delayComplete =
          !widget.visible ||
          _retained ||
          _disableAnimations ||
          widget.showDelay == Duration.zero;
      if (_disableAnimations) {
        _visible = widget.visible;
        _retained = _visible;
        _controller?.value = _visible ? 1 : 0;
      } else if (!_delayComplete) {
        // Material's color transition owns the highlight; no badge ticker is
        // needed while it is running. Cancelling selection cancels this wait.
        _timer = Timer(widget.showDelay, () {
          _delayComplete = true;
          _updateWhenReady();
        });
      }
    }
    _updateWhenReady();
  }

  void _handleMotionStatus(AnimationStatus status) {
    // Restarting a reorder passes through dismissed before moving forward.
    if (status == AnimationStatus.completed) _updateWhenReady();
  }

  void _updateWhenReady() {
    if (_visible != widget.visible &&
        _delayComplete &&
        (_disableAnimations || widget.waitFor?.isAnimating != true)) {
      final previousVisible = _visible;
      if (_disableAnimations) {
        setState(() {
          _visible = widget.visible;
          _retained = _visible;
        });
        _controller?.value = _visible ? 1 : 0;
        return;
      }
      final controller = _ensureController(
        initialValue: previousVisible ? 1 : 0,
      );
      setState(() {
        _visible = widget.visible;
        if (_visible) _retained = true;
      });
      if (_visible) {
        controller.forward();
      } else {
        controller.reverse();
      }
    }
  }

  void _handleFadeStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && _visible) {
      setState(() {});
    } else if (status == AnimationStatus.dismissed && !_visible && _retained) {
      setState(() => _retained = false);
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    widget.waitFor?.removeStatusListener(_handleMotionStatus);
    _scaleCurveAnimation?.dispose();
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_retained) return const SizedBox.shrink();
    final settled =
        _visible && (_controller == null || _controller!.isCompleted);
    // Moving through the optional scale wrapper must preserve descendant State.
    final content = KeyedSubtree(key: _contentKey, child: widget.child);
    final animated = _DeferredFadeTransition(
      opacity: settled ? kAlwaysCompleteAnimation : _opacity!,
      child: (settled && !_finishingScale) || widget.beginScale == 1
          ? content
          : AppInteractionEffects.of(
              context,
            ).buildScaleTransition(scale: _scale!, child: content),
    );
    return IgnorePointer(
      ignoring: !widget.visible,
      child: ExcludeFocus(
        excluding: !widget.visible,
        child: ExcludeSemantics(excluding: !widget.visible, child: animated),
      ),
    );
  }
}

class _DeferredFadeTransition extends AppFadeTransition {
  const _DeferredFadeTransition({required super.opacity, required super.child});

  @override
  RenderAnimatedOpacity createRenderObject(BuildContext context) {
    // Windows uses the aligned layer even at alpha 255 to snap physical pixels.
    if (Theme.of(context).platform == TargetPlatform.windows) {
      return super.createRenderObject(context);
    }
    return _RenderDeferredOpacity(opacity: opacity);
  }
}

class _RenderDeferredOpacity extends RenderAnimatedOpacity {
  _RenderDeferredOpacity({required super.opacity});

  @override
  bool get isRepaintBoundary =>
      super.isRepaintBoundary && opacity != kAlwaysCompleteAnimation;

  @override
  set opacity(Animation<double> value) {
    final wasBoundary = isRepaintBoundary;
    super.opacity = value;
    if (wasBoundary != isRepaintBoundary) {
      markNeedsCompositingBitsUpdate();
      markNeedsPaint();
    }
  }
}

class AppMenuContentTransition extends StatefulWidget {
  const AppMenuContentTransition({
    super.key,
    required this.primary,
    this.secondary,
  });

  final Widget primary;
  final Widget? secondary;

  @override
  State<AppMenuContentTransition> createState() =>
      _AppMenuContentTransitionState();
}

class _AppMenuContentTransitionState extends State<AppMenuContentTransition>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _opacity;
  Widget? _secondary;

  @override
  void initState() {
    super.initState();
    _secondary = widget.secondary;
    _controller = AnimationController(
      vsync: this,
      duration: kAppFadeDuration,
      value: _secondary == null ? 0 : 1,
    )..addStatusListener(_handleStatus);
    _opacity = _controller.drive(CurveTween(curve: kAppFadeCurve));
  }

  void _handleStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && _secondary != null) {
      setState(() => _secondary = null);
    } else if (status == AnimationStatus.completed && mounted) {
      setState(() {});
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final effects = AppInteractionEffects.of(context);
    _controller.duration = effects.menuEnterDuration;
    _controller.reverseDuration = effects.menuExitDuration;
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.value = widget.secondary == null ? 0 : 1;
    }
  }

  @override
  void didUpdateWidget(AppMenuContentTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.secondary != null) _secondary = widget.secondary;
    if (MediaQuery.disableAnimationsOf(context)) {
      _secondary = widget.secondary;
      _controller.value = _secondary == null ? 0 : 1;
    } else if (oldWidget.secondary == null && widget.secondary != null) {
      unawaited(_controller.forward());
    } else if (oldWidget.secondary != null && widget.secondary == null) {
      unawaited(_controller.reverse());
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final primaryInteractive = _secondary == null;
    final secondaryInteractive = widget.secondary != null;
    return Stack(
      alignment: Alignment.topLeft,
      children: [
        buildAppPageActivity(
          widget.primary,
          interactive: primaryInteractive,
          tickersEnabled:
              primaryInteractive ||
              _controller.status == AnimationStatus.forward,
        ),
        if (_secondary != null)
          Positioned.fill(
            child: AppFadeTransition(
              opacity: _opacity,
              child: buildAppPageActivity(
                _secondary!,
                interactive: secondaryInteractive,
                tickersEnabled:
                    secondaryInteractive ||
                    _controller.status == AnimationStatus.reverse,
              ),
            ),
          ),
      ],
    );
  }
}

class PlaceholderContentTransition extends StatefulWidget {
  const PlaceholderContentTransition({
    super.key,
    required this.showPlaceholder,
    required this.placeholder,
    required this.content,
    this.duration = kPlaceholderContentTransitionDuration,
    this.curve = kAppSpringCurve,
    this.fit = StackFit.expand,
    this.alignment = AlignmentDirectional.topStart,
    this.protectInteraction = true,
    this.maintainContent = false,
    this.prepareContentPaint = false,
    this.excludeFocus = true,
  });

  final bool showPlaceholder;
  final Widget placeholder;
  final Widget content;
  final Duration duration;
  final Curve curve;
  final StackFit fit;
  final AlignmentGeometry alignment;

  /// Keep page changes protected; decorative fades can leave idle work running.
  final bool protectInteraction;
  final bool maintainContent;

  /// Record retained content while the loading placeholder still covers it.
  final bool prepareContentPaint;

  /// Non-interactive artwork can skip [ExcludeFocus] to avoid FocusNode churn
  /// on every scrolling card.
  final bool excludeFocus;

  @override
  State<PlaceholderContentTransition> createState() =>
      _PlaceholderContentTransitionState();
}

class _PlaceholderContentTransitionState
    extends State<PlaceholderContentTransition>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;
  Animation<double>? _placeholderOpacity;
  Animation<double>? _contentOpacity;
  bool _fading = false;
  int _fadeGeneration = 0;
  Widget? _departingContent;
  final _interaction = UiInteractionCoordinator.instance;
  final Object _interactionSource = Object();

  bool get _skipMotion =>
      widget.duration == Duration.zero ||
      MediaQuery.disableAnimationsOf(context) ||
      !TickerMode.valuesOf(context).enabled ||
      ModalRoute.isCurrentOf(context) == false;

  AnimationController _ensureController({required double initialValue}) {
    final existing = _controller;
    if (existing != null) return existing;
    final controller = AnimationController(
      vsync: this,
      duration: widget.duration,
      value: initialValue,
    )..addStatusListener(_handleAnimationStatus);
    _controller = controller;
    _contentOpacity = controller.drive(CurveTween(curve: widget.curve));
    _placeholderOpacity = ReverseAnimation(_contentOpacity!);
    return controller;
  }

  void _handleAnimationStatus(AnimationStatus status) {
    if (!_fading ||
        !mounted ||
        (status != AnimationStatus.completed &&
            status != AnimationStatus.dismissed)) {
      return;
    }
    // Deterministic crossfade completion needs no post-scroll idle debounce.
    _interaction.cancelInteraction(_interactionSource);
    setState(() {
      _fading = false;
      _departingContent = null;
    });
  }

  void _cancelFade() {
    _fadeGeneration++;
    _fading = false;
    _controller?.stop();
    if (_controller != null) {
      _controller!.value = widget.showPlaceholder ? 0 : 1;
    }
    _departingContent = null;
    _interaction.cancelInteraction(_interactionSource);
  }

  void _prepareFade({required bool previousShowPlaceholder}) {
    final generation = ++_fadeGeneration;
    _fading = true;
    final controller = _ensureController(
      initialValue: previousShowPlaceholder ? 0.0 : 1.0,
    );
    controller.stop();
    // Mount and lay out the incoming subtree before its first visible tick.
    // Reversing keeps the current opacity instead of restarting either fade.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || generation != _fadeGeneration) return;
      final target = widget.showPlaceholder ? 0.0 : 1.0;
      if (_skipMotion || (controller.value - target).abs() < 1e-6) {
        setState(_cancelFade);
        return;
      }
      if (widget.protectInteraction) {
        _interaction.beginInteraction(
          _interactionSource,
          deferVisualUpdates: true,
        );
      }
      if (widget.showPlaceholder) {
        controller.reverse();
      } else {
        controller.forward();
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_skipMotion) _cancelFade();
  }

  @override
  void didUpdateWidget(covariant PlaceholderContentTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.duration != widget.duration) {
      _controller?.duration = widget.duration;
    }
    if (oldWidget.curve != widget.curve && _controller != null) {
      _contentOpacity = _controller!.drive(CurveTween(curve: widget.curve));
      _placeholderOpacity = ReverseAnimation(_contentOpacity!);
    }
    if (oldWidget.showPlaceholder != widget.showPlaceholder) {
      _departingContent = widget.showPlaceholder ? oldWidget.content : null;
      if (_skipMotion) {
        _cancelFade();
      } else {
        _prepareFade(previousShowPlaceholder: oldWidget.showPlaceholder);
      }
    }
  }

  @override
  void deactivate() {
    _cancelFade();
    super.deactivate();
  }

  @override
  void dispose() {
    _fadeGeneration++;
    _interaction.cancelInteraction(_interactionSource);
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final content = _departingContent ?? widget.content;
    final placeholderOpacity =
        _placeholderOpacity ??
        (widget.showPlaceholder
            ? kAlwaysCompleteAnimation
            : kAlwaysDismissedAnimation);
    final contentOpacity =
        _contentOpacity ??
        (widget.showPlaceholder
            ? kAlwaysDismissedAnimation
            : kAlwaysCompleteAnimation);
    Widget wrapExcluded(Widget child, {required bool excluded}) {
      final semanticChild = ExcludeSemantics(excluding: excluded, child: child);
      return widget.excludeFocus
          ? ExcludeFocus(excluding: excluded, child: semanticChild)
          : semanticChild;
    }

    return Stack(
      fit: widget.fit,
      alignment: widget.alignment,
      children: [
        if (widget.showPlaceholder || _fading)
          IgnorePointer(
            key: const ValueKey('placeholder_transition_placeholder'),
            ignoring: !widget.showPlaceholder,
            child: wrapExcluded(
              AppFadeTransition(
                opacity: placeholderOpacity,
                child: widget.placeholder,
              ),
              excluded: !widget.showPlaceholder,
            ),
          ),
        if (!widget.showPlaceholder || _fading || widget.maintainContent)
          IgnorePointer(
            key: const ValueKey('placeholder_transition_content'),
            ignoring: widget.showPlaceholder,
            child: wrapExcluded(
              widget.prepareContentPaint
                  ? AppPreparedFadeTransition(
                      opacity: contentOpacity,
                      child: content,
                    )
                  : AppFadeTransition(opacity: contentOpacity, child: content),
              excluded: widget.showPlaceholder,
            ),
          ),
      ],
    );
  }
}

class AnimatedTreeReveal extends StatefulWidget {
  const AnimatedTreeReveal({
    super.key,
    required this.visible,
    required this.child,
    this.animateInitial = false,
  });

  final bool visible;
  final bool animateInitial;
  final Widget child;

  @override
  State<AnimatedTreeReveal> createState() => _AnimatedTreeRevealState();
}

class _AnimatedTreeRevealState extends State<AnimatedTreeReveal>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;
  CurvedAnimation? _curved;

  AnimationController _ensureController({required double initialValue}) {
    final existing = _controller;
    if (existing != null) return existing;
    final controller = AnimationController(
      vsync: this,
      duration: kAppFadeDuration,
      value: initialValue,
    );
    _controller = controller;
    _curved = CurvedAnimation(parent: controller, curve: kAppFadeCurve);
    return controller;
  }

  @override
  void initState() {
    super.initState();
    if (widget.animateInitial && widget.visible) {
      _ensureController(initialValue: 0.0).forward();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller?.value = widget.visible ? 1.0 : 0.0;
    }
  }

  @override
  void didUpdateWidget(covariant AnimatedTreeReveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible != oldWidget.visible) {
      if (MediaQuery.disableAnimationsOf(context)) {
        _controller?.value = widget.visible ? 1.0 : 0.0;
      } else {
        final controller = _ensureController(
          initialValue: oldWidget.visible ? 1.0 : 0.0,
        );
        if (widget.visible) {
          controller.forward();
        } else {
          controller.reverse();
        }
      }
    }
  }

  @override
  void dispose() {
    _curved?.dispose();
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final Animation<double> animation = disableAnimations
        ? (widget.visible
              ? kAlwaysCompleteAnimation
              : kAlwaysDismissedAnimation)
        : (_curved ??
              (widget.visible
                  ? kAlwaysCompleteAnimation
                  : kAlwaysDismissedAnimation));
    return AnimatedBuilder(
      animation: animation,
      child: AppFadeTransition(opacity: animation, child: widget.child),
      builder: (context, child) {
        final value = animation.value;
        // Keep a tiny non-zero extent while animating so lazy slivers don't
        // eagerly build every descendant, while collapsing cleanly to 0 at rest.
        final heightFactor = disableAnimations
            ? (widget.visible ? 1.0 : 0.0)
            : value <= 0.001
            ? 0.0
            : 0.04 + (0.96 * value);
        return IgnorePointer(
          ignoring: !widget.visible,
          child: ClipRect(
            clipBehavior: heightFactor < 1.0 ? Clip.hardEdge : Clip.none,
            child: Align(
              alignment: Alignment.topCenter,
              heightFactor: heightFactor,
              child: child,
            ),
          ),
        );
      },
    );
  }
}

/// Smoothly expands and collapses inline non-sliver sections down to 0 height,
/// unmounting the hidden subtree once collapsed so inactive controls are absent.
class AnimatedSectionReveal extends StatefulWidget {
  const AnimatedSectionReveal({
    super.key,
    required this.visible,
    required this.builder,
    this.duration = kAppMotionFast,
    this.reverseDuration = const Duration(milliseconds: 160),
  });

  final bool visible;
  final WidgetBuilder builder;
  final Duration duration;
  final Duration reverseDuration;

  @override
  State<AnimatedSectionReveal> createState() => _AnimatedSectionRevealState();
}

class _AnimatedSectionRevealState extends State<AnimatedSectionReveal>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;
  CurvedAnimation? _curved;
  late bool _retained;

  @override
  void initState() {
    super.initState();
    _retained = widget.visible;
  }

  void _ensureController({required double initialValue}) {
    if (_controller != null) return;
    final effects = AppInteractionEffects.of(context);
    final isWindows = Theme.of(context).platform == TargetPlatform.windows;
    final controller = AnimationController(
      vsync: this,
      duration: isWindows ? effects.overlayEnterDuration : widget.duration,
      reverseDuration: isWindows
          ? effects.overlayExitDuration
          : widget.reverseDuration,
      value: initialValue,
    )..addStatusListener(_handleStatus);
    _controller = controller;
    _curved = CurvedAnimation(
      parent: controller,
      curve: effects.overlayCurve,
      reverseCurve: effects.overlayReverseCurve,
    );
  }

  void _handleStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && !widget.visible && _retained) {
      setState(() => _retained = false);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller?.value = widget.visible ? 1.0 : 0.0;
      _retained = widget.visible;
    }
  }

  @override
  void didUpdateWidget(covariant AnimatedSectionReveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible == oldWidget.visible) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller?.value = widget.visible ? 1.0 : 0.0;
      _retained = widget.visible;
      return;
    }
    _ensureController(initialValue: oldWidget.visible ? 1.0 : 0.0);
    if (widget.visible) {
      _retained = true;
      _controller!.forward();
    } else {
      _controller!.reverse();
    }
  }

  @override
  void dispose() {
    _curved?.dispose();
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_retained) return const SizedBox.shrink();
    final child = Builder(builder: widget.builder);
    final animation = _curved;
    if (animation == null || MediaQuery.disableAnimationsOf(context)) {
      return child;
    }
    return ClipRect(
      child: AppFadeTransition(
        opacity: animation,
        child: SizeTransition(
          sizeFactor: animation,
          axisAlignment: -1,
          child: IgnorePointer(
            ignoring: !widget.visible,
            child: ExcludeSemantics(excluding: !widget.visible, child: child),
          ),
        ),
      ),
    );
  }
}

class UndoableRemovalTransition extends StatefulWidget {
  const UndoableRemovalTransition({
    super.key,
    required this.hidden,
    required this.child,
    this.duration = kAppMotionFast,
    this.curve = kAppFadeCurve,
    this.reverseCurve = kAppFadeCurve,
    this.retainFrameWhenMuted = false,
  });

  final bool hidden;
  final Widget child;
  final Duration duration;
  final Curve curve;
  final Curve reverseCurve;

  /// Keeps the current visual state when the enclosing route starts exiting.
  final bool retainFrameWhenMuted;

  @override
  State<UndoableRemovalTransition> createState() =>
      _UndoableRemovalTransitionState();
}

class _UndoableRemovalTransitionState extends State<UndoableRemovalTransition>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;
  CurvedAnimation? _animation;

  bool get _instantMotion =>
      MediaQuery.disableAnimationsOf(context) ||
      widget.duration == Duration.zero;

  bool get _skipMotion =>
      _instantMotion || !TickerMode.valuesOf(context).enabled;

  void _ensureController({required double initialValue}) {
    if (_controller != null) return;
    final controller = AnimationController(
      vsync: this,
      duration: widget.duration,
      value: initialValue,
    );
    _controller = controller;
    _animation = CurvedAnimation(
      parent: controller,
      curve: widget.reverseCurve,
      reverseCurve: widget.curve,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final controller = _controller;
    if (controller != null &&
        (_instantMotion ||
            (!widget.retainFrameWhenMuted &&
                !TickerMode.valuesOf(context).enabled))) {
      controller.value = widget.hidden ? 0 : 1;
    }
  }

  @override
  void didUpdateWidget(UndoableRemovalTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.duration != oldWidget.duration) {
      _controller?.duration = widget.duration;
    }
    if (widget.curve != oldWidget.curve ||
        widget.reverseCurve != oldWidget.reverseCurve) {
      _animation?.curve = widget.reverseCurve;
      _animation?.reverseCurve = widget.curve;
    }
    if (widget.hidden != oldWidget.hidden) {
      if (_skipMotion) {
        _controller?.value = widget.hidden ? 0.0 : 1.0;
      } else {
        _ensureController(initialValue: oldWidget.hidden ? 0.0 : 1.0);
        if (widget.hidden) {
          _controller!.reverse();
        } else {
          _controller!.forward();
        }
      }
    }
  }

  @override
  void dispose() {
    _animation?.dispose();
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    final animation = _animation;
    if (controller == null || animation == null) {
      return widget.hidden ? const SizedBox.shrink() : widget.child;
    }
    return AnimatedBuilder(
      animation: controller,
      builder: (context, child) {
        if (controller.value == 0.0 && widget.hidden) {
          return const SizedBox.shrink();
        }
        if (controller.value == 1.0 && !widget.hidden) {
          return child!;
        }
        return SizeTransition(
          sizeFactor: animation,
          axisAlignment: -1.0,
          child: AppFadeTransition(
            opacity: animation,
            child: IgnorePointer(
              ignoring: widget.hidden,
              child: ExcludeSemantics(excluding: widget.hidden, child: child),
            ),
          ),
        );
      },
      child: widget.child,
    );
  }
}

/// Shared by the playback dock, session cards, and playback detail controls.
class AppPlaybackIconTransition extends StatelessWidget {
  const AppPlaybackIconTransition({
    super.key,
    required this.child,
    this.beginScale = 0.68,
  });

  final Widget child;
  final double beginScale;

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context) ||
        !TickerMode.valuesOf(context).enabled) {
      return child;
    }
    return AppInteractionEffects.of(
      context,
    ).buildPlaybackIconTransition(child, beginScale);
  }
}

/// Tactile press-down and spring-back scale feedback without altering gesture
/// arenas or resting layout geometry.
class AppPressScale extends StatefulWidget {
  const AppPressScale({
    super.key,
    required this.child,
    this.pressedScale = 0.96,
    this.enabled = true,
    this.alignment = Alignment.center,
    this.releaseCurve = kAppSpringBackCurve,
  });

  final Widget child;
  final double pressedScale;
  final bool enabled;
  final Alignment alignment;
  final Curve releaseCurve;

  @override
  State<AppPressScale> createState() => _AppPressScaleState();
}

class _AppPressScaleState extends State<AppPressScale>
    with SingleTickerProviderStateMixin {
  static const _pressDuration = Duration(milliseconds: 90);
  static const _releaseDuration = Duration(milliseconds: 240);
  static const _cancelMoveDistance = 12.0;

  AnimationController? _controller;
  Animation<double> _scaleAnimation = const AlwaysStoppedAnimation<double>(1.0);
  int? _downPointer;
  Offset? _downPosition;

  AnimationController _ensureController() => _controller ??=
      AnimationController(vsync: this, duration: _pressDuration);

  @override
  void didUpdateWidget(covariant AppPressScale oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled && oldWidget.enabled) {
      _snapToRest();
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  void _snapToRest() {
    _downPointer = null;
    _downPosition = null;
    _controller?.stop();
    _scaleAnimation = const AlwaysStoppedAnimation<double>(1.0);
  }

  void _animateScale({
    required double to,
    required Duration duration,
    required Curve curve,
  }) {
    final created = _controller == null;
    final controller = _ensureController();
    final current = _scaleAnimation.value;
    _scaleAnimation = Tween<double>(
      begin: current,
      end: to,
    ).chain(CurveTween(curve: curve)).animate(controller);
    controller.duration = duration;
    controller.forward(from: 0);
    if (created && mounted) {
      setState(() {});
    }
  }

  void _handlePointerDown(PointerDownEvent event) {
    if (!widget.enabled || _downPointer != null) return;
    _downPointer = event.pointer;
    _downPosition = event.position;
    _animateScale(
      to: widget.pressedScale,
      duration: _pressDuration,
      curve: Curves.easeOutCubic,
    );
  }

  void _handlePointerMove(PointerMoveEvent event) {
    if (_downPointer != event.pointer || _downPosition == null) return;
    if ((event.position - _downPosition!).distance > _cancelMoveDistance) {
      _releasePress();
    }
  }

  void _handlePointerEnd(PointerEvent event) {
    if (_downPointer != event.pointer) return;
    _releasePress();
  }

  void _releasePress() {
    _downPointer = null;
    _downPosition = null;
    _animateScale(
      to: 1.0,
      duration: _releaseDuration,
      curve: widget.releaseCurve,
    );
  }

  @override
  Widget build(BuildContext context) {
    final animateScale = AppInteractionEffects.of(context).animateDecorativeScale;
    final animationsDisabled =
        !animateScale ||
        MediaQuery.disableAnimationsOf(context) ||
        !TickerMode.valuesOf(context).enabled;
    if (!widget.enabled || animationsDisabled) {
      if (_downPointer != null || _scaleAnimation.value != 1.0) {
        _snapToRest();
      }
    }
    if (!animateScale) return widget.child;

    return Listener(
      onPointerDown: widget.enabled && !animationsDisabled
          ? _handlePointerDown
          : null,
      onPointerMove: _handlePointerMove,
      onPointerUp: _handlePointerEnd,
      onPointerCancel: _handlePointerEnd,
      child: AnimatedBuilder(
        animation: _controller ?? kAlwaysCompleteAnimation,
        child: widget.child,
        // Keep the recognizer mounted from pointer-down through pointer-up.
        builder: (context, child) => Transform.scale(
          scale: _scaleAnimation.value,
          alignment: widget.alignment,
          transformHitTests: false,
          child: child,
        ),
      ),
    );
  }
}

class AppRollingNumber extends StatefulWidget {
  const AppRollingNumber({
    super.key,
    required this.number,
    this.style,
    this.duration = kAppFadeDuration,
    this.curve = kAppFadeCurve,
  });

  final int number;
  final TextStyle? style;
  final Duration duration;
  final Curve curve;

  @override
  State<AppRollingNumber> createState() => _AppRollingNumberState();
}

class _AppRollingNumberState extends State<AppRollingNumber>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final CurvedAnimation _curved;
  late final Animation<double> _outgoingOpacity;
  late Animation<Offset> _outgoingSlide;
  late Animation<Offset> _incomingSlide;
  late int _currentNumber;
  int? _previousNumber;
  int _direction = 1;

  @override
  void initState() {
    super.initState();
    _currentNumber = widget.number;
    _controller = AnimationController(vsync: this, duration: widget.duration)
      ..value = 1.0
      ..addStatusListener(_handleAnimationStatus);
    _curved = CurvedAnimation(parent: _controller, curve: widget.curve);
    _outgoingOpacity = ReverseAnimation(_curved);
    _updateSlideAnimations();
  }

  void _handleAnimationStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && _previousNumber != null) {
      setState(() => _previousNumber = null);
    }
  }

  void _updateSlideAnimations() {
    final dy = _direction.toDouble();
    _outgoingSlide = _curved.drive(
      Tween<Offset>(begin: Offset.zero, end: Offset(0, -dy)),
    );
    _incomingSlide = _curved.drive(
      Tween<Offset>(begin: Offset(0, dy), end: Offset.zero),
    );
  }

  @override
  void didUpdateWidget(covariant AppRollingNumber oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.curve != oldWidget.curve) {
      _curved.curve = widget.curve;
    }
    if (widget.number != oldWidget.number) {
      if (MediaQuery.disableAnimationsOf(context)) {
        _currentNumber = widget.number;
        _previousNumber = null;
        _controller.value = 1.0;
        return;
      }
      _previousNumber = _currentNumber;
      _currentNumber = widget.number;
      final nextDirection = _currentNumber >= (_previousNumber ?? 0) ? 1 : -1;
      if (nextDirection != _direction) {
        _direction = nextDirection;
        _updateSlideAnimations();
      }
      _controller.duration = widget.duration;
      _controller.forward(from: 0.0);
    }
  }

  @override
  void dispose() {
    _controller.removeStatusListener(_handleAnimationStatus);
    _curved.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final baseStyle = widget.style;
    final style = (baseStyle ?? const TextStyle()).copyWith(
      fontFeatures: const [ui.FontFeature.tabularFigures()],
    );
    if (_previousNumber == null ||
        _previousNumber == _currentNumber ||
        MediaQuery.disableAnimationsOf(context)) {
      return Text('$_currentNumber', style: style);
    }

    return ClipRect(
      child: Stack(
        alignment: Alignment.centerLeft,
        children: [
          SlideTransition(
            position: _outgoingSlide,
            child: AppFadeTransition(
              opacity: _outgoingOpacity,
              child: Text('$_previousNumber', style: style),
            ),
          ),
          SlideTransition(
            position: _incomingSlide,
            child: AppFadeTransition(
              opacity: _curved,
              child: Text('$_currentNumber', style: style),
            ),
          ),
        ],
      ),
    );
  }
}

/// Horizontally slides between the active [currentSliver] and an optional
/// departing [outgoingSliver] inside a scroll view without rebuilding widgets
/// on each animation tick.
///
/// Positive [direction] slides [currentSliver] in from the right edge toward
/// the left; negative [direction] slides it in from the left edge toward the
/// right.
class SliverHorizontalSlideSwitcher extends StatelessWidget {
  const SliverHorizontalSlideSwitcher({
    super.key,
    required this.progress,
    required this.direction,
    required this.currentKey,
    required this.currentSliver,
    this.outgoingKey,
    this.outgoingSliver,
    this.incomingOpacity = const AlwaysStoppedAnimation<double>(1),
    this.outgoingOpacity = const AlwaysStoppedAnimation<double>(1),
  });

  final Animation<double> progress;
  final int direction;
  final Key currentKey;
  final Widget currentSliver;
  final Key? outgoingKey;
  final Widget? outgoingSliver;
  final Animation<double> incomingOpacity;
  final Animation<double> outgoingOpacity;

  @override
  Widget build(BuildContext context) {
    final sliding = outgoingSliver != null && direction != 0;
    return _SliverHorizontalSlideRenderObject(
      progress: progress,
      direction: direction,
      children: [
        KeyedSubtree(
          key: currentKey,
          child: SliverFadeTransition(
            opacity: sliding
                ? incomingOpacity
                : const AlwaysStoppedAnimation<double>(1),
            sliver: currentSliver,
          ),
        ),
        if (sliding)
          KeyedSubtree(
            key: outgoingKey,
            child: SliverFadeTransition(
              opacity: outgoingOpacity,
              sliver: outgoingSliver!,
            ),
          ),
      ],
    );
  }
}

class _SliverHorizontalSlideRenderObject extends MultiChildRenderObjectWidget {
  const _SliverHorizontalSlideRenderObject({
    required this.progress,
    required this.direction,
    required super.children,
  });

  final Animation<double> progress;
  final int direction;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderSliverHorizontalSlideSwitcher(
        progress: progress,
        direction: direction,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderSliverHorizontalSlideSwitcher renderObject,
  ) {
    renderObject
      ..progress = progress
      ..direction = direction;
  }
}

class _SliverSlideParentData extends SliverPhysicalParentData
    with ContainerParentDataMixin<RenderSliver> {}

class _RenderSliverHorizontalSlideSwitcher extends RenderSliver
    with
        ContainerRenderObjectMixin<RenderSliver, _SliverSlideParentData>,
        RenderSliverHelpers {
  _RenderSliverHorizontalSlideSwitcher({
    required Animation<double> progress,
    required int direction,
  }) : _progress = progress,
       _direction = direction;

  Animation<double> _progress;
  int _direction;
  final LayerHandle<ClipRectLayer> _clipRectLayer =
      LayerHandle<ClipRectLayer>();

  set progress(Animation<double> value) {
    if (_progress == value) return;
    if (attached) _progress.removeListener(_handleTick);
    _progress = value;
    if (attached) _progress.addListener(_handleTick);
    _syncPaintOffsets();
    markNeedsPaint();
  }

  set direction(int value) {
    if (_direction == value) return;
    _direction = value;
    _syncPaintOffsets();
    markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _progress.addListener(_handleTick);
  }

  @override
  void detach() {
    _progress.removeListener(_handleTick);
    super.detach();
  }

  @override
  void dispose() {
    _clipRectLayer.layer = null;
    super.dispose();
  }

  @override
  void setupParentData(RenderObject child) {
    if (child.parentData is! _SliverSlideParentData) {
      child.parentData = _SliverSlideParentData();
    }
  }

  void _handleTick() {
    _syncPaintOffsets();
    markNeedsPaint();
  }

  void _syncPaintOffsets() {
    final incoming = firstChild;
    if (incoming == null || geometry == null) return;
    final incomingParentData = incoming.parentData! as _SliverSlideParentData;
    final outgoing = childAfter(incoming);
    final width = constraints.crossAxisExtent;
    final t = _progress.value.clamp(0.0, 1.0);
    if (outgoing == null || _direction == 0 || t >= 1.0 || width <= 0) {
      incomingParentData.paintOffset = Offset.zero;
      if (outgoing != null) {
        (outgoing.parentData! as _SliverSlideParentData).paintOffset =
            Offset.zero;
      }
      return;
    }
    final sign = _direction > 0 ? 1.0 : -1.0;
    incomingParentData.paintOffset = Offset(sign * (1.0 - t) * width, 0);
    (outgoing.parentData! as _SliverSlideParentData).paintOffset = Offset(
      -sign * t * width,
      0,
    );
  }

  @override
  void performLayout() {
    final incoming = firstChild;
    if (incoming == null) {
      geometry = SliverGeometry.zero;
      return;
    }
    incoming.layout(constraints, parentUsesSize: true);
    geometry = incoming.geometry!;
    final outgoing = childAfter(incoming);
    if (outgoing != null) {
      outgoing.layout(constraints, parentUsesSize: true);
    }
    _syncPaintOffsets();
  }

  @override
  double childMainAxisPosition(RenderSliver child) => 0;

  @override
  double childCrossAxisPosition(RenderSliver child) =>
      (child.parentData! as _SliverSlideParentData).paintOffset.dx;

  @override
  void applyPaintTransform(RenderObject child, Matrix4 transform) {
    (child.parentData! as _SliverSlideParentData).applyPaintTransform(
      transform,
    );
  }

  @override
  bool hitTestChildren(
    SliverHitTestResult result, {
    required double mainAxisPosition,
    required double crossAxisPosition,
  }) {
    final incoming = firstChild;
    if (incoming == null || !(incoming.geometry?.visible ?? false)) {
      return false;
    }
    final parentData = incoming.parentData! as _SliverSlideParentData;
    return result.addWithAxisOffset(
      paintOffset: parentData.paintOffset,
      mainAxisOffset: 0,
      crossAxisOffset: parentData.paintOffset.dx,
      mainAxisPosition: mainAxisPosition,
      crossAxisPosition: crossAxisPosition,
      hitTest: incoming.hitTest,
    );
  }

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    final incoming = firstChild;
    if (incoming != null) visitor(incoming);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final incoming = firstChild;
    if (incoming == null || geometry == null) return;
    final outgoing = childAfter(incoming);
    final t = _progress.value.clamp(0.0, 1.0);
    final isSliding = outgoing != null && _direction != 0 && t < 1.0;
    if (!isSliding) {
      _clipRectLayer.layer = null;
      if (incoming.geometry?.visible ?? false) {
        context.paintChild(incoming, offset);
      }
      return;
    }
    _syncPaintOffsets();
    final width = constraints.crossAxisExtent;
    final incomingExtent = incoming.geometry?.paintExtent ?? 0.0;
    final outgoingExtent = outgoing.geometry?.paintExtent ?? 0.0;
    final clipHeight = math.min(
      constraints.remainingPaintExtent,
      math.max(incomingExtent, outgoingExtent),
    );
    if (width <= 0 || clipHeight <= 0) {
      _clipRectLayer.layer = null;
      return;
    }
    _clipRectLayer.layer = context.pushClipRect(
      needsCompositing,
      offset,
      Offset.zero & Size(width, clipHeight),
      (context, offset) {
        if (outgoing.geometry?.visible ?? false) {
          final outgoingParentData =
              outgoing.parentData! as _SliverSlideParentData;
          context.paintChild(outgoing, offset + outgoingParentData.paintOffset);
        }
        if (incoming.geometry?.visible ?? false) {
          final incomingParentData =
              incoming.parentData! as _SliverSlideParentData;
          context.paintChild(incoming, offset + incomingParentData.paintOffset);
        }
      },
      oldLayer: _clipRectLayer.layer,
    );
  }
}
